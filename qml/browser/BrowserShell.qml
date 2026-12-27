import QtQuick
import "../theme"
import "../components"
import Aetheris.Web 1.0
import Aetheris.Browser 1.0

// =============================================================================
// Aetheris Browser - 核心浏览器壳与唯一输入焦点状态机 (BrowserShell)
// =============================================================================
// 设计核心：单一权威状态机 inputMode（4 种严格互斥模式）：
//   1. StartPage  : 起始页（方向键直接导航搜索框 / 常用磁贴 / 最近与收藏）
//   2. WebBrowse  : 网页浏览（左摇杆虚拟光标 + 右摇杆平滑滚动 + A 键左键点击）
//   3. Toolbar    : 顶栏操作（方向键横向切换 7 个核心控件 / 地址栏输入 Enter 直达）
//   4. Overlay    : 模态弹层（菜单 / 标签切换 / 历史收藏下载 / 查找 / 缩放 / 设置）
//
// 严格的模态锁（彻底杜绝事件穿透）：
//   * 进入 Overlay 时立即清零所有摇杆状态并停止驱动定时器
//   * 全屏模态遮罩层吞掉所有鼠标点击、滚轮、悬停与未处理按键
//   * 右摇杆仅在 WebBrowse 态生效，其余状态严格丢弃
//   * Overlay 模式下按 B / Esc 仅关闭弹层并恢复进入前模式，绝不触发网页后退
// =============================================================================

