# Aetheris Web Runtime：大屏网页输入适配架构

> 版本：v1.1
> 适用组件：`appAetherisLoran`（Qt 6.4 / Qt Quick / QML / C++17）
> 文档日期：2026-11-04
>
> **更新说明**：Aetheris Browser v1.0 已在本 WebView 输入内核之上提供地址栏、
> 多标签、历史、收藏、下载、用户隔离与会话恢复。本文档继续描述底层单页网页
> 输入适配内核；系统浏览器上层架构见 `docs/architecture/AETHERIS_BROWSER_ARCHITECTURE.md`。

---

## 一、开发前架构检查结论

在动工前对现有仓库做了完整核查，结论如下（均以实际代码为准，不做假设）：

| 检查项 | 结论 |
| --- | --- |
| 构建系统 | 根目录 `CMakeLists.txt`，`qt_add_executable` + `qt_add_qml_module`（`URI Aetheris`，`NO_CACHEGEN`），Qt 6.4.2 |
| 网页渲染方案 | **项目此前没有任何 WebEngine / WebView 集成**，全局搜索 `WebEngine/QWebEngine/WebView` 无结果；`browser` 应用项通过 `AppService → AppManager` 拉起外部 `firefox` 进程 |
| 遥控器 / 手柄输入 | `src/gamepad_manager.{h,cpp}` 直接读 evdev，发出 `dpadUp/Down/Left/Right`、`buttonA/B/X/Y/L1/R1/Guide`；QML 侧 `qml/services/GamepadService.qml` 转发；`Main.qml` 集中分发到各页面 |
| Shell 全局快捷键 | `Main.qml` 的 `Shortcut`：`Esc` / `Qt.Key_Back` / `Qt.Key_Menu` / `F12` / 音量键 / `Ctrl+Q`；唯一返回入口为 `rootWindow.handleGlobalBack()` |
| 焦点管理 | `qml/services/FocusManager.qml`：唯一焦点归属、页面历史栈、外部应用快照、`captureContext/restoreContext/focusDefault` |
| 输入法 | `qml/components/AetherisInputPanel.qml` + `qml/services/InputService.qml` + `src/input/fcitx5_input_engine.{h,cpp}`（Fcitx 5 D-Bus InputContext） |
| 外部应用返回 | `AppManager` + `FocusManager.captureForExternalApp/resumeFromExternalApp`，窗口 `lower()/raise()` |
| 测试体系 | `tests/run_all_tests.py` 聚合 28 个套件；集成测试统一用 `Xephyr + Openbox + xdotool` 驱动真实二进制，日志断言以 `[TAG]` 前缀解析 |

**由此确定的实施边界**：不重写网页引擎、不改动既有 Shell 交互，新增一个与 WebEngine 解耦的输入/导航内核 + 一个可选的 WebEngine 视图页面，并把浏览器入口切换为该内置视图。

---

## 二、总体设计

```
┌──────────────────────────── Shell (QML) ─────────────────────────────┐
│  Main.qml                                                            │
│   ├─ FocusManager（唯一焦点归属，原有）                               │
│   ├─ AetherisInputPanel（系统输入法，原有）                            │
│   ├─ WebInputRouter (C++, 窗口事件过滤器)                             │
│   │     └─ 仅在 WebView 持有焦点时介入；Shell 安全快捷键永不拦截        │
│   └─ WebViewPage.qml（动态创建，可选 WebEngine）                       │
│         ├─ WebEngineView（原生空间导航开启，安全策略收紧）              │
│         ├─ WebInputController (C++)  长按/重复/摇杆死区/归属仲裁        │
│         ├─ SpatialFocusNavigator (C++) 纯几何空间焦点选择              │
│         ├─ WebScrollController (C++) 单容器滚动 + 加速度               │
│         ├─ WebBackController (C++) 返回优先级状态机                    │
│         ├─ WebSiteRules (C++) 站点级适配开关                          │
│         ├─ WebPageBridge (C++/QWebChannel) 网页 → 原生状态上报         │
│         └─ WebFocusRing.qml 焦点视觉反馈                              │
└──────────────────────────────────────────────────────────────────────┘
            ▲ 状态上报（仅几何/状态，不含用户输入）        │ 指令
            │                                              ▼
┌───────────────────────── 网页主世界（受控脚本） ───────────────────────┐
│ aetheris_agent.js                                                     │
│  * 默认休眠，原生侧 `__aetheris.start()` 后才工作（可被站点规则禁用）    │
│  * 枚举可交互元素（含开放 Shadow DOM、iframe 容器降级）                 │
│  * 只执行原生下发的“聚焦 / 滚动 / 关闭临时界面 / 写文本”指令            │
│  * 事件驱动：focusin/focusout/scroll + MutationObserver，无轮询          │
└──────────────────────────────────────────────────────────────────────┘
```

