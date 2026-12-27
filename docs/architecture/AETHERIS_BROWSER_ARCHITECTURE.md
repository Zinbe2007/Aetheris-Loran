# Aetheris Browser：系统浏览器架构

> 版本：v1.0
> 适用组件：`appAetherisLoran`（Qt 6.4.2 / Qt Quick / Qt WebEngine Quick / C++17）
> 文档日期：2026-11-04

---

## 一、开发前架构审查结论

| 检查项 | 审查结果 |
| --- | --- |
| 构建体系 | 根 `CMakeLists.txt`，`qt_add_executable` + `qt_add_qml_module`（URI `Aetheris`，`NO_CACHEGEN`）；Qt 6.4.2 / GCC 13 |
| 既有网页能力 | 已有 `qml/web/WebViewPage.qml` 单页 WebView 运行时：空间焦点、滚动、返回链、输入法、站点规则、崩溃恢复；但**没有地址栏、历史、收藏、下载、多标签、用户隔离** |
| 内核 | 项目已集成 **Qt WebEngine 6.4.2**（Chromium），`AETHERIS_ENABLE_WEBENGINE` 为可选构建开关；此前只用于歌词舞台与单页浏览 |
| 输入系统 | `GamepadManager`（evdev）+ `qml/services/GamepadService.qml` + `WebInputController`（长按/摇杆/归属仲裁）+ Fcitx 5 输入面板 |
| 焦点系统 | `FocusManager` 唯一焦点归属、页面历史栈、外部应用快照、逃逸自愈；`WebInputRouter` 是窗口级按键过滤器 |
| 外部应用路径 | `AppManager` 可拉起 Firefox；本次将浏览器入口改为内置 Aetheris Browser，不启动外部 Chrome/Chromium 窗口 |
| 既有测试 | Xephyr + Openbox + xdotool + WebEngine 集成测试链路已成熟，可直接复用于浏览器验收 |

**结论**：不重复引入内核，复用 Qt WebEngine 与既有网页输入内核；新增独立的 C++ 浏览器状态后端、每用户 WebEngineProfile 与一组大屏 QML 浏览器视图。

---

## 二、总体架构

```
┌──────────────────────────── Aetheris Shell ────────────────────────────┐
│ Main.qml                                                               │
│  ├─ FocusManager（唯一焦点归属）                                       │
│  ├─ AetherisInputPanel（系统大屏输入法）                               │
│  ├─ WebInputRouter（窗口级按键/ContextMenu 过滤器）                    │
│  │    ├─ 网页持焦：转交 WebInputController                             │
│  │    └─ 浏览器 UI：调用 BrowserPage.handleBrowserKey()                │
│  └─ BrowserPage.qml（动态创建，仅 WebEngine 可用时）                   │
│       ├─ BrowserHome（沉浸式首页）                                     │
│       ├─ BrowserChrome（悬浮控制栏）                                   │
│       ├─ BrowserTabSwitcher（3 列标签页预览）                          │
│       ├─ BrowserMenu（更多菜单）                                       │
│       ├─ BrowserLibraryView（历史 / 收藏 / 下载）                      │
│       ├─ BrowserSettingsView（设置与按键自定义）                       │
│       ├─ 查找 / 缩放 / 用户切换 / 指针模式                             │
│       └─ BrowserTabView × N                                           │
│            └─ WebViewPage（既有网页输入内核）                          │
│                 └─ WebEngineView（真实 Chromium 渲染）                 │
└───────────────────────────────────────────────────────────────────────┘
            ▲ 状态回写（标题 / URL / 加载 / 缩放 / 音频）   │ tabCommand
            │                                              ▼
┌────────────────────── C++ BrowserService ─────────────────────────────┐
│ BrowserTabsModel（普通 / 隐私两套标签集合，QAbstractListModel）        │
│ BrowserStore（每用户 history / bookmarks / downloads / settings /     │
│               closed tabs / session，QSaveFile 原子写）                │
│ QQuickWebEngineProfile（每用户独立 storageName / Cookie / Cache /     │
│                         LocalStorage / IndexedDB）                     │
│ 隐私模式：off-the-record QQuickWebEngineProfile                        │
└───────────────────────────────────────────────────────────────────────┘
```

