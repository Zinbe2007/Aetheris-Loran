import QtQuick
import QtWebEngine
import QtWebChannel
import "../theme"
import Aetheris.Web 1.0

// =============================================================================
// Aetheris 观澜 · Loran - 大屏网页运行页 (WebViewPage)
// =============================================================================
// 职责：
//   1. 承载 WebEngineView，并保持“网页只是运行时的一种视图”这一 Shell 前提；
//   2. 把 WebInputController 的语义动作翻译为空间焦点 / 滚动 / 返回 / 输入法；
//   3. 通过受控脚本代理读取候选元素几何信息，决策始终在原生侧完成；
//   4. 页面脚本适配可按站点关闭（WebSiteRules），关闭后回退原生键盘行为。
//
// 安全边界：
//   * 不开启本地文件访问、不关闭 Web 安全策略、不授予任何设备权限；
//   * 不读取网页输入框内容，输入法文本只做单向写入；
//   * 页面脚本只通过 QWebChannel 上报状态，不接收任意执行指令。
// =============================================================================

FocusScope {
    id: page

    // ---- 外部注入 ----------------------------------------------------------
    required property Theme theme
    property var inputService: null
    property var focusManager: null
    property var shellWindow: null
    property string startUrl: ""

    // Aetheris Browser 复用：注入每用户 WebEngineProfile；普通单页运行保持 null，
    // 继续使用 Qt WebEngine 默认 profile，不改变既有行为。
    property var webProfile: null
    // 浏览器模式：新窗口请求交给外层标签管理器，而不是在当前视图打开。
    property bool externalTabRequests: false
    // 浏览器模式：由 BrowserPage 管理控制栏，禁用本页内置工具菜单。
    property bool externalChrome: false
    // 所属 Shell 视图名（FocusManager 上下文键）
    property string focusViewName: "web"
    // 后台标签冻结，减少多标签内存与 CPU 占用。
    property bool suspended: false
    // 正在发声的标签不冻结，避免后台音乐/视频被强制暂停；切回时恢复 Active。
    readonly property bool shouldFreeze: suspended && !recentlyAudible
    // 生命周期日志标识（浏览器标签为 "tab-<id>"，独立网页运行时为 "web"）。
    property string debugTag: "web"

    // 浏览器 profile 由 QML WebEngineProfile 管理，脚本通过 runJavaScript 注入。
    readonly property string channelScriptSource:
        (typeof BrowserChannelScriptSource !== "undefined") ? BrowserChannelScriptSource : ""
    readonly property string agentScriptSource:
        (typeof BrowserAgentScriptSource !== "undefined") ? BrowserAgentScriptSource : ""
    property bool _runtimeScriptsInjected: false

    // 当前是否作为 Shell 的可见视图（由 Main.qml 维护）
    property bool active: false

    // ---- 对外只读状态 ------------------------------------------------------
    readonly property bool runtimeReady: true
    // Qt 6.4 的 WebEngineView.canGoBack 不跟踪部分渲染进程发起的导航
    // （链接点击 / location.assign），会导致历史存在却无法返回。
    // 这里以页面真实的 history.length + 本地前进深度作为权威状态。
    readonly property bool canGoBack: view.canGoBack
                                       || (_historyLength > (1 + _forwardDepth))
                                       || (view.loading && _hasCommittedPage
                                           && String(view.url) !== _lastCommittedUrl)
    readonly property bool canGoForward: view.canGoForward || _forwardDepth > 0
    readonly property bool loading: view.loading
    readonly property string pageTitle: view.title
    readonly property string currentUrl: view.url
    readonly property bool crashed: _crashed
    readonly property string errorText: _errorText
    readonly property bool agentReady: _agentReady
    readonly property string navigationMode: _navMode
    readonly property var snapshot: _snapshot
    readonly property int loadProgress: view.loadProgress
    readonly property bool isFullScreen: view.isFullScreen
    readonly property string pageIcon: view.icon.toString()
    readonly property bool recentlyAudible: view.recentlyAudible
    readonly property bool audioMuted: view.audioMuted === true
    // 供 Phase 2 后台冻结测试/诊断使用；不改变页面业务语义。
    readonly property int webLifecycleState: view.lifecycleState
    readonly property bool backgroundFrozen: shouldFreeze

    // LifecycleState 必须由单一函数驱动：qmlcachegen 禁止同一属性同时存在
    // 声明式绑定和命令式赋值。标签在后台开始加载时 Qt 会把页面重置为
    // Active，仅靠属性绑定不会再次求值，因此加载结束后要重新断言 Frozen。
    function applyWebLifecycle() {
        if (!view) return
        const target = shouldFreeze ? 1 : 0
        if (view.lifecycleState !== target)
            view.lifecycleState = target
    }
    onShouldFreezeChanged: applyWebLifecycle()
    // 网页内部是否还有未关闭的临时界面 / 明确的站内返回入口。
    readonly property bool transientAvailable: _snapshot && _snapshot.transient === true
    readonly property bool pageBackAvailable: _snapshot && _snapshot.pageBack === true

    // 供 WebInputRouter 使用：只有 WebView 自身持有焦点时才接管按键
    readonly property Item focusItem: view
    readonly property WebInputController inputController: input

    signal exitRequested()
    signal backRequested()
    signal backUnhandled()
    signal statusMessage(string message)
    signal newTabRequested(string url)
    signal findFinished(int numberOfMatches, int activeMatch)
    signal chromeMenuRequested()
    signal audioStateChanged(bool audible, bool muted)
    signal externalProtocolRequested(string url)

    // ---- 内部状态 ----------------------------------------------------------
    property bool _agentReady: false
    property bool _crashed: false
    property string _errorText: ""
    property string _navMode: "managed"
    property var _snapshot: ({})
    property int _requestSeq: 0
    property bool _readMode: false
    property bool _menuOpen: false
    property int _menuIndex: 0
    property string _imeTargetId: ""
    property bool _imeMasked: false
    property int _crashCount: 0
    property double _lastProbeAt: 0
    property bool _bootstrapped: false
    property bool _backPending: false
    property bool _destroyed: false
    property real desiredZoomFactor: 1.5
    // 页面历史位置：history.length 由页面脚本读取，前进深度由本层维护。
    property int _historyLength: 1
    property int _forwardDepth: 0
    property int _historySeq: 0
    property bool _historyStepPending: false
    property int _historyStepDirection: 0
    // 加载代次：防止上一页的异步脚本注入回调误作用到新页面。
    property int _loadSeq: 0
    property bool _hasCommittedPage: false
    property string _lastCommittedUrl: ""

    readonly property var _menuItems: [
        { label: "刷新页面", action: "reload" },
        { label: "返回上一页", action: "goBack" },
        { label: _readMode ? "退出阅读模式" : "进入阅读模式", action: "readmode" },
        { label: "返回桌面", action: "exit" }
    ]

    z: 0

    // -------------------------------------------------------------------------
    // 内部对象
    // -------------------------------------------------------------------------
    WebSiteRules { id: rules }
    SpatialFocusNavigator { id: navigator }
    WebScrollController { id: scrollPolicy }
    WebBackController { id: backPolicy }
    WebPageBridge { id: bridge; WebChannel.id: "aetheris" }
    WebChannel { id: channel; registeredObjects: [bridge] }

    WebInputController {
        id: input
        active: page.active
        navigationEnabled: page._navMode === "managed"
        // 错误/崩溃兜底层可见时，确认键必须走 reload 语义而不是交给网页。
        nativeConfirm: page.externalChrome && !page._crashed && page._errorText === ""
    }

    // 归零用的本地输入缓冲：只保存输入法产出的文本，绝不读取网页内容
    TextInput {
        id: imeBuffer
        width: 1
        height: 1
        opacity: 0
        visible: false
        focus: false
        echoMode: TextInput.Normal
        onTextChanged: {
            if (page._imeTargetId !== "")
                page._pushImeText(false)
        }
        onCursorPositionChanged: {
            if (page._imeTargetId !== "")
                page._pushImeText(false)
        }
    }

    // 后台标签在加载/挂载过程中可能暂时拒绝 Frozen；只要仍然处于后台，
    // 就低频重试，直到真正进入低功耗状态（成功后 binding 自动停止）。
    Timer {
        interval: 700
        repeat: true
        running: page.shouldFreeze && view.lifecycleState !== 1
        onTriggered: page.applyWebLifecycle()
    }

    // -------------------------------------------------------------------------
    // 网页视图
    // -------------------------------------------------------------------------
    WebEngineView {
        id: view
        // LifecycleState：Frozen(1) 会冻结后台页面 JS/渲染，但保留表单、历史和
        // 页面对象；切回标签只需恢复 Active(0)，不销毁实例。
        // Qt 6.6+ 将该枚举标记为 scoped，QML 中的 WebEngineView.Frozen 会变成
        // undefined，赋值被静默忽略、后台标签永远不会冻结。这里使用 Qt 文档中
        // 稳定的枚举数值（Active=0 / Frozen=1），兼容 Qt 6.4–6.12。
        // 初始值由 page.applyWebLifecycle() 统一设置，避免绑定/赋值冲突。
        // 这里不写声明式初值：QML 编译器会把 0 当作未知枚举字面量。
        anchors.fill: parent
        // 不自声明焦点（统一由 FocusManager + forceActiveFocus 移交），
        // 避免页面在非激活状态下抢走 Shell 焦点。
        webChannel: channel
        backgroundColor: page.theme.paper

        settings.spatialNavigationEnabled: true
        settings.localContentCanAccessFileUrls: false
        settings.localContentCanAccessRemoteUrls: false
        settings.allowRunningInsecureContent: false
        settings.javascriptCanOpenWindows: false
        settings.javascriptCanAccessClipboard: false
        settings.javascriptCanPaste: false
        settings.pluginsEnabled: false
        settings.fullScreenSupportEnabled: true
        settings.showScrollBars: false
        settings.errorPageEnabled: false
        settings.playbackRequiresUserGesture: false
        settings.focusOnNavigationEnabled: true

        onLoadingChanged: function(info) {
            page.applyWebLifecycle()
            if (info.status === WebEngineView.LoadStartedStatus) {
                page._loadSeq += 1
                console.info("[WEB-LIFECYCLE] " + page.debugTag + " loadStarted url="
                             + info.url + " canGoBack=" + view.canGoBack)
                page._agentReady = false
                page._bootstrapped = false
                page._runtimeScriptsInjected = false
                page._errorText = ""
                ring.shown = false
            } else if (info.status === WebEngineView.LoadSucceededStatus) {
                console.info("[WEB-LIFECYCLE] " + page.debugTag + " loadFinished url="
                             + info.url + " canGoBack=" + view.canGoBack)
                page._crashed = false
                page._errorText = ""
                page._crashCount = 0
                page._hasCommittedPage = true
                page._lastCommittedUrl = String(view.url)
                if (Math.abs(view.zoomFactor - page.desiredZoomFactor) > 0.01)
                    view.zoomFactor = page.desiredZoomFactor
                page.refreshHistoryState()
                var seq = page._loadSeq
                if (page.webProfile && page.channelScriptSource !== ""
                        && page.agentScriptSource !== "") {
                    page.injectRuntimeScripts(function() {
                        if (seq !== page._loadSeq)
                            return
                        Qt.callLater(page.bootstrap)
                    })
                } else {
                    Qt.callLater(page.bootstrap)
                }
            } else if (info.status === WebEngineView.LoadFailedStatus) {
                console.warn("[WEB-LIFECYCLE] " + page.debugTag + " loadFailed url="
                             + info.url + " error=" + info.errorString
                             + " code=" + info.errorCode)
                page._agentReady = false
                page._errorText = info.errorString !== "" ? info.errorString : "网页加载失败"
            }
        }

        onUrlChanged: page._onUrlChanged()

        onNavigationRequested: function(request) {
            var scheme = request.url.toString().split(":")[0].toLowerCase()
            var allowed = ["http", "https", "file", "about", "data"]
            if (allowed.indexOf(scheme) === -1) {
                request.action = WebEngineNavigationRequest.IgnoreRequest
                // 仅白名单中的用户可见协议交给 Shell / 系统；javascript: 等
                // 可执行伪协议绝不外抛。
                var externalSchemes = ["loran", "mailto", "tel", "sms", "magnet", "ftp"]
                if (externalSchemes.indexOf(scheme) >= 0)
                    page.externalProtocolRequested(request.url.toString())
                page.statusMessage("已转交系统处理外部协议: " + scheme)
                return
            }
            // 远程页面不得跳转到本地文件（避免借导航读取本机内容）
            var current = String(view.url)
            if (scheme === "file" && current !== ""
                    && current.indexOf("file:") !== 0) {
                request.action = WebEngineNavigationRequest.IgnoreRequest
                page.statusMessage("已拦截远程页面访问本地文件")
                return
            }
        }

        onNewWindowRequested: function(request) {
            if (page.externalTabRequests) {
                var target = request.requestedUrl.toString()
                if (target !== "")
                    page.newTabRequested(target)
                return
            }
            // 非浏览器模式维持原行为：在当前视图打开，不创建不受控窗口。
            request.openIn(view)
        }

        onFindTextFinished: function(result) {
            if (result)
                page.findFinished(result.numberOfMatches, result.activeMatchOrdinal)
        }

        onFeaturePermissionRequested: function(origin, feature) {
            // 最小权限原则：任何设备 / 通知 / 地理位置权限一律不授予
            page.statusMessage("网页请求系统权限已被拒绝")
        }

        onRenderProcessTerminated: function(terminationStatus, exitCode) {
            page._agentReady = false
            page._crashed = true
            ring.shown = false
            page._crashCount += 1
            page._errorText = "网页渲染进程已退出（状态码 " + terminationStatus + "）"
            console.warn("[WEB-CRASH] " + page.debugTag + " status=" + terminationStatus
                         + " exit=" + exitCode)
            if (page._crashCount <= 1)
                crashRecoveryTimer.restart()
        }

        onFullScreenRequested: function(request) {
            request.accept()
        }

        onRecentlyAudibleChanged: page.audioStateChanged(view.recentlyAudible, view.audioMuted)
        onAudioMutedChanged: page.audioStateChanged(view.recentlyAudible, view.audioMuted)

        onJavaScriptConsoleMessage: function(level, message, lineNumber, sourceID) {
            // 页面自身诊断日志统一转发，供自动化测试与现场排障使用。
            console.log("[WEB-CONSOLE] " + message)
        }

        onFocusChanged: {
            if (view.activeFocus)
                page._refreshRingSoon()
        }

        function refreshAgentState() {
            page._requestState()
        }
    }

    Timer {
        id: crashRecoveryTimer
        interval: 900
        repeat: false
        onTriggered: {
            if (page.active && page._crashed)
                page.reload()
        }
    }

    Timer {
        id: refreshTimer
        interval: 220
        repeat: false
        onTriggered: page._requestState()
    }

    // 历史步进失败检测：Qt 6.4 的 canGoBack 在部分渲染进程导航后不可靠，
    // 若 goBackOrForward 没有引发 URL 变化，则回落到标签/Shell 返回链。
    Timer {
        id: historyStepTimer
        interval: 450
        repeat: false
        onTriggered: {
            if (page._destroyed || !page.active)
                return
            if (!page._historyStepPending)
                return
            page._historyStepPending = false
            console.warn("[WEB-BACK] " + page.debugTag
                         + " history step produced no navigation, fallback")
            if (page._historyStepDirection < 0)
                page.backUnhandled()
            else
                page.refreshHistoryState()
        }
    }

    // -------------------------------------------------------------------------
    // 焦点视觉反馈
    // -------------------------------------------------------------------------
    WebFocusRing {
        id: ring
        theme: page.theme
        zoom: view.zoomFactor > 0 ? view.zoomFactor : 1.0
        shown: false
        z: 5
    }

    // -------------------------------------------------------------------------
    // 加载进度与状态提示（覆盖在网页之上的极简层）
    // -------------------------------------------------------------------------
    Rectangle {
        id: progressBar
        anchors.top: parent.top
        height: 3
        width: parent.width * Math.max(0, Math.min(1, view.loadProgress / 100))
        color: page.theme.accentWarm
        opacity: view.loading ? 0.9 : 0.0
        visible: opacity > 0.01
        z: 8

        Behavior on opacity { NumberAnimation { duration: page.theme.animDurationFast } }
        Behavior on width { NumberAnimation { duration: 120 } }
    }

    // -------------------------------------------------------------------------
    // 错误 / 崩溃兜底层
    // -------------------------------------------------------------------------
    Rectangle {
        id: errorLayer
        anchors.fill: parent
        visible: page._crashed || page._errorText !== ""
        color: Qt.rgba(page.theme.paper.r, page.theme.paper.g, page.theme.paper.b, 0.97)
        z: 20

        Column {
            anchors.centerIn: parent
            spacing: Math.round(18 * page.theme.uiScale)
            width: Math.min(parent.width * 0.7, Math.round(720 * page.theme.uiScale))

            Text {
                width: parent.width
                text: page._crashed ? "网页渲染进程已退出" : "无法打开该网页"
                color: page.theme.ink
                font.pixelSize: Math.round(30 * page.theme.uiScale)
                font.family: page.theme.fontFamily
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
            Text {
                width: parent.width
                text: page._errorText
                color: page.theme.inkSecondary
                font.pixelSize: page.theme.fontBody
                font.family: page.theme.fontFamily
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
            Text {
                width: parent.width
                text: "按「确认」重新加载，或按「返回」回到桌面"
                color: page.theme.inkMuted
                font.pixelSize: page.theme.fontMeta
                font.family: page.theme.fontFamily
                horizontalAlignment: Text.AlignHCenter
            }
        }
    }

    // -------------------------------------------------------------------------
    // 网页工具菜单（不抢焦点，纯覆盖层，方向键由页面逻辑接管）
    // -------------------------------------------------------------------------
    Rectangle {
        id: menuLayer
        visible: page._menuOpen
        opacity: visible ? 1.0 : 0.0
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: page.theme.safeMarginV
        anchors.rightMargin: page.theme.safeMarginH
        width: Math.round(340 * page.theme.uiScale / 1.5)
        height: menuColumn.height + Math.round(36 * page.theme.uiScale / 1.5)
        radius: page.theme.radiusLg
        color: page.theme.paperElevated
        border.width: 1
        border.color: page.theme.hairline
        z: 30

        Behavior on opacity { NumberAnimation { duration: page.theme.animDurationFast } }

        Column {
            id: menuColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Math.round(18 * page.theme.uiScale / 1.5)
            spacing: 6

            Text {
                text: "网页工具"
                color: page.theme.inkMuted
                font.pixelSize: page.theme.fontCaption
                font.family: page.theme.fontFamily
                bottomPadding: 6
            }

            Repeater {
                model: page._menuItems
                delegate: Rectangle {
                    required property int index
                    required property var modelData
                    width: menuColumn.width
                    height: Math.round(52 * page.theme.uiScale / 1.5)
                    radius: page.theme.radiusMd
                    color: page._menuIndex === index ? page.theme.focusSurface : "transparent"
                    border.width: page._menuIndex === index ? page.theme.shellFocusBorderWidth : 0
                    border.color: page.theme.focusWarm

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(14 * page.theme.uiScale / 1.5)
                        text: modelData.label
                        color: page._menuIndex === index ? page.theme.ink : page.theme.inkSecondary
                        font.pixelSize: page.theme.fontMeta
                        font.family: page.theme.fontFamily
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 生命周期
    // -------------------------------------------------------------------------
    Component.onCompleted: {
        if (page.webProfile)
            view.profile = page.webProfile
        page.applyWebLifecycle()

        // 语义输入 → 页面动作（唯一接线点，避免 Shell / 网页重复处理）
        input.navigation.connect(page.handleNavigate)
        input.confirmed.connect(function(repeat, source) { page.handleConfirm() })
        input.backRequested.connect(function(source) { page.handleBack() })
        input.menuRequested.connect(function(source) { page.handleMenu() })
        input.mediaRequested.connect(function(action, source) { page.handleMedia(action) })
        input.scrollRequested.connect(function(direction, repeat, magnitude, held, source) {
            page.handleScroll(direction, repeat, magnitude, held, source)
        })

        bridge.stateReceived.connect(page._onBridgeState)
        bridge.pageError.connect(function(message) {
            console.warn("[WebViewPage] 页面脚本上报错误: " + message)
        })
        if (page.startUrl !== "")
            page.openUrl(page.startUrl)
    }

    Component.onDestruction: {
        page._destroyed = true
        historyStepTimer.stop()
        refreshTimer.stop()
        crashRecoveryTimer.stop()
    }

    onStartUrlChanged: {
        if (page.startUrl !== "")
            page.openUrl(page.startUrl)
    }

    onWebProfileChanged: {
        if (page.webProfile)
            view.profile = page.webProfile
    }

    onSuspendedChanged: {
        if (page.suspended) {
            ring.shown = false
            page._backPending = false
        }
    }

    onActiveChanged: {
        if (page.active) {
            if (page._crashed)
                crashRecoveryTimer.restart()
            if (!page._agentReady && !page._bootstrapped && page._hasCommittedPage
                    && !view.loading)
                Qt.callLater(page.bootstrap)
            Qt.callLater(function() {
                if (page.active)
                    view.forceActiveFocus()
            })
        } else {
            page._menuOpen = false
            ring.shown = false
            input.reset()
            // 浏览器标签只是渲染代理，焦点快照由 BrowserPage 统一维护；
            // 后台标签绝不能覆盖 Shell 的 "browser" 上下文。
            if (page.focusManager && !page.externalChrome)
                page.focusManager.rememberContext(page.focusViewName)
        }
    }

    // -------------------------------------------------------------------------
    // 对外接口
    // -------------------------------------------------------------------------
    function openUrl(targetUrl) {
        if (!targetUrl)
            return
        console.info("[WEB-LIFECYCLE] " + page.debugTag + " loadRequest url=" + targetUrl)
        page._crashed = false
        page._errorText = ""
        page._crashCount = 0
        page._backPending = false
        page._snapshot = ({})
        view.url = targetUrl
    }

    function reload() {
        console.info("[WEB-LIFECYCLE] " + page.debugTag + " reloadRequest url=" + view.url)
        page._errorText = ""
        page._crashed = false
        page._backPending = false
        view.reload()
    }

    function captureFocusContext() {
        return { focusId: page._snapshot && page._snapshot.focusId ? page._snapshot.focusId : "" }
    }

    function restoreFocusContext(context) {
        Qt.callLater(function() {
            if (!page.active) return
            view.forceActiveFocus()
            page._requestState()
        })
    }

    function focusDefaultFocus() {
        view.forceActiveFocus()
        page._requestState()
    }

    // -------------------------------------------------------------------------
    // 启动 / 站点规则
    // -------------------------------------------------------------------------
    function injectRuntimeScripts(done) {
        if (page._runtimeScriptsInjected) {
            if (done) done()
            return
        }
        page._runtimeScriptsInjected = true
        view.runJavaScript(page.channelScriptSource, function() {
            view.runJavaScript(page.agentScriptSource, function() {
                console.info("[WEB-SCRIPTS] injected channel+agent profile="
                             + (page.webProfile ? "browser" : "default"))
                if (done) done()
            })
        })
    }

    function bootstrap() {
        // 浏览器标签允许后台加载完成后就初始化适配代理，切换到该标签时
        // 立即可用；独立网页运行仍保持原有“激活后才初始化”的行为。
        if (!page.active && page.startUrl === "" && !page.externalChrome)
            return

        page._navMode = rules.navigationModeFor(view.url)
        page._bootstrapped = true

        var scriptAllowed = rules.scriptEnabledFor(view.url) && page._navMode !== "off"
        if (!scriptAllowed) {
            page._agentReady = false
            ring.shown = false
            console.info("[WEB-READY] url=" + view.url + " agent=false mode=" + page._navMode)
            console.info("[WebViewPage] 站点适配脚本已禁用: " + view.url + " mode=" + page._navMode)
            if (page.active)
                view.forceActiveFocus()
            return
        }

        // 激活受控代理：未激活前脚本完全休眠（不遍历 DOM、不注册监听）。
        view.runJavaScript("(typeof __aetheris !== 'undefined' && __aetheris.version >= 1)"
                           + " ? __aetheris.start() : false", function(ok) {
            page._agentReady = (ok === true)
            console.info("[WEB-READY] url=" + view.url + " agent=" + page._agentReady
                         + " mode=" + page._navMode)
            if (!page._agentReady) {
                console.warn("[WebViewPage] 适配脚本未注入，回退原生导航: " + view.url)
                return
            }
            view.runJavaScript("__aetheris.markDirty()")
            if (!page.active)
                return
            view.forceActiveFocus()
            page.requestSnapshot(function(snap) {
                if (!snap)
                    return
                if (!snap.focusId)
                    page.focusInitial(snap)
            })
        })
    }

    function focusInitial(snap) {
        var sel = navigator.selectInitial(snap.candidatesList, 0, 0,
                                          snap.viewport.w, snap.viewport.h)
        if (sel.index >= 0)
            page.focusTarget(sel.id)
    }

    // -------------------------------------------------------------------------
    // 状态同步
    // -------------------------------------------------------------------------
    function _onBridgeState(state) {
        if (!state || state.ok !== true)
            return
        // 事件上报只包含状态，不包含候选/滚动链；合并保留上一次快照的几何数据，
        // 避免页面内部焦点变化后滚动策略短暂失效。
        var previous = page._snapshot || ({})
        var merged = Object.assign({}, state)
        merged.candidatesList = previous.candidatesList || []
        merged.scrollChain = previous.scrollChain || []
        page._snapshot = merged
        input.pageOwnsBack = (state.select === true)
        if (page.active) {
            if (state.focusRect)
                page.setRing(state.focusRect)
            else
                ring.shown = false
        }
    }

    function _requestState() {
        if (!page._agentReady || page.suspended)
            return
        page.requestSnapshot(null)
    }

    function _refreshRingSoon() {
        refreshTimer.restart()
    }

    // 页面历史长度是唯一可靠的“是否还能后退”来源。urlChanged 之后延迟读取，
    // 确保 Chromium 已经提交新的 session history 条目。
    function refreshHistoryState() {
        var seq = ++page._historySeq
        view.runJavaScript("history.length", function(raw) {
            if (seq !== page._historySeq)
                return
            var length = Number(raw)
            if (!isFinite(length) || length < 1)
                return
            page._historyLength = length
            console.info("[WEB-HISTORY] " + page.debugTag + " length=" + length
                         + " forwardDepth=" + page._forwardDepth
                         + " canGoBack=" + page.canGoBack
                         + " canGoForward=" + page.canGoForward)
        })
    }

    function _onUrlChanged() {
        if (page._historyStepPending) {
            // 本次 URL 变化正是上一步 goBack/goForward 的结果，保留前进深度。
            page._historyStepPending = false
            historyStepTimer.stop()
            Qt.callLater(page.refreshHistoryState)
            return
        }
        // 普通的新导航会截断前进历史。
        page._forwardDepth = 0
        Qt.callLater(page.refreshHistoryState)
    }

    function requestSnapshot(callback) {
        if (!page._agentReady) {
            if (callback) callback(null)
            return
        }
        var seq = ++page._requestSeq
        view.runJavaScript("__aetheris.snapshot()", function(raw) {
            if (seq !== page._requestSeq)
                return
            var snap = page.parseJson(raw)
            if (!snap || snap.ok !== true) {
                if (callback) callback(null)
                return
            }
            page._snapshot = snap
            input.pageOwnsBack = (snap.select === true)
            if (page.active) {
                if (snap.focusRect)
                    page.setRing(snap.focusRect)
                else
                    ring.shown = false
            }
            if (callback) callback(snap)
        })
    }

    function parseJson(raw) {
        if (raw === undefined || raw === null || raw === "")
            return null
        try {
            return (typeof raw === "string") ? JSON.parse(raw) : raw
        } catch (e) {
            console.warn("[WebViewPage] 状态解析失败: " + e)
            return null
        }
    }

    function setRing(rect) {
        if (!rect || rect.w === undefined)
            return
        ring.targetRect = Qt.rect(rect.x, rect.y, rect.w, rect.h)
        ring.subtle = (page._snapshot.activeTag === "INPUT" || page._snapshot.activeTag === "TEXTAREA")
        ring.shown = page.active
    }

    function rectInViewport(rect, viewport) {
        if (!rect || !viewport)
            return false
        return rect.y + rect.h > 0 && rect.y < viewport.h
                && rect.x + rect.w > 0 && rect.x < viewport.w
    }

    // -------------------------------------------------------------------------
    // 空间导航 / 滚动
    // -------------------------------------------------------------------------
    function handleNavigate(direction, repeat, magnitude, heldMs, source) {
        if (!page.active)
            return
        if (page._menuOpen) {
            page._moveMenu(direction)
            return
        }
        if (page.inputService && page.inputService.isOpen())
            return

        if (!page._agentReady) {
            page.nativeScroll(direction, magnitude)
            return
        }

        page.requestSnapshot(function(snap) {
            if (!snap) {
                page.nativeScroll(direction, magnitude)
                return
            }

            // 视频播放页：左右键直接快进 / 快退，避免与页面导航争夺
            if (snap.media && snap.media.mode === true
                    && (direction === SpatialFocusNavigator.Left
                        || direction === SpatialFocusNavigator.Right)) {
                console.info("[WEB-MEDIA] seek=" + (direction === SpatialFocusNavigator.Right ? 10 : -10))
                view.runJavaScript("__aetheris.seek(" + (direction === SpatialFocusNavigator.Right ? 10 : -10) + ")")
                return
            }

            if (!page._readMode) {
                var hasFocus = !!snap.focusRect
                var selection
                if (hasFocus) {
                    selection = navigator.select(snap.candidatesList,
                                                 snap.focusRect.x, snap.focusRect.y,
                                                 snap.focusRect.w, snap.focusRect.h,
                                                 0, 0, snap.viewport.w, snap.viewport.h,
                                                 direction, true)
                } else {
                    selection = navigator.selectInitial(snap.candidatesList,
                                                        0, 0, snap.viewport.w, snap.viewport.h)
                }

                if (selection.index >= 0) {
                    console.info("[WEB-NAV] dir=" + direction + " target=" + selection.id
                                 + " offscreen=" + selection.offscreen
                                 + " confidence=" + selection.confidence.toFixed(2))
                    page.focusTarget(selection.id)
                    return
                }
                console.info("[WEB-NAV] dir=" + direction + " target=none cand="
                             + (snap.candidatesList ? snap.candidatesList.length : -1)
                             + " focus=" + (snap.focusId ? snap.focusId : "-")
                             + " vp=" + (snap.viewport ? snap.viewport.w + "x" + snap.viewport.h : "?"))
            }

            // 没有合理的焦点目标：进入滚动策略（只驱动一个滚动容器）
            var plan = scrollPolicy.plan(direction, source, magnitude, heldMs,
                                         snap.scrollChain || [])
            if (plan.handled) {
                console.info("[WEB-SCROLL] target=" + plan.targetId + " dx=" + plan.dx
                             + " dy=" + plan.dy)
                view.runJavaScript("__aetheris.scroll(" + JSON.stringify(plan.targetId)
                                   + "," + plan.dx + "," + plan.dy + ")", function(raw) {
                    var moved = page.parseJson(raw)
                    if (moved)
                        console.info("[WEB-SCROLL] moved=" + moved.moved)
                })
                return
            }

            if (snap.candidatesList.length === 0 && !page._readMode) {
                page.nativeScroll(direction, magnitude)
            }
        })
    }

    function nativeScroll(direction, magnitude) {
        var step = 110 * (magnitude && magnitude > 0 ? magnitude : 1.0)
        var dx = 0
        var dy = 0
        if (direction === SpatialFocusNavigator.Up) dy = -step
        else if (direction === SpatialFocusNavigator.Down) dy = step
        else if (direction === SpatialFocusNavigator.Left) dx = -step
        else if (direction === SpatialFocusNavigator.Right) dx = step
        view.runJavaScript("window.scrollBy(" + dx + "," + dy + ")")
    }

    function focusTarget(id) {
        if (!id)
            return
        view.runJavaScript("__aetheris.focus(" + JSON.stringify(id) + ")", function(raw) {
            var result = page.parseJson(raw)
            if (!result || result.ok !== true)
                return
            if (result.rect) {
                ring.targetRect = Qt.rect(result.rect.x, result.rect.y,
                                          result.rect.w, result.rect.h)
                ring.subtle = result.editing === true
                ring.shown = page.active
            }
            page._requestState()
        })
    }

    // -------------------------------------------------------------------------
    // 确认 / 输入法
    // -------------------------------------------------------------------------
    function handleConfirm() {
        if (!page.active)
            return
        if (page._menuOpen) {
            page.activateMenuItem()
            return
        }
        if (page._crashed || page._errorText !== "") {
            page.reload()
            return
        }
        if (!page._agentReady)
            return

        view.runJavaScript("__aetheris.activate()", function(raw) {
            var result = page.parseJson(raw)
            if (!result)
                return
            console.info("[WEB-CONFIRM] kind=" + result.kind
                         + (result.id ? " id=" + result.id : ""))
            if (result.kind === "text")
                page.openIme(result)
            else if (result.kind === "click" || result.kind === "select")
                page._refreshRingSoon()
        })
    }

    function openIme(info) {
        if (!page.inputService)
            return

        page._imeTargetId = info.id || ""
        page._imeMasked = info.masked === true
        console.info("[WEB-IME] open target=" + page._imeTargetId
                     + " masked=" + page._imeMasked)
        imeBuffer.text = ""
        imeBuffer.cursorPosition = 0

        // 输入法打开前确保 WebView 持有焦点，关闭后即可精确恢复
        view.forceActiveFocus()

        var opened = page.inputService.requestInput(imeBuffer, {
            title: page._imeMasked ? "安全输入" : "输入",
            hint: page._imeMasked ? "密码仅在本机输入面板中处理" : "",
            masked: page._imeMasked,
            allowEmpty: true,
            maxLength: info.maxLength && info.maxLength > 0 ? info.maxLength : -1,
            showKeyboard: true,
            logValue: false,
            accepted: function() {
                page._pushImeText(true)
                page._finishIme()
            },
            canceled: function() {
                page._finishIme()
            }
        })

        if (!opened) {
            page._imeTargetId = ""
            page.statusMessage("输入法暂不可用")
        }
    }

    function _pushImeText(commit) {
        if (!page._agentReady || page._imeTargetId === "")
            return
        view.runJavaScript("__aetheris.setText(" + JSON.stringify(imeBuffer.text) + ","
                           + imeBuffer.cursorPosition + "," + (commit ? "true" : "false") + ")")
    }

    function _finishIme() {
        console.info("[WEB-IME] commit len=" + imeBuffer.text.length)
        page._imeTargetId = ""
        page._imeMasked = false
        if (!page.active)
            return
        Qt.callLater(function() {
            if (!page.active) return
            view.forceActiveFocus()
            page._requestState()
        })
    }

    // -------------------------------------------------------------------------
    // 返回键优先级
    // -------------------------------------------------------------------------
    // 网页原生处理了一次返回（probe）：短时间内再次返回升级为系统返回链。
    function handleProbe(key) {
        if (key !== Qt.Key_Escape && key !== Qt.Key_Back)
            return
        var now = Date.now()
        if (page._lastProbeAt > 0 && now - page._lastProbeAt < 1200) {
            page._lastProbeAt = 0
            input.pageOwnsBack = false
            page.handleBack()
            return
        }
        page._lastProbeAt = now
        page.statusMessage("再按一次返回键离开网页控件")
    }

    function backDecisionName(decision) {
        var names = ["closeIme", "dismissTransient", "goBack", "pageBack", "armExit", "exit"]
        return (decision >= 0 && decision < names.length) ? names[decision] : ("unknown(" + decision + ")")
    }

    // 执行一次网页内部的返回动作（例如页面自己的返回按钮 / 弹层）。
    // 返回值通过 callback(handled) 异步给出；回调只在本标签页仍然激活时生效。
    function performPageBack(callback) {
        if (page._destroyed || !page.active) {
            if (callback) callback(false)
            return
        }
        if (page._backPending) {
            if (callback) callback(true)
            return
        }
        page._backPending = true
        console.info("[WEB-BACK] " + page.debugTag + " pageBack roundtrip")
        view.runJavaScript("__aetheris.pageBack()", function(raw) {
            if (page._destroyed)
                return
            page._backPending = false
            var result = page.parseJson(raw)
            var handled = !!(result && result.handled === true)
            if (handled)
                page._refreshRingSoon()
            if (callback && page.active)
                callback(handled)
        })
    }

    // 关闭网页临时界面（弹窗 / 下拉 / 抽屉）。
    function dismissTransient(callback) {
        if (page._destroyed || !page.active) {
            if (callback) callback(false)
            return
        }
        if (page._backPending) {
            if (callback) callback(true)
            return
        }
        page._backPending = true
        view.runJavaScript("__aetheris.dismiss()", function(raw) {
            if (page._destroyed)
                return
            page._backPending = false
            var result = page.parseJson(raw)
            var handled = !!(result && result.dismissed === true)
            if (handled)
                page._refreshRingSoon()
            if (callback && page.active)
                callback(handled)
        })
    }

    // 浏览器模式：网页自身已无返回目标时，把决定权交回 BrowserPage
    // （其他标签页 / Aetheris 上一级界面），不在标签渲染层直接退出 Shell。
    function continueBrowserBack(snap) {
        if (snap && snap.transient === true) {
            page.dismissTransient(function(handled) {
                if (handled)
                    return
                page.browserHistoryBack()
            })
            return
        }
        page.browserHistoryBack()
    }

    function browserHistoryBack() {
        if (page.canGoBack) {
            console.info("[WEB-BACK] " + page.debugTag + " goBack url=" + view.url)
            page.goBack()
            return
        }
        if (page._agentReady) {
            page.performPageBack(function(handled) {
                if (!handled) {
                    console.info("[WEB-BACK] " + page.debugTag + " unhandled -> BrowserPage")
                    page.backUnhandled()
                }
            })
            return
        }
        console.info("[WEB-BACK] " + page.debugTag + " unhandled (no agent) -> BrowserPage")
        page.backUnhandled()
    }

    function handleBack() {
        if (!page.active)
            return
        if (view.isFullScreen) {
            page.exitFullScreen()
            return
        }
        if (page._menuOpen) {
            page._menuOpen = false
            view.forceActiveFocus()
            return
        }
        if (page.inputService && page.inputService.isOpen()) {
            page.inputService.close(false)
            return
        }

        var snap = page._snapshot ? page._snapshot : ({})

        // 浏览器模式：历史回退 / 站内返回 / 标签与 Shell 退出由 BrowserPage 统一裁决。
        if (page.externalChrome) {
            console.info("[WEB-BACK] " + page.debugTag + " browser mode url=" + view.url
                         + " canGoBack=" + page.canGoBack
                         + " transient=" + (snap.transient === true)
                         + " pageBack=" + (snap.pageBack === true))
            page.continueBrowserBack(snap)
            return
        }

        var decision = backPolicy.decide(false, snap.transient === true,
                                         page.canGoBack, snap.pageBack === true)
        console.info("[WEB-BACK] decision=" + page.backDecisionName(decision)
                     + (page.externalChrome ? (" tab=" + page.debugTag) : ""))

        if (decision === WebBackController.CloseIme) {
            if (page.inputService) page.inputService.close(false)
            return
        }
        if (decision === WebBackController.DismissTransient) {
            view.runJavaScript("__aetheris.dismiss()", function(raw) {
                var result = page.parseJson(raw)
                if (!result || result.dismissed !== true)
                    page.fallbackBack()
                else
                    page._refreshRingSoon()
            })
            return
        }
        if (decision === WebBackController.GoBack) {
            page.goBack()
            return
        }
        if (decision === WebBackController.PageBack) {
            view.runJavaScript("__aetheris.pageBack()", function(raw) {
                var result = page.parseJson(raw)
                if (!result || result.handled !== true)
                    page.fallbackBack()
            })
            return
        }
        if (decision === WebBackController.ArmExit) {
            console.info("[WEB-BACK] decision=armExit"
                         + (page.externalChrome ? (" tab=" + page.debugTag) : ""))
            page.statusMessage("再按一次返回键退出网页")
            return
        }
        if (decision === WebBackController.Exit) {
            console.info("[WEB-EXIT] " + page.debugTag + " reason=back")
            page.exitRequested()
        }
    }

    function fallbackBack() {
        if (page.canGoBack) {
            page.goBack()
            return
        }
        page.armExit()
        page.statusMessage("再按一次返回键退出网页")
    }

    function armExit() {
        console.info("[WEB-BACK] armExit"
                     + (page.externalChrome ? (" tab=" + page.debugTag) : ""))
        backPolicy.arm()
    }

    function handleMenu() {
        if (!page.active)
            return
        if (page.externalChrome) {
            page.chromeMenuRequested()
            return
        }
        page._menuOpen = !page._menuOpen
        page._menuIndex = 0
        console.info("[WEB-MENU] open=" + page._menuOpen)
        if (!page._menuOpen)
            view.forceActiveFocus()
    }

    function _moveMenu(direction) {
        var count = page._menuItems.length
        if (direction === SpatialFocusNavigator.Down)
            page._menuIndex = (page._menuIndex + 1) % count
        else if (direction === SpatialFocusNavigator.Up)
            page._menuIndex = (page._menuIndex + count - 1) % count
    }

    function activateMenuItem() {
        var item = page._menuItems[page._menuIndex]
        if (!item)
            return
        page._menuOpen = false
        console.info("[WEB-MENU] action=" + item.action)
        if (item.action === "reload") page.reload()
        else if (item.action === "goBack") { page.goBack() }
        else if (item.action === "readmode") page._readMode = !page._readMode
        else if (item.action === "exit") { console.info("[WEB-EXIT] reason=menu"); page.exitRequested() }
        view.forceActiveFocus()
    }

    // -------------------------------------------------------------------------
    // 媒体键与手柄摇杆
    // -------------------------------------------------------------------------
    function handleMedia(action) {
        if (!page.active || !page._agentReady)
            return
        console.info("[WEB-MEDIA] action=" + action)
        view.runJavaScript("__aetheris.media(" + JSON.stringify(action) + ")", function(raw) {
            var result = page.parseJson(raw)
            if (result && result.handled === true)
                page._refreshRingSoon()
        })
    }

    function handleStick(x, y) {
        if (!page.active)
            return
        input.setStickAxis(x, y)
    }

    function handleGamepadAction(action, pressed) {
        if (!page.active)
            return
        if (pressed)
            input.pressAction(action, WebInputController.Gamepad)
        else
            input.releaseAction(action)
    }

    function findText(text, backward) {
        if (!text)
            return
        view.findText(text, backward === true ? WebEngineView.FindBackward : 0)
    }

    function goBack() {
        if (page._destroyed || !page.canGoBack)
            return false
        if (page._historyStepPending)
            return true
        page._forwardDepth += 1
        page._historyStepDirection = -1
        page._historyStepPending = true
        historyStepTimer.restart()
        console.info("[WEB-BACK] " + page.debugTag + " goBack step url=" + view.url
                     + " forwardDepth=" + page._forwardDepth)
        // 加载中按返回：先停止当前导航，再退回到上一个已提交页面，
        // 避免 goBack 被尚未提交的导航吞掉。
        if (view.loading)
            view.stop()
        if (view.canGoBack)
            view.goBack()
        else
            view.goBackOrForward(-1)
        return true
    }

    function goForward() {
        if (!page.canGoForward)
            return false
        page._forwardDepth = Math.max(0, page._forwardDepth - 1)
        page._historyStepDirection = 1
        page._historyStepPending = true
        historyStepTimer.restart()
        console.info("[WEB-FORWARD] " + page.debugTag + " goForward step url=" + view.url
                     + " forwardDepth=" + page._forwardDepth)
        if (view.canGoForward)
            view.goForward()
        else
            view.goBackOrForward(1)
        return true
    }

    function stopLoading() {
        view.stop()
    }

    function scrollPageBy(dx, dy) {
        view.runJavaScript("window.scrollBy({left:" + Number(dx) + ",top:" + Number(dy) + ",behavior:'auto'})")
    }

    function _toCssPoint(winX, winY) {
        var localPt = view.mapFromItem(null, Number(winX), Number(winY))
        var z = (view.zoomFactor > 0) ? view.zoomFactor : 1.0
        return { x: localPt.x / z, y: localPt.y / z }
    }

    // 探测光标下的元素类型: "input" | "link" | "default"（按 zoomFactor 校正命中坐标）
    function inspectElementAt(x, y, callback) {
        if (page._destroyed || !view)
            return
        var pt = page._toCssPoint(x, y)
        view.runJavaScript(
            "(function(){var el=document.elementFromPoint(" + pt.x + "," + pt.y + ");"
            + "if(!el)return 'default';"
            + "var tag=(el.tagName||'').toLowerCase();"
            + "if(tag==='input'||tag==='textarea'||el.isContentEditable)return 'input';"
            + "var cur=el;for(var i=0;i<6&&cur;i++){"
            + "var t=(cur.tagName||'').toLowerCase();"
            + "if(t==='a'||t==='button'||cur.getAttribute&&cur.getAttribute('role')==='button'||cur.onclick)return 'link';"
            + "cur=cur.parentElement;}return 'default';})();",
            function(kind) {
                if (page._destroyed) return
                if (callback) callback(String(kind || "default"))
            })
    }

    // 指针模式兜底 DOM 点击（缩放校正后查找最近可交互祖先并派发完整事件序列）
    function clickAt(x, y, callback) {
        if (page._destroyed || !view)
            return
        var pt = page._toCssPoint(x, y)
        view.runJavaScript(
            "(function(){var x=" + pt.x + ",y=" + pt.y + ";"
            + "var raw=document.elementFromPoint(x,y);if(!raw)return {ok:false,input:false};"
            + "var target=raw.closest?raw.closest('a[href],button,[role=\"button\"],input,textarea,select,label,summary'):raw;"
            + "var el=target||raw;"
            + "var o={bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,view:window,button:0};"
            + "if(typeof PointerEvent==='function'){el.dispatchEvent(new PointerEvent('pointerdown',o));}"
            + "el.dispatchEvent(new MouseEvent('mousedown',o));"
            + "if(typeof PointerEvent==='function'){el.dispatchEvent(new PointerEvent('pointerup',o));}"
            + "el.dispatchEvent(new MouseEvent('mouseup',o));"
            + "var tag=(el.tagName||'').toLowerCase();"
            + "if(tag==='a'||tag==='button'){if(typeof el.click==='function')el.click();else el.dispatchEvent(new MouseEvent('click',o));}"
            + "else{el.dispatchEvent(new MouseEvent('click',o));}"
            + "if(typeof el.focus==='function')el.focus();"
            + "var isInput=(tag==='input'||tag==='textarea'||el.isContentEditable===true);"
            + "return {ok:true,tag:tag,input:isInput,value:isInput?(el.value||''):'',placeholder:isInput?(el.placeholder||''):''};})();",
            function(res) {
                if (page._destroyed) return
                console.info("[WEB-POINTER] domClick=" + JSON.stringify(res))
                if (callback) callback(res || { ok: false, input: false })
            })
    }

    function setFocusedInputValue(value) {
        var jsonVal = JSON.stringify(String(value || ""))
        view.runJavaScript(
            "(function(){var el=document.activeElement;if(!el)return false;"
            + "var tag=(el.tagName||'').toLowerCase();"
            + "if(tag==='input'||tag==='textarea'){el.value=" + jsonVal + ";"
            + "el.dispatchEvent(new Event('input',{bubbles:true}));"
            + "el.dispatchEvent(new Event('change',{bubbles:true}));return true;}"
            + "if(el.isContentEditable){el.innerText=" + jsonVal + ";"
            + "el.dispatchEvent(new Event('input',{bubbles:true}));return true;}return false;})();")
    }

    function exitFullScreen() {
        view.runJavaScript(
            "(function(){try{if(document.fullscreenElement)document.exitFullscreen();"
            + "var v=document.querySelector('video');if(v&&v.webkitDisplayingFullscreen)"
            + "v.webkitExitFullscreen();}catch(e){}})();")
    }

    function setZoomFactor(zoom) {
        var clamped = Math.max(0.25, Math.min(3.0, Number(zoom) || 1.5))
        page.desiredZoomFactor = clamped
        view.zoomFactor = clamped
    }

    function stopFinding() {
        view.findText("")
    }

    function setAudioMuted(muted) {
        if (view.audioMuted !== undefined)
            view.audioMuted = muted === true
    }

    // 退出浏览器 / 关闭标签前强制停止网页媒体，避免声音在后台继续播放。
    function pausePlayback() {
        view.runJavaScript(
            "(function(){try{var m=document.querySelectorAll('video,audio');var p=0;"
            + "for(var i=0;i<m.length;i++){try{if(!m[i].paused){m[i].pause();p++;}}catch(e){}}"
            + "console.log('[WEB-MEDIA] paused-only='+p);}catch(e){}})();")
        console.info("[WEB-MEDIA] pause playback (preserve source)")
    }

    function stopPlayback() {
        view.runJavaScript(
            "(function(){try{var m=document.querySelectorAll('video,audio');var p=0;"
            + "for(var i=0;i<m.length;i++){try{m[i].pause();"
            + "if(m[i].paused)p++;m[i].removeAttribute('src');m[i].load();}catch(e){}}"
            + "console.log('[WEB-MEDIA] paused='+p+' total='+m.length);}catch(e){}})();")
        console.info("[WEB-MEDIA] stop playback")
    }

    function capturePreview(path, callback) {
        if (!callback)
            return
        view.grabToImage(function(result) {
            if (!result) {
                callback("")
                return
            }
            const ok = result.saveToFile(path)
            callback(ok ? path : "")
        })
    }

    function handleScroll(direction, repeat, magnitude, heldMs, source) {
        if (!page.active || !page._agentReady)
            return
        var snap = page._snapshot || ({})
        var plan = scrollPolicy.plan(direction, source, magnitude, heldMs,
                                     snap.scrollChain || [])
        if (!plan.handled)
            return
        view.runJavaScript("__aetheris.scroll(" + JSON.stringify(plan.targetId)
                           + "," + plan.dx + "," + plan.dy + ")")
    }
}