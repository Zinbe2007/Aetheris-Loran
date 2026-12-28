# 插件开发指南

<p>
  <a href="../README.md">← 返回首页</a> ·
  <a href="architecture.md">架构说明</a> ·
  <a href="plugins/README.md">插件规范索引</a> ·
  仓库地址：<a href="https://github.com/Zinbe2007/Aetheris-Loran">https://github.com/Zinbe2007/Aetheris-Loran</a>
</p>

本文档面向 **Arch Linux `x86_64`** 环境，严格依据仓库当前的 Rust 插件协议（[`services/plugin-protocol`](../services/plugin-protocol/src/lib.rs)）、SDK（[`services/plugin-sdk`](../services/plugin-sdk/src/lib.rs)）、宿主服务（[`services/plugin-host`](../services/plugin-host/src/manager.rs)）、音乐提供方契约（[`services/music-provider-api`](../services/music-provider-api/src/lib.rs)）、C++ 桥接层（[`src/system_service.cpp`](../src/system_service.cpp)）与 QML 扩展槽实现编写。

> [!NOTE]
> 所有插件均以独立子进程运行，宿主绝不使用 `dlopen` 将第三方动态库加载进 `appAetherisLoran` 主进程。核心外壳默认不预装、不启用任何可选第三方插件。

---

## 1. 架构概览与插件类型

### 1.1 分层架构

```mermaid
flowchart TB
    subgraph UI["Qt 6 / QML 外壳 (appAetherisLoran)"]
        Slots["PluginExtensionSlot / HomeView / PowerDialog"]
        MgrPanel["PluginManagerPanel (管理中心)"]
        Focus["FocusManager + Theme (MiSans)"]
    end

    Bridge["C++ SystemService 转发层"]

    subgraph Host["Rust 插件宿主 (aetheris-plugin-host)"]
        CLI["CLI 子命令"]
        DBus["Session D-Bus: io.aetheris.Plugins1"]
        Mgr["Manager (校验 / 安装 / 求解 / 隔离 / 监督)"]
        UDS["Unix Domain Socket (host.sock)"]
    end

    subgraph Plugin["独立插件子进程 (.aethplug)"]
        Daemon["常驻 IPC 模式 (--host-socket)"]
        Oneshot["单次动作模式 (--action / --payload)"]
    end

    Slots --> Bridge
    MgrPanel --> Bridge
    Focus -.-> Slots
    Bridge -->|"QProcess (CLI JSON)"| CLI
    CLI --> Mgr
    DBus --> Mgr
    Mgr --> UDS
    UDS <-->|"UTF-8 JSON Lines"| Daemon
    Mgr -->|"stdout JSON / 硬超时"| Oneshot
```

> [!NOTE]
> 宿主守护进程 `aetheris-plugin-host run` 会在 Session D-Bus 注册 `io.aetheris.Plugins1`（对象路径 `/io/aetheris/Plugins1`），供外部管理工具调用；当前 C++ `SystemService` 主要通过调用 `aetheris-plugin-host` CLI 子命令完成 JSON 转发（`pluginInstallAsync` 为异步，其余方法为同步 `QProcess::waitForFinished`）。

### 1.2 核心组件

| 组件 | 源码 / 安装路径 | 职责 |
| --- | --- | --- |
| `aetheris-plugin-protocol` | `services/plugin-protocol/` · `/usr/share/aetheris/plugin-sdk/plugin-protocol/` | 框架无关协议定义、`Manifest`、`EntrypointKind`、`SettingType`、兼容判定与帧结构 |
| `aetheris-plugin-sdk` | `services/plugin-sdk/` · `/usr/share/aetheris/plugin-sdk/` | 插件侧纯 Rust SDK，封装 `host.sock` 握手、能力注册、配置/状态读写、事件收发与日志 |
| `aetheris-plugin-host` | `services/plugin-host/` · `/usr/bin/aetheris-plugin-host` | 包校验、`.aethplug` 打包/解包、依赖求解、权限管理、进程监督、隔离与 D-Bus/UDS 服务 |
| `aetheris-music-provider-api` | `services/music-provider-api/` · `/usr/share/aetheris/plugin-sdk/music-provider-api/` | 音乐提供方 `MusicProvider` trait、超时/panic 隔离注册表与 RPC 信封 |
| `examples/hello-plugin` | `examples/hello-plugin/` · `/usr/lib/aetheris/plugins/hello-plugin/` | 最小参考示例插件（仅实现常驻 IPC 模式） |
| `examples/mock-plugins` | `examples/mock-plugins/` | 验收测试用多行为纯 Rust Mock 插件（不随系统包安装启用） |

### 1.3 插件运行模式

同一个插件可执行文件可按启动参数支持两种运行模式：