**核心原则：脚本只做机制，不做决策。** 方向选择、滚动容器、返回优先级完全由 C++ 决定，脚本只返回候选几何并执行命令。这样算法可以脱离浏览器做单元测试，也避免页面脚本拥有“自主导航”能力。

---

## 三、统一输入映射（`WebInputController`）

| 输入 | 映射 |
| --- | --- |
| 方向键 / D-Pad / 左摇杆 | `up / down / left / right` |
| Enter、Return、Space、手柄 A | `confirm` |
| Esc、Back、手柄 B | `back` |
| Menu、手柄 X/Y | `menu` |
| PageUp / PageDown | 显式滚动（`scrollRequested`） |
| 媒体键 / 手柄 L1 R1 | `mediaRequested(playpause/stop/next/prev)` |
| 可打印字符、Tab、编辑键 | **放行给网页**（原生输入/无障碍行为） |

关键机制：

1. **唯一节拍源**：按下立即触发一次，`repeatDelay=400ms` 后开始以 `repeatInterval=110ms` 重复；Qt 自身的 `autoRepeat` 事件被吞掉，避免“系统重复 + 自研重复”叠加。
2. **释放管理**：`releaseAction()` 精确停止计时器；新动作按下时先安全释放旧动作，避免长按状态泄漏。
3. **摇杆死区 + 迟滞**：激活阈值 `0.30`，解除阈值 `0.30 × 0.62 ≈ 0.186`，且必须回到中位或明确换向才能重新触发；`magnitude` 同时决定重复间隔（80–200ms）。
4. **归属仲裁**：
   - `Ctrl/Alt/Meta` 组合、`F1–F35`、音量键、Tab 一律 `Pass`，Shell 全局安全快捷键永远优先；
   - 仅当 WebView 自身（或其子项）持有 `activeFocusItem` 时 `WebInputRouter` 才处理事件；
   - Web 视图激活时，`Main.qml` 中 `Esc / Key_Back / Key_Menu` 的 `Shortcut` 被置为 `enabled: false`，手柄 D-Pad 的 Shell 分支自然落空 —— 同一按键只会被一个层级处理。
5. **站点规则 = native/off 时**：`navigationEnabled=false`，方向键与确认键交回 Chromium 原生空间导航，但返回/菜单/媒体键仍由 Shell 掌管，保证用户永远能回到桌面。

---

## 四、网页空间焦点导航（`SpatialFocusNavigator`）

1. **原生优先**：`settings.spatialNavigationEnabled = true`。当站点规则为 `native`，或当前候选集合不满足受控导航条件时，按键原样交给 Chromium。
2. **受控补充**：`managed` 模式下由原生算法在候选集合中选择目标。
3. 候选过滤：可见（尺寸/`visibility`/`display`/`opacity`）、未禁用（`disabled`/`aria-disabled`/`inert`）、非“包裹当前焦点的外层容器”、非超大容器（> 当前元素 6 倍面积）。
4. 评分函数（方向锥 + 几何）：

   ```
   primary = 沿移动方向两矩形间隙（相邻/重叠为 0）
   overlap = 垂直方向上的轨道重叠长度
   perp    = max(0, 中心偏移 - overlap/2)
   score   = primary + 1.9×perp + 角度惩罚 + (视口外 ? 260 : 0) + (容器 ? 40 : 0)
   重叠轨道时 score × 0.85
   ```

   方向锥拒绝：`perp > primary×1.8 + 60` 且 `perp > 当前元素横向尺寸×0.75` 时直接丢弃 —— 这是“按向下不会跳到侧边栏”的关键约束。
5. **不会乱跳**：视口外候选仅在 `1.5 屏对角线`内可用，并带 260 分惩罚；无合适目标时返回 `-1`，交由滚动策略处理。
6. **视觉反馈**：`WebFocusRing` 只在网页上方绘制描边 + 轻微外发光，不修改站点 CSS、不拦截鼠标、不参与焦点。
7. **自动滚动**：聚焦后调用 `scrollIntoView({block:'nearest', inline:'nearest'})`，保证目标进入视口且不做整屏跳动。
8. **动态内容**：`MutationObserver`（`childList` + `class/style/hidden/aria-hidden/disabled` 属性）标记脏位，下一次快照重建候选表；无任何轮询。
9. **Shadow DOM**：递归开放 shadow root；关闭的 shadow root 与跨域 iframe 无法访问，降级为“容器级候选”，并可通过站点规则切换 `native` 交给 Chromium。