### 关键边界

1. **网页渲染层只做渲染与状态回写**：`BrowserTabView` 不保存标签列表、历史或收藏。
2. **C++ 是唯一状态源**：标签、激活项、历史、收藏、下载、设置、会话、用户 profile 均由 `BrowserService` 管理。
3. **QML 只发命令**：导航、缩放、查找、下载取消通过 `tabCommand(tabId, action, arg)` 下发到对应渲染代理。
4. **输入不重复**：网页持焦时由 `WebInputController` 处理；浏览器 UI 持焦时由 `handleBrowserKey / handleGamepadAction` 处理；两者通过 `webFocusActive` 互斥。

---

## 三、代码目录

```
src/browser/
├── browser_store.h/.cpp              # 每用户数据仓库（原子 JSON）
├── browser_tabs_model.h/.cpp         # 标签模型（普通/隐私双集合）
├── browser_service.h/.cpp            # 浏览器后端门面、Profile、下载、会话
└── browser_pointer_controller.h/.cpp # 指针模式鼠标事件注入

qml/browser/
├── BrowserTheme.qml                  # Aetheris Theme 投影（唯一视觉令牌源）
├── BrowserPage.qml                   # 顶层编排、焦点来源恢复、输入优先级
├── BrowserHome.qml                   # 首页
├── BrowserChrome.qml                 # 悬浮控制栏 + 地址建议
├── BrowserTabView.qml                # 单标签渲染代理
├── BrowserTabSwitcher.qml            # 标签页预览（GridView 自动滚动）
├── BrowserMenu.qml                   # 更多菜单
├── BrowserLibraryView.qml            # 历史/收藏/下载
├── BrowserSettingsView.qml           # 设置、搜索引擎与按键捕获
├── BrowserFindPanel.qml              # 网页查找面板
├── BrowserZoomPanel.qml              # 页面缩放面板
├── BrowserUserSwitcher.qml           # 家庭用户切换
└── BrowserPointerLayer.qml           # 指针模式
```

### 2.1 设计语言与焦点模型（v1.1 重构）

- `BrowserTheme` 不再是独立色板，而是 `Theme` 的语义投影：`paper / ink / accentWarm / focusWarm / radius* / spacing* / font*` 全部来自系统 Token。
- 浏览器外壳统一暖米白纸感表面，删除装饰性渐变与黑色玻璃遮罩；只有网页内容保留站点自身配色。
- 焦点视觉统一为 `focusWarm` 描边 + `focusSurface` 表面 + `shellFocusScale`。
- `BrowserPage.focusOrigin` 记录覆盖层来源（web / home / chrome）。菜单、标签、历史、设置关闭后回到打开它的控件；缩放/查找作为命令面板关闭后回到网页。
- 输入优先级固定为：输入法 > 全局弹窗 > 浏览器覆盖层/控制栏 > 指针模式 > 网页输入链 > 首页。
- 返回优先级固定为：全屏退出 > 输入法/覆盖层/控制栏 > 网页历史 `goBack` > 网页内返回 > 其他标签 > 退出到 Aetheris 上一级。键盘 Back/Esc、遥控器 B 和网页 `backUnhandled` 全部汇入 `BrowserPage.handleBackNavigation()`。
- 浏览器模式下确认键交给 Chromium 原生处理（保留 user gesture），使网页全屏、媒体等需要用户手势的 API 正常工作；手柄确认仍由 `WebInputController` 语义动作驱动。
- 全屏网页允许 F6/Menu 临时呼出控制栏，仍由 9 秒自动隐藏策略收起。

