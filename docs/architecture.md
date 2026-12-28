# 架构说明

<p>
  <a href="../README.md">← 返回首页</a> ·
  仓库地址：<a href="https://github.com/Zinbe2007/Aetheris-Loran">https://github.com/Zinbe2007/Aetheris-Loran</a>
</p>

Aetheris 观澜 · Loran 面向 **Arch Linux `x86_64`** 与原生 **Wayland (`labwc`)** 会话设计，采用 **Qt 6 / QML 交互外壳 + C++ 轻量桥接层 + Rust 后端服务群** 的分层架构，系统状态与设备控制直接对接 Linux 原生子系统。

---

## 1. 整体协作关系

```mermaid
flowchart TB
    subgraph Session["Wayland 会话与系统接入"]
        SDDM["SDDM 登录入口"]
        Launcher["aetheris-wayland-session"]
        Labwc["labwc 合成器"]
        Fcitx["Fcitx 5 输入法"]
        Udev["udev 规则 (uaccess)"]
    end

    subgraph Shell["交互外壳 (appAetherisLoran)"]
        QML["Qt 6 / QML 页面与组件"]
        Focus["FocusManager 与按需 Loader"]
        CppBridge["C++ 桥接与媒体/网页层"]
    end

    subgraph Rust["Rust 后端服务群 (零 Qt 依赖)"]
        SysInfo["aetheris-system-info"]
        InputD["aetheris-input-daemon"]
        Probe["aetheris-platform-probe"]
        PluginHost["aetheris-plugin-host"]
        MusicSvc["aetheris-music-service"]
        TermD["aetheris-terminal-daemon"]
        UpdateSvc["aetheris-update"]
        ExtPlugin["外部/示例插件 (.aethplug)"]
    end

    subgraph OS["Arch Linux 系统子系统"]
        DBus["D-Bus / systemd-logind / Polkit"]
        Audio["PipeWire / WirePlumber"]
        Net["NetworkManager / UDisks 2"]
        Dev["evdev / uinput / DRM"]
        Media["mpv / Qt WebEngine"]
    end

    SDDM --> Launcher --> Labwc --> Shell
    Launcher --> Fcitx
    QML <--> Focus
    QML <--> CppBridge

    CppBridge <-->|"System D-Bus (io.aetheris.SystemInfo1)"| SysInfo
    CppBridge <-->|"JSON Lines"| InputD
    CppBridge -->|"CLI / JSON"| Probe
    CppBridge <-->|"Session D-Bus (io.aetheris.Plugins1) / UDS"| PluginHost
    CppBridge <-->|"IPC"| MusicSvc
    CppBridge <-->|"JSON Lines (PTY/VT)"| TermD
    CppBridge -->|"CLI / Polkit"| UpdateSvc
    PluginHost <-->|"Unix Domain Socket"| ExtPlugin

    SysInfo --> DBus
    InputD --> Dev
    InputD --> Audio
    Udev --> Dev
    CppBridge --> Net
    CppBridge --> Media
    CppBridge --> DBus
    UpdateSvc --> DBus
```

---

## 2. 模块边界与职责

### 2.1 Qt 6 / QML 与 C++ 外壳层（`appAetherisLoran`）

