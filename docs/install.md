# 安装、构建与打包指南

<p>
  <a href="../README.md">← 返回首页</a> ·
  仓库地址：<a href="https://github.com/Zinbe2007/Aetheris-Loran">https://github.com/Zinbe2007/Aetheris-Loran</a>
</p>

本文仅面向 **Arch Linux `x86_64`** 环境，依据仓库内的 [`CMakeLists.txt`](../CMakeLists.txt)、[`Cargo.toml`](../Cargo.toml) 与 [`packaging/arch/`](../packaging/arch/) 脚本编写，涵盖依赖清单、源码构建、软件包制作、安装、服务启用与升级回滚步骤。

---

## 1. 环境要求

| 项目 | 要求 |
| --- | --- |
| 操作系统 | Arch Linux |
| CPU 架构 | `x86_64` |
| 显示会话 | Wayland（默认合成器 `labwc`） |
| Rust 工具链 | `stable`，MSRV `1.89`（见 [`rust-toolchain.toml`](../rust-toolchain.toml) 与 [`Cargo.toml`](../Cargo.toml)） |
| Qt 框架 | Qt `6.4` 及以上（以 Arch 仓库 `qt6-*` 为准） |
| CMake / 构建器 | CMake `3.16+`、Ninja、GCC（C++17） |

---

## 2. 依赖清单

以下命令安装 [`packaging/arch/PKGBUILD`](../packaging/arch/PKGBUILD) 声明的全部构建与运行时依赖：

```bash
sudo pacman -Syu --needed \
  cmake ninja gcc rust pkgconf git \
  qt6-base qt6-declarative qt6-multimedia qt6-multimedia-ffmpeg \
  qt6-webengine qt6-webchannel qt6-svg qt6-wayland \
  mpv ffmpeg libpulse pipewire-pulse wireplumber \
  networkmanager dbus polkit udisks2 desktop-file-utils \
  labwc wayland layer-shell-qt weston \
  qt5-quickcontrols qt5-graphicaleffects qt5-svg \
  wlr-randr xdg-utils hicolor-icon-theme adwaita-cursors \
  fcitx5 fcitx5-chinese-addons fcitx5-qt fcitx5-gtk \
  libsodium acl
```

按需安装可选依赖：

```bash
sudo pacman -S --needed plymouth chromium xdg-desktop-portal-wlr noto-fonts-cjk ffmpegthumbnailer
```

<details>
<summary>展开完整分类依赖明细（与 packaging/arch/PKGBUILD 保持一致）</summary>

### 运行时依赖（`depends`）

| 分类 | 包名 | 用途 |
| --- | --- | --- |
| Qt 6 运行时 | `qt6-base` `qt6-declarative` `qt6-svg` `qt6-wayland` | 主外壳界面、矢量图标与 Wayland 平台插件 |
| 媒体与网页 | `qt6-multimedia` `qt6-multimedia-ffmpeg` `qt6-webengine` `qt6-webchannel` `mpv` `ffmpeg` | 首页预览、内置音视频播放与嵌入式浏览器 |
| Wayland 会话 | `labwc` `wayland` `layer-shell-qt` `wlr-randr` | 合成器、底层操作提示栏与显示模式查询 |
| 登录界面回退 | `weston` `qt5-quickcontrols` `qt5-graphicaleffects` `qt5-svg` | SDDM 主题与 Wayland greeter 运行时 |
| 音频与系统服务 | `libpulse` `pipewire-pulse` `wireplumber` `networkmanager` `dbus` `polkit` `udisks2` | 音频控制、网络、总线、提权策略与存储挂载 |
| 桌面与权限 | `desktop-file-utils` `xdg-utils` `hicolor-icon-theme` `adwaita-cursors` `libsodium` `acl` | 应用索引、图标光标、凭据加密存储与 ACL |
| 中文输入法 | `fcitx5` `fcitx5-chinese-addons` `fcitx5-qt` `fcitx5-gtk` | Wayland 中文输入法框架与前端 |

### 构建依赖（`makedepends`）

| 包名 | 说明 |
| --- | --- |
| `cmake` `ninja` `gcc` `rust` `pkgconf` `git` | 构建工具链、Rust 编译器与版本信息获取 |
| `qt6-base` `qt6-declarative` `qt6-webengine` `qt6-multimedia` `qt6-svg` `qt6-webchannel` | Qt 6 编译头文件与 QML 模块 |
| `layer-shell-qt` `wayland` `libsodium` `acl` | Wayland 协议生成、层壳接口与凭据库链接 |

### 可选依赖（`optdepends`）

| 包名 | 说明 |
| --- | --- |
| `plymouth` | 开机 Logo 与静默启动动画 |
| `chromium` | 浏览器与外部插件运行时 |
| `xdg-desktop-portal-wlr` | `labwc` 下的截图与录屏 portal |
| `noto-fonts-cjk` | 中文界面字体回退 |
| `ffmpegthumbnailer` | 视频缩略图生成 |

