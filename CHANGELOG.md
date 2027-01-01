# Changelog

所有面向发行版与开发者的重大变更记录于此文件。

## [1.1.0] - 2027-01-01

### 新增与改进
- 新增一键交互式安装脚本 `install.sh`（支持 `curl -fsSL ... | bash` 与 `--local` 离线安装）：自动检测原生 TTY/UTF-8 环境与语言、Arch 系发行版、`x86_64` 架构、GPU/虚拟机环境与引导器；纯 Bash 可选组件/插件多选菜单；对接 GitHub Releases 自动拉取并校验 `.pkg.tar.zst` 与 `SHA256SUMS`/`.sha256`；完整对齐开机 Plymouth 动画、SDDM 自动登录、fontconfig 中文字体规则、系统/用户 systemd 服务及关机动画全链路。
- 打包与语言契约完善：`packaging/arch/PKGBUILD` 与 `PKGBUILD.release` 同步并补充 `sddm`（`PKGBUILD.release` 补齐 `layer-shell-qt`、`weston`、`qt5-*`、`adwaita-cursors` 与 `-DAETHERIS_TERMINAL_DAEMON_BINARY`）；`aetheris-loran.install` 自动链接/清理 `/etc/fonts/conf.d/99-aetheris-zh-cn.conf`；`SystemService`（C++/QML）新增 `language` 持久化属性（`settings.ini` `[General]/language`，规范化为 `zh_CN` / `en_US`）。
- 文档更新：新增英文版 `README.en.md` 并与 `README.md` 顶部互链，补充一键安装与离线安装说明；版本号统一升级至 `1.1.0`（Arch 包 `pkgver=1.1.0`, `pkgrel=1`）。

## [1.0.0] - 2026-12-26

### 正式版定版与关键修复
- 纯 Rust 输入与静音队列收口：新增 `services/platform-core` 下的 `audio.rs`、`input.rs` 扩展及守护进程 `aetheris-input-daemon`（零 Qt/QML 依赖），接管 evdev 热插拔、设备分类、左摇杆死区与连发、按键单源边沿去重及串行原子静音/音量队列（写前实时读取、写后核实、单调序号），彻底根治 `KEY_MUTE` 双路径竞态（`/dev/uinput` 实测 20/20 严格翻转）；`src/gamepad_manager.cpp` 瘦身为纯 JSON Lines 转发层。
- 焦点治理与视觉对比度：清零 `tests/test_focus_manager.py` 全部 12 条静态违规，补齐 `MusicPage.qml` 的 `focusDefaultFocus` / `captureFocusContext` / `restoreFocusContext` 契约；修复 QML `onFocusInk` 命名与信号处理器冲突（改为 `focusInkText` / `focusInkTextMuted`），统一深浅双色模式下 `PowerDialog`、`AppDrawerPage`、`SettingsPage`、`TopShelf` 与全部插件弹窗的高对比按钮文字。
- 启动体验与插件握手：抑制 PipeWire 冷启动枚举前的瞬态 `No such entity` 音频提示；对齐 `examples/hello-plugin/packaging/manifest.toml` 与工作区版本，并将 `test_system_service` 链接至 `gamepad_manager`。
- 发行收口：版本号由 `1.0.0-rc.1` 正式切为 `1.0.0`（Arch 包 `pkgver=1.0.0`, `pkgrel=1`），发行说明更新为 `docs/release/RELEASE-NOTES-1.0.0.md`，并随包安装 `aetheris-input-daemon`。

## [1.0.0-rc.1] - 2026-12-26

### 变更与优化
- 生命周期与内存收口：将 `Main.qml` 中的 `AppDrawerPage`、`SettingsPage`、`MediaCenterPage`、`MusicPage`、`FileManagerPage`、`VideoPlayerPage` 改为按需同步 `Loader`，仅保留 `HomeView` 与全局覆盖层常驻；切走页面后立即销毁释放内存并消除双页半透明叠影。
- 网页与扩展释放：离开 `web`、`browser` 或动态扩展视图时立即销毁页面实例并注销焦点页，避免 QtWebEngine 常驻。
- 渲染与图片缓存优化：将 `MediaCenterPage`、`FileManagerPage`、`SettingsPage` 中的全屏 `Canvas (Canvas.Threaded + layer.enabled)` 背景氛围光替换为纯 QML `Rectangle + Gradient`；为 `MusicPage`、`MediaCenterPage`、`TopShelf`、`VideoPlayerPage` 的海报与封面补齐 `sourceSize` 与异步加载。
- 主题适配：补齐 `HomeView` 非媒体选中态背景与占位渐变在深色模式下的色板适配；保留 `79f2beb` 顶栏时钟右对齐与分辨率变化实时刷新。
- 打包修复：在 `packaging/arch/PKGBUILD` 与 `PKGBUILD.release` 中补齐 `-DAETHERIS_PLATFORM_PROBE_BINARY`，确保纯 Rust 探测工具 `aetheris-platform-probe` 随包安装至 `/usr/bin/aetheris-platform-probe`。
- 文档与版本：版本号准备为 `1.0.0-rc.1`（Arch 包 `pkgver=1.0.0rc1`, `pkgrel=1`），补齐 `CHANGELOG.md` 与发行说明草案，修正 SDDM 配置注释用语。

### 来自 feat/plugin-subsystem 的既有收口
- 插件宿主：SIGTERM 清理 `host.sock`、禁用插件立即终止子进程、反向依赖卸载拦截、握手版本一致性修正、`systemd --user` 单元完善。
- 纯 Rust 探测与服务：迁移电源待机能力门禁、渲染器/内存/显示模式探测、媒体文件预检、目录权限校验与输入映射至 `services/platform-core`（`aetheris-platform-probe`）；移除旧门户与 8920 端口监听；本地音乐服务增加崩溃自动恢复。
- 交互与合规：统一通知组件并避让 `VolumeOSD`，`PowerDialog` 默认取消与不支持待机拦截，evdev 与 QtWayland 按键去重，中文字体 `fontconfig` 优先级指向 `MiSans`，清除面向用户的禁用词与 Apple Music 残留。

## [0.10.0] - 2026-12-25

- Wayland 核心 Shell（labwc + Qt6/QML）、Rust `aetheris-system-info`、Rust 插件协议/宿主/SDK、本地音乐服务 `local-music` 与 Arch 原生软件包交付。
- 移除 Node.js 与默认内置在线音乐后端，改为按需扩展插件架构。