1. **常驻 IPC 模式（`aetheris-plugin-host run` 托管）**：由宿主 `Manager::spawn()` 拉起，通过 `host.sock` 维持双向 JSON Lines 长连接，适合事件订阅/发布、状态持久化、日志上报与 v2 特性调用。
2. **单次动作模式（`invoke_oneshot`）**：由 `aetheris-plugin-host invoke <id> <action>` 或 QML 扩展槽点击触发，进程收到 `--action` 与 `--payload` 后处理完毕，向 `stdout` 输出合法 JSON 对象并退出（受 `invoke_timeout_ms` 硬超时约束）。

### 1.4 扩展点类型（`EntrypointKind`）与当前接入状态

[`services/plugin-protocol/src/lib.rs`](../services/plugin-protocol/src/lib.rs) 共定义了 **19 种**声明式扩展点，严格禁止在字段中出现 Qt/QML 私有标记（`qrc:/`、`.qml`、`qvariant`、`qobject`、`qtquick`、`qt.signal`、`q_signal`、`qmlcomponent`）：

| `kind` 值 | 最低宿主 API | QML 挂载位置 | 当前接入状态 |
| --- | --- | --- | --- |
| `home_entry` | `v1` | `Main.qml` → `HomeView.qml`（Dock 船坞） | 已接入（点击触发 `invokePluginAction`） |
| `media_source` | `v1` | `MediaCenterPage.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `storage_provider` | `v1` | `FileManagerPage.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `settings_entry` | `v1` | `SettingsPage.qml`（`pluginSettingsEntries`） | 已接入（读取展示） |
| `account_provider` | `v1` | 暂无槽位（`FocusManager.qml` 仅预留 `identityGate` 属性） | **预留 / 待实现** |
| `background_service` | `v1` | 无 UI 槽位（仅由常驻 IPC 模式托管生命周期） | **部分预留 / 无专用调度钩子** |
| `topbar_menu_item` | `v2` | `Main.qml` → `PowerDialog.qml`（`pluginMenuItems`） | 已接入（点击触发 `invokePluginAction`） |
| `video_action` | `v2` | `MediaCenterPage.qml` / `VideoPlayerPage.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `video_subtitle_provider` | `v2` | `VideoPlayerPage.qml`（`PluginExtensionSlot`） | 仅槽位动作按钮；实时字幕流注入**待实现** |
| `video_decoder_provider` | `v2` | `VideoPlayerPage.qml`（`PluginExtensionSlot`） | 仅槽位动作按钮；解码管线接入**待实现** |
| `image_viewer_action` | `v2` | `ImageViewerPage.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `browser_menu_action` | `v2` | `BrowserOverlayMenu.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `browser_start_widget` | `v2` | `BrowserStartPage.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `browser_search_provider` | `v2` | `BrowserSettingsView.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `file_context_action` | `v2` | `FileManagerPage.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `terminal_command_provider` | `v2` | `TerminalPage.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `settings_category` | `v2` | `SettingsPage.qml`（`PluginExtensionSlot`） | 已接入（动作调用） |
| `ime_dictionary_provider` | `v2` | `AetherisInputPanel.qml`（读取 `pluginEntrypoints`） | 仅读取入口列表；候选词合并回调**待实现** |
| `ime_theme_provider` | `v2` | `AetherisInputPanel.qml`（读取 `entrypoint.metadata`） | 仅读取首项 `metadata`；完整主题切换流程**待实现** |

### 1.5 音乐提供方契约（`services/music-provider-api`）

仓库为未来可选音乐源插件定义了 `MusicProvider` trait 与 `MusicProviderRegistry`（`MUSIC_PROVIDER_API_VERSION = 1`）：

- 提供 `descriptor`、`search`、`browse`、`get_track`、`resolve_stream`、`fetch_artwork`、`fetch_lyrics`、`auth_state`、`on_playback_event` 方法；
- `MusicProviderRegistry` 内置单调用超时、`catch_unwind` panic 隔离与连续失败降级（默认 `max_consecutive_failures = 3`）；
- `error.rs` 中预留了 `MUSIC_PROVIDER_DBUS_INTERFACE = "io.aetheris.MusicProvider1"` 以及 pub/sub 主题 `music.provider.request`、`music.provider.response`、`music.playback.event`、`music.provider.status`。

> [!WARNING]
> **预留 / 待实现**：当前仅本地音乐服务 `services/local-music` 实现了 `LocalMusicProvider`；仓库中尚无进程注册或服务 `io.aetheris.MusicProvider1`，也尚未在宿主与 `local-music` 之间接通上述 `music.*` pub/sub 路由。

---

## 2. 环境要求

| 项目 | 要求 |
| --- | --- |
| 操作系统与架构 | Arch Linux `x86_64` |
| Rust 工具链 | `stable`，edition `2024`，MSRV `1.89`（见 [`Cargo.toml`](../Cargo.toml)） |
| 系统包（运行与验证） | `aetheris-loran`（提供 `/usr/bin/aetheris-plugin-host` 与 `/usr/share/aetheris/plugin-sdk/`） |
| 调试工具（可选） | `gdbus` / `busctl`（查询 `io.aetheris.Plugins1`）、`sha256sum` |

---

## 3. 目录结构与安装路径

### 3.1 插件工程与打包目录

一个合法的插件目录（或打包后的 `.aethplug` 归档）结构如下：

```text
my-plugin/
├── manifest.toml            # 必需（或使用等效的 manifest.json）
├── bin/
│   └── my-plugin            # 必需，路径须与 manifest.executable 一致（安装时自动 chmod 0755）
└── assets/                  # 可选，相对路径资源（禁止符号链接、设备节点与 .. 穿越）
```

`.aethplug` 是 gzip 压缩的 tar 归档（`ARCHIVE_EXTENSION = "aethplug"`），安全上限定义于 `services/plugin-protocol/src/lib.rs`：

| 常量 | 限制值 |
| --- | --- |
| `MAX_ARCHIVE_BYTES` | `64 MiB` |
| `MAX_EXTRACTED_BYTES` | `256 MiB` |
| `MAX_PLUGIN_FILE_BYTES` | `128 MiB` |
| `MAX_ARCHIVE_ENTRIES` | `2048` |
| `MAX_FRAME_BYTES` | `1 MiB`（单条 JSON Lines 帧上限） |

### 3.2 宿主与用户数据路径

| 类别 | 路径 | 说明 |
| --- | --- | --- |
| 默认插件安装目录 | `${XDG_DATA_HOME:-$HOME/.local/share}/aetheris/plugins/<id>/` | 升级与卸载默认不清空用户数据 |
| 插件状态与配置 | `<plugins>/state/<id>.toml` | 保存 `enabled`、`approved`、`granted`、`config`、`data`、`restarts`、`quarantined`、`last_error` 等 |
| 插件独立数据目录 | `<plugins>/state/<id>/` | `Config::plugin_data_dir(id)` 返回路径，随 `--purge` 删除 |
| 宿主全局状态 | `<plugins>/state/_host.toml` | 保存 `safe_mode` 等全局开关 |
| 运行时 Socket | `${XDG_RUNTIME_DIR:-/tmp}/aetheris/plugins/host.sock` | 宿主独占监听，插件仅作为客户端连接 |
| 进程 PID 文件 | `${XDG_RUNTIME_DIR:-/tmp}/aetheris/plugins/pids/<id>.pid` | 供 CLI 停用/卸载时发送 SIGTERM/SIGKILL |
| 宿主配置文件 | `$HOME/.config/aetheris/aetheris.toml`，回退 `/etc/aetheris/aetheris.toml` | 支持扁平字段或 `[plugins]` / `[host]` 分段格式 |
| 系统插件目录 | `/usr/lib/aetheris/plugins/` | 系统自带参考插件（如 `hello-plugin`）位置，只读 |
| 插件目录索引 | `/usr/share/aetheris/plugins/catalog.json` | 由 `aetheris-plugin-host catalog` 读取 |
| SDK 源码安装位置 | `/usr/share/aetheris/plugin-sdk/` | 含 `Cargo.toml`、`plugin-protocol/`、`music-provider-api/` |

> [!IMPORTANT]
> 插件**不得**向 `/usr`、`/etc`、`/lib` 等系统只读路径写入任何运行期文件。持久化状态优先通过 SDK `plugin.set_state(...)` 写入 `<plugins>/state/<id>.toml`；若需保存二进制缓存或文件，请写入 `--state-dir` / `AETHERIS_PLUGIN_STATE_DIR` 下的 `<id>/` 子目录或 `$XDG_DATA_HOME` / `$XDG_CONFIG_HOME` 下的插件独立目录。

---

## 4. Manifest 与配置规范

### 4.1 宿主配置（`aetheris.toml`）

[`services/plugin-host/src/config.rs`](../services/plugin-host/src/config.rs) 支持扁平与分段（`[plugins]` / `[host]`）两种 TOML 格式，拒绝未知字段（`deny_unknown_fields`）：

| 字段 | 所在段 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `directory` | `[plugins]` | `$XDG_DATA_HOME/aetheris/plugins` | 插件安装根目录（须为绝对路径） |
| `runtime_directory` | `[plugins]` | `$XDG_RUNTIME_DIR/aetheris/plugins` | Socket 与 PID 目录（须为绝对路径） |
| `catalog_file` | `[plugins]` | `None` | 可选本地 catalog JSON 路径 |
| `default_permissions` | `[plugins]` | `[]` | 自动授予的权限列表（`/etc/aetheris/aetheris.toml` 默认为 `["events_subscribe", "config_read", "log_write"]`） |
| `require_signature` | `[plugins]` | `false` | 强制要求签名（见下方预留说明） |
| `socket` | `[plugins]` | `<runtime_directory>/host.sock` | 自定义 Socket 路径 |
| `shutdown_timeout_secs` | `[host]` | `5` | 停止子进程等待上限（`manager.rs::stop()` 内实际钳制为 `1..=2` 秒） |
| `restart_delay_secs` | `[host]` | `1` | 崩溃重启间隔秒数 |
| `max_restarts` | `[host]` | `3` | 连续崩溃触发自动隔离的阈值 |
| `invoke_timeout_ms` | `[host]` | `3000` | 单次 `invoke_oneshot` 调用硬超时（下限钳制 `200` ms） |

### 4.2 插件 Manifest（`manifest.toml` / `manifest.json`）

所有结构体均启用 `#[serde(deny_unknown_fields)]`，拼写错误或未定义字段会直接校验失败。