---

## 五、滚动策略（`WebScrollController`）

1. 顺序固定：**先焦点、后滚动**。只有当前方向不存在合理焦点目标时才进入滚动。
2. **单容器原则**：候选滚动链按“最内层 → 最外层”排序，命中第一个该方向仍有剩余滚动量的容器即停止，因此页面与内部容器不会同时滚动。
3. 速度策略（`stepFor`）：

   | 来源 | 基础步进 | 加速 | 上限 |
   | --- | --- | --- | --- |
   | 遥控器方向键 | 96px | 长按 1.1s 起线性加速至 2.4× | 280px/次 |
   | 键盘 | 116px | 至 2.5× | 280px/次 |
   | 摇杆 | 58px × 力度 × (0.55+0.85×力度) | 至 2.2× | 280px/次 |

4. 滚动量永不超过容器剩余距离（`min(step, available)`），到达边缘返回 `atEdge`。
5. 阅读模式（网页工具菜单可切换）下方向键只滚动不移动焦点 —— 但不会把方向键“永久绑定”为滚动。

---

## 六、返回键优先级（`WebBackController`）

顺序严格如下，并在 WebView 内实现：

| 优先级 | 判定 | 行为 |
| --- | --- | --- |
| 1 | 系统输入法打开 | 关闭输入法，网页不后退 |
| 2 | 网页临时界面（`dialog[open]`、`aria-modal`、焦点位于 `role=menu/listbox/dialog` 弹出层） | 先点关闭按钮，再派发 Escape，最后 `dialog.close()` |
| 3 | `WebEngineView.canGoBack` | 返回上一页 |
| 4 | 页面存在明确的返回入口（`[data-aetheris-back]`、`a[rel=back]`、`aria-label=Back/返回`） | 执行一次 |
| 5 | 以上皆无 | 第一次进入“待退出”（提示“再按一次返回键退出网页”），**二次确认**后退出并恢复 Shell 焦点 |

补充规则：

- **网页内部返回只执行一次**：1.6s 内再次返回自动升级为退出，避免用户被困在“网页内返回”里。
- 返回键不会关闭 Shell 进程，`Esc` 也不会被无条件吞掉：当网页自身拥有返回语义（原生 `<select>` 弹层、聚焦中的可编辑控件）时，路由返回 `PassThenProbe` —— **不消费事件**，先交给 Chromium 处理；1.2s 内再次返回才升级为系统返回链。
- 退出后 `Main.closeWebView()` 走 `FocusManager` 历史栈恢复上一视图与精确焦点。

---

## 七、输入框与系统输入法

1. 按“确认”时 `__aetheris.activate()` 返回目标类型：`text / select / click / none`。
2. `text` 时打开 `AetherisInputPanel`（`inputService.requestInput`），传入本地 `TextInput` 缓冲：
   - `masked` 由页面 `type=password` 决定，面板走敏感模式并关闭日志；
   - `logValue: false`，输入内容不进入任何日志；
   - `maxLength` 透传。
3. **单向写入**：面板每次文本/光标变化 → `__aetheris.setText(value, cursor)`，通过原生 `value` setter 写入并派发 `input` 事件（兼容 React 等受控组件）。适配层**从不读取**输入框内容。
4. 打开输入法前 `view.forceActiveFocus()`，`FocusManager` 记录上下文；关闭后按上下文恢复，焦点回到原输入框。
5. 密码框、验证码、授权页：仅做“写入 + 掩码显示”，不采集、不缓存、不上报；`featurePermissionRequested` 一律拒绝。

---

## 八、安全与兼容性

