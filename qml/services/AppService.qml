import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 应用生命周期前端服务抽象 (AppService)
// =============================================================================
// 职责：
// 1. 对接 C++ NativeAppManager，向上层 UI（Main, HomeView, AppDock, TopShelf）
//    提供统一、无感知、事件驱动的应用启动与生命周期状态；
// 2. 在 QML 独立调试运行（无 C++ 主进程）时提供优雅的 Fallback 模拟能力；
// 3. 统一管理应用运行状态 (isAppRunning, runningAppId, runningAppName)；
// 4. 对外发射应用启动成功、启动失败、应用退出等标准化生命周期信号。
// =============================================================================

QtObject {
    id: appService

    // 绑定底层 C++ 实例（若存在）
    readonly property var backend: (typeof NativeAppManager !== 'undefined') ? NativeAppManager : null
    property var systemService: null

    // 运行状态响应式暴露
    readonly property bool isAppRunning: backend ? backend.isAppRunning : _simulatedRunning
    readonly property string runningAppId: backend ? backend.runningAppId : _simulatedAppId
    readonly property string runningAppName: backend ? backend.runningAppName : _simulatedAppName
    readonly property var installedApps: backend ? backend.installedApps : _fallbackApps
    readonly property int totalAppsCount: backend ? backend.totalAppsCount : _fallbackApps.length
    readonly property int hiddenAppsCount: backend ? backend.hiddenAppsCount : 0

    // 标准化生命周期信号
    signal appLaunchRequested(string appId)
    signal appStarted(string appId, string appName)
    signal appLaunchFailed(string appId, string errorMsg)
    signal appExited(string appId, int exitCode)

    // 启动外部应用主接口
    function launch(appId, desktopFile, execCmd, title) {
        if (systemService && !systemService.isAppAllowed(appId)) {
            var reason = "当前账户无权启动此应用"
            appService.appLaunchFailed(appId, reason)
            NotificationCenter.showError(reason)
            return false
        }
        // 焦点必须在拉起进程之前捕获：失败 / 立即退出也能恢复到原控件
        appService.appLaunchRequested(appId)

        if (backend) {
            return backend.launchApp(appId, desktopFile ? desktopFile : "", execCmd ? execCmd : "", title ? title : "")
        }

        // 无 C++ 运行时的独立 QML 预览环境：模拟生命周期测试
        console.log("[AppService] 独立 QML 预览环境，模拟启动应用: " + title + " (" + appId + ")")
        if (appId === "test_fail" || desktopFile === "nonexistent_app.desktop") {
            appLaunchFailed(appId, "模拟启动失败：指定的应用程序无法访问或不存在")
            return false
        }

        _simulatedAppId = appId
        _simulatedAppName = title ? title : appId
        _simulatedRunning = true
        appStarted(appId, _simulatedAppName)

        // 模拟运行 2.5 秒后关闭返回主页
        _simulatedTimer.restart()
        return true
    }

    function terminateRunningApp() {
        if (backend) {
            return backend.terminateCurrentApp()
        }
        if (_simulatedRunning) {
            _simulatedTimer.stop()
            _onSimulatedExit(0)
            return true
        }
        return false
    }

    // 模拟运行态私有属性
    property bool _simulatedRunning: false
    property string _simulatedAppId: ""
    property string _simulatedAppName: ""

    property var _simulatedTimer: Timer {
        interval: 2500
        repeat: false
        onTriggered: {
            appService._onSimulatedExit(0)
        }
    }

    function _onSimulatedExit(exitCode) {
        var id = _simulatedAppId
        _simulatedRunning = false
        _simulatedAppId = ""
        _simulatedAppName = ""
        appService.appExited(id, exitCode)
    }

    // 后端信号透传转发
    property var _connections: Connections {
        target: appService.backend
        ignoreUnknownSignals: true
        function onAppStarted(appId, appName) {
            appService.appStarted(appId, appName)
        }
        function onAppLaunchFailed(appId, errorMsg) {
            appService.appLaunchFailed(appId, errorMsg)
        }
        function onAppExited(appId, exitCode) {
            appService.appExited(appId, exitCode)
        }
    }

    // 离线备用数据清单：基础大屏媒体兜底入口。
    // 开发/系统/重复应用的真实来源是 AppManager 的扫描结果；无后端时不伪造它们。
    readonly property var _fallbackApps: [
        { appId: "mpv", name: "mpv Media Player", icon: Qt.resolvedUrl("../../assets/icons/shell/media.svg"), exec: "mpv", categories: "AudioVideo" }
    ]
}