</details>

---

## 3. 获取源码

```bash
git clone https://github.com/Zinbe2007/Aetheris-Loran.git
cd Aetheris-Loran
```

---

## 4. 构建与打包方式

### 方式一：本地工作区打包（`packaging/arch/PKGBUILD`）

当前 [`packaging/arch/PKGBUILD`](../packaging/arch/PKGBUILD) 的版本为 `pkgver=1.0.0`、`pkgrel=12`，直接从仓库工作区构建全部 Rust 二进制与 Qt 6 主程序：

```bash
cd packaging/arch
makepkg -f
sudo pacman -U aetheris-loran-1.0.0-12-x86_64.pkg.tar.zst
```

若仅需在当前机器完成打包并自动安装依赖，也可以执行：

```bash
cd packaging/arch
makepkg -si
```

> [!TIP]
> 在构建阶段跳过运行时依赖检查可使用 `makepkg -f --nodeps`，但最终安装时必须确保目标系统已安装全部 `depends`。

### 方式二：不可变源码 Tarball 发布构建（`build-release.sh`）

[`packaging/arch/build-release.sh`](../packaging/arch/build-release.sh) 会调用 [`make-source-tarball.sh`](../packaging/arch/make-source-tarball.sh) 从当前 Git `HEAD` 生成源码归档、计算并写入真实 `sha256sums`、注入 `AETHERIS_GIT_COMMIT`，再执行 `makepkg -f` 并产出 `SHA256SUMS`：

```bash
packaging/arch/build-release.sh dist/release-1.0.0
sudo pacman -U dist/release-1.0.0/aetheris-loran-*.pkg.tar.zst
```

如需透传参数给 `makepkg`（例如 `--nodeps`）：

```bash
packaging/arch/build-release.sh dist/release-1.0.0 --nodeps
```

> [!WARNING]
> 仓库当前 [`packaging/arch/PKGBUILD.release`](../packaging/arch/PKGBUILD.release)（`pkgver=1.0.0`、`pkgrel=1`）尚未与 `packaging/arch/PKGBUILD` 完全同步：前者目前未包含 `layer-shell-qt`、`weston`、`qt5-quickcontrols`、`qt5-graphicaleffects`、`qt5-svg`、`adwaita-cursors` 依赖项，也未传入 `-DAETHERIS_TERMINAL_DAEMON_BINARY`。需要完整依赖声明与内置终端守护进程打包时，优先使用 `packaging/arch/PKGBUILD`。

### 方式三：本地源码编译与测试

```bash
# 1. 构建全部 Rust 工作区目标
cargo build --release --locked --workspace

# 2. 配置 Qt 6 / C++ 主程序与 Rust 二进制路径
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

# 3. 编译
cmake --build build
```

如需同时运行单元测试，请将 `-DBUILD_TESTING=OFF` 改为 `-DBUILD_TESTING=ON`：

```bash
cargo test --workspace --locked
cargo clippy --workspace --all-targets -- -D warnings
cmake --build build
ctest --test-dir build --output-on-failure
```

<details>
<summary>展开 CMake 构建选项说明</summary>

| CMake 选项 | 默认值 | 说明 |
| --- | --- | --- |
| `AETHERIS_ENABLE_WEBENGINE` | `ON` | 启用内置 Qt WebEngine / WebChannel 浏览器视图 |
| `AETHERIS_ENABLE_RUST_SYSTEM_INFO` | `OFF` | 安装 Rust `aetheris-system-info` 服务及其 D-Bus / systemd / sysusers 文件（打包时开启） |
| `AETHERIS_SYSTEM_INFO_BINARY` | 空 | 预构建的 `aetheris-system-info` 可执行文件路径 |
| `AETHERIS_MUSIC_SERVICE_BINARY` | 空 | 预构建的 `aetheris-music-service` 可执行文件路径 |
| `AETHERIS_PLUGIN_HOST_BINARY` | 空 | 预构建的 `aetheris-plugin-host` 可执行文件路径 |
| `AETHERIS_PLATFORM_PROBE_BINARY` | 空 | 预构建的 `aetheris-platform-probe` 可执行文件路径 |
| `AETHERIS_INPUT_DAEMON_BINARY` | 空 | 预构建的 `aetheris-input-daemon` 可执行文件路径 |
| `AETHERIS_TERMINAL_DAEMON_BINARY` | 空 | 预构建的 `aetheris-terminal-daemon` 可执行文件路径 |
| `AETHERIS_UPDATE_BINARY` | 空 | 预构建的 `aetheris-update` 可执行文件路径 |
| `AETHERIS_HELLO_PLUGIN_BINARY` | 空 | 预构建的参考示例插件 `aetheris-hello-plugin` 路径 |
| `AETHERIS_GIT_COMMIT` | 自动读取 | 覆盖写入 `aetheris-build-info.json` 与二进制版本戳的 Git 提交号 |
| `BUILD_TESTING` | `ON`（`CTest`） | 是否注册并运行 C++ 单元测试目标 |