| 项 | 实现 |
| --- | --- |
| 本地文件访问 | `localContentCanAccessFileUrls=false`、`localContentCanAccessRemoteUrls=false` |
| Web 安全策略 | 未关闭 `WebSecurityEnabled`；`allowRunningInsecureContent=false`；`javascriptCanOpenWindows=false`；`javascriptCanAccessClipboard/Paste=false`；`pluginsEnabled=false` |
| 权限 | 不实现 `grantFeaturePermission`，任何摄像头/麦克风/定位/通知请求默认拒绝 |
| 导航协议 | 仅允许 `http/https/file/about/data`；远程页面跳转 `file://` 被拦截；`file://` 只允许由原生入口首次打开 |
| 脚本可控 | 站点规则 `~/.config/aetheris/web_rules.json`：`script` / `navigation(managed|native|off)` / `scroll` / `mediaKeys` / `textInput`；支持域名后缀、`*.` 通配、路径前缀、`scheme://` 前缀匹配 |
| 脚本休眠 | 代理默认不注册监听、不遍历 DOM，必须由原生 `start()` 激活；规则禁用时永不激活 |
| 状态通道 | `QWebChannel` 单向上报，载荷 ≤256KB、JSON 校验、非法消息丢弃；页面无法让原生执行任意指令 |
| 高频轮询 | 无定时器轮询；仅 `MutationObserver` + `focusin/scroll` + `requestAnimationFrame`，上报节流 90ms |
| 崩溃 / 进程退出 | `renderProcessTerminated` → 覆盖层 + 首次自动恢复（900ms 后 reload），二次崩溃交由用户确认 |
| 刷新 / 跳转 | `LoadStarted` 立即失效代理与焦点环，`LoadSucceeded` 重新激活并落位初始焦点；连续输入期间按键只做原生滚动，不产生焦点错乱 |
| Shell 快捷键 | 路由器对 `Ctrl/Alt/Meta`、`F1–F35`、音量键直接放行，永不拦截 |

---

## 九、测试页面与验收场景对照

测试页面全部为可直接在浏览器中打开的静态 HTML（`tests/web/fixtures/`）：

| 验收场景 | 页面 | 自动化断言 |
| --- | --- | --- |
| 1 普通页面：移动/确认/返回 | `basic.html` | 7 项：焦点移动、确认激活、网页内返回、二次返回确认、退出后 Shell 存活 |
| 2 登录页：焦点/输入法/提交 | `login.html` | 6 项：面板打开、文本写入长度、提交关闭、无明文日志、密码掩码 |
| 3 长文章：滚动与导航 | `long_article.html` | 5 项：菜单、阅读模式、滚动发生、单容器 |
| 4 弹窗与下拉菜单 | `dialog_dropdown.html` | 5 项：打开弹窗、优先关闭临时界面、不退出、返回链恢复 |
| 5 多滚动区域 | `nested_scroll.html` | 3 项：内层容器滚动、页面不跟随滚动 |
| 6 动态加载 | `dynamic.html` | 3 项：异步注入、注入元素可达 |
| 7 视频播放器 | `video.html` | 3 项：左右键快进、不移动焦点 |
| 8 复杂网页（绝对定位/Shadow DOM/iframe） | `complex.html` + `iframe_child.html` | 4 项：初始焦点、几何优先于 DOM 顺序、Shadow DOM 候选 |
| 9 遥控器与手柄切换 | `test_web_navigation_engine` | 摇杆死区/迟滞/回中再触发、方向键与摇杆速度差异 |
| 10 返回 Shell 后焦点恢复 | `basic.html` | 退出日志 + 进程存活 + `FocusManager` 恢复 |
| 11 输入法打开时按返回不退出网页 | `login.html` | 返回优先级 1（`closeIme`）单元测试 |
| 12 加载期间连续输入不丢焦点 | `basic.html` | 代理未就绪时方向键降级为原生滚动，不产生异常/焦点丢失 |

---

## 十、文件清单

### 新增（C++ 内核，不依赖 WebEngine）

| 文件 | 说明 |
| --- | --- |
| `src/web/spatial_focus_navigator.h/.cpp` | 空间焦点选择（方向锥 + 几何评分） |
| `src/web/web_input_controller.h/.cpp` | 统一输入映射、长按重复、摇杆死区、归属仲裁 |
| `src/web/web_scroll_controller.h/.cpp` | 单容器滚动、速度曲线与封顶 |
| `src/web/web_back_controller.h/.cpp` | 返回优先级状态机与二次确认退出 |
| `src/web/web_site_rules.h/.cpp` | 站点级适配规则（可禁用） |
| `src/web/web_page_bridge.h/.cpp` | QWebChannel 状态上报桥（限额 + 校验） |
| `src/web/web_input_router.h/.cpp` | 窗口事件过滤器，仅在 WebView 持有焦点时接管 |

### 新增（QML / 资源）

| 文件 | 说明 |
| --- | --- |
| `qml/web/WebViewPage.qml` | 大屏网页运行页（视图、导航编排、输入法、返回链、崩溃恢复、工具菜单） |
| `qml/web/WebFocusRing.qml` | 焦点视觉反馈（不干扰网页） |
| `resources/web/aetheris_agent.js` | 受控网页代理（默认休眠、事件驱动、只执行指令） |
| `resources/web/web_rules.example.json` | 站点规则示例 |

