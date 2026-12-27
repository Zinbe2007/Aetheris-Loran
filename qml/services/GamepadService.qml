import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 游戏手柄前端服务抽象 (GamepadService)
// =============================================================================
// 职责：
// 1. 对接 C++ NativeGamepadManager，向上层暴露手柄连接状态与标准化导航信号；
// 2. 双模运行机制：在无 C++ 后端的独立 QML 热预览环境中优雅降级；
// 3. 集中分发 D-Pad、摇杆、A/B/X/Y 按键信号。
// =============================================================================

QtObject {
    id: gamepadService

    readonly property var backend: (typeof NativeGamepadManager !== 'undefined') ? NativeGamepadManager : null

    readonly property bool isConnected: backend ? backend.isConnected : false
    readonly property string deviceName: backend ? backend.deviceName : ""
    // gamepad | remote | keyboard_mouse | unknown —— 底部提示栏的唯一输入来源。
    readonly property string activeDeviceType: backend ? String(backend.activeDeviceType || "unknown")
                                                       : "unknown"
    readonly property string activeDeviceName: backend ? String(backend.activeDeviceName || "") : ""
    readonly property string activeDevicePath: backend ? String(backend.activeDevicePath || "") : ""
    readonly property bool gamepadConnected: backend ? backend.gamepadConnected === true : false
    readonly property bool remoteConnected: backend ? backend.remoteConnected === true : false
    readonly property bool evdevHandlesMediaKeys: backend ? backend.evdevHandlesMediaKeys === true : false
    readonly property var devices: backend ? backend.devices : []
    readonly property string hotplugSource: backend ? String(backend.hotplugSource || "unknown") : "unknown"
    readonly property bool swapAb: backend ? backend.swapAb === true : false
    readonly property bool reserveGuideForSteam: backend ? backend.reserveGuideForSteam === true : false
    readonly property string controlConfigPath: backend ? String(backend.controlConfigPath || "") : ""
    readonly property var effectiveBindings: backend ? backend.effectiveBindings : ({})
    readonly property var keyCaptureState: backend ? backend.keyCaptureState : ({})

    function bindingFor(deviceType, action) {
        if (backend && typeof backend.bindingFor === "function")
            return String(backend.bindingFor(deviceType, action) || "")
        if (deviceType === "gamepad") {
            if (action === "confirm") return swapAb ? "B" : "A"
            if (action === "back") return swapAb ? "A" : "B"
            if (action === "open_multitask") return "GUIDE"
            if (action === "context_menu") return "X"
            if (action === "search") return "Y"
            if (action === "prev_tab") return "LB"
            if (action === "next_tab") return "RB"
            if (action === "volume_down") return "LT"
            if (action === "volume_up") return "RT"
            if (action === "mute") return "R3"
        } else if (deviceType === "remote") {
            if (action === "confirm") return "OK"
            if (action === "back") return "BACK"
            if (action === "open_multitask") return "APPSELECT"
            if (action === "context_menu") return "MENU"
            if (action === "prev_tab") return "CH-"
            if (action === "next_tab") return "CH+"
            if (action === "volume_down") return "VOL-"
            if (action === "volume_up") return "VOL+"
            if (action === "mute") return "MUTE"
        } else if (deviceType === "keyboard_mouse" || deviceType === "keyboardMouse") {
            if (action === "confirm") return "ENTER"
            if (action === "back") return "ESC"
            if (action === "open_multitask") return "ALT+TAB"
            if (action === "context_menu") return "CONTEXT_MENU"
            if (action === "search") return "CTRL+K"
            if (action === "prev_tab") return "PGUP"
            if (action === "next_tab") return "PGDN"
            if (action === "volume_down") return "XF86VOL-"
            if (action === "volume_up") return "XF86VOL+"
            if (action === "mute") return "XF86MUTE"
        }
        return ""
    }

    function hasBinding(deviceType, action) {
        return bindingFor(deviceType, action).length > 0
    }

    function refreshHardwareDevices() {
        if (backend && typeof backend.refreshHardwareDevices === "function")
            backend.refreshHardwareDevices()
        else if (backend && typeof backend.rescanDevices === "function")
            backend.rescanDevices()
    }

    function refreshControlConfig() {
        if (backend && typeof backend.refreshControlConfig === "function")
            backend.refreshControlConfig()
    }

    function setControlOption(key, value) {
        if (backend && typeof backend.setControlOption === "function")
            backend.setControlOption(key, value)
    }

    function setKeyBinding(deviceType, action, key, overwrite) {
        if (backend && typeof backend.setKeyBinding === "function")
            backend.setKeyBinding(deviceType, action, key, overwrite === true)
    }

    function resetDeviceBindings(deviceType) {
        if (backend && typeof backend.resetDeviceBindings === "function")
            backend.resetDeviceBindings(deviceType)
    }

    function startKeyCapture(deviceType, action) {
        if (backend && typeof backend.startKeyCapture === "function")
            backend.startKeyCapture(deviceType, action)
    }

    function cancelKeyCapture() {
        if (backend && typeof backend.cancelKeyCapture === "function")
            backend.cancelKeyCapture()
    }

    function submitExternalCaptureKey(deviceType, key) {
        if (backend && typeof backend.submitExternalCaptureKey === "function")
            backend.submitExternalCaptureKey(deviceType, key)
    }

    signal dpadLeft()
    signal dpadRight()
    signal dpadUp()
    signal dpadDown()
    signal buttonA()       // 语义确认 (Confirm，遵循 swap_ab)
    signal buttonB()       // 语义返回 (Back，遵循 swap_ab)
    signal buttonX()       // 上下文操作
    signal buttonY()       // 搜索 / 选集 / 地址栏
    signal buttonL1()      // 上一个分类/标签
    signal buttonR1()      // 下一个分类/标签
    signal buttonGuide()   // 兼容旧信号
    signal buttonHome()    // 遥控器 Home 短按
    signal openMultitask() // 全局多任务控制中心（零延迟）
    signal powerPressed()  // 专用物理电源键 (KEY_POWER)
    signal doubleGuide()   // 兼容旧测试信号
    signal menuPressed()   // 上下文菜单
    signal volumeUp()
    signal volumeDown()
    signal mutePressed()
    signal playPausePressed()
    signal activeDeviceChanged()
    signal controlConfigChanged()
    signal keyBindingResult(bool ok, string deviceType, string action, string key, string errorCode, string message, string conflictAction)

    // 统一按键状态流（含释放事件），供 WebView 大屏运行时做长按与重复触发。
    signal actionPressed(string action)
    signal actionReleased(string action)
    signal stickMoved(real x, real y)
    signal rightStickMoved(real x, real y)

    property real stickX: 0
    property real stickY: 0
    property real rightStickX: 0
    property real rightStickY: 0

    function simulateRemoteButton(btn) {
        if (backend) {
            backend.simulateRemoteButton(btn)
            return
        }
        simulateButton(btn)
    }

    function simulateButton(btn) {
        if (backend) {
            backend.simulateButton(btn)
            return
        }

        // 模拟桩支持
        var b = btn.toUpperCase()
        if (["A","B","X","Y","L1","R1","GUIDE","LEFT","RIGHT","UP","DOWN"].indexOf(b) !== -1) {
            actionPressed(b)
            _stubReleaseTimer.action = b
            _stubReleaseTimer.restart()
        }
        if (b === "A" || b === "SELECT" || b === "ENTER") buttonA()
        else if (b === "B" || b === "BACK" || b === "ESCAPE") buttonB()
        else if (b === "X" || b === "MENU") buttonX()
        else if (b === "Y" || b === "DRAWER") buttonY()
        else if (b === "L1" || b === "LB" || b === "PREV_TAB") buttonL1()
        else if (b === "R1" || b === "RB" || b === "NEXT_TAB") buttonR1()
        else if (b === "GUIDE" || b === "OPEN_MULTITASK" || b === "GUIDE_DOUBLE" || b === "TASK_SWITCHER" || b === "VIEW") openMultitask()
        else if (b === "HOME") buttonHome()
        else if (b === "POWER") powerPressed()
        else if (b === "R3" || b === "MUTE") mutePressed()
        else if (b === "LT" || b === "VOL-") volumeDown()
        else if (b === "RT" || b === "VOL+") volumeUp()
        else if (b === "LEFT") dpadLeft()
        else if (b === "RIGHT") dpadRight()
        else if (b === "UP") dpadUp()
        else if (b === "DOWN") dpadDown()
    }

    property var _stubReleaseTimer: Timer {
        property string action: ""
        interval: 90
        repeat: false
        onTriggered: gamepadService.actionReleased(action)
    }

    property var _connections: Connections {
        target: gamepadService.backend
        ignoreUnknownSignals: true
        function onDpadLeft() { gamepadService.dpadLeft() }
        function onDpadRight() { gamepadService.dpadRight() }
        function onDpadUp() { gamepadService.dpadUp() }
        function onDpadDown() { gamepadService.dpadDown() }
        function onButtonA() { gamepadService.buttonA() }
        function onButtonB() { gamepadService.buttonB() }
        function onButtonX() { gamepadService.buttonX() }
        function onButtonY() { gamepadService.buttonY() }
        function onButtonL1() { gamepadService.buttonL1() }
        function onButtonR1() { gamepadService.buttonR1() }
        function onButtonGuide() { gamepadService.buttonGuide() }
        function onButtonHome() { gamepadService.buttonHome() }
        function onOpenMultitask() { gamepadService.openMultitask() }
        function onPowerPressed() { gamepadService.powerPressed() }
        function onDoubleGuide() { gamepadService.openMultitask() }
        function onMenuPressed() { gamepadService.menuPressed() }
        function onVolumeUp() { gamepadService.volumeUp() }
        function onVolumeDown() { gamepadService.volumeDown() }
        function onMutePressed() { gamepadService.mutePressed() }
        function onPlayPausePressed() { gamepadService.playPausePressed() }
        function onActiveDeviceChanged() { gamepadService.activeDeviceChanged() }
        function onControlConfigChanged() { gamepadService.controlConfigChanged() }
        function onKeyBindingResult(ok, deviceType, action, key, errorCode, message, conflictAction) {
            gamepadService.keyBindingResult(ok, deviceType, action, key, errorCode, message, conflictAction)
        }
        function onKeyCaptureStateChanged() { /* keyCaptureState binding auto-updates */ }
        function onKeyStateChanged(action, pressed) {
            if (pressed) gamepadService.actionPressed(action)
            else gamepadService.actionReleased(action)
        }
        function onStickMoved(x, y) {
            gamepadService.stickX = x
            gamepadService.stickY = y
            gamepadService.stickMoved(x, y)
        }
        function onRightStickMoved(x, y) {
            gamepadService.rightStickX = x
            gamepadService.rightStickY = y
            gamepadService.rightStickMoved(x, y)
        }
    }
}

