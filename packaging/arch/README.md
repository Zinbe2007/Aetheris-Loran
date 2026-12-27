# Aetheris 1.0.0 Arch Linux 软件包

交付对象是 Wayland Shell 软件包（CMake 主版本 `1.0.0`，Cargo workspace `1.0.0`，Arch 包版本 `1.0.0`）。完整部署与服务启用教程请参阅 [docs/DEPLOYMENT.md](../../docs/DEPLOYMENT.md)。

## 构建

推荐从已提交源码生成不可变 tarball：

```bash
packaging/arch/build-release.sh dist/release-1.0.0
# 仅构建机缺少运行时依赖、但依赖已由目标系统提供时：
packaging/arch/build-release.sh dist/release-1.0.0 --nodeps
```

脚本从 HEAD 生成 tarball、写入真实 SHA256、注入提交号、调用 makepkg，并生成 `SHA256SUMS`。

`PKGBUILD` 是仓库内开发构建入口，使用相对路径 `$startdir/../..`，不包含开发者绝对路径。正式发布必须使用 `PKGBUILD.release`、真实 SHA256 和干净提交。tarball 不包含 `.git`、`build*`、`target`、`node_modules` 或开发环境。

构建流程：Cargo `--release --locked` → CMake/Ninja → `DESTDIR` 安装。启用既有 Rust system-info 服务，安装 Rust 插件宿主、SDK 源码和示例插件。

## 安装、升级与卸载

```bash
sudo pacman -U aetheris-loran-1.0.0-1-x86_64.pkg.tar.zst
sudo pacman -Syu                         # 后续随发行版更新
sudo pacman -R aetheris-loran             # 只卸载本包，不批量删除依赖
```

回滚：`sudo pacman -U <上一版本包>`。不要用 `pacman -Rsc` 清理共享运行依赖。

安装钩子刷新 desktop/icon/font 缓存、systemd 守护进程状态，并通过 `/usr/lib/aetheris/aetheris-silent-boot` 管理可逆的静默启动配置（首次安装备份原始状态至 `/var/lib/aetheris/boot-backup/`，适配 systemd-boot / GRUB、内核启动参数、mkinitcpio `HOOKS` 与 Plymouth 主题；升级时不覆盖原始备份，失败自动回滚；卸载时在 `pre_remove` 自动恢复并保留用户在安装后自行新增的参数）。若需跳过静默启动配置，可设置环境变量 `AETHERIS_SKIP_SILENT_BOOT=1`。Wayland 会话入口为 `/usr/share/wayland-sessions/aetheris.desktop`；不安装 Xorg/Openbox 会话，不要求 XWayland。

## 依赖分层

运行时核心：Qt6 Base/Declarative/Wayland、WebEngine/WebChannel、Multimedia/FFmpeg、SVG、mpv、PipeWire/WirePlumber、NetworkManager、D-Bus、Polkit、UDisks2、labwc、Wayland、wlr-randr、Fcitx5、libsodium、ACL。

可选：Chromium（浏览器/未来在线插件）、xdg-desktop-portal-wlr、Noto CJK、ffmpegthumbnailer。

0.10 起不再依赖 Node.js，不内置任何在线音乐后端，不将第三方在线音乐作为强制依赖。在线音乐未来通过独立插件提供。

## 配置与数据

- `/etc/aetheris/aetheris.toml`：插件宿主默认策略， pacman 作为 backup 保留用户修改。
- `/etc/aetheris/system-info.toml`：既有 Rust 只读系统信息服务。
- 用户插件：`${XDG_DATA_HOME:-~/.local/share}/aetheris/plugins`。
- 插件运行 socket：`${XDG_RUNTIME_DIR:-/tmp}/aetheris/plugins/host.sock`。
- Shell 用户数据：`~/.config/aetheris`、`~/.cache/aetheris`、`~/.local/share/aetheris`，卸载不删除。

插件命令与权限模型见 [插件系统](../../docs/plugins/README.md)。

```bash
aetheris-plugin-host install /usr/lib/aetheris/plugins/hello-plugin --approve --enable
aetheris-plugin-host run
```

插件宿主按会话用户运行，不使用 systemd 常驻服务。只有实际存在的 system-info 服务保留 systemd 单元；未来其他发行版应替换服务部署层，不把 pacman/systemd 写进核心业务。

## 安装验证

```bash
pacman -Q aetheris-loran
ls -l /usr/bin/appAetherisLoran /usr/bin/aetheris-plugin-host
ls -l /usr/share/wayland-sessions/aetheris.desktop
ls -l /usr/share/aetheris/plugin-sdk/Cargo.toml
aetheris-plugin-host info
```

`aetheris-platform-probe` 与 `aetheris-input-daemon` 随本包安装至 `/usr/bin/`，分别提供框架无关的纯 Rust 电源待机能力探测、渲染器与内存探测、显示模式探测、损坏媒体预检与目录权限校验，以及 evdev 输入热插拔/分类/死区/单源去重与串行音频静音/音量控制队列。

在线音乐、WebDAV 及示例 mock 插件默认不预装、不启用。

包结构验证不等于完整物理硬件验收。真机发版前需完成核显/独显硬解、物理外设、HDMI-CEC 与真实挂起冒烟测试。
