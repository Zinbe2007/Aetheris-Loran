# 插件 Manifest、扩展点与 Schema 规范

每个插件必须包含 `manifest.toml`（或等效 `manifest.json`）。所有字段必须完全框架无关，严禁出现 QML 组件名、`qrc:/` 路径、`QVariant`/`QObject` 等前端私有语义。

## 核心字段

| 字段 | 说明 |
|---|---|
| `manifest_version` | 固定为 `1` |
| `id` | 1..=64 位 ASCII 字母、数字、`-`、`_`，须与安装目录名一致 |
| `name` / `description` / `author` | 插件展示信息 |
| `version` | SemVer 字符串 |
| `license` / `icon` | 可选许可证标识与语义图标名（或包内相对路径） |
| `min_api_version` | 运行所需的最低宿主 API 版本（兼容旧版 `api_version` 自动映射） |
| `target_api_version` | 插件适配的兼容层目标版本，决定新特性门控（省略时回落至 `api_version` 或 `min_api_version`） |
| `executable` | 包内相对路径，禁止绝对路径、`..` 与反斜杠 |
| `entrypoints` | 声明式扩展点列表 |
| `depends` | 必需依赖表（兼容旧字段名 `dependencies`） |
| `optional_depends` | 可选依赖表 |
| `conflicts` | 互斥冲突表 |
| `permissions` / `capabilities` | 权限与能力白名单 |
| `settings_schema` | 声明式设置表单描述（兼容旧字段名 `config_schema`） |
| `checksum` | `{ algorithm = "sha256", executable_sha256 = "...", files = { ... } }` |
| `signature` | 预留 Ed25519 签名字段（未配置信任库前带签名包将被拒绝） |
| `default_enabled` | 布尔值，默认 `false` |

## 声明式扩展点 (`[[entrypoints]]`)

- `home_entry`：主页船坞/卡片入口
- `media_source`：本地或在线媒体源提供方
- `storage_provider`：存储或 WebDAV 提供方
- `account_provider`：家庭/账户提供方
- `settings_entry`：系统设置页入口
- `topbar_menu_item`：系统菜单项（v2 起提供，受 `target_api_version >= 2` 门控）
- `background_service`：后台服务钩子

## 声明式设置表单 (`settings_schema`)

支持类型：`boolean`（开关）、`integer`（整数步进/滑块）、`number`（浮点步进）、`select`（单选下拉）、`string`（文本）、`path`（文件/目录路径，v2 起提供）。可声明 `label`、`description`、`default`、`min`/`max`/`step`、`min_len`/`max_len`、`options`、`path_kind`、`required` 与 `min_api_version`。

## UI 全生命周期流程

- **导入与预检**：通过大屏遥控器浏览本地目录或 `.aethplug` 包，先只读预检（版本兼容、依赖冲突、权限与校验和、升级/覆盖/降级与配置保留确认），用户确认后再流式暂存并原子提交。
- **卸载**：支持反向依赖受影响列表提示与“一并停用后卸载”，并允许选择“保留配置”或“彻底删除插件数据”。
- **设置**：单插件页按 `settings_schema` 动态渲染并校验，支持恢复默认与未保存退出确认；全局设置提供安全模式、空间占用、版本窗口信息及一键禁用出错插件。
