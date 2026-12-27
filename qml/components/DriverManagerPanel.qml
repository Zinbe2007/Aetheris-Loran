import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 驱动管理器 (DriverManagerPanel)
// =============================================================================
// 数据来自 /sys、/proc/modules、modinfo、lspci/lsusb；安装/卸载由 root 的
// 写操作需要独立特权系统管理服务校验硬件后执行。这里不做任何本地命令拼接。
// =============================================================================

FocusScope {
    id: panel

    required property Theme theme
    property var backend: null
    property bool active: false
    signal closed()
    signal toastRequested(string message)

    property int deviceIndex: 0
    property int actionIndex: 0
    property string focusArea: "list"
    property string mode: ""
    property string confirmTitle: ""
    property string confirmText: ""
    property string confirmLabel: "确认"
    property bool confirmDanger: false
    property var pendingAction: null
    property string infoTitle: ""
    property string infoText: ""

    readonly property var devices: {
        if (!backend || !backend.devices) return []
        var result = []
        for (var i = 0; i < backend.devices.length; ++i) {
            var d = backend.devices[i]
            if (!d || d.type === "other") continue
            result.push(d)
        }
        return result
    }
    readonly property var selectedDevice: devices.length > 0
        ? devices[Math.max(0, Math.min(deviceIndex, devices.length - 1))] : null
    readonly property var actions: buildActions()
    readonly property bool busy: backend ? backend.busy : false
    readonly property var job: backend ? backend.job : ({})
    readonly property string jobState: job ? String(job.state || "idle") : "idle"
    readonly property bool jobVisible: busy || jobState === "failed" || jobState === "succeeded"

    function statusColor(status) {
        if (status === "ok") return theme.successSoft
        if (status === "virtual") return theme.accentGold
        if (status === "default") return theme.accentWarm
        if (status === "missing" || status === "error") return theme.dangerSoft
        if (status === "not_loaded") return theme.warningSoft
        return theme.inkMuted
    }

    function typeIcon(type) {
        if (type === "gpu") return "display"
        if (type === "network") return "wifi"
        if (type === "audio") return "audio"
        if (type === "storage") return "drive"
        if (type === "usb") return "usb"
        if (type === "bluetooth") return "bluetooth"
        if (type === "cpu") return "memory"
        return "settings"
    }

    function typeLabel(type) {
        if (type === "gpu") return "显示"
        if (type === "network") return "网络"
        if (type === "audio") return "音频"
        if (type === "storage") return "存储"
        if (type === "usb") return "USB"
        if (type === "bluetooth") return "蓝牙"
        if (type === "cpu") return "处理器"
        return "设备"
    }

    function buildActions() {
        var list = []
        var d = selectedDevice
        if (!d) return list
        var options = d.options || []
        for (var i = 0; i < options.length; ++i) {
            var option = options[i]
            if (!option || option.installed) continue
            list.push({
                kind: "install",
                package: String(option.package || ""),
                label: (option.recommended ? "安装 " : "可选 ") + String(option.label || option.package),
                detail: String(option.reason || ""),
                risk: String(option.risk || "low")
            })
        }
        if (d.module && String(d.module).length > 0) {
            if (d.moduleLoaded && d.status !== "virtual")
                list.push({ kind: "unload", module: String(d.module),
                            label: "卸载模块 " + d.module, detail: "释放内核模块；正在使用时会被拒绝", risk: "medium" })
            else if (!d.moduleLoaded && d.status !== "virtual")
                list.push({ kind: "load", module: String(d.module),
                            label: "加载模块 " + d.module, detail: "在不重启的情况下尝试加载驱动", risk: "low" })
        }
        list.push({ kind: "logs", label: "查看驱动日志", detail: "最近 120 行内核日志", risk: "low" })
        list.push({ kind: "restore", label: "恢复上次驱动配置", detail: "从系统管理服务的备份恢复 pacman/mkinitcpio 配置", risk: "high" })
        return list
    }

    function open() {
        active = true
        mode = ""
        focusArea = "list"
        deviceIndex = 0
        actionIndex = 0
        confirmDanger = false
        if (backend)
            backend.refresh()
        Qt.callLater(function() { panel.forceActiveFocus() })
    }

    function close() {
        if (mode !== "") {
            mode = ""
            return
        }
        active = false
        closed()
    }

    function handleGamepadAction(action) {
        if (!active) return
        if (mode === "confirm") {
            if (action === "confirm") { performPending(); return }
            if (action === "back") { mode = ""; return }
            return
        }
        if (mode === "info") {
            if (action === "back" || action === "confirm") mode = ""
            return
        }
        if (action === "up") {
            if (focusArea === "list" && devices.length > 0)
                deviceIndex = Math.max(0, deviceIndex - 1)
            else if (focusArea === "actions" && actions.length > 0)
                actionIndex = Math.max(0, actionIndex - 1)
            return
        }
        if (action === "down") {
            if (focusArea === "list" && devices.length > 0)
                deviceIndex = Math.min(devices.length - 1, deviceIndex + 1)
            else if (focusArea === "actions" && actions.length > 0)
                actionIndex = Math.min(actions.length - 1, actionIndex + 1)
            return
        }
        if (action === "right") {
            if (focusArea === "list" && actions.length > 0) {
                focusArea = "actions"
                actionIndex = 0
            }
            return
        }
        if (action === "left") {
            if (focusArea === "actions") focusArea = "list"
            return
        }
        if (action === "confirm") {
            if (focusArea === "list" && actions.length > 0) {
                focusArea = "actions"
                actionIndex = 0
            } else if (focusArea === "actions") {
                activateAction()
            }
            return
        }
        if (action === "back") close()
    }

    function activateAction() {
        if (actionIndex < 0 || actionIndex >= actions.length) return
        var action = actions[actionIndex]
        if (action.kind === "logs") {
            infoTitle = "内核驱动日志"
            infoText = backend ? backend.driverLogs() : "系统管理服务不可用"
            mode = "info"
            return
        }
        if (action.kind === "restore") {
            confirmTitle = "恢复驱动配置"
            confirmText = "将从最近一次驱动操作备份恢复 pacman.conf 与 mkinitcpio.conf。已安装的驱动包不会被自动卸载。"
            confirmLabel = "恢复"
            confirmDanger = true
        } else if (action.kind === "install") {
            confirmTitle = "安装 " + action.package
            confirmText = action.detail + "\n\n安装由系统管理服务执行，失败会保留原配置。"
                      + (action.risk === "high" ? "\n高风险：显卡/内核模块变更可能需要重启，请确保已保存工作。" : "")
            confirmLabel = "安装"
            confirmDanger = action.risk === "high"
        } else if (action.kind === "unload") {
            confirmTitle = "卸载模块 " + action.module
            confirmText = "该操作会立即释放内核模块。若正在使用会被系统管理服务拒绝。"
            confirmLabel = "卸载"
            confirmDanger = true
        } else if (action.kind === "load") {
            confirmTitle = "加载模块 " + action.module
            confirmText = action.detail
            confirmLabel = "加载"
            confirmDanger = false
        }
        pendingAction = action
        mode = "confirm"
    }

    function performPending() {
        mode = ""
        if (!pendingAction || !backend) return
        var a = pendingAction
        var device = selectedDevice
        var deviceId = device ? String(device.id || "") : ""
        if (a.kind === "install") backend.installDriver(deviceId, a.package)
        else if (a.kind === "unload") backend.unloadModule(deviceId, a.module)
        else if (a.kind === "load") backend.loadModule(deviceId, a.module)
        else if (a.kind === "restore") backend.restoreDriverConfig()
        pendingAction = null
    }

    Connections {
        target: panel.backend
        ignoreUnknownSignals: true
        function onOperationFinished(ok, message) {
            if (!panel.active) return
            if (!ok) {
                panel.infoTitle = "操作失败"
                panel.infoText = message + (panel.backend ? "\n\n" + panel.backend.logTail(30) : "")
                panel.mode = "info"
            } else {
                panel.toastRequested(message)
            }
        }
    }

    visible: active
    anchors.fill: parent
    z: 1500
    focus: active

    Keys.onUpPressed: handleGamepadAction("up")
    Keys.onDownPressed: handleGamepadAction("down")
    Keys.onLeftPressed: handleGamepadAction("left")
    Keys.onRightPressed: handleGamepadAction("right")
    Keys.onReturnPressed: handleGamepadAction("confirm")
    Keys.onEnterPressed: handleGamepadAction("confirm")
    Keys.onSpacePressed: handleGamepadAction("confirm")

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0.08, 0.07, 0.06, 0.64)

        MouseArea {
            anchors.fill: parent
            onClicked: panel.close()
        }
    }

    Rectangle {
        id: card
        anchors.centerIn: parent
        width: Math.min(parent.width - theme.scale.w(80), theme.scale.w(1440))
        height: Math.min(parent.height - theme.scale.h(70), theme.scale.h(830))
        radius: Math.round(22 * theme.uiScale)
        color: theme.paper
        border.width: 1
        border.color: theme.hairline
        clip: true

        Column {
            anchors.fill: parent
            anchors.margins: Math.round(26 * theme.uiScale)
            spacing: Math.round(14 * theme.uiScale)

            // Header
            Row {
                width: parent.width
                spacing: Math.round(12 * theme.uiScale)

                LineGlyph {
                    width: Math.round(24 * theme.uiScale)
                    height: width
                    kind: "settings"
                    stroke: theme.accentWarm
                    anchors.verticalCenter: parent.verticalCenter
                }
                Column {
                    spacing: Math.round(2 * theme.uiScale)
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        text: "驱动管理"
                        font.pixelSize: Math.round(23 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: theme.ink
                    }
                    Text {
                        text: (backend ? backend.platform : "unknown") === "none"
                              ? "真实硬件 · 内核模块"
                              : "虚拟硬件 · " + (backend ? backend.platform : "")
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkMuted
                    }
                }
                Item { width: 1; height: 1; LayoutMirroring.enabled: false }
                Item { width: parent.width - Math.round(560 * theme.uiScale); height: 1 }
                Text {
                    text: "安全启动 " + (backend ? (backend.secureBoot === "enabled" ? "开启" :
                                               (backend.secureBoot === "disabled" ? "关闭" : "未知")) : "未知")
                    font.pixelSize: Math.round(12 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkMuted
                    anchors.verticalCenter: parent.verticalCenter
                }
                Rectangle {
                    width: Math.round(84 * theme.uiScale)
                    height: Math.round(32 * theme.uiScale)
                    radius: height / 2
                    color: refreshMouse.containsMouse ? theme.paperHover : "transparent"
                    border.width: 1
                    border.color: theme.hairline
                    Text {
                        anchors.centerIn: parent
                        text: backend && backend.refreshing ? "刷新中" : "刷新"
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                    MouseArea {
                        id: refreshMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: backend && !backend.refreshing
                        onClicked: backend.refresh()
                    }
                }
            }

            Rectangle { width: parent.width; height: 1; color: theme.hairline }

            Row {
                width: parent.width
                height: parent.height - Math.round(96 * theme.uiScale)
                spacing: Math.round(18 * theme.uiScale)

                // Device list
                Rectangle {
                    width: Math.round(430 * theme.uiScale)
                    height: parent.height
                    radius: Math.round(14 * theme.uiScale)
                    color: theme.paperSunken
                    clip: true

                    Column {
                        anchors.fill: parent
                        anchors.margins: Math.round(8 * theme.uiScale)
                        spacing: Math.round(4 * theme.uiScale)

                        Text {
                            text: "硬件设备 " + panel.devices.length
                            font.pixelSize: Math.round(12 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkMuted
                            leftPadding: Math.round(8 * theme.uiScale)
                            topPadding: Math.round(4 * theme.uiScale)
                        }

                        ListView {
                            id: deviceList
                            width: parent.width
                            height: parent.height - Math.round(30 * theme.uiScale)
                            clip: true
                            model: panel.devices
                            spacing: Math.round(3 * theme.uiScale)
                            interactive: true
                            boundsBehavior: Flickable.StopAtBounds

                            delegate: Rectangle {
                                id: deviceRow
                                required property var modelData
                                required property int index
                                readonly property bool selected: panel.deviceIndex === index
                                width: deviceList.width
                                height: Math.round(64 * theme.uiScale)
                                radius: Math.round(10 * theme.uiScale)
                                color: selected
                                       ? (panel.focusArea === "list" ? theme.focusSurface : theme.paperHover)
                                       : "transparent"
                                border.width: selected && panel.focusArea === "list" ? 2 : 0
                                border.color: theme.accentWarm

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: Math.round(10 * theme.uiScale)
                                    anchors.rightMargin: Math.round(10 * theme.uiScale)
                                    spacing: Math.round(10 * theme.uiScale)

                                    LineGlyph {
                                        width: Math.round(20 * theme.uiScale)
                                        height: width
                                        kind: panel.typeIcon(modelData.type)
                                        stroke: panel.statusColor(modelData.status)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    Column {
                                        width: parent.width - Math.round(52 * theme.uiScale)
                                        spacing: Math.round(3 * theme.uiScale)
                                        anchors.verticalCenter: parent.verticalCenter
                                        Text {
                                            width: parent.width
                                            text: modelData.name || modelData.id
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                            font.pixelSize: Math.round(13.5 * theme.uiScale)
                                            font.weight: selected ? Font.DemiBold : Font.Normal
                                            font.family: theme.fontFamily
                                            color: theme.ink
                                        }
                                        Text {
                                            width: parent.width
                                            text: panel.typeLabel(modelData.type) + " · "
                                                  + (modelData.driver || modelData.statusLabel || "")
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                            font.pixelSize: Math.round(12 * theme.uiScale)
                                            font.family: theme.fontFamily
                                            color: theme.inkMuted
                                        }
                                    }
                                    Rectangle {
                                        width: Math.round(7 * theme.uiScale)
                                        height: width
                                        radius: width / 2
                                        color: panel.statusColor(modelData.status)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        panel.deviceIndex = index
                                        panel.focusArea = "list"
                                        panel.actionIndex = 0
                                    }
                                }
                            }
                        }
                    }
                }

                // Details + actions
                Column {
                    width: parent.width - Math.round(448 * theme.uiScale)
                    height: parent.height
                    spacing: Math.round(10 * theme.uiScale)

                    Rectangle {
                        width: parent.width
                        height: Math.round(196 * theme.uiScale)
                        radius: Math.round(14 * theme.uiScale)
                        color: theme.paperCard
                        border.width: 1
                        border.color: theme.hairline

                        Column {
                            anchors.fill: parent
                            anchors.margins: Math.round(16 * theme.uiScale)
                            spacing: Math.round(5 * theme.uiScale)

                            Row {
                                width: parent.width
                                spacing: Math.round(10 * theme.uiScale)
                                Text {
                                    width: parent.width - Math.round(150 * theme.uiScale)
                                    text: panel.selectedDevice ? panel.selectedDevice.name : "未选择设备"
                                    elide: Text.ElideRight
                                    font.pixelSize: Math.round(18 * theme.uiScale)
                                    font.weight: Font.DemiBold
                                    font.family: theme.fontFamily
                                    color: theme.ink
                                }
                                Rectangle {
                                    width: Math.round(96 * theme.uiScale)
                                    height: Math.round(24 * theme.uiScale)
                                    radius: height / 2
                                    color: Qt.rgba(panel.statusColor(panel.selectedDevice ? panel.selectedDevice.status : "").r,
                                                   panel.statusColor(panel.selectedDevice ? panel.selectedDevice.status : "").g,
                                                   panel.statusColor(panel.selectedDevice ? panel.selectedDevice.status : "").b, 0.12)
                                    Text {
                                        anchors.centerIn: parent
                                        text: panel.selectedDevice ? panel.selectedDevice.statusLabel : "—"
                                        font.pixelSize: Math.round(12 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: panel.statusColor(panel.selectedDevice ? panel.selectedDevice.status : "")
                                    }
                                }
                            }
                            Text {
                                width: parent.width
                                text: panel.selectedDevice
                                      ? (panel.selectedDevice.details || "") : ""
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: theme.inkMuted
                            }
                            Grid {
                                width: parent.width
                                columns: 2
                                columnSpacing: Math.round(14 * theme.uiScale)
                                rowSpacing: Math.round(3 * theme.uiScale)
                                Text { text: "驱动模块"; font.pixelSize: Math.round(12 * theme.uiScale); font.family: theme.fontFamily; color: theme.inkFaint }
                                Text { text: panel.selectedDevice && panel.selectedDevice.module ? panel.selectedDevice.module : "无"; font.pixelSize: Math.round(12 * theme.uiScale); font.family: theme.fontFamily; color: theme.inkSecondary }
                                Text { text: "模块版本"; font.pixelSize: Math.round(12 * theme.uiScale); font.family: theme.fontFamily; color: theme.inkFaint }
                                Text { text: panel.selectedDevice && panel.selectedDevice.moduleVersion ? panel.selectedDevice.moduleVersion : "未知"; font.pixelSize: Math.round(12 * theme.uiScale); font.family: theme.fontFamily; color: theme.inkSecondary }
                                Text { text: "硬件 ID"; font.pixelSize: Math.round(12 * theme.uiScale); font.family: theme.fontFamily; color: theme.inkFaint }
                                Text { text: panel.selectedDevice ? ((panel.selectedDevice.vendorId || "----") + ":" + (panel.selectedDevice.deviceId || "----")) : "—"; font.pixelSize: Math.round(12 * theme.uiScale); font.family: theme.fontFamily; color: theme.inkSecondary }
                                Text { text: "图形加速"; font.pixelSize: Math.round(12 * theme.uiScale); font.family: theme.fontFamily; color: theme.inkFaint }
                                Text {
                                    text: panel.selectedDevice
                                          ? (panel.selectedDevice.acceleration === "hardware" ? "硬件加速"
                                             : (panel.selectedDevice.acceleration === "software" ? "软件渲染"
                                                : (panel.selectedDevice.acceleration === "virtual" ? "虚拟显示（3D 取决于 VM 设置）" : "未确认")))
                                          : "—"
                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                    font.family: theme.fontFamily
                                    color: theme.inkSecondary
                                }
                            }
                        }
                    }

                    Text {
                        text: "可用操作"
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkMuted
                    }

                    ListView {
                        id: actionList
                        width: parent.width
                        height: Math.min(parent.height - Math.round(240 * theme.uiScale),
                                         Math.round(54 * theme.uiScale) * Math.max(1, panel.actions.length))
                        model: panel.actions
                        spacing: Math.round(4 * theme.uiScale)
                        clip: true
                        interactive: true

                        delegate: Rectangle {
                            id: actionRow
                            required property var modelData
                            required property int index
                            readonly property bool focused: panel.focusArea === "actions"
                                                             && panel.actionIndex === index
                            width: actionList.width
                            height: Math.round(50 * theme.uiScale)
                            radius: Math.round(10 * theme.uiScale)
                            color: focused ? theme.focusSurface : theme.paperCard
                            border.width: focused ? 2 : 1
                            border.color: focused ? theme.accentWarm
                                                  : (modelData.risk === "high" ? theme.dangerSoft : theme.hairline)

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: Math.round(12 * theme.uiScale)
                                anchors.rightMargin: Math.round(12 * theme.uiScale)
                                spacing: Math.round(8 * theme.uiScale)
                                Column {
                                    width: parent.width - Math.round(80 * theme.uiScale)
                                    spacing: Math.round(2 * theme.uiScale)
                                    anchors.verticalCenter: parent.verticalCenter
                                    Text {
                                        width: parent.width
                                        text: modelData.label
                                        elide: Text.ElideRight
                                        font.pixelSize: Math.round(13 * theme.uiScale)
                                        font.weight: focused ? Font.DemiBold : Font.Normal
                                        font.family: theme.fontFamily
                                        color: modelData.risk === "high" ? theme.dangerSoft : theme.ink
                                    }
                                    Text {
                                        width: parent.width
                                        text: modelData.detail || ""
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                        font.pixelSize: Math.round(12 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: theme.inkMuted
                                    }
                                }
                                LineGlyph {
                                    width: Math.round(15 * theme.uiScale)
                                    height: width
                                    kind: "chevron-right"
                                    stroke: theme.inkFaint
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    panel.focusArea = "actions"
                                    panel.actionIndex = index
                                    panel.activateAction()
                                }
                            }
                        }
                    }

                    Rectangle {
                        visible: panel.jobVisible
                        width: parent.width
                        height: Math.min(Math.round(120 * theme.uiScale),
                                         Math.round(24 * theme.uiScale) +
                                         Math.round(11 * theme.uiScale) * Math.min(5, (panel.job.log ? panel.job.log.length : 0)))
                        radius: Math.round(10 * theme.uiScale)
                        color: theme.paperSunken

                        Column {
                            anchors.fill: parent
                            anchors.margins: Math.round(10 * theme.uiScale)
                            spacing: 2
                            Text {
                                width: parent.width
                                text: (panel.busy ? "执行中 · " : "") + String(panel.job.message || "")
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: panel.jobState === "failed" ? theme.dangerSoft : theme.inkSecondary
                            }
                            Repeater {
                                model: panel.job.log ? panel.job.log.slice(-3) : []
                                delegate: Text {
                                    width: parent.width
                                    text: modelData
                                    elide: Text.ElideRight
                                    maximumLineCount: 1
                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                    font.family: theme.fontFamily
                                    color: theme.inkMuted
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Confirm overlay
    Rectangle {
        visible: panel.mode === "confirm"
        anchors.fill: parent
        z: 20
        color: Qt.rgba(0.06, 0.05, 0.04, 0.58)
        MouseArea { anchors.fill: parent; onClicked: panel.mode = "" }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - theme.scale.w(160), theme.scale.w(720))
            height: Math.round(300 * theme.uiScale)
            radius: Math.round(18 * theme.uiScale)
            color: theme.paperElevated
            border.width: 1
            border.color: panel.confirmDanger ? theme.dangerSoft : theme.hairline

            Column {
                anchors.fill: parent
                anchors.margins: Math.round(26 * theme.uiScale)
                spacing: Math.round(12 * theme.uiScale)

                Text {
                    text: panel.confirmTitle
                    font.pixelSize: Math.round(20 * theme.uiScale)
                    font.weight: Font.DemiBold
                    font.family: theme.fontFamily
                    color: panel.confirmDanger ? theme.dangerSoft : theme.ink
                }
                Text {
                    width: parent.width
                    text: panel.confirmText
                    wrapMode: Text.WordWrap
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    lineHeight: 1.25
                    font.family: theme.fontFamily
                    color: theme.inkSecondary
                }
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: Math.round(14 * theme.uiScale)
                    Rectangle {
                        width: Math.round(130 * theme.uiScale)
                        height: Math.round(44 * theme.uiScale)
                        radius: height / 2
                        color: theme.paperCard
                        border.width: 1
                        border.color: theme.hairline
                        Text {
                            anchors.centerIn: parent
                            text: "取消"
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkSecondary
                        }
                        MouseArea { anchors.fill: parent; onClicked: panel.mode = "" }
                    }
                    Rectangle {
                        width: Math.round(160 * theme.uiScale)
                        height: Math.round(44 * theme.uiScale)
                        radius: height / 2
                        color: panel.confirmDanger ? theme.dangerSoft : theme.accentWarm
                        Text {
                            anchors.centerIn: parent
                            text: panel.confirmLabel
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            font.weight: Font.DemiBold
                            font.family: theme.fontFamily
                            color: "#FFFDF8"
                        }
                        MouseArea { anchors.fill: parent; onClicked: panel.performPending() }
                    }
                }
            }
        }
    }

    // Log / info overlay
    Rectangle {
        visible: panel.mode === "info"
        anchors.fill: parent
        z: 30
        color: Qt.rgba(0.06, 0.05, 0.04, 0.64)
        MouseArea { anchors.fill: parent; onClicked: panel.mode = "" }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - theme.scale.w(120), theme.scale.w(960))
            height: Math.min(parent.height - theme.scale.h(100), theme.scale.h(620))
            radius: Math.round(18 * theme.uiScale)
            color: theme.paperElevated
            border.width: 1
            border.color: theme.hairline

            Column {
                anchors.fill: parent
                anchors.margins: Math.round(22 * theme.uiScale)
                spacing: Math.round(10 * theme.uiScale)

                Row {
                    width: parent.width
                    Text {
                        width: parent.width - Math.round(120 * theme.uiScale)
                        text: panel.infoTitle
                        elide: Text.ElideRight
                        font.pixelSize: Math.round(18 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: theme.ink
                    }
                    Text {
                        text: "B 关闭"
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkFaint
                    }
                }
                Flickable {
                    width: parent.width
                    height: parent.height - Math.round(50 * theme.uiScale)
                    contentWidth: width
                    contentHeight: infoText.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    Text {
                        id: infoText
                        width: parent.width
                        text: panel.infoText
                        wrapMode: Text.WrapAnywhere
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                }
            }
        }
    }

    onActiveChanged: {
        if (active) forceActiveFocus()
    }
    onActionIndexChanged: {
        if (actionList && actionIndex >= 0)
            actionList.positionViewAtIndex(actionIndex, ListView.Contain)
    }
    onSelectedDeviceChanged: {
        var count = actions ? actions.length : 0
        if (actionIndex >= count) actionIndex = Math.max(0, count - 1)
    }
    onDeviceIndexChanged: {
        if (deviceList && deviceIndex >= 0)
            deviceList.positionViewAtIndex(deviceIndex, ListView.Contain)
    }
}