| 字段 | 必需 | 类型与规则 | 作用 |
| --- | --- | --- | --- |
| `manifest_version` | 是 | `u32`，固定为 `1` | 清单格式版本 |
| `id` | 是 | `1..=64` 位 ASCII 字母/数字/`-`/`_` | 唯一标识，安装后须与目录名一致 |
| `name` / `description` / `author` | 是 | 字符串（`name`/`author` 不可为空） | 展示元数据 |
| `version` | 是 | SemVer 字符串 | 与握手时上报的版本严格比对 |
| `license` / `icon` | 否 | 字符串 | 许可证标识与图标语义名/包内相对路径 |
| `min_api_version` | 条件 | `u32`（省略时回退读取旧字段 `api_version`） | 最低兼容层 API 版本 |
| `target_api_version` | 否 | `u32`（须 `>= min_api_version`） | 决定新特性门控与 `effective_api_version` |
| `api_version` | 否 | `u32` | 旧版兼容字段，自动映射至 `min_api_version`/`target_api_version` |
| `min_shell_version` | 否 | SemVer（默认 `"0.10.0"`） | 最低壳层版本（见第 8 节已知限制） |
| `executable` | 是 | 包内相对路径（禁 `/`、`\`、`..`） | 插件可执行文件入口 |
| `entrypoint` | 否 | 字符串 | 常驻 IPC 启动时额外追加的位置参数 |
| `entrypoints` | 否 | `[[entrypoints]]` 数组 | 声明式 UI/服务扩展点 |
| `permissions` | 否 | `Permission` 枚举数组（禁重复） | 权限白名单 |
| `capabilities` | 否 | 字符串数组 | `Request::Register` 允许声明的能力集合 |
| `depends` | 否 | `BTreeMap<id, VersionReq>`（别名 `dependencies`） | 必需前置插件及 SemVer 范围 |
| `optional_depends` | 否 | `BTreeMap<id, VersionReq>` | 可选依赖（版本不符仅产生 warning） |
| `conflicts` | 否 | `BTreeMap<id, VersionReq>` | 双向互斥冲突声明 |
| `settings_schema` | 否 | 数组或表（别名 `config_schema`） | 声明式设置表单（宿主动态渲染与校验） |
| `checksum` | 否 | `{ algorithm = "sha256", executable_sha256, files }` | 完整性校验（64 位十六进制 SHA-256） |
| `default_enabled` | 否 | 布尔（默认 `false`） | 安装后是否默认尝试启用（仍需 `approved == true`） |
| `source` | 否 | 字符串 | 来源标识（如 `"local"`） |
| `signature` | 否 | `{ algorithm = "ed25519", public_key, digest }` | **预留 / 待实现**：未配置受信任公钥库前，任何带 `signature` 的包都会被拦截并返回 `signature_unverified` |

#### `[[entrypoints]]` 字段

| 字段 | 必需 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `id` | 是 | — | 扩展点 ID（同插件内唯一，遵循 `valid_plugin_id`） |
| `kind` | 是 | — | 见 1.4 节 19 种 `EntrypointKind` |
| `label` | 是 | — | 展示名称（禁止含 Qt/QML 私有 token） |
| `description` / `icon` | 否 | `None` | 描述与图标语义名 |
| `action` | 否 | `"describe"` | `PluginExtensionSlot` 调用 `invokePluginAction` 时传入的动作名 |
| `min_api_version` | 否 | `1` | 实际要求版本为 `max(min_api_version, kind.required_host_api())` |
| `metadata` | 否 | `{}` | 键值元数据（同样校验禁止含 Qt/QML 私有 token） |

#### `settings_schema` 字段

支持 `boolean`、`integer`、`number`、`string`、`select`、`path`（`path` 要求宿主 API `v2`）。支持属性：`label`、`description`、`default`、`min`、`max`、`step`、`min_len`、`max_len`、`options`（`select` 必填，`[{ value, label }]`）、`path_kind`（`"file"` 或 `"directory"`）、`required`、`min_api_version`。

### 4.3 单向 API 兼容性与生命周期状态

当前常量：`HOST_API_VERSION = 2`，`MIN_SUPPORTED_API_VERSION = 1`。

| 条件 | `CompatibilityStatus` | 结果 |
| --- | --- | --- |
| `min_api_version > 2` | `host_api_too_old` | 硬拦截安装与启用 |
| `min_api_version < 1` | `deprecated_api_unsupported` | 拒绝安装，标记接口过旧 |
| `1 <= min_api_version <= 2` 且 `min(target_api_version, 2) < 2` | `legacy_api` | 允许兼容运行；v2 扩展点、`path` 控件与 `HostFeatureV2` 被门控拦截（`api_feature_gated`） |
| `1 <= min_api_version <= 2` 且 `min(target_api_version, 2) == 2` | `compatible` | 完整解锁当前宿主能力 |

受门控的 v2 特性常量：`host.v2.metrics`、`host.v2.entrypoint_dispatch`、`host.v2.topbar_menu`、`host.v2.advanced_schema`。

生命周期枚举 `PluginLifecycleState`：`not_installed`、`preflight_failed`、`installed_disabled`、`enabled`、`legacy_api`、`pending_restart`、`deprecated_api_unsupported`、`error`、`uninstalling`。

---

## 5. 最小可用开发示例（Rust 双模式插件）

以下示例严格基于 [`examples/hello-plugin`](../examples/hello-plugin/src/main.rs) 与 [`examples/mock-plugins`](../examples/mock-plugins/src/main.rs) 的真实 API，同时支持常驻 IPC 与单次 `--action` 调用，确保既能被 `aetheris-plugin-host run` 监督，也能响应 QML 扩展槽点击。

### 5.1 `Cargo.toml`

在仓库工作区外开发时，可引用安装到 `/usr/share/aetheris/plugin-sdk/` 的 SDK：

```toml
[package]
name = "aetheris-sample-plugin"
version = "1.0.0"
edition = "2024"
rust-version = "1.89"

