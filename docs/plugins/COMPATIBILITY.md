# 插件兼容性、单向演进与特性门控策略

Aetheris 采用类 iOS 的单向兼容策略：宿主仅维护单一演进的兼容层，不永久并存多套冻结的旧加载器。

## 宿主版本常量

- `HOST_API_VERSION = 2`：当前兼容层最高接口版本。
- `MIN_SUPPORTED_API_VERSION = 1`：当前维护窗口的最低支持下限。

## 三条强制规则

1. **旧兼容层拦截新插件（规则 A）**：
   若 `plugin.min_api_version > HOST_API_VERSION`，硬拦截安装与启用，返回 `host_api_too_old` 结构化错误，提示“当前系统兼容层版本过低，请先更新系统”。
2. **新兼容层运行旧插件但按 `target_api_version` 门控新特性（规则 B）**：
   若 `MIN_SUPPORTED_API_VERSION <= plugin.min_api_version <= HOST_API_VERSION`，允许在兼容模式下安装和运行：
   - 有效接口版本 `effective_api_version = min(target_api_version, HOST_API_VERSION)`。
   - 若 `effective_api_version < HOST_API_VERSION`，插件状态标记为 `legacy_api`（旧版接口 / 暂不支持新特性）。
   - 宿主严格禁止为旧插件暗中补丁或伪造新特性：v2 新增的扩展点（如 `topbar_menu_item`）、v2 设置控件（如 `path` 或显式 `min_api_version = 2` 的字段）及 v2 运行时调用（`HostFeatureV2`）均被严格拦截，返回 `api_feature_gated`。
3. **超过弃用窗口不永久兼容（规则 C）**：
   若 `plugin.min_api_version < MIN_SUPPORTED_API_VERSION`，拒绝安装并标记为 `deprecated_api_unsupported`（接口过旧已停止支持），明确提示需要更新插件。后续演进抬高 `MIN_SUPPORTED_API_VERSION` 常量时，超出窗口的旧插件将按同一规则自然淘汰。

## 依赖、冲突与环检测

- `depends`：必需依赖及 SemVerReq 约束，安装与启用前校验目标已安装且处于可用状态；缺失、版本不匹配、已禁用或处于错误态均拦截并列出具体插件与约束。
- `optional_depends`：可选依赖，缺失不阻断；若已安装则校验版本范围并给出提示。
- `conflicts`：双向互斥冲突检测，任一方声明互斥且版本命中即拦截。
- 循环依赖：对依赖有向图执行三色 DFS 环检测，发现环路立即阻断并返回环路路径。
- 卸载反向依赖：若仍有已启用插件依赖被卸载插件，默认阻断并返回受影响清单，用户可选择“一并停用受影响插件后卸载”。
