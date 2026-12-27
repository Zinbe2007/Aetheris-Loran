#!/usr/bin/env python3
"""Arch Linux 原生打包验收（P0-L Wayland）。

验证 packaging/arch/PKGBUILD 可解析，并在已运行 makepkg 时检查：
  - 运行时依赖是 Wayland 核心，不含 XWayland/Openbox/x11 工具；
  - 包内容只包含 Wayland 正式会话入口，不夹带旧 X11/Android 系统文件；
  - 包元数据/安装钩子/后端文件干净。

注意：真实的 pacman 安装/升级/卸载需要 root；在 P0-M 干净 Arch VM 执行。
本脚本在无 root 环境只做 PKGBUILD/包内容静态验收。
"""
import glob
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARCH_DIR = os.path.join(ROOT, "packaging", "arch")
PKGBUILD = os.path.join(ARCH_DIR, "PKGBUILD")


def fail(msg):
    print("FAIL:", msg)
    return 1


def main():
    if not (shutil.which("pacman") and shutil.which("makepkg")):
        print("SKIP: 非 Arch 环境（缺少 pacman/makepkg）")
        return 0
    if not os.path.isfile(PKGBUILD):
        return fail("缺少 packaging/arch/PKGBUILD")

    proc = subprocess.run(["makepkg", "--printsrcinfo"], cwd=ARCH_DIR,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if proc.returncode != 0:
        return fail("makepkg --printsrcinfo 失败:\n" + proc.stdout[-2000:])
    srcinfo = proc.stdout
    print("PASS: PKGBUILD 可解析")

    required_deps = [
        "qt6-base", "qt6-declarative", "qt6-webengine", "qt6-webchannel",
        "qt6-multimedia", "qt6-multimedia-ffmpeg", "qt6-svg", "qt6-wayland",
        "mpv", "nodejs", "libpulse", "pipewire-pulse", "wireplumber",
        "networkmanager", "fcitx5", "fcitx5-chinese-addons",
        "labwc", "wayland", "wlr-randr", "xdg-utils", "udisks2",
    ]
    missing = [d for d in required_deps if ("depends = " + d) not in srcinfo]
    if missing:
        return fail("PKGBUILD 缺少 Wayland 运行时依赖: " + ", ".join(missing))
    print("PASS: Arch Wayland 运行时依赖声明完整")

    forbidden_deps = [
        "openbox", "wmctrl", "xdotool", "xorg-xrandr", "xorg-xset",
        "xorg-xwayland",
    ]
    bad_deps = [d for d in forbidden_deps if ("depends = " + d) in srcinfo]
    if bad_deps:
        return fail("PKGBUILD 仍依赖 X11/XWayland 包: " + ", ".join(bad_deps))
    print("PASS: 无 XWayland/Openbox/x11 工具运行时依赖")

    if "pkgver = 0.9.0alpha1" not in srcinfo:
        return fail("PKGBUILD 版本不是 0.9.0alpha1")
    if "install = aetheris-loran.install" not in srcinfo:
        return fail("PKGBUILD 缺少 install 钩子")
    print("PASS: 0.9.0alpha1 与安装钩子声明正确")

    packages = glob.glob(os.path.join(ARCH_DIR, "aetheris-loran-0.9.0alpha1-*.pkg.tar.zst"))
    if not packages:
        print("SKIP: 尚未 makepkg 0.9.0alpha1（包内容检查跳过；PKGBUILD 已验证）")
        return 0

    package = max(packages, key=os.path.getmtime)
    listing = subprocess.run(["bsdtar", "-tf", package],
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if listing.returncode != 0:
        return fail("无法读取 Arch 包: " + listing.stdout[-800:])
    files = set(listing.stdout.splitlines())

    required = [
        "usr/bin/appAetherisLoran",
        "usr/bin/aetheris-loran",
        "usr/bin/aetheris-wayland-session",
        "usr/share/wayland-sessions/aetheris.desktop",
        "usr/share/aetheris/labwc/rc.xml",
        "usr/share/aetheris/fcitx5/profile",
        "usr/share/aetheris/backend/daemon.js",
        "usr/share/aetheris/backend/library_sync.js",
        "usr/share/aetheris/backend/cdp_controller.js",
        "usr/lib/udev/rules.d/70-aetheris-gamepad.rules",
    ]
    missing = [f for f in required if f not in files]
    if missing:
        return fail("Arch 包缺少 Wayland 关键文件: " + ", ".join(missing))
    print("PASS: Arch 包 Wayland 关键文件完整")

    forbidden = [
        "usr/bin/aetheris-session",
        "usr/share/xsessions/aetheris.desktop",
        "etc/xdg/aetheris/openbox-rc.xml",
        "usr/bin/aetheris-androidd",
        "usr/libexec/aetheris/aetheris-android-helper",
        "usr/lib/udev/rules.d/71-aetheris-android-input.rules",
        "usr/share/dbus-1/system-services/io.aetheris.AndroidHelper1.service",
        "usr/lib/systemd/user/aetheris-shell.service",
        "usr/share/aetheris/scripts/setup-input-engine.sh",
        "usr/share/aetheris/backend/test_client.py",
    ]
    bad = [f for f in forbidden if f in files]
    if bad:
        return fail("Arch 包仍夹带旧 X11/Android/测试文件: " + ", ".join(bad))
    print("PASS: 包内无旧 X11/Android/测试文件")

    bad = [f for f in files if "/node_modules/" in f or f.startswith("usr/share/aetheris/imports/")]
    if bad:
        return fail("Arch 包夹带了不应发布的文件: " + ", ".join(bad[:5]))
    print("PASS: 未夹带 node_modules / 测试 fixture 模块")

    info = subprocess.run(["pacman", "-Qip", package],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if info.returncode != 0:
        return fail("pacman -Qip 读取包元数据失败")
    if "0.9.0alpha1" not in info.stdout:
        return fail("包元数据版本不是 0.9.0alpha1")
    print("PASS: pacman 包元数据可读且版本正确")

    print("RESULT: PASS（Arch Wayland 原生包静态验收）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