[dependencies]
aetheris-plugin-protocol = { path = "/usr/share/aetheris/plugin-sdk/plugin-protocol" }
aetheris-plugin-sdk = { path = "/usr/share/aetheris/plugin-sdk" }
serde_json = "1"
tokio = { version = "1", features = ["macros", "rt-multi-thread"] }
toml = "0.9"
```

### 5.2 `manifest.toml`

```toml
manifest_version = 1
id = "sample-plugin"
name = "示例扩展插件"
version = "1.0.0"
description = "演示常驻 IPC、单次动作调用与声明式设置"
author = "Your Name"
license = "GPL-3.0-or-later"
icon = "apps"
min_api_version = 1
target_api_version = 2
min_shell_version = "0.10.0"
executable = "bin/aetheris-sample-plugin"
permissions = ["events_subscribe", "events_publish", "config_read", "state_read_write", "log_write"]
capabilities = ["sample.echo"]
default_enabled = false
source = "local"

[[entrypoints]]
id = "sample_home"
kind = "home_entry"
label = "示例扩展"
description = "演示从首页船坞触发单次动作"
icon = "apps"
action = "describe"
min_api_version = 1

[settings_schema.greeting]
type = "string"
label = "问候语"
description = "响应事件时返回的文本"
default = "你好，Aetheris"
min_len = 1
max_len = 64

