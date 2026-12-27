<div align="center">

<img src="assets/icons/aetheris.svg" alt="Aetheris Loran Icon" width="112" height="112" />

# Aetheris 观澜 · Loran

**面向大屏与智慧显示设备的原生 Wayland 交互外壳**

[![Version](https://img.shields.io/badge/version-1.0.0-0851F3?style=flat-square)](CHANGELOG.md)
[![License](https://img.shields.io/badge/license-GPL--3.0--or--later-2ea44f?style=flat-square)](licenses/texts/GPL-3.0.txt)
[![Platform](https://img.shields.io/badge/Arch%20Linux-x86__64-1793d1?style=flat-square&logo=archlinux&logoColor=white)](docs/DEPLOYMENT.md)
[![Display](https://img.shields.io/badge/Wayland-labwc-222222?style=flat-square)](session/wayland/README.md)
[![Qt](https://img.shields.io/badge/Qt-6-41CD52?style=flat-square&logo=qt&logoColor=white)](CMakeLists.txt)
[![Rust](https://img.shields.io/badge/Rust-1.89%2B-DEA584?style=flat-square&logo=rust&logoColor=black)](Cargo.toml)

<p>
  <a href="docs/DEPLOYMENT.md">部署教程</a> ·
  <a href="docs/architecture/">架构设计</a> ·
  <a href="docs/plugins/README.md">插件系统</a> ·
  <a href="docs/release/RELEASE-NOTES-1.0.0.md">发行说明</a> ·
  <a href="CHANGELOG.md">更新日志</a>
</p>

</div>

---

## 简介

**Aetheris 观澜 · Loran** 是一款以 **Arch Linux `x86_64` + Wayland (`labwc`)** 为核心目标的 10-foot 大屏终端外壳。它由 **Qt 6 / QML** 界面层与一组纯 **Rust** 后端服务协同驱动，聚焦遥控器、游戏手柄与键盘的一体化大屏操控体验。

> [!NOTE]
> 本项目默认采用 **Wayland 原生会话**（`labwc` 合成器），不安装、不依赖 XWayland；在线音乐、WebDAV 及示例 mock 插件默认不预装、不启用。

---

## 核心特性

| 维度 | 说明 |
| --- | --- |
| **10-Foot 交互** | 面向远距离大屏阅读与操作设计，统一焦点管理，原生支持遥控器、游戏手柄与键盘导航。 |
| **Wayland 原生** | 基于 `labwc` + `LayerShellQt` 构建桌面会话，集成 SDDM 主题、Fcitx 5 中文输入法与可选 Plymouth 静默启动。 |
| **纯 Rust 后端** | 输入热插拔与音频静音队列、系统信息 D-Bus、平台探测、本地音乐、终端、插件宿主与本地更新均以 Rust 实现。 |
| **插件化扩展** | 通过版本化 `io.aetheris.Plugins1` 协议与 Rust SDK 支持按需扩展，内置最小权限策略与故障隔离。 |
| **真实系统联动** | 直连 PipeWire / WirePlumber、NetworkManager、UDisks 2、Polkit、mpv 与 Qt WebEngine，无伪造状态或占位成功。 |
| **按需懒加载** | 主要页面与 WebView 实例按需创建并在离开时释放，兼顾多页面切换流畅度与内存占用控制。 |

---

## 核心组件

| 组件 / 二进制 | 语言 | 职责 |
| --- | --- | --- |
| `appAetherisLoran` | C++ / Qt 6 / QML | 大屏交互主外壳（首页、媒体中心、音乐、浏览器、文件管理、终端、设置） |
| `aetheris-system-info` | Rust | 只读系统信息 D-Bus 服务（`io.aetheris.SystemInfo1`） |
| `aetheris-plugin-host` | Rust | 用户态插件宿主、生命周期管理与 `io.aetheris.Plugins1` 接口 |
| `aetheris-music-service` | Rust | 本地音乐索引与元数据服务 |
| `aetheris-platform-probe` | Rust | 电源待机门禁、显示模式、渲染器、媒体预检与目录权限探测 |
| `aetheris-input-daemon` | Rust | `evdev` 热插拔、设备分类、摇杆死区、按键去重与串行音量/静音队列 |
| `aetheris-terminal-daemon` | Rust | 大屏终端页面后端守护进程 |
| `aetheris-update` | Rust | 本地离线升级校验与执行组件 |

---

## 快速开始

完整依赖安装、打包部署、systemd 服务启用、无损覆盖升级与故障排查请参阅 **[docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)**。

### Arch Linux 原生打包安装

```bash
git clone https://github.com/Zinbe2007/Aetheris-Loran.git
cd Aetheris-Loran/packaging/arch
makepkg -si
```

### 源码构建与测试

```bash
# Rust 工作区检查、测试与编译
cargo test --workspace --locked
cargo clippy --workspace --all-targets -- -D warnings
cargo build --release --locked --workspace

# C++ / Qt 主程序构建与单元测试
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build build -j2
ctest --test-dir build --output-on-failure
```

---

## 目录结构

```text
.
├── assets/          # 图标（aetheris.svg）、字体资源、壁纸与预览媒体
├── docs/            # 部署教程、架构设计、开发规范、插件文档与发行说明
├── examples/        # Rust 插件参考示例（hello-plugin）与测试桩
├── licenses/        # 开源软件声明生成器、清单与各许可证全文
├── packaging/       # Arch PKGBUILD、SDDM / Plymouth 主题与 Polkit / fontconfig 配置
├── qml/             # Qt Quick 页面、组件、主题与服务层
├── resources/       # 歌词舞台与网页运行时资源
├── scripts/         # 预览、性能基准与输入环境辅助脚本
├── services/        # Rust 后端服务、插件协议、插件宿主与 SDK
├── session/         # Wayland 会话入口与 labwc / fcitx5 配置
├── src/             # C++ 系统服务、媒体、浏览器、输入法与 Wayland 集成
├── systemd/         # 系统级与用户级 systemd 服务单元及 preset
├── tests/           # 单元、集成与性能测试套件
└── udev/            # 游戏手柄与输入设备 udev 规则
```

---

## 文档导航

| 文档 | 内容 |
| --- | --- |
| [部署教程](docs/DEPLOYMENT.md) | 依赖安装、`makepkg -si` / tarball / 源码构建、服务启用、无损升级与排查命令 |
| [Arch 软件包说明](packaging/arch/README.md) | 不可变 release 包构建、安装钩子、配置文件与回滚策略 |
| [架构设计](docs/architecture/) | 浏览器、网页运行时、输入法、显示与系统服务架构说明 |
| [插件系统](docs/plugins/README.md) | 插件协议、兼容性模型、Manifest 规范与 Rust SDK |
| [开发规范](docs/development/CODE_STYLE.md) | 代码风格约定 |
| [Rust 策略](docs/development/RUST_POLICY.md) | Rust 后端演进与工程约束 |
| [发行说明](docs/release/RELEASE-NOTES-1.0.0.md) | `1.0.0` 交付范围、改进摘要与已知限制 |
| [更新日志](CHANGELOG.md) | 版本演进记录 |

---

## 开源许可与字体授权

- **项目源码许可**：本项目源代码遵循 [`GPL-3.0-or-later`](licenses/texts/GPL-3.0.txt) 发布；第三方开源组件清单、版本、上游地址与 SPDX 协议详见 [`licenses/notices.json`](licenses/notices.json)，并可在运行时「设置 → 关于 → 开源软件声明」中查阅。
- **MiSans 字体授权（独立，非开源）**：Aetheris 内嵌 MiSans 字体作为界面排版字体。MiSans 属于小米科技免费商用授权字体，**不属于开源字体**，不得单独分发、售卖或二次改编。完整授权条款见 [`licenses/texts/MiSans.txt`](licenses/texts/MiSans.txt)，并可在运行时「设置 → 关于 → 字体授权」中单独浏览。

> Font: MiSans (© Xiaomi), used under the MiSans Font Intellectual Property License Agreement.
