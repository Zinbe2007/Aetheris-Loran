# Aetheris 观澜 · Loran 部署指南

<p>
  <a href="../README.md">← 返回首页</a> ·
  仓库地址：<a href="https://github.com/Zinbe2007/Aetheris-Loran">github.com/Zinbe2007/Aetheris-Loran</a>
</p>

本文面向 **Arch Linux `x86_64` + Wayland (`labwc`)** 环境，完整覆盖依赖安装、Arch 原生打包、源码构建、首次启动、systemd 服务管理、无损覆盖升级与常见排查流程。

---

## 1. 环境要求

| 项目 | 要求 |
| --- | --- |
| **系统架构** | `x86_64` |
| **操作系统** | Arch Linux（建议保持系统滚动更新至最新状态） |
| **显示会话** | Wayland 原生（默认合成器 `labwc`，不依赖、不启用 XWayland） |
| **可选组件** | `plymouth`（静默启动）、`chromium`（外部浏览器运行时）、`xdg-desktop-portal-wlr`（截图/录屏）、`noto-fonts-cjk`、`ffmpegthumbnailer` |

---

## 2. 安装系统依赖

安装 `packaging/arch/PKGBUILD` 声明的核心构建与运行时依赖：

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

按需安装可选组件：

```bash
sudo pacman -S --needed plymouth chromium xdg-desktop-portal-wlr noto-fonts-cjk ffmpegthumbnailer
```

---

## 3. 获取源码

```bash
git clone https://github.com/Zinbe2007/Aetheris-Loran.git
cd Aetheris-Loran
```

---

## 4. 部署方式

```mermaid
flowchart LR
    A[克隆仓库] --> B{选择部署方式}
    B -->|推荐| C[makepkg -si / build-release.sh]
    B -->|开发调试| D[Cargo + CMake/Ninja 源码构建]
    C --> E[pacman 安装与自动钩子]
    D --> F[cmake --install]
    E --> G[启用 systemd 服务]
    F --> G
    G --> H[启动 Aetheris Wayland 会话]
```

### 方式 A：Arch 原生打包安装（推荐）

#### A1. 本地工作区直接打包

```bash
cd packaging/arch
makepkg -si
```

> [!TIP]
> 若构建机仅缺运行时图形依赖，可使用 `makepkg -f --nodeps` 生成安装包，再复制至目标机执行 `sudo pacman -U aetheris-loran-*.pkg.tar.zst`。

#### A2. 基于不可变源码 Tarball 的发布构建

```bash
packaging/arch/build-release.sh dist/release-1.1.0
sudo pacman -U dist/release-1.1.0/aetheris-loran-*.pkg.tar.zst
```

安装钩子 [`packaging/arch/aetheris-loran.install`](../packaging/arch/aetheris-loran.install) 会自动完成以下动作：
- 刷新 desktop、icon 与 fontconfig 缓存；
- 执行 `systemd-sysusers aetheris-system-info.conf`、`systemctl daemon-reload` 并按 preset 启用 `aetheris-device-init.service`；
- 重载 `udev` 规则；
- 通过 `/usr/lib/aetheris/aetheris-silent-boot` 应用可逆静默启动配置（首次备份至 `/var/lib/aetheris/boot-backup/`；如需跳过，安装前设置 `AETHERIS_SKIP_SILENT_BOOT=1`）。

### 方式 B：从源码构建与安装

```bash
# 1. 构建全部 Rust 后端服务与插件宿主
cargo build --release --locked --workspace

# 2. 配置并编译 Qt / C++ 主程序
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

# 3. 安装至系统（生产环境优先使用方式 A 以便 pacman 跟踪与卸载）
sudo cmake --install build --prefix /usr
```

---

## 5. 首次启动与 systemd 服务

### 启用系统级服务

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now aetheris-device-init.service
sudo systemctl enable --now aetheris-system-info.service
sudo systemctl enable --now NetworkManager sddm
```

### 启用用户级会话服务

在目标桌面用户下执行：

```bash
systemctl --user daemon-reload
systemctl --user enable --now aetheris-plugin-host.service
systemctl --user enable --now aetheris-music-service.service
```

### 进入 Wayland 会话

- **图形登录（推荐）**：重启后在 SDDM 中选择 **Aetheris**（对应 `/usr/share/wayland-sessions/aetheris.desktop`，由 `labwc` 承载）。
- **TTY 手动拉起**：
  ```bash
  dbus-run-session /usr/bin/aetheris-wayland-session
  ```

### （可选）安装内置参考示例插件

```bash
aetheris-plugin-host install /usr/lib/aetheris/plugins/hello-plugin --approve --enable
aetheris-plugin-host info
```

---

## 6. 无损覆盖升级与回滚

`PKGBUILD` 已通过 `backup=()` 保护以下配置文件，且升级/卸载均不会删除 `~/.config/aetheris`、`~/.local/share/aetheris` 与 `~/.cache/aetheris`：

- `/etc/aetheris/system-info.toml`
- `/etc/aetheris/aetheris.toml`
- `/etc/sddm.conf.d/90-aetheris.conf`

### 覆盖升级

```bash
cd Aetheris-Loran
git pull --ff-only
cd packaging/arch
makepkg -si
# 或直接安装预构建包：
# sudo pacman -U aetheris-loran-<新版本>-x86_64.pkg.tar.zst
```

升级后重载并重启相关服务：

```bash
sudo systemctl daemon-reload
sudo systemctl restart aetheris-system-info.service
systemctl --user daemon-reload
systemctl --user restart aetheris-plugin-host.service aetheris-music-service.service
```

### 回滚与卸载

```bash
# 回滚至上一版本包
sudo pacman -U aetheris-loran-<上一版本>-x86_64.pkg.tar.zst

# 仅卸载本包（切勿使用 pacman -Rsc，避免误删共享运行依赖）
sudo pacman -R aetheris-loran
```

---

## 7. 常见排查命令

| 排查项 | 命令 |
| --- | --- |
| **服务状态与日志** | `systemctl status aetheris-system-info.service aetheris-device-init.service`<br>`journalctl -u aetheris-system-info.service -b --no-pager -n 80`<br>`journalctl --user -u aetheris-plugin-host.service -u aetheris-music-service.service -b --no-pager -n 80` |
| **渲染与硬解状态** | `/usr/bin/aetheris-platform-probe system`<br>`/usr/bin/aetheris-platform-probe display`<br>`glxinfo -B 2>/dev/null \|\| eglinfo -B 2>/dev/null \| head -n 40`<br>`vainfo 2>&1 \| head -n 30` |
| **输入设备与权限** | `ls -l /dev/input/event* /dev/uinput`<br>`id && groups`<br>`udevadm info --query=all --name=/dev/input/event0 \| grep -E "ID_INPUT\|TAG\|AETHERIS"` |
| **包与文件完整性** | `pacman -Q aetheris-loran && pacman -Qkk aetheris-loran`<br>`ls -l /usr/bin/appAetherisLoran /usr/bin/aetheris-plugin-host /usr/bin/aetheris-input-daemon /usr/bin/aetheris-terminal-daemon /usr/bin/aetheris-update /usr/share/wayland-sessions/aetheris.desktop` |
| **插件与 D-Bus 连通性** | `ls -l "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/aetheris/plugins/" 2>/dev/null \|\| true`<br>`busctl status io.aetheris.SystemInfo1 --no-pager 2>&1 \| head -n 20` |
