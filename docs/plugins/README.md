# Aetheris 插件系统

Aetheris 内置纯 Rust 插件兼容层与加载器（`aetheris-plugin-host`），用户无需额外安装第三方加载器。核心壳层保持单用户与本地媒体最小边界；家庭多用户、在线媒体源、额外存储提供方等可选插件默认不安装、不打包内置、不默认启用，按需导入挂载且互不污染。

## 组件与未来全栈 Rust 迁移边界

- `services/plugin-protocol`：框架无关的公共协议、Manifest 模型、声明式扩展点、声明式 `settings_schema`、生命周期状态机与版本兼容判定（不含任何 Qt/QML/C++ 私有类型）。
- `services/plugin-host`：纯 Rust 内置兼容层与宿主服务，负责 `.aethplug` 包校验解包、原子安装/卸载、SemVer 依赖/冲突/环检测求解器、配置 schema 校验持久化、异常隔离/安全模式、Unix Domain Socket 进程监督与 Session D-Bus (`io.aetheris.Plugins1`) 服务。
- `services/plugin-sdk`：纯 Rust 插件侧 SDK（初始化握手、目标 API 协商、事件订阅发布、配置/状态读写、日志与 v2 特性调用）。
- `examples/hello-plugin`：最小参考插件。
- `examples/mock-plugins` 与 `services/plugin-host/tests/integration.rs`：覆盖四类场景的纯 Rust mock 插件与集成测试（取代早期测试中的 Python 脚本 mock，全部逻辑均为纯 Rust）。

前端边界：当前仅大屏 UI 沿用 Qt6/QML，C++ `SystemService` 仅作无业务状态的 JSON 转发，QML 通过 `Loader` 懒加载管理界面。未来壳层全栈迁移到纯 Rust 前端时，现有兼容层 crate、协议、`.aethplug` 包及已安装插件无需重写业务代码，仅需替换 UI 适配层。

## 运行路径与包格式

- 默认插件目录：`${XDG_DATA_HOME:-~/.local/share}/aetheris/plugins`
- 状态与配置目录：`<plugins>/state/<id>.toml`（宿主全局状态位于 `<plugins>/state/_host.toml`）
- 运行时 Socket：`${XDG_RUNTIME_DIR:-/tmp}/aetheris/plugins/host.sock`
- 统一归档包格式：`.aethplug`（gzip 压缩 tar 归档），限制单文件 <= 128 MiB、归档 <= 64 MiB、解压总额 <= 256 MiB、条目 <= 2048，拒绝符号链接、设备节点与路径穿越。

## 常用宿主命令

```bash
aetheris-plugin-host info
aetheris-plugin-host host-status
aetheris-plugin-host pack <source-dir> <out.aethplug>
aetheris-plugin-host preflight <source-or-aethplug> --json
aetheris-plugin-host install <source-or-aethplug> --approve --enable --progress --json
aetheris-plugin-host list --json
aetheris-plugin-host entrypoints --json
aetheris-plugin-host settings <id> --json
aetheris-plugin-host set-config <id> --json '{"key": "value"}'
aetheris-plugin-host reset-config <id> --json
aetheris-plugin-host enable <id> --json
aetheris-plugin-host disable <id> --json
aetheris-plugin-host quarantine <id> --json
aetheris-plugin-host disable-errored --json
aetheris-plugin-host safe-mode on|off --json
aetheris-plugin-host uninstall <id> [--purge] [--cascade] --json
aetheris-plugin-host run
```

## 相关规范

- [兼容性与特性门控](COMPATIBILITY.md)
- [Manifest 与扩展点规范](MANIFEST.md)
- [协议、生命周期与隔离](PROTOCOL.md)
- [纯 Rust SDK 与开发测试](SDK.md)
