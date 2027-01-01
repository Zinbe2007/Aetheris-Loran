<div align="center">

<img src="assets/icons/aetheris.svg" alt="Aetheris Loran Logo" width="96" height="96" />

# Aetheris 观澜 · Loran

面向大屏显示设备的原生 Wayland 交互外壳

[![Version](https://img.shields.io/badge/version-1.1.0-0851F3?style=flat-square)](CHANGELOG.md)
[![License](https://img.shields.io/badge/license-GPL--3.0--or--later-2ea44f?style=flat-square)](licenses/texts/GPL-3.0.txt)
[![Platform](https://img.shields.io/badge/Arch%20Linux-x86__64-1793d1?style=flat-square&logo=archlinux&logoColor=white)](docs/install.md)
[![Session](https://img.shields.io/badge/Wayland-labwc-222222?style=flat-square)](session/wayland/README.md)
[![Qt](https://img.shields.io/badge/Qt-6-41CD52?style=flat-square&logo=qt&logoColor=white)](CMakeLists.txt)
[![Rust](https://img.shields.io/badge/Rust-1.89%2B-DEA584?style=flat-square&logo=rust&logoColor=black)](Cargo.toml)

<p>
  <strong>简体中文</strong> ·
  <a href="README.en.md">English</a>
</p>

<p>
  <a href="docs/install.md">安装与打包</a> ·
  <a href="docs/architecture.md">架构说明</a> ·
  <a href="THIRD_PARTY_NOTICES.md">第三方声明</a> ·
  <a href="docs/plugins/README.md">插件系统</a> ·
  <a href="CHANGELOG.md">更新日志</a>
</p>

</div>

---

## 界面预览

![Aetheris 观澜 · Loran 首页](docs/assets/home-preview.png)

<details>
<summary>查看设置与插件管理界面</summary>

<br />

![个性化与插件设置](docs/assets/settings-plugins.png)

</details>

---

## 核心特性

| 维度 | 说明 |
| --- | --- |
| **10-Foot 交互** | 面向远距离大屏阅读与操作设计，统一焦点管理，支持遥控器、游戏手柄与键盘导航。 |
| **原生 Wayland 会话** | 基于 `labwc` 与 `LayerShellQt` 构建独立登录会话，集成 SDDM 主题、Fcitx 5 中文输入法与可选 Plymouth 静默启动。 |
| **Rust 后端服务** | 系统信息 D-Bus、输入热插拔与串行音频队列、平台探测、本地音乐、终端、插件宿主与本地离线更新均由 Rust 实现。 |
| **插件化扩展** | 通过 `io.aetheris.Plugins1` 接口、`.aethplug` 包格式与 Rust SDK 按需扩展，默认不预装第三方可选插件。 |
| **真实系统联动** | 直连 PipeWire / WirePlumber、NetworkManager、UDisks 2、Polkit、mpv 与 Qt WebEngine，状态由真实系统返回驱动。 |
| **按需懒加载** | 主要页面与 WebView 实例按需创建并在离开时释放，控制常驻内存占用。 |

---

## 快速开始

目标平台为 **Arch Linux `x86_64`**（兼容 EndeavourOS 等 Arch 系发行版）。完整打包参数、发布流程、服务管理与升级回滚请参阅 [docs/install.md](docs/install.md)。

### 一键交互式安装（推荐，开机 → 自动登录 → 使用 → 关机全链路配置）

```bash
curl -fsSL https://raw.githubusercontent.com/Zinbe2007/Aetheris-Loran/main/install.sh | bash
```

安装脚本会自动完成：
- **终端与语言检测**：原生字符 TTY 默认使用英文菜单；图形终端 / SSH（UTF-8）支持选择 `简体中文` / `English`，并将初始语言写入 `~/.config/aetheris/settings.ini`。
- **硬件与环境准备**：检测发行版、架构、`sudo` 权限与显卡/虚拟机环境（Intel / AMD / NVIDIA / VM），使用 `pacman -Syu --needed` 按需安装依赖与基础驱动。
- **可选组件与插件勾选**：纯 Bash 多选菜单，默认勾选 `plymouth`（静默开/关机动画，在主包安装前到位）与中文界面字体 `noto-fonts-cjk`，可选 `chromium`、`xdg-desktop-portal-wlr`、`ffmpegthumbnailer`、内置示例插件 `hello-plugin` 或本地 `.aethplug` 导入。
- **在线拉取与离线安装**：自动从 GitHub Releases 获取最新 `.pkg.tar.zst` 与 SHA256 校验文件并校验后执行 `pacman -U`（保留 `/etc/aetheris/*` 与 `$HOME` 已有数据）。
- **全链路收尾**：配置 SDDM 自动登录到目标桌面用户、链接中文字体规则 `99-aetheris-zh-cn.conf`、核验/应用 Plymouth 静默启动与关机动画、启用系统级与用户级 systemd 服务。

离线本地包安装与常用参数：

```bash
# 使用本地 .pkg.tar.zst 安装包离线安装
bash install.sh --local ./aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst

# 查看全部参数（--lang / --user / --skip-deps / --skip-silent-boot / --no-sddm / --yes）
bash install.sh --help
```

### 手动安装与本地构建

#### 1. 安装依赖

```bash
sudo pacman -Syu --needed \
  cmake ninja gcc rust pkgconf git \
  qt6-base qt6-declarative qt6-multimedia qt6-multimedia-ffmpeg \
  qt6-webengine qt6-webchannel qt6-svg qt6-wayland \
  mpv ffmpeg libpulse pipewire-pulse wireplumber \
  networkmanager dbus polkit udisks2 desktop-file-utils \
  labwc wayland layer-shell-qt sddm weston \
  qt5-quickcontrols qt5-graphicaleffects qt5-svg \
  wlr-randr xdg-utils hicolor-icon-theme adwaita-cursors \
  fcitx5 fcitx5-chinese-addons fcitx5-qt fcitx5-gtk \
  libsodium acl
```

#### 2. 本地构建

```bash
git clone https://github.com/Zinbe2007/Aetheris-Loran.git
cd Aetheris-Loran

# 构建 Rust 后端工作区
cargo build --release --locked --workspace

# 配置并构建 Qt 6 / C++ 主程序
cmake -S . -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DCMAKE_INSTALL_PREFIX=/usr \
  -DAETHERIS_ENABLE_WEBENGINE=ON \
  -DAETHERIS_ENABLE_RUST_SYSTEM_INFO=ON \
  -DAETHERIS_SYSTEM_INFO_BINARY="$PWD/target/release/aetheris-system-info" \
  -DAETHERIS_MUSIC_SERVICE_BINARY="$PWD/target/release/aetheris-music-service" \
  -DAETHERIS_PLUGIN_HOST_BINARY="$PWD/target/release/aetheris-plugin-host" \
  -DAETHERIS_PLATFORM_PROBE_BINARY="$PWD/target/release/aetheris-platform-probe" \
  -DAETHERIS_INPUT_DAEMON_BINARY="$PWD/target/release/aetheris-input-daemon" \
  -DAETHERIS_TERMINAL_DAEMON_BINARY="$PWD/target/release/aetheris-terminal-daemon" \
  -DAETHERIS_UPDATE_BINARY="$PWD/target/release/aetheris-update" \
  -DAETHERIS_HELLO_PLUGIN_BINARY="$PWD/target/release/aetheris-hello-plugin" \
  -DBUILD_TESTING=OFF
cmake --build build
```

#### 3. Arch Linux 打包与 `pacman -U` 安装

```bash
cd packaging/arch
makepkg -f
sudo pacman -U aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst
```

> [!TIP]
> 若构建环境已具备构建依赖、仅缺少部分运行时依赖，可在打包时使用 `makepkg -f --nodeps`，再于目标系统通过 `sudo pacman -U` 安装并补全运行时依赖。

---

## 配套文档

| 文档 | 内容 |
| --- | --- |
| [docs/install.md](docs/install.md) | 完整依赖清单、本地构建、Arch 打包、服务启用与升级回滚步骤 |
| [docs/architecture.md](docs/architecture.md) | 目录结构、模块边界、Rust/Qt 协作关系与 IPC 流程图 |
| [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) | 项目源码协议、第三方开源组件清单与 MiSans 字体独立授权说明 |
| [docs/plugins/README.md](docs/plugins/README.md) | 插件宿主、`.aethplug` 规范、兼容性模型与 Rust SDK |
| [session/wayland/README.md](session/wayland/README.md) | Wayland 会话入口、`labwc` 配置与渲染器策略 |
| [packaging/arch/README.md](packaging/arch/README.md) | Arch Linux 软件包构建与配置说明 |
| [CHANGELOG.md](CHANGELOG.md) | 版本变更记录 |

---

## 许可证与开源声明

- **项目源代码**：采用 [`GPL-3.0-or-later`](licenses/texts/GPL-3.0.txt) 发布，说明见 [`licenses/texts/Aetheris.txt`](licenses/texts/Aetheris.txt)。
- **第三方开源组件与字体授权**：完整声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [`licenses/notices.json`](licenses/notices.json)。项目内嵌的 **MiSans** 字体为小米科技免费商用授权（非开源），独立于项目源码协议之外，完整条款见 [`licenses/texts/MiSans.txt`](licenses/texts/MiSans.txt)。
