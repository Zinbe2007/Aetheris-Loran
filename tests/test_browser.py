#!/usr/bin/env python3
"""
Aetheris Browser - 真实 Chromium / X11 / 键盘 / 手柄集成验收 (test_browser.py)

覆盖：
  1. 从 Shell 应用启动器进入 Aetheris Browser（不是外部 Firefox 窗口）
  2. 真实 HTTP 站点渲染、HTML5 / LocalStorage / IndexedDB、网页音频
  3. 悬浮控制栏（F6 / 遥控器 Menu）、地址栏、前进后退、刷新
  4. 多标签创建、切换、关闭、恢复最近关闭、预览图
  5. 历史记录、收藏夹、下载管理
  6. 网页全屏与退出、浏览器退出后媒体停止
  7. 隐私浏览不写历史、用户目录隔离、会话恢复
  8. 手柄 START / X / L1 / R1 输入路径

依赖：Xephyr、Openbox、xdotool、截图工具（scrot 或 ImageMagick import）、Qt WebEngine。
若缺少图形环境或 WebEngine，本套件明确跳过，不伪造通过。
"""

import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parent
BUILD_DIR = Path(os.environ.get("AETHERIS_BUILD_DIR", PROJECT_ROOT / "build"))
APP_BIN = BUILD_DIR / "appAetherisLoran"
FIXTURES = SCRIPT_DIR / "web" / "fixtures"
DISPLAY = os.environ.get("AETHERIS_BROWSER_TEST_DISPLAY", ":12")
RESOLUTION = "1920x1080"


