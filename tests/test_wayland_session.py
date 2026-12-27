#!/usr/bin/env python3
"""P0-L Wayland 会话/打包静态契约。

不启动图形会话，只验证源码与安装规则不会把旧 X11 重新变成正式入口：
  - Wayland 会话脚本的 QPA/session/DISPLAY/labwc 契约；
  - wayland-sessions 桌面项；
  - labwc 配置（无 Xwayland persistence、无 Openbox 主题依赖）；
  - CMake 安装 Wayland、不安装 xsessions/openbox/旧 systemd；
  - PKGBUILD 依赖不含 XWayland/Openbox/x11 工具。

真实运行验收在 P0-M 干净 Arch VM 执行。
"""
import os
import re
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SESSION = os.path.join(ROOT, "session", "wayland")
FAILURES = []


def check(cond, msg):
    if cond:
        print("PASS:", msg)
    else:
        print("FAIL:", msg)
        FAILURES.append(msg)


def read(path):
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def main():
    script = os.path.join(SESSION, "aetheris-wayland-session")
    check(os.path.isfile(script) and os.access(script, os.X_OK),
          "aetheris-wayland-session 存在且可执行")
    text = read(script)
    check('QT_QPA_PLATFORM="wayland"' in text, "会话固定 QT_QPA_PLATFORM=wayland")
    check('XDG_SESSION_TYPE="wayland"' in text, "会话固定 XDG_SESSION_TYPE=wayland")
    check("unset DISPLAY" in text, "会话清除 DISPLAY")
    check("unset DISPLAY XAUTHORITY" in text, "会话清除 XAUTHORITY")
    check("labwc" in text, "会话启动 labwc")
    check("AETHERIS_DATA_DIR" in text, "会话支持安装布局 /usr/share/aetheris")
    check("fcitx5/profile" in text, "会话支持首次 Fcitx profile")
    check("NameHasOwner" in text,
          "Fcitx 探测使用 NameHasOwner（不触发 D-Bus activation）")
    check("--method org.fcitx.Fcitx.Controller1.CurrentInputMethod" not in text,
          "Fcitx 探测不再调用会触发 activation 的方法")
    check('kill -KILL "$FCITX_PID"' in text,
          "Fcitx 清理具有有界 TERM 后的 KILL 兜底")
    check('QT_QPA_PLATFORM="xcb"' not in text, "会话不存在 xcb 平台回退")

    check("AETHERIS_WLR_RENDERER" in text, "会话解析 AETHERIS_WLR_RENDERER")
    check("AETHERIS_WLR_RENDERER_FALLBACK" in text,
          "会话解析 opt-in fallback")
    check("/etc/aetheris/wayland-session.conf" in text,
          "会话读取系统 renderer 配置")
    check("aetheris/wayland-session.conf" in text,
          "会话读取用户 renderer 配置")
    check("renderer_request=" in text and "renderer_effective=" in text,
          "会话输出 renderer 选择日志")
    check('start_labwc_attempt "pixman" 2' in text
          and 'RENDERER_SOFTWARE="true"' in text,
          "fallback 有第二次尝试与 software 标记")
    check("invalid renderer" in text and "exit 2" in text,
          "非法 renderer 在启动前 exit 2")
    check("removed stale socket/lock" in text and "wayland-0.lock" in text,
          "会话清理 stale socket/lock")
    check("renderD128" not in text,
          "会话不再使用 renderD128 启发式")
    check("unset WLR_BACKENDS WLR_RENDERER WAYLAND_DISPLAY" not in text,
          "独立模式不再无条件丢弃显式 renderer")
    check("WLR_BACKENDS=x11" not in text and "WLR_BACKENDS=\"x11\"" not in text,
          "会话不允许 X11 backend")

    main_cpp = read(os.path.join(ROOT, "main.cpp"))
    check('qputenv("QTWEBENGINE_DISABLE_SANDBOX"' not in main_cpp,
          "main.cpp 不自动关闭 QtWebEngine Sandbox")
    check('qputenv("QTWEBENGINE_CHROMIUM_FLAGS"' not in main_cpp,
          "main.cpp 不注入 Chromium 环境 flag")
    check("qunsetenv" not in main_cpp,
          "main.cpp 不通过 unset 掩盖沙箱关闭变量")

    guard_h = read(os.path.join(ROOT, "src", "security",
                                "webengine_sandbox_guard.h"))
    guard_cpp = read(os.path.join(ROOT, "src", "security",
                                  "webengine_sandbox_guard.cpp"))
    check('qEnvironmentVariableIsSet("QTWEBENGINE_DISABLE_SANDBOX")'
          in guard_cpp,
          "D-01 guard 检测 QTWEBENGINE_DISABLE_SANDBOX（存在即拒绝）")
    check("containsNoSandboxSwitch" in guard_cpp
          and 'QStringLiteral("--no-sandbox")' in guard_cpp,
          "D-01 guard 检测 Chromium --no-sandbox")
    check("timed out after" in guard_cpp and "SIGKILL" in guard_cpp,
          "D-01 guard 具有有界超时并 kill 子进程")
    check("EINTR" in guard_cpp and "WNOHANG" in guard_cpp,
          "D-01 guard 对 waitpid 做 EINTR 重试与有界轮询")
    check("cannot fork sandbox probe" in guard_cpp,
          "D-01 guard 对 fork 失败 fail-closed")
    check("probeUserNamespace" in guard_h and "probeUserNamespace" in main_cpp,
          "产品在初始化前调用 D-01 user namespace 探测")
    check("checkSandboxEnvironment" in main_cpp,
          "产品在初始化前调用 D-01 环境变量拒绝逻辑")
    init_pos = main_cpp.find("QtWebEngineQuick::initialize()")
    env_pos = main_cpp.find("checkSandboxEnvironment()")
    probe_pos = main_cpp.find("probeUserNamespace()")
    check(init_pos != -1 and 0 <= env_pos < init_pos and 0 <= probe_pos < init_pos,
          "环境检查/沙箱探测顺序均早于 QtWebEngineQuick::initialize()")

    desktop = os.path.join(SESSION, "aetheris.desktop")
    dtext = read(desktop)
    check("Type=Application" in dtext, "wayland 桌面项 Type=Application")
    check("Exec=/usr/bin/aetheris-wayland-session" in dtext,
          "wayland 桌面项 Exec 指向 Wayland 会话")
    check("DesktopNames=Aetheris" in dtext, "wayland 桌面项 DesktopNames=Aetheris")

    rc = os.path.join(SESSION, "labwc", "rc.xml")
    tree = ET.parse(rc)
    root = tree.getroot()
    flat = ET.tostring(root, encoding="unicode")
    check("xwaylandPersistence>no<" in flat, "labwc 配置 xwaylandPersistence=no")
    check("Clearlooks" not in flat, "labwc 配置不再依赖 Openbox Clearlooks 主题")
    check("appAetherisLoran" in flat, "labwc 配置包含 Shell window rule")

    cmake = read(os.path.join(ROOT, "CMakeLists.txt"))
    check("DESTINATION ${CMAKE_INSTALL_DATADIR}/wayland-sessions" in cmake,
          "CMake 安装 wayland-sessions")
    check("DESTINATION ${CMAKE_INSTALL_DATADIR}/xsessions" not in cmake,
          "CMake 不再安装 xsessions")
    check("session/openbox-rc.xml\n    DESTINATION" not in cmake,
          "CMake 不再安装 Openbox 配置")
    check("systemd/aetheris-shell.service\n    DESTINATION" not in cmake,
          "CMake 不再安装旧 X11 systemd unit")
    check("session/aetheris-session\n    session/aetheris-loran" not in cmake,
          "CMake 不再安装旧 aetheris-session 入口")
    check("PATTERN \"test_*\" EXCLUDE" in cmake,
          "CMake 排除 backend 测试文件")

    pkgbuild = read(os.path.join(ROOT, "packaging", "arch", "PKGBUILD"))
    check("pkgver=0.9.0alpha1" in pkgbuild, "PKGBUILD 使用 0.9.0alpha1")
    check("install=aetheris-loran.install" in pkgbuild, "PKGBUILD 声明安装钩子")
    for bad in ("'openbox'", "'wmctrl'", "'xdotool'", "'xorg-xrandr'",
                "'xorg-xset'", "'xorg-xwayland'"):
        check(bad not in pkgbuild, f"PKGBUILD 不依赖 {bad}")
    for good in ("'labwc'", "'wayland'", "'qt6-wayland'", "'pipewire-pulse'",
                 "'qt6-multimedia-ffmpeg'", "'xdg-utils'", "'wlr-randr'"):
        check(good in pkgbuild, f"PKGBUILD 依赖 {good}")
    check(os.path.isfile(os.path.join(ROOT, "packaging", "arch", "aetheris-loran.install")),
          "安装钩子文件存在")

    if FAILURES:
        print(f"RESULT: FAIL ({len(FAILURES)} 项)")
        return 1
    print("RESULT: PASS（P0-L Wayland 会话/打包静态契约）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
