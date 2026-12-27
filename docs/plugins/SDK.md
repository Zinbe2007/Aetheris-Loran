# 纯 Rust 插件 SDK 与开发验证

## 接入步骤

1. 在 `Cargo.toml` 中引入 `aetheris-plugin-sdk` 与 `aetheris-plugin-protocol`（系统包安装路径位于 `/usr/share/aetheris/plugin-sdk/`）。
2. 使用 `Plugin::connect_with_api(socket, id, version, min_api_version, target_api_version, capabilities)` 完成兼容层握手与能力注册。
3. 编写 `manifest.toml`（声明 `min_api_version`、`target_api_version`、`entrypoints`、`settings_schema`、`depends`/`conflicts`、`checksum` 与 `default_enabled = false`）。
4. 使用 `aetheris-plugin-host pack <dir> <name>.aethplug` 打包并通过 `preflight` / `install` 验证。

## 纯 Rust Mock 插件与集成测试

`examples/mock-plugins` 与 `services/plugin-host/tests/integration.rs` 提供纯 Rust 验收覆盖（默认不安装到系统、不自动启用）：

1. **当前 API (v2) 插件**：注册 `home_entry` / `topbar_menu_item` 扩展点、完整 `settings_schema` 校验读写、`call_v2_feature` 特性调用与 `.aethplug` 打包安装卸载。
2. **旧版兼容 (v1) 插件**：`min_api_version = 1, target_api_version = 1` 可正常安装运行（`legacy_api`），但调用 v2 特性或声明 v2 控件会被严格门控拒绝 (`api_feature_gated`)。
3. **版本拦截与异常隔离**：覆盖 `min_api_version > HOST_API_VERSION` 硬拦截、`< MIN_SUPPORTED_API_VERSION` 淘汰拒绝、SHA-256 篡改/路径穿越拦截、进程崩溃与超时自动隔离。
4. **依赖与冲突组**：覆盖缺失依赖拦截、版本不匹配、可选依赖、循环依赖检测、互斥冲突及卸载反向依赖提示与级联停用。

运行方式：

```bash
cargo build --workspace --locked
cargo test --workspace --locked
cargo clippy --workspace --locked -- -D warnings
```
