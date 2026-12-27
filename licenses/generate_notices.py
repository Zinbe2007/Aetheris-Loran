#!/usr/bin/env python3
"""
Aetheris 1.0.0 — 开源软件声明与字体授权清单生成器
================================================
从实际构建依赖（Cargo.toml / Cargo.lock、CMakeLists.txt、PKGBUILD）和系统包元数据生成 `licenses/notices.json`。

原则：
  1. 不把开发机/宿主机所有已安装软件误列为分发组件；
  2. 严格区分 Aetheris 自身、随产品分发的第三方开源组件、Rust crates、系统运行时依赖、开发/测试依赖；
  3. **MiSans 字体为免费商用授权（非开源），独立放入 `fontNotices`，不混入 `components` 开源软件列表；**
  4. 版本优先来自 Cargo.lock / pacman 实际查询（缺失时回退到已核验版本并标注来源）；
  5. 许可证正文放在 `licenses/texts/`，由运行时按 licenseId 读取。

用法：python3 licenses/generate_notices.py
"""
from __future__ import annotations

import json
import subprocess
import tomllib
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "licenses" / "notices.json"
CARGO_LOCK = ROOT / "Cargo.lock"
TEXTS_DIR = ROOT / "licenses" / "texts"

AETHERIS_REPO = "https://github.com/Zinbe2007/Aetheris-Loran"

CATEGORIES = {
    "aetheris": "Aetheris 自身代码",
    "distributed": "随产品分发的第三方开源组件",
    "rust": "Rust 直接依赖（静态链接至 Rust 服务二进制）",
    "runtime": "系统运行时依赖（发行版提供，不随 Aetheris 打包）",
    "build": "仅构建/开发使用（不随产品分发）",
    "test": "仅测试/验收使用（不随产品分发）",
}

FONT_CATEGORIES = {
    "font": "字体授权（免费商用，非开源）",
}