| 模块 / 路径 | 职责边界 |
| --- | --- |
| `main.cpp` / `Main.qml` | 应用启动、嵌入式字体注册（`MiSans` / `MaterialIconsRound`）、QtWebEngine 沙箱门禁校验与根视图生命周期管理。仅保留 `HomeView` 与全局覆盖层常驻，其余页面通过按需 `Loader` 创建与销毁。 |
| `qml/pages/` | 首页、影院预览、应用抽屉、媒体中心、音乐、文件管理、视频播放器、图片查看器、终端与系统设置页面。 |
| `qml/components/` | 顶栏、船坞、卡片、弹窗框架、虚拟键盘、通知覆盖层、音量 OSD、电源菜单、任务切换器与各类管理面板。 |
| `qml/services/` | QML 侧状态与控制封装（含单例 `NotificationCenter`、`FeatureStatus`、`WeatherService`、`TaskManager`）。 |
| `qml/browser/` / `qml/web/` | 嵌入式浏览器 UI、标签切换、书签与历史视图、虚拟指针与空间焦点环。 |
| `qml/theme/` | 主题色板、`ScaleManager` 连续自适应缩放与安全边距定义。 |
| `src/gamepad_manager.*` | 薄 JSON Lines 转发层，不包含设备枚举或音频队列逻辑。 |
| `src/terminal/terminal_bridge.*` | 按需拉起与销毁 `aetheris-terminal-daemon`，转发终端快照与输入。 |
| `src/system/system_info_client.*` | 通过 QtDBus 异步读取 `io.aetheris.SystemInfo1` 系统快照。 |
| `src/system/update_service.*` | 异步调用 `aetheris-update` 并轮询更新任务状态。 |
| `src/system/` 其余模块 | `SystemService`、`SystemAdminService`、`PackageManager`、`HardwareInventory` 与 `SystemAppsBridge`。 |
| `src/media/` | `mpv` 视频后端、媒体扫描与缩略图、MPRIS 提供者与 `SystemMediaOrchestrator` 单活动音频焦点仲裁。 |
| `src/browser/` / `src/web/` | 浏览器存储与标签模型、空间焦点导航、输入路由、滚动与返回控制及站点规则。 |
| `src/input/` | Fcitx 5 D-Bus 输入法桥接与输入模式切换。 |
| `src/wayland/` | `wlr-foreign-toplevel-management-unstable-v1` 协议监听与窗口追踪。 |
| `src/webdav/` | 按需使用的 WebDAV 客户端、配置存储（`libsodium` 加密）与同步服务。 |
| `src/security/webengine_sandbox_guard.*` | 在 `QtWebEngineQuick::initialize()` 前校验环境与 user namespace，拒绝关闭沙箱的配置。 |
| `src/licenses/license_registry.*` | 读取随包安装的 `licenses/notices.json` 与 `licenses/texts/`，向设置页提供开源声明与独立字体授权数据。 |

### 2.2 Rust 后端服务群（`services/`）

Rust workspace（[`Cargo.toml`](../Cargo.toml)，`edition = "2024"`，`rust-version = "1.89"`）下的服务均不依赖 Qt/QML：

| Crate 目录 | 产物 / 类型 | 职责边界 |
| --- | --- | --- |
| `services/system-info` | `aetheris-system-info` | 只读、无特权的系统信息服务，在 System D-Bus 上暴露 `io.aetheris.SystemInfo1`（主机名、内核、CPU、内存、根分区、运行时长与采样窗口）。 |
| `services/platform-core` | `aetheris-platform-probe`、`aetheris-input-daemon` | 平台基础原语库与双守护/探测工具：`probe` 负责电源待机门禁、显示模式、渲染器、网络分类、媒体预检与目录权限校验；`input-daemon` 负责 `evdev` 热插拔、设备分类、摇杆死区、按键去重与串行原子音量/静音队列。 |
| `services/plugin-protocol` | 库 crate | 框架无关的插件通信协议、Manifest 模型、扩展点、声明式 `settings_schema` 与兼容判定。 |
| `services/plugin-sdk` | 库 crate | 面向 Rust 插件开发者的 SDK（握手、API 协商、事件订阅/发布、配置与状态读写、日志）。 |
| `services/plugin-host` | `aetheris-plugin-host` | 用户态插件宿主，负责 `.aethplug` 校验与原子安装/卸载、SemVer 依赖求解、安全模式与异常隔离、Unix Domain Socket 监督及 Session D-Bus `io.aetheris.Plugins1`。 |
| `services/music-provider-api` | 库 crate | 音乐提供方统一抽象与契约。 |
| `services/local-music` | `aetheris-music-service` | 本地音乐目录扫描、元数据解析、歌词与索引持久化服务。 |
| `services/terminal` | `aetheris-terminal-daemon` | PTY 会话生命周期、UTF-8 流式解码、ANSI/VT100 解析与回滚缓冲。 |
| `services/update` | `aetheris-update` | 本地包校验、SHA-256、版本对比、快照记录与离线 `pacman -U --needed` 事务执行。 |

