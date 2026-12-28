# 第三方开源声明与字体授权说明

<p>
  <a href="README.md">← 返回首页</a> ·
  仓库地址：<a href="https://github.com/Zinbe2007/Aetheris-Loran">https://github.com/Zinbe2007/Aetheris-Loran</a>
</p>

本文件整理自仓库中的 [`licenses/notices.json`](licenses/notices.json)（生成脚本：[`licenses/generate_notices.py`](licenses/generate_notices.py)）、[`Cargo.lock`](Cargo.lock)、[`assets/fonts/README.md`](assets/fonts/README.md) 与 [`assets/fonts/licenses/MiSans-License.txt`](assets/fonts/licenses/MiSans-License.txt)。运行期亦可在「设置 → 关于 → 开源软件声明 / 字体授权」中查阅。

---

## 1. 项目自身源代码许可

| 组件 | 版本 | 许可证 | 版权声明 | 上游地址 |
| --- | --- | --- | --- | --- |
| Aetheris 观澜 · Loran Shell | `1.0.0` | [`GPL-3.0-or-later`](licenses/texts/GPL-3.0.txt) | Aetheris 项目贡献者 | https://github.com/Zinbe2007/Aetheris-Loran |
| Aetheris WebDAV 模块 | `1.0.0` | [`GPL-3.0-or-later`](licenses/texts/GPL-3.0.txt) | Aetheris 项目贡献者 | https://github.com/Zinbe2007/Aetheris-Loran |
| Aetheris Rust 服务与插件系统 | `1.0.0` | [`GPL-3.0-or-later`](licenses/texts/GPL-3.0.txt) | Aetheris 项目贡献者 | https://github.com/Zinbe2007/Aetheris-Loran |

项目许可简要说明见 [`licenses/texts/Aetheris.txt`](licenses/texts/Aetheris.txt)，完整条款见 [`licenses/texts/GPL-3.0.txt`](licenses/texts/GPL-3.0.txt)。

---

## 2. MiSans 字体授权（独立条款，非开源）

> [!WARNING]
> **MiSans 不是开源字体**，不受 `GPL-3.0-or-later` 覆盖，也不列入下方第三方开源软件清单。

| 项目 | 详情 |
| --- | --- |
| 字体名称 | MiSans（`MiSans-Regular.ttf`、`MiSans-Medium.ttf`、`MiSans-Demibold.ttf`、`MiSans-Bold.ttf`） |
| 版本基线 | `2023-08-22` |
| 版权方 | 小米科技有限责任公司 (Xiaomi Inc.) |
| 授权类型 | MiSans 字体知识产权许可协议（不可转让的、非独占的、免版税的、可撤销的、全球性的免费商用版权许可） |
| 官方来源 | https://hyperos.mi.com/font/ |
| 安装路径 | `/usr/share/fonts/misans/`（同时打包进 QML 资源） |
| 协议全文 | [`licenses/texts/MiSans.txt`](licenses/texts/MiSans.txt) · [`assets/fonts/licenses/MiSans-License.txt`](assets/fonts/licenses/MiSans-License.txt) |

**核心约束摘要**（以协议全文为准）：

1. 在软件中明确注明使用了 MiSans 字体；
2. 不得对 MiSans 字体或其任何单独组件进行改编或二次开发；
3. 不得单独将 MiSans 字体或其组件对外租赁、再许可、给予、出借、进一步分发或售卖（使用 MiSans 创作的应用、宣传素材等作品本身不受此限制）。

公开发行或再分发包含字体文件的系统镜像前，发布方需自行复核上述第 3 条并确认相应授权；本仓库不作无限制再分发的假设。

---

## 3. 随产品分发的第三方开源组件

| 组件 | 版本 | 许可证 | 版权声明 | 上游地址 |
| --- | --- | --- | --- | --- |
| Material Design Icons (Round) | `4.0.0` | [`Apache-2.0`](licenses/texts/Apache-2.0.txt) | Google LLC | https://github.com/google/material-design-icons |

对应字体文件为 `assets/fonts/MaterialIconsRound-Regular.otf`，原始许可文本位于 [`assets/fonts/licenses/Apache-2.0-MaterialIcons.txt`](assets/fonts/licenses/Apache-2.0-MaterialIcons.txt)。

---

## 4. Rust 直接依赖（静态链接至 Rust 服务二进制）

<details>
<summary>展开 15 项 Rust 直接依赖 crate 清单（版本来源：Cargo.lock）</summary>