[checksum]
algorithm = "sha256"
executable_sha256 = "<替换为 sha256sum 输出的 64 位小写哈希>"
```

### 5.3 `src/main.rs`

```rust
use aetheris_plugin_protocol::{LogLevel, Notification};
use aetheris_plugin_sdk::Plugin;
use serde_json::{Value, json};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let mut args = std::env::args().skip(1);
    let mut socket: Option<String> = None;
    let mut plugin_id: Option<String> = None;
    let mut action: Option<String> = None;
    let mut payload_raw: Option<String> = None;
    let mut state_dir: Option<String> = None;

    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--host-socket" => socket = args.next(),
            "--plugin-id" => plugin_id = args.next(),
            "--action" => action = args.next(),
            "--payload" => payload_raw = args.next(),
            "--state-dir" => state_dir = args.next(),
            _ => {}
        }
    }

    let id = plugin_id
        .or_else(|| std::env::var("AETHERIS_PLUGIN_ID").ok())
        .unwrap_or_else(|| "sample-plugin".into());

    // 单次动作模式（供 PluginExtensionSlot / home_entry / invoke CLI 调用）
    if let Some(act) = action {
        let payload: Value = serde_json::from_str(payload_raw.as_deref().unwrap_or("{}"))
            .unwrap_or_else(|_| json!({}));
        let _data_dir = state_dir.map(|d| format!("{d}/{id}"));
        let output = match act.as_str() {
            "describe" => json!({
                "ok": true,
                "plugin_id": id,
                "action": act,
                "message": "示例扩展响应成功",
                "payload": payload
            }),
            _ => json!({
                "ok": false,
                "code": "unknown_action",
                "message": format!("未支持的动作：{act}")
            }),
        };
        println!("{output}");
        return Ok(());
    }

    // 常驻 IPC 模式（由 aetheris-plugin-host run 托管）
    let socket = socket
        .or_else(|| std::env::var("AETHERIS_PLUGIN_SOCKET").ok())
        .ok_or("--host-socket or --action is required")?;

    let min_api = std::env::var("AETHERIS_PLUGIN_MIN_API")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(1);
    let target_api = std::env::var("AETHERIS_PLUGIN_TARGET_API")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(2);

    let mut plugin = Plugin::connect_with_api(
        &socket,
        &id,
        env!("CARGO_PKG_VERSION"),
        min_api,
        target_api,
        vec!["sample.echo".into()],
    )
    .await?;

    let cfg = plugin.config().await?;
    let greeting = cfg
        .get("greeting")
        .and_then(toml::Value::as_str)
        .unwrap_or("你好，Aetheris")
        .to_string();

    plugin.subscribe(vec!["sample.request".into()]).await?;
    plugin.log(LogLevel::Info, "sample-plugin started").await?;

    while let Some(event) = plugin.next_notification().await? {
        match event {
            // 收到宿主停机通知后主动收敛并退出
            Notification::Stopping { .. } => break,
            Notification::Event { topic, payload } if topic == "sample.request" => {
                let count = plugin
                    .state()
                    .await?
                    .get("requests")
                    .and_then(toml::Value::as_integer)
                    .unwrap_or(0)
                    + 1;
                plugin
                    .set_state(toml::Value::Table(
                        [("requests".to_owned(), toml::Value::Integer(count))]
                            .into_iter()
                            .collect(),
                    ))
                    .await?;
                plugin
                    .publish(
                        "sample.response".into(),
                        json!({ "greeting": greeting, "requests": count, "received": payload }),
                    )
                    .await?;
            }
            _ => {}
        }
    }
    Ok(())
}
```

### 5.4 QML 侧扩展槽契约与前端约束

插件不会直接加载自定义 `.qml` 文件进主进程；宿主统一通过 [`qml/components/PluginExtensionSlot.qml`](../qml/components/PluginExtensionSlot.qml) 渲染声明式入口（支持 `displayMode`: `"pills"` | `"sidebar"` | `"rows"` | `"cards"`），并遵守以下约束：

1. **10 英尺大屏与焦点治理（[`qml/services/FocusManager.qml`](../qml/services/FocusManager.qml)）**：
   - 所有弹窗与管理面板必须响应 `handleGamepadAction(action)`（`"up"` / `"down"` / `"left"` / `"right"` / `"confirm"` / `"back"`）以及对应方向键、`Return`/`Enter`/`Select`、`Esc`。
   - 宿主页面只允许暴露 `captureFocusContext()`、`restoreFocusContext(ctx)` 与 `focusDefaultFocus()`，不跨页维护私有焦点状态；子弹窗关闭时必须把焦点恢复到触发前的区域或条目。
   - 重型子面板须使用 `Loader` 按需加载、关闭即销毁释放；页面切走或进入后台时应停止无效轮询与动画，插件常驻进程则应仅在事件驱动下工作，收到 `Notification::Stopping` 立即退出。
2. **视觉与字体（[`qml/theme/Theme.qml`](../qml/theme/Theme.qml)）**：
   - 宿主在 `main.cpp` 的 `installBundledFonts()` 中注册唯一正文字体 `MiSans`（`Regular` / `Medium` / `Demibold` / `Bold`），并通过 `Theme.fontFamily` / `Theme.fontFamilyDisplay` 提供。扩展 UI 统一继承 `theme.fontFamily`，不硬编码其他杂项字体。
   - 统一使用 `theme.paper` / `theme.paperCard` / `theme.paperElevated` / `theme.ink` / `theme.inkSecondary` / `theme.focusInk` / `theme.focusInkText` / `theme.focusWarm` / `theme.accentWarm` 等低饱和暖米白（及深色炭墨）令牌与 `theme.scale` 连续缩放函数，不添加冗余装饰或高饱和色块。
3. **MiSans 字体授权提示（独立，非开源）**：
   - 若插件自行提供文档或分发素材，不得提取、二次改编或单独再分发宿主内嵌的 **MiSans** 字体文件。MiSans 为小米科技免费商用授权（非开源），独立于项目源码 `GPL-3.0-or-later` 协议之外，完整条款见 [`licenses/texts/MiSans.txt`](../licenses/texts/MiSans.txt) 与 [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md)。

---

## 6. 通信协议、权限与架构边界

### 6.1 Unix Domain Socket 帧协议

单条请求格式：`{"id": 1, "request": { ... }}`（以 `\n` 结尾，UTF-8，上限 `1 MiB`）。

| `Request` 变体 | 所需 `Permission` | 说明 |
| --- | --- | --- |
| `Initialize` | 无 | 握手并校验版本与兼容性（须为首个请求） |
| `Register` | 无 | 注册 `capabilities`（须全部在 `manifest.capabilities` 中声明） |
| `Ping` / `Shutdown` | 无 | 心跳检测 / 正常退出 |
| `GetConfig` | `config_read` | 读取经 `settings_schema` 校验合并后的配置表 |
| `GetState` / `SetState` | `state_read_write` | 读写 `<plugins>/state/<id>.toml` 中的 `data` 表 |
| `Subscribe` / `Unsubscribe` | `events_subscribe` | 订阅或取消主题事件 |
| `Publish` | `events_publish` | 向订阅了对应 `topic` 的在线会话广播事件（单目标超时 2s） |
| `Log` | `log_write` | 向宿主输出 `[aetheris:<id>]` 结构化日志 |
| `HostFeatureV2` | 无（受 API 门控） | 仅当 `effective_api_version >= 2` 时允许调用，否则返回 `api_feature_gated` |

宿主注入环境变量（常驻 IPC 模式）：`AETHERIS_PLUGIN_ID`、`AETHERIS_PLUGIN_VERSION`、`AETHERIS_PLUGIN_MIN_API`、`AETHERIS_PLUGIN_TARGET_API`、`AETHERIS_PLUGIN_SOCKET`、`AETHERIS_HOST_API_VERSION`。

宿主注入环境变量（单次动作模式）：`AETHERIS_PLUGIN_ID`、`AETHERIS_PLUGIN_STATE_DIR`。

### 6.2 Session D-Bus 接口（`io.aetheris.Plugins1`）

对象路径：`/io/aetheris/Plugins1`（[`services/plugin-host/src/dbus.rs`](../services/plugin-host/src/dbus.rs)），全部方法返回 JSON 字符串：

`HostStatus()`、`ListPlugins()`、`Entrypoints(kind)`、`Preflight(source)`、`Install(source, approve, enable, preserve_config)`、`Uninstall(id, purge_data, cascade_disable)`、`SetEnabled(id, enabled, cascade)`、`Quarantine(id)`、`DisableErrored()`、`SetSafeMode(enabled)`、`GetSettings(id)`、`SetConfig(id, patch_json)`、`ResetConfig(id)`、`BrowseFs(path)`、`Invoke(id, action, payload_json)`。

### 6.3 权限枚举与强制状态

| `Permission` | 需用户确认 | 运行时强制状态 |
| --- | --- | --- |
| `events_subscribe` / `config_read` / `log_write` | 否 | 已强制校验 |
| `events_publish` / `state_read_write` | 是 | 已强制校验 |
| `network_client` / `files_read` / `files_write` / `process_spawn` | 是 | **预留 / 待实现**（枚举与确认标记已存在，宿主尚未提供对应受控请求与沙箱） |

### 6.4 架构边界约束

插件**严禁**绕过宿主直接接管以下系统基础设施：

- `systemd` / `systemd-logind`（关机、重启、待机门禁与会话生命周期由宿主及 `aetheris-platform-probe` 统一管理）；
- `UPower` 与电源策略；
- `libinput` / `evdev` / `/dev/uinput`（输入热插拔、死区、去重与串行音量/静音队列由 `aetheris-input-daemon` 独占）；
- `wlroots` / `labwc` 合成器私有接口与显示输出切换；
- 其他插件的安装目录、状态文件或未授权的 D-Bus 系统服务。

---

## 7. 本地打包、调试与验证

### 7.1 编译与打包 `.aethplug`

```bash
# 1. 编译插件二进制
cargo build --release --locked

