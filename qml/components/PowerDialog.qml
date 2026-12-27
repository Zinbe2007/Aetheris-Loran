import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 全局系统菜单 (PowerDialog)
// =============================================================================
// 右下角浮层式菜单：设置与电源动作纵向排列。去掉说明文字，减少视觉噪声。
// FocusScope 完整隔离底层页面焦点，关闭后由 Main.qml 精确还原。
// =============================================================================

FocusScope {
    id: powerDialog
    z: 1000
    anchors.fill: parent

    required property Theme theme

    property bool isOpen: false
    property bool hostedInLayerShell: false
    property bool cursorVisible: true
    property int selectedIndex: 0
    property string pendingAction: ""
    property int confirmIndex: 0
    // 后端能力：由 Main.qml 绑定 systemService.can*。不可用的电源动作仍然
    // 显示在菜单里，但会明确标注“当前设备不支持”，绝不伪装成功。
    property bool suspendAvailable: true
    property string suspendUnavailableReason: "当前设备不支持待机"
    property bool restartAvailable: true
    property bool powerOffAvailable: true
    // 已提交电源动作后禁止再次触发（避免双击/长按重复关机或重启）。
    property bool executing: false
    // 最近一次不可用动作的提示，供键盘/遥控器用户获得真实原因。
    property string unavailableNotice: ""

    // 第三方前台应用上下文（用于全局系统菜单内切换输入模式）
    property bool hasExternalApp: false
    property string externalAppName: ""
    property string externalAppId: ""
    property string externalInputMode: "pointer" // "pointer" | "passthrough"
    property int runningTaskCount: 0

    signal settingsRequested()
    signal terminalRequested()
    signal taskSwitcherRequested()
    signal inputModeToggleRequested()
    signal returnHomeRequested()
    signal powerOffRequested()
    signal restartRequested()
    signal suspendRequested()
    signal actionUnavailable(string actionId, string reason)
    signal pluginMenuItemTriggered(var entry)
    signal cancelled()
    signal dialogClosed()

    // 由宿主声明式扩展点 (topbar_menu_item) 注入的可选系统菜单项；默认为空。
    property var pluginMenuItems: []

    visible: hostedInLayerShell ? isOpen : (opacity > 0.001)
    opacity: isOpen ? 1.0 : 0.0

    Behavior on opacity {
        NumberAnimation {
            duration: powerDialog.theme.animDurationNormal
            easing.type: Easing.OutCubic
        }
    }

    readonly property var options: {
        var base = []
        base.push({ id: "suspend",  title: "休眠 / 待机", icon: "moon",
          available: suspendAvailable,
          unavailableReason: suspendUnavailableReason || "当前设备不支持待机" })
        base.push({ id: "restart",  title: "重启", icon: "restart",
          available: restartAvailable,
          unavailableReason: "当前权限策略不允许重启（systemd-logind CanReboot=no）" })
        base.push({ id: "poweroff", title: "关机", icon: "power",
          available: powerOffAvailable,
          unavailableReason: "当前权限策略不允许关机（systemd-logind CanPowerOff=no）" })
        base.push({ id: "cancel", title: "取消", icon: "cancel", available: true })
        return base
    }

    function openDialog() {
        selectedIndex = 0
        executing = false
        unavailableNotice = ""
        isOpen = true
        forceActiveFocus()
    }

    function closeDialog() {
        // 已提交的电源动作不允许被 Esc/返回取消，否则界面会假装“已取消”
        // 而系统仍在关机；此时只允许动作继续完成。
        if (executing) return
        pendingAction = ""
        unavailableNotice = ""
        isOpen = false
        dialogClosed()
    }

    // 后端拒绝/失败时由 Main.qml 调用，恢复可操作状态并给出真实原因。
    function abortAction(reason) {
        executing = false
        unavailableNotice = reason || ""
    }

    function actionTitle(id) {
        if (id === "poweroff") return "关机"
        if (id === "restart") return "重启"
        if (id === "suspend") return "待机"
        return "操作"
    }

    function requestAction(id) {
        if (executing) return
        var opt = null
        for (var i = 0; i < options.length; ++i) {
            if (options[i].id === id) { opt = options[i]; break }
        }
        if (opt && opt.available === false) {
            unavailableNotice = opt.unavailableReason || "当前设备不支持该操作"
            actionUnavailable(id, unavailableNotice)
            return
        }
        pendingAction = id
        // 默认焦点落在“取消”(1)，防止遥控器/手柄连按误触待机/重启/关机
        confirmIndex = 1
        unavailableNotice = ""
        forceActiveFocus()
    }

    function cancelPendingAction() {
        if (executing) return
        pendingAction = ""
        unavailableNotice = ""
        confirmIndex = 1
        forceActiveFocus()
    }

    function confirmPendingAction() {
        if (executing) return
        var action = pendingAction
        if (action === "") return
        pendingAction = ""
        closeDialog()
        // 关闭菜单后再进入“执行中”锁定：Main.qml 会显示真实状态，
        // 失败时调用 abortAction() 解锁并给出原因。
        executing = true
        if (action === "poweroff") powerOffRequested()
        else if (action === "restart") restartRequested()
        else if (action === "suspend") suspendRequested()
        else executing = false
    }

    function activateCurrentOption() {
        if (executing) return
        var opt = options[selectedIndex]
        if (!opt) return

        if (opt.id === "toggle_input_mode") {
            inputModeToggleRequested()
            return
        } else if (opt.id === "return_home") {
            returnHomeRequested()
            closeDialog()
        } else if (opt.id === "task_switcher") {
            closeDialog()
            taskSwitcherRequested()
        } else if (opt.id === "terminal") {
            terminalRequested()
            closeDialog()
        } else if (opt.id === "settings") {
            settingsRequested()
            closeDialog()
        } else if (String(opt.id).indexOf("plugin_ep:") === 0 && opt.pluginEntry) {
            pluginMenuItemTriggered(opt.pluginEntry)
            closeDialog()
        } else if (opt.id === "poweroff" || opt.id === "restart" || opt.id === "suspend") {
            requestAction(opt.id)
        } else {
            closeDialog()
            cancelled()
        }
    }

    Keys.onLeftPressed: { /* 纵向菜单，左键保持 */ }
    Keys.onRightPressed: { /* 纵向菜单，右键保持 */ }
    Keys.onUpPressed: {
        if (pendingAction !== "") { confirmIndex = 0; return }
        selectedIndex = (selectedIndex > 0) ? selectedIndex - 1 : options.length - 1
    }
    Keys.onDownPressed: {
        if (pendingAction !== "") { confirmIndex = 1; return }
        selectedIndex = (selectedIndex < options.length - 1) ? selectedIndex + 1 : 0
    }
    Keys.onReturnPressed: {
        if (pendingAction !== "") {
            if (confirmIndex === 0) confirmPendingAction()
            else pendingAction = ""
        } else activateCurrentOption()
    }
    Keys.onEnterPressed: {
        if (pendingAction !== "") {
            if (confirmIndex === 0) confirmPendingAction()
            else pendingAction = ""
        } else activateCurrentOption()
    }
    Keys.onSelectPressed: {
        if (pendingAction !== "") {
            if (confirmIndex === 0) confirmPendingAction()
            else pendingAction = ""
        } else activateCurrentOption()
    }
    Keys.onSpacePressed: {
        if (pendingAction !== "") {
            if (confirmIndex === 0) confirmPendingAction()
            else pendingAction = ""
        } else activateCurrentOption()
    }
    Keys.onBackPressed: {
        if (pendingAction !== "") cancelPendingAction()
        else closeDialog()
    }
    Keys.onEscapePressed: {
        if (pendingAction !== "") cancelPendingAction()
        else closeDialog()
    }

    // 二次确认层：关机/重启/待机不得一键直接执行。
    // z 序必须高于 backdrop 与右侧菜单卡，否则鼠标点击“确认”会被菜单卡/
    // 遮罩命中（离屏实测曾把 poweroff 误改成 restart）。
    Rectangle {
        z: 30
        visible: powerDialog.pendingAction !== ""
        anchors.fill: parent
        color: powerDialog.theme.scrim
        opacity: 0.55
    }

    Rectangle {
        z: 31
        visible: powerDialog.pendingAction !== ""
        anchors.centerIn: parent
        width: Math.min(Math.round(420 * powerDialog.theme.uiScale), powerDialog.width - 2 * powerDialog.theme.safeMarginH)
        height: confirmColumn.height + Math.round(36 * powerDialog.theme.uiScale)
        radius: Math.round(18 * powerDialog.theme.uiScale)
        color: powerDialog.theme.paperElevated
        border.width: 1
        border.color: powerDialog.theme.hairlineStrong

        Column {
            id: confirmColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Math.round(20 * powerDialog.theme.uiScale)
            spacing: Math.round(12 * powerDialog.theme.uiScale)

            Text {
                width: parent.width
                text: "确认" + powerDialog.actionTitle(powerDialog.pendingAction) + "？"
                font.pixelSize: Math.round(20 * powerDialog.theme.uiScale)
                font.weight: Font.DemiBold
                font.family: powerDialog.theme.fontFamily
                color: powerDialog.theme.ink
            }
            Text {
                width: parent.width
                text: "该操作会中断当前播放、下载或未保存的工作。"
                wrapMode: Text.WordWrap
                font.pixelSize: Math.round(13 * powerDialog.theme.uiScale)
                font.family: powerDialog.theme.fontFamily
                color: powerDialog.theme.inkSecondary
            }
            Rectangle {
                width: parent.width
                height: Math.round(42 * powerDialog.theme.uiScale)
                radius: Math.round(10 * powerDialog.theme.uiScale)
                color: powerDialog.confirmIndex === 0 ? powerDialog.theme.focusWarm : powerDialog.theme.paperCard
                Text {
                    anchors.centerIn: parent
                    text: "确认" + powerDialog.actionTitle(powerDialog.pendingAction)
                    font.pixelSize: Math.round(14 * powerDialog.theme.uiScale)
                    font.family: powerDialog.theme.fontFamily
                    color: powerDialog.confirmIndex === 0 ? "#FFFFFF" : powerDialog.theme.ink
                }
                MouseArea { anchors.fill: parent; onClicked: { powerDialog.confirmIndex = 0; powerDialog.confirmPendingAction() } }
            }
            Rectangle {
                width: parent.width
                height: Math.round(42 * powerDialog.theme.uiScale)
                radius: Math.round(10 * powerDialog.theme.uiScale)
                color: powerDialog.confirmIndex === 1 ? powerDialog.theme.focusWarm : powerDialog.theme.paperCard
                Text {
                    anchors.centerIn: parent
                    text: "取消"
                    font.pixelSize: Math.round(14 * powerDialog.theme.uiScale)
                    font.family: powerDialog.theme.fontFamily
                    color: powerDialog.confirmIndex === 1 ? "#FFFFFF" : powerDialog.theme.ink
                }
                MouseArea { anchors.fill: parent; onClicked: { powerDialog.confirmIndex = 1; powerDialog.pendingAction = "" } }
            }
        }
    }

    // 轻遮罩：保留底层界面轮廓，避免纯黑压屏
    Rectangle {
        id: backdrop
        z: 10
        anchors.fill: parent
        color: powerDialog.theme.scrim
        opacity: 0.42

        MouseArea {
            anchors.fill: parent
            onClicked: {
                powerDialog.closeDialog()
                powerDialog.cancelled()
            }
        }
    }

    // 右下角菜单卡片
    Rectangle {
        id: dialogCard
        z: 20
        // 确认期间禁用并淡出菜单卡：避免鼠标/手柄误触改成另一个电源动作。
        enabled: powerDialog.pendingAction === "" && !powerDialog.executing
        opacity: powerDialog.pendingAction === "" ? 1.0 : 0.0
        Behavior on opacity { NumberAnimation { duration: 110 } }
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: powerDialog.theme.safeMarginH
        anchors.bottomMargin: powerDialog.theme.safeMarginV
        width: Math.round(372 * powerDialog.theme.uiScale)
        height: menuColumn.height + Math.round(40 * powerDialog.theme.uiScale)
        radius: Math.round(22 * powerDialog.theme.uiScale)
        color: powerDialog.theme.paperElevated
        border.width: 1
        border.color: powerDialog.theme.hairlineStrong

        scale: powerDialog.isOpen ? 1.0 : 0.96
        transformOrigin: Item.BottomRight
        Behavior on scale {
            NumberAnimation {
                duration: powerDialog.theme.animDurationNormal
                easing.type: Easing.OutCubic
            }
        }

        Column {
            id: menuColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Math.round(20 * powerDialog.theme.uiScale)
            anchors.topMargin: Math.round(20 * powerDialog.theme.uiScale)
            spacing: Math.round(4 * powerDialog.theme.uiScale)

            Text {
                text: powerDialog.hasExternalApp && powerDialog.externalAppName.length > 0
                      ? ("Aetheris  ·  " + powerDialog.externalAppName)
                      : "Aetheris"
                elide: Text.ElideRight
                width: parent.width - Math.round(12 * powerDialog.theme.uiScale)
                font.pixelSize: Math.round(12 * powerDialog.theme.uiScale)
                font.weight: Font.DemiBold
                font.family: powerDialog.theme.fontFamily
                color: powerDialog.theme.inkMuted
                leftPadding: Math.round(12 * powerDialog.theme.uiScale)
                bottomPadding: Math.round(4 * powerDialog.theme.uiScale)
            }

            Text {
                visible: powerDialog.unavailableNotice.length > 0
                width: parent.width
                text: powerDialog.unavailableNotice
                wrapMode: Text.WordWrap
                font.pixelSize: Math.round(12 * powerDialog.theme.uiScale)
                font.family: powerDialog.theme.fontFamily
                color: powerDialog.theme.dangerSoft
                leftPadding: Math.round(12 * powerDialog.theme.uiScale)
                bottomPadding: Math.round(4 * powerDialog.theme.uiScale)
            }

            Repeater {
                model: powerDialog.options

                delegate: Rectangle {
                    id: optionCard
                    required property var modelData
                    required property int index
                    readonly property bool isSelected: (index === powerDialog.selectedIndex)
                    readonly property bool isAvailable: modelData.available !== false

                    width: parent.width
                    height: Math.round(50 * powerDialog.theme.uiScale)
                    radius: Math.round(12 * powerDialog.theme.uiScale)
                    color: isSelected ? powerDialog.theme.focusInk : "transparent"
                    border.width: isSelected ? 1 : 0
                    border.color: powerDialog.theme.accentWarm
                    opacity: isAvailable ? 1.0 : 0.52

                    Behavior on color { ColorAnimation { duration: 110 } }

                    Row {
                        anchors.fill: parent
                        anchors.leftMargin: Math.round(14 * powerDialog.theme.uiScale)
                        anchors.rightMargin: Math.round(14 * powerDialog.theme.uiScale)
                        spacing: Math.round(14 * powerDialog.theme.uiScale)

                        LineGlyph {
                            width: Math.round(20 * powerDialog.theme.uiScale)
                            height: Math.round(20 * powerDialog.theme.uiScale)
                            kind: optionCard.modelData.icon
                            stroke: optionCard.isSelected
                                    ? powerDialog.theme.focusInkText
                                    : (optionCard.modelData.id === "poweroff"
                                       ? powerDialog.theme.dangerSoft
                                       : powerDialog.theme.iconInk)
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Text {
                            text: optionCard.modelData.title
                            font.pixelSize: Math.round(15 * powerDialog.theme.uiScale)
                            font.weight: (optionCard.isSelected || optionCard.modelData.highlight) ? Font.DemiBold : Font.Normal
                            font.family: powerDialog.theme.fontFamily
                            color: optionCard.isSelected
                                   ? powerDialog.theme.focusInkText
                                   : powerDialog.theme.ink
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Rectangle {
                            visible: Boolean(optionCard.modelData.badge)
                            anchors.verticalCenter: parent.verticalCenter
                            height: Math.round(24 * powerDialog.theme.uiScale)
                            width: modeBadgeText.implicitWidth + Math.round(14 * powerDialog.theme.uiScale)
                            radius: height / 2
                            color: optionCard.isSelected
                                   ? Qt.rgba(powerDialog.theme.focusInkText.r,
                                             powerDialog.theme.focusInkText.g,
                                             powerDialog.theme.focusInkText.b, 0.16)
                                   : Qt.rgba(powerDialog.theme.accentWarm.r,
                                             powerDialog.theme.accentWarm.g,
                                             powerDialog.theme.accentWarm.b, 0.18)

                            Text {
                                id: modeBadgeText
                                anchors.centerIn: parent
                                text: String(optionCard.modelData.badge || "")
                                font.pixelSize: Math.round(12 * powerDialog.theme.uiScale)
                                font.weight: Font.Medium
                                font.family: powerDialog.theme.fontFamily
                                color: optionCard.isSelected
                                       ? powerDialog.theme.focusInkText
                                       : powerDialog.theme.accentWarm
                            }
                        }

                        Text {
                            visible: !optionCard.isAvailable
                            text: "不支持"
                            font.pixelSize: Math.round(12 * powerDialog.theme.uiScale)
                            font.family: powerDialog.theme.fontFamily
                            color: optionCard.isSelected
                                   ? powerDialog.theme.focusInkTextMuted
                                   : powerDialog.theme.textOnLightMuted
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: {
                            if (powerDialog.cursorVisible)
                                powerDialog.selectedIndex = optionCard.index
                        }
                        onPositionChanged: {
                            if (powerDialog.cursorVisible && powerDialog.selectedIndex !== optionCard.index)
                                powerDialog.selectedIndex = optionCard.index
                        }
                        onClicked: {
                            powerDialog.selectedIndex = optionCard.index
                            powerDialog.activateCurrentOption()
                        }
                    }
                }
            }
        }
    }
}
