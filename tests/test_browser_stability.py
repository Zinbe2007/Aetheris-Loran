#!/usr/bin/env python3
"""
Aetheris Browser - 导航 / WebView 生命周期稳定性回归 (test_browser_stability.py)

在真实 Qt WebEngine + Xephyr 中验证：
  1. 地址栏导航复用当前标签，不重建 WebEngineView；
  2. 链接导航后的网页历史回退；
  3. 连续 30 次前进 / 后退；
  4. 连续 10 次刷新；
  5. 网页加载过程中按返回键；
  6. 网页加载过程中切换标签；
  7. 离开浏览器再返回不重新加载页面；
  8. 加载失败不进入无限重试；
  9. 长时间空闲不重复加载 / 内存无异常增长；
 10. 遥控器方向键 / 确认键 / 返回键路径。

依赖：构建产物、Qt WebEngine、Xephyr、Openbox、xdotool、scrot。
缺少图形环境时明确跳过，不伪造通过。
"""

import os
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

from test_browser import BrowserHarness, Scenario  # noqa: E402


class SlowHandler(BaseHTTPRequestHandler):
    delay = 2.5

    def do_GET(self):
        time.sleep(SlowHandler.delay)
        body = ("<!doctype html><meta charset=utf-8><title>Slow</title>"
                "<style>html,body{margin:0;background:#0b0c10;color:#eee;"
                "font:24px sans-serif}main{padding:60px}</style>"
                "<main><h1>慢速加载页</h1><p>用于验证加载过程中返回 / 切标签。</p></main>").encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except BrokenPipeError:
            pass

    def log_message(self, *args):
        pass