# 2. 组装打包目录并计算可执行文件 SHA-256
mkdir -p dist/sample-plugin/bin
cp target/release/aetheris-sample-plugin dist/sample-plugin/bin/
sha256sum dist/sample-plugin/bin/aetheris-sample-plugin
# 将哈希填入 dist/sample-plugin/manifest.toml 的 executable_sha256

# 3. 使用宿主打包命令生成 .aethplug 归档
aetheris-plugin-host pack dist/sample-plugin dist/sample-plugin-1.0.0.aethplug --json
```

### 7.2 预检、安装、调用与卸载

```bash
# 只读预检（版本兼容、依赖冲突、校验和）
aetheris-plugin-host preflight dist/sample-plugin-1.0.0.aethplug --json

# 安装并授权启用（带进度 JSON 行输出）
aetheris-plugin-host install dist/sample-plugin-1.0.0.aethplug --approve --enable --progress --json

# 查看宿主状态、插件列表与活跃扩展点
aetheris-plugin-host host-status --json
aetheris-plugin-host list --json
aetheris-plugin-host entrypoints --kind home_entry --json

# 读写配置
aetheris-plugin-host settings sample-plugin --json
aetheris-plugin-host set-config sample-plugin --json '{"greeting":"欢迎使用"}'
aetheris-plugin-host reset-config sample-plugin --json