</details>

> [!NOTE]
> 系统级部署建议优先使用 `pacman -U` 安装打包产物，以便 `pacman` 准确跟踪文件归属、保留配置备份并支持安全卸载与回滚。

---

## 5. 安装钩子与服务启用

### 自动执行的安装钩子

[`packaging/arch/aetheris-loran.install`](../packaging/arch/aetheris-loran.install) 在安装与升级时自动完成：

1. 刷新 `desktop`、`hicolor` 图标与 `fontconfig` 缓存；
2. 执行 `systemd-sysusers aetheris-system-info.conf`、`systemctl daemon-reload`，并按 preset 启用 `aetheris-device-init.service`；
3. 重载 `udev` 规则并对 `input`、`usb`、`sound`、`block` 子系统触发 `change` 事件；
4. 调用 `/usr/lib/aetheris/aetheris-silent-boot apply` 应用可逆静默启动配置（首次备份至 `/var/lib/aetheris/boot-backup/`，卸载时在 `pre_remove` 自动恢复）。

可通过环境变量控制钩子行为：

| 环境变量 | 设为 `1` 时的行为 |
| --- | --- |
| `AETHERIS_SKIP_SILENT_BOOT` | 跳过安装/升级时的静默启动配置与卸载时的恢复 |
| `AETHERIS_SKIP_HARDWARE_INIT` | 跳过启用 `aetheris-device-init.service` |
| `AETHERIS_SKIP_UDEV_RELOAD` | 跳过 `udev` 规则重载与触发 |

### 启用 systemd 服务

系统级服务：

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now aetheris-device-init.service
sudo systemctl enable --now aetheris-system-info.service
sudo systemctl enable --now NetworkManager sddm
```

用户级会话服务（在目标桌面用户下执行）：

```bash
systemctl --user daemon-reload
systemctl --user enable --now aetheris-plugin-host.service
systemctl --user enable --now aetheris-music-service.service
```

### 启动会话

- **登录管理器**：重启后由 SDDM 进入 `Aetheris` 会话（`/usr/share/wayland-sessions/aetheris.desktop`，调用 `/usr/bin/aetheris-wayland-session`）。
- **TTY 手动启动**：

```bash
dbus-run-session /usr/bin/aetheris-wayland-session
```

### （可选）启用内置参考示例插件

```bash
aetheris-plugin-host install /usr/lib/aetheris/plugins/hello-plugin --approve --enable
aetheris-plugin-host info
```

---

## 6. 升级、回滚与卸载

`PKGBUILD` 的 `backup=()` 列表保护以下配置文件，升级时不会覆盖本地修改：

- `/etc/aetheris/system-info.toml`
- `/etc/aetheris/aetheris.toml`
- `/etc/sddm.conf.d/90-aetheris.conf`

用户数据目录（`~/.config/aetheris`、`~/.local/share/aetheris`、`~/.cache/aetheris`）在升级与卸载时均不会被删除。

### 原地升级

```bash
sudo pacman -U aetheris-loran-<新版本>-x86_64.pkg.tar.zst
sudo systemctl daemon-reload
sudo systemctl restart aetheris-system-info.service
systemctl --user daemon-reload
systemctl --user restart aetheris-plugin-host.service aetheris-music-service.service
```

### 回滚

```bash
sudo pacman -U aetheris-loran-<上一版本>-x86_64.pkg.tar.zst
```

### 卸载

```bash
sudo pacman -R aetheris-loran
```

> [!WARNING]
> 请勿使用 `pacman -Rsc aetheris-loran`，以免级联移除系统与其他软件共用的运行依赖。

---

## 7. 安装验证与常用排查

| 检查项 | 命令 |
| --- | --- |
| 软件包状态与文件完整性 | `pacman -Q aetheris-loran && pacman -Qkk aetheris-loran` |
| 核心二进制与会话文件 | `ls -l /usr/bin/appAetherisLoran /usr/bin/aetheris-system-info /usr/bin/aetheris-plugin-host /usr/bin/aetheris-input-daemon /usr/bin/aetheris-platform-probe /usr/bin/aetheris-music-service /usr/bin/aetheris-terminal-daemon /usr/bin/aetheris-update /usr/share/wayland-sessions/aetheris.desktop` |
| 系统服务状态 | `systemctl status aetheris-system-info.service aetheris-device-init.service` |
| 用户服务日志 | `journalctl --user -u aetheris-plugin-host.service -u aetheris-music-service.service -b --no-pager -n 80` |
| D-Bus 服务连通性 | `busctl status io.aetheris.SystemInfo1 --no-pager` |
| 平台与显示探测 | `/usr/bin/aetheris-platform-probe system && /usr/bin/aetheris-platform-probe display` |
| 输入设备节点 | `ls -l /dev/input/event* /dev/uinput` |
| 插件运行时目录 | `ls -l "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/aetheris/plugins/"` |
