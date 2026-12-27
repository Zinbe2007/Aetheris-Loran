import QtQuick
import "../theme"
import "../web"

// =============================================================================
// Aetheris Browser - 单个标签页渲染代理 (BrowserTabView)
// =============================================================================
// 复用经过验证的 WebViewPage（WebEngine + 空间导航 + 输入法 + 返回链），
// 在其上包裹标签语义：
//   * 后台标签冻结渲染、切换前抓取预览图；
//   * 把 WebEngine 的真实状态回写 C++ BrowserTabsModel；
//   * 接收 BrowserService 下发的 tabCommand 并转成视图动作。
// 本文件不保存标签列表或历史等业务状态，避免与 C++ 后端形成双源。
// =============================================================================

Item {
    id: tabView

    required property Theme theme
    required property var browser
    required property int tabId
    required property string initialUrl
    required property int loadSerial
    required property double zoom
    required property bool isActiveTab

    property bool shellActive: false
    property bool pageVisible: false
    property var inputService: null
    property var focusManager: null
    property var shellWindow: null
    property var webProfile: null
    property bool memorySaver: true

    readonly property bool webActive: shellActive && pageVisible && isActiveTab
    readonly property bool progressing: surface.loading
    readonly property string pageTitle: surface.pageTitle
    readonly property string pageUrl: surface.currentUrl
    readonly property Item focusItem: surface.focusItem
    readonly property var inputController: surface.inputController
    readonly property bool canGoBack: surface.canGoBack
    readonly property bool canGoForward: surface.canGoForward
    readonly property bool crashed: surface.crashed
    readonly property bool isFullScreen: surface.isFullScreen
    readonly property string errorText: surface.errorText
    readonly property int findMatches: _findMatches
    readonly property int findActive: _findActive
    readonly property bool audible: surface.recentlyAudible
    readonly property real zoomFactor: surface.desiredZoomFactor

    signal exitRequested()
    signal statusMessage(string message)
    signal findResult(int numberOfMatches, int activeMatch)
    signal chromeMenuRequested()
    signal externalProtocolRequested(string url)
    signal backUnhandled()

    property int _findMatches: 0
    property int _findActive: 0
    property int _loadedSerial: -1
    property bool _hadLoad: false
    property bool _hadError: false
    property int _loggedCanGoBack: -1
    property string _loggedUrl: ""

    anchors.fill: parent

    function applyInitial() {
        if (!tabView.webActive)
            return
        if (tabView.loadSerial === tabView._loadedSerial)
            return
        const target = String(tabView.initialUrl || "")
        if (target === "" || target === "about:blank")
            return
        surface.setZoomFactor(tabView.zoom > 0 ? tabView.zoom : 1.5)
        if (surface.currentUrl === target) {
            tabView._loadedSerial = tabView.loadSerial
            return
        }
        tabView._loadedSerial = tabView.loadSerial
        console.info("[BROWSER-LOAD] source=applyInitial tab=" + tabView.tabId
                     + " serial=" + tabView.loadSerial + " url=" + target)
        surface.openUrl(target)
    }

    function syncState() {
        if (!surface)
            return
        if (surface.currentUrl !== "" && surface.currentUrl !== "about:blank")
            tabView._hadLoad = true
        if (surface.canGoBack !== tabView._loggedCanGoBack
                || surface.currentUrl !== tabView._loggedUrl) {
            tabView._loggedCanGoBack = surface.canGoBack
            tabView._loggedUrl = surface.currentUrl
            console.info("[BROWSER-TAB-STATE] tab=" + tabView.tabId
                         + " url=" + surface.currentUrl
                         + " canGoBack=" + surface.canGoBack
                         + " canGoForward=" + surface.canGoForward
                         + " loading=" + surface.loading)
        }
        tabView.browser.updateTabState(tabView.tabId,
                                       surface.pageTitle,
                                       surface.currentUrl,
                                       surface.pageIcon,
                                       surface.canGoBack,
                                       surface.canGoForward,
                                       surface.loading,
                                       surface.loadProgress)
    }

    // 错误 / 崩溃状态与加载状态独立：只在状态真正变化时写入 C++，
    // 成功加载后显式清除，避免下一次进度回写把错误状态误清空。
    function syncErrorState() {
        if (!surface || !tabView.browser)
            return
        if (surface.crashed) {
            tabView._hadError = true
            tabView.browser.reportTabError(tabView.tabId,
                                           surface.errorText !== ""
                                           ? surface.errorText : "网页渲染进程已退出",
                                           true)
        } else if (surface.errorText !== "") {
            tabView._hadError = true
            tabView.browser.reportTabError(tabView.tabId, surface.errorText, false)
        } else if (tabView._hadError) {
            tabView._hadError = false
            tabView.browser.clearTabError(tabView.tabId)
        }
    }

    // 音频状态走信号即时回写，1 秒定时器只作兜底，确保媒体调度中心及时仲裁。
    function syncAudio() {
        if (!surface)
            return
        tabView.browser.setTabAudio(tabView.tabId,
                                    surface.recentlyAudible,
                                    surface.audioMuted)
    }

    function capturePreview() {
        if (!tabView._hadLoad)
            return
        const path = tabView.browser.previewPathForTab(tabView.tabId)
        surface.capturePreview(path, function(saved) {
            if (saved !== "")
                tabView.browser.setTabPreview(tabView.tabId, "file://" + saved)
        })
    }

    function stopPlayback() {
        surface.stopPlayback()
    }

    function pausePlayback() {
        surface.pausePlayback()
    }

    function focusWeb() {
        if (surface.focusItem)
            surface.focusItem.forceActiveFocus()
    }

    function findText(text, backward) {
        surface.findText(text, backward === true)
    }

    function stopFinding() {
        tabView._findMatches = 0
        tabView._findActive = 0
        surface.stopFinding()
    }

    function handleProbe(key) {
        surface.handleProbe(key)
    }

    function requestBack() {
        surface.handleBack()
    }

    function goBack() {
        surface.goBack()
    }

    function goForward() {
        surface.goForward()
    }

    function performPageBack(callback) {
        surface.performPageBack(callback)
    }

    function dismissTransient(callback) {
        surface.dismissTransient(callback)
    }

    function exitFullScreen() {
        surface.exitFullScreen()
    }

    function clickAt(x, y, callback) {
        surface.clickAt(x, y, callback)
    }

    function inspectElementAt(x, y, callback) {
        surface.inspectElementAt(x, y, callback)
    }

    function scrollPageBy(dx, dy) {
        surface.scrollPageBy(dx, dy)
    }

    function setFocusedInputValue(value) {
        surface.setFocusedInputValue(value)
    }

    function toggleMute() {
        surface.setAudioMuted(!surface.audioMuted)
    }

    Component.onCompleted: {
        console.info("[BROWSER-WEBVIEW] create tab=" + tabView.tabId
                     + " url=" + tabView.initialUrl + " active=" + tabView.webActive)
        surface.setZoomFactor(tabView.zoom > 0 ? tabView.zoom : 1.5)
        tabView.applyInitial()
    }

    Component.onDestruction: {
        console.info("[BROWSER-WEBVIEW] destroy tab=" + tabView.tabId)
    }

    onWebActiveChanged: {
        console.info("[BROWSER-WEBVIEW] tab=" + tabView.tabId
                     + " webActive=" + tabView.webActive)
        if (tabView.webActive) {
            tabView.applyInitial()
            tabView.syncAudio()
        } else if (tabView._hadLoad) {
            tabView.capturePreview()
        }
    }

    onIsActiveTabChanged: {
        if (tabView.isActiveTab)
            tabView.applyInitial()
    }

    onZoomChanged: {
        if (tabView.webActive)
            surface.setZoomFactor(tabView.zoom > 0 ? tabView.zoom : 1.5)
    }

    // 网页媒体状态兜底同步（主路径是 WebViewPage 的 audioStateChanged 信号）。
    // 仅在当前标签页与 Shell 窗口均活跃时运行，避免后台标签/前台应用时无谓轮询。
    Timer {
        interval: 2500
        repeat: true
        running: tabView.webActive && tabView.shellActive
        onTriggered: tabView.syncAudio()
    }

    WebViewPage {
        id: surface
        anchors.fill: parent
        active: tabView.webActive
        suspended: tabView.memorySaver && !tabView.webActive
        theme: tabView.theme
        inputService: tabView.inputService
        focusManager: tabView.focusManager
        shellWindow: tabView.shellWindow
        webProfile: tabView.webProfile
        externalTabRequests: true
        externalChrome: true
        focusViewName: "browser"
        debugTag: "tab-" + tabView.tabId
        startUrl: ""
        desiredZoomFactor: tabView.zoom > 0 ? tabView.zoom : 1.5

        onPageTitleChanged: tabView.syncState()
        onCurrentUrlChanged: tabView.syncState()
        onPageIconChanged: tabView.syncState()
        onCanGoBackChanged: tabView.syncState()
        onCanGoForwardChanged: tabView.syncState()
        onLoadingChanged: tabView.syncState()
        onLoadProgressChanged: tabView.syncState()
        onBackUnhandled: tabView.backUnhandled()
        onErrorTextChanged: tabView.syncErrorState()
        onCrashedChanged: tabView.syncErrorState()
        onNewTabRequested: function(url) { tabView.browser.notifyNewTabRequested(url) }
        onChromeMenuRequested: tabView.chromeMenuRequested()
        onExitRequested: tabView.exitRequested()
        onStatusMessage: function(message) { tabView.statusMessage(message) }
        onAudioStateChanged: tabView.syncAudio()
        onExternalProtocolRequested: function(url) { tabView.externalProtocolRequested(url) }
        onFindFinished: function(matches, activeMatch) {
            tabView._findMatches = matches
            tabView._findActive = activeMatch
            tabView.findResult(matches, activeMatch)
        }
    }

    Connections {
        target: tabView.browser
        ignoreUnknownSignals: true

        function onTabCommand(commandTabId, action, argument) {
            if (commandTabId !== tabView.tabId)
                return
            if (action === "load") {
                console.info("[BROWSER-LOAD] source=command tab=" + tabView.tabId
                             + " url=" + String(argument))
                surface.openUrl(String(argument))
            } else if (action === "back") {
                tabView.goBack()
            } else if (action === "forward") {
                tabView.goForward()
            } else if (action === "reload") {
                surface.reload()
            } else if (action === "stop") {
                surface.stopLoading()
            } else if (action === "setZoom") {
                surface.setZoomFactor(Number(argument))
            } else if (action === "find") {
                tabView.findText(String(argument), false)
            } else if (action === "findBackward") {
                tabView.findText(String(argument), true)
            } else if (action === "stopFind") {
                tabView.stopFinding()
            } else if (action === "pauseAudio") {
                surface.setAudioMuted(true)
            } else if (action === "resumeAudio") {
                surface.setAudioMuted(false)
            } else if (action === "stopPlayback") {
                surface.stopPlayback()
            }
        }
    }
}