# 触发单次动作调用
aetheris-plugin-host invoke sample-plugin describe --json '{"from":"cli"}'

# 卸载（默认保留 state/<id>.toml；加 --purge 彻底清除；有反向依赖时加 --cascade）
aetheris-plugin-host uninstall sample-plugin --json
```

### 7.3 调试与隔离验证

```bash
# 查看用户级宿主服务状态与日志
systemctl --user status aetheris-plugin-host.service
journalctl --user -u aetheris-plugin-host.service -b --no-pager -n 80

# 验证 Session D-Bus 接口
busctl --user call io.aetheris.Plugins1 /io/aetheris/Plugins1 io.aetheris.Plugins1 HostStatus

# 安全模式与一键禁用异常插件
aetheris-plugin-host safe-mode on --json
aetheris-plugin-host disable-errored --json
aetheris-plugin-host safe-mode off --json

# 在仓库内运行插件协议、宿主集成与 Mock 测试
cargo test -p aetheris-plugin-protocol -p aetheris-plugin-host -p aetheris-music-provider-api --locked
cargo clippy --workspace --all-targets -- -D warnings
```

---

## 8. 常见问题与已知限制

| 现象 / 错误码 | 原因 | 处理方式 |
| --- | --- | --- |
| `host_api_too_old` | `min_api_version > 2` | 降低要求或更新宿主版本 |
| `deprecated_api_unsupported` | `min_api_version < 1` | 升级插件至 `min_api_version >= 1` |
| `api_feature_gated` | `target_api_version < 2` 但声明或调用了 v2 扩展点、`path` 设置项或 `HostFeatureV2` | 适配 v2 并设置 `target_api_version = 2`，或移除 v2 特性 |
| `requires Shell >= ...` | 当前 `plugin-protocol` 将 `MIN_SHELL_VERSION` 固定为 `"0.10.0"`，高于该值的 `min_shell_version` 会被校验拒绝 | 暂保持 `min_shell_version = "0.10.0"` |
| `plugin version mismatch` | 握手时 `Request::Initialize.version` 与 `manifest.toml` 的 `version` 不一致 | 保持 `Cargo.toml` 版本与 `manifest.toml` 完全同步 |
| `handshake_timeout` / 自动隔离 | 常驻模式未在 5 秒内完成 `Initialize` 握手，或崩溃超过 `max_restarts` | 检查可执行权限与 `--host-socket` 处理逻辑；修复后重新 `enable` |
| `signature_unverified` | 宿主尚未配置受信任 Ed25519 公钥库 | 暂勿在 `manifest.toml` 中填入 `signature` 字段 |
| `blocked_by_dependents` | 仍存在依赖该插件的已安装插件 | 先停用/卸载依赖方，或在确认后附加 `--cascade` |
| `safe_mode_active` | `~/.local/share/aetheris/plugins/state/_host.toml` 开启了安全模式或设置了 `AETHERIS_PLUGIN_SAFE_MODE=1` | 执行 `aetheris-plugin-host safe-mode off` 并检查环境变量 |
| `invoke` 调用示例 `hello-plugin` 报错 | 参考示例 `hello-plugin` 仅实现了常驻 `--host-socket` 模式，未处理 `--action` 参数 | 如需支持扩展槽点击，请参照第 5.3 节或 `examples/mock-plugins` 同时实现单次动作分支 |
| `missing manifest.toml` 或目录名不匹配 | 安装目录名与 `manifest.id` 不一致 | 确保解压或安装目录名严格等于 `id` |
| 配置修改后未立即生效 | 修改 `set-config` 后已启用插件会被标记为 `pending_restart` | 执行 `disable` + `enable` 或重启 `aetheris-plugin-host.service` |
