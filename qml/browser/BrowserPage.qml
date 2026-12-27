import QtQuick
import "../theme"

// =============================================================================
// Aetheris Browser - Shell 集成入口适配层 (BrowserPage)
// =============================================================================
// 保留与 Main.qml / FocusManager / WebInputRouter 兼容的公共接口，
// 所有 UI、唯一输入焦点状态机 (inputMode) 与输入桥接逻辑均收敛于 BrowserShell.qml。
// =============================================================================

FocusScope {
    id: page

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

    // 只读代理属性（供 Main.qml / WebInputRouter / FocusManager）
    readonly property string inputMode: shell.inputMode
    readonly property string surface: shell.surface
    readonly property string overlay: shell.overlay
    readonly property bool chromeVisible: shell.chromeVisible
    readonly property bool pointerMode: shell.pointerMode
    readonly property var activeTabItem: shell.activeTabItem
    readonly property var activeTabInputController: shell.activeTabInputController
    readonly property var activeTabFocusItem: shell.activeTabFocusItem
    readonly property bool fullScreenActive: shell.fullScreenActive
    readonly property bool webFocusActive: shell.webFocusActive
    readonly property var actionBarActions: shell.actionBarActions

    BrowserShell {
        id: shell
        anchors.fill: parent
        theme: page.theme
        browser: page.browser
        inputService: page.inputService
        focusManager: page.focusManager
        shellWindow: page.shellWindow
        systemService: page.systemService
        active: page.active
        startUrl: page.startUrl
        startPrivate: page.startPrivate

        onExitRequested: page.exitRequested()
        onToastRequested: function(msg) { page.toastRequested(msg) }
        onRouterStateChanged: page.routerStateChanged()
    }

    // 转发给 Shell / WebInputRouter / GamepadManager 的统一方法
    function focusDefaultFocus() { shell.focusDefaultFocus() }
    function captureFocusContext() { return shell.captureFocusContext() }
    function restoreFocusContext(ctx) { shell.restoreFocusContext(ctx) }
    function openExternalUrl(url) { shell.openUrl(url) }
    function handleBrowserKey(key, modifiers, autoRepeat) {
        return shell.handleBrowserKey(key, modifiers, autoRepeat)
    }
    function handleGamepadAction(rawAction, pressed) {
        shell.handleGamepadAction(rawAction, pressed)
    }
    function handleStick(x, y) { shell.handleStick(x, y) }
    function handleRightStick(x, y) { shell.handleRightStick(x, y) }
    function handleEscape() { return shell.handleEscape() }
    function handleChromeMenuKey() { shell.handleChromeMenuKey() }
}