复用：

- `qml/web/WebViewPage.qml`：WebEngineView、空间焦点、返回链、输入法、全屏、崩溃恢复。
- `src/web/*`：`WebInputController`、`WebInputRouter`、`WebPageBridge`、`SpatialFocusNavigator` 等。
- `qml/components/AetherisInputPanel.qml` + `InputService` + Fcitx 5。
- `Main.qml` 的 `FocusManager` / `AppModel` / `AppService` / `GamepadService`。

---

## 四、用户隔离与隐私

### 数据目录

```
~/.local/share/aetheris/browser/profiles/<userId>/
├── history.json
├── bookmarks.json
├── downloads.json
├── settings.json
├── closed_tabs.json
├── session.json
├── previews/
└── engine/                 # Cookie / LocalStorage / IndexedDB / Cache
```

- `BrowserService::setUserProfile(userId, userName)` 在用户切换时：
  1. 保存旧用户会话；
  2. 加载新用户 `BrowserStore`；
  3. 获取/创建该用户专属 `QQuickWebEngineProfile`；
  4. 清空旧标签视图并恢复新用户会话。
- `QQuickWebEngineProfile::setStorageName("aetheris-browser-<userId>")`，并设置独立 `persistentStoragePath` / `cachePath`，因此 Cookie、登录态、LocalStorage、IndexedDB 不会跨用户混合。
- 隐私浏览使用无 `storageName` 的 off-the-record `QQuickWebEngineProfile`；退出时删除 Cookie 与 HTTP 缓存，关闭隐私标签集合；历史、收藏、下载记录均不写入磁盘。隐私模式首页不展示普通窗口的历史、最近访问与最近关闭，快捷访问仅使用内置默认站点。
- 可通过 `AETHERIS_BROWSER_DATA_DIR` 重定向根目录（自动化测试使用隔离临时目录）。

### 当前用户入口

首页右上角显示 Aetheris 家庭用户；打开用户面板可切换用户。切换由 `SystemService.switchUser()` 与 `BrowserService.setUserProfile()` 双重同步，浏览器立即重建为新用户的数据空间。

---

## 五、浏览体验

### 首页

- 时间问候 + 用户入口；
- 大尺寸搜索/网址输入；
- 快捷访问（来自最近历史，按域名去重，缺省热门站点）；
- 最近访问卡片（带站点色调，可进入历史）；
- 收藏；
- 最近关闭标签；
- 顶部品牌与隐私状态。

### 网页页

- `WebEngineView` 默认全屏网页区域，非必要控件全部隐藏；
- F6 / 遥控器 Menu / 手柄 START 呼出悬浮控制栏；
- 鼠标靠近窗口顶部 6px 也会呼出控制栏；
- 控制栏无操作 9 秒自动收起（可设置关闭），不永久遮挡内容。

### 控制栏

返回、前进、刷新、主页、地址栏、标签页、收藏、更多。
地址栏显示当前 URL 与隐私状态；按 A / 点击进入 Aetheris 输入面板。

### 标签页

- 每标签一个真实 `WebEngineView`；
- 后台标签隐藏，切换时抓取预览图（`QQuickItem::grabToImage`）；
- 3 列大卡片预览、标题、域名、当前标记、音频/加载状态、关闭按钮；
- 新建标签、恢复最近关闭、标签数量；
- 关闭标签销毁对应渲染代理，释放页面资源。

### 更多菜单

历史、收藏、下载、页面缩放、桌面版网站、隐私浏览、网页查找、指针模式、浏览器设置。

### 查找 / 缩放 / 全屏

- `WebEngineView.findText`，显示匹配计数，支持上一个/下一个；
- 缩放 25%–300%，默认缩放写入 `settings.json` 并应用到新标签；
- 网页全屏时隐藏所有浏览器 UI；返回键优先退出网页全屏；
- 离开浏览器时对所有标签执行媒体暂停并移除媒体源，避免后台音频。