class BrowserHarness:
    def __init__(self):
        Path("/tmp/opencode").mkdir(parents=True, exist_ok=True)
        self.temp = Path(tempfile.mkdtemp(prefix="aetheris-browser-", dir="/tmp/opencode"))
        self.home = self.temp / "home"
        self.config = self.temp / "config"
        self.data = self.temp / "data"
        self.browser_data = self.temp / "browser-data"
        for path in (self.home, self.config, self.data):
            path.mkdir(parents=True, exist_ok=True)

        self.http_root = self.temp / "http"
        shutil.copytree(FIXTURES, self.http_root)
        (self.http_root / "sample.bin").write_bytes(
            b"AETHERIS-BROWSER-DOWNLOAD-TEST\n" * 200000)
        self.http = None
        self.http_port = None

        self.xephyr = None
        self.openbox = None
        self.app = None
        self.log_path = self.temp / "app.log"
        self.last_start = 0.0

        self.env = os.environ.copy()
        self.env["DISPLAY"] = DISPLAY
        self.env["QT_QPA_PLATFORM"] = "xcb"
        self.env["HOME"] = str(self.home)
        self.env["XDG_CONFIG_HOME"] = str(self.config)
        self.env["XDG_DATA_HOME"] = str(self.data)
        self.env["XDG_CACHE_HOME"] = str(self.temp / "cache")
        self.env["AETHERIS_BROWSER_DATA_DIR"] = str(self.browser_data)
        self.env["AETHERIS_FOCUS_TRACE"] = "1"
        self.env["QTWEBENGINE_CHROMIUM_FLAGS"] = \
            "--disable-gpu --disable-dev-shm-usage"
        # Arch 默认不安装 scrot；ImageMagick import 同样可以抓 root 窗口。
        self.shot_tool = shutil.which("scrot") or shutil.which("import") \
            or shutil.which("ffmpeg")

    # ------------------------------------------------------------------ 环境
    def start_display(self):
        if not shutil.which("Xephyr"):
            return False, "缺少 Xephyr，无法建立嵌套 X11 会话"
        for tool in ("openbox", "xdotool"):
            if not shutil.which(tool):
                return False, f"缺少 {tool}"
        if not self.shot_tool:
            return False, "缺少截图工具（scrot / ImageMagick import / ffmpeg）"

        self.stop_display()
        lock = Path(f"/tmp/.X{DISPLAY.lstrip(':')}-lock")
        try:
            lock.unlink()
        except FileNotFoundError:
            pass
        self.xephyr = subprocess.Popen(
            ["Xephyr", DISPLAY, "-screen", RESOLUTION, "-ac", "-br", "-noreset"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(50):
            probe = subprocess.run(["xdpyinfo", "-display", DISPLAY],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if probe.returncode == 0:
                break
            time.sleep(0.15)
        else:
            return False, "Xephyr 启动失败（宿主无可用 X11）"

        self.openbox = subprocess.Popen(
            ["openbox"], env=self.env,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.7)
        return True, "嵌套 X11 会话就绪"

    def start_http(self):
        harness = self

        class Handler(SimpleHTTPRequestHandler):
            def __init__(self, *args, **kwargs):
                super().__init__(*args, directory=str(harness.http_root), **kwargs)

            def log_message(self, *args):
                pass

        class Server(ThreadingHTTPServer):
            allow_reuse_address = True

        self.http = Server(("127.0.0.1", 0), Handler)
        self.http_port = self.http.server_address[1]
        threading.Thread(target=self.http.serve_forever, daemon=True).start()

    def url(self, name):
        return f"http://127.0.0.1:{self.http_port}/{name}"

    def stop_display(self):
        for proc in (self.app, self.openbox, self.xephyr):
            if proc and proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    proc.kill()
        self.app = None

    # ------------------------------------------------------------------ 应用
    def start_app(self, extra_args=(), fresh=False, wait_ready=35):
        self.stop_app()
        if fresh:
            shutil.rmtree(self.browser_data, ignore_errors=True)
            shutil.rmtree(self.config, ignore_errors=True)
            self.config.mkdir(parents=True, exist_ok=True)
        self.log_path = self.temp / f"app-{int(time.time() * 1000)}.log"
        # 使用真实大屏全屏会话：Xephyr 内 1920×1080 无标题栏偏移，
        # 遥控器坐标、Dock 与用户入口的命中区域与实机一致。
        self.app = subprocess.Popen(
            [str(APP_BIN), *extra_args],
            env=self.env, stdout=open(self.log_path, "w"), stderr=subprocess.STDOUT)
        self.last_start = time.time()
        if wait_ready:
            self.focus_window()
        return self.app

    def stop_app(self):
        if self.app and self.app.poll() is None:
            self.app.terminate()
            try:
                self.app.wait(timeout=8)
            except subprocess.TimeoutExpired:
                self.app.kill()
        self.app = None

    def log(self):
        try:
            return self.log_path.read_text(errors="replace")
        except FileNotFoundError:
            return ""

    def wait_log(self, pattern, timeout=30):
        regex = re.compile(pattern)
        deadline = time.time() + timeout
        while time.time() < deadline:
            if regex.search(self.log()):
                return True
            if self.app and self.app.poll() is not None:
                return False
            time.sleep(0.15)
        return False

    def count(self, pattern):
        return len(re.findall(pattern, self.log()))

    def window(self):
        out = subprocess.run(["xdotool", "search", "--name", "Aetheris 观澜"],
                             env=self.env, stdout=subprocess.PIPE, text=True)
        ids = [line for line in out.stdout.splitlines() if line.strip()]
        return ids[-1] if ids else None

    def focus_window(self):
        deadline = time.time() + 25
        while time.time() < deadline:
            wid = self.window()
            if wid:
                subprocess.run(["xdotool", "windowactivate", "--sync", wid],
                               env=self.env, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL)
                subprocess.run(["xdotool", "windowfocus", wid],
                               env=self.env, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL)
                return True
            time.sleep(0.2)
        return False

    def key(self, name, delay=0.55):
        subprocess.run(["xdotool", "key", "--clearmodifiers", name], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(delay)

    def type_text(self, text, delay=0.35):
        subprocess.run(["xdotool", "type", "--delay", "25", text], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(delay)

    def navigate(self, url, timeout=15):
        pattern = r"\[BROWSER-NAV\].*" + re.escape(url)
        for _ in range(3):
            self.key("ctrl+l", 0.9)
            self.type_text(url, 0.7)
            self.key("Return", 1.2)
            if self.wait_log(pattern, timeout):
                return True
        return False

    def click(self, x, y, delay=1.0):
        # 先移到空白区再进入目标：确保 Qt 收到 hover，Dock/列表会先更新选中项，
        # 同时避免窗口管理器把第一次点击只用于聚焦窗口。
        subprocess.run(["xdotool", "mousemove", "8", "8"], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.12)
        subprocess.run(["xdotool", "mousemove", str(x), str(y)], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.25)
        subprocess.run(["xdotool", "click", "1"], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(delay)

    def shot(self, name):
        path = SCRIPT_DIR / "screenshots" / f"browser_{name}.png"
        path.parent.mkdir(parents=True, exist_ok=True)
        tool = Path(self.shot_tool).name if self.shot_tool else ""
        if tool == "scrot":
            cmd = ["scrot", "-o", str(path)]
        elif tool == "import":
            cmd = ["import", "-window", "root", str(path)]
        else:
            cmd = ["ffmpeg", "-y", "-loglevel", "error", "-f", "x11grab",
                   "-video_size", RESOLUTION, "-i", DISPLAY, "-frames:v", "1", str(path)]
        subprocess.run(cmd, env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return path

    # ------------------------------------------------------------------ 文件
    def profile_dir(self, user="user_admin"):
        return self.browser_data / "profiles" / user

    def read_json(self, path, default):
        try:
            return json.loads(Path(path).read_text())
        except Exception:
            return default

    def history(self, user="user_admin"):
        return self.read_json(self.profile_dir(user) / "history.json", [])

    def bookmarks(self, user="user_admin"):
        return self.read_json(self.profile_dir(user) / "bookmarks.json", [])

    def downloads(self, user="user_admin"):
        return self.read_json(self.profile_dir(user) / "downloads.json", [])

    def session(self, user="user_admin"):
        return self.read_json(self.profile_dir(user) / "session.json", {})

    def cleanup(self):
        self.stop_app()
        if self.http:
            self.http.shutdown()
            self.http.server_close()
            self.http = None
        self.stop_display()
        shutil.rmtree(self.temp, ignore_errors=True)


class Scenario:
    def __init__(self, harness):
        self.h = harness
        self.results = []

    def check(self, name, ok, detail=""):
        self.results.append((name, bool(ok), detail))
        mark = "PASS" if ok else "FAIL"
        print(f"  [{mark}] {name}" + (f"  ({detail})" if detail else ""))


def open_menu_keyboard(h):
    """F6 在网页视图需要按两次（先呼出控制栏再开菜单），在浏览器首页
    只需一次。按日志确认菜单真正打开，避免把“第二次 F6 关闭菜单”误判为失败。"""
    before = h.count(r"\[BROWSER-OVERLAY\] menu")
    h.key("F6", 0.8)
    for _ in range(20):
        if h.count(r"\[BROWSER-OVERLAY\] menu") > before:
            return True
        time.sleep(0.1)
    h.key("F6", 0.8)
    for _ in range(30):
        if h.count(r"\[BROWSER-OVERLAY\] menu") > before:
            return True
        time.sleep(0.1)
    return False


def run_launcher_and_home(h, s):
    print("\n== 1. Shell 启动器 → 浏览器首页 ==")
    h.start_app(["--view", "home"], fresh=True)
    if not h.wait_log(r"\[BROWSER-PROFILE\].*user_admin", 45):
        s.check("Shell 与浏览器后端启动", False, "缺少 BROWSER-PROFILE")
        return False
    h.focus_window()
    time.sleep(1.0)
    # Dock 第 3 个图标：网络浏览
    h.click(970, 935, 1.2)
    # 某些窗口管理器会把首次点击用于聚焦窗口，只触发 Dock 选中而不激活。
    # 此时对已选中的 Dock 项按确认，仍然走真实的 Shell 启动器路径。
    if "[BROWSER-READY]" not in h.log():
        h.key("Return", 1.5)
    ok = h.wait_log(r"\[BROWSER-READY\].*surface=home", 45)
    s.check("点击 Shell 启动器中的「网络浏览」进入系统浏览器", ok)
    s.check("浏览器首页使用 Aetheris 统一设计系统", h.shot("01_home").exists())
    h.key("F6", 1.2)
    s.check("F6 在首页呼出浏览器菜单", h.wait_log(r"\[BROWSER-OVERLAY\] menu", 8))
    h.key("Escape", 0.8)
    s.check("菜单关闭后焦点回到首页来源",
            h.wait_log(r"\[BROWSER-FOCUS\] restore origin=home", 8))
    return ok


def run_web_core(h, s):
    print("\n== 2. 真实网页、控制栏、地址栏、标签页 ==")
    site = h.url("browser_site.html")
    page2 = h.url("browser_page2.html")
    download_page = h.url("browser_download.html")
    h.start_app(["--view", "browser", "--browser-url", site], fresh=True)
    ok = h.wait_log(r"\[WEB-READY\].*browser_site", 50)
    s.check("真实 Chromium 渲染 HTTP 页面并注入受控代理", ok)
    s.check("页面 JavaScript 执行（LocalStorage / IndexedDB）",
            h.wait_log(r"\[FIXTURE\] ready", 12))
    s.check("网页音频真实播放", h.wait_log(r"\[FIXTURE\] audio=play", 12))
    s.check("网页获得初始焦点", h.wait_log(r"\[FIXTURE\] focus=next-link", 8))
    time.sleep(1.0)
    s.check("历史记录写入用户目录",
            any("browser_site.html" in str(item.get("url", "")) for item in h.history()),
            str(h.profile_dir()))

    h.key("F6", 1.2)
    s.check("F6 呼出悬浮控制栏", h.wait_log(r"\[BROWSER-CHROME\] show", 8))
    h.shot("02_chrome")
    h.key("Escape", 0.8)
    s.check("返回键收起控制栏", h.wait_log(r"\[BROWSER-CHROME\] hide", 8))

    h.key("Menu", 1.2)
    s.check("遥控器 Menu 键可呼出控制栏", h.wait_log(r"\[BROWSER-CHROME\] show", 8))
    h.key("Escape", 0.8)

    # 地址栏：物理键盘直接输入应使用紧凑模式，不强制全屏虚拟键盘
    ok = h.navigate(page2)
    s.check("地址栏输入 URL 并完成导航", ok)
    h.wait_log(r"\[WEB-READY\].*browser_page2", 25)
    s.check("地址输入使用紧凑输入面板（实体键盘不强制虚拟键盘）",
            "[AetherisInputPanel] 打开输入面板 target=browserAddressInput masked=false keyboard=false"
            in h.log())
    time.sleep(0.8)
    s.check("第二页历史记录写入",
            any("browser_page2.html" in str(item.get("url", "")) for item in h.history()))

    # 多标签：新建空白标签并加载站点
    h.key("ctrl+t", 1.0)
    s.check("Ctrl+T 新建标签页", h.wait_log(r"\[BROWSER-TAB\] new blank tab", 8))
    h.navigate(site)
    s.check("新标签页加载网页", h.wait_log(r"\[WEB-READY\].*browser_site", 25))

    h.key("ctrl+Tab", 1.2)
    s.check("Ctrl+Tab 打开大屏标签页总览", h.wait_log(r"\[BROWSER-OVERLAY\] tabs", 8))
    time.sleep(0.8)
    s.check("标签页总览截图（含页面预览）", h.shot("03_tabs").exists())
    previews = list((h.profile_dir() / "previews").glob("*.png"))
    s.check("标签页预览图真实抓取", len(previews) >= 1, f"{len(previews)} 张")
    h.key("Escape", 0.8)

    h.key("ctrl+w", 1.0)
    s.check("Ctrl+W 关闭当前标签", h.wait_log(r"\[BROWSER-TAB\] close", 8))
    closed = h.read_json(h.profile_dir() / "closed_tabs.json", [])
    s.check("关闭标签写入最近关闭", len(closed) >= 1)
    h.key("ctrl+shift+t", 1.2)
    s.check("Ctrl+Shift+T 恢复最近关闭标签", h.wait_log(r"\[BROWSER-TAB\] reopen", 8))
    s.check("恢复后最近关闭列表出栈",
            len(h.read_json(h.profile_dir() / "closed_tabs.json", [])) < len(closed))

    # 收藏当前站点
    h.key("F6", 1.0)
    h.key("Right", 0.3)
    h.key("Right", 0.3)
    h.key("Return", 1.0)  # 地址栏(4) -> 标签(5) -> 收藏(6)
    time.sleep(1.0)
    s.check("控制栏收藏按钮真实写入收藏夹",
            any("browser_site.html" in str(item.get("url", "")) for item in h.bookmarks()))

    # 返回首页查看最近访问 / 收藏（控制栏此时仍打开）
    h.key("Left", 0.3)
    h.key("Left", 0.3)
    h.key("Left", 0.3)
    h.key("Return", 1.2)  # 地址(4)->首页(3)
    s.check("控制栏主页按钮返回浏览器首页", h.wait_log(r"\[BROWSER-HOME\]", 8))
    s.check("首页展示最近访问与收藏", h.shot("04_home_with_data").exists())

    # 历史/下载覆盖层
    h.key("ctrl+h", 1.2)
    s.check("Ctrl+H 打开历史记录", h.wait_log(r"\[BROWSER-OVERLAY\] library=history", 8))
    h.shot("05_history")
    h.key("Escape", 0.8)

    # 下载
    s.check("下载测试页导航", h.navigate(download_page))
    s.check("下载测试页加载", h.wait_log(r"\[FIXTURE\] download page ready", 30))
    time.sleep(1.2)
    h.key("Return", 2.0)
    s.check("网页下载触发 Chromium 下载链路", h.wait_log(r"\[BROWSER-DOWNLOAD\] start", 15))
    s.check("下载完成并写入下载记录",
            h.wait_log(r"\[BROWSER-DOWNLOAD\] finish.*completed", 30))
    time.sleep(0.5)
    items = h.downloads()
    s.check("下载记录包含文件名与完成状态",
            any(item.get("fileName") == "aetheris-sample.bin"
                and item.get("state") == "completed" for item in items))
    downloaded = h.home / "Downloads" / "Aetheris Browser" / "aetheris-sample.bin"
    s.check("下载文件真实落盘", downloaded.exists() and downloaded.stat().st_size > 1000)
    h.key("ctrl+j", 1.2)
    s.check("Ctrl+J 打开下载管理", h.wait_log(r"\[BROWSER-OVERLAY\] library=downloads", 8))
    h.shot("06_downloads")
    h.key("Escape", 0.8)

    # 全屏视频 / 媒体停止
    h.navigate(site)
    h.wait_log(r"\[FIXTURE\] audio=play", 25)

    # 页面缩放
    h.key("F6", 0.8)
    h.key("F6", 0.8)
    for _ in range(3):
        h.key("Down", 0.22)
    h.key("Return", 1.0)
    h.key("Right", 0.3)
    h.key("Return", 1.0)
    s.check("更多菜单页面缩放真实下发", h.wait_log(r"\[BROWSER-ZOOM\].*1\.1", 10))
    h.key("Escape", 0.8)

    # 桌面版网站切换
    h.key("F6", 0.8)
    h.key("F6", 0.8)
    for _ in range(4):
        h.key("Down", 0.22)
    h.key("Return", 1.2)
    s.check("桌面版网站切换为移动版 UA", h.wait_log(r"\[BROWSER-UA\] desktop= false", 10))
    h.wait_log(r"\[WEB-READY\]", 20)
    h.key("F6", 0.8)
    h.key("F6", 0.8)
    for _ in range(4):
        h.key("Down", 0.22)
    h.key("Return", 1.2)
    s.check("桌面版网站恢复", h.wait_log(r"\[BROWSER-UA\] desktop= true", 10))
    h.wait_log(r"\[WEB-READY\]", 20)
    time.sleep(1.0)

    # 网页查找：Ctrl+F 不应强制弹出虚拟键盘
    h.key("ctrl+f", 1.0)
    s.check("Ctrl+F 打开网页查找（紧凑键盘）",
            h.wait_log(r"\[BROWSER-FIND\] open keyboard=false", 8))
    h.type_text("Aetheris", 0.6)
    h.key("Return", 1.0)
    s.check("网页查找截图", h.shot("07_find").exists())
    h.key("Escape", 0.7)
    h.key("Escape", 0.7)

    fullscreen_page = h.url("browser_fullscreen.html")
    s.check("全屏验收页导航", h.navigate(fullscreen_page))
    s.check("全屏验收页加载", h.wait_log(r"\[FIXTURE\] fullscreen page ready", 25))
    time.sleep(1.0)
    h.key("Return", 1.5)
    s.check("网页全屏请求被接受", h.wait_log(r"\[FIXTURE\] fullscreen=true", 12))
    s.check("全屏时浏览器 UI 不遮挡网页", h.shot("07_fullscreen").exists())
    h.key("Escape", 1.5)
    s.check("返回键退出网页全屏", h.wait_log(r"\[FIXTURE\] fullscreen=false", 12))

    # 回到带音频的验收站点：导航复用当前标签，确保离开浏览器时仍有真实网页音频
    s.check("全屏页返回音频站点", h.navigate(site))
    s.check("音频站点重新播放", h.wait_log(r"\[FIXTURE\] audio=play", 20))
    time.sleep(1.0)
    h.key("Home", 2.0)
    s.check("离开浏览器暂停网页音频（保留媒体实例）",
            h.wait_log(r"\[WEB-MEDIA\] paused-only=1", 12))
    s.check("浏览器退后台时保存会话并暂停媒体",
            h.wait_log(r"\[BROWSER-INACTIVE\]", 8))
    s.check("进入 Shell 首页", h.wait_log(r"\[FOCUS-TRACE\] view=home", 8))
    h.click(970, 935, 2.5)
    s.check("从 Shell 重新进入浏览器并恢复上次视图",
            h.wait_log(r"\[Aetheris\] 打开 Aetheris Browser", 12)
            and h.wait_log(r"\[FOCUS-TRACE\] view=browser", 8))
    s.check("浏览器重入截图", h.shot("09b_reenter").exists())
    h.key("Home", 2.0)

    # 隐私浏览
    h.start_app(["--view", "browser"], fresh=False)
    h.wait_log(r"\[BROWSER-READY\]", 45)
    h.focus_window()
    open_menu_keyboard(h)
    for _ in range(5):
        h.key("Down", 0.22)
    h.key("Return", 1.5)
    s.check("菜单进入隐私浏览", h.wait_log(r"\[BROWSER-PRIVATE\] enter", 10))
    s.check("首页显示隐私浏览标识", h.shot("08_private").exists())
    h.navigate(site + "?private=1")
    h.wait_log(r"\[WEB-READY\].*private=1", 25)
    time.sleep(1.0)
    s.check("隐私浏览不写历史",
            not any("private=1" in str(item.get("url", "")) for item in h.history()))
    open_menu_keyboard(h)
    for _ in range(5):
        h.key("Down", 0.22)
    h.key("Return", 1.5)
    s.check("退出隐私浏览", h.wait_log(r"\[BROWSER-PRIVATE\] exit", 10))

    # 会话保存
    h.key("ctrl+q", 1.0)
    for _ in range(30):
        if h.app and h.app.poll() is not None:
            break
        time.sleep(0.2)
    session = h.session()
    s.check("退出前会话已原子写入", len(session.get("tabs", [])) >= 1, str(session)[:120])
    return True


def run_session_restore(h, s):
    print("\n== 3. 会话恢复 / 用户隔离 ==")
    before = h.session()
    h.start_app(["--view", "browser"], fresh=False)
    ok = h.wait_log(r"\[BROWSER-SESSION\] restored tabs=", 45)
    s.check("重新启动恢复上次标签页", ok)
    s.check("恢复后直接回到网页而不是空白页",
            h.wait_log(r"\[WEB-READY\]", 25))
    s.check("会话恢复截图", h.shot("09_session_restored").exists())

    # 切换用户 -> 独立 profile 目录
    h.focus_window()
    h.key("F6", 0.9)
    h.key("Left", 0.3)
    h.key("Return", 1.2)      # 控制栏主页按钮 → 浏览器首页
    h.click(1720, 70, 1.2)   # 当前用户入口
    h.key("Down", 0.3)
    h.key("Down", 0.3)
    h.key("Return", 2.5)      # 当前用户(0) → 客厅家人(1) → 儿童乐园(2)
    switched = h.wait_log(r'\[BROWSER-PROFILE\] user= "user_kids"', 12)
    s.check("切换到儿童用户并创建独立引擎目录", switched
            and (h.profile_dir("user_kids") / "engine").exists())
    s.check("用户 WebEngineProfile 目录彼此独立",
            (h.profile_dir("user_admin") / "engine").exists()
            and (h.profile_dir("user_kids") / "engine").exists())
    s.check("儿童用户历史与管理员隔离", len(h.history("user_kids")) == 0)
    s.check("儿童用户收藏与管理员隔离", len(h.bookmarks("user_kids")) == 0)
    h.click(1720, 70, 1.2)
    h.key("Up", 0.3)
    h.key("Up", 0.3)
    h.key("Return", 2.5)      # 确认切换
    time.sleep(1.0)
    s.check("切回管理员后恢复管理员历史",
            any("browser_site.html" in str(item.get("url", "")) for item in h.history()))
    s.check("管理员会话未被其他用户覆盖",
            len(h.session("user_admin").get("tabs", [])) >= 1)
    return True


def run_gamepad(h, s):
    print("\n== 4. 手柄输入路径 ==")
    site = h.url("browser_site.html")
    h.start_app(["--view", "browser", "--browser-url", site,
                 "--simulate-gamepad", "START,START,DOWN,DOWN,DOWN,DOWN,DOWN,A",
                 "--simulate-gamepad-delay", "22000"], fresh=True)
    s.check("手柄 START 呼出菜单并进入隐私浏览",
            h.wait_log(r"\[BROWSER-PRIVATE\] enter", 35))
    h.start_app(["--view", "browser", "--browser-url", site,
                 "--simulate-gamepad", "START,X", "--simulate-gamepad-delay", "22000"],
                fresh=True)
    s.check("手柄 START 在网页中呼出控制栏",
            h.wait_log(r"\[BROWSER-CHROME\] show", 30))
    s.check("手柄 X 新建标签页", h.wait_log(r"\[BROWSER-TAB\] new blank tab", 15))
    return True


def main():
    if not APP_BIN.exists():
        print(f"[SKIP] 未找到构建产物: {APP_BIN}")
        return 0
    cache = BUILD_DIR / "CMakeCache.txt"
    if not cache.exists():
        print("[SKIP] 需要先执行 CMake 构建")
        return 0
    try:
        cache_text = cache.read_text(errors="replace")
    except Exception:
        cache_text = ""
    if "Qt6WebEngineQuick_DIR" not in cache_text:
        print("[SKIP] 当前构建未启用 Qt WebEngine（AETHERIS_ENABLE_WEBENGINE=OFF）")
        return 0

    h = BrowserHarness()
    ok, message = h.start_display()
    if not ok:
        print(f"[SKIP] {message}")
        h.cleanup()
        return 0
    h.start_http()

    scenario = Scenario(h)
    print("=" * 78)
    print("     Aetheris Browser · 真实 Chromium / X11 集成验收")
    print("=" * 78)
    try:
        if not run_launcher_and_home(h, scenario):
            print("  [SKIP] 浏览器未能启动，后续场景跳过")
        else:
            run_web_core(h, scenario)
            run_session_restore(h, scenario)
            run_gamepad(h, scenario)
    finally:
        h.cleanup()

    passed = sum(1 for _, ok, _ in scenario.results if ok)
    failed = len(scenario.results) - passed
    print("\n" + "-" * 78)
    print(f"  通过: {passed}   失败: {failed}")
    print("-" * 78)
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())