FocusScope {
    id: shell

    required property Theme theme
    property var browser: null
    property var inputService: null
    property var focusManager: null
    property var shellWindow: null
    property var systemService: null
    property bool active: false
    property string startUrl: ""
    property bool startPrivate: false

    signal exitRequested()
    signal toastRequested(string message)
    signal routerStateChanged()

    // ---- 唯一输入焦点状态机 -------------------------------------------------
    property string inputMode: "StartPage"          // StartPage | WebBrowse | Toolbar | Overlay
    property string previousInputMode: "StartPage"  // 进入 Overlay 前的模式（关闭时精确恢复）
    property string overlayKind: ""                 // "" | menu | tabs | library | settings | find | zoom
    property string libraryMode: "history"          // history | bookmarks | downloads
    property bool toolbarVisible: true              // 支持一键切换顶栏显隐（全屏沉浸浏览）
    property bool editingText: false                // 地址栏 / 起始页搜索框处于输入态

    // ---- 虚拟光标与摇杆状态（仅 WebBrowse 驱动） ----------------------------
    property real _lstickX: 0
    property real _lstickY: 0
    property real _rstickX: 0
    property real _rstickY: 0
    property real _stickHoldMs: 0
    property string _dpadCursorDir: ""
    property string _cursorKind: "default"          // default | link | input
    property bool _cursorClicking: false
    property bool _mouseTakeover: false
    property bool _pointerInitialized: false
    property bool _fsCursorHidden: false
    property bool _toolbarBeforeFs: true
    property real _lastHoverX: -1
    property real _lastHoverY: -1
    property bool _exiting: false

    // ---- 离散摇杆导航（仅在非 WebBrowse 态下把左摇杆转为方向键） ------------
    property string _navStickDir: ""

    // ---- B 键防抖（严防连按卡死 / 一次按 B 退两级） -------------------------
    property double _lastBackMs: 0
    readonly property int _backCooldownMs: 180

    // ---- 供 Main / FocusManager / WebInputRouter 使用的只读代理 -------------
    property var activeTabItem: null
    readonly property var activeTabInputController: activeTabItem ? activeTabItem.inputController : null
    readonly property var activeTabFocusItem: activeTabItem ? activeTabItem.focusItem : null
    readonly property bool fullScreenActive: activeTabItem ? activeTabItem.isFullScreen : false
    // 网页浏览态采用虚拟光标驱动，仅在物理鼠标接管时将原生焦点交给 WebView
    readonly property bool webFocusActive: active
                                           && inputMode === "WebBrowse"
                                           && _mouseTakeover
                                           && !fullScreenActive

    readonly property bool activeLoading: browser && browser.activeTabInfo
                                          ? (browser.activeTabInfo.loading === true) : false
    readonly property int activeProgress: browser && browser.activeTabInfo
                                          && browser.activeTabInfo.progress !== undefined
                                          ? Number(browser.activeTabInfo.progress) : 0
    readonly property bool systemOverlayOpen: (inputService && inputService.isOpen())
                                              || false

    // 兼容旧属性（Main.qml / ControllerActionBar 读取）
    readonly property string surface: inputMode === "StartPage" ? "home"
                                    : (previousInputMode === "StartPage" && inputMode === "Overlay"
                                       ? "home" : "web")
    readonly property string overlay: overlayKind
    readonly property bool chromeVisible: toolbarVisible && inputMode === "Toolbar"
    readonly property bool pointerMode: inputMode === "WebBrowse" && !_mouseTakeover
    // 由 BrowserKeyHints 统一承担底部提示，向 Main.qml 声明空列表避免双提示栏
    readonly property var actionBarActions: []

    BrowserTheme { id: browserTheme; base: shell.theme }

    readonly property var mediaOrchestrator: (typeof NativeMediaOrchestrator !== "undefined")
                                             ? NativeMediaOrchestrator : null
    readonly property var pointerBridge: (typeof NativeBrowserPointer !== "undefined")
                                         ? NativeBrowserPointer : null

    // 键盘快捷键（由用户设置同步）
    property string keyAddress: "Ctrl+L"
    property string keyNewTab: "Ctrl+T"
    property string keyCloseTab: "Ctrl+W"
    property string keyReopenTab: "Ctrl+Shift+T"
    property string keyHistory: "Ctrl+H"
    property string keyBookmarks: "Ctrl+Shift+B"
    property string keyDownloads: "Ctrl+J"
    property string keyFind: "Ctrl+F"
    property string keyReload: "Ctrl+R"
    property string keyTabs: "Ctrl+Tab"

    // -------------------------------------------------------------------------
    // 状态机唯一迁移入口
    // -------------------------------------------------------------------------
    function setInputMode(nextMode, nextOverlay) {
        const valid = (nextMode === "StartPage" || nextMode === "WebBrowse"
                       || nextMode === "Toolbar" || nextMode === "Overlay")
        if (!valid)
            return

        const prevMode = shell.inputMode
        const targetOverlay = (nextMode === "Overlay") ? String(nextOverlay || "menu") : ""

        if (nextMode === "Overlay" && prevMode !== "Overlay")
            shell.previousInputMode = prevMode

        // 只要离开 WebBrowse，立即清零全部摇杆向量并停止光标/滚屏定时器，严防残留穿透
        if (nextMode !== "WebBrowse")
            shell.resetMotionState()

        if (nextMode === "Toolbar")
            shell.toolbarVisible = true

        if (prevMode !== nextMode || shell.overlayKind !== targetOverlay) {
            shell.overlayKind = targetOverlay
            shell.inputMode = nextMode
            console.info("[BROWSER-MODE] " + prevMode + " -> " + nextMode
                         + (targetOverlay !== "" ? (" overlay=" + targetOverlay) : ""))
        }

        if (nextMode !== "Overlay")
            stickNavTimer.stop()

        shell.editingText = false
        shell.routerStateChanged()
        Qt.callLater(shell.applyFocus)
    }

    function resetMotionState() {
        shell._lstickX = 0
        shell._lstickY = 0
        shell._rstickX = 0
        shell._rstickY = 0
        shell._stickHoldMs = 0
        shell._dpadCursorDir = ""
        shell._navStickDir = ""
        shell._cursorClicking = false
        stickDriveTimer.stop()
        dpadCursorTimer.stop()
        inspectDebounceTimer.stop()
        stickNavTimer.stop()
    }

    function applyFocus() {
        if (!shell.active || shell._exiting)
            return
        if (shell.inputMode === "Overlay") {
            if (shell.overlayKind === "menu") overlayMenu.focusDefault()
            else if (shell.overlayKind === "tabs") tabSwitcher.focusDefault()
            else if (shell.overlayKind === "library") libraryView.focusDefault()
            else if (shell.overlayKind === "settings") settingsView.focusDefault()
            else if (shell.overlayKind === "find") findPanel.focusDefault()
            else if (shell.overlayKind === "zoom") zoomPanel.focusDefault()
            return
        }
        if (shell.inputMode === "Toolbar") {
            toolbar.focusDefault()
            return
        }
        if (shell.inputMode === "StartPage") {
            startPage.focusCurrent()
            return
        }
        // WebBrowse
        if (shell._mouseTakeover && shell.activeTabItem) {
            shell.activeTabItem.focusWeb()
        } else {
            shell.forceActiveFocus()
            shell.ensurePointerInViewport()
        }
    }

    function hasWebContent() {
        if (!shell.browser || shell.browser.tabCount <= 0)
            return false
        const url = String(shell.browser.activeUrl || "")
        return url !== "" && url !== "about:blank"
    }

    // -------------------------------------------------------------------------
    // 隐藏输入缓冲（查找 / 网页表单软键盘）
    // -------------------------------------------------------------------------
    TextInput {
        id: findBuffer
        width: 1; height: 1
        visible: false; focus: false
        objectName: "browserFindInput"
        onTextChanged: shell.applyFind(text)
    }

    TextInput {
        id: webInputBuffer
        width: 1; height: 1
        visible: false; focus: false
    }

    TextInput {
        id: addressImeBuffer
        width: 1; height: 1
        visible: false; focus: false
        objectName: "browserAddressInput"
    }

    // -------------------------------------------------------------------------
    // 1. 顶栏 (BrowserToolbar)
    // -------------------------------------------------------------------------
    BrowserToolbar {
        id: toolbar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        z: 100
        theme: shell.theme
        browser: shell.browser
        shown: shell.toolbarVisible
               && shell.inputMode !== "StartPage"
               && !shell.fullScreenActive
        active: shell.active && shell.inputMode === "Toolbar"
        loading: shell.activeLoading
        progress: shell.activeProgress

        onActionRequested: function(action) { shell.handleToolbarAction(action) }
        onNavigateSubmitted: function(input) { shell.openUrl(input) }
        onAddressKeyboardRequested: shell.openAddressVirtualKeyboard()
        onExitToolbarRequested: shell.exitToolbar()
        onEditingStateChanged: function(editing) { shell.editingText = editing }
    }

    // 全屏沉浸浏览下鼠标移到顶部边缘自动提示/呼出顶栏
    MouseArea {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: shell.theme.scale.h(6)
        z: 95
        acceptedButtons: Qt.NoButton
        hoverEnabled: true
        enabled: shell.active && shell.inputMode === "WebBrowse" && !shell.toolbarVisible && !shell.fullScreenActive
        onEntered: {
            shell.toolbarVisible = true
            shell.ensurePointerInViewport()
        }
    }

    // -------------------------------------------------------------------------
    // 2. 网页渲染视口（位于顶栏与底部按键提示栏之间，保证零遮挡精确点击）
    // -------------------------------------------------------------------------
    Item {
        id: webHost
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: toolbar.bottom
        anchors.bottom: keyHints.top
        z: 10
        visible: shell.inputMode !== "StartPage"
                 && !(shell.inputMode === "Overlay" && shell.previousInputMode === "StartPage")
        clip: true

        Repeater {
            id: tabRepeater
            model: shell.browser ? shell.browser.tabs : null

            onItemAdded: Qt.callLater(shell.syncActiveTab)
            onItemRemoved: Qt.callLater(shell.syncActiveTab)
            onCountChanged: Qt.callLater(shell.syncActiveTab)

            delegate: BrowserTabView {
                id: tabView
                anchors.fill: parent
                visible: shell.browser && shell.browser.activeTabId === tabId
                z: visible ? 10 : 0
                theme: shell.theme
                browser: shell.browser
                isActiveTab: shell.browser ? shell.browser.activeTabId === tabId : false
                shellActive: shell.active
                pageVisible: webHost.visible
                inputService: shell.inputService
                focusManager: shell.focusManager
                shellWindow: shell.shellWindow
                webProfile: shell.browser ? shell.browser.profile : null
                memorySaver: shell.browser ? (shell.browser.settings["memorySaver"] !== false) : true

                onExitRequested: shell.goToStartPage()
                onBackUnhandled: shell.goToStartPage()
                onStatusMessage: function(message) { shell.toastRequested(message) }
                onChromeMenuRequested: shell.toggleQuickMenu()
                onExternalProtocolRequested: function(url) { shell.handleExternalProtocol(url) }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 3. 起始页 (BrowserStartPage)
    // -------------------------------------------------------------------------
    BrowserStartPage {
        id: startPage
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: keyHints.top
        z: 50
        visible: shell.inputMode === "StartPage"
                 || (shell.inputMode === "Overlay" && shell.previousInputMode === "StartPage")
        active: shell.active && shell.inputMode === "StartPage"
        theme: shell.theme
        browser: shell.browser
        inputService: shell.inputService
        systemService: shell.systemService

        onNavigateRequested: function(url) { shell.openUrl(url) }
        onOpenTabsRequested: shell.openOverlay("tabs")
        onOpenHistoryRequested: shell.openLibrary("history")
        onOpenBookmarksRequested: shell.openLibrary("bookmarks")
        onOpenDownloadsRequested: shell.openLibrary("downloads")
        onOpenSettingsRequested: shell.openOverlay("settings")
        onOpenMenuRequested: shell.openOverlay("menu")
        onEditingStateChanged: function(editing) { shell.editingText = editing }
    }

    // -------------------------------------------------------------------------
    // 4. 高对比度虚拟鼠标光标（仅 WebBrowse 态可见，不吞任何事件）
    // -------------------------------------------------------------------------
    BrowserVirtualCursor {
        id: virtualCursor
        anchors.fill: parent
        z: 150
        theme: shell.theme
        cursorX: shell.pointerBridge ? shell.pointerBridge.x : shell.width / 2
        cursorY: shell.pointerBridge ? shell.pointerBridge.y : shell.height / 2
        cursorKind: shell._cursorKind
        clicking: shell._cursorClicking
        shown: shell.active
               && shell.inputMode === "WebBrowse"
               && !shell._mouseTakeover
               && (!shell.fullScreenActive || !shell._fsCursorHidden)
    }

    // 全屏无操作 10 秒自动隐藏虚拟光标（仅 fullScreenActive=true 生效）
    Timer {
        id: fsCursorHideTimer
        interval: 10000
        repeat: false
        onTriggered: {
            if (shell.fullScreenActive) {
                shell._fsCursorHidden = true
                console.info("[BROWSER-FS-CURSOR] hidden after 10s idle")
            }
        }
    }

    // 被动监听鼠标/触控板真实位移（>2px 才重置，避免悬停帧刷新不断重置 10s 倒计时）
    HoverHandler {
        id: fsHoverWatcher
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onPointChanged: {
            if (!shell.fullScreenActive)
                return
            const px = fsHoverWatcher.point.position.x
            const py = fsHoverWatcher.point.position.y
            if (shell._lastHoverX < 0
                    || Math.abs(px - shell._lastHoverX) > 2
                    || Math.abs(py - shell._lastHoverY) > 2) {
                shell._lastHoverX = px
                shell._lastHoverY = py
                shell.noteFullscreenActivity()
            }
        }
    }

    // 被动监听鼠标/触控板点击，立即唤醒全屏光标
    TapHandler {
        id: fsTapWatcher
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        grabPermissions: PointerHandler.TakeOverForbidden
        onTapped: {
            if (shell.fullScreenActive)
                shell.noteFullscreenActivity()
        }
    }

    Connections {
        target: shell.pointerBridge
        ignoreUnknownSignals: true
        function onPositionChanged() {
            if (shell.fullScreenActive)
                shell.noteFullscreenActivity()
        }
    }

    function noteFullscreenActivity() {
        if (!shell.fullScreenActive) {
            if (shell._fsCursorHidden)
                shell._fsCursorHidden = false
            return
        }
        if (shell._fsCursorHidden) {
            shell._fsCursorHidden = false
            console.info("[BROWSER-FS-CURSOR] shown on activity")
        }
        fsCursorHideTimer.restart()
    }

    // -------------------------------------------------------------------------
    // 5. 严格模态锁事件屏蔽层（Overlay 态吞掉全部滚轮/点击/悬停/未处理按键）
    // -------------------------------------------------------------------------
    Item {
        id: modalShield
        anchors.fill: parent
        z: 180
        visible: shell.inputMode === "Overlay"

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            onWheel: function(wheel) { wheel.accepted = true }
            onPressed: function(mouse) { mouse.accepted = true }
            onClicked: function(mouse) {
                mouse.accepted = true
                shell.closeOverlay()
            }
        }
    }

    // -------------------------------------------------------------------------
    // 6. 模态覆盖层栈（均置于 modalShield 之上）
    // -------------------------------------------------------------------------
    BrowserOverlayMenu {
        id: overlayMenu
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: keyHints.top
        z: 210
        visible: shell.inputMode === "Overlay" && shell.overlayKind === "menu"
        active: shell.active && shell.inputMode === "Overlay" && shell.overlayKind === "menu"
        theme: shell.theme
        browser: shell.browser
        systemService: shell.systemService
        toolbarVisible: shell.toolbarVisible
        loading: shell.activeLoading

        onActionRequested: function(action) { shell.handleMenuAction(action) }
        onZoomSelected: function(zoomValue) { shell.applyZoomPreset(zoomValue) }
        onCloseRequested: shell.closeOverlay()
    }

    BrowserTabSwitcher {
        id: tabSwitcher
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: keyHints.top
        z: 220
        visible: shell.inputMode === "Overlay" && shell.overlayKind === "tabs"
        active: shell.active && shell.inputMode === "Overlay" && shell.overlayKind === "tabs"
        theme: shell.theme
        palette: browserTheme
        browser: shell.browser

        onCloseRequested: shell.closeOverlay()
        onNewTabRequested: shell.newBlankTab()
        onTabActivated: shell.onTabActivated()
        onReopenRequested: shell.reopenClosedIntoTab()
    }

    BrowserLibraryView {
        id: libraryView
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: keyHints.top
        z: 230
        visible: shell.inputMode === "Overlay" && shell.overlayKind === "library"
        active: shell.active && shell.inputMode === "Overlay" && shell.overlayKind === "library"
        theme: shell.theme
        palette: browserTheme
        browser: shell.browser
        mode: shell.libraryMode

        onCloseRequested: shell.closeOverlay()
        onOpenUrlRequested: function(url) { shell.openUrl(url) }
    }

    BrowserSettingsView {
        id: settingsView
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: keyHints.top
        z: 240
        visible: shell.inputMode === "Overlay" && shell.overlayKind === "settings"
        active: shell.active && shell.inputMode === "Overlay" && shell.overlayKind === "settings"
        theme: shell.theme
        palette: browserTheme
        browser: shell.browser
        systemService: shell.systemService

        onCloseRequested: shell.closeOverlay()
    }

    BrowserFindPanel {
        id: findPanel
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: keyHints.top
        anchors.bottomMargin: shell.theme.scale.h(20)
        width: Math.min(parent.width - shell.theme.scale.w(80), shell.theme.scale.w(920))
        height: shell.theme.scale.h(76)
        z: 250
        theme: shell.theme
        palette: browserTheme
        active: shell.active && shell.inputMode === "Overlay" && shell.overlayKind === "find"
        query: findBuffer.text
        matches: shell.activeTabItem ? shell.activeTabItem.findMatches : 0
        activeMatch: shell.activeTabItem ? shell.activeTabItem.findActive : 0

        onEditRequested: shell.openFindEditor(true)
        onPreviousRequested: shell.findBackward()
        onNextRequested: shell.findForward()
        onCloseRequested: shell.closeFind()
    }

    BrowserZoomPanel {
        id: zoomPanel
        anchors.centerIn: parent
        width: shell.theme.scale.w(600)
        height: shell.theme.scale.h(180)
        z: 260
        theme: shell.theme
        palette: browserTheme
        active: shell.active && shell.inputMode === "Overlay" && shell.overlayKind === "zoom"
        currentZoom: shell.currentZoomValue()

        onZoomOutRequested: shell.browser.zoomOut()
        onZoomResetRequested: shell.applyZoomPreset(1.5)
        onZoomInRequested: shell.browser.zoomIn()
        onCloseRequested: shell.closeOverlay()
    }

    // -------------------------------------------------------------------------
    // 7. 底部唯一防闪烁按键提示栏 (BrowserKeyHints)
    // -------------------------------------------------------------------------
    BrowserKeyHints {
        id: keyHints
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        z: 300
        theme: shell.theme
        inputMode: shell.inputMode
        overlayKind: shell.overlayKind
        deviceType: {
            if (shell.shellWindow && shell.shellWindow.effectiveActionBarDevice) {
                return String(shell.shellWindow.effectiveActionBarDevice)
            }
            if (typeof NativeGamepadManager !== "undefined" && NativeGamepadManager) {
                const d = String(NativeGamepadManager.activeDeviceType || "")
                if (d === "gamepad" || d === "remote" || d === "keyboard_mouse")
                    return d
            }
            return "keyboard_mouse"
        }
        editingText: shell.editingText
        suppressed: shell.fullScreenActive || shell.systemOverlayOpen
    }

    // -------------------------------------------------------------------------
    // 8. 摇杆驱动定时器（严格限定仅 WebBrowse 运行）
    // -------------------------------------------------------------------------
    Timer {
        id: stickDriveTimer
        interval: 16
        repeat: true
        running: shell.active
                 && shell.inputMode === "WebBrowse"
                 && (Math.abs(shell._lstickX) > 0.16 || Math.abs(shell._lstickY) > 0.16
                     || Math.abs(shell._rstickX) > 0.16 || Math.abs(shell._rstickY) > 0.16)
        onTriggered: {
            if (shell.inputMode !== "WebBrowse") {
                shell.resetMotionState()
                return
            }
            // 右摇杆：平滑滚动网页
            if ((Math.abs(shell._rstickX) > 0.16 || Math.abs(shell._rstickY) > 0.16) && shell.activeTabItem) {
                const sdx = shell._rstickX * 26 * (1.0 + Math.abs(shell._rstickX) * 0.7)
                const sdy = shell._rstickY * 26 * (1.0 + Math.abs(shell._rstickY) * 0.7)
                shell.activeTabItem.scrollPageBy(sdx, sdy)
            }
            // 左摇杆：平滑加速度驱动虚拟光标 + 边缘自动滚动
            if ((Math.abs(shell._lstickX) > 0.16 || Math.abs(shell._lstickY) > 0.16) && shell.pointerBridge) {
                shell._mouseTakeover = false
                shell._stickHoldMs = Math.min(750, shell._stickHoldMs + 16)
                const accel = 0.55 + (shell._stickHoldMs / 750.0) * 1.25
                const baseSpeed = shell.browser ? Number(shell.browser.setting("pointerSpeed", 18)) : 18
                const mx = shell._lstickX * baseSpeed * accel * 0.65
                const my = shell._lstickY * baseSpeed * accel * 0.65
                shell.movePointerClamped(shell.pointerBridge.x + mx, shell.pointerBridge.y + my)
                shell.checkEdgeAutoScroll()
                inspectDebounceTimer.restart()
            } else {
                shell._stickHoldMs = 0
            }
        }
    }

    // 方向键连续移动光标（WebBrowse）
    Timer {
        id: dpadCursorTimer
        interval: 60
        repeat: true
        onTriggered: {
            if (shell.inputMode !== "WebBrowse" || shell._dpadCursorDir === "") {
                stop()
                return
            }
            shell.stepCursorForDir(shell._dpadCursorDir)
        }
    }

    // 非 WebBrowse 态下将左摇杆转为离散方向键导航（带防连发节流）
    Timer {
        id: stickNavTimer
        interval: 220
        repeat: true
        onTriggered: {
            if (shell.inputMode === "WebBrowse" || shell._navStickDir === "") {
                stop()
                return
            }
            shell.dispatchDirection(shell._navStickDir)
        }
    }

    // 悬停元素检测防抖
    Timer {
        id: inspectDebounceTimer
        interval: 90
        repeat: false
        onTriggered: {
            if (shell.activeTabItem && shell.inputMode === "WebBrowse" && !shell._mouseTakeover && shell.pointerBridge) {
                shell.activeTabItem.inspectElementAt(
                    shell.pointerBridge.x, shell.pointerBridge.y,
                    function(kind) { shell._cursorKind = kind || "default" })
            }
        }
    }

    Timer {
        id: clickFeedbackTimer
        interval: 110
        repeat: false
        onTriggered: shell._cursorClicking = false
    }

    // 设备切换：切回手柄/遥控器时自动恢复虚拟光标，鼠标移动/点击时临时隐藏
    Connections {
        target: (typeof NativeGamepadManager !== "undefined") ? NativeGamepadManager : null
        ignoreUnknownSignals: true
        function onActiveDeviceChanged() {
            const dev = NativeGamepadManager ? String(NativeGamepadManager.activeDeviceType || "") : ""
            if (dev === "keyboard_mouse" || dev === "keyboardMouse") {
                if (shell.inputMode === "WebBrowse") {
                    shell._mouseTakeover = true
                    shell.routerStateChanged()
                }
                if (shell.fullScreenActive)
                    shell.noteFullscreenActivity()
            } else if (dev === "gamepad" || dev === "remote") {
                if (shell._mouseTakeover) {
                    shell._mouseTakeover = false
                    shell.routerStateChanged()
                    if (shell.inputMode === "WebBrowse")
                        shell.forceActiveFocus()
                }
                if (shell.fullScreenActive)
                    shell.noteFullscreenActivity()
            }
        }
        function onStickMoved(x, y) {
            if (shell.fullScreenActive && (Math.abs(x) > 0.15 || Math.abs(y) > 0.15))
                shell.noteFullscreenActivity()
        }
        function onRightStickMoved(x, y) {
            if (shell.fullScreenActive && (Math.abs(x) > 0.15 || Math.abs(y) > 0.15))
                shell.noteFullscreenActivity()
        }
    }

    // -------------------------------------------------------------------------
    // 9. 下载桥接（保留完整 C++ 下载记录链路）
    // -------------------------------------------------------------------------
    property var activeDownloads: []

    Timer {
        id: downloadTimer
        interval: 500
        repeat: true
        running: false
        onTriggered: shell.pollDownloads()
    }

    Connections {
        target: shell.browser ? shell.browser.profile : null
        ignoreUnknownSignals: true
        function onDownloadRequested(download) { shell.handleDownload(download) }
    }

    Connections {
        target: shell.browser
        ignoreUnknownSignals: true
        function onDownloadCancelRequested(id) { shell.cancelActiveDownload(id) }
        function onTabCommand(tabId, action, argument) {
            if (tabId === -1 && action === "home")
                shell.goToStartPage()
        }
        function onActiveTabChanged() {
            Qt.callLater(shell.syncActiveTab)
            if (shell.inputMode !== "Overlay") {
                if (shell.hasWebContent()) {
                    if (shell.inputMode === "StartPage")
                        shell.setInputMode("WebBrowse", "")
                } else {
                    shell.setInputMode("StartPage", "")
                }
            }
        }
        function onTabCountChanged() {
            Qt.callLater(shell.syncActiveTab)
            if (shell.browser && shell.browser.tabCount === 0)
                shell.setInputMode("StartPage", "")
        }
        function onToastRequested(message) { shell.toastRequested(message) }
        function onSettingsChanged() { shell.reloadKeyBindings() }
        function onUserChanged() { Qt.callLater(shell.applyFocus) }
        function onPrivateModeChanged() {
            if (shell.browser && shell.browser.privateMode)
                shell.setInputMode("StartPage", "")
            else if (shell.hasWebContent())
                shell.setInputMode("WebBrowse", "")
            else
                shell.setInputMode("StartPage", "")
        }
    }

    Connections {
        target: shell.systemService
        ignoreUnknownSignals: true
        function onCurrentUserChanged() {
            if (!shell.systemService || !shell.systemService.currentUser || !shell.browser)
                return
            const u = shell.systemService.currentUser
            shell.browser.setUserProfile(String(u.id || ""), String(u.name || ""))
        }
    }

    // -------------------------------------------------------------------------
    // 10. 生命周期
    // -------------------------------------------------------------------------
    Component.onCompleted: {
        if (shell.pointerBridge)
            shell.pointerBridge.window = shell.shellWindow
        shell.reloadKeyBindings()

        if (shell.systemService && shell.systemService.currentUser && shell.browser) {
            const u = shell.systemService.currentUser
            shell.browser.setUserProfile(String(u.id || ""), String(u.name || ""))
        }

        if (shell.startPrivate && shell.browser && !shell.browser.privateMode) {
            shell.browser.enterPrivateMode()
            shell.browser.openTab("")
            shell.setInputMode("StartPage", "")
        } else if (shell.startUrl !== "") {
            shell.openUrl(shell.startUrl)
        } else if (shell.hasWebContent()) {
            shell.setInputMode("WebBrowse", "")
        } else {
            shell.setInputMode("StartPage", "")
        }

        shell.syncActiveTab()
        Qt.callLater(shell.applyFocus)
        console.info("[BROWSER-READY] user=" + (shell.browser ? shell.browser.userId : "")
                     + " tabs=" + (shell.browser ? shell.browser.tabCount : 0)
                     + " mode=" + shell.inputMode
                     + " zoom=150%"
                     + " private=" + (shell.browser ? shell.browser.privateMode : false))
    }

    onShellWindowChanged: {
        if (shell.pointerBridge)
            shell.pointerBridge.window = shell.shellWindow
    }

    onFullScreenActiveChanged: {
        if (shell.fullScreenActive) {
            shell._toolbarBeforeFs = shell.toolbarVisible
            shell.toolbarVisible = false
            if (shell.inputMode === "Overlay" || shell.inputMode === "Toolbar")
                shell.setInputMode("WebBrowse", "")
            // 进入全屏不立即隐藏光标，记录当前鼠标基准坐标并启动 10 秒无操作倒计时
            shell._lastHoverX = fsHoverWatcher.point.position.x
            shell._lastHoverY = fsHoverWatcher.point.position.y
            shell._fsCursorHidden = false
            fsCursorHideTimer.restart()
            console.info("[BROWSER-FS-CURSOR] entered fullscreen, 10s timer started")
        } else {
            fsCursorHideTimer.stop()
            shell._fsCursorHidden = false
            shell._lastHoverX = -1
            shell._lastHoverY = -1
            shell.toolbarVisible = shell._toolbarBeforeFs
            console.info("[BROWSER-FS-CURSOR] exited fullscreen, cursor restored")
        }
        shell.routerStateChanged()
    }

    onActiveChanged: {
        if (shell.active) {
            shell.reloadKeyBindings()
            Qt.callLater(shell.applyFocus)
        } else {
            shell.resetMotionState()
            shell.pauseAllPlayback()
            if (shell.inputMode === "Overlay")
                shell.setInputMode(shell.previousInputMode, "")
            if (shell.browser)
                shell.browser.saveSessionNow()
            console.info("[BROWSER-INACTIVE] playback paused, session saved")
        }
    }

    // -------------------------------------------------------------------------
    // 11. 光标几何与点击注入
    // -------------------------------------------------------------------------
    function ensurePointerInViewport() {
        if (!shell.pointerBridge || shell.width <= 100 || shell.height <= 100)
            return
        const minY = toolbar.shown ? toolbar.barHeight + 4 : 4
        const maxY = Math.max(minY + 10, shell.height - keyHints.height - 4)
        const minX = 4
        const maxX = Math.max(minX + 10, shell.width - 4)
        let nx = shell.pointerBridge.x
        let ny = shell.pointerBridge.y
        if (!shell._pointerInitialized) {
            nx = Math.round(shell.width / 2)
            ny = Math.round((minY + maxY) / 2)
            shell._pointerInitialized = true
        } else {
            nx = Math.max(minX, Math.min(maxX, nx))
            ny = Math.max(minY, Math.min(maxY, ny))
        }
        shell.pointerBridge.moveTo(nx, ny)
    }

    onWidthChanged: {
        if (!shell._pointerInitialized && shell.inputMode === "WebBrowse")
            Qt.callLater(shell.ensurePointerInViewport)
    }
    onHeightChanged: {
        if (!shell._pointerInitialized && shell.inputMode === "WebBrowse")
            Qt.callLater(shell.ensurePointerInViewport)
    }

    function movePointerClamped(x, y) {
        if (!shell.pointerBridge)
            return
        shell._pointerInitialized = true
        const minY = toolbar.shown ? toolbar.barHeight + 2 : 2
        const maxY = Math.max(minY + 10, shell.height - keyHints.height - 2)
        const cx = Math.max(2, Math.min(Math.max(12, shell.width - 2), x))
        const cy = Math.max(minY, Math.min(maxY, y))
        shell.pointerBridge.moveTo(cx, cy)
    }

    function stepCursorForDir(dir) {
        if (shell.inputMode !== "WebBrowse" || !shell.pointerBridge)
            return
        shell._mouseTakeover = false
        const step = shell.browser ? Number(shell.browser.setting("pointerSpeed", 22)) : 22
        let dx = 0
        let dy = 0
        if (dir === "left") dx = -step
        else if (dir === "right") dx = step
        else if (dir === "up") dy = -step
        else if (dir === "down") dy = step
        shell.movePointerClamped(shell.pointerBridge.x + dx, shell.pointerBridge.y + dy)
        shell.checkEdgeAutoScroll()
        inspectDebounceTimer.restart()
    }

    function checkEdgeAutoScroll() {
        if (shell.inputMode !== "WebBrowse" || !shell.activeTabItem || !shell.pointerBridge)
            return
        const margin = shell.theme.scale.w(60)
        const topEdge = toolbar.shown ? toolbar.barHeight : 0
        const bottomEdge = shell.height - keyHints.height
        const px = shell.pointerBridge.x
        const py = shell.pointerBridge.y
        let sdx = 0
        let sdy = 0
        if (px < margin) sdx = -Math.round(18 * (1.0 - Math.max(0, px) / margin))
        else if (px > shell.width - margin) sdx = Math.round(18 * (1.0 - Math.max(0, shell.width - px) / margin))
        if (py < topEdge + margin) sdy = -Math.round(18 * (1.0 - Math.max(0, py - topEdge) / margin))
        else if (py > bottomEdge - margin) sdy = Math.round(18 * (1.0 - Math.max(0, bottomEdge - py) / margin))
        if (sdx !== 0 || sdy !== 0)
            shell.activeTabItem.scrollPageBy(sdx, sdy)
    }

    // 单一左键按下+抬起点击（彻底去除旧的双重 clickAt 问题）
    function performPointerClick() {
        if (shell.inputMode !== "WebBrowse" || !shell.pointerBridge)
            return
        shell._mouseTakeover = false
        shell._cursorClicking = true
        clickFeedbackTimer.restart()

        const px = shell.pointerBridge.x
        const py = shell.pointerBridge.y

        if (shell.pointerBridge.window) {
            shell.pointerBridge.click()
            // 仅做只读元素检测：若点中的是网页输入框则协助唤醒虚拟键盘（绝不二次点击！）
            if (shell.activeTabItem) {
                shell.activeTabItem.inspectElementAt(px, py, function(kind) {
                    shell._cursorKind = kind || "default"
                    if (kind === "input" && shell.inputService && shell.inputMode === "WebBrowse") {
                        webInputBuffer.text = ""
                        webInputBuffer.cursorPosition = 0
                        shell.inputService.requestInput(webInputBuffer, {
                            title: "网页输入",
                            hint: "输入文字后确认写入页面输入框",
                            tone: shell.theme.isDarkMode ? "dark" : "light",
                            showKeyboard: true,
                            logValue: false,
                            accepted: function() {
                                if (shell.activeTabItem)
                                    shell.activeTabItem.setFocusedInputValue(webInputBuffer.text)
                            }
                        })
                    }
                })
            }
            return
        }

        // 无窗口预览回退路径
        if (shell.activeTabItem) {
            shell.activeTabItem.clickAt(px, py, function(res) {
                if (res && res.input === true && shell.inputService) {
                    webInputBuffer.text = String(res.value || "")
                    webInputBuffer.cursorPosition = webInputBuffer.text.length
                    shell.inputService.requestInput(webInputBuffer, {
                        title: "网页输入",
                        hint: String(res.placeholder || "输入文字"),
                        tone: shell.theme.isDarkMode ? "dark" : "light",
                        showKeyboard: true,
                        logValue: false,
                        accepted: function() {
                            if (shell.activeTabItem)
                                shell.activeTabItem.setFocusedInputValue(webInputBuffer.text)
                        }
                    })
                }
            })
        }
    }

    // -------------------------------------------------------------------------
    // 12. 导航、标签、菜单、缩放动作
    // -------------------------------------------------------------------------
    function currentZoomValue() {
        if (!shell.browser) return 1.5
        const info = shell.browser.activeTabInfo
        if (info && info.zoom !== undefined) return Number(info.zoom)
        const s = shell.browser.settings || ({})
        return s["defaultZoom"] !== undefined ? Number(s["defaultZoom"]) : 1.5
    }

    function applyZoomPreset(value) {
        if (!shell.browser) return
        const z = Math.max(0.5, Math.min(3.0, Number(value) || 1.5))
        shell.browser.setSetting("defaultZoom", z)
        if (shell.browser.activeTabId >= 0)
            shell.browser.setZoom(shell.browser.activeTabId, z)
        if (shell.activeTabItem)
            shell.activeTabItem.setZoomFactor(z)
        shell.toastRequested("缩放 " + Math.round(z * 100) + "%")
        console.info("[BROWSER-ZOOM] preset=" + z)
    }

    function openUrl(rawUrl) {
        if (!shell.browser) return
        const raw = String(rawUrl || "").trim()
        if (raw === "" || raw === "about:blank") {
            shell.goToStartPage()
            return
        }
        const target = shell.browser.resolveInput(raw)
        if (target === "" || target === "about:blank") {
            shell.goToStartPage()
            return
        }
        const tabId = shell.browser.activeTabId
        if (tabId < 0)
            shell.browser.openTab(target)
        else
            shell.browser.loadUrl(tabId, target)

        shell.setInputMode("WebBrowse", "")
        console.info("[BROWSER-NAV] tab=" + shell.browser.activeTabId + " url=" + target)
    }

    function goToStartPage() {
        shell.setInputMode("StartPage", "")
        console.info("[BROWSER-HOME] mode=StartPage")
    }

    function newBlankTab() {
        if (!shell.browser) return
        shell.browser.openTab("")
        shell.setInputMode("StartPage", "")
        console.info("[BROWSER-TAB] new blank tab")
    }

    function closeActiveTab() {
        if (!shell.browser) return
        shell.browser.closeActiveTab()
        if (shell.browser.tabCount === 0 || !shell.hasWebContent())
            shell.setInputMode("StartPage", "")
        else
            shell.setInputMode("WebBrowse", "")
    }

    function onTabActivated() {
        if (shell.hasWebContent())
            shell.setInputMode("WebBrowse", "")
        else
            shell.setInputMode("StartPage", "")
    }

    function reopenClosedIntoTab() {
        if (!shell.browser) return
        shell.browser.reopenClosedTab()
        shell.onTabActivated()
    }

    function captureActivePreview() {
        if (shell.activeTabItem)
            shell.activeTabItem.capturePreview()
    }

    function switchTab(delta) {
        if (!shell.browser || shell.inputMode === "Overlay")
            return
        shell.captureActivePreview()
        if (delta > 0) shell.browser.nextTab()
        else shell.browser.previousTab()
    }

    function openOverlay(kind) {
        if (kind === "tabs")
            shell.captureActivePreview()
        shell.setInputMode("Overlay", kind)
    }

    function openLibrary(mode) {
        shell.libraryMode = mode
        shell.openOverlay("library")
    }

    function closeOverlay() {
        if (shell.inputMode !== "Overlay")
            return
        if (shell.overlayKind === "find")
            shell.stopFind()
        const target = (shell.previousInputMode === "Overlay") ? "StartPage" : shell.previousInputMode
        // 若进入菜单前是 WebBrowse，但标签已清空，安全退回 StartPage
        const safeTarget = (target === "WebBrowse" && !shell.hasWebContent()) ? "StartPage" : target
        shell.setInputMode(safeTarget, "")
        console.info("[BROWSER-OVERLAY] closed -> restore=" + safeTarget)
    }

    function toggleQuickMenu() {
        if (shell.inputMode === "Overlay") {
            shell.closeOverlay()
        } else {
            shell.openOverlay("menu")
        }
    }

    function exitToolbar() {
        if (shell.hasWebContent())
            shell.setInputMode("WebBrowse", "")
        else
            shell.setInputMode("StartPage", "")
    }

    function toggleToolbarVisibility() {
        shell.toolbarVisible = !shell.toolbarVisible
        if (!shell.toolbarVisible && shell.inputMode === "Toolbar")
            shell.exitToolbar()
        Qt.callLater(shell.ensurePointerInViewport)
        shell.toastRequested(shell.toolbarVisible ? "已显示顶栏" : "已隐藏顶栏（全屏浏览）")
    }

    // X 键：一键聚焦地址栏并进入输入态
    function focusAddressForInput() {
        if (shell.inputMode === "StartPage") {
            startPage.focusSearchForInput(false)
            return
        }
        shell.toolbarVisible = true
        shell.setInputMode("Toolbar", "")
        Qt.callLater(function() {
            if (shell.inputMode === "Toolbar")
                toolbar.focusAddressForInput(false)
        })
    }

    function openAddressVirtualKeyboard() {
        if (!shell.inputService)
            return
        addressImeBuffer.text = shell.browser ? String(shell.browser.activeUrl || "") : ""
        if (addressImeBuffer.text === "about:blank")
            addressImeBuffer.text = ""
        addressImeBuffer.cursorPosition = addressImeBuffer.text.length
        shell.inputService.requestInput(addressImeBuffer, {
            title: "搜索或输入网址",
            hint: "输入网址或搜索词",
            tone: shell.theme.isDarkMode ? "dark" : "light",
            showKeyboard: true,
            logValue: false,
            accepted: function() {
                const val = String(addressImeBuffer.text).trim()
                if (val !== "")
                    Qt.callLater(function() { shell.openUrl(val) })
                else
                    toolbar.exitAddressEdit()
            },
            canceled: function() {
                toolbar.exitAddressEdit()
            }
        })
    }

    function handleToolbarAction(action) {
        if (!shell.browser) return
        if (action === "back") {
            if (shell.activeTabItem && shell.activeTabItem.canGoBack)
                shell.activeTabItem.goBack()
            else
                shell.goToStartPage()
        } else if (action === "forward") {
            if (shell.activeTabItem && shell.activeTabItem.canGoForward)
                shell.activeTabItem.goForward()
        } else if (action === "reload") {
            shell.browser.reload(shell.browser.activeTabId)
        } else if (action === "stop") {
            shell.browser.stop(shell.browser.activeTabId)
        } else if (action === "bookmark") {
            const added = shell.browser.toggleActiveBookmark()
            shell.toastRequested(added ? "已加入收藏" : "已取消收藏")
        } else if (action === "tabs") {
            shell.openOverlay("tabs")
        } else if (action === "menu") {
            shell.openOverlay("menu")
        }
    }

    function handleMenuAction(action) {
        if (!shell.browser) return
        if (action === "reload") {
            shell.browser.reload(shell.browser.activeTabId)
            shell.closeOverlay()
        } else if (action === "stop") {
            shell.browser.stop(shell.browser.activeTabId)
            shell.closeOverlay()
        } else if (action === "forward") {
            if (shell.activeTabItem && shell.activeTabItem.canGoForward)
                shell.activeTabItem.goForward()
            shell.closeOverlay()
        } else if (action === "bookmark") {
            const added = shell.browser.toggleActiveBookmark()
            shell.toastRequested(added ? "已加入收藏" : "已取消收藏")
            shell.closeOverlay()
        } else if (action === "newTab") {
            shell.newBlankTab()
        } else if (action === "closeTab") {
            shell.closeActiveTab()
        } else if (action === "home") {
            shell.goToStartPage()
        } else if (action === "toggleToolbar") {
            shell.closeOverlay()
            shell.toggleToolbarVisibility()
        } else if (action === "tabs") {
            shell.openOverlay("tabs")
        } else if (action === "history") {
            shell.openLibrary("history")
        } else if (action === "bookmarks") {
            shell.openLibrary("bookmarks")
        } else if (action === "downloads") {
            shell.openLibrary("downloads")
        } else if (action === "find") {
            shell.openFind()
        } else if (action === "desktop") {
            shell.browser.toggleDesktopUserAgent()
            shell.browser.reload(shell.browser.activeTabId)
            shell.closeOverlay()
        } else if (action === "private") {
            shell.togglePrivate()
        } else if (action === "settings") {
            shell.openOverlay("settings")
        } else if (action === "exit") {
            shell.exitBrowser()
        }
    }

    function togglePrivate() {
        if (!shell.browser) return
        if (shell.browser.privateMode) {
            shell.browser.exitPrivateMode()
            shell.toastRequested("已退出隐私浏览")
        } else {
            shell.browser.enterPrivateMode()
            shell.browser.openTab("")
            shell.toastRequested("已开启隐私浏览")
        }
        shell.setInputMode(shell.hasWebContent() ? "WebBrowse" : "StartPage", "")
    }

    function openFind() {
        if (!shell.activeTabItem) {
            shell.toastRequested("当前没有可查找的网页")
            return
        }
        findBuffer.text = ""
        shell.openOverlay("find")
    }

    function openFindEditor(showKeyboard) {
        if (!shell.inputService) return
        findBuffer.text = ""
        findBuffer.cursorPosition = 0
        shell.inputService.requestInput(findBuffer, {
            title: "页内查找",
            hint: "输入要查找的文字",
            tone: shell.theme.isDarkMode ? "dark" : "light",
            showKeyboard: showKeyboard === true,
            logValue: false,
            accepted: function() { shell.applyFind(findBuffer.text) }
        })
    }

    function applyFind(text) {
        if (!shell.activeTabItem) return
        const v = String(text || "")
        if (v === "") shell.activeTabItem.stopFinding()
        else shell.activeTabItem.findText(v, false)
    }

    function findForward() {
        if (String(findBuffer.text || "") === "") { shell.openFindEditor(true); return }
        shell.activeTabItem.findText(findBuffer.text, false)
    }

    function findBackward() {
        if (String(findBuffer.text || "") === "") { shell.openFindEditor(true); return }
        shell.activeTabItem.findText(findBuffer.text, true)
    }

    function stopFind() {
        if (shell.activeTabItem) shell.activeTabItem.stopFinding()
    }

    function closeFind() {
        shell.stopFind()
        shell.closeOverlay()
    }

    function exitBrowser() {
        if (shell._exiting)
            return
        shell._exiting = true
        shell.active = false
        shell.resetMotionState()
        downloadTimer.stop()
        shell.stopAllPlayback()
        if (shell.browser)
            shell.browser.saveSessionNow()
        console.info("[BROWSER-EXIT] requested")
        Qt.callLater(function() { shell.exitRequested() })
    }

    function syncActiveTab() {
        if (!shell.browser) return
        let found = null
        for (let i = 0; i < tabRepeater.count; ++i) {
            const item = tabRepeater.itemAt(i)
            if (item && item.tabId === shell.browser.activeTabId) {
                found = item
                break
            }
        }
        if (shell.activeTabItem !== found) {
            shell.activeTabItem = found
            console.info("[BROWSER-TAB] active renderer=" + (found ? found.tabId : -1))
            shell.routerStateChanged()
        }
    }

    // -------------------------------------------------------------------------
    // 13. B / Esc 返回唯一优先级裁决（防抖、无死锁、绝不连带后退网页）
    // -------------------------------------------------------------------------
    function handleBack() {
        if (!shell.active || shell._exiting)
            return true
        const now = Date.now()
        if (now - shell._lastBackMs < shell._backCooldownMs)
            return true
        shell._lastBackMs = now

        // 1) 虚拟键盘 / 系统输入面板优先关闭
        if (shell.inputService && shell.inputService.isOpen()) {
            shell.inputService.close(false)
            return true
        }
        // 2) 模态弹层：仅关闭弹层并恢复进入前模式，严禁触发网页后退
        if (shell.inputMode === "Overlay") {
            if (shell.overlayKind === "settings" && settingsView.cancelCapture())
                return true
            shell.closeOverlay()
            return true
        }
        // 3) 退出顶栏地址栏编辑 / 起始页搜索框编辑
        if (toolbar.addressEditing) {
            toolbar.exitAddressEdit()
            return true
        }
        if (startPage.editingSearch) {
            startPage.exitSearchEdit()
            return true
        }
        if (startPage.addModalOpen) {
            startPage.closeAddModal()
            return true
        }
        // 4) 顶栏模式：退回 WebBrowse（或 StartPage），不触发网页后退
        if (shell.inputMode === "Toolbar") {
            shell.exitToolbar()
            return true
        }
        // 5) 网页全屏：先退出全屏
        if (shell.fullScreenActive && shell.activeTabItem) {
            shell.activeTabItem.exitFullScreen()
            return true
        }
        // 6) 网页浏览态：有历史则直接后退，否则回到起始页
        if (shell.inputMode === "WebBrowse") {
            if (shell.activeTabItem && shell.activeTabItem.canGoBack) {
                shell.activeTabItem.goBack()
            } else {
                shell.goToStartPage()
            }
            return true
        }
        // 7) 起始页：退出浏览器回到桌面
        shell.exitBrowser()
        return true
    }

    // -------------------------------------------------------------------------
    // 14. 统一方向 / 确认分派（手柄 + 键盘共享）
    // -------------------------------------------------------------------------
    function dispatchDirection(dir) {
        if (shell.inputMode === "Overlay") {
            if (shell.overlayKind === "menu") overlayMenu.moveFocus(dir)
            else if (shell.overlayKind === "tabs") tabSwitcher.moveFocus(dir)
            else if (shell.overlayKind === "library") libraryView.moveFocus(dir)
            else if (shell.overlayKind === "settings") settingsView.moveFocus(dir)
            else if (shell.overlayKind === "find") findPanel.moveFocus(dir)
            else if (shell.overlayKind === "zoom") zoomPanel.moveFocus(dir)
            return
        }
        if (shell.inputMode === "Toolbar") {
            toolbar.moveFocus(dir)
            return
        }
        if (shell.inputMode === "StartPage") {
            startPage.moveFocus(dir)
            return
        }
        // WebBrowse
        shell.stepCursorForDir(dir)
    }

    function dispatchConfirm() {
        if (shell.inputMode === "Overlay") {
            if (shell.overlayKind === "menu") overlayMenu.activate()
            else if (shell.overlayKind === "tabs") tabSwitcher.activate()
            else if (shell.overlayKind === "library") libraryView.activate()
            else if (shell.overlayKind === "settings") settingsView.activate()
            else if (shell.overlayKind === "find") findPanel.activate()
            else if (shell.overlayKind === "zoom") zoomPanel.activate()
            return
        }
        if (shell.inputMode === "Toolbar") {
            toolbar.activateFocused()
            return
        }
        if (shell.inputMode === "StartPage") {
            startPage.activate()
            return
        }
        // WebBrowse
        shell.performPointerClick()
    }

    // -------------------------------------------------------------------------
    // 15. 键盘事件处理
    // -------------------------------------------------------------------------
    Keys.onPressed: function(event) {
        if (shell.fullScreenActive)
            shell.noteFullscreenActivity()
        if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
            event.accepted = true
            if (!event.isAutoRepeat)
                shell.handleBack()
            return
        }
        if (event.key === Qt.Key_Menu || event.key === Qt.Key_F6 || event.key === Qt.Key_F10) {
            event.accepted = true
            shell.toggleQuickMenu()
            return
        }
        if (shell.inputMode === "WebBrowse") {
            if (event.key === Qt.Key_Left || event.key === Qt.Key_Right
                    || event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
                event.accepted = true
                const dir = event.key === Qt.Key_Left ? "left"
                          : (event.key === Qt.Key_Right ? "right"
                          : (event.key === Qt.Key_Up ? "up" : "down"))
                shell.stepCursorForDir(dir)
                return
            }
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Select) {
                event.accepted = true
                shell.performPointerClick()
                return
            }
        }
        // Overlay 兜底拦截未处理方向键，确保绝不漏给底层 WebView
        if (shell.inputMode === "Overlay") {
            if (event.key === Qt.Key_Left || event.key === Qt.Key_Right
                    || event.key === Qt.Key_Up || event.key === Qt.Key_Down
                    || event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown
                    || event.key === Qt.Key_Home || event.key === Qt.Key_End) {
                event.accepted = true
            }
        }
    }

    function keyToChord(key, modifiers) {
        const parts = []
        if (modifiers & Qt.ControlModifier) parts.push("Ctrl")
        if (modifiers & Qt.AltModifier) parts.push("Alt")
        if (modifiers & Qt.ShiftModifier) parts.push("Shift")
        if (modifiers & Qt.MetaModifier) parts.push("Meta")

        let name = ""
        if (key >= Qt.Key_A && key <= Qt.Key_Z) name = String.fromCharCode(key)
        else if (key >= Qt.Key_0 && key <= Qt.Key_9) name = String.fromCharCode(key)
        else if (key >= Qt.Key_F1 && key <= Qt.Key_F35) name = "F" + (key - Qt.Key_F1 + 1)
        else if (key === Qt.Key_Tab) name = "Tab"
        else if (key === Qt.Key_PageUp) name = "PageUp"
        else if (key === Qt.Key_PageDown) name = "PageDown"
        else if (key === Qt.Key_Left) name = "Left"
        else if (key === Qt.Key_Right) name = "Right"
        if (name === "") return ""
        parts.push(name)
        return parts.join("+")
    }

    function handleBrowserKey(key, modifiers, autoRepeat) {
        if (!shell.active)
            return false
        if (shell.fullScreenActive)
            shell.noteFullscreenActivity()
        if (shell.inputService && shell.inputService.isOpen())
            return false
        if (shell.inputMode === "Overlay" && shell.overlayKind === "settings" && settingsView.capturing !== "")
            return false

        if (key === Qt.Key_Escape || key === Qt.Key_Back) {
            if (!autoRepeat)
                shell.handleBack()
            return true
        }
        if (key === Qt.Key_Menu || key === Qt.Key_F6 || key === Qt.Key_F10) {
            if (!autoRepeat)
                shell.toggleQuickMenu()
            return true
        }
        if (key === Qt.Key_F11) {
            if (!autoRepeat)
                shell.toggleToolbarVisibility()
            return true
        }
        if (key === Qt.Key_F5) {
            if (!autoRepeat && shell.browser)
                shell.browser.reload(shell.browser.activeTabId)
            return true
        }

        const chord = shell.keyToChord(key, modifiers)
        if (chord === "" || autoRepeat)
            return false

        if (chord === shell.keyAddress) { shell.focusAddressForInput(); return true }
        if (chord === shell.keyNewTab) { shell.newBlankTab(); return true }
        if (chord === shell.keyCloseTab) { shell.closeActiveTab(); return true }
        if (chord === shell.keyReopenTab) { shell.reopenClosedIntoTab(); return true }
        if (chord === shell.keyHistory) { shell.openLibrary("history"); return true }
        if (chord === shell.keyBookmarks) { shell.openLibrary("bookmarks"); return true }
        if (chord === shell.keyDownloads) { shell.openLibrary("downloads"); return true }
        if (chord === shell.keyFind) { shell.openFind(); return true }
        if (chord === shell.keyReload) { if (shell.browser) shell.browser.reload(shell.browser.activeTabId); return true }
        if (chord === shell.keyTabs) { shell.openOverlay("tabs"); return true }
        if (chord === "Ctrl+PageDown") { shell.switchTab(1); return true }
        if (chord === "Ctrl+PageUp") { shell.switchTab(-1); return true }
        if (chord === "Alt+Left" && shell.activeTabItem && shell.activeTabItem.canGoBack) {
            shell.activeTabItem.goBack(); return true
        }
        if (chord === "Alt+Right" && shell.activeTabItem && shell.activeTabItem.canGoForward) {
            shell.activeTabItem.goForward(); return true
        }
        return false
    }

    // -------------------------------------------------------------------------
    // 16. 手柄按键 & 摇杆处理（严格遵守 4 模式状态机）
    // -------------------------------------------------------------------------
    function handleGamepadAction(rawAction, pressed) {
        if (!shell.active)
            return
        if (shell.fullScreenActive)
            shell.noteFullscreenActivity()
        const raw = String(rawAction || "").toUpperCase()

        // 按键捕获优先
        if (pressed && shell.inputMode === "Overlay" && shell.overlayKind === "settings"
                && settingsView.capturing === "gamepad") {
            if (settingsView.captureGamepad(raw))
                shell.toastRequested("已绑定 " + raw)
            return
        }

        if (!pressed) {
            if (raw === "UP" || raw === "DOWN" || raw === "LEFT" || raw === "RIGHT") {
                shell._dpadCursorDir = ""
                dpadCursorTimer.stop()
            }
            return
        }

        // B 键：防抖优先级链（任何模式下都安全）
        if (raw === "B" || raw === "BACK") {
            shell.handleBack()
            return
        }

        // Y / START / MENU：切换精简快捷菜单
        if (raw === "Y" || raw === "START" || raw === "MENU") {
            shell.toggleQuickMenu()
            return
        }

        // 方向键：按 inputMode 分派
        if (raw === "UP" || raw === "DOWN" || raw === "LEFT" || raw === "RIGHT") {
            const dir = raw.toLowerCase()
            if (shell.inputMode === "WebBrowse") {
                shell._dpadCursorDir = dir
                shell.stepCursorForDir(dir)
                dpadCursorTimer.restart()
            } else {
                shell.dispatchDirection(dir)
            }
            return
        }

        // A / OK：按 inputMode 分派
        if (raw === "A" || raw === "OK") {
            shell.dispatchConfirm()
            return
        }

        // X 键：弹层内作为次要动作（关闭标签/删除），其他模式一键聚焦地址栏进入输入态
        if (raw === "X") {
            if (shell.inputMode === "Overlay") {
                if (shell.overlayKind === "tabs") tabSwitcher.closeCurrent()
                else if (shell.overlayKind === "library") libraryView.removeCurrent()
                return
            }
            shell.focusAddressForInput()
            return
        }

        // VIEW 键：快速聚焦地址栏
        if (raw === "VIEW") {
            if (shell.inputMode !== "Overlay")
                shell.focusAddressForInput()
            return
        }

        // LB / RB：快速切换标签页（Overlay 态严禁穿透）
        if (raw === "L1" || raw === "LB") {
            shell.switchTab(-1)
            return
        }
        if (raw === "R1" || raw === "RB") {
            shell.switchTab(1)
            return
        }
    }

    function handleStick(x, y) {
        if (!shell.active)
            return
        if (shell.fullScreenActive && (Math.abs(x) > 0.16 || Math.abs(y) > 0.16))
            shell.noteFullscreenActivity()

        if (shell.inputMode === "WebBrowse") {
            shell._lstickX = Math.abs(x) > 0.16 ? x : 0
            shell._lstickY = Math.abs(y) > 0.16 ? y : 0
            if (shell._lstickX !== 0 || shell._lstickY !== 0)
                shell._mouseTakeover = false
            return
        }

        // 非 WebBrowse 态：左摇杆仅转为离散方向键导航当前焦点层，绝不驱动光标或网页！
        shell._lstickX = 0
        shell._lstickY = 0
        const ax = Math.abs(x)
        const ay = Math.abs(y)
        if (ax < 0.45 && ay < 0.45) {
            shell._navStickDir = ""
            stickNavTimer.stop()
            return
        }
        const nextDir = (ax > ay) ? (x > 0 ? "right" : "left") : (y > 0 ? "down" : "up")
        if (nextDir !== shell._navStickDir) {
            shell._navStickDir = nextDir
            shell.dispatchDirection(nextDir)
            stickNavTimer.restart()
        }
    }

    // 右摇杆：仅 WebBrowse 态生效，其余状态严格禁用（杜绝菜单打开时网页跟着滚动）
    function handleRightStick(x, y) {
        if (!shell.active || shell.inputMode !== "WebBrowse") {
            shell._rstickX = 0
            shell._rstickY = 0
            return
        }
        shell._rstickX = Math.abs(x) > 0.16 ? x : 0
        shell._rstickY = Math.abs(y) > 0.16 ? y : 0
        if (shell.fullScreenActive && (shell._rstickX !== 0 || shell._rstickY !== 0))
            shell.noteFullscreenActivity()
    }

    // 兼容旧调用
    function handleEscape() { return shell.handleBack() }
    function handleChromeMenuKey() { shell.toggleQuickMenu() }

    function reloadKeyBindings() {
        if (!shell.browser) return
        const s = shell.browser.settings || ({})
        shell.keyAddress = s["keyboard.address"] || "Ctrl+L"
        shell.keyNewTab = s["keyboard.newTab"] || "Ctrl+T"
        shell.keyCloseTab = s["keyboard.closeTab"] || "Ctrl+W"
        shell.keyReopenTab = s["keyboard.reopenTab"] || "Ctrl+Shift+T"
        shell.keyHistory = s["keyboard.history"] || "Ctrl+H"
        shell.keyBookmarks = s["keyboard.bookmarks"] || "Ctrl+Shift+B"
        shell.keyDownloads = s["keyboard.downloads"] || "Ctrl+J"
        shell.keyFind = s["keyboard.find"] || "Ctrl+F"
        shell.keyReload = s["keyboard.reload"] || "Ctrl+R"
        shell.keyTabs = s["keyboard.tabs"] || "Ctrl+Tab"
    }

    // -------------------------------------------------------------------------
    // 17. 焦点快照 / 外部协议 / 下载 / 媒体控制
    // -------------------------------------------------------------------------
    function focusDefaultFocus() { shell.applyFocus() }

    function captureFocusContext() {
        return {
            inputMode: shell.inputMode,
            previousInputMode: shell.previousInputMode,
            toolbarVisible: shell.toolbarVisible,
            tabId: shell.browser ? shell.browser.activeTabId : -1
        }
    }

    function restoreFocusContext(context) {
        if (!context) {
            Qt.callLater(shell.applyFocus)
            return
        }
        if (shell.inputMode === "Overlay" && shell.overlayKind === "find") {
            Qt.callLater(function() { findPanel.focusDefault() })
            return
        }
        shell.toolbarVisible = context.toolbarVisible !== false
        const target = context.inputMode === "StartPage" ? "StartPage"
                     : (shell.hasWebContent() ? "WebBrowse" : "StartPage")
        shell.setInputMode(target, "")
    }

    function handleDownload(download) {
        if (!download || !shell.browser) return
        const name = String(download.suggestedFileName || "aetheris-download.bin")
        const targetPath = shell.browser.downloadFilePath(name)
        download.downloadDirectory = shell.browser.downloadDirectory
        download.downloadFileName = name
        download.accept()
        const id = shell.browser.beginDownload(name, String(download.url),
                                               targetPath, Number(download.totalBytes || 0))
        const list = shell.activeDownloads.slice()
        list.push({ id: id, download: download })
        shell.activeDownloads = list
        downloadTimer.running = true
        console.info("[BROWSER-DOWNLOAD] accepted " + name)
    }

    function cancelActiveDownload(id) {
        for (let i = 0; i < shell.activeDownloads.length; ++i) {
            const entry = shell.activeDownloads[i]
            if (entry.id === id && entry.download) {
                entry.download.cancel()
                return
            }
        }
    }

    function downloadStateName(state) {
        if (state === 2) return "completed"
        if (state === 3) return "cancelled"
        if (state === 4) return "interrupted"
        if (state === 1) return "progress"
        return "requested"
    }

    function pollDownloads() {
        const remaining = []
        for (let i = 0; i < shell.activeDownloads.length; ++i) {
            const entry = shell.activeDownloads[i]
            const dl = entry.download
            if (!dl) continue
            shell.browser.updateDownloadProgress(entry.id, Number(dl.receivedBytes || 0), Number(dl.totalBytes || 0))
            const st = Number(dl.state)
            if (st >= 2 || dl.isFinished === true) {
                const stateName = shell.downloadStateName(st)
                const reason = (stateName === "interrupted" || stateName === "cancelled")
                               ? String(dl.interruptReasonString || "") : ""
                shell.browser.finishDownload(entry.id, stateName, reason)
            } else {
                remaining.push(entry)
            }
        }
        shell.activeDownloads = remaining
        downloadTimer.running = remaining.length > 0
    }

    function handleExternalProtocol(url) {
        const value = String(url || "")
        if (value === "") return
        if (value.indexOf("loran://") === 0) {
            if (shell.shellWindow && shell.shellWindow.shellInterface)
                shell.shellWindow.shellInterface.dispatchUri(value)
            else
                shell.toastRequested("无法分发系统链接：" + value)
            return
        }
        Qt.openUrlExternally(value)
    }

    function pauseAllPlayback() {
        if (shell.mediaOrchestrator)
            shell.mediaOrchestrator.pause("browser.web")
        for (let i = 0; i < tabRepeater.count; ++i) {
            const item = tabRepeater.itemAt(i)
            if (item) item.pausePlayback()
        }
    }

    function stopAllPlayback() {
        if (shell.mediaOrchestrator)
            shell.mediaOrchestrator.stop("browser.web")
        for (let i = 0; i < tabRepeater.count; ++i) {
            const item = tabRepeater.itemAt(i)
            if (item) item.stopPlayback()
        }
    }
}