# id, name, pacman package, fallback version, SPDX license expression, licenseId,
# category, distributed, upstream URL, copyright
COMPONENTS = [
    # --- Aetheris 自身代码 ---
    ("aetheris-shell", "Aetheris 观澜 · Loran Shell", None, "1.0.0",
     "GPL-3.0-or-later", "GPL-3.0", "aetheris", True,
     AETHERIS_REPO, "Aetheris 项目贡献者"),
    ("aetheris-webdav", "Aetheris WebDAV 模块", None, "1.0.0",
     "GPL-3.0-or-later", "GPL-3.0", "aetheris", True,
     AETHERIS_REPO, "Aetheris 项目贡献者"),
    ("aetheris-rust-services", "Aetheris Rust 服务与插件系统", None, "1.0.0",
     "GPL-3.0-or-later", "GPL-3.0", "aetheris", True,
     AETHERIS_REPO, "Aetheris 项目贡献者"),

    # --- 随产品分发的第三方开源组件 ---
    ("material-icons", "Material Design Icons (Round)", None, "4.0.0",
     "Apache-2.0", "Apache-2.0", "distributed", True,
     "https://github.com/google/material-design-icons", "Google LLC"),

    # --- 系统运行时依赖（来自 packaging/arch/PKGBUILD 与 CMakeLists.txt） ---
    ("qt6-base", "Qt 6 Core / Gui / Network / DBus / Concurrent / OpenGL",
     "qt6-base", "6.12.1", "LGPL-3.0-only OR GPL-3.0-only", "LGPL-3.0", "runtime", False,
     "https://www.qt.io/", "The Qt Company Ltd. 及贡献者"),
    ("qt6-declarative", "Qt 6 Quick / QML", "qt6-declarative", "6.12.1",
     "LGPL-3.0-only OR GPL-3.0-only", "LGPL-3.0", "runtime", False,
     "https://www.qt.io/", "The Qt Company Ltd. 及贡献者"),
    ("qt6-multimedia", "Qt 6 Multimedia / FFmpeg 后端", "qt6-multimedia", "6.12.1",
     "LGPL-3.0-only OR GPL-3.0-only", "LGPL-3.0", "runtime", False,
     "https://www.qt.io/", "The Qt Company Ltd. 及贡献者"),
    ("qt6-webengine", "Qt 6 WebEngine / WebChannel（含 Chromium）",
     "qt6-webengine", "6.140.0", "LGPL-3.0-only AND BSD-3-Clause",
     "LGPL-3.0", "runtime", False, "https://www.qt.io/",
     "The Qt Company Ltd.、Chromium 项目及贡献者"),
    ("qt6-svg", "Qt 6 SVG", "qt6-svg", "6.12.1", "LGPL-3.0-only OR GPL-3.0-only", "LGPL-3.0",
     "runtime", False, "https://www.qt.io/", "The Qt Company Ltd. 及贡献者"),
    ("qt6-wayland", "Qt 6 Wayland", "qt6-wayland", "6.12.1", "LGPL-3.0-only OR GPL-3.0-only", "LGPL-3.0",
     "runtime", False, "https://www.qt.io/", "The Qt Company Ltd. 及贡献者"),
    ("layer-shell-qt", "LayerShellQt", "layer-shell-qt", "6.8.3",
     "GPL-2.0-or-later OR LGPL-2.0-or-later", "GPL-2.0", "runtime", False,
     "https://kde.org/plasma-desktop/", "KDE 贡献者"),
    ("wayland", "Wayland", "wayland", "1.26.0", "MIT", "MIT", "runtime", False,
     "https://wayland.freedesktop.org/", "Wayland 贡献者"),
    ("wlr-randr", "wlr-randr", "wlr-randr", "0.4.1", "MIT", "MIT", "runtime", False,
     "https://gitlab.freedesktop.org/emersion/wlr-randr", "Simon Ser 及贡献者"),
    ("libsodium", "libsodium", "libsodium", "1.0.22",
     "ISC", "ISC", "runtime", False, "https://github.com/jedisct1/libsodium",
     "Frank Denis 及贡献者"),
    ("libmpv", "mpv / libmpv", "mpv", "1:0.42.0", "GPL-2.0-or-later AND LGPL-2.1-or-later", "GPL-2.0",
     "runtime", False, "https://mpv.io/", "mpv 项目贡献者"),
    ("ffmpeg", "FFmpeg", "ffmpeg", "2:9.1", "GPL-3.0-only", "GPL-3.0",
     "runtime", False, "https://ffmpeg.org/", "FFmpeg 项目贡献者"),
    ("labwc", "labwc", "labwc", "0.20.3", "GPL-2.0-only", "GPL-2.0", "runtime", False,
     "https://github.com/labwc/labwc", "labwc 贡献者"),
    ("sddm", "SDDM", "sddm", "0.21.0", "GPL-2.0-or-later", "GPL-2.0", "runtime", False,
     "https://github.com/sddm/sddm", "SDDM 贡献者"),
    ("pipewire", "PipeWire", "pipewire", "1:1.6.12", "MIT AND LGPL-2.1-or-later", "MIT",
     "runtime", False, "https://pipewire.org/", "PipeWire 贡献者"),
    ("wireplumber", "WirePlumber", "wireplumber", "0.5.19", "MIT", "MIT",
     "runtime", False, "https://pipewire.pages.freedesktop.org/wireplumber/", "WirePlumber 贡献者"),
    ("networkmanager", "NetworkManager", "networkmanager", "1.58.1",
     "LGPL-2.1-or-later AND GPL-2.0-or-later", "LGPL-2.1", "runtime", False,
     "https://networkmanager.dev/", "NetworkManager 贡献者"),
    ("dbus", "D-Bus", "dbus", "1.16.4", "AFL-2.1 OR GPL-2.0-or-later", "GPL-2.0",
     "runtime", False, "https://www.freedesktop.org/wiki/Software/dbus/", "D-Bus 贡献者"),
    ("polkit", "Polkit", "polkit", "128", "LGPL-2.0-or-later", "LGPL-2.1",
     "runtime", False, "https://github.com/polkit-org/polkit", "Polkit 贡献者"),
    ("udisks2", "UDisks 2", "udisks2", "2.12.0", "GPL-2.0-or-later AND LGPL-2.0-or-later", "GPL-2.0",
     "runtime", False, "https://www.freedesktop.org/wiki/Software/udisks/", "UDisks 项目贡献者"),
    ("acl", "GNU ACL", "acl", "2.4.0", "LGPL-2.1-or-later AND GPL-2.0-or-later", "LGPL-2.1",
     "runtime", False, "https://savannah.nongnu.org/projects/acl", "ACL 项目贡献者"),
    ("fcitx5", "Fcitx 5", "fcitx5", "5.1.24", "LGPL-2.1-or-later", "LGPL-2.1",
     "runtime", False, "https://github.com/fcitx/fcitx5", "Fcitx 贡献者"),
    ("weston", "Weston（SDDM Wayland greeter kiosk）", "weston", "15.0.1",
     "MIT", "MIT", "runtime", False, "https://gitlab.freedesktop.org/wayland/weston",
     "Weston 贡献者"),
    ("qt5", "Qt 5（SDDM 回退 greeter 运行时）", "qt5-base", "5.15.19+kde+r97",
     "LGPL-3.0-only OR GPL-3.0-only", "LGPL-3.0", "runtime", False,
     "https://www.qt.io/", "The Qt Company Ltd. 及贡献者"),
    ("plymouth", "Plymouth（可选静默启动动画）", "plymouth", "系统可选安装",
     "GPL-2.0-or-later", "GPL-2.0", "runtime", False,
     "https://www.freedesktop.org/wiki/Software/Plymouth/", "Plymouth 项目贡献者"),
    ("chromium-external", "Chromium / Google Chrome（可选外部浏览器运行时）",
     None, "系统可选安装", "BSD-3-Clause（Chromium）；Chrome 为专有软件", "BSD-3-Clause",
     "runtime", False, "https://www.chromium.org/", "Chromium 项目及贡献者"),

    # --- 构建/开发依赖 ---
    ("cmake", "CMake", "cmake", "4.5.1", "BSD-3-Clause AND MIT", "BSD-3-Clause", "build", False,
     "https://www.cmake.org/", "Kitware, Inc."),
    ("ninja", "Ninja", "ninja", "1.13.2", "Apache-2.0", "Apache-2.0", "build", False,
     "https://ninja-build.org/", "Ninja 贡献者"),
    ("rust", "Rust Toolchain (rustc / cargo)", "rust", "1.89+", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "build", False,
     "https://www.rust-lang.org/", "The Rust Project Developers"),
    ("pkgconf", "pkgconf", "pkgconf", "系统安装", "ISC", "ISC", "build", False,
     "https://gitea.treehouse.systems/ariadne/pkgconf", "pkgconf 贡献者"),
    ("gcc", "GCC", "gcc", "系统安装", "GPL-3.0-or-later", "GPL-3.0", "build", False,
     "https://gcc.gnu.org/", "Free Software Foundation, Inc."),

    # --- 测试/验收依赖 ---
    ("qt6-test", "Qt 6 Test", "qt6-base", "6.12.1", "LGPL-3.0-only OR GPL-3.0-only", "LGPL-3.0",
     "test", False, "https://www.qt.io/", "The Qt Company Ltd."),
    ("rclone", "rclone（WebDAV 验收测试服务端）", None, "1.76.0", "MIT", "MIT",
     "test", False, "https://rclone.org/", "rclone 贡献者"),
]

