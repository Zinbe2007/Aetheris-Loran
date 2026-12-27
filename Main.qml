import QtQuick
import "qml/theme"
import "qml/models"
import "qml/pages"
import "qml/services"
import "qml/components"

// =============================================================================
// Aetheris 观澜 · Loran - 应用顶层组装入口 (Main.qml)
// =============================================================================
// 职责：
// 1. 创建应用主窗口并设置基本窗口属性（标题、初始分辨率、最小尺寸约束）；
// 2. 初始化全局视觉主题与连续平滑自适应 UI 缩放系统（Theme & ScaleManager）；
// 3. 实例化全局业务数据模型（AppModel）与全局时钟驱动（Timer）；
// 4. 挂载主页面栈（HomeView ↔ AppDrawerPage ↔ SettingsPage）；
// 5. 挂载系统级全局组件（VolumeOSD 音量悬浮条与 PowerDialog 系统菜单）；
// 6. 响应顶层系统级快捷键与 Gamepad 全局手柄事件。
// =============================================================================

Window {
    id: rootWindow
    visible: true
    title: "Aetheris 观澜 · Loran"

    // 独立会话模式下自动全屏；常规桌面窗口模式下保留基准与最小尺寸约束
    visibility: (typeof IsStandaloneSession !== "undefined" && IsStandaloneSession) ? Window.FullScreen : Window.Windowed

    // 默认基准设计尺寸 (1080p)，支持任意分辨率与动态拉伸缩放
    width: 1920
    height: 1080
    minimumWidth: 1024
    minimumHeight: 576

    color: rootWindow.coldBootRevealActive ? "#000000" : globalTheme.paper

    // 冷启动类 macOS「由暗到亮」入场过渡状态：仅在冷启动首次进入 Home 页播放一次。
    property bool coldBootRevealActive: (typeof ColdBootRevealEnabled !== "undefined" && ColdBootRevealEnabled)
    property bool coldBootRevealPlayed: false

    function startColdBootReveal() {
        if (!rootWindow.coldBootRevealActive || rootWindow.coldBootRevealPlayed)
            return
        rootWindow.coldBootRevealPlayed = true
        coldBootRevealDelay.start()
    }

    // 退出统一入口：停止本地音乐播放并安全退出，重复调用是幂等的。
    property bool _quitPending: false

    function requestSafeQuit() {
        if (rootWindow._quitPending)
            return
        rootWindow._quitPending = true
        if (musicService && musicService.playbackAdapter && musicService.playbackAdapter.stop)
            musicService.playbackAdapter.stop()
        Qt.quit()
    }

    Timer {
        id: quitWatchdog
        interval: 3000
        repeat: false
        onTriggered: {
            console.warn("[Aetheris] 异步退出超时，强制结束事件循环")
            Qt.quit()
        }
    }

    // 关闭主窗口即视为退出前端：停止本地音乐播放并释放后台资源。
    onClosing: function(close) {
        close.accepted = true
        console.log("[Aetheris] 主窗口关闭请求：安全退出并停止后台音乐。")
        rootWindow.requestSafeQuit()
    }

    // 部分窗口管理器/容器会直接销毁窗口而不投递 closing 事件；
    // 主窗口变为不可见时同样视为前端退出，避免留下无界面的常驻进程。
    onVisibleChanged: {
        if (!visible) {
            console.log("[Aetheris] 主窗口已不可见：退出应用并释放后台播放。")
            rootWindow.requestSafeQuit()
        }
    }

    // =========================================================================
    // 0. 统一焦点管理器 (FocusManager)
    // =========================================================================
    // 所有页面切换、外部应用、全局弹窗、焦点逃逸自愈都只通过该管理器协调。
    // 页面自身不再保存跨页焦点，也不在 Component.onCompleted 里抢焦点。
    FocusManager {
        id: focusManager
        window: rootWindow
        overlayItem: powerDialog
        overlayWindow: rootWindow.powerMenuLayerShellActive ? powerMenuWindow : null
        secondaryOverlayItem: taskSwitcherOverlay
        secondaryOverlayWindow: rootWindow.taskSwitcherLayerShellActive ? taskSwitcherWindow : null
        inputPanel: inputPanel
        identityGate: null
    }

    readonly property alias focusManager: focusManager

    // 系统设置虚拟键盘 / 音乐搜索与登录输入期间，抑制全局媒体与音量快捷键，避免字符输入误触
    property bool settingsTextInputActive: false

    // 单用户默认直进主页。
    property var activeProfile: ({ id: "default", name: "本地用户", avatar: "", role: "admin", isCurrent: true })

    // ---- 兼容旧接口（既有测试与外部调用仍可使用） --------------------------
    function saveCurrentFocusContext() {
        focusManager.captureForExternalApp()
    }

    function restoreSavedFocus() {
        // force=true：兼容自动化测试在窗口未完全激活时同步校验焦点恢复
        return focusManager.restoreExternalNow(true)
    }

    function pageOwnsFocus(page) {
        return focusManager.ownsFocus(page)
    }

    function currentPageItem() {
        if (rootWindow.currentView === rootWindow.dynamicExtensionViewName)
            return dynamicExtensionLoader.item
        return focusManager.pageFor(rootWindow.currentView)
    }

    function focusOwnerItem() {
        return focusManager.focusOwnerItem()
    }

    function ensureActiveFocus() {
        return focusManager.ensureFocus()
    }

    // -------------------------------------------------------------------------
    // 1. 全局设计系统与连续 UI 缩放管理器 (集中管理)
    // -------------------------------------------------------------------------
    // 运行时由 C++ 注册全部 MiSans 字重；此 FontLoader 仅保证纯 QML
    // 预览/测试环境也能看到 MiSans，而不是回退到系统默认字体。
    FontLoader {
        id: miSansFontLoader
        source: "assets/fonts/MiSans-Regular.ttf"
    }

    FontLoader {
        id: materialIconsFontLoader
        source: "assets/fonts/MaterialIconsRound-Regular.otf"
    }

    onWidthChanged: {
        if (systemService && typeof systemService.refreshDisplayInfo === "function")
            Qt.callLater(function() { systemService.refreshDisplayInfo() })
    }
    onHeightChanged: {
        if (systemService && typeof systemService.refreshDisplayInfo === "function")
            Qt.callLater(function() { systemService.refreshDisplayInfo() })
    }

    Theme {
        id: globalTheme
        mode: systemService.themeMode === "dark" ? "dark" : "light"
        scale.windowWidth: rootWindow.width
        scale.windowHeight: rootWindow.height
    }

    readonly property alias theme: globalTheme

    // -------------------------------------------------------------------------
    // 2. 全局业务数据模型
    // -------------------------------------------------------------------------
    AppModel {
        id: appModel
    }

    readonly property alias appModel: appModel

    // -------------------------------------------------------------------------
    // 3. 应用生命周期服务 (统一管理 Linux 外部应用进程与状态)
    // -------------------------------------------------------------------------
    AppService {
        id: appService

        // 在真正拉起进程之前捕获焦点：即使启动失败也能恢复到原控件
        onAppLaunchRequested: function(appId) {
            console.log("[Aetheris] 外部应用启动请求: " + appId + "，捕获启动前焦点")
            focusManager.captureForExternalApp()
        }

        onAppStarted: function(appId, appName) {
            console.log("[Aetheris] 外部应用已启动并置于前台: " + appName)
            // 非 UI 主动发起（例如外部 D-Bus 调用）时补一次快照
            if (!focusManager.suspended)
                focusManager.captureForExternalApp()
            rootWindow.lower()
        }

        onAppLaunchFailed: function(appId, errorMsg) {
            console.warn("[Aetheris] 外部应用启动失败: " + errorMsg)
            focusManager.resumeFromExternalApp()
            rootWindow.raise()
            rootWindow.requestActivate()
            if (rootWindow.active)
                Qt.callLater(rootWindow.restoreSavedFocus)
        }

        onAppExited: function(appId, exitCode) {
            console.log("[Aetheris] 外部应用退出 (exitCode=" + exitCode + ")，Aetheris 请求前台激活并等待焦点还原...")
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.hideCursorForShellTransition("external_app_exited")
            focusManager.resumeFromExternalApp()
            rootWindow.raise()
            rootWindow.requestActivate()

            // 如果当前窗口已经是激活态（例如测试环境或未被完全抢占），在下一个事件循环恢复
            if (rootWindow.active)
                Qt.callLater(rootWindow.restoreSavedFocus)
        }
    }

    readonly property alias appService: appService
    readonly property var inputModeController: (typeof NativeInputModeController !== "undefined")
                                                ? NativeInputModeController : null
    readonly property bool layerShellBarActive: inputModeController
                                                ? inputModeController.layerShellActive === true
                                                : false
    readonly property bool powerMenuLayerShellActive: inputModeController
                                                      ? inputModeController.powerMenuLayerShellActive === true
                                                      : false
    readonly property bool taskSwitcherLayerShellActive: inputModeController
                                                         ? inputModeController.taskSwitcherLayerShellActive === true
                                                         : false
    readonly property bool volumeOsdLayerShellActive: inputModeController
                                                      ? inputModeController.volumeOsdLayerShellActive === true
                                                      : false
    readonly property int actionBarHeightPx: Math.round(48 * globalTheme.uiScale)
    readonly property bool shellContentAutoHidden: !powerDialog.isOpen
        && !taskSwitcherOverlay.isOpen
        && !inputModePromptDialog.isOpen
        && !inputPanel.active
        && (
            rootWindow.currentView === "browser" ||
            (rootWindow.currentView === "player" && rootWindow.videoPlayerPage && !rootWindow.videoPlayerPage.osdVisible) ||
            (rootWindow.currentView === "image" && rootWindow.imageViewerPage && !rootWindow.imageViewerPage.hudVisible)
        )
    readonly property int actionBarReservedBottom: {
        if (rootWindow.currentView === "browser")
            return 0
        if (layerShellBarActive)
            return (inputModeController && inputModeController.actionBarVisible)
                    ? inputModeController.actionBarExclusiveZone : 0
        return controllerActionBar.height
    }

    onShellContentAutoHiddenChanged: {
        if (inputModeController)
            inputModeController.setShellAutoHidden(rootWindow.shellContentAutoHidden)
    }

    onActionBarHeightPxChanged: {
        if (inputModeController)
            inputModeController.actionBarHeight = rootWindow.actionBarHeightPx
    }

    Connections {
        target: rootWindow.inputModeController
        ignoreUnknownSignals: true
        function onPromptChanged() {
            if (!rootWindow.inputModeController) return
            if (rootWindow.inputModeController.promptVisible) {
                rootWindow.dismissTransientPageOverlays()
                focusManager.pushOverlay()
                inputModePromptDialog.openForApp(
                    rootWindow.inputModeController.promptAppId,
                    rootWindow.inputModeController.promptAppName,
                    rootWindow.inputModeController.promptReason
                )
                rootWindow.raise()
                rootWindow.requestActivate()
            } else if (inputModePromptDialog.isOpen) {
                inputModePromptDialog.close()
                focusManager.popOverlay()
            }
        }
        function onRaiseShellRequested() {
            rootWindow.raise()
            rootWindow.requestActivate()
        }
        function onLowerShellRequested() {
            rootWindow.lower()
        }
        function onShellOverlaysDismissed() {
            if (taskSwitcherOverlay.isOpen)
                taskSwitcherOverlay.isOpen = false
            if (powerDialog.isOpen)
                powerDialog.isOpen = false
            if (inputModePromptDialog.isOpen)
                inputModePromptDialog.close()
            focusManager.overlayContext = null
        }
        function onModeSwitchedToast(message) {
            NotificationCenter.showInfo(message)
        }
    }

    // -------------------------------------------------------------------------
    // 3.0 系统底层服务 (音量、NetworkManager 与电源管理)
    // -------------------------------------------------------------------------
    SystemService {
        id: systemService

        onServiceError: function(service, msg) {
            console.warn("[Aetheris] 系统底层服务异常 (" + service + "): " + msg)
            NotificationCenter.showError("系统服务异常: " + msg)
        }

        onPluginsChanged: {
            rootWindow.refreshPluginShellEntrypoints()
        }
    }

    function refreshPluginShellEntrypoints() {
        if (!systemService || typeof systemService.pluginEntrypoints !== "function")
            return
        powerDialog.pluginMenuItems = systemService.pluginEntrypoints("topbar_menu_item") || []
        homeView.pluginHomeEntries = systemService.pluginEntrypoints("home_entry") || []
    }

    readonly property alias systemService: systemService

    // -------------------------------------------------------------------------
    // 3.01 系统软件统一接口网关与服务 (ShellInterface & System Apps Services)
    // -------------------------------------------------------------------------
    ShellInterface {
        id: shellInterface
        currentView: rootWindow.currentView
        nativeBridge: (typeof NativeSystemAppsBridge !== "undefined") ? NativeSystemAppsBridge : null

        onViewRequested: function(viewName, params) {
            rootWindow.navigateToView(viewName, params)
        }

        onBackRequested: {
            rootWindow.showHome()
        }

        onToastRequested: function(message) {
            NotificationCenter.showFromPage(message)
        }

        onTopShelfUpdateRequested: function(appId, title, tags, description, actionText, actionCmd) {
            homeView.updateShelfContext(appId, title, tags, description, actionText, actionCmd)
        }

        onPowerDialogRequested: {
            rootWindow.showSystemMenu()
        }

        onVolumeChangeRequested: function(delta) {
            if (delta > 0) volumeOSD.volumeUp(delta)
            else volumeOSD.volumeDown(-delta)
        }

        onMuteToggleRequested: {
            volumeOSD.toggleMute()
        }

        Component.onCompleted: {
            if (typeof NativeSystemAppsBridge !== "undefined" && NativeSystemAppsBridge) {
                shellInterface.bindNativeBridge(NativeSystemAppsBridge)
            }
        }
    }

    readonly property alias shellInterface: shellInterface

    MediaService {
        id: mediaService
        shellInterface: rootWindow.shellInterface
        nativeBridge: (typeof NativeSystemAppsBridge !== "undefined") ? NativeSystemAppsBridge : null
        orchestrator: rootWindow.mediaOrchestrator
        musicService: rootWindow.musicService

        onPlayerViewRequested: {
            rootWindow.showPlayer()
        }
    }

    readonly property alias mediaService: mediaService

    MusicService {
        id: musicService
        shellInterface: rootWindow.shellInterface
        nativeBridge: (typeof NativeSystemAppsBridge !== "undefined") ? NativeSystemAppsBridge : null
        orchestrator: rootWindow.mediaOrchestrator
        playbackAdapter: (typeof NativeMusicPlayer !== "undefined") ? NativeMusicPlayer : null

        onPlayerViewRequested: function(openLyrics) {
            rootWindow.showMusicWithOptions(openLyrics === true)
        }
    }

    readonly property alias musicService: musicService

    FileService {
        id: fileService
        shellInterface: rootWindow.shellInterface
        mediaService: rootWindow.mediaService
        musicService: rootWindow.musicService
        nativeBridge: (typeof NativeSystemAppsBridge !== "undefined") ? NativeSystemAppsBridge : null

        onImageViewerRequested: function(filePath, siblingImages) {
            rootWindow.showImageViewer(filePath, siblingImages)
        }
    }

    readonly property alias fileService: fileService

    // -------------------------------------------------------------------------
    // 3.1 游戏手柄与大屏遥控器事件分发服务 (GamepadService)
    // -------------------------------------------------------------------------
    GamepadService {
        id: gamepadService

        onButtonB: {
            console.log("[Aetheris] 手柄/遥控器触发 B 键 (Back)...")
            if (taskSwitcherOverlay.isOpen) {
                taskSwitcherOverlay.closeOverlay()
                return
            }
            if (inputModePromptDialog.isOpen) {
                inputModePromptDialog.close()
                if (inputModeController) inputModeController.dismissPrompt()
                return
            }
            // 全局系统菜单是最高输入层：确认层按 B 只取消本次确认，
            // 不再让页面面板/输入面板抢先消费。
            if (powerDialog.isOpen) {
                if (powerDialog.pendingAction !== "")
                    powerDialog.cancelPendingAction()
                else
                    powerDialog.closeDialog()
                return
            }
            if (rootWindow.routeSystemPanel("back")) return
            if (inputPanel.active) {
                inputPanel.handleBack()
                return
            }
            if (rootWindow.browserRuntimeActive)
                return
            // 网页运行时 B 键已由 GamepadService.actionPressed → WebInputController
            // 统一处理；这里再走 handleGlobalBack 会造成一次按键退两级。
            if (rootWindow.webRuntimeActive)
                return
            rootWindow.handleGlobalBack()
        }

        onButtonY: {
            console.log("[Aetheris] 手柄/遥控器触发 Y 键 (快捷抽屉切换)...")
            if (taskSwitcherOverlay.isOpen) return
            if (inputPanel.active) return
            if (rootWindow.browserRuntimeActive && !powerDialog.isOpen) return
            if (powerDialog.isOpen) {
                powerDialog.closeDialog()
                return
            }
            if (rootWindow.webRuntimeActive)
                return
            if (rootWindow.currentView === "music") {
                if (rootWindow.musicPage) rootWindow.musicPage.handleButtonY()
                return
            }
            if (rootWindow.currentView === "player") {
                if (rootWindow.videoPlayerPage) rootWindow.videoPlayerPage.handleButtonY()
                return
            }
            if (rootWindow.currentView === "image") {
                if (rootWindow.imageViewerPage) rootWindow.imageViewerPage.handleButtonY()
                return
            }
            if (rootWindow.currentView === "terminal") {
                if (rootWindow.terminalPage) rootWindow.terminalPage.handleButtonY()
                return
            }
            if (rootWindow.currentView === rootWindow.dynamicExtensionViewName &&
                    rootWindow.dispatchDynamicGamepad("buttonY")) {
                return
            }
            if (rootWindow.currentView === "home") {
                rootWindow.showDrawer()
            } else {
                rootWindow.showHome()
            }
        }

        onMenuPressed: {
            // Menu 仅作为上下文操作，绝不再触发电源菜单。
            if (taskSwitcherOverlay.isOpen) return
            if (rootWindow.inputPanel.active) return
            if (rootWindow.browserRuntimeActive || rootWindow.webRuntimeActive) return
            if (rootWindow.routeSystemPanel("menu")) return
            if (rootWindow.currentView === "files" && rootWindow.fileManagerPage && !rootWindow.fileManagerPage.webDavPanelActive) {
                rootWindow.fileManagerPage.handleButtonX()
            } else if (rootWindow.currentView === "music" && rootWindow.musicPage) {
                rootWindow.musicPage.handleButtonX()
            } else if (rootWindow.currentView === "player" && rootWindow.videoPlayerPage) {
                rootWindow.videoPlayerPage.handleButtonX()
            } else if (rootWindow.currentView === "image" && rootWindow.imageViewerPage) {
                rootWindow.imageViewerPage.handleButtonX()
            } else if (rootWindow.currentView === "media" && rootWindow.mediaCenterPage) {
                rootWindow.mediaCenterPage.handleButtonX()
            } else if (rootWindow.currentView === "terminal" && rootWindow.terminalPage) {
                rootWindow.terminalPage.handleButtonX()
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("menu")
            }
        }

        onVolumeUp: {
            volumeOSD.volumeUp(5)
        }

        onVolumeDown: {
            volumeOSD.volumeDown(5)
        }

        onMutePressed: {
            volumeOSD.toggleMute()
        }

        onPlayPausePressed: {
            if (!rootWindow.hardwareMediaKeysEnabled) return
            if (rootWindow.mediaOrchestrator
                    && rootWindow.mediaOrchestrator.currentProviderId !== "") {
                rootWindow.mediaOrchestrator.togglePlayPause()
                return
            }
            var target = rootWindow.globalPlaybackTarget()
            if (target === "video") {
                if (mediaService.playbackState === "paused") mediaService.resume()
                else mediaService.pause()
            } else if (target === "music") {
                if (musicService.isPlaying) musicService.pause()
                else musicService.play()
            }
        }

        onOpenMultitask: {
            console.log("[Aetheris] 全局多任务键触发（零延迟）-> Multitask Control Center")
            rootWindow.toggleTaskSwitcherFromExternal()
        }

        onDoubleGuide: {
            rootWindow.toggleTaskSwitcherFromExternal()
        }

        onPowerPressed: {
            console.log("[Aetheris] 物理电源键 (KEY_POWER) -> 打开电源确认面板")
            rootWindow.showPowerDialog()
        }

        onButtonHome: {
            console.log("[Aetheris] 遥控器 Home 短按 -> 返回首页")
            if (inputPanel.active) return
            if (taskSwitcherOverlay.isOpen) {
                taskSwitcherOverlay.closeOverlay()
            }
            if (inputModePromptDialog.isOpen) {
                inputModePromptDialog.close()
                if (inputModeController) inputModeController.dismissPrompt()
            }
            if (powerDialog.isOpen) {
                powerDialog.closeDialog()
            }
            if (inputModeController && inputModeController.hasExternalApp) {
                inputModeController.returnToShell()
            }
            if (rootWindow.currentView !== "home") {
                rootWindow.showHome()
            } else {
                homeView.focusDock()
            }
        }

        onButtonGuide: {
            rootWindow.toggleTaskSwitcherFromExternal()
        }

        onButtonL1: {
            console.log("[Aetheris] 手柄触发 L1/LB 键...")
            if (inputPanel.active) return
            if (powerDialog.isOpen) return
            if (rootWindow.currentView === "drawer") {
                if (appDrawerPage) appDrawerPage.previousCategory()
            } else if (rootWindow.currentView === "settings") {
                if (settingsPage) settingsPage.previousCategory()
            } else if (rootWindow.currentView === "media") {
                if (mediaCenterPage) mediaCenterPage.previousCategory()
            } else if (rootWindow.currentView === "music") {
                if (musicPage) musicPage.previousCategory()
            } else if (rootWindow.currentView === "player") {
                if (videoPlayerPage) videoPlayerPage.handleButtonL1()
            } else if (rootWindow.currentView === "image") {
                if (imageViewerPage) imageViewerPage.handleButtonL1()
            } else if (rootWindow.currentView === "files") {
                if (!fileManagerPage || fileManagerPage.webDavPanelActive) return
                fileManagerPage.cycleFilter(-1)
            } else if (rootWindow.currentView === "home") {
                if (homeView.isTopBarFocused) return
                if (homeView.selectedIndex > 0) homeView.selectedIndex--
                else homeView.selectedIndex = appModel.entries.length - 1
                homeView.focusDock()
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("previousTab")
            }
        }

        onButtonR1: {
            console.log("[Aetheris] 手柄触发 R1/RB 键...")
            if (inputPanel.active) return
            if (powerDialog.isOpen) return
            if (rootWindow.currentView === "drawer") {
                if (appDrawerPage) appDrawerPage.nextCategory()
            } else if (rootWindow.currentView === "settings") {
                if (settingsPage) settingsPage.nextCategory()
            } else if (rootWindow.currentView === "media") {
                if (mediaCenterPage) mediaCenterPage.nextCategory()
            } else if (rootWindow.currentView === "music") {
                if (musicPage) musicPage.nextCategory()
            } else if (rootWindow.currentView === "player") {
                if (videoPlayerPage) videoPlayerPage.handleButtonR1()
            } else if (rootWindow.currentView === "image") {
                if (imageViewerPage) imageViewerPage.handleButtonR1()
            } else if (rootWindow.currentView === "files") {
                if (!fileManagerPage || fileManagerPage.webDavPanelActive) return
                fileManagerPage.cycleFilter(1)
            } else if (rootWindow.currentView === "home") {
                if (homeView.isTopBarFocused) return
                if (homeView.selectedIndex < appModel.entries.length - 1) homeView.selectedIndex++
                else homeView.selectedIndex = 0
                homeView.focusDock()
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("nextTab")
            }
        }

        onButtonX: {
            if (taskSwitcherOverlay.isOpen) {
                taskSwitcherOverlay.closeCurrentCard()
                return
            }
            if (inputPanel.active) return
            if (rootWindow.browserRuntimeActive && !powerDialog.isOpen) return
            if (powerDialog.isOpen) return
            if (rootWindow.routeSystemPanel("x")) return
            if (rootWindow.currentView === "files") {
                if (!rootWindow.fileManagerPage || rootWindow.fileManagerPage.webDavPanelActive) return
                rootWindow.fileManagerPage.handleButtonX()
            } else if (rootWindow.currentView === "music") {
                if (rootWindow.musicPage) rootWindow.musicPage.handleButtonX()
            } else if (rootWindow.currentView === "player") {
                if (rootWindow.videoPlayerPage) rootWindow.videoPlayerPage.handleButtonX()
            } else if (rootWindow.currentView === "image") {
                if (rootWindow.imageViewerPage) rootWindow.imageViewerPage.handleButtonX()
            } else if (rootWindow.currentView === "media") {
                if (rootWindow.mediaCenterPage) rootWindow.mediaCenterPage.handleButtonX()
            } else if (rootWindow.currentView === "terminal") {
                if (rootWindow.terminalPage) rootWindow.terminalPage.handleButtonX()
            } else if (rootWindow.currentView === "home" || rootWindow.currentView === "drawer"
                       || rootWindow.currentView === "settings") {
                // 克制原则：X 在首页/应用库/设置页不再误触发电源菜单。
                return
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("menu")
            }
        }

        onButtonA: {
            if (taskSwitcherOverlay.isOpen) {
                taskSwitcherOverlay.activateCurrentCard()
                return
            }
            if (inputModePromptDialog.isOpen) {
                inputModePromptDialog.confirmSelection()
                return
            }
            // 系统菜单优先于页面内面板：确认层里 A 必须执行 confirmPendingAction，
            // 而不是重新对当前选项发起一次 requestAction（旧 bug）。
            if (powerDialog.isOpen) {
                if (powerDialog.pendingAction !== "")
                    powerDialog.confirmPendingAction()
                else
                    powerDialog.activateCurrentOption()
                return
            }
            if (rootWindow.routeSystemPanel("confirm")) return
            if (inputPanel.active) {
                inputPanel.handleConfirm()
                return
            }
            if (rootWindow.browserRuntimeActive) return
            if (rootWindow.currentView === "home") {
                homeView.activateFocusedControl()
            } else if (rootWindow.currentView === "player") {
                if (videoPlayerPage) videoPlayerPage.handleButtonA()
            } else if (rootWindow.currentView === "image") {
                if (imageViewerPage) imageViewerPage.handleButtonA()
            } else if (rootWindow.currentView === "drawer") {
                if (appDrawerPage) appDrawerPage.activateCurrent()
            } else if (rootWindow.currentView === "settings") {
                if (settingsPage) settingsPage.handleButtonA()
            } else if (rootWindow.currentView === "files") {
                if (fileManagerPage) fileManagerPage.handleButtonA()
            } else if (rootWindow.currentView === "music") {
                if (musicPage) musicPage.handleButtonA()
            } else if (rootWindow.currentView === "media") {
                if (mediaCenterPage) mediaCenterPage.handleButtonA()
            } else if (rootWindow.currentView === "terminal") {
                if (terminalPage) terminalPage.handleButtonA()
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("confirm")
            }
        }

        onDpadLeft: {
            if (taskSwitcherOverlay.isOpen) {
                taskSwitcherOverlay.selectPrevious()
                return
            }
            if (inputModePromptDialog.isOpen) {
                inputModePromptDialog.moveSelection(-1)
                return
            }
            if (powerDialog.isOpen) {
                var delta = ("left" === "left" || "left" === "up") ? -1 : 1
                powerDialog.selectedIndex = (powerDialog.selectedIndex + delta
                    + powerDialog.options.length) % powerDialog.options.length
                return
            }
            if (rootWindow.routeSystemPanel("left")) return
            if (rootWindow.browserRuntimeActive && !powerDialog.isOpen
                    && !inputPanel.active) return
            if (inputPanel.active) {
                inputPanel.moveFocus(-1, 0)
                return
            }
            if (powerDialog.isOpen) {
                if (powerDialog.selectedIndex > 0) powerDialog.selectedIndex--
                else powerDialog.selectedIndex = powerDialog.options.length - 1
            } else if (rootWindow.currentView === "player") {
                if (videoPlayerPage) videoPlayerPage.handleDpadLeft()
            } else if (rootWindow.currentView === "image") {
                if (imageViewerPage) imageViewerPage.handleDpadLeft()
            } else if (rootWindow.currentView === "home") {
                homeView.handleDpadLeft()
            } else if (rootWindow.currentView === "drawer") {
                if (appDrawerPage) appDrawerPage.navigateLeft()
            } else if (rootWindow.currentView === "settings") {
                if (settingsPage) settingsPage.handleDpadLeft()
            } else if (rootWindow.currentView === "files") {
                if (fileManagerPage) fileManagerPage.handleDpadLeft()
            } else if (rootWindow.currentView === "music") {
                if (musicPage) musicPage.handleDpadLeft()
            } else if (rootWindow.currentView === "media") {
                if (mediaCenterPage) mediaCenterPage.handleDpadLeft()
            } else if (rootWindow.currentView === "terminal") {
                if (terminalPage) terminalPage.handleDpadLeft()
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("left")
            }
        }

        onDpadRight: {
            if (taskSwitcherOverlay.isOpen) {
                taskSwitcherOverlay.selectNext()
                return
            }
            if (inputModePromptDialog.isOpen) {
                inputModePromptDialog.moveSelection(1)
                return
            }
            if (powerDialog.isOpen) {
                var delta = ("right" === "left" || "right" === "up") ? -1 : 1
                powerDialog.selectedIndex = (powerDialog.selectedIndex + delta
                    + powerDialog.options.length) % powerDialog.options.length
                return
            }
            if (rootWindow.routeSystemPanel("right")) return
            if (rootWindow.browserRuntimeActive && !powerDialog.isOpen
                    && !inputPanel.active) return
            if (inputPanel.active) {
                inputPanel.moveFocus(1, 0)
                return
            }
            if (powerDialog.isOpen) {
                if (powerDialog.selectedIndex < powerDialog.options.length - 1) powerDialog.selectedIndex++
                else powerDialog.selectedIndex = 0
            } else if (rootWindow.currentView === "player") {
                if (videoPlayerPage) videoPlayerPage.handleDpadRight()
            } else if (rootWindow.currentView === "image") {
                if (imageViewerPage) imageViewerPage.handleDpadRight()
            } else if (rootWindow.currentView === "home") {
                homeView.handleDpadRight()
            } else if (rootWindow.currentView === "drawer") {
                if (appDrawerPage) appDrawerPage.navigateRight()
            } else if (rootWindow.currentView === "settings") {
                if (settingsPage) settingsPage.handleDpadRight()
            } else if (rootWindow.currentView === "files") {
                if (fileManagerPage) fileManagerPage.handleDpadRight()
            } else if (rootWindow.currentView === "music") {
                if (musicPage) musicPage.handleDpadRight()
            } else if (rootWindow.currentView === "media") {
                if (mediaCenterPage) mediaCenterPage.handleDpadRight()
            } else if (rootWindow.currentView === "terminal") {
                if (terminalPage) terminalPage.handleDpadRight()
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("right")
            }
        }

        onDpadUp: {
            if (taskSwitcherOverlay.isOpen) {
                return
            }
            if (inputModePromptDialog.isOpen) {
                inputModePromptDialog.moveSelection(-1)
                return
            }
            if (powerDialog.isOpen) {
                var delta = ("up" === "left" || "up" === "up") ? -1 : 1
                powerDialog.selectedIndex = (powerDialog.selectedIndex + delta
                    + powerDialog.options.length) % powerDialog.options.length
                return
            }
            if (rootWindow.routeSystemPanel("up")) return
            if (rootWindow.browserRuntimeActive && !powerDialog.isOpen
                    && !inputPanel.active) return
            if (inputPanel.active) {
                inputPanel.moveFocus(0, -1)
                return
            }
            if (powerDialog.isOpen) {
                powerDialog.selectedIndex = (powerDialog.selectedIndex > 0)
                        ? powerDialog.selectedIndex - 1 : powerDialog.options.length - 1
            } else if (rootWindow.currentView === "player") {
                if (videoPlayerPage) videoPlayerPage.handleDpadUp()
            } else if (rootWindow.currentView === "image") {
                if (imageViewerPage) imageViewerPage.handleDpadUp()
            } else if (rootWindow.currentView === "home") {
                homeView.handleDpadUp()
            } else if (rootWindow.currentView === "drawer") {
                if (appDrawerPage) appDrawerPage.navigateUp()
            } else if (rootWindow.currentView === "settings") {
                if (settingsPage) settingsPage.handleDpadUp()
            } else if (rootWindow.currentView === "files") {
                if (fileManagerPage) fileManagerPage.handleDpadUp()
            } else if (rootWindow.currentView === "music") {
                if (musicPage) musicPage.handleDpadUp()
            } else if (rootWindow.currentView === "media") {
                if (mediaCenterPage) mediaCenterPage.handleDpadUp()
            } else if (rootWindow.currentView === "terminal") {
                if (terminalPage) terminalPage.handleDpadUp()
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("up")
            }
        }

        onDpadDown: {
            if (taskSwitcherOverlay.isOpen) {
                return
            }
            if (inputModePromptDialog.isOpen) {
                inputModePromptDialog.moveSelection(1)
                return
            }
            if (powerDialog.isOpen) {
                var delta = ("down" === "left" || "down" === "up") ? -1 : 1
                powerDialog.selectedIndex = (powerDialog.selectedIndex + delta
                    + powerDialog.options.length) % powerDialog.options.length
                return
            }
            if (rootWindow.routeSystemPanel("down")) return
            if (rootWindow.browserRuntimeActive && !powerDialog.isOpen
                    && !inputPanel.active) return
            if (inputPanel.active) {
                inputPanel.moveFocus(0, 1)
                return
            }
            if (powerDialog.isOpen) {
                powerDialog.selectedIndex = (powerDialog.selectedIndex < powerDialog.options.length - 1)
                        ? powerDialog.selectedIndex + 1 : 0
            } else if (rootWindow.currentView === "player") {
                if (videoPlayerPage) videoPlayerPage.handleDpadDown()
            } else if (rootWindow.currentView === "image") {
                if (imageViewerPage) imageViewerPage.handleDpadDown()
            } else if (rootWindow.currentView === "home") {
                homeView.handleDpadDown()
            } else if (rootWindow.currentView === "drawer") {
                if (appDrawerPage) appDrawerPage.navigateDown()
            } else if (rootWindow.currentView === "settings") {
                if (settingsPage) settingsPage.handleDpadDown()
            } else if (rootWindow.currentView === "files") {
                if (fileManagerPage) fileManagerPage.handleDpadDown()
            } else if (rootWindow.currentView === "music") {
                if (musicPage) musicPage.handleDpadDown()
            } else if (rootWindow.currentView === "media") {
                if (mediaCenterPage) mediaCenterPage.handleDpadDown()
            } else if (rootWindow.currentView === "terminal") {
                if (terminalPage) terminalPage.handleDpadDown()
            } else if (rootWindow.currentView === rootWindow.dynamicExtensionViewName) {
                rootWindow.dispatchDynamicGamepad("down")
            }
        }
    }

    readonly property alias gamepadService: gamepadService

    // -------------------------------------------------------------------------
    // 3.2 网页运行时手柄桥接（按下 / 释放 / 摇杆）
    // -------------------------------------------------------------------------
    // 手柄按键与遥控器共用同一套语义动作，避免 Shell 页面与网页重复响应：
    // 网页视图激活时 dpad/button 的 Shell 分支自然落空，只由这里驱动网页。
    Connections {
        target: gamepadService

        function onActionPressed(action) {
            if (rootWindow.inputPanel.active || rootWindow.powerDialog.isOpen)
                return
            if (rootWindow.browserRuntimeActive && rootWindow.browserPageItem) {
                rootWindow.browserPageItem.handleGamepadAction(String(action), true)
                return
            }
            if (!rootWindow.webRuntimeActive || !rootWindow.webPageItem)
                return
            var name = String(action).toUpperCase()
            if (name === "L1") { rootWindow.webPageItem.handleMedia("prev"); return }
            if (name === "R1") { rootWindow.webPageItem.handleMedia("next"); return }
            rootWindow.webPageItem.handleGamepadAction(rootWindow.webActionName(action), true)
        }

        function onActionReleased(action) {
            if (rootWindow.browserRuntimeActive && rootWindow.browserPageItem) {
                rootWindow.browserPageItem.handleGamepadAction(String(action), false)
                return
            }
            if (!rootWindow.webRuntimeActive || !rootWindow.webPageItem)
                return
            rootWindow.webPageItem.handleGamepadAction(rootWindow.webActionName(action), false)
        }

        function onStickMoved(x, y) {
            if (taskSwitcherOverlay.isOpen) {
                taskSwitcherOverlay.handleStick(x, y)
                return
            }
            if (rootWindow.inputPanel.active || rootWindow.powerDialog.isOpen)
                return
            if (rootWindow.browserRuntimeActive && rootWindow.browserPageItem) {
                rootWindow.browserPageItem.handleStick(x, y)
                return
            }
            if (rootWindow.currentView === "image" && rootWindow.imageViewerPage) {
                rootWindow.imageViewerPage.handleStick(x, y)
                return
            }
            if (rootWindow.webRuntimeActive && rootWindow.webPageItem)
                rootWindow.webPageItem.handleStick(x, y)
        }

        function onRightStickMoved(x, y) {
            if (rootWindow.inputPanel.active || rootWindow.powerDialog.isOpen)
                return
            if (rootWindow.browserRuntimeActive && rootWindow.browserPageItem
                    && typeof rootWindow.browserPageItem.handleRightStick === "function") {
                rootWindow.browserPageItem.handleRightStick(x, y)
                return
            }
            if (rootWindow.currentView === "image" && rootWindow.imageViewerPage) {
                rootWindow.imageViewerPage.handleRightStick(x, y)
                return
            }
            if (rootWindow.currentView === "terminal" && rootWindow.terminalPage) {
                if (Math.abs(y) > 0.35)
                    rootWindow.terminalPage.moveDirection(0, y > 0 ? 1 : -1)
            }
        }
    }

    function webActionName(action) {
        switch (String(action).toUpperCase()) {
        case "UP": return "up"
        case "DOWN": return "down"
        case "LEFT": return "left"
        case "RIGHT": return "right"
        case "A": return "confirm"
        case "B": return "back"
        case "X": return "menu"
        case "Y": return "menu"
        default: return ""
        }
    }

    // -------------------------------------------------------------------------
    // 4. 集中式时钟心跳驱动 (前台让渡：窗口失焦或第三方全屏应用运行时暂停)
    // -------------------------------------------------------------------------
    readonly property bool externalAppForeground: inputModeController !== null
                                                  && inputModeController.hasExternalApp
                                                  && !inputModeController.overlayOpen
                                                  && !inputModeController.taskSwitcherOpen
                                                  && !inputModeController.promptVisible
    property var currentTime: new Date()
    Timer {
        id: clockTimer
        interval: 1000
        running: rootWindow.active && !taskSwitcherOverlay.isOpen && !rootWindow.externalAppForeground
        repeat: true
        onTriggered: {
            rootWindow.currentTime = new Date()
        }
    }
    onActiveChanged: {
        if (active)
            rootWindow.currentTime = new Date()
    }

    // -------------------------------------------------------------------------
    // 5. 顶层全局快捷键与安全退出控制
    // -------------------------------------------------------------------------
    // 全局返回唯一入口：Esc / 遥控器 Back。页面内部不再重复监听返回键。
    Shortcut {
        sequence: "Esc"
        enabled: !rootWindow.webRuntimeActive && !rootWindow.browserRuntimeActive
        onActivated: rootWindow.handleGlobalBack()
    }

    Shortcut {
        sequence: Qt.Key_Back
        enabled: !rootWindow.webRuntimeActive && !rootWindow.browserRuntimeActive
        onActivated: rootWindow.handleGlobalBack()
    }

    // 电视遥控器 Home 键：与手柄 Guide 键保持一致，直接回到 Shell 首页。
    Shortcut {
        sequence: "Home"
        enabled: !rootWindow.inputPanel.active && !rootWindow.settingsTextInputActive
        onActivated: {
            if (rootWindow.inputModeController) {
                if (rootWindow.inputModeController.hasExternalApp
                        || taskSwitcherOverlay.isOpen
                        || powerDialog.isOpen) {
                    rootWindow.inputModeController.returnToShell()
                } else {
                    rootWindow.inputModeController.hideCursorForShellTransition("shortcut_home")
                }
            }
            if (taskSwitcherOverlay.isOpen)
                taskSwitcherOverlay.isOpen = false
            if (powerDialog.isOpen)
                powerDialog.closeDialog()
            if (rootWindow.currentView !== "home")
                rootWindow.showHome()
            else
                homeView.focusDock()
        }
    }

    // 物理遥控器音量键（仅在纯 Rust evdev 输入守护进程未接管媒体键设备时启用，彻底杜绝双触发竞态；
    // 多任务浮层打开时由 TaskSwitcherOverlay.Keys.onPressed 独立接管并标记 event.accepted = true）。
    Shortcut {
        sequence: Qt.Key_VolumeUp
        enabled: !gamepadService.evdevHandlesMediaKeys && !taskSwitcherOverlay.isOpen
        onActivated: volumeOSD.volumeUp(5)
    }
    Shortcut {
        sequence: Qt.Key_VolumeDown
        enabled: !gamepadService.evdevHandlesMediaKeys && !taskSwitcherOverlay.isOpen
        onActivated: volumeOSD.volumeDown(5)
    }
    Shortcut {
        sequence: Qt.Key_VolumeMute
        enabled: !gamepadService.evdevHandlesMediaKeys && !taskSwitcherOverlay.isOpen
        onActivated: volumeOSD.toggleMute()
    }

    // 遥控器 / 电视媒体键：统一在 Shell 层裁决，网页与歌词舞台保持各自输入路由
    readonly property bool hardwareMediaKeysEnabled: !rootWindow.webRuntimeActive
                                                     && !rootWindow.browserRuntimeActive
                                                     && !rootWindow.inputPanel.active
                                                     && !rootWindow.settingsTextInputActive
                                                     && !powerDialog.isOpen

    function globalPlaybackTarget() {
        if (rootWindow.mediaOrchestrator
                && rootWindow.mediaOrchestrator.currentProviderId !== "")
            return rootWindow.mediaOrchestrator.currentProviderId
        if (rootWindow.currentView === "player")
            return "video"
        if (musicService.isPlaying)
            return "music"
        if (mediaService.playbackState !== "stopped")
            return "video"
        if (musicService.currentTrack)
            return "music"
        return "none"
    }

    function globalPlay() {
        if (rootWindow.mediaOrchestrator
                && rootWindow.mediaOrchestrator.currentProviderId !== "") {
            rootWindow.mediaOrchestrator.play()
            return
        }
        var target = rootWindow.globalPlaybackTarget()
        if (target === "video") {
            if (mediaService.playbackState === "paused")
                mediaService.resume()
        } else if (target === "music") {
            if (!musicService.isPlaying)
                musicService.play()
        }
    }

    function globalPause() {
        if (rootWindow.mediaOrchestrator
                && rootWindow.mediaOrchestrator.currentProviderId !== "") {
            rootWindow.mediaOrchestrator.pause()
            return
        }
        var target = rootWindow.globalPlaybackTarget()
        if (target === "video") {
            if (mediaService.playbackState === "playing")
                mediaService.pause()
        } else if (target === "music") {
            if (musicService.isPlaying)
                musicService.pause()
        }
    }

    function globalTogglePlayback() {
        if (rootWindow.mediaOrchestrator
                && rootWindow.mediaOrchestrator.currentProviderId !== "") {
            rootWindow.mediaOrchestrator.togglePlayPause()
            return
        }
        var target = rootWindow.globalPlaybackTarget()
        if (target === "video")
            mediaService.togglePlayPause()
        else if (target === "music")
            musicService.togglePlayPause()
    }

    function globalNext() {
        if (rootWindow.mediaOrchestrator
                && rootWindow.mediaOrchestrator.currentProviderId !== "") {
            rootWindow.mediaOrchestrator.next()
            return
        }
        if (rootWindow.globalPlaybackTarget() === "music")
            musicService.next()
        else if (rootWindow.globalPlaybackTarget() === "video" && videoPlayerPage)
            videoPlayerPage.seekBy(30)
    }

    function globalPrevious() {
        if (rootWindow.mediaOrchestrator
                && rootWindow.mediaOrchestrator.currentProviderId !== "") {
            rootWindow.mediaOrchestrator.previous()
            return
        }
        if (rootWindow.globalPlaybackTarget() === "music")
            musicService.previous()
        else if (rootWindow.globalPlaybackTarget() === "video" && videoPlayerPage)
            videoPlayerPage.seekBy(-30)
    }

    Shortcut {
        sequence: Qt.Key_MediaTogglePlayPause
        enabled: rootWindow.hardwareMediaKeysEnabled
        onActivated: rootWindow.globalTogglePlayback()
    }
    Shortcut {
        sequence: Qt.Key_MediaPlay
        enabled: rootWindow.hardwareMediaKeysEnabled
        onActivated: rootWindow.globalPlay()
    }
    Shortcut {
        sequence: Qt.Key_MediaPause
        enabled: rootWindow.hardwareMediaKeysEnabled
        onActivated: rootWindow.globalPause()
    }
    Shortcut {
        sequence: Qt.Key_MediaNext
        enabled: rootWindow.hardwareMediaKeysEnabled
        onActivated: rootWindow.globalNext()
    }
    Shortcut {
        sequence: Qt.Key_MediaPrevious
        enabled: rootWindow.hardwareMediaKeysEnabled
        onActivated: rootWindow.globalPrevious()
    }

    // 开发者快捷退出键 (Ctrl+Q)
    Shortcut {
        sequence: "Ctrl+Q"
        onActivated: {
            console.log("[Aetheris] 收到 Ctrl+Q 指令，安全退出大屏桌面。")
            rootWindow.requestSafeQuit()
        }
    }

    // 键盘辅助音量按键 (+ / - / m)
    Shortcut {
        sequence: "="
        enabled: !rootWindow.settingsTextInputActive && !rootWindow.inputPanel.active
                 && !rootWindow.webRuntimeActive && !rootWindow.browserRuntimeActive
                 && !taskSwitcherOverlay.isOpen
        onActivated: volumeOSD.volumeUp(5)
    }
    Shortcut {
        sequence: "+"
        enabled: !rootWindow.settingsTextInputActive && !rootWindow.inputPanel.active
                 && !rootWindow.webRuntimeActive && !rootWindow.browserRuntimeActive
                 && !taskSwitcherOverlay.isOpen
        onActivated: volumeOSD.volumeUp(5)
    }
    Shortcut {
        sequence: "-"
        enabled: !rootWindow.settingsTextInputActive && !rootWindow.inputPanel.active
                 && !rootWindow.webRuntimeActive && !rootWindow.browserRuntimeActive
                 && !taskSwitcherOverlay.isOpen
        onActivated: volumeOSD.volumeDown(5)
    }
    Shortcut {
        sequence: "M"
        enabled: !rootWindow.settingsTextInputActive && !rootWindow.inputPanel.active
                 && !rootWindow.webRuntimeActive
                 && !rootWindow.browserRuntimeActive
                 && !taskSwitcherOverlay.isOpen
        onActivated: volumeOSD.toggleMute()
    }

    function adjustVolumeFromExternal(delta) {
        var d = Number(delta || 0)
        if (d > 0) volumeOSD.volumeUp(d)
        else if (d < 0) volumeOSD.volumeDown(-d)
    }

    function toggleMuteFromExternal() {
        volumeOSD.toggleMute()
    }

    // 全局多任务快捷键：Alt+Tab / F2 / Meta+Tab（与 labwc/rc.xml 一致）。
    Shortcut {
        sequence: "Alt+Tab"
        onActivated: {
            if (rootWindow.inputPanel.active) return
            rootWindow.toggleTaskSwitcherFromExternal()
        }
    }

    Shortcut {
        sequence: "F2"
        onActivated: {
            if (rootWindow.inputPanel.active) return
            rootWindow.toggleTaskSwitcherFromExternal()
        }
    }

    Shortcut {
        sequence: "Meta+Tab"
        onActivated: {
            if (rootWindow.inputPanel.active) return
            rootWindow.toggleTaskSwitcherFromExternal()
        }
    }

    // 专用物理电源键（XF86PowerOff / PowerDown）：壳层外唯一直接打开电源菜单的快捷键。
    Shortcut {
        sequence: Qt.Key_PowerOff
        onActivated: rootWindow.showPowerDialog()
    }
    Shortcut {
        sequence: Qt.Key_PowerDown
        onActivated: rootWindow.showPowerDialog()
    }

    function showTaskSwitcher() {
        if (inputPanel.active) return
        if (powerDialog.isOpen) {
            powerDialog.closeDialog()
        }
        if (settingsPage && settingsPage.systemPanelActive)
            settingsPage.closeSystemPanels()
        if (fileManagerPage && fileManagerPage.webDavPanelActive)
            fileManagerPage.closeWebDavPanel()
        if (!taskSwitcherOverlay.isOpen) {
            rootWindow.dismissTransientPageOverlays()
            focusManager.pushOverlay()
        }
        if (!rootWindow.taskSwitcherLayerShellActive) {
            rootWindow.raise()
            rootWindow.requestActivate()
        }
        if (inputModeController) {
            inputModeController.setTaskSwitcherOpen(true)
        }
        taskSwitcherOverlay.openOverlay()
        if (rootWindow.taskSwitcherLayerShellActive) {
            Qt.callLater(function() {
                if (taskSwitcherOverlay.isOpen)
                    taskSwitcherOverlay.forceActiveFocus()
            })
        }
    }

    function toggleTaskSwitcherFromExternal() {
        if (inputPanel.active) return
        if (taskSwitcherOverlay.isOpen) {
            taskSwitcherOverlay.closeOverlay()
            return
        }
        rootWindow.showTaskSwitcher()
    }

    function restoreFocusAfterTaskSwitcher(skipExternalRestore) {
        rootWindow.currentTime = new Date()
        if (inputModeController && skipExternalRestore !== true)
            inputModeController.setTaskSwitcherOpen(false)
        focusManager.popOverlay()
    }

    function toggleSystemMenuFromExternal() {
        if (inputPanel.active) return
        if (taskSwitcherOverlay.isOpen) {
            taskSwitcherOverlay.isOpen = false
            rootWindow.restoreFocusAfterTaskSwitcher(false)
        }
        if (powerDialog.isOpen) {
            powerDialog.closeDialog()
            return
        }
        if (!rootWindow.powerMenuLayerShellActive) {
            rootWindow.raise()
            rootWindow.requestActivate()
        }
        rootWindow.showSystemMenu()
    }

    Timer {
        id: noticesAutoTimer
        interval: 900
        repeat: false
        onTriggered: {
            if (rootWindow.settingsPage)
                rootWindow.settingsPage.openNoticesPanel("")
        }
    }

    Timer {
        id: webDavAutoTimer
        interval: 900
        repeat: false
        onTriggered: {
            console.log("[WebDav] auto-open: invoking settingsPage.openWebDavPanel")
            if (rootWindow.settingsPage)
                rootWindow.settingsPage.openWebDavPanel()
        }
    }

    // -------------------------------------------------------------------------
    // 6. 顶层页面调度管理 (HomeView ↔ AppDrawerPage ↔ SettingsPage ↔ Media ↔ Files)
    // -------------------------------------------------------------------------
    property string currentView: (typeof InitialView !== "undefined"
                                  && InitialView !== ""
                                  && InitialView !== "web"
                                  && InitialView !== "home")
                                 ? InitialView : "home"

    function showHome(options) {
        options = options || {}
        var wasHome = (rootWindow.currentView === "home")
        if (wasHome) {
            // 页面重入 / 深度链接重复请求 Home：不重置用户当前位置
            var homePage = focusManager.pageFor("home")
            if (homePage && focusManager.ownsFocus(homePage))
                return
            focusManager.focusDefault("home")
            return
        }

        // 显式按 Home / Guide：回到根视图并清空返回栈，避免旧栈污染后续返回
        if (options.remember !== false)
            focusManager.rememberContext(rootWindow.currentView)
        if (options.clearHistory !== false)
            focusManager.clearHistory()
        rootWindow.currentView = "home"

        var ctx = (options.restore === false) ? null : focusManager.contexts["home"]
        if (ctx) {
            focusManager.restoreContext(ctx)
        } else {
            focusManager.focusDefault("home")
        }

        // 页面淡入淡出期间焦点可能尚未完成交接，在下一帧再次确认
        Qt.callLater(function() {
            if (rootWindow.currentView === "home" && !powerDialog.isOpen &&
                    !focusManager.ownsFocus(focusManager.pageFor("home")))
                focusManager.focusDefault("home")
        })
    }

    // 统一进入一个非 Home 视图：记录来源焦点，并落位到页面默认焦点。
    // options.recordHistory=false 用于初始化 / 外部恢复 / 显式替换。
    function enterView(viewName, options) {
        options = options || {}
        if (rootWindow.currentView === viewName) {
            // 同一页面重入：优先保持已有焦点；初始化直达视图或焦点已丢失时落默认焦点
            var samePage = focusManager.pageFor(viewName)
            if (options.restoreContext)
                focusManager.restoreContext(options.restoreContext)
            else if (options.clearHistory === true || !samePage || !focusManager.ownsFocus(samePage)) {
                focusManager.focusDefault(viewName)
                Qt.callLater(function() {
                    if (rootWindow.currentView === viewName && !powerDialog.isOpen)
                        focusManager.focusDefault(viewName)
                })
            }
            return
        }

        if (options.recordHistory !== false)
            focusManager.pushCurrentView(options.historyExtra || null)
        else if (focusManager.pageFor(rootWindow.currentView))
            focusManager.rememberContext(rootWindow.currentView)
        rootWindow.currentView = viewName

        if (options.restoreContext) {
            focusManager.restoreContext(options.restoreContext)
        } else {
            focusManager.focusDefault(viewName)
            Qt.callLater(function() {
                if (rootWindow.currentView === viewName && !powerDialog.isOpen)
                    focusManager.focusDefault(viewName)
            })
        }

        // 覆盖 200ms 转场动画：下一帧只做兜底确认，不覆盖已恢复的精确焦点
        Qt.callLater(function() {
            if (rootWindow.currentView !== viewName || powerDialog.isOpen) return
            var page = focusManager.pageFor(viewName)
            if (page && !focusManager.ownsFocus(page))
                focusManager.focusDefault(viewName)
        })
    }

    function showDrawer() {
        enterView("drawer")
    }

    // 系统设置是全局系统级页面：来源视图与焦点上下文由 FocusManager 历史栈保存
    property string previousViewBeforeSettings: "home"
    property var previousFocusBeforeSettings: null
    property bool resumeMediaAfterSettings: false

    function showSettings() {
        if (rootWindow.currentView !== "settings") {
            rootWindow.previousViewBeforeSettings = rootWindow.currentView
            rootWindow.resumeMediaAfterSettings = (rootWindow.currentView === "player" && mediaService.isPlaying)
            rootWindow.previousFocusBeforeSettings = focusManager.captureContext(rootWindow.currentView)
            // 从全屏播放器进入系统层时先暂停，避免设置界面与影片声音叠加
            if (rootWindow.resumeMediaAfterSettings)
                mediaService.pause()
        }
        enterView("settings", {
            historyExtra: rootWindow.resumeMediaAfterSettings ? { resumeMedia: true } : null
        })
    }

    function closeSettings() {
        rootWindow.previousViewBeforeSettings = "home"
        rootWindow.previousFocusBeforeSettings = null
        rootWindow.resumeMediaAfterSettings = false
        // FocusManager 历史条目中的 resumeMedia 会在 navigateBack 内恢复播放
        rootWindow.navigateBack()
    }

    function showMediaCenter() {
        enterView("media")
        if (mediaService && mediaService.nativeEngine && mediaService.nativeEngine.startInitialScanIfNeeded)
            mediaService.nativeEngine.startInitialScanIfNeeded()
    }

    property bool pendingMusicOpenLyrics: false
    property string pendingImagePath: ""
    property var pendingImageList: []

    function showMusic() {
        showMusicWithOptions(false)
    }

    function showMusicWithOptions(openLyrics) {
        var wantLyrics = (openLyrics === true)
        pendingMusicOpenLyrics = wantLyrics
        enterView("music")
        if (wantLyrics && musicPage && typeof musicPage.openLyrics === "function") {
            pendingMusicOpenLyrics = false
            musicPage.openLyrics()
        }
    }

    function showImageViewer(filePath, imageList) {
        pendingImagePath = String(filePath || "")
        pendingImageList = (imageList && imageList.length > 0) ? imageList.slice() : []
        enterView("image")
        if (imageViewerPage && pendingImagePath.length > 0) {
            var p = pendingImagePath
            var l = pendingImageList
            pendingImagePath = ""
            pendingImageList = []
            imageViewerPage.openImage(p, l)
        }
    }

    function showFileManager() {
        enterView("files")
    }

    function showTerminal() {
        enterView("terminal")
    }

    property string previousViewBeforePlayer: "media"

    function showPlayer() {
        if (rootWindow.currentView !== "player")
            rootWindow.previousViewBeforePlayer = rootWindow.currentView
        enterView("player")
        if (videoPlayerPage) videoPlayerPage.startPlayback()
    }

    // 统一返回：优先弹出 FocusManager 页面历史；没有历史时回 Home。
    // 页面内部的层级返回（弹窗 / 详情 / 侧栏）由页面 handleBack 自己先处理。
    function navigateBack() {
        if (powerDialog.isOpen) {
            powerDialog.closeDialog()
            return
        }

        var entry = focusManager.consumePrevious()
        if (!entry || !entry.view) {
            rootWindow.showHome({ clearHistory: false })
            return
        }

        if (rootWindow.currentView === "settings") {
            rootWindow.previousViewBeforeSettings = "home"
            rootWindow.previousFocusBeforeSettings = null
            rootWindow.resumeMediaAfterSettings = false
        }

        var ok = focusManager.restoreContext(entry.ctx)
        if (!ok) {
            rootWindow.currentView = entry.view
            focusManager.focusDefault(entry.view)
        }
        if (entry.resumeMedia)
            mediaService.resume()
    }

    function navigateToView(viewName, params, options) {
        options = options || {}
        if (inputPanel.active)
            inputPanel.close(false)
        console.log("[Main] 顶层视图路由分发: " + viewName)
        if (viewName === "home") showHome(options)
        else if (viewName === "media") enterView("media", options)
        else if (viewName === "music") enterView("music", options)
        else if (viewName === "player") {
            enterView("player", options)
            if (videoPlayerPage) videoPlayerPage.startPlayback()
        }
        else if (viewName === "image") {
            var imgPath = (params && params.path) ? String(params.path) : ""
            var imgList = (params && params.list) ? params.list : []
            if (imgPath.length > 0) showImageViewer(imgPath, imgList)
            else enterView("image", options)
        }
        else if (viewName === "files") enterView("files", options)
        else if (viewName === "terminal") enterView("terminal", options)
        else if (viewName === "drawer") enterView("drawer", options)
        else if (viewName === "settings") { if (options.restoreContext) enterView("settings", options); else showSettings() }
        else if (viewName === "web") {
            var target = (typeof InitialWebUrl !== "undefined") ? InitialWebUrl : "https://www.bing.com"
            rootWindow.openWeb(target)
        }
        else if (viewName === "browser") {
            var browserTarget = (typeof InitialBrowserUrl !== "undefined") ? InitialBrowserUrl : ""
            rootWindow.openBrowser(browserTarget)
        }
        else if (shellInterface._viewRegistry && shellInterface._viewRegistry.hasOwnProperty(viewName)) {
            showDynamicExtensionView(viewName, shellInterface._viewRegistry[viewName], params, options)
        }
        else NotificationCenter.showWarning("未知视图: " + viewName)
    }

    property string dynamicExtensionViewName: ""
    property var dynamicExtensionParams: ({})

    function showDynamicExtensionView(viewName, viewConfig, params, options) {
        options = options || {}
        if (rootWindow.currentView !== viewName && options.recordHistory !== false)
            focusManager.pushCurrentView()
        // Loader 只有一个 item：切换到另一个动态视图会销毁旧页面，必须注销旧焦点页
        if (rootWindow.dynamicExtensionViewName !== "" &&
                (rootWindow.dynamicExtensionViewName !== viewName ||
                 dynamicExtensionLoader.source.toString() !== viewConfig.url)) {
            focusManager.unregisterPage(rootWindow.dynamicExtensionViewName)
        }
        dynamicExtensionViewName = viewName
        dynamicExtensionParams = params || {}
        dynamicExtensionLoader.source = viewConfig.url
        rootWindow.currentView = viewName
        // Loader.item 可能异步就绪；onLoaded 中会注册并落位焦点
        if (dynamicExtensionLoader.item)
            focusManager.focusDefault(viewName)
    }

    // 动态扩展视图通过 FocusScope + Keys 处理键盘；手柄事件走独立信号，
    // 不会自动进入 QML 焦点链，因此这里提供统一的语义动作转发。
    // 扩展可选实现：handleGamepadAction(action) 或 handleDpadLeft/Right/Up/Down、
    // handleButtonA/X/Y、previousCategory/nextCategory、handleNavigation(dx, dy)。
    function dynamicExtensionItem() {
        if (rootWindow.currentView !== rootWindow.dynamicExtensionViewName)
            return null
        return dynamicExtensionLoader.item || null
    }

    function dispatchDynamicGamepad(action) {
        var item = rootWindow.dynamicExtensionItem()
        if (!item)
            return false

        var direct = {
            "left": "handleDpadLeft",
            "right": "handleDpadRight",
            "up": "handleDpadUp",
            "down": "handleDpadDown",
            "confirm": "handleButtonA",
            "menu": "handleButtonX",
            "buttonY": "handleButtonY",
            "previousTab": "previousCategory",
            "nextTab": "nextCategory"
        }
        var handler = direct[action]
        try {
            if (handler && typeof item[handler] === "function") {
                item[handler]()
                return true
            }
            if (typeof item.handleGamepadAction === "function") {
                var handled = item.handleGamepadAction(action)
                if (handled !== false)
                    return true
            }
            if (typeof item.handleNavigation === "function") {
                var dx = action === "left" ? -1 : (action === "right" ? 1 : 0)
                var dy = action === "up" ? -1 : (action === "down" ? 1 : 0)
                if (dx !== 0 || dy !== 0) {
                    item.handleNavigation(dx, dy)
                    return true
                }
            }
            if (action === "confirm" && typeof item.handleConfirm === "function") {
                item.handleConfirm()
                return true
            }
            if (action === "confirm" && typeof item.handleActivate === "function") {
                item.handleActivate()
                return true
            }
            if (action === "menu" && typeof item.handleMenu === "function") {
                item.handleMenu()
                return true
            }
        } catch (e) {
            console.warn("[Aetheris] 动态扩展手柄动作失败 (" + action + "): " + e)
        }
        return false
    }

    function routeSystemPanel(action) {
        // 文件应用内嵌的 WebDAV 面板与设置页系统面板互斥，共用同一输入路由层级。
        if (currentView === "files" && fileManagerPage && fileManagerPage.webDavPanelActive) {
            fileManagerPage.routeWebDav(action)
            return true
        }
        if (!settingsPage || !settingsPage.systemPanelActive)
            return false
        settingsPage.routeSystemPanel(action)
        return true
    }

    function showSystemMenu() {
        if (inputPanel.active) return
        // 系统菜单是更高层：先收起页面内嵌面板/瞬态层，避免菜单打开后
        // 这些面板仍截获 A/B/方向键。
        if (settingsPage && settingsPage.systemPanelActive) {
            settingsPage.closeSystemPanels()
        }
        if (fileManagerPage && fileManagerPage.webDavPanelActive)
            fileManagerPage.closeWebDavPanel()
        if (!powerDialog.isOpen) {
            // 全局系统菜单是更高层级：先关闭页面内的瞬态弹层，
            // 避免菜单关闭后焦点落回一个仍可见但已失去焦点的 Modal。
            rootWindow.dismissTransientPageOverlays()
            focusManager.pushOverlay()
        }
        if (inputModeController)
            inputModeController.setOverlayOpen(true)
        powerDialog.openDialog()
        if (rootWindow.powerMenuLayerShellActive) {
            Qt.callLater(function() {
                if (powerDialog.isOpen)
                    powerDialog.forceActiveFocus()
            })
        }
    }

    function dismissTransientPageOverlays() {
        if (rootWindow.currentView === "settings" && settingsPage && settingsPage.modalMode !== "") {
            settingsPage.closeModal()
        } else if (rootWindow.currentView === "music" && musicPage && musicPage.overlayOpen) {
            musicPage.closeOverlays()
        } else if (rootWindow.currentView === "media" && mediaCenterPage) {
            if (mediaCenterPage.isSubmenuOpen) mediaCenterPage.closeSubmenu()
            if (mediaCenterPage.isInfoModalOpen) mediaCenterPage.isInfoModalOpen = false
        } else if (rootWindow.currentView === "player" && videoPlayerPage && videoPlayerPage.drawerOpen) {
            videoPlayerPage.closeDrawer()
        } else if (rootWindow.currentView === "image" && imageViewerPage && imageViewerPage.infoOpen) {
            imageViewerPage.infoOpen = false
        }
    }

    function restoreFocusAfterSystemMenu() {
        if (inputModeController)
            inputModeController.setOverlayOpen(inputModePromptDialog.isOpen)
        focusManager.popOverlay()
    }

    // 兼容旧调用命名：系统菜单同时承担电源管理职责
    function showPowerDialog() {
        showSystemMenu()
    }

    // -------------------------------------------------------------------------
    // 7. 主视图 (HomeView)
    // -------------------------------------------------------------------------
    HomeView {
        id: homeView
        focusManager: rootWindow.focusManager
        anchors.fill: parent
        // 底部控制器提示栏占用独立安全区，页面内容不被覆盖。
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        theme: globalTheme
        appModel: rootWindow.appModel
        appService: rootWindow.appService
        mediaService: rootWindow.mediaService
        systemService: rootWindow.systemService
        activeProfile: rootWindow.activeProfile
        // 预览生命周期：主页不可见、窗口失焦、系统菜单或多任务切换器打开时立即暂停全屏视频与轮播定时器。
        shellWindow: rootWindow
        windowActive: rootWindow.active && !powerDialog.isOpen && !taskSwitcherOverlay.isOpen
        currentTime: rootWindow.currentTime
        focus: (rootWindow.currentView === "home" && !powerDialog.isOpen)
        visible: (rootWindow.currentView === "home")
        opacity: (rootWindow.currentView === "home") ? 1.0 : 0.0
        scale: 1.0
        transform: Scale {
            id: homeRevealScale
            origin.x: homeView.width / 2
            origin.y: homeView.height / 2
            xScale: rootWindow.coldBootRevealActive ? 1.02 : 1.0
            yScale: rootWindow.coldBootRevealActive ? 1.02 : 1.0
        }

        onAppLaunched: function(appId, title) {
            console.log("[Aetheris] 主页响应启动应用: " + title + " (" + appId + ")")
        }

        onBrowseRequested: function(url) {
            rootWindow.openBrowser(url)
        }

        onActionTriggered: function(actionName) {
            console.log("[Aetheris] 主页触发看板动作: " + actionName)
        }

        onOpenDrawerRequested: {
            console.log("[Aetheris] 用户请求打开全屏应用库。")
            rootWindow.showDrawer()
        }

        onOpenSettingsRequested: {
            console.log("[Aetheris] 用户请求打开原生大屏系统设置。")
            rootWindow.showSettings()
        }

        onOpenMediaRequested: {
            console.log("[Aetheris] 用户请求打开影视。")
            rootWindow.showMediaCenter()
        }

        onOpenMusicRequested: {
            console.log("[Aetheris] 用户请求打开音乐。")
            rootWindow.showMusic()
        }

        onOpenFilesRequested: {
            console.log("[Aetheris] 用户请求打开文件。")
            rootWindow.showFileManager()
        }

        onOpenPlayerRequested: {
            console.log("[Aetheris] 用户从顶部指示胶囊请求直达全屏内置播放器。")
            rootWindow.showPlayer()
        }
    }

    // -------------------------------------------------------------------------
    // 8. 全屏应用库视图 (AppDrawerPage - 按需 Loader)
    // -------------------------------------------------------------------------
    Loader {
        id: appDrawerLoader
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        active: rootWindow.currentView === "drawer"
        visible: active
        focus: (active && !powerDialog.isOpen)
        sourceComponent: Component {
            AppDrawerPage {
                focusManager: rootWindow.focusManager
                theme: globalTheme
                appService: rootWindow.appService
                currentTime: rootWindow.currentTime
                focus: (rootWindow.currentView === "drawer" && !powerDialog.isOpen)
                NumberAnimation on opacity {
                    from: 0.0; to: 1.0
                    duration: 110; easing.type: Easing.OutCubic
                }

                onBackRequested: {
                    console.log("[Aetheris] 从应用库返回来源视图。")
                    rootWindow.navigateBack()
                }
                onAppLaunched: function(appId, title) {
                    console.log("[Aetheris] 应用库成功拉起外部应用: " + title + " (" + appId + ")")
                }
                onBrowseRequested: function(url) {
                    rootWindow.openBrowser(url)
                }
                onOpenTerminalRequested: {
                    rootWindow.showTerminal()
                }
            }
        }
        onLoaded: {
            if (item) {
                focusManager.registerPage("drawer", item)
                if (rootWindow.currentView === "drawer" && !powerDialog.isOpen)
                    focusManager.focusDefault("drawer")
            }
        }
        onItemChanged: {
            if (!item) focusManager.unregisterPage("drawer", true)
        }
    }

    // -------------------------------------------------------------------------
    // 9. 大屏系统设置视图 (SettingsPage - 按需 Loader)
    // -------------------------------------------------------------------------
    Loader {
        id: settingsLoader
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        active: rootWindow.currentView === "settings"
        visible: active
        focus: (active && !powerDialog.isOpen)
        sourceComponent: Component {
            SettingsPage {
                focusManager: rootWindow.focusManager
                theme: globalTheme
                inputService: rootWindow.inputService
                gamepadService: rootWindow.gamepadService
                inputModeController: rootWindow.inputModeController
                currentTime: rootWindow.currentTime
                systemService: rootWindow.systemService
                profileIdHint: rootWindow.activeProfile ? String(rootWindow.activeProfile.id) : ""
                appService: rootWindow.appService
                mediaService: rootWindow.mediaService
                focus: (rootWindow.currentView === "settings" && !powerDialog.isOpen)
                NumberAnimation on opacity {
                    from: 0.0; to: 1.0
                    duration: 110; easing.type: Easing.OutCubic
                }

                onBackRequested: {
                    console.log("[Aetheris] 从系统设置返回来源视图: " + rootWindow.previousViewBeforeSettings)
                    rootWindow.closeSettings()
                }
                onPowerDialogRequested: {
                    rootWindow.showSystemMenu()
                }
                onToastRequested: function(msg) {
                    NotificationCenter.showFromPage(msg)
                }
                onTextInputModeChanged: function(active) {
                    rootWindow.settingsTextInputActive = active
                }
            }
        }
        onLoaded: {
            if (item) {
                focusManager.registerPage("settings", item)
                if (rootWindow.currentView === "settings" && !powerDialog.isOpen)
                    focusManager.focusDefault("settings")
            }
        }
        onItemChanged: {
            if (!item) {
                rootWindow.settingsTextInputActive = false
                focusManager.unregisterPage("settings", true)
            }
        }
    }

    // -------------------------------------------------------------------------
    // 9.1 大屏影视系统软件视图 (MediaCenterPage - 按需 Loader)
    // -------------------------------------------------------------------------
    Loader {
        id: mediaCenterLoader
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        active: rootWindow.currentView === "media"
        visible: active
        focus: (active && !powerDialog.isOpen)
        sourceComponent: Component {
            MediaCenterPage {
                focusManager: rootWindow.focusManager
                theme: globalTheme
                mediaService: rootWindow.mediaService
                shellInterface: rootWindow.shellInterface
                systemService: rootWindow.systemService
                currentTime: rootWindow.currentTime
                focus: (rootWindow.currentView === "media" && !powerDialog.isOpen)
                layer.enabled: false
                NumberAnimation on opacity {
                    from: 0.0; to: 1.0
                    duration: 110; easing.type: Easing.OutCubic
                }

                onBackRequested: {
                    console.log("[Aetheris] 从影视返回来源视图。")
                    rootWindow.navigateBack()
                }
                onToastRequested: function(msg) {
                    NotificationCenter.showFromPage(msg)
                }
            }
        }
        onLoaded: {
            if (item) {
                focusManager.registerPage("media", item)
                if (rootWindow.currentView === "media" && !powerDialog.isOpen)
                    focusManager.focusDefault("media")
            }
        }
        onItemChanged: {
            if (!item) focusManager.unregisterPage("media", true)
        }
    }

    // -------------------------------------------------------------------------
    // 9.2 大屏音乐系统软件视图 (MusicPage - 按需 Loader；播控由 Rust/C++ 服务保活)
    // -------------------------------------------------------------------------
    Loader {
        id: musicLoader
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        active: rootWindow.currentView === "music"
        visible: active
        focus: (active && !powerDialog.isOpen)
        sourceComponent: Component {
            MusicPage {
                focusManager: rootWindow.focusManager
                theme: globalTheme
                inputService: rootWindow.inputService
                musicService: rootWindow.musicService
                shellInterface: rootWindow.shellInterface
                systemService: rootWindow.systemService
                currentTime: rootWindow.currentTime
                focus: (rootWindow.currentView === "music" && !powerDialog.isOpen)
                layer.enabled: false
                NumberAnimation on opacity {
                    from: 0.0; to: 1.0
                    duration: 110; easing.type: Easing.OutCubic
                }

                onBackRequested: {
                    console.log("[Aetheris] 从音乐返回来源视图。")
                    rootWindow.navigateBack()
                }
                onToastRequested: function(msg) {
                    NotificationCenter.showFromPage(msg)
                }
                onTextInputModeChanged: function(active) {
                    rootWindow.settingsTextInputActive = active
                }
            }
        }
        onLoaded: {
            if (item) {
                focusManager.registerPage("music", item)
                if (rootWindow.currentView === "music" && !powerDialog.isOpen)
                    focusManager.focusDefault("music")
                if (rootWindow.pendingMusicOpenLyrics && typeof item.openLyrics === "function") {
                    rootWindow.pendingMusicOpenLyrics = false
                    item.openLyrics()
                }
            }
        }
        onItemChanged: {
            if (!item) {
                rootWindow.settingsTextInputActive = false
                focusManager.unregisterPage("music", true)
            }
        }
    }

    // -------------------------------------------------------------------------
    // 9.3 大屏文件系统软件视图 (FileManagerPage - 按需 Loader)
    // -------------------------------------------------------------------------
    Loader {
        id: fileManagerLoader
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        active: rootWindow.currentView === "files"
        visible: active
        focus: (active && !powerDialog.isOpen)
        sourceComponent: Component {
            FileManagerPage {
                focusManager: rootWindow.focusManager
                theme: globalTheme
                fileService: rootWindow.fileService
                shellInterface: rootWindow.shellInterface
                mediaService: rootWindow.mediaService
                currentTime: rootWindow.currentTime
                inputService: rootWindow.inputService
                systemService: rootWindow.systemService
                profileHint: rootWindow.activeProfile ? String(rootWindow.activeProfile.id) : ""
                webDavBackend: (typeof NativeWebDav !== "undefined") ? NativeWebDav : null
                focus: (rootWindow.currentView === "files" && !powerDialog.isOpen)
                NumberAnimation on opacity {
                    from: 0.0; to: 1.0
                    duration: 110; easing.type: Easing.OutCubic
                }

                onBackRequested: {
                    console.log("[Aetheris] 从文件返回来源视图。")
                    rootWindow.navigateBack()
                }
                onToastRequested: function(msg) {
                    NotificationCenter.showFromPage(msg)
                }
            }
        }
        onLoaded: {
            if (item) {
                focusManager.registerPage("files", item)
                if (rootWindow.currentView === "files" && !powerDialog.isOpen)
                    focusManager.focusDefault("files")
            }
        }
        onItemChanged: {
            if (!item) focusManager.unregisterPage("files", true)
        }
    }

    // -------------------------------------------------------------------------
    // 9.4 大屏内置电影全屏播放器 (VideoPlayerPage - 按需 Loader；断点由 C++ 持有)
    // -------------------------------------------------------------------------
    Loader {
        id: videoPlayerLoader
        anchors.fill: parent
        active: rootWindow.currentView === "player"
        visible: active
        focus: (active && !powerDialog.isOpen)
        sourceComponent: Component {
            VideoPlayerPage {
                focusManager: rootWindow.focusManager
                theme: globalTheme
                mediaService: rootWindow.mediaService
                shellInterface: rootWindow.shellInterface
                systemService: rootWindow.systemService
                currentTime: rootWindow.currentTime
                bottomActionBarInset: rootWindow.actionBarReservedBottom
                focus: (rootWindow.currentView === "player" && !powerDialog.isOpen)
                NumberAnimation on opacity {
                    from: 0.0; to: 1.0
                    duration: 110; easing.type: Easing.OutCubic
                }

                onBackRequested: {
                    console.log("[Aetheris] 从内置播放器返回上级视图。")
                    rootWindow.navigateBack()
                }
                onToastRequested: function(msg) {
                    NotificationCenter.showFromPage(msg)
                }
            }
        }
        onLoaded: {
            if (item) {
                focusManager.registerPage("player", item)
                if (rootWindow.currentView === "player" && !powerDialog.isOpen)
                    focusManager.focusDefault("player")
            }
        }
        onItemChanged: {
            if (!item) focusManager.unregisterPage("player", true)
        }
    }

    // -------------------------------------------------------------------------
    // 9.42 大屏内置图片浏览器 (ImageViewerPage - 按需 Loader)
    // -------------------------------------------------------------------------
    Loader {
        id: imageViewerLoader
        anchors.fill: parent
        active: rootWindow.currentView === "image"
        visible: active
        focus: (active && !powerDialog.isOpen)
        sourceComponent: Component {
            ImageViewerPage {
                focusManager: rootWindow.focusManager
                theme: globalTheme
                nativeBridge: (typeof NativeSystemAppsBridge !== "undefined") ? NativeSystemAppsBridge : null
                systemService: rootWindow.systemService
                currentTime: rootWindow.currentTime
                bottomActionBarInset: rootWindow.actionBarReservedBottom
                focus: (rootWindow.currentView === "image" && !powerDialog.isOpen)
                NumberAnimation on opacity {
                    from: 0.0; to: 1.0
                    duration: 110; easing.type: Easing.OutCubic
                }

                onBackRequested: {
                    console.log("[Aetheris] 从图片浏览器返回上级视图。")
                    rootWindow.navigateBack()
                }
                onToastRequested: function(msg) {
                    NotificationCenter.showFromPage(msg)
                }
            }
        }
        onLoaded: {
            if (item) {
                focusManager.registerPage("image", item)
                if (rootWindow.pendingImagePath.length > 0) {
                    var p = rootWindow.pendingImagePath
                    var l = rootWindow.pendingImageList
                    rootWindow.pendingImagePath = ""
                    rootWindow.pendingImageList = []
                    item.openImage(p, l)
                } else if (rootWindow.currentView === "image" && !powerDialog.isOpen) {
                    focusManager.focusDefault("image")
                }
            }
        }
        onItemChanged: {
            if (!item) focusManager.unregisterPage("image", true)
        }
    }

    // -------------------------------------------------------------------------
    // 9.45 内置终端视图 (TerminalPage - 按需 Loader，关闭立即销毁释放 PTY)
    // -------------------------------------------------------------------------
    Loader {
        id: terminalLoader
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        active: rootWindow.currentView === "terminal"
        visible: active
        focus: (active && !powerDialog.isOpen)
        sourceComponent: Component {
            TerminalPage {
                focusManager: rootWindow.focusManager
                theme: globalTheme
                inputService: rootWindow.inputService
                systemService: rootWindow.systemService
                currentTime: rootWindow.currentTime
                focus: (rootWindow.currentView === "terminal" && !powerDialog.isOpen)
                NumberAnimation on opacity {
                    from: 0.0; to: 1.0
                    duration: 110; easing.type: Easing.OutCubic
                }

                onBackRequested: {
                    console.log("[Aetheris] 从终端返回来源视图。")
                    rootWindow.navigateBack()
                }
                onToastRequested: function(msg) {
                    NotificationCenter.showFromPage(msg)
                }
                onTextInputModeChanged: function(active) {
                    rootWindow.settingsTextInputActive = active
                }
            }
        }
        onLoaded: {
            if (item) {
                focusManager.registerPage("terminal", item)
                if (rootWindow.currentView === "terminal" && !powerDialog.isOpen)
                    focusManager.focusDefault("terminal")
            }
        }
        onItemChanged: {
            if (!item) {
                rootWindow.settingsTextInputActive = false
                focusManager.unregisterPage("terminal", true)
            }
        }
    }

    // -------------------------------------------------------------------------
    // 9.5 动态扩展应用视图载入器 (Dynamic View Extension Loader - Extensibility Architecture)
    // -------------------------------------------------------------------------
    Loader {
        id: dynamicExtensionLoader
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        visible: (opacity > 0.0)
        opacity: (rootWindow.currentView === rootWindow.dynamicExtensionViewName) ? 1.0 : 0.0
        scale: (rootWindow.currentView === rootWindow.dynamicExtensionViewName) ? 1.0 : 0.96

        Behavior on opacity {
            NumberAnimation { duration: globalTheme.animDurationNormal; easing.type: Easing.OutCubic }
        }
        Behavior on scale {
            NumberAnimation { duration: globalTheme.animDurationNormal; easing.type: Easing.OutCubic }
        }

        onLoaded: {
            if (item) {
                if (item.hasOwnProperty("theme")) item.theme = globalTheme
                if (item.hasOwnProperty("shellInterface")) item.shellInterface = rootWindow.shellInterface
                if (item.hasOwnProperty("systemService")) item.systemService = rootWindow.systemService
                if (item.hasOwnProperty("params")) item.params = rootWindow.dynamicExtensionParams
                if (item.hasOwnProperty("backRequested")) {
                    item.backRequested.connect(function() {
                        rootWindow.navigateBack()
                    })
                }
                if (item.hasOwnProperty("toastRequested")) {
                    item.toastRequested.connect(function(msg) {
                        NotificationCenter.showFromPage(msg)
                    })
                }
                // 动态扩展同样纳入统一焦点管理
                focusManager.registerPage(rootWindow.dynamicExtensionViewName, item)
                if (rootWindow.currentView === rootWindow.dynamicExtensionViewName && !powerDialog.isOpen)
                    focusManager.focusDefault(rootWindow.dynamicExtensionViewName)
            }
        }
    }

    // -------------------------------------------------------------------------
    // 9.6 大屏统一网页运行视图 (WebViewPage - 内置 WebView 运行时)
    // -------------------------------------------------------------------------
    // 说明：WebViewPage 依赖 Qt WebEngine，使用动态创建方式挂载；
    // 未安装 WebEngine 的构建不会因为缺失 import 而影响 Shell 启动。
    Item {
        id: webHost
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        visible: (opacity > 0.0)
        opacity: (rootWindow.currentView === "web") ? 1.0 : 0.0
        focus: (rootWindow.currentView === "web" && !powerDialog.isOpen && !inputPanel.active)

        Behavior on opacity {
            NumberAnimation { duration: globalTheme.animDurationNormal; easing.type: Easing.OutCubic }
        }
    }

    property var webPageItem: null
    readonly property bool webRuntimeSupported: (typeof WebRuntimeAvailable !== "undefined" && WebRuntimeAvailable)
    readonly property bool webRuntimeActive: (rootWindow.currentView === "web"
                                              && rootWindow.webPageItem !== null
                                              && rootWindow.webPageItem !== undefined)

    function ensureWebPage() {
        if (rootWindow.webPageItem)
            return rootWindow.webPageItem
        if (!rootWindow.webRuntimeSupported)
            return null

        var component = Qt.createComponent("qml/web/WebViewPage.qml")
        if (component.status !== Component.Ready) {
            console.warn("[Aetheris] WebView 页面创建失败: " + component.errorString())
            return null
        }

        var page = component.createObject(webHost, {
            "theme": globalTheme,
            "inputService": inputService,
            "focusManager": focusManager,
            "shellWindow": rootWindow
        })
        if (!page) {
            console.warn("[Aetheris] WebView 页面实例化失败")
            return null
        }

        // 动态创建的页面不会自动继承尺寸，必须显式绑定到宿主容器
        page.width = Qt.binding(function() { return webHost.width })
        page.height = Qt.binding(function() { return webHost.height })
        page.active = Qt.binding(function() {
            return rootWindow.currentView === "web" && !powerDialog.isOpen
        })
        page.exitRequested.connect(function() {
            console.log("[Aetheris] 网页视图请求退出，恢复 Shell 焦点。")
            rootWindow.closeWebView()
        })
        page.statusMessage.connect(function(message) {
            NotificationCenter.showFromPage(message)
        })

        rootWindow.webPageItem = page
        focusManager.registerPage("web", page)
        rootWindow.syncWebRouter()
        return page
    }

    function openWeb(targetUrl) {
        var target = (targetUrl && String(targetUrl) !== "") ? String(targetUrl)
                                                            : "https://www.bing.com"
        var page = rootWindow.ensureWebPage()
        if (!page) {
            console.warn("[Aetheris] 内置网页运行时不可用（构建未启用 Qt WebEngine）")
            NotificationCenter.showWarning("当前构建未启用内置网页运行时")
            return false
        }

        if (rootWindow.currentView !== "web")
            rootWindow.enterView("web")
        else if (!focusManager.ownsFocus(page))
            focusManager.focusDefault("web")

        page.openUrl(target)
        rootWindow.syncWebRouter()
        return true
    }

    function closeWebView() {
        if (rootWindow.currentView !== "web")
            return
        console.info("[Aetheris] 退出网页视图，恢复 Shell 焦点。")
        rootWindow.navigateBack()
    }

    // WebView 按键路由：只有网页视图真正持有焦点时才接管输入
    function syncWebRouter() {
        if (typeof NativeWebInputRouter === "undefined")
            return

        NativeWebInputRouter.contextMenuEnabled = rootWindow.browserRuntimeActive
        NativeWebInputRouter.browserKeyEnabled = rootWindow.browserRuntimeActive
        NativeWebInputRouter.browserKeyTarget = rootWindow.browserRuntimeActive
                                                  ? rootWindow.browserPageItem : null

        // 歌词舞台优先：复用同一输入路由器，在窗口层统一裁决按键，
        // 网页（WebEngine）无法抢走 Shell 的全局输入。

        if (rootWindow.browserRuntimeActive && rootWindow.browserPageItem) {
            var bp = rootWindow.browserPageItem
            NativeWebInputRouter.active = (bp.webFocusActive === true)
            NativeWebInputRouter.controller = bp.activeTabInputController
            NativeWebInputRouter.focusScopeItem = bp.activeTabFocusItem
            return
        }

        var page = rootWindow.webRuntimeActive ? rootWindow.webPageItem : null
        NativeWebInputRouter.active = rootWindow.webRuntimeActive
        NativeWebInputRouter.controller = page ? page.inputController : null
        NativeWebInputRouter.focusScopeItem = page ? page.focusItem : null
    }

    // -------------------------------------------------------------------------
    // 9.65 Aetheris Browser 系统浏览器视图
    // -------------------------------------------------------------------------
    // 与旧 WebViewPage（单页运行）并存：浏览器入口使用本视图，歌词/测试路径继续
    // 使用原有 web 视图，互不破坏。BrowserPage 依赖 WebEngine，动态创建。
    Item {
        id: browserHost
        anchors.fill: parent
        anchors.bottomMargin: rootWindow.actionBarReservedBottom
        visible: (opacity > 0.0)
        opacity: (rootWindow.currentView === "browser") ? 1.0 : 0.0
        focus: (rootWindow.currentView === "browser" && !powerDialog.isOpen && !inputPanel.active)

        Behavior on opacity {
            NumberAnimation { duration: globalTheme.animDurationNormal; easing.type: Easing.OutCubic }
        }
    }

    property var browserPageItem: null
    readonly property bool browserRuntimeSupported: (typeof WebRuntimeAvailable !== "undefined" && WebRuntimeAvailable)
    readonly property bool browserRuntimeActive: (rootWindow.currentView === "browser"
                                                  && rootWindow.browserPageItem !== null
                                                  && rootWindow.browserPageItem !== undefined)

    function ensureBrowserPage() {
        if (rootWindow.browserPageItem)
            return rootWindow.browserPageItem
        if (!rootWindow.browserRuntimeSupported)
            return null

        var component = Qt.createComponent("qml/browser/BrowserPage.qml")
        if (component.status !== Component.Ready) {
            console.warn("[Aetheris] Browser 页面创建失败: " + component.errorString())
            return null
        }

        var page = component.createObject(browserHost, {
            "theme": globalTheme,
            "browser": (typeof NativeBrowserService !== "undefined") ? NativeBrowserService : null,
            "inputService": inputService,
            "focusManager": focusManager,
            "shellWindow": rootWindow,
            "systemService": systemService,
            "startUrl": (typeof InitialBrowserUrl !== "undefined") ? InitialBrowserUrl : "",
            "startPrivate": (typeof InitialBrowserPrivate !== "undefined" && InitialBrowserPrivate)
        })
        if (!page) {
            console.warn("[Aetheris] Browser 页面实例化失败")
            return null
        }

        page.width = Qt.binding(function() { return browserHost.width })
        page.height = Qt.binding(function() { return browserHost.height })
        page.active = Qt.binding(function() {
            return rootWindow.currentView === "browser" && !powerDialog.isOpen
        })
        page.exitRequested.connect(function() {
            console.info("[Aetheris] 浏览器请求退出，恢复 Shell 焦点。")
            rootWindow.closeBrowser()
        })
        page.toastRequested.connect(function(message) {
            NotificationCenter.showFromPage(message)
        })
        page.routerStateChanged.connect(rootWindow.syncWebRouter)

        rootWindow.browserPageItem = page
        focusManager.registerPage("browser", page)
        rootWindow.syncWebRouter()
        return page
    }

    function openBrowser(targetUrl) {
        var createdNow = (rootWindow.browserPageItem === null
                          || rootWindow.browserPageItem === undefined)
        var page = rootWindow.ensureBrowserPage()
        if (!page) {
            console.warn("[Aetheris] 系统浏览器不可用（构建未启用 Qt WebEngine）")
            NotificationCenter.showWarning("当前构建未启用系统浏览器内核")
            return false
        }

        if (rootWindow.currentView !== "browser")
            rootWindow.enterView("browser")
        else if (!focusManager.ownsFocus(page))
            focusManager.focusDefault("browser")

        // 首次创建时 startUrl 已由 BrowserPage 自行打开，避免同一深链接开两个标签。
        if (targetUrl && String(targetUrl) !== ""
                && !(createdNow && String(targetUrl) === String(page.startUrl)))
            page.openExternalUrl(String(targetUrl))

        rootWindow.syncWebRouter()
        console.info("[Aetheris] 打开 Aetheris Browser: " + (targetUrl || "首页")
                     + " view=" + rootWindow.currentView
                     + " pageActive=" + page.active
                     + " power=" + powerDialog.isOpen)
        return true
    }

    function closeBrowser() {
        if (rootWindow.currentView !== "browser")
            return
        console.info("[Aetheris] 退出系统浏览器，恢复 Shell 焦点。")
        rootWindow.navigateBack()
    }

    // -------------------------------------------------------------------------
    // 10. 大屏全局独立音量悬浮条 (VolumeOSD + Wayland layer-shell 窗口)
    // -------------------------------------------------------------------------
    function syncVolumeOSDHost() {
        if (!volumeOSD || !volumeOSDWindow)
            return
        if (rootWindow.volumeOsdLayerShellActive) {
            volumeOSD.parent = volumeOSDWindow.contentRoot
            volumeOSD.hostedInLayerShell = true
            if (rootWindow.inputModeController) {
                rootWindow.inputModeController.setVolumeOsdMargins(
                    globalTheme.safeMarginV + Math.round(62 * globalTheme.uiScale),
                    globalTheme.safeMarginH)
                rootWindow.inputModeController.setVolumeOsdVisible(volumeOSD.visible)
            }
        } else {
            volumeOSD.hostedInLayerShell = false
            volumeOSD.parent = rootWindow.contentItem
        }
    }

    VolumeOSDWindow {
        id: volumeOSDWindow
        theme: globalTheme
        osdWidth: Math.round(286 * globalTheme.uiScale)
        osdHeight: Math.round(54 * globalTheme.uiScale)
        Component.onCompleted: {
            if (rootWindow.inputModeController) {
                rootWindow.inputModeController.setVolumeOsdMargins(
                    globalTheme.safeMarginV + Math.round(62 * globalTheme.uiScale),
                    globalTheme.safeMarginH)
                rootWindow.inputModeController.attachVolumeOSDWindow(volumeOSDWindow)
            }
            rootWindow.syncVolumeOSDHost()
        }
    }

    onVolumeOsdLayerShellActiveChanged: rootWindow.syncVolumeOSDHost()

    VolumeOSD {
        id: volumeOSD
        theme: globalTheme
        hostedInLayerShell: rootWindow.volumeOsdLayerShellActive
        systemService: rootWindow.systemService
        onVisibleChanged: {
            if (rootWindow.inputModeController && rootWindow.volumeOsdLayerShellActive)
                rootWindow.inputModeController.setVolumeOsdVisible(volumeOSD.visible)
        }
    }

    // -------------------------------------------------------------------------
    // 10.1 全局通知覆盖层（与页面生命周期解耦）
    // -------------------------------------------------------------------------
    NotificationOverlay {
        id: notificationOverlay
        theme: globalTheme
        avoidTopRightOsd: volumeOSD.visible
        osdReservedHeight: volumeOSD.height
    }

    // -------------------------------------------------------------------------
    // 10.x 底部控制器提示栏：设备类型 + 当前层级真实操作
    // -------------------------------------------------------------------------
    // 动态判断当前活跃设备是否已绑定指定语义动作（用于自动显隐冗余软件按钮）
    function inputHasKey(actionId) {
        var dev = rootWindow.effectiveActionBarDevice
        if (dev === "unknown") dev = "keyboard_mouse"
        return gamepadService.hasBinding(dev, actionId)
    }

    readonly property var controllerActions: {
        if (taskSwitcherOverlay.isOpen)
            return taskSwitcherOverlay.actionBarActions
        if (inputModePromptDialog.isOpen)
            return [
                { id: "confirm", label: "确认选择", enabled: true },
                { id: "back", label: "保持直通", enabled: true }
            ]
        if (powerDialog.isOpen)
            return [
                { id: "confirm", label: "确认", enabled: true },
                { id: "back", label: "取消", enabled: true }
            ]
        if (inputPanel.active)
            return [
                { id: "confirm", label: "输入", enabled: true },
                { id: "back", label: "关闭键盘", enabled: true }
            ]
        if (inputModeController && (inputModeController.actionBarMode === "pointer" || inputModeController.actionBarMode === "app_mapped")) {
            var bs = String(inputModeController.activeBackStrategy || "escape")
            var isHistoryBack = (bs === "alt_left" || bs === "xf86_back")
            var backHintLabel = isHistoryBack ? "后退" : "返回"
            var backKbd = (bs === "alt_left") ? "Alt+←" : ((bs === "xf86_back") ? "Back" : "Esc")
            var isPtr = inputModeController.actionBarMode === "pointer"
            var mappedList = []
            if (isPtr) {
                mappedList.push({ id: "move", label: "移动", gamepad: "LS", remote: "DPAD", kbd: "鼠标", kbdLabel: "点击/滑动", enabled: true })
                mappedList.push({ id: "scroll", label: "滚轮", gamepad: "RS", remote: "", kbd: "", enabled: true })
            }
            mappedList.push({ id: "click", label: isPtr ? "左键" : "确认", enabled: true })
            mappedList.push({ id: "back", label: backHintLabel, kbd: backKbd, kbdLabel: backHintLabel, enabled: true })
            if (isPtr)
                mappedList.push({ id: "rightClick", label: "右键", gamepad: "X", remote: "", kbd: "", enabled: true })
            mappedList.push({ id: "multitask", label: "多任务", enabled: true })
            return mappedList
        }
        // 浏览器内置防闪烁 BrowserKeyHints，系统层让出底部高度避免双提示栏
        if (rootWindow.currentView === "browser")
            return []
        var page = focusManager.currentPage()
        var pageActions = (page && page.actionBarActions !== undefined)
                ? page.actionBarActions : []
        var merged = pageActions.slice()
        var hasMultitask = false
        for (var i = 0; i < merged.length; ++i) {
            var aid = String(merged[i].id)
            if (aid === "multitask" || aid === "system") {
                hasMultitask = true
                break
            }
        }
        if (!hasMultitask)
            merged.push({ id: "multitask", label: "多任务", enabled: true })
        return merged
    }

    // 底部控制器提示栏防闪烁迟滞：默认键鼠；
    // 切至手柄/遥控器立即生效；切回键鼠使用 150ms 短防抖，避免手柄提示残留与布局闪烁。
    property string effectiveActionBarDevice: "keyboard_mouse"

    Timer {
        id: deviceSwitchDebounceTimer
        interval: 150
        repeat: false
        onTriggered: {
            var target = gamepadService.activeDeviceType
            if (target === "unknown" || target === "")
                target = "keyboard_mouse"
            if (rootWindow.effectiveActionBarDevice !== target)
                rootWindow.effectiveActionBarDevice = target
        }
    }

    Connections {
        target: gamepadService
        function onActiveDeviceChanged() {
            var next = gamepadService.activeDeviceType
            if (next === "unknown" || next === "")
                next = "keyboard_mouse"
            if (next === rootWindow.effectiveActionBarDevice) {
                deviceSwitchDebounceTimer.stop()
                return
            }
            if (next === "gamepad" || next === "remote") {
                deviceSwitchDebounceTimer.stop()
                rootWindow.effectiveActionBarDevice = next
            } else if ((next === "keyboard_mouse" || next === "keyboardMouse")
                       && (rootWindow.effectiveActionBarDevice === "gamepad"
                           || rootWindow.effectiveActionBarDevice === "remote")) {
                deviceSwitchDebounceTimer.restart()
            } else {
                deviceSwitchDebounceTimer.stop()
                rootWindow.effectiveActionBarDevice = next
            }
        }
    }

    ActionBarWindow {
        id: actionBarWindow
        theme: globalTheme
        deviceType: rootWindow.effectiveActionBarDevice
        swapAb: gamepadService.swapAb
        effectiveBindings: gamepadService.effectiveBindings
        actions: rootWindow.controllerActions
        modeBadge: {
            if (!rootWindow.inputModeController) return ""
            if (rootWindow.effectiveActionBarDevice === "keyboard_mouse") return ""
            if (rootWindow.inputModeController.actionBarMode === "pointer") return "摇杆光标"
            if (rootWindow.inputModeController.actionBarMode === "app_mapped") return "按 app_id 映射"
            return ""
        }
        barHeight: rootWindow.actionBarHeightPx
        barVisible: rootWindow.inputModeController
                    ? (rootWindow.inputModeController.actionBarVisible && rootWindow.currentView !== "browser")
                    : hasContent
        onHasContentChanged: {
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.actionBarHasContent = actionBarWindow.hasContent
        }
        Component.onCompleted: {
            if (rootWindow.inputModeController) {
                rootWindow.inputModeController.actionBarHeight = rootWindow.actionBarHeightPx
                rootWindow.inputModeController.actionBarHasContent = actionBarWindow.hasContent
                rootWindow.inputModeController.attachActionBarWindow(actionBarWindow)
            }
        }
    }

    ControllerActionBar {
        id: controllerActionBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        z: 600
        theme: globalTheme
        deviceType: rootWindow.effectiveActionBarDevice
        swapAb: gamepadService.swapAb
        effectiveBindings: gamepadService.effectiveBindings
        actions: rootWindow.controllerActions
        modeBadge: {
            if (!rootWindow.inputModeController) return ""
            if (rootWindow.effectiveActionBarDevice === "keyboard_mouse") return ""
            if (rootWindow.inputModeController.actionBarMode === "pointer") return "摇杆光标"
            if (rootWindow.inputModeController.actionBarMode === "app_mapped") return "按 app_id 映射"
            return ""
        }
        alwaysVisible: false
        visible: !rootWindow.layerShellBarActive && height > 0 && opacity > 0.001
        autoHidden: rootWindow.shellContentAutoHidden
                    || (rootWindow.inputModeController && rootWindow.inputModeController.actionBarMode === "passthrough")
                    || rootWindow.currentView === "browser"
    }

    // -------------------------------------------------------------------------
    // 10.y 首次启动原生手柄应用输入模式选择弹窗
    // -------------------------------------------------------------------------
    InputModePromptDialog {
        id: inputModePromptDialog
        theme: globalTheme
        onModeSelected: function(mode) {
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.choosePromptMode(mode)
        }
        onDismissed: {
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.dismissPrompt()
        }
    }

    function syncPowerDialogHost() {
        if (!powerDialog || !powerMenuWindow)
            return
        if (rootWindow.powerMenuLayerShellActive) {
            powerDialog.parent = powerMenuWindow.contentRoot
            powerDialog.hostedInLayerShell = true
        } else {
            powerDialog.hostedInLayerShell = false
            powerDialog.parent = rootWindow.contentItem
        }
    }

    function syncTaskSwitcherHost() {
        if (!taskSwitcherOverlay || !taskSwitcherWindow)
            return
        if (rootWindow.taskSwitcherLayerShellActive) {
            taskSwitcherOverlay.parent = taskSwitcherWindow.contentRoot
            taskSwitcherOverlay.hostedInLayerShell = true
        } else {
            taskSwitcherOverlay.hostedInLayerShell = false
            taskSwitcherOverlay.parent = rootWindow.contentItem
        }
    }

    TaskSwitcherWindow {
        id: taskSwitcherWindow
        theme: globalTheme
        onCloseRequested: {
            if (taskSwitcherOverlay.isOpen)
                taskSwitcherOverlay.closeOverlay()
        }
        Component.onCompleted: {
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.attachTaskSwitcherWindow(taskSwitcherWindow)
            rootWindow.syncTaskSwitcherHost()
        }
    }

    onTaskSwitcherLayerShellActiveChanged: rootWindow.syncTaskSwitcherHost()

    TaskSwitcherOverlay {
        id: taskSwitcherOverlay
        theme: globalTheme
        hostedInLayerShell: rootWindow.taskSwitcherLayerShellActive
        cursorVisible: rootWindow.inputModeController ? rootWindow.inputModeController.cursorVisible : true
        tasks: rootWindow.inputModeController ? rootWindow.inputModeController.runningTasks : []
        use24Hour: systemService ? systemService.timeFormat24h !== false : true
        activeDeviceType: rootWindow.effectiveActionBarDevice
        swapAb: gamepadService.swapAb
        effectiveBindings: gamepadService.effectiveBindings
        hasExternalApp: rootWindow.inputModeController ? rootWindow.inputModeController.hasExternalApp : false
        externalAppName: rootWindow.inputModeController ? rootWindow.inputModeController.activeExternalAppName : ""
        externalInputMode: rootWindow.inputModeController ? rootWindow.inputModeController.inputMode : "pointer"
        networkConnected: systemService ? systemService.networkConnected === true : false
        networkLabel: systemService
                      ? (systemService.primaryState === "connected" || systemService.primaryState === "limited"
                         ? String(systemService.networkName || "已连接")
                         : "未连接")
                      : "未连接"
        networkPrimaryType: systemService ? String(systemService.primaryType || "none") : "none"
        networkPrimaryState: systemService ? String(systemService.primaryState || "disconnected") : "disconnected"
        networkSignalStrength: systemService ? Number(systemService.signalStrength || 0) : 0
        networkHasWireless: systemService ? systemService.hasWireless === true : false
        bluetoothAvailable: systemService ? systemService.bluetoothAvailable === true : false
        bluetoothDeviceCount: (systemService && systemService.bluetoothDevices) ? systemService.bluetoothDevices.length : 0
        suspendAvailable: systemService ? systemService.canSuspend === true : false
        restartAvailable: systemService ? systemService.canReboot === true : true
        powerOffAvailable: systemService ? systemService.canPowerOff === true : true

        onActivateTaskRequested: function(appId) {
            focusManager.overlayContext = null
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.activateTask(appId)
        }

        onReturnHomeRequested: {
            focusManager.overlayContext = null
            // returnToShell() atomically closes taskSwitcherOverlay & clears m_activeExternalAppId
            // WITHOUT momentarily re-activating the external app (which would flash its cursor).
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.returnToShell()
            rootWindow.showHome()
        }

        onCloseTaskRequested: function(pid, appId, appName) {
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.closeTask(pid, appId)
            if (appName && appName.length > 0)
                NotificationCenter.showInfo("已关闭 " + appName)
        }

        onGlobalVolumeRequested: function(delta) {
            if (delta > 0) volumeOSD.volumeUp(delta)
            else volumeOSD.volumeDown(-delta)
        }

        onGlobalMuteRequested: {
            volumeOSD.toggleMute()
        }

        onInputModeCycleRequested: {
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.cycleCurrentAppInputMode()
        }

        onPowerActionRequested: function(actionId) {
            rootWindow.restoreFocusAfterTaskSwitcher(false)
            Qt.callLater(function() {
                rootWindow.showPowerDialog()
                powerDialog.requestAction(actionId)
            })
        }

        onAllTasksClosed: {
            focusManager.overlayContext = null
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.returnToShell()
            rootWindow.showHome()
        }

        onOpenSystemMenuRequested: {
            rootWindow.restoreFocusAfterTaskSwitcher(false)
        }

        onOpenAppLibraryRequested: {
            focusManager.overlayContext = null
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.returnToShell()
            rootWindow.showDrawer()
        }

        onOverlayClosed: {
            rootWindow.restoreFocusAfterTaskSwitcher(false)
        }
    }

    PowerMenuWindow {
        id: powerMenuWindow
        theme: globalTheme
        onCloseRequested: {
            if (powerDialog.isOpen)
                powerDialog.closeDialog()
        }
        Component.onCompleted: {
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.attachPowerMenuWindow(powerMenuWindow)
            rootWindow.syncPowerDialogHost()
        }
    }

    onPowerMenuLayerShellActiveChanged: rootWindow.syncPowerDialogHost()

    // -------------------------------------------------------------------------
    // 11. 大屏全局系统菜单 (PowerDialog - 系统设置 / 电源管理)
    // -------------------------------------------------------------------------
    PowerDialog {
        id: powerDialog
        theme: globalTheme
        hostedInLayerShell: rootWindow.powerMenuLayerShellActive
        cursorVisible: rootWindow.inputModeController ? rootWindow.inputModeController.cursorVisible : true
        hasExternalApp: rootWindow.inputModeController
                        ? rootWindow.inputModeController.hasExternalApp : false
        externalAppId: rootWindow.inputModeController
                       ? rootWindow.inputModeController.activeExternalAppId : ""
        externalAppName: rootWindow.inputModeController
                         ? rootWindow.inputModeController.activeExternalAppName : ""
        externalInputMode: rootWindow.inputModeController
                           ? rootWindow.inputModeController.inputMode : "pointer"
        runningTaskCount: rootWindow.inputModeController
                          ? rootWindow.inputModeController.runningTaskCount : 0
        // 只展示后端真实支持的动作；不支持的项明确标注，不伪装成功。
        suspendAvailable: systemService.canSuspend === true
        suspendUnavailableReason: systemService.suspendUnavailableReason
        restartAvailable: systemService.canReboot === true
        powerOffAvailable: systemService.canPowerOff === true

        onInputModeToggleRequested: {
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.toggleCurrentAppInputMode()
        }

        onReturnHomeRequested: {
            focusManager.overlayContext = null
            if (rootWindow.inputModeController)
                rootWindow.inputModeController.returnToShell()
            rootWindow.showHome()
        }

        onSettingsRequested: {
            console.log("[Aetheris] 用户从全局系统菜单进入系统设置。")
            focusManager.overlayContext = null
            if (rootWindow.inputModeController && rootWindow.inputModeController.hasExternalApp)
                rootWindow.inputModeController.returnToShell()
            rootWindow.showSettings()
        }

        onTaskSwitcherRequested: {
            focusManager.overlayContext = null
            Qt.callLater(rootWindow.showTaskSwitcher)
        }

        onTerminalRequested: {
            console.log("[Aetheris] 用户从全局系统菜单打开终端。")
            focusManager.overlayContext = null
            if (rootWindow.inputModeController && rootWindow.inputModeController.hasExternalApp)
                rootWindow.inputModeController.returnToShell()
            rootWindow.showTerminal()
        }

        onPluginMenuItemTriggered: function(entry) {
            if (!entry || !entry.entrypoint) return
            focusManager.overlayContext = null
            if (rootWindow.inputModeController && rootWindow.inputModeController.hasExternalApp)
                rootWindow.inputModeController.returnToShell()
            var res = systemService.invokePluginAction(String(entry.plugin_id), String(entry.entrypoint.action || "describe"), {})
            if (res && res.ok === true) {
                NotificationCenter.showSuccess(String(entry.entrypoint.label || entry.plugin_name) + "：已响应")
            } else {
                NotificationCenter.showError(String((res && res.message) || "插件扩展点调用失败"))
            }
        }

        onActionUnavailable: function(actionId, reason) {
            NotificationCenter.showError(reason)
        }

        onPowerOffRequested: {
            NotificationCenter.showInfo("正在关机")
            systemService.requestPowerOff()
        }

        onRestartRequested: {
            NotificationCenter.showInfo("正在重启")
            systemService.requestReboot()
        }

        onSuspendRequested: {
            NotificationCenter.showInfo("正在进入待机")
            systemService.requestSuspend()
        }

        onDialogClosed: {
            rootWindow.restoreFocusAfterSystemMenu()
        }
    }

    // 电源后端拒绝/失败时解除“执行中”锁定，避免菜单或状态永久卡死。
    Connections {
        target: systemService
        ignoreUnknownSignals: true
        function onServiceError(service, message) {
            if (String(service) !== "power")
                return
            if (powerDialog.executing)
                powerDialog.abortAction(message)
            NotificationCenter.showError(message)
        }
    }

    // -------------------------------------------------------------------------
    // 11.1 大屏原生输入面板 (Aetheris Input - Fcitx 5 引擎)
    // -------------------------------------------------------------------------
    AetherisInputPanel {
        id: inputPanel
        anchors.fill: parent
        theme: globalTheme
        focusManager: rootWindow.focusManager
        systemService: rootWindow.systemService
        z: 900
    }

    InputService {
        id: inputService
        panel: inputPanel
    }

    readonly property alias homeView: homeView
    readonly property var appDrawerPage: appDrawerLoader.item
    readonly property var settingsPage: settingsLoader.item
    readonly property var mediaCenterPage: mediaCenterLoader.item
    readonly property var musicPage: musicLoader.item
    readonly property var fileManagerPage: fileManagerLoader.item
    readonly property var terminalPage: terminalLoader.item
    readonly property var videoPlayerPage: videoPlayerLoader.item
    readonly property var imageViewerPage: imageViewerLoader.item
    readonly property alias volumeOSD: volumeOSD
    readonly property alias powerDialog: powerDialog
    readonly property alias inputPanel: inputPanel
    readonly property alias inputService: inputService

    // -------------------------------------------------------------------------
    // 12. 焦点状态机接线：页面注册、视图切换通知、统一返回入口
    // -------------------------------------------------------------------------
    function handleGlobalBack() {
        // 唯一返回入口：Shortcut Esc / Back、手柄 B、D-Bus backRequested 都走这里
        if (settingsPage && settingsPage.systemPanelActive
                && settingsPage.handleSystemPanelBack()) {
            return
        }
        if (inputPanel.active) {
            inputPanel.handleBack()
            return
        }
        if (powerDialog.isOpen) {
            powerDialog.closeDialog()
            return
        }
        if (rootWindow.webRuntimeActive) {
            rootWindow.webPageItem.handleBack()
            return
        }

        var view = rootWindow.currentView
        if (view === "home") {
            // 语义动作 Back 在首页顶层必须静默消费，严禁弹窗或触发电源菜单！
            if (homeView.isSystemFocused) {
                homeView.focusHeroAction()
            } else if (homeView.isHeroActionFocused) {
                homeView.focusDock()
            }
            // 已处于首页 Dock/顶层时静默消费事件，无任何 Toast 或弹窗。
            return
        } else if (view === "settings") {
            if (settingsPage) settingsPage.handleBack()
        } else if (view === "media") {
            if (mediaCenterPage) mediaCenterPage.handleBack()
        } else if (view === "music") {
            if (musicPage) musicPage.handleBack()
        } else if (view === "files") {
            if (fileManagerPage) fileManagerPage.handleBack()
        } else if (view === "terminal") {
            if (terminalPage) terminalPage.handleBack()
            else rootWindow.navigateBack()
        } else if (view === "player") {
            // 播放器内部若打开抽屉/聚焦控制栏/拖动进度条，先逐级收起
            if (videoPlayerPage && typeof videoPlayerPage.handleBack === "function" && videoPlayerPage.handleBack())
                return
            // 页面退出只暂停，不销毁播放实例；播放器与断点由系统媒体服务长期持有。
            if (rootWindow.mediaOrchestrator)
                rootWindow.mediaOrchestrator.pause("video.library")
            else if (mediaService.playbackState === "playing")
                mediaService.pause()
            if (videoPlayerPage) videoPlayerPage.backRequested()
            else rootWindow.navigateBack()
        } else if (view === "image") {
            if (imageViewerPage && typeof imageViewerPage.handleBack === "function" && imageViewerPage.handleBack())
                return
            if (imageViewerPage) imageViewerPage.backRequested()
            else rootWindow.navigateBack()
        } else if (view === "drawer") {
            rootWindow.navigateBack()
        } else if (view === rootWindow.dynamicExtensionViewName) {
            // 动态扩展可自行消化内部层级；未实现 handleBack 时直接返回上一视图。
            var extension = rootWindow.dynamicExtensionItem()
            if (extension && typeof extension.handleBack === "function")
                extension.handleBack()
            else
                rootWindow.navigateBack()
        }
    }

    onCurrentViewChanged: {
        if (settingsPage && rootWindow.currentView !== "settings") {
            settingsPage.closeSystemPanels()
        }
        // 离开动态扩展视图、单页 WebView 或系统浏览器时立即销毁释放内存与渲染子进程
        if (rootWindow.dynamicExtensionViewName !== ""
                && rootWindow.currentView !== rootWindow.dynamicExtensionViewName) {
            focusManager.unregisterPage(rootWindow.dynamicExtensionViewName, false)
            dynamicExtensionLoader.source = ""
            rootWindow.dynamicExtensionViewName = ""
            rootWindow.dynamicExtensionParams = ({})
        }
        if (rootWindow.currentView !== "web" && rootWindow.webPageItem) {
            var oldWeb = rootWindow.webPageItem
            rootWindow.webPageItem = null
            rootWindow.syncWebRouter()
            focusManager.unregisterPage("web", true)
            oldWeb.visible = false
            oldWeb.active = false
            Qt.callLater(function() { if (oldWeb) oldWeb.destroy() })
        }
        if (rootWindow.currentView !== "browser" && rootWindow.browserPageItem) {
            var oldBrowser = rootWindow.browserPageItem
            rootWindow.browserPageItem = null
            rootWindow.syncWebRouter()
            focusManager.unregisterPage("browser", true)
            oldBrowser.visible = false
            oldBrowser.active = false
            Qt.callLater(function() { if (oldBrowser) oldBrowser.destroy() })
        }
        focusManager.noteViewChange(rootWindow.currentView)
        rootWindow.syncWebRouter()
    }

    Component.onCompleted: {
        // AppService 在启动应用前校验权限。
        appService.systemService = systemService

        console.log("[WEB-INPUT] router type=" + (typeof NativeWebInputRouter))
        if (typeof NativeWebInputRouter !== "undefined") {
            NativeWebInputRouter.attachTo(rootWindow)
            NativeWebInputRouter.probeRequested.connect(function(key) {
                if (rootWindow.browserRuntimeActive && rootWindow.browserPageItem
                        && rootWindow.browserPageItem.activeTabItem)
                    rootWindow.browserPageItem.activeTabItem.handleProbe(key)
                else if (rootWindow.webRuntimeActive && rootWindow.webPageItem)
                    rootWindow.webPageItem.handleProbe(key)
            })
            NativeWebInputRouter.contextMenuRequested.connect(function() {
                if (rootWindow.inputPanel.active || rootWindow.powerDialog.isOpen)
                    return
                if (rootWindow.browserRuntimeActive && rootWindow.browserPageItem)
                    rootWindow.browserPageItem.handleChromeMenuKey()
            })
        }

        // 仅常驻主页预先注册；其余页面由按需 Loader 的 onLoaded/onItemChanged 管理注册与注销
        focusManager.registerPage("home", homeView)
        rootWindow.syncPowerDialogHost()
        rootWindow.syncTaskSwitcherHost()
        rootWindow.syncVolumeOSDHost()
        rootWindow.refreshPluginShellEntrypoints()

        if (typeof OpenNoticesOnStart !== "undefined" && OpenNoticesOnStart) {
            Qt.callLater(function() {
                rootWindow.navigateToView("settings", {}, { recordHistory: false, clearHistory: true })
                noticesAutoTimer.start()
            })
        } else if (typeof OpenWebDavOnStart !== "undefined" && OpenWebDavOnStart) {
            Qt.callLater(function() {
                rootWindow.navigateToView("settings", {}, { recordHistory: false, clearHistory: true })
                console.log("[WebDav] auto-open: settings routed")
                webDavAutoTimer.start()
            })
        } else if (typeof InitialView !== "undefined" && InitialView === "web") {
            Qt.callLater(function() {
                rootWindow.openWeb(typeof InitialWebUrl !== "undefined" ? InitialWebUrl : "")
            })
        } else if (typeof InitialView !== "undefined" && InitialView !== "" && InitialView !== "home") {
            Qt.callLater(function() {
                if (InitialView === "media" && mediaService && mediaService.nativeEngine
                        && mediaService.nativeEngine.startInitialScanIfNeeded) {
                    mediaService.nativeEngine.startInitialScanIfNeeded()
                }
                rootWindow.navigateToView(InitialView, {}, { recordHistory: false, clearHistory: true })
            })
        } else {
            // 启动直接聚焦主页。
            Qt.callLater(function() {
                focusManager.focusDefault("home")
            })
        }
    }

    // -------------------------------------------------------------------------
    // 冷启动纯黑衔接覆盖层：仅开机冷启动首次进入 Home 页显示并淡出一次。
    // 结束后 visible=false 且 enabled=false，绝不拦截任何遥控器/手柄/指针输入。
    // -------------------------------------------------------------------------
    Rectangle {
        id: coldBootOverlay
        anchors.fill: parent
        z: 10000
        color: "#000000"
        opacity: 1.0
        visible: rootWindow.coldBootRevealActive
        enabled: false
        focus: false
    }

    Timer {
        id: coldBootRevealDelay
        interval: 120
        repeat: false
        onTriggered: coldBootRevealAnim.start()
    }

    Timer {
        id: coldBootRevealSafety
        interval: 1800
        repeat: false
        running: rootWindow.coldBootRevealActive
        onTriggered: rootWindow.startColdBootReveal()
    }

    ParallelAnimation {
        id: coldBootRevealAnim
        NumberAnimation {
            target: coldBootOverlay
            property: "opacity"
            from: 1.0
            to: 0.0
            duration: 560
            easing.type: Easing.OutQuad
        }
        NumberAnimation {
            target: homeRevealScale
            property: "xScale"
            from: 1.02
            to: 1.0
            duration: 560
            easing.type: Easing.OutQuad
        }
        NumberAnimation {
            target: homeRevealScale
            property: "yScale"
            from: 1.02
            to: 1.0
            duration: 560
            easing.type: Easing.OutQuad
        }
        onFinished: {
            coldBootOverlay.visible = false
            rootWindow.coldBootRevealActive = false
            rootWindow.color = globalTheme.paper
            homeRevealScale.xScale = 1.0
            homeRevealScale.yScale = 1.0
        }
    }
}