---

## 六、输入与焦点

### 输入来源

1. **游戏手柄**：`GamepadManager` evdev → `GamepadService.actionPressed/Released/stickMoved` → `BrowserPage.handleGamepadAction`。
2. **电视遥控器**：方向键/确认/返回/Menu 以键盘事件进入 `WebInputRouter`；浏览器 UI 焦点下由 `BrowserPage.handleBrowserKey` 处理。
3. **鼠标**：控制栏、首页、覆盖层按钮均有 `MouseArea`；顶部边缘自动呼出控制栏；指针模式支持网页内点击。
4. **键盘**：窗口级快捷键；文本输入通过 Aetheris 输入面板。

### 默认映射

| 动作 | 手柄 | 键盘 |
| --- | --- | --- |
| 确认 | A | Enter |
| 返回 | B | Esc / Back |
| 新建标签 | X | Ctrl+T |
| 历史 | Y | Ctrl+H |
| 呼出控制栏 / 菜单 | START（Menu） | F6 / Menu |
| 地址栏 | VIEW | Ctrl+L / F6 |
| 上一个标签 | L1 | Ctrl+PageUp |
| 下一个标签 | R1 | Ctrl+PageDown |
| 标签总览 | — | Ctrl+Tab |
| 关闭标签 | X（标签总览内） | Ctrl+W |
| 恢复关闭 | Y（标签总览内） | Ctrl+Shift+T |
| 收藏 | 控制栏 ⭐ | — |
| 页面查找 | 菜单 | Ctrl+F |
| 刷新 | 控制栏 | Ctrl+R / F5 |

按键可在「浏览器设置 → 手柄按键 / 键盘快捷键」中捕获并持久化到当前用户 `settings.json`。

### 焦点契约

- `webFocusActive = active && surface=="web" && overlay=="" && !chromeVisible && !pointerMode`。
- 只有 `webFocusActive` 为真时 `WebInputRouter` 把按键交给网页；否则由浏览器 UI 处理。
- `Main.syncWebRouter()` 将路由器的 `focusScopeItem` 绑定到当前激活标签的 WebView，标签切换时更新。
- 控制器只在 WebView 真持有 `activeFocusItem` 时消费按键，避免 UI 与网页随机串焦。
- 输入面板关闭后若新标签视图尚未创建，`BrowserPage.focusForContext()` 先锚定浏览器页面根，避免 `FocusManager` 误判逃逸并回退 Shell Home。

---

## 七、安全

| 项 | 实现 |
| --- | --- |
| Chromium 沙箱 | 代码不关闭 sandbox；测试环境仅在外部通过 `QTWEBENGINE_CHROMIUM_FLAGS` 关闭 |
| 本地文件 | `localContentCanAccessFileUrls=false`；远程页面跳转 `file://` 被拦截；`file://` 仅允许原生首次打开 |
| 权限 | 不实现 `grantFeaturePermission`，摄像头/麦克风/定位/通知默认拒绝 |
| 弹窗 | `javascriptCanOpenWindows=false`；新窗口请求交给标签管理器 |
| 脚本 | 仅注入 qrc 内受控 `qwebchannel.js` 与 `aetheris_agent.js`；默认休眠，native 侧 `start()` 后工作 |
| 下载 | 下载目录固定在 `~/Downloads/Aetheris Browser`；`openDownload` 只允许打开该目录内文件 |
| 用户隔离 | 每用户独立 WebEngineProfile 与数据目录；隐私 profile 不落盘 |
| 进程生命周期 | 浏览器是 Shell 内视图，主窗口退出即释放；关闭标签销毁对应 WebEngineView |

---

## 八、构建与运行