# Rust 直接依赖（来自 Cargo.toml [workspace.dependencies] 与 dev-dependencies，版本从 Cargo.lock 读取）
# crate_name, fallback_ver, spdx, licenseId, category, distributed, upstream_url, copyright
RUST_CRATES = [
    ("flate2", "1.1.11", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/rust-lang/flate2-rs", "Alex Crichton, Josh Triplett"),
    ("hex", "0.4.3", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/KokaKiwi/rust-hex", "KokaKiwi"),
    ("libc", "0.2.192", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/rust-lang/libc", "The Rust Project Developers"),
    ("semver", "1.0.28", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/dtolnay/semver", "David Tolnay"),
    ("serde", "1.0.230", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/serde-rs/serde", "Erick Tryzelaar, David Tolnay"),
    ("serde_json", "1.0.157", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/serde-rs/json", "Erick Tryzelaar, David Tolnay"),
    ("sha2", "0.10.9", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/RustCrypto/hashes", "RustCrypto Developers"),
    ("tar", "0.4.47", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/composefs/tar-rs", "tar-rs 贡献者"),
    ("thiserror", "2.0.21", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/dtolnay/thiserror", "David Tolnay"),
    ("tokio", "1.54.2", "MIT", "MIT", "rust", True,
     "https://github.com/tokio-rs/tokio", "Tokio Contributors"),
    ("toml", "0.9.12+spec-1.1.0", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "rust", True,
     "https://github.com/toml-rs/toml", "toml-rs 贡献者"),
    ("tracing", "0.1.45", "MIT", "MIT", "rust", True,
     "https://github.com/tokio-rs/tracing", "Eliza Weisman, Tokio Contributors"),
    ("tracing-journald", "0.3.2", "MIT", "MIT", "rust", True,
     "https://github.com/tokio-rs/tracing", "Benjamin Saunders"),
    ("tracing-subscriber", "0.3.24", "MIT", "MIT", "rust", True,
     "https://github.com/tokio-rs/tracing", "Eliza Weisman, David Barsky, Tokio Contributors"),
    ("zbus", "6.8.0", "MIT", "MIT", "rust", True,
     "https://github.com/z-galaxy/zbus/", "Zeeshan Ali Khan 及贡献者"),
    ("tempfile", "3.27.0", "MIT OR Apache-2.0", "MIT-OR-Apache-2.0", "test", False,
     "https://github.com/Stebalien/tempfile", "Steven Allen 及贡献者"),
]

# 非开源字体授权（单独输出到 fontNotices，严禁混入开源软件 components）
FONT_NOTICES = [
    ("misans", "MiSans", "2023-08-22",
     "MiSans Font Intellectual Property License（免费商用授权，非开源）", "MiSans",
     "font", True, "https://hyperos.mi.com/font/",
     "小米科技有限责任公司 (Xiaomi Inc.)"),
]


def package_version(package: str | None, fallback: str | None) -> tuple[str, str]:
    if package:
        try:
            out = subprocess.check_output(["pacman", "-Q", package], text=True, stderr=subprocess.DEVNULL).strip()
            parts = out.split(" ", 1)
            if len(parts) == 2:
                return parts[1].split("-")[0], "pacman"
        except Exception:
            pass
    if fallback:
        return fallback, "verified-baseline"
    return "未安装/未分发", "not-installed"


def load_cargo_lock_versions() -> dict[str, str]:
    versions: dict[str, str] = {}
    if not CARGO_LOCK.exists():
        return versions
    data = tomllib.loads(CARGO_LOCK.read_text(encoding="utf-8"))
    for pkg in data.get("package", []):
        name = pkg.get("name")
        version = pkg.get("version")
        if name and version and name not in versions:
            versions[name] = version
    return versions


def ensure_combined_dual_license() -> None:
    dual_path = TEXTS_DIR / "MIT-OR-Apache-2.0.txt"
    mit = (TEXTS_DIR / "MIT.txt").read_text(encoding="utf-8").strip()
    apache = (TEXTS_DIR / "Apache-2.0.txt").read_text(encoding="utf-8").strip()
    dual_path.write_text(
        "Dual-licensed under either of the MIT License or the Apache License, Version 2.0, at your option.\n\n"
        "==================== MIT License ====================\n\n"
        + mit
        + "\n\n==================== Apache License 2.0 ====================\n\n"
        + apache
        + "\n",
        encoding="utf-8",
    )


def ensure_text(license_id: str) -> str:
    path = TEXTS_DIR / f"{license_id}.txt"
    if not path.exists():
        raise SystemExit(f"缺少许可证正文: {path}")
    return license_id


def main() -> None:
    ensure_combined_dual_license()
    cargo_versions = load_cargo_lock_versions()

    components = []
    for (cid, name, package, fallback, expression, license_id, category,
         distributed, url, copyright_text) in COMPONENTS:
        version, source = package_version(package, fallback)
        ensure_text(license_id)
        components.append({
            "id": cid,
            "name": name,
            "version": version,
            "versionSource": source,
            "license": expression,
            "licenseId": license_id,
            "category": category,
            "categoryLabel": CATEGORIES[category],
            "distributed": distributed,
            "url": url,
            "copyright": copyright_text,
        })

    for (crate, fallback, expression, license_id, category,
         distributed, url, copyright_text) in RUST_CRATES:
        if crate in cargo_versions:
            version, source = cargo_versions[crate], "cargo-lock"
        else:
            version, source = fallback, "verified-baseline"
        ensure_text(license_id)
        components.append({
            "id": f"rust-{crate}",
            "name": f"{crate} (Rust crate)",
            "version": version,
            "versionSource": source,
            "license": expression,
            "licenseId": license_id,
            "category": category,
            "categoryLabel": CATEGORIES[category],
            "distributed": distributed,
            "url": url,
            "copyright": copyright_text,
        })

    font_notices = []
    for (fid, name, version, expression, license_id, category,
         distributed, url, copyright_text) in FONT_NOTICES:
        ensure_text(license_id)
        font_notices.append({
            "id": fid,
            "name": name,
            "version": version,
            "versionSource": "verified-baseline",
            "license": expression,
            "licenseId": license_id,
            "category": category,
            "categoryLabel": FONT_CATEGORIES[category],
            "distributed": distributed,
            "url": url,
            "copyright": copyright_text,
        })

    payload = {
        "schema": 2,
        "generatedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "generator": "licenses/generate_notices.py",
        "note": "components 仅列出开源软件与 Aetheris 自身代码；非开源免费商用字体授权独立存放于 fontNotices。",
        "categories": CATEGORIES,
        "components": components,
        "fontCategories": FONT_CATEGORIES,
        "fontNotices": font_notices,
    }
    OUT.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"wrote {OUT} ({len(components)} open-source/project components, {len(font_notices)} font notices)")


if __name__ == "__main__":
    main()