| Crate | 版本 | SPDX 许可证 | 版权声明 | 上游地址 |
| --- | --- | --- | --- | --- |
| `flate2` | `1.1.11` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | Alex Crichton, Josh Triplett | https://github.com/rust-lang/flate2-rs |
| `hex` | `0.4.3` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | KokaKiwi | https://github.com/KokaKiwi/rust-hex |
| `libc` | `0.2.192` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | The Rust Project Developers | https://github.com/rust-lang/libc |
| `semver` | `1.0.28` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | David Tolnay | https://github.com/dtolnay/semver |
| `serde` | `1.0.230` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | Erick Tryzelaar, David Tolnay | https://github.com/serde-rs/serde |
| `serde_json` | `1.0.157` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | Erick Tryzelaar, David Tolnay | https://github.com/serde-rs/json |
| `sha2` | `0.10.9` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | RustCrypto Developers | https://github.com/RustCrypto/hashes |
| `tar` | `0.4.47` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | tar-rs 贡献者 | https://github.com/composefs/tar-rs |
| `thiserror` | `2.0.21` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | David Tolnay | https://github.com/dtolnay/thiserror |
| `tokio` | `1.54.2` | [`MIT`](licenses/texts/MIT.txt) | Tokio Contributors | https://github.com/tokio-rs/tokio |
| `toml` | `0.9.12+spec-1.1.0` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | toml-rs 贡献者 | https://github.com/toml-rs/toml |
| `tracing` | `0.1.45` | [`MIT`](licenses/texts/MIT.txt) | Eliza Weisman, Tokio Contributors | https://github.com/tokio-rs/tracing |
| `tracing-journald` | `0.3.2` | [`MIT`](licenses/texts/MIT.txt) | Benjamin Saunders | https://github.com/tokio-rs/tracing |
| `tracing-subscriber` | `0.3.24` | [`MIT`](licenses/texts/MIT.txt) | Eliza Weisman, David Barsky, Tokio Contributors | https://github.com/tokio-rs/tracing |
| `zbus` | `6.8.0` | [`MIT`](licenses/texts/MIT.txt) | Zeeshan Ali Khan 及贡献者 | https://github.com/z-galaxy/zbus/ |

</details>

---

## 5. 系统运行时依赖（由发行版提供，不随本项目打包）

<details>
<summary>展开 26 项系统运行时依赖清单（基线来源：licenses/notices.json）</summary>

| 组件 | 版本基线 | SPDX 许可证 | 上游地址 |
| --- | --- | --- | --- |
| Qt 6 Core / Gui / Network / DBus / Concurrent / OpenGL | `6.12.1` | [`LGPL-3.0-only OR GPL-3.0-only`](licenses/texts/LGPL-3.0.txt) | https://www.qt.io/ |
| Qt 6 Quick / QML | `6.12.1` | [`LGPL-3.0-only OR GPL-3.0-only`](licenses/texts/LGPL-3.0.txt) | https://www.qt.io/ |
| Qt 6 Multimedia / FFmpeg 后端 | `6.12.1` | [`LGPL-3.0-only OR GPL-3.0-only`](licenses/texts/LGPL-3.0.txt) | https://www.qt.io/ |
| Qt 6 WebEngine / WebChannel（含 Chromium） | `6.140.0` | [`LGPL-3.0-only AND BSD-3-Clause`](licenses/texts/LGPL-3.0.txt) | https://www.qt.io/ |
| Qt 6 SVG | `6.12.1` | [`LGPL-3.0-only OR GPL-3.0-only`](licenses/texts/LGPL-3.0.txt) | https://www.qt.io/ |
| Qt 6 Wayland | `6.12.1` | [`LGPL-3.0-only OR GPL-3.0-only`](licenses/texts/LGPL-3.0.txt) | https://www.qt.io/ |
| LayerShellQt | `6.8.3` | [`GPL-2.0-or-later OR LGPL-2.0-or-later`](licenses/texts/GPL-2.0.txt) | https://kde.org/plasma-desktop/ |
| Wayland | `1.26.0` | [`MIT`](licenses/texts/MIT.txt) | https://wayland.freedesktop.org/ |
| wlr-randr | `0.4.1` | [`MIT`](licenses/texts/MIT.txt) | https://gitlab.freedesktop.org/emersion/wlr-randr |
| libsodium | `1.0.22` | [`ISC`](licenses/texts/ISC.txt) | https://github.com/jedisct1/libsodium |
| mpv / libmpv | `1:0.42.0` | [`GPL-2.0-or-later AND LGPL-2.1-or-later`](licenses/texts/GPL-2.0.txt) | https://mpv.io/ |
| FFmpeg | `2:9.1` | [`GPL-3.0-only`](licenses/texts/GPL-3.0.txt) | https://ffmpeg.org/ |
| labwc | `0.20.3` | [`GPL-2.0-only`](licenses/texts/GPL-2.0.txt) | https://github.com/labwc/labwc |
| SDDM | `0.21.0` | [`GPL-2.0-or-later`](licenses/texts/GPL-2.0.txt) | https://github.com/sddm/sddm |
| PipeWire | `1:1.6.12` | [`MIT AND LGPL-2.1-or-later`](licenses/texts/MIT.txt) | https://pipewire.org/ |
| WirePlumber | `0.5.19` | [`MIT`](licenses/texts/MIT.txt) | https://pipewire.pages.freedesktop.org/wireplumber/ |
| NetworkManager | `1.58.1` | [`LGPL-2.1-or-later AND GPL-2.0-or-later`](licenses/texts/LGPL-2.1.txt) | https://networkmanager.dev/ |
| D-Bus | `1.16.4` | [`AFL-2.1 OR GPL-2.0-or-later`](licenses/texts/GPL-2.0.txt) | https://www.freedesktop.org/wiki/Software/dbus/ |
| Polkit | `128` | [`LGPL-2.0-or-later`](licenses/texts/LGPL-2.1.txt) | https://github.com/polkit-org/polkit |
| UDisks 2 | `2.12.0` | [`GPL-2.0-or-later AND LGPL-2.0-or-later`](licenses/texts/GPL-2.0.txt) | https://www.freedesktop.org/wiki/Software/udisks/ |
| GNU ACL | `2.4.0` | [`LGPL-2.1-or-later AND GPL-2.0-or-later`](licenses/texts/LGPL-2.1.txt) | https://savannah.nongnu.org/projects/acl |
| Fcitx 5 | `5.1.24` | [`LGPL-2.1-or-later`](licenses/texts/LGPL-2.1.txt) | https://github.com/fcitx/fcitx5 |
| Weston（SDDM Wayland greeter kiosk） | `15.0.1` | [`MIT`](licenses/texts/MIT.txt) | https://gitlab.freedesktop.org/wayland/weston |
| Qt 5（SDDM 回退 greeter 运行时） | `5.15.19+kde+r97` | [`LGPL-3.0-only OR GPL-3.0-only`](licenses/texts/LGPL-3.0.txt) | https://www.qt.io/ |
| Plymouth（可选） | 系统可选安装 | [`GPL-2.0-or-later`](licenses/texts/GPL-2.0.txt) | https://www.freedesktop.org/wiki/Software/Plymouth/ |
| Chromium / Google Chrome（可选外部运行时） | 系统可选安装 | [`BSD-3-Clause`](licenses/texts/BSD-3-Clause.txt)（Chromium）；Chrome 为专有软件 | https://www.chromium.org/ |