```bash
cmake -S . -B build -DAETHERIS_ENABLE_WEBENGINE=ON
cmake --build build -j$(nproc)

# 从 Shell 启动器进入：点击「网络浏览」
./build/appAetherisLoran

# 直接进入浏览器首页
./build/appAetherisLoran --view browser

# 深链接 / 自动化验收
./build/appAetherisLoran --view browser --browser-url "https://example.com"
./build/appAetherisLoran --view browser --browser-private
```

依赖：

- Qt 6.4+：Quick、Qml、DBus、Network、Concurrent、WebEngineQuick、WebChannel；
- 运行时：`qml6-module-qtwebengine`、`libqt6webenginequick6`、`qml6-module-qtwebchannel`；
- 大屏输入：Fcitx 5（可选，缺失时输入面板降级为英文/数字直输）；
- 测试：Xephyr、Openbox、xdotool、scrot、Python 3。

未安装 WebEngine 的构建仍可完整构建；浏览器入口会提示“当前构建未启用系统浏览器内核”，不影响 Shell、音乐、设置与旧 WebView 运行时。

---

## 九、测试

```bash
./build/test_browser_core            # 46 项数据层/标签模型断言
./build/test_web_navigation_engine   # 70 项输入/导航/滚动/返回状态机断言
python3 tests/test_browser.py        # 69 项真实 Chromium / X11 / 键盘 / 手柄验收
python3 tests/test_browser_stability.py # 23 项导航与 WebView 生命周期稳定性回归
python3 tests/test_web_runtime.py    # 既有单页 WebView 回归
python3 tests/test_focus_manager.py
```

集成测试在 Xephyr + Openbox 中启动真实二进制与真实 Qt WebEngine，使用本地 HTTP 服务提供页面、下载文件与音频，逐项断言：

- 启动器进入系统浏览器；
- HTML/CSS/JS/LocalStorage/IndexedDB/音频；
- 控制栏、地址栏、紧凑输入面板；
- 多标签、预览、连接关闭/恢复；
- 历史、收藏、下载；
- 网页全屏、退出全屏、退出浏览器停止音频；
- 隐私浏览不写历史；
- 用户目录隔离；
- 会话恢复；
- 手柄 START / X / 菜单路径；
- 地址栏导航复用当前 WebEngineView；
- 链接历史返回、30 次前进/后退、10 次刷新；
- 加载中返回 / 切换标签；
- 离开浏览器再返回不重建、不重载；
- 加载失败不无限重试；
- 长时间空闲不重复加载、内存稳定。

关键生命周期日志（自动化验收与现场排障共用）：

```
[BROWSER-WEBVIEW] create/destroy tab=<id>
[BROWSER-LOAD] source=applyInitial|command tab=<id> url=<url>
[BROWSER-TAB-STATE] tab=<id> url=<url> canGoBack=... loading=...
[WEB-LIFECYCLE] tab-<id> loadRequest/loadStarted/loadFinished/loadFailed
[WEB-HISTORY] tab-<id> length=... forwardDepth=... canGoBack=...
[WEB-BACK] ... goBack/pageBack/unhandled
[BROWSER-BACK] ... -> previous tab / exit browser
```

截图输出：`tests/screenshots/browser_01_home.png` … `browser_09_session_restored.png`。

---

## 十、已知限制

