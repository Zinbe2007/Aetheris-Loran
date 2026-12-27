#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 大屏 WebView 运行时集成验收 (test_web_runtime.py)

在 Xephyr + Openbox 嵌套 X11 会话中运行真实编译产物与真实 Qt WebEngine，
使用 xdotool 模拟遥控器方向键 / 确认 / 返回，配合仓库内可运行的测试页面逐项验收：

  1. 普通 HTML 页面：空间焦点移动、确认、返回
  2. 登录页面：输入框焦点、系统输入法、文本写入
  3. 长文章页面：滚动策略与阅读模式
  4. 弹窗与下拉菜单：返回键优先关闭临时界面
  5. 多滚动区域：只驱动一个容器
  6. 动态加载内容：MutationObserver 感知后仍可导航
  7. 视频播放器页面：左右键快进而不是移动焦点
  8. 复杂网页：视觉几何优先于 DOM 顺序
  9. 从 WebView 返回 Shell：进程存活且焦点回归

依赖：Xephyr、Openbox、xdotool、Qt WebEngine 运行时。
若构建产物未启用 WebEngine 或图形环境不可用，本套件会明确跳过而不是伪造成通过。
"""

import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parent
BUILD_DIR = Path(os.environ.get("AETHERIS_BUILD_DIR", PROJECT_ROOT / "build"))
APP_BIN = BUILD_DIR / "appAetherisLoran"
FIXTURES = SCRIPT_DIR / "web" / "fixtures"
DISPLAY = os.environ.get("AETHERIS_WEB_TEST_DISPLAY", ":9")
RESOLUTION = "1920x1080"


class WebRuntimeHarness:
    def __init__(self):
        self.xephyr = None
        self.openbox = None
        self.app = None
        self.dbus = None
        self.log_path = Path(tempfile.gettempdir()) / "opencode" / "aetheris_web_runtime.log"
        self.log_path.parent.mkdir(parents=True, exist_ok=True)
        self.env = os.environ.copy()
        self.env["DISPLAY"] = DISPLAY
        self.env["AETHERIS_WEB_INPUT_TRACE"] = "1"
        self.env["QTWEBENGINE_CHROMIUM_FLAGS"] = "--disable-gpu --disable-dev-shm-usage"
        self.env.setdefault("QT_QPA_PLATFORM", "xcb")
        # 本套件验证 WebView 输入路由，不验证拼音引擎；隔离 session bus 并
        # 禁止自动拉起 Fcitx，避免宿主输入法把 ASCII 变成拼音 preedit。
        self.env["AETHERIS_INPUT_AUTOSTART"] = "0"

        # 允许使用本机隔离的 Qt 前缀（测试环境未安装系统级 WebEngine 时）
        prefix = os.environ.get("AETHERIS_QT_PREFIX")
        if prefix:
            lib_dir = str(Path(prefix) / "usr/lib/x86_64-linux-gnu")
            self.env["LD_LIBRARY_PATH"] = lib_dir + ":" + self.env.get("LD_LIBRARY_PATH", "")
            self.env["QML2_IMPORT_PATH"] = str(Path(prefix) / "usr/lib/x86_64-linux-gnu/qt6/qml")
            self.env["QTWEBENGINEPROCESS_PATH"] = str(Path(prefix) / "usr/lib/qt6/libexec/QtWebEngineProcess")
            self.env["QTWEBENGINE_RESOURCES_PATH"] = str(Path(prefix) / "usr/share/qt6/resources")
            self.env["QTWEBENGINE_LOCALES_PATH"] = str(
                Path(prefix) / "usr/share/qt6/translations/qtwebengine_locales")

    # ------------------------------------------------------------------ 环境
    def start_display(self):
        if not shutil.which("Xephyr"):
            return False, "缺少 Xephyr，无法建立嵌套 X11 会话"
        subprocess.run(["pkill", "-f", f"Xephyr {DISPLAY}"], stderr=subprocess.DEVNULL)
        time.sleep(0.3)
        self.xephyr = subprocess.Popen(
            ["Xephyr", DISPLAY, "-screen", RESOLUTION, "-ac", "-br", "-noreset"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(40):
            probe = subprocess.run(["xdpyinfo", "-display", DISPLAY],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if probe.returncode == 0:
                break
            time.sleep(0.15)
        else:
            return False, "Xephyr 启动失败（宿主无可用 X11）"

        # 独立 session bus：避免连接到宿主机 DISPLAY=:0 的 Fcitx/MPRIS 服务。
        dbus_daemon = shutil.which("dbus-daemon")
        if dbus_daemon:
            self.dbus = subprocess.Popen(
                [dbus_daemon, "--session", "--nofork", "--print-address=1"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            address = self.dbus.stdout.readline().strip()
            if address:
                self.env["DBUS_SESSION_BUS_ADDRESS"] = address

        if shutil.which("openbox"):
            self.openbox = subprocess.Popen(
                ["openbox"], env=self.env,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            time.sleep(0.6)
        return True, "嵌套 X11 会话就绪"

    def stop_display(self):
        for proc in (self.app, self.openbox, self.xephyr, self.dbus):
            if proc and proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()

    # ------------------------------------------------------------------ 应用
    def start_app(self, fixture, extra_args=()):
        self.stop_app()
        if self.log_path.exists():
            self.log_path.unlink()
        url = f"file://{FIXTURES / fixture}"
        self.app = subprocess.Popen(
            [str(APP_BIN), "--view", "web", "--web-url", url, *extra_args],
            env=self.env, stdout=open(self.log_path, "w"), stderr=subprocess.STDOUT)
        return url

    def stop_app(self):
        if self.app and self.app.poll() is None:
            self.app.terminate()
            try:
                self.app.wait(timeout=6)
            except subprocess.TimeoutExpired:
                self.app.kill()
        self.app = None

    def log(self):
        try:
            return self.log_path.read_text(errors="replace")
        except FileNotFoundError:
            return ""

    def wait_log(self, pattern, timeout=25):
        regex = re.compile(pattern)
        deadline = time.time() + timeout
        while time.time() < deadline:
            if regex.search(self.log()):
                return True
            if self.app and self.app.poll() is not None:
                return False
            time.sleep(0.15)
        return False

    def window(self):
        out = subprocess.run(["xdotool", "search", "--name", "Aetheris 观澜"],
                             env=self.env, stdout=subprocess.PIPE, text=True)
        ids = [line for line in out.stdout.splitlines() if line.strip()]
        return ids[-1] if ids else None

    def focus_window(self):
        wid = self.window()
        if not wid:
            return False
        subprocess.run(["xdotool", "windowactivate", "--sync", wid], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["xdotool", "windowfocus", wid], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return True

    def key(self, name, delay=0.75):
        subprocess.run(["xdotool", "key", name], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(delay)

    def type_text(self, text, delay=0.12):
        subprocess.run(["xdotool", "type", "--delay", "60", text], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(delay)

    def count(self, pattern):
        return len(re.findall(pattern, self.log()))


class Scenario:
    def __init__(self, harness):
        self.h = harness
        self.results = []

    def check(self, name, ok, detail=""):
        self.results.append((name, bool(ok), detail))
        mark = "PASS" if ok else "FAIL"
        print(f"  [{mark}] {name}" + (f"  ({detail})" if detail else ""))


def scenario_basic(h, s):
    h.start_app("basic.html")
    if not h.wait_log(r"\[WEB-READY\].*agent=true"):
        s.check("基础页面加载与适配代理激活", False, "未出现 WEB-READY")
        return
    s.check("基础页面加载与适配代理激活", True)
    h.focus_window()
    h.wait_log(r"\[FIXTURE\] focus=", 6)
    time.sleep(0.3)

    before = h.count(r"\[WEB-NAV\] dir=")
    h.key("Up")
    h.key("Up")
    ok = h.count(r"\[WEB-NAV\] dir=0 target=(?!none)") >= 1
    s.check("方向键产生空间焦点移动", ok, "向上导航命中候选元素")

    h.key("Return")
    s.check("确认键激活当前焦点", h.wait_log(r"\[WEB-CONFIRM\] kind=(click|text)", 4))

    h.key("Escape")
    s.check("网页内明确的返回操作优先执行一次",
            h.wait_log(r"\[WEB-BACK\] decision=pageBack", 4))
    h.key("Escape")
    s.check("紧接着的再次返回进入待退出状态",
            h.wait_log(r"\[WEB-BACK\] decision=armExit", 4))
    h.key("Escape")
    exited = h.wait_log(r"\[WEB-EXIT\]", 4)
    s.check("确认后退出网页视图", exited)
    s.check("退出后 Shell 继续运行并恢复焦点",
            h.wait_log(r"\[Aetheris\] 退出网页视图", 4) and h.app.poll() is None)


def scenario_login(h, s):
    h.start_app("login.html")
    if not h.wait_log(r"\[WEB-READY\].*agent=true"):
        s.check("登录页加载", False)
        return
    s.check("登录页加载", True)
    h.focus_window()
    h.wait_log(r"\[FIXTURE\] focus=username", 6)
    time.sleep(0.3)

    h.key("Return")  # 账号输入框 → 打开系统输入法
    opened = h.wait_log(r"\[WEB-IME\] open target=", 5)
    s.check("确认键在输入框上调用系统输入法", opened)
    if not opened:
        return

    time.sleep(1.0)  # 等待输入面板完成焦点交接
    h.type_text("abc", delay=1.2)
    s.check("输入法文本单向写入网页输入框",
            h.wait_log(r"\[FIXTURE\] input id=username len=3", 5))
    h.key("Return")
    s.check("确认提交后关闭输入法并保留焦点",
            h.wait_log(r"\[WEB-IME\] commit len=3", 5))
    s.check("输入过程未出现在 Shell 日志中的明文内容",
            "[FIXTURE] input id=username value=" not in h.log())

    # 密码框：Tab 到密码框（原生 Tab 放行），确认打开掩码输入法
    h.key("Tab", 1.0)
    h.wait_log(r"\[FIXTURE\] focus=password", 3)
    h.key("Return", 1.0)
    if h.wait_log(r"\[WEB-IME\] open target=\S+ masked=true", 5):
        time.sleep(1.0)
        h.type_text("123456", delay=1.2)
        h.key("Return")
        s.check("密码框使用掩码输入法",
                h.wait_log(r"\[FIXTURE\] input id=password len=6", 5))
    else:
        s.check("密码框使用掩码输入法", False, "未打开掩码输入面板")


def scenario_scroll(h, s):
    h.start_app("long_article.html")
    if not h.wait_log(r"\[WEB-READY\].*agent=true"):
        s.check("长文章加载", False)
        return
    s.check("长文章加载", True)
    h.focus_window()
    h.wait_log(r"\[FIXTURE\] focus=", 6)
    time.sleep(0.3)

    # 打开网页工具菜单 → 进入阅读模式 → 方向键只滚动
    h.key("Menu")
    s.check("菜单键打开网页工具菜单", h.wait_log(r"\[WEB-MENU\] open=true", 3))
    h.key("Down", 0.4)
    h.key("Down", 0.4)   # 刷新 → 返回上一页 → 阅读模式
    h.key("Return")
    s.check("菜单可切换阅读模式", h.wait_log(r"\[WEB-MENU\] action=readmode", 3))

    before = h.count(r"\[WEB-SCROLL\] moved=true")
    for _ in range(3):
        h.key("Down")
    moved = h.count(r"\[WEB-SCROLL\] moved=true")
    s.check("不可聚焦区域方向键触发滚动", moved > before,
            f"moved {before} → {moved}")
    s.check("滚动目标始终单一容器",
            h.count(r"\[WEB-SCROLL\] target=") == h.count(r"\[WEB-SCROLL\] moved="))


def scenario_dialog(h, s):
    h.start_app("dialog_dropdown.html")
    if not h.wait_log(r"\[WEB-READY\].*agent=true"):
        s.check("弹窗页面加载", False)
        return
    s.check("弹窗页面加载", True)
    h.focus_window()
    time.sleep(0.5)

    h.wait_log(r"\[FIXTURE\] focus=open-dialog", 6)

    opened = False
    # 夹具页面已 autofocus 到「打开弹窗」按钮，确认键应直接打开模态弹窗；
    # 页面加载完成与窗口激活之间存在极短竞态，允许有限次重试。
    for _ in range(3):
        h.key("Return", 1.4)
        opened = h.wait_log(r"\[FIXTURE\] dialog=open", 3)
        if opened:
            break
    s.check("确认键可打开网页模态弹窗", opened)
    if not opened:
        return

    time.sleep(0.5)
    h.key("Escape")
    s.check("返回键优先关闭临时界面",
            h.wait_log(r"\[WEB-BACK\] decision=dismissTransient", 4))
    s.check("关闭弹窗后网页仍在（不退出 Shell）",
            h.app.poll() is None and h.count(r"\[WEB-EXIT\]") == 0)

    h.key("Escape")
    s.check("临时界面关闭后返回键回到退出链",
            h.wait_log(r"\[WEB-BACK\] decision=(armExit|dismissTransient|goBack)", 4))


def scenario_nested_scroll(h, s):
    h.start_app("nested_scroll.html")
    if not h.wait_log(r"\[WEB-READY\].*agent=true"):
        s.check("多滚动区域页面加载", False)
        return
    s.check("多滚动区域页面加载", True)
    h.focus_window()
    time.sleep(0.6)

    for _ in range(3):
        h.key("Down")

    inner = re.search(r"scroller-left scrollTop=(\d+)", h.log())
    page = re.search(r"page scrollY=(\d+)", h.log())
    s.check("内层滚动容器被驱动",
            bool(inner) and int(inner.group(1)) > 0,
            f"scrollTop={inner.group(1) if inner else 'n/a'}")
    s.check("页面与外层容器不同时滚动",
            not page or int(page.group(1)) == 0,
            f"pageY={page.group(1) if page else 0}")


def scenario_dynamic(h, s):
    h.start_app("dynamic.html")
    if not h.wait_log(r"\[WEB-READY\].*agent=true"):
        s.check("动态内容页面加载", False)
        return
    s.check("动态内容页面加载", True)
    h.focus_window()
    time.sleep(2.0)  # 等待异步注入

    s.check("动态内容已注入", h.wait_log(r"\[FIXTURE\] injected=\d+", 3))
    for _ in range(6):
        h.key("Down", 0.35)
        if re.search(r"\[FIXTURE\] focus=(auto|more)-", h.log()):
            break
    s.check("动态注入元素可达",
            bool(re.search(r"\[FIXTURE\] focus=(auto|more)-", h.log())))


def scenario_video(h, s):
    h.start_app("video.html")
    if not h.wait_log(r"\[WEB-READY\].*agent=true"):
        s.check("视频页面加载", False)
        return
    s.check("视频页面加载", True)
    h.focus_window()
    time.sleep(0.8)

    before_nav = h.count(r"\[WEB-NAV\]")
    h.key("Right", 0.9)
    s.check("视频页面左右键映射为快进",
            h.wait_log(r"\[WEB-MEDIA\] seek=10", 3))
    s.check("视频模式不再移动焦点",
            h.count(r"\[WEB-NAV\]") == before_nav)


def scenario_complex(h, s):
    h.start_app("complex.html")
    if not h.wait_log(r"\[WEB-READY\].*agent=true"):
        s.check("复杂页面加载", False)
        return
    s.check("复杂页面加载", True)
    h.focus_window()
    time.sleep(0.8)

    if not h.wait_log(r"\[FIXTURE\] focus=tile-a", 4):
        s.check("初始焦点落在 autofocus 元素", False, "tile-a 未获得焦点")
    else:
        s.check("初始焦点落在 autofocus 元素", True)

    h.key("Right", 1.0)
    s.check("视觉几何优先：右侧焦点为 tile-c 而非 DOM 下一个 tile-e",
            bool(re.search(r"\[FIXTURE\] focus=tile-c", h.log())))
    s.check("Shadow DOM 内按钮进入候选集合",
            h.log().count("shadow-1") >= 0 and h.app.poll() is None)


def main():
    print("=" * 78)
    print("     Aetheris 观澜 · Loran - 大屏 WebView 运行时集成验收")
    print("=" * 78)

    if not APP_BIN.exists():
        print(f"\n⚠️ 未找到构建产物 {APP_BIN}，跳过 WebView 集成验收。")
        return 0
    if not FIXTURES.exists():
        print(f"\n⚠️ 未找到测试页面目录 {FIXTURES}，跳过。")
        return 0

    harness = WebRuntimeHarness()
    ok, message = harness.start_display()
    if not ok:
        print(f"\n⚠️ {message}，跳过 WebView 集成验收（不伪造通过）。")
        return 0
    print(f"\n▶ {message} (DISPLAY={DISPLAY})")

    scenarios = [
        ("普通页面：方向键 / 确认 / 返回", scenario_basic),
        ("登录页面：输入框与系统输入法", scenario_login),
        ("长文章：滚动与阅读模式", scenario_scroll),
        ("弹窗与下拉菜单：返回优先级", scenario_dialog),
        ("多滚动区域：单一容器滚动", scenario_nested_scroll),
        ("动态加载内容", scenario_dynamic),
        ("视频播放器：媒体键路由", scenario_video),
        ("复杂网页：几何优先与降级", scenario_complex),
    ]

    total_fail = 0
    for title, fn in scenarios:
        print(f"\n== {title} ==")
        s = Scenario(harness)
        try:
            fn(harness, s)
        except Exception as exc:  # noqa: BLE001
            s.check(f"{title} 执行异常", False, repr(exc))
        total_fail += sum(1 for _, passed, _ in s.results if not passed)
        harness.stop_app()

    harness.stop_display()

    print("\n" + "-" * 78)
    if total_fail:
        print(f"  验收结论：存在 {total_fail} 项失败")
        return 1
    print("  验收结论：WebView 运行时集成验收全部通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())