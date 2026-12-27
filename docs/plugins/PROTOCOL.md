# 插件协议、状态机与隔离边界

## 隔离与传输边界

- 插件以独立子进程运行，绝不使用 `dlopen` 将插件动态库加载进 Shell 主进程。
- 运行期控制面通过私有 Unix Domain Socket (`host.sock`) + UTF-8 JSON Lines 通信（单帧上限 1 MiB）。
- 宿主守护进程同时在 Session D-Bus 注册 `io.aetheris.Plugins1` (`/io/aetheris/Plugins1`)，供本机 UI 或管理工具统一调用。

## 状态机

宿主对每个插件维护明确生命周期状态：
`not_installed` -> `preflight_failed` -> `installed_disabled` -> `enabled` / `legacy_api` -> `pending_restart` / `deprecated_api_unsupported` / `error` / `uninstalling`。

## 异常隔离与安全模式

- 单次动作调用 (`invoke`) 与握手均有严格超时上限，超时立即终止子进程并记录结构化 `PluginErrorRecord`。
- 插件损坏（清单解析失败、缺失可执行文件、连续崩溃超过 `max_restarts`）仅影响该插件本身，自动标记 `error` 并隔离 (`quarantined = true`)，不会拖垮宿主或 Shell。
- 开启安全模式 (`safe_mode = true`) 后，宿主仅启动核心壳层，挂起并禁止启停全部非核心插件；支持一键禁用全部出错插件。