1. **Qt 6.4 的 `WebEngineView.canGoBack` 不跟踪部分渲染进程发起的导航**：链接点击后页面 `history.length > 1`，但 `canGoBack` 仍为 false。浏览器层因此以页面真实 `history.length + 前进深度` 维护历史状态，并用 `goBackOrForward(±1)` / `history` 步进兜底；这是 Qt 6.4 兼容层，不改变 Chromium 技术路线。
2. **Qt 6.4 不支持 WebEngineView 生命周期冻结**：后台标签保持 WebEngineView 实例，内存高于 Chromium 的 discard 方案；关闭标签会销毁实例并释放页面。后台标签已停止快照轮询与焦点视觉更新。
3. **`file://` 页面不写入历史**（安全考虑）；HTTP/HTTPS 正常记录。
4. **证书错误**依赖 Qt WebEngine/Chromium 默认阻断策略，未额外绘制自定义警告页。
5. **原生文件选择对话框**由 Qt WebEngine 默认实现；客厅遥控器场景下仍建议外接键鼠完成上传。
6. **DRM（Widevine）** 取决于发行版 Qt WebEngine 构建；浏览器本身不绕过 DRM。
7. **站点关闭 Shadow DOM / 跨域 iframe** 仍按既有 WebView 运行时降级为容器级候选。
8. **下载取消**通过 QML profile 的 download 对象完成；已完成的下载记录保留，文件不会被自动删除。
9. 指针模式使用 DOM 点击（`elementFromPoint` + MouseEvent）以保证客厅遥控器可用；不会模拟完整的浏览器原生 IME 上下文。
---

## 十一、v1.1 设计统一与交互整改

### 11.1 视觉

- 浏览器所有表面、文字、圆角、间距、字体、焦点宽度均来自 `Theme`；
  `BrowserTheme` 只保留语义别名与布局密度 `ui`。
- 删除浏览器目录内除 Token 投影外的硬编码品牌色、`Qt.rgba` 玻璃层与装饰性渐变。
- 首页、控制栏、标签总览、菜单、历史/收藏/下载、设置、查找、缩放、用户切换
  统一为暖米白纸感表面 + 1px hairline + 陶土焦点。
- 网页内容默认背景改为 `Theme.paper`；站点仍可覆盖自身背景。

### 11.2 交互

- 控制栏：左右键线性移动；地址栏向下进入历史/收藏建议；下键离开控制栏回到网页。
- 标签总览：单焦点序列（标签 → 新建 → 恢复），`GridView` 自动滚动；
  移除页头与卡片区重复的“新建/恢复”焦点目标。
- 历史/收藏/下载：清空操作成为列表末尾的显式焦点项，并要求二次确认。
- 设置：新增搜索引擎选择；清除数据/清空下载需要二次确认。
- 地址栏：增加历史 + 收藏建议列表，最多 5 条。
- 全屏：允许 F6/Menu 临时呼出控制栏。
- 网页查找/缩放：作为命令面板关闭后回到网页内容；菜单/标签/历史/设置关闭后
  回到打开它们的控件。

### 11.3 输入与系统集成

- 浏览器模式 `Esc/Back` 由 `BrowserPage.handleBackNavigation()` 统一裁决；网页层只执行历史/站内返回，无法处理时通过 `backUnhandled` 交回，不再出现“返回键被某层吞掉”或只回首页的问题。
- `WebInputRouter > BrowserPage > WebInputController` 的优先级在代码中显式分层。
- 网页音频状态由 `recentlyAudibleChanged / audioMutedChanged` 即时回写；
  1.2 秒定时器仅作兜底。
- 离开浏览器/关闭浏览器时先调用 `SystemMediaOrchestrator.pause/stop("browser.web")`，
  再执行 DOM 暂停/停止，避免绕过全局音频焦点。
- `loran://` 外部协议交给 `ShellInterface.dispatchUri()`；`mailto:` / `tel:`
  等交给系统 `Qt.openUrlExternally()`。

### 11.4 文件优先级

| 关注点 | 唯一实现位置 |
| --- | --- |
| 浏览器业务状态 | `BrowserService` / `BrowserTabsModel` / `BrowserStore` |
| 视觉令牌 | `BrowserTheme`（投影 `Theme`） |
| 顶层编排与焦点来源 | `BrowserPage.focusOrigin` |
| 地址/搜索输入 | `BrowserChrome` + `InputService` |
| 网页输入与返回链 | `WebInputController` / `WebInputRouter` |
| 媒体仲裁 | `SystemMediaOrchestrator` + `BrowserMediaProvider` |