### 新增（测试 / 文档）

| 文件 | 说明 |
| --- | --- |
| `tests/test_web_navigation_engine.cpp` | 内核算法单元测试（68 项断言，无图形环境依赖） |
| `tests/test_web_runtime.py` | 真实 WebEngine + Xephyr + xdotool 集成验收（36 项断言） |
| `tests/web/fixtures/*.html` | 9 个可运行测试页面 |
| `tests/screenshots/web_runtime_basic_1080p.png` | 焦点环实机截图 |
| `docs/architecture/WEB_RUNTIME_ARCHITECTURE.md` | 本文档 |

### 修改

| 文件 | 变更 |
| --- | --- |
| `CMakeLists.txt` | 新增 WebEngine 可选探测（`AETHERIS_ENABLE_WEBENGINE`）、7 个核心源文件、2 个 QML 文件、代理脚本资源、单元测试目标、DEB 依赖与规则示例安装 |
| `main.cpp` | 注册 `Aetheris.Web` 类型、创建 `WebInputRouter`、`QtWebEngineQuick::initialize()`、注入代理脚本（`MainWorld`）、`--web-url` 参数、`WebRuntimeAvailable` 上下文属性 |
| `Main.qml` | 挂载动态 WebView 宿主、`openWeb/closeWebView`、路由同步、Web 激活时禁用冲突的全局返回/菜单快捷键、浏览器入口信号接线 |
| `qml/services/GamepadService.qml` | 新增 `actionPressed/actionReleased/stickMoved` 与摇杆坐标 |
| `src/gamepad_manager.h/.cpp` | 新增 `keyStateChanged`、`stickMoved`、`simulateStick`，补全按键释放语义 |
| `qml/pages/HomeView.qml` / `qml/pages/AppDrawerPage.qml` | 浏览器条目改为打开内置 WebView |
| `tests/run_all_tests.py` | 聚合新增的两个测试套件 |

---

## 十一、构建与测试结果

### 构建

```
Qt 6.4.2 / GCC 13.3 / CMake 3.28
-- Aetheris WebView runtime: ENABLED (Qt WebEngine)
[100%] Built target appAetherisLoran
[100%] Built target test_web_navigation_engine
```

同时验证了 `-DAETHERIS_ENABLE_WEBENGINE=OFF` 的构建与启动：Shell 正常运行，
浏览器入口提示“当前构建未启用内置网页运行时”，不影响任何既有功能。

### 自动化测试

```
$ ./build/test_web_navigation_engine
  通过: 68   失败: 0

$ python3 tests/test_web_runtime.py
  普通页面：方向键 / 确认 / 返回        7/7
  登录页面：输入框与系统输入法          6/6
  长文章：滚动与阅读模式                5/5
  弹窗与下拉菜单：返回优先级            5/5
  多滚动区域：单一容器滚动              3/3
  动态加载内容                          3/3
  视频播放器：媒体键路由                3/3
  复杂网页：几何优先与降级              4/4
  验收结论：WebView 运行时集成验收全部通过
```

---

## 十二、已知限制（MVP）

1. **单页运行时不提供地址栏 / 多标签**：这些能力由上层 Aetheris Browser（`qml/browser/` + `src/browser/`）提供；本层继续作为它的网页输入内核。
2. **同源 iframe 不递归**：为控制复杂度，iframe 统一降级为“容器级候选”；需要完整支持的站点建议使用 `navigation: "native"`。
3. **关闭的 Shadow DOM / 跨域 iframe** 无法枚举内部元素，同样降级，属浏览器安全模型限制。
4. **原生 `<select>` 弹层**由 Chromium 自行渲染，返回键处理采用“先交还网页”的保守策略，可能出现一次额外按键。
5. **页面脚本主动改写焦点**（如焦点陷阱库）时，焦点环依赖 `focusin` 事件更新；若站点阻止事件传播，视觉反馈可能滞后一次按键。
6. **视频页**目前只支持 HTML5 `<video>`；DRM/自有播放器仅透传媒体键事件。
7. **`contenteditable` 富文本**写入使用 `textContent`，会丢失内联格式；表单输入（`input/textarea`）为完整支持路径。
8. **多实例**：当前运行时按“单 WebView 视图”设计（与 Shell 视图模型一致）；多标签/多窗口需扩展 `WebPageBridge` 注册方式。
9. 站点规则文件需手工创建（`~/.config/aetheris/web_rules.json`），暂未提供图形化设置页。