def start_slow_server():
    server = ThreadingHTTPServer(("127.0.0.1", 0), SlowHandler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, f"http://127.0.0.1:{server.server_address[1]}/slow.html"


def count(h, pattern):
    return len(re.findall(pattern, h.log()))


def rss_kb(pid):
    try:
        for line in Path(f"/proc/{pid}/status").read_text().splitlines():
            if line.startswith("VmRSS:"):
                return int(line.split()[1])
    except Exception:
        pass
    return 0


def run(h, s):
    site = h.url("browser_site.html")
    page2 = h.url("browser_page2.html")
    slow_server, slow_url = start_slow_server()

    h.start_app(["--view", "browser", "--browser-url", site], fresh=True, wait_ready=False)
    if not h.wait_log(r"\[WEB-READY\].*browser_site", 60):
        s.check("浏览器启动并加载首个网页", False, "缺少 WEB-READY")
        slow_server.shutdown()
        return False
    h.focus_window()
    time.sleep(1.0)

    create0 = count(h, r"\[BROWSER-WEBVIEW\] create")
    load0 = count(h, r"\[WEB-LIFECYCLE\].*loadStarted")
    tab_open0 = count(h, r"\[BROWSER-TAB\] open")

    # 1. 地址栏导航复用当前标签
    ok = h.navigate(page2)
    h.wait_log(r"\[WEB-READY\].*browser_page2", 25)
    time.sleep(0.8)
    s.check("地址栏第二次导航成功", ok)
    s.check("普通 URL 导航复用当前标签",
            count(h, r"\[BROWSER-TAB\] open") == tab_open0
            and "[BROWSER-NAV] open" in h.log() and "reused=true" in h.log())
    s.check("导航未重建 WebEngineView",
            count(h, r"\[BROWSER-WEBVIEW\] create") == create0)

    # 2. 链接产生的历史可返回
    h.key("Escape", 2.0)
    back_ok = h.wait_log(
        r"\[BROWSER-TAB-STATE\].*url=" + re.escape(site) + r".*canGoBack=false", 25)
    s.check("链接导航后按返回键回到上一页", back_ok)
    s.check("返回后未退出浏览器进程", h.app.poll() is None)

    # 3. 连续 30 次前进 / 后退（Alt+Left / Alt+Right）
    for _ in range(15):
        h.key("alt+Left", 0.55)
        h.key("alt+Right", 0.55)
    time.sleep(1.0)
    forward_steps = count(h, r"\[WEB-BACK\] tab-\d+ goBack")
    forward_moves = count(h, r"\[WEB-FORWARD\] tab-\d+ goForward")
    s.check("连续前进/后退 30 次不退出、不崩溃",
            h.app.poll() is None
            and forward_steps >= 15
            and forward_moves >= 15
            and count(h, r"\[BROWSER-BACK\] .*no-history") == 0,
            f"goBack={forward_steps} goForward={forward_moves}")

    # 4. 连续刷新 10 次
    load_before_reload = count(h, r"\[WEB-LIFECYCLE\].*loadStarted")
    for _ in range(10):
        h.key("ctrl+r", 0.7)
    time.sleep(2.0)
    reloaded = count(h, r"\[WEB-LIFECYCLE\].*loadStarted") - load_before_reload
    s.check("连续刷新 10 次全部走 WebEngine 重载", reloaded >= 9, f"loadStarted +{reloaded}")
    s.check("连续刷新不重建 WebEngineView",
            count(h, r"\[BROWSER-WEBVIEW\] create") == create0)
    s.check("连续刷新后进程存活", h.app.poll() is None)

    # 5. 加载过程中按返回键
    h.navigate(page2)
    h.wait_log(r"\[WEB-READY\].*browser_page2", 25)
    time.sleep(0.5)
    s.check("慢速页面导航开始", h.navigate(slow_url, timeout=8))
    time.sleep(0.4)
    h.key("Escape", 1.0)
    time.sleep(3.0)
    s.check("加载过程中按返回键回到已提交页面",
            h.wait_log(r"\[BROWSER-TAB-STATE\].*url=" + re.escape(page2), 12))
    s.check("加载过程中返回不退出浏览器", h.app.poll() is None)

    # 6. 加载过程中切换标签
    h.key("ctrl+t", 1.0)
    h.navigate(slow_url, timeout=8)
    time.sleep(0.4)
    h.key("ctrl+PageUp", 1.2)      # 回到上一个已加载标签
    h.key("ctrl+PageDown", 1.2)    # 再切回慢速标签
    time.sleep(3.0)
    s.check("加载中切换标签不崩溃、不重建其他标签",
            h.app.poll() is None
            and count(h, r"\[BROWSER-WEBVIEW\] create") == create0 + 1,
            f"create={count(h, r'\[BROWSER-WEBVIEW\] create')}")

    # 7. 离开浏览器再返回：保持 WebEngine 实例与页面状态
    create_before_home = count(h, r"\[BROWSER-WEBVIEW\] create")
    load_before_home = count(h, r"\[WEB-LIFECYCLE\].*loadStarted")
    h.key("Home", 2.0)
    h.wait_log(r"\[BROWSER-INACTIVE\]", 8)
    h.click(970, 935, 2.5)
    h.wait_log(r"\[Aetheris\] 打开 Aetheris Browser", 12)
    time.sleep(1.5)
    s.check("离开再返回不重建 WebEngineView",
            count(h, r"\[BROWSER-WEBVIEW\] create") == create_before_home)
    s.check("离开再返回不重新加载当前网页",
            count(h, r"\[WEB-LIFECYCLE\].*loadStarted") == load_before_home)
    s.check("返回浏览器后页面仍有焦点",
            h.wait_log(r"\[FOCUS-TRACE\] view=browser", 8))

    # 8. 加载失败不进入无限重试
    fail_before = count(h, r"\[WEB-LIFECYCLE\].*loadStarted")
    h.navigate("http://127.0.0.1:1/aetheris-unreachable", timeout=8)
    h.wait_log(r"\[WEB-LIFECYCLE\].*loadFailed", 15)
    time.sleep(4.0)
    fail_loads = count(h, r"\[WEB-LIFECYCLE\].*loadStarted") - fail_before
    s.check("加载失败不会无限重试", fail_loads <= 2, f"loadStarted +{fail_loads}")
    s.check("加载失败后浏览器仍可操作", h.app.poll() is None)
    retry_before = count(h, r"\[WEB-LIFECYCLE\].*loadStarted")
    h.key("Return", 2.0)
    s.check("错误兜底层按确认键触发重载",
            count(h, r"\[WEB-LIFECYCLE\].*loadStarted") > retry_before)

    # 9. 长时间空闲：不重复加载、内存无持续增长
    idle_before = count(h, r"\[WEB-LIFECYCLE\].*loadStarted")
    rss_before = rss_kb(h.app.pid)
    time.sleep(15.0)
    rss_after = rss_kb(h.app.pid)
    s.check("长时间空闲不重复加载网页",
            count(h, r"\[WEB-LIFECYCLE\].*loadStarted") == idle_before)
    s.check("长时间空闲内存无异常增长",
            rss_after == 0 or rss_after - rss_before < 128 * 1024,
            f"{rss_before} -> {rss_after} KB")
    s.check("长时间空闲后进程存活", h.app.poll() is None)

    # 10. 遥控器 / 方向键 / 确认键 / 返回键
    h.navigate(site)
    h.wait_log(r"\[WEB-READY\].*browser_site", 25)
    time.sleep(1.0)
    nav_before = count(h, r"\[WEB-NAV\] dir=")
    h.key("Down", 0.4)
    h.key("Up", 0.4)
    h.key("Return", 1.0)
    s.check("遥控器方向键与确认键仍可驱动网页",
            count(h, r"\[WEB-NAV\] dir=") > nav_before
            and h.wait_log(r"\[WEB-CONFIRM\]|\[FIXTURE\] click=", 6))
    h.key("Escape", 1.5)
    s.check("遥控器返回键仍可返回网页历史",
            h.wait_log(r"\[WEB-BACK\] tab-\d+ goBack", 8)
            or h.wait_log(r"\[BROWSER-BACK\]", 8))

    slow_server.shutdown()
    slow_server.server_close()
    return True


def main():
    harness = BrowserHarness()
    ok, message = harness.start_display()
    if not ok:
        print(f"[SKIP] {message}")
        harness.cleanup()
        return 0
    harness.start_http()
    scenario = Scenario(harness)
    print("=" * 78)
    print("     Aetheris Browser · 导航与 WebView 生命周期稳定性回归")
    print("=" * 78)
    try:
        run(harness, scenario)
    finally:
        harness.cleanup()

    passed = sum(1 for _, ok, _ in scenario.results if ok)
    failed = len(scenario.results) - passed
    print("\n" + "-" * 78)
    print(f"  通过: {passed}   失败: {failed}")
    print("-" * 78)
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())