> [!NOTE]
> `examples/hello-plugin` 为最小参考示例插件；`examples/mock-plugins` 仅用于插件宿主集成测试，默认不预装启用。

---

## 3. 会话、权限与运行路径

| 类别 | 路径 | 说明 |
| --- | --- | --- |
| Wayland 会话入口 | `/usr/share/wayland-sessions/aetheris.desktop` | 调用 `/usr/bin/aetheris-wayland-session` 启动 `labwc` 与 Shell |
| 合成器与输入法模板 | `/usr/share/aetheris/labwc/rc.xml`、`/usr/share/aetheris/fcitx5/profile` | 会话窗口策略与首次 Fcitx 5 配置模板 |
| 系统级服务单元 | `/usr/lib/systemd/system/aetheris-system-info.service`、`aetheris-device-init.service` | 系统信息 D-Bus 服务与设备初始化 |
| 用户级服务单元 | `/usr/lib/systemd/user/aetheris-plugin-host.service`、`aetheris-music-service.service` | 随图形会话启动的插件宿主与本地音乐服务 |
| 系统级配置（backup） | `/etc/aetheris/system-info.toml`、`/etc/aetheris/aetheris.toml`、`/etc/sddm.conf.d/90-aetheris.conf` | 升级时保留本地修改 |
| Polkit 策略 | `/usr/share/polkit-1/actions/io.aetheris.update.policy` | 本地更新事务提权策略 |
| udev 权限规则 | `/usr/lib/udev/rules.d/70-aetheris-gamepad.rules` | 基于 `TAG+="uaccess"` 授予当前活跃 seat 手柄、遥控器、CEC、音频与 `/dev/uinput` 权限 |
| 插件运行时与数据 | `${XDG_RUNTIME_DIR}/aetheris/plugins/host.sock`、`${XDG_DATA_HOME:-~/.local/share}/aetheris/plugins` | 宿主 Socket 与用户插件安装目录 |
| 字体与许可证数据 | `/usr/share/fonts/misans/`、`/usr/share/aetheris/licenses/notices.json` | MiSans 系统字体注册与运行时声明数据 |

---

## 4. 仓库目录结构

| 目录 / 文件 | 内容 |
| --- | --- |
| `main.cpp` / `Main.qml` | 主程序入口与根 QML 场景 |
| `qml/` | Qt Quick 页面、组件、主题、模型与服务封装 |
| `src/` | C++ 桥接、媒体、浏览器、输入法、Wayland、WebDAV 与安全模块 |
| `services/` | Rust 后端服务、平台核心原语、插件协议与 SDK |
| `session/` | Wayland 会话启动脚本、`labwc` 与 Fcitx 5 配置、设备初始化脚本 |
| `systemd/` | 系统级与用户级 systemd 服务单元及 preset |
| `udev/` | 游戏手柄、遥控器、音频与 `uinput` 权限规则 |
| `packaging/` | Arch `PKGBUILD`、安装钩子、SDDM 主题、Plymouth 主题、fontconfig 与 Polkit 策略 |
| `assets/` | 应用图标、MiSans / MaterialIcons 字体、默认壁纸与首页预览媒体 |
| `resources/` | 网页运行时注入脚本与站点规则示例 |
| `licenses/` | `notices.json` 生成脚本与许可证全文 |
| `examples/` | Rust 参考示例插件与集成测试桩 |
| `tests/` | C++ / Rust / QML / Python 单元与集成测试 |
| `docs/` | 安装、架构、插件、产品、开发规范与发行说明 |

---

## 5. 延伸阅读

- [Aetheris Browser 架构](architecture/AETHERIS_BROWSER_ARCHITECTURE.md)
- [网页运行时架构](architecture/WEB_RUNTIME_ARCHITECTURE.md)
- [输入法架构](architecture/INPUT_METHOD_ARCHITECTURE.md)
- [插件系统说明](plugins/README.md)
- [Wayland 会话与渲染策略](../session/wayland/README.md)
- [Rust 开发政策](development/RUST_POLICY.md)
