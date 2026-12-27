import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 设置页「输入设备」面板 (InputDevicesPanel)
// =============================================================================
// 严格职责边界：仅负责硬件清单、热插拔在线/离线状态、活跃接管设备标注与硬件级光标策略。
// 不包含按键映射、录制弹窗、swap_ab 或应用级键位覆写（这些全部归属「控制与按键」）。
// =============================================================================

Column {
    id: panel
    width: parent ? parent.width : Math.round(760 * uiScale)
    spacing: Math.round(14 * uiScale)

    required property Theme theme
    property var systemService: null
    property var gamepadService: null
    property var inputModeController: null
    property var settingsHost: null

    signal toastRequested(string message)

    readonly property real uiScale: theme ? theme.uiScale : 1.0
    readonly property color accent: theme ? theme.accentWarm : "#A9714F"
    readonly property color cardBg: theme ? theme.paperCard : "#F4EFE6"
    readonly property color cardElevated: theme ? theme.paperElevated : "#FAF7F0"
    readonly property color cardSunken: theme ? theme.paperSunken : "#EAE2D5"
    readonly property color lineSubtle: theme ? theme.hairline : "#DCD3C4"
    readonly property color ink: theme ? theme.ink : "#2E2A24"
    readonly property color inkSecondary: theme ? theme.inkSecondary : "#625B51"
    readonly property color inkMuted: theme ? theme.inkMuted : "#8C8477"
    readonly property color focusSurface: theme ? theme.focusSurface : "#FFFFFF"
    readonly property color focusInk: theme ? theme.focusInk : "#2E2A24"

    // 记录本会话内曾经出现过的设备，用于热插拔拔出时明确展示“离线”状态。
    property var seenDevicesByKey: ({})

    readonly property string activeDevType: {
        var raw = gamepadService ? String(gamepadService.activeDeviceType || "unknown") : "unknown"
        if (raw === "gamepad" || raw === "remote" || raw === "keyboard_mouse")
            return raw
        return "unknown"
    }
    readonly property string activeDevName: gamepadService ? String(gamepadService.activeDeviceName || "") : ""
    readonly property string activeDevPath: gamepadService ? String(gamepadService.activeDevicePath || "") : ""
    readonly property string hotplugSourceLabel: {
        var src = gamepadService ? String(gamepadService.hotplugSource || "unknown") : "unknown"
        if (src === "netlink") return "udev 热插拔"
        if (src === "poll") return "轮询探测"
        return "已就绪"
    }

    readonly property var idleTimeoutOptions: [
        { label: "5 秒", ms: 5000 },
        { label: "10 秒", ms: 10000 },
        { label: "30 秒", ms: 30000 },
        { label: "不自动隐藏", ms: 0 }
    ]

    function deviceTypeLabel(rawType) {
        var t = String(rawType || "")
        if (t === "gamepad" || t === "游戏手柄") return "手柄"
        if (t === "remote" || t === "大屏遥控器") return "遥控器"
        if (t === "keyboard_mouse") return "键鼠"
        if (t === "物理键盘") return "键盘"
        if (t === "鼠标/触控板") return "鼠标 / 触控板"
        return t.length > 0 ? t : "外设"
    }

    function deviceIcon(rawType, fallbackIcon) {
        var t = String(rawType || "")
        if (t === "gamepad" || t === "游戏手柄") return "gamepad"
        if (t === "remote" || t === "大屏遥控器") return "phone"
        if (t === "物理键盘") return "keyboard"
        if (t === "鼠标/触控板") return "mouse"
        if (t === "keyboard_mouse") return "keyboard"
        return fallbackIcon || "gamepad"
    }

    function isNoiseDevice(name, typeStr) {
        if (String(typeStr || "") === "外设") return true
        var n = String(name || "")
        return n.indexOf("Power Button") >= 0
               || n.indexOf("Lid Switch") >= 0
               || n.indexOf("Sleep Button") >= 0
               || n.indexOf("Video Bus") >= 0
    }

    function mergeDeviceList() {
        var merged = []
        var byKey = {}
        var nextSeen = {}
        var k

        // 1. 优先使用纯 Rust input-daemon 实时 evdev 设备清单（含活跃态与电量）
        var evdevList = (gamepadService && gamepadService.devices) ? gamepadService.devices : []
        for (var i = 0; i < evdevList.length; ++i) {
            var ev = evdevList[i]
            if (!ev) continue
            var path = String(ev.path || "")
            var name = String(ev.name || "输入设备")
            var dtype = String(ev.type || "unknown")
            var key = path.length > 0 ? path : (dtype + ":" + name)
            var isActive = ev.active === true
                           || (panel.activeDevPath.length > 0 && path === panel.activeDevPath)
            var hasBattery = ev.battery_percent !== undefined && ev.battery_percent !== null
                             && Number(ev.battery_percent) >= 0
            var item = {
                key: key,
                name: name,
                typeLabel: deviceTypeLabel(dtype),
                icon: deviceIcon(dtype, "gamepad"),
                path: path,
                online: ev.connected !== false,
                active: isActive,
                batteryPercent: hasBattery ? Math.round(Number(ev.battery_percent)) : -1,
                statusText: isActive ? "活跃接管" : (ev.connected !== false ? "在线" : "离线")
            }
            byKey[key] = item
            nextSeen[key] = item
            merged.push(item)
        }

        // 2. 补充 SystemService 探测到的键鼠设备（去重，避免重复行）
        var sysList = (systemService && systemService.connectedInputDevices)
                      ? systemService.connectedInputDevices : []
        for (var j = 0; j < sysList.length; ++j) {
            var sd = sysList[j]
            if (!sd) continue
            var sName = String(sd.name || "输入设备")
            var sType = String(sd.type || "")
            if (isNoiseDevice(sName, sType)) continue
            var dup = false
            for (var m = 0; m < merged.length; ++m) {
                if (merged[m].name === sName) {
                    dup = true
                    break
                }
            }
            if (dup) continue
            var sKey = "sys:" + sName
            var sysActive = panel.activeDevType === "keyboard_mouse"
                            && (sType === "物理键盘" || sType === "鼠标/触控板")
            var sItem = {
                key: sKey,
                name: sName,
                typeLabel: deviceTypeLabel(sType),
                icon: deviceIcon(sType, String(sd.icon || "keyboard")),
                path: "",
                online: true,
                active: sysActive,
                batteryPercent: -1,
                statusText: sysActive ? "活跃接管" : "在线"
            }
            byKey[sKey] = sItem
            nextSeen[sKey] = sItem
            merged.push(sItem)
        }

        // 3. 保留本会话内曾连接但已热插拔移除的设备，标注为“离线”
        var prev = seenDevicesByKey || ({})
        for (k in prev) {
            if (!Object.prototype.hasOwnProperty.call(prev, k)) continue
            if (Object.prototype.hasOwnProperty.call(byKey, k)) continue
            var old = prev[k]
            var offlineItem = {
                key: old.key,
                name: old.name,
                typeLabel: old.typeLabel,
                icon: old.icon,
                path: old.path,
                online: false,
                active: false,
                batteryPercent: -1,
                statusText: "离线"
            }
            nextSeen[k] = offlineItem
            merged.push(offlineItem)
        }

        // 在线活跃优先排序，其次在线，最后离线
        merged.sort(function(a, b) {
            if (a.active !== b.active) return a.active ? -1 : 1
            if (a.online !== b.online) return a.online ? -1 : 1
            return a.name.localeCompare(b.name)
        })

        seenDevicesByKey = nextSeen
        return merged
    }

    property var deviceList: []
    readonly property int onlineCount: {
        var c = 0
        for (var i = 0; i < deviceList.length; ++i) {
            if (deviceList[i].online) ++c
        }
        return c
    }

    function rebuildDeviceList() {
        deviceList = mergeDeviceList()
    }

    function idleTimeoutIndex() {
        var cur = inputModeController ? Number(inputModeController.cursorIdleTimeoutMs) : 10000
        for (var i = 0; i < idleTimeoutOptions.length; ++i) {
            if (idleTimeoutOptions[i].ms === cur) return i
        }
        return 1
    }

    function idleTimeoutLabel() {
        return idleTimeoutOptions[idleTimeoutIndex()].label
    }

    function cycleIdleTimeout(delta) {
        if (!inputModeController) return
        var len = idleTimeoutOptions.length
        var nextIdx = (idleTimeoutIndex() + delta + len) % len
        var next = idleTimeoutOptions[nextIdx]
        inputModeController.cursorIdleTimeoutMs = next.ms
        toastRequested("闲置光标隐藏：" + next.label)
    }

    function refreshDevices() {
        if (gamepadService) gamepadService.refreshHardwareDevices()
        if (systemService) systemService.refreshPeripherals()
        rebuildDeviceList()
        toastRequested("已刷新输入设备清单")
    }

    Connections {
        target: panel.gamepadService
        ignoreUnknownSignals: true
        function onDevicesChanged() { panel.rebuildDeviceList() }
        function onActiveDeviceChanged() { panel.rebuildDeviceList() }
    }

    Connections {
        target: panel.systemService
        ignoreUnknownSignals: true
        function onPeripheralsChanged() { panel.rebuildDeviceList() }
    }

    Component.onCompleted: {
        rebuildDeviceList()
        if (gamepadService) gamepadService.refreshHardwareDevices()
        if (systemService) systemService.refreshPeripherals()
    }

    // -------------------------------------------------------------------------
    // 统一行组件（兼容 SettingsPage 遥控器/手柄焦点链）
    // -------------------------------------------------------------------------
    component HardwareRow: Rectangle {
        id: row
        property bool isSettingRow: true
        property bool navEnabled: true
        property string icon: "gamepad"
        property string title: ""
        property string subtitle: ""
        property string controlType: "static" // static | action | toggle | choice
        property string actionLabel: ""
        property string valueText: ""
        property bool checked: false
        property bool highlightBadge: false
        property bool offlineState: false
        property var activateAction: null
        property var leftAction: null
        property var rightAction: null

        readonly property bool isFocused: panel.settingsHost ? panel.settingsHost.rowIsFocused(row) : false

        width: parent ? parent.width : Math.round(760 * panel.uiScale)
        height: Math.round((subtitle.length > 0 ? 74 : 62) * panel.uiScale)
        radius: Math.round(14 * panel.uiScale)
        color: isFocused ? panel.focusSurface : panel.cardBg
        border.width: isFocused ? 2 : 1
        border.color: isFocused ? panel.focusInk : panel.lineSubtle
        opacity: offlineState ? 0.62 : 1.0

        Behavior on color { ColorAnimation { duration: 140 } }
        Behavior on border.color { ColorAnimation { duration: 140 } }

        function triggerActivate() {
            if (!enabled || !navEnabled) return false
            if (activateAction) {
                activateAction()
                return true
            }
            return false
        }
        function triggerLeft() {
            if (!enabled || !navEnabled) return false
            if (leftAction) {
                leftAction()
                return true
            }
            return false
        }
        function triggerRight() {
            if (!enabled || !navEnabled) return false
            if (rightAction) {
                rightAction()
                return true
            }
            return false
        }

        Row {
            anchors.fill: parent
            anchors.leftMargin: Math.round(16 * panel.uiScale)
            anchors.rightMargin: Math.round(16 * panel.uiScale)
            spacing: Math.round(14 * panel.uiScale)

            Rectangle {
                width: Math.round(40 * panel.uiScale)
                height: width
                radius: Math.round(10 * panel.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                color: row.highlightBadge
                       ? Qt.rgba(panel.accent.r, panel.accent.g, panel.accent.b, 0.16)
                       : panel.cardSunken

                LineGlyph {
                    anchors.centerIn: parent
                    width: Math.round(20 * panel.uiScale)
                    height: width
                    kind: row.icon
                    stroke: row.highlightBadge ? panel.accent : panel.inkSecondary
                }
            }

            Column {
                width: parent.width - Math.round(238 * panel.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Math.round(2 * panel.uiScale)

                Text {
                    text: row.title
                    width: parent.width
                    elide: Text.ElideRight
                    font.family: panel.theme.fontFamily
                    font.pixelSize: Math.round(16 * panel.uiScale)
                    font.weight: Font.DemiBold
                    color: panel.ink
                }

                Text {
                    visible: row.subtitle.length > 0
                    text: row.subtitle
                    width: parent.width
                    elide: Text.ElideRight
                    font.family: panel.theme.fontFamily
                    font.pixelSize: Math.round(12.5 * panel.uiScale)
                    color: panel.inkMuted
                }
            }

            // 右侧控件区
            Item {
                width: Math.round(156 * panel.uiScale)
                height: Math.round(36 * panel.uiScale)
                anchors.verticalCenter: parent.verticalCenter

                // Toggle 开关
                Rectangle {
                    visible: row.controlType === "toggle"
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.round(54 * panel.uiScale)
                    height: Math.round(28 * panel.uiScale)
                    radius: height / 2
                    color: row.checked ? panel.accent : panel.cardSunken
                    border.width: 1
                    border.color: row.checked ? panel.accent : panel.lineSubtle
                    Behavior on color { ColorAnimation { duration: 150 } }

                    Rectangle {
                        width: Math.round(22 * panel.uiScale)
                        height: width
                        radius: width / 2
                        color: panel.focusSurface
                        anchors.verticalCenter: parent.verticalCenter
                        x: row.checked ? (parent.width - width - Math.round(3 * panel.uiScale)) : Math.round(3 * panel.uiScale)
                        Behavior on x { NumberAnimation { duration: 150; easing.type: Easing.OutQuad } }
                    }
                }

                // Action 按钮
                Rectangle {
                    visible: row.controlType === "action"
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(Math.round(108 * panel.uiScale), actTxt.implicitWidth + Math.round(26 * panel.uiScale))
                    height: Math.round(34 * panel.uiScale)
                    radius: height / 2
                    color: row.isFocused ? Qt.rgba(panel.accent.r, panel.accent.g, panel.accent.b, 0.14) : panel.cardElevated
                    border.width: 1
                    border.color: row.isFocused ? panel.accent : panel.lineSubtle

                    Text {
                        id: actTxt
                        anchors.centerIn: parent
                        text: row.actionLabel
                        font.family: panel.theme.fontFamily
                        font.pixelSize: Math.round(13 * panel.uiScale)
                        font.weight: Font.DemiBold
                        color: panel.ink
                    }
                }

                // Choice 胶囊
                Rectangle {
                    visible: row.controlType === "choice"
                    anchors.fill: parent
                    radius: Math.round(10 * panel.uiScale)
                    color: row.isFocused ? panel.focusSurface : panel.cardElevated
                    border.width: 1
                    border.color: row.isFocused ? panel.focusInk : panel.lineSubtle

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(10 * panel.uiScale)
                        anchors.verticalCenter: parent.verticalCenter
                        text: "‹"
                        font.pixelSize: Math.round(17 * panel.uiScale)
                        color: panel.inkMuted
                    }
                    Text {
                        anchors.centerIn: parent
                        width: parent.width - Math.round(34 * panel.uiScale)
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                        text: row.valueText
                        font.family: panel.theme.fontFamily
                        font.pixelSize: Math.round(13 * panel.uiScale)
                        font.weight: Font.DemiBold
                        color: panel.ink
                    }
                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: Math.round(10 * panel.uiScale)
                        anchors.verticalCenter: parent.verticalCenter
                        text: "›"
                        font.pixelSize: Math.round(17 * panel.uiScale)
                        color: panel.inkMuted
                    }
                }

                // Static 状态标签
                Rectangle {
                    visible: row.controlType === "static"
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(parent.width, stTxt.implicitWidth + Math.round(20 * panel.uiScale))
                    height: Math.round(28 * panel.uiScale)
                    radius: height / 2
                    color: row.highlightBadge
                           ? Qt.rgba(panel.accent.r, panel.accent.g, panel.accent.b, 0.16)
                           : panel.cardSunken
                    border.width: 1
                    border.color: row.highlightBadge ? panel.accent : panel.lineSubtle

                    Text {
                        id: stTxt
                        anchors.centerIn: parent
                        width: Math.min(implicitWidth, row.width)
                        elide: Text.ElideRight
                        text: row.valueText
                        font.family: panel.theme.fontFamily
                        font.pixelSize: Math.round(12.5 * panel.uiScale)
                        font.weight: row.highlightBadge ? Font.DemiBold : Font.Medium
                        color: row.highlightBadge ? panel.accent : (row.offlineState ? panel.inkMuted : panel.inkSecondary)
                    }
                }
            }
        }

        MouseArea {
            anchors.fill: parent
            enabled: row.navEnabled && row.enabled
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                if (panel.settingsHost) panel.settingsHost.focusRow(row)
                row.triggerActivate()
            }
        }
    }

    // -------------------------------------------------------------------------
    // 当前活跃接管设备状态卡
    // -------------------------------------------------------------------------
    Rectangle {
        width: parent.width
        height: Math.round(74 * panel.uiScale)
        radius: Math.round(14 * panel.uiScale)
        color: panel.cardElevated
        border.width: 1
        border.color: panel.lineSubtle

        Row {
            anchors.fill: parent
            anchors.leftMargin: Math.round(18 * panel.uiScale)
            anchors.rightMargin: Math.round(18 * panel.uiScale)
            spacing: Math.round(14 * panel.uiScale)

            Rectangle {
                width: Math.round(10 * panel.uiScale)
                height: width
                radius: width / 2
                anchors.verticalCenter: parent.verticalCenter
                color: panel.onlineCount > 0 ? "#6F8A68" : panel.inkMuted
            }

            Column {
                width: parent.width - Math.round(180 * panel.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2

                Text {
                    text: panel.activeDevType === "unknown"
                          ? "当前无活跃输入设备"
                          : ("当前活跃：" + panel.deviceTypeLabel(panel.activeDevType)
                             + (panel.activeDevName.length > 0 ? (" · " + panel.activeDevName) : ""))
                    elide: Text.ElideRight
                    width: parent.width
                    font.family: panel.theme.fontFamily
                    font.pixelSize: Math.round(15 * panel.uiScale)
                    font.weight: Font.DemiBold
                    color: panel.ink
                }

                Text {
                    text: panel.onlineCount + " 个在线 · " + panel.hotplugSourceLabel
                    font.family: panel.theme.fontFamily
                    font.pixelSize: Math.round(12.5 * panel.uiScale)
                    color: panel.inkMuted
                }
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.round(136 * panel.uiScale)
                horizontalAlignment: Text.AlignRight
                text: panel.activeDevPath.length > 0 ? panel.activeDevPath : "自动检测"
                elide: Text.ElideMiddle
                font.family: panel.theme.fontFamily
                font.pixelSize: Math.round(12 * panel.uiScale)
                color: panel.inkMuted
            }
        }
    }

    // -------------------------------------------------------------------------
    // 重新检测操作
    // -------------------------------------------------------------------------
    HardwareRow {
        icon: "refresh"
        title: "重新检测输入设备"
        controlType: "action"
        actionLabel: "立即刷新"
        activateAction: function() { panel.refreshDevices() }
    }

    // -------------------------------------------------------------------------
    // 已连接与热插拔离线设备列表
    // -------------------------------------------------------------------------
    Repeater {
        model: panel.deviceList
        delegate: HardwareRow {
            required property var modelData
            navEnabled: false
            icon: modelData.icon || "gamepad"
            title: modelData.name || "输入设备"
            subtitle: {
                var parts = [modelData.typeLabel || "外设"]
                if (modelData.batteryPercent >= 0)
                    parts.push("电量 " + modelData.batteryPercent + "%")
                if (modelData.path && modelData.path.length > 0)
                    parts.push(modelData.path)
                return parts.join(" · ")
            }
            controlType: "static"
            highlightBadge: modelData.active === true
            offlineState: modelData.online === false
            valueText: modelData.statusText || (modelData.online ? "在线" : "离线")
        }
    }

    Text {
        visible: panel.deviceList.length === 0
        width: parent.width
        text: "未检测到输入设备"
        font.family: panel.theme.fontFamily
        font.pixelSize: Math.round(13.5 * panel.uiScale)
        color: panel.inkMuted
        leftPadding: Math.round(8 * panel.uiScale)
    }

    // -------------------------------------------------------------------------
    // 硬件级光标策略
    // -------------------------------------------------------------------------
    Item { width: 1; height: Math.round(4 * panel.uiScale) }

    Text {
        text: "光标策略"
        font.family: panel.theme.fontFamily
        font.pixelSize: Math.round(13.5 * panel.uiScale)
        font.weight: Font.DemiBold
        color: panel.inkSecondary
        leftPadding: Math.round(4 * panel.uiScale)
    }

    HardwareRow {
        icon: "mouse"
        title: "回退摇杆光标"
        controlType: "toggle"
        checked: panel.inputModeController ? panel.inputModeController.joystickCursorFallback === true : false
        enabled: panel.inputModeController !== null
        activateAction: function() {
            if (!panel.inputModeController) return
            var next = !panel.inputModeController.joystickCursorFallback
            panel.inputModeController.joystickCursorFallback = next
            panel.toastRequested(next ? "已开启回退摇杆光标" : "已关闭回退摇杆光标")
        }
    }

    HardwareRow {
        icon: "timer"
        title: "闲置光标隐藏"
        controlType: "choice"
        valueText: panel.idleTimeoutLabel()
        enabled: panel.inputModeController !== null
        leftAction: function() { panel.cycleIdleTimeout(-1) }
        rightAction: function() { panel.cycleIdleTimeout(1) }
        activateAction: function() { panel.cycleIdleTimeout(1) }
    }
}