</details>

---

## 6. 仅构建、开发与测试使用（不随产品分发）

<details>
<summary>展开 8 项构建与测试依赖清单</summary>

| 组件 | 分类 | 版本基线 | SPDX 许可证 | 上游地址 |
| --- | --- | --- | --- | --- |
| CMake | 构建 | `4.5.1` | [`BSD-3-Clause AND MIT`](licenses/texts/BSD-3-Clause.txt) | https://www.cmake.org/ |
| Ninja | 构建 | `1.13.2` | [`Apache-2.0`](licenses/texts/Apache-2.0.txt) | https://ninja-build.org/ |
| Rust Toolchain (`rustc` / `cargo`) | 构建 | `1.89+` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | https://www.rust-lang.org/ |
| pkgconf | 构建 | `3.0.11` | [`ISC`](licenses/texts/ISC.txt) | https://gitea.treehouse.systems/ariadne/pkgconf |
| GCC | 构建 | `16.2.1+r23+gd564253eb6c8` | [`GPL-3.0-or-later`](licenses/texts/GPL-3.0.txt) | https://gcc.gnu.org/ |
| Qt 6 Test | 测试 | `6.12.1` | [`LGPL-3.0-only OR GPL-3.0-only`](licenses/texts/LGPL-3.0.txt) | https://www.qt.io/ |
| rclone（WebDAV 验收测试服务端） | 测试 | `1.76.0` | [`MIT`](licenses/texts/MIT.txt) | https://rclone.org/ |
| `tempfile` (Rust crate) | 测试 | `3.27.0` | [`MIT OR Apache-2.0`](licenses/texts/MIT-OR-Apache-2.0.txt) | https://github.com/Stebalien/tempfile |

</details>

---

## 7. 维护与重新生成

依赖或版本更新后，请执行以下命令同步更新运行时读取的声明清单：

```bash
python3 licenses/generate_notices.py
```

许可证全文统一存放在 [`licenses/texts/`](licenses/texts/) 目录下；安装后位于 `/usr/share/licenses/aetheris-loran/`，声明清单位于 `/usr/share/aetheris/licenses/notices.json`。

> [!NOTE]
> `licenses/notices.json` 中 `schema` 为 `2`，`components` 仅包含开源软件与 Aetheris 自身代码，`fontNotices` 单独记录非开源免费商用字体授权。
