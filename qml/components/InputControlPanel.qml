import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 设置页「控制与按键」面板 (InputControlPanel)
// =============================================================================
// 严格职责边界：
//   - 仅承载交互语义动作映射、swap_ab、reserve_guide_for_steam、按 app_id 策略与恢复默认；
//   - 不展示硬件外设清单、电量、回退摇杆光标或闲置光标隐藏（全部归属「输入设备」）；
//   - 严格按真实活跃设备隔离录制，切换分区/卸载时立即取消录制，避免串设备录入；
//   - 按键录制与冲突确认弹窗由外层 SettingsPage 在视口居中承载，关闭后精准恢复触发项焦点。
// =============================================================================

Column {
    id: panel
    width: parent ? parent.width : Math.round(760 * uiScale)
    spacing: Math.round(12 * uiScale)

    required property Theme theme
    property var gamepadService: null
    property var inputModeController: null
    property var settingsHost: null
    // 由 SettingsPage 二级导航驱动：gamepad | remote | keyboard_mouse | app_policies
    property string sectionMode: "gamepad"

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

    readonly property string liveDeviceType: {
        var raw = gamepadService ? String(gamepadService.activeDeviceType || "keyboard_mouse") : "keyboard_mouse"
        if (raw === "gamepad") return "gamepad"
        if (raw === "remote") return "remote"
        return "keyboard_mouse"
    }
    readonly property bool isDeviceSection: sectionMode === "gamepad"
                                            || sectionMode === "remote"
                                            || sectionMode === "keyboard_mouse"
    readonly property bool isSectionWritable: isDeviceSection && sectionMode === liveDeviceType

    // 录制态 / 冲突确认态（由 SettingsPage 居中弹窗渲染）
    property string capturingAction: ""
    property string conflictKey: ""
    property string conflictAction: ""
    property string conflictTargetAction: ""
    property var triggerRowRef: null
    readonly property bool captureModalOpen: capturingAction !== "" || conflictKey !== ""

    readonly property var allActionRows: [
        { id: "confirm", label: "确认", locked: true, required: true, onlyDevice: "" },
        { id: "back", label: "返回", locked: true, required: true, onlyDevice: "" },
        { id: "home", label: "主页", locked: true, required: true, onlyDevice: "remote" },
        { id: "nav_up", label: "方向上", locked: true, required: true, onlyDevice: "" },
        { id: "nav_down", label: "方向下", locked: true, required: true, onlyDevice: "" },
        { id: "nav_left", label: "方向左", locked: true, required: true, onlyDevice: "" },
        { id: "nav_right", label: "方向右", locked: true, required: true, onlyDevice: "" },
        { id: "open_multitask", label: "多任务切换", locked: false, required: true, onlyDevice: "" },
        { id: "open_multitask_backup", label: "多任务备用", locked: false, required: false, onlyDevice: "" },
        { id: "context_menu", label: "上下文操作", locked: false, required: false, onlyDevice: "" },
        { id: "search", label: "搜索 / 地址栏", locked: false, required: false, onlyDevice: "" },
        { id: "prev_tab", label: "上一标签 / 分类", locked: false, required: false, onlyDevice: "" },
        { id: "next_tab", label: "下一标签 / 分类", locked: false, required: false, onlyDevice: "" },
        { id: "volume_down", label: "音量减", locked: false, required: false, onlyDevice: "" },
        { id: "volume_up", label: "音量加", locked: false, required: false, onlyDevice: "" },
        { id: "mute", label: "静音", locked: false, required: false, onlyDevice: "" }
    ]

    readonly property var actionRows: {
        var out = []
        for (var i = 0; i < allActionRows.length; ++i) {
            var r = allActionRows[i]
            if (r.onlyDevice.length === 0 || r.onlyDevice === sectionMode)
                out.push(r)
        }
        return out
    }

    readonly property var appModeOptions: [
        { id: "passthrough", label: "原生直通" },
        { id: "app_mapped", label: "按 app_id 映射" },
        { id: "pointer", label: "摇杆光标" }
    ]

    readonly property var savedProfileList: {
        var out = []
        if (!inputModeController || !inputModeController.savedProfiles)
            return out
        var map = inputModeController.savedProfiles
        var keys = Object.keys(map).sort()
        for (var i = 0; i < keys.length; ++i) {
            var appId = keys[i]
            var entry = map[appId]
            var mode = (entry && entry.mode) ? String(entry.mode) : String(entry || "pointer")
            out.push({ appId: appId, mode: mode })
        }
        return out
    }

    function deviceLabel(devId) {
        if (devId === "gamepad") return "手柄"
        if (devId === "remote") return "遥控器"
        return "键鼠"
    }

    function actionLabel(actionId) {
        for (var i = 0; i < allActionRows.length; ++i) {
            if (allActionRows[i].id === actionId)
                return allActionRows[i].label
        }
        return actionId
    }

    function appModeLabel(modeId) {
        for (var i = 0; i < appModeOptions.length; ++i) {
            if (appModeOptions[i].id === modeId)
                return appModeOptions[i].label
        }
        return modeId
    }

    function cycleAppMode(appId, currentMode, delta) {
        if (!inputModeController || !appId) return
        var idx = 0
        for (var i = 0; i < appModeOptions.length; ++i) {
            if (appModeOptions[i].id === currentMode) {
                idx = i
                break
            }
        }
        var nextIdx = (idx + delta + appModeOptions.length) % appModeOptions.length
        var nextMode = appModeOptions[nextIdx]
        inputModeController.setAppInputMode(appId, nextMode.id, true)
        toastRequested(appId + "：" + nextMode.label + (nextMode.id === "passthrough" ? "（豁免 A/B 互换）" : ""))
    }

    function bindingDisplay(actionId) {
        if (!gamepadService) return "未绑定"
        var val = String(gamepadService.bindingFor(sectionMode, actionId) || "")
        return val.length > 0 ? val : "未绑定"
    }

    function restoreTriggerFocus() {
        var target = triggerRowRef
        triggerRowRef = null
        if (!settingsHost) return
        Qt.callLater(function() {
            if (target && target.parent)
                settingsHost.focusRow(target)
            else
                settingsHost.focusSettings()
        })
    }

    function startCapture(actionId, rowRef) {
        if (!isSectionWritable) {
            toastRequested("请使用「" + deviceLabel(sectionMode) + "」操作以录制此项")
            return
        }
        triggerRowRef = rowRef || null
        conflictKey = ""
        conflictAction = ""
        conflictTargetAction = ""
        capturingAction = actionId
        if (gamepadService)
            gamepadService.startKeyCapture(sectionMode, actionId)
    }

    function cancelCapture() {
        var hadModal = captureModalOpen
        capturingAction = ""
        conflictKey = ""
        conflictAction = ""
        conflictTargetAction = ""
        if (gamepadService)
            gamepadService.cancelKeyCapture()
        if (hadModal)
            restoreTriggerFocus()
    }

    function dismissConflict() {
        conflictKey = ""
        conflictAction = ""
        conflictTargetAction = ""
        restoreTriggerFocus()
    }

    function confirmOverwriteConflict() {
        if (!gamepadService || conflictTargetAction === "" || conflictKey === "")
            return
        gamepadService.setKeyBinding(sectionMode, conflictTargetAction, conflictKey, true)
        conflictKey = ""
        conflictAction = ""
        conflictTargetAction = ""
        restoreTriggerFocus()
    }

    function submitKeyboardCaptureEvent(event) {
        if (capturingAction === "" || sectionMode !== "keyboard_mouse")
            return false
        if (event.key === Qt.Key_Escape) {
            cancelCapture()
            return true
        }
        if (gamepadService) {
            var kname = event.text ? event.text.toUpperCase() : ("KEY_" + event.key)
            if (event.key === Qt.Key_PageUp) kname = "PGUP"
            else if (event.key === Qt.Key_PageDown) kname = "PGDN"
            else if (event.key === Qt.Key_Menu) kname = "CONTEXT_MENU"
            else if (event.key === Qt.Key_VolumeUp) kname = "XF86VOL+"
            else if (event.key === Qt.Key_VolumeDown) kname = "XF86VOL-"
            else if (event.key === Qt.Key_VolumeMute) kname = "XF86MUTE"
            else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) kname = "ENTER"
            else if (event.key === Qt.Key_Space) kname = "SPACE"
            gamepadService.submitExternalCaptureKey("keyboard_mouse", kname)
            return true
        }
        return false
    }

    onSectionModeChanged: {
        // 严格隔离：切换设备分类时立即退出录制态，防止串设备录入。
        if (capturingAction !== "" || conflictKey !== "") {
            capturingAction = ""
            conflictKey = ""
            conflictAction = ""
            conflictTargetAction = ""
            triggerRowRef = null
            if (gamepadService) gamepadService.cancelKeyCapture()
        }
        if (sectionMode === "app_policies" && inputModeController)
            inputModeController.refreshProfiles()
    }

    Component.onCompleted: {
        if (gamepadService && typeof gamepadService.refreshControlConfig === "function")
            gamepadService.refreshControlConfig()
        if (inputModeController && typeof inputModeController.refreshProfiles === "function")
            inputModeController.refreshProfiles()
    }

    Component.onDestruction: {
        if (capturingAction !== "" && gamepadService)
            gamepadService.cancelKeyCapture()
    }

    Connections {
        target: panel.gamepadService
        ignoreUnknownSignals: true

        function onKeyCaptureStateChanged() {
            if (!panel.gamepadService) return
            var st = panel.gamepadService.keyCaptureState || ({})
            if (st.active === true) {
                panel.capturingAction = String(st.action || "")
                return
            }
            var reason = String(st.reason || "")
            if (reason === "captured") {
                var key = String(st.capturedKey || "")
                var act = String(st.action || panel.capturingAction)
                var conflict = String(st.conflictAction || "")
                panel.capturingAction = ""
                if (conflict.length > 0) {
                    panel.conflictKey = key
                    panel.conflictAction = conflict
                    panel.conflictTargetAction = act
                } else if (key.length > 0) {
                    panel.gamepadService.setKeyBinding(panel.sectionMode, act, key, false)
                    panel.restoreTriggerFocus()
                } else {
                    panel.restoreTriggerFocus()
                }
            } else {
                var wasOpen = panel.capturingAction !== ""
                panel.capturingAction = ""
                if (reason === "timeout")
                    panel.toastRequested("按键录制超时")
                else if (reason === "device_mismatch")
                    panel.toastRequested("请使用对应设备操作以调整此项")
                if (wasOpen)
                    panel.restoreTriggerFocus()
            }
        }

        function onKeyBindingResult(ok, deviceType, action, key, errorCode, message, conflictAct) {
            if (!ok) {
                if (errorCode === "conflict" && conflictAct.length > 0) {
                    panel.conflictKey = key
                    panel.conflictAction = conflictAct
                    panel.conflictTargetAction = action
                } else {
                    panel.toastRequested(message || "按键保存失败")
                    panel.restoreTriggerFocus()
                }
            } else {
                panel.toastRequested("已更新「" + panel.deviceLabel(deviceType) + "」键位")
            }
        }
    }

    // -------------------------------------------------------------------------
    // 统一行组件（兼容 SettingsPage 遥控器/手柄焦点链）
    // -------------------------------------------------------------------------
    component ControlRow: Rectangle {
        id: row
        property bool isSettingRow: true
        property bool navEnabled: true
        property string title: ""
        property string subtitle: ""
        property string controlType: "action" // toggle | action | choice | static
        property string actionLabel: ""
        property string valueText: ""
        property bool checked: false
        property bool lockedState: false
        property bool mutedState: false
        property var activateAction: null
        property var leftAction: null
        property var rightAction: null

        readonly property bool isFocused: panel.settingsHost ? panel.settingsHost.rowIsFocused(row) : false

        width: parent ? parent.width : Math.round(760 * panel.uiScale)
        height: Math.round((subtitle.length > 0 ? 68 : 58) * panel.uiScale)
        radius: Math.round(12 * panel.uiScale)
        color: isFocused ? panel.focusSurface : panel.cardBg
        border.width: isFocused ? 2 : 1
        border.color: isFocused ? panel.focusInk : panel.lineSubtle
        opacity: mutedState ? 0.62 : 1.0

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
            spacing: Math.round(12 * panel.uiScale)

            Column {
                width: parent.width - Math.round(192 * panel.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2

                Text {
                    text: row.title
                    width: parent.width
                    elide: Text.ElideRight
                    font.family: panel.theme.fontFamily
                    font.pixelSize: Math.round(15 * panel.uiScale)
                    font.weight: Font.Medium
                    color: panel.ink
                }

                Text {
                    visible: row.subtitle.length > 0
                    text: row.subtitle
                    width: parent.width
                    elide: Text.ElideRight
                    font.family: panel.theme.fontFamily
                    font.pixelSize: Math.round(12 * panel.uiScale)
                    color: panel.inkMuted
                }
            }

            Item {
                width: Math.round(180 * panel.uiScale)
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

                // Action / 键帽按钮
                Rectangle {
                    visible: row.controlType === "action"
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(Math.round(112 * panel.uiScale), keyBtnTxt.implicitWidth + Math.round(24 * panel.uiScale))
                    height: Math.round(34 * panel.uiScale)
                    radius: Math.round(10 * panel.uiScale)
                    color: row.isFocused ? Qt.rgba(panel.accent.r, panel.accent.g, panel.accent.b, 0.14) : panel.cardElevated
                    border.width: 1
                    border.color: row.isFocused ? panel.accent : panel.lineSubtle

                    Text {
                        id: keyBtnTxt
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

                // 只读锁定键帽
                Rectangle {
                    visible: row.controlType === "static"
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(Math.round(92 * panel.uiScale), roTxt.implicitWidth + Math.round(22 * panel.uiScale))
                    height: Math.round(32 * panel.uiScale)
                    radius: Math.round(10 * panel.uiScale)
                    color: panel.cardSunken
                    border.width: 1
                    border.color: panel.lineSubtle

                    Text {
                        id: roTxt
                        anchors.centerIn: parent
                        text: row.valueText
                        font.family: panel.theme.fontFamily
                        font.pixelSize: Math.round(12.5 * panel.uiScale)
                        font.weight: Font.Medium
                        color: panel.inkSecondary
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
    // 设备隔离只读提示横幅（非当前活跃设备时显示）
    // -------------------------------------------------------------------------
    Rectangle {
        visible: panel.isDeviceSection && !panel.isSectionWritable
        width: parent.width
        height: isoTxt.implicitHeight + Math.round(22 * panel.uiScale)
        radius: Math.round(12 * panel.uiScale)
        color: Qt.rgba(panel.accent.r, panel.accent.g, panel.accent.b, 0.12)
        border.width: 1
        border.color: panel.accent

        Text {
            id: isoTxt
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Math.round(16 * panel.uiScale)
            wrapMode: Text.WordWrap
            text: "当前活跃设备：「" + panel.deviceLabel(panel.liveDeviceType)
                  + "」· 请使用「" + panel.deviceLabel(panel.sectionMode) + "」操作以录制此项（只读预览）"
            font.family: panel.theme.fontFamily
            font.pixelSize: Math.round(13 * panel.uiScale)
            font.weight: Font.Medium
            color: panel.ink
        }
    }

    // -------------------------------------------------------------------------
    // 手柄专属策略（swap_ab / Guide 键保留）
    // -------------------------------------------------------------------------
    Column {
        visible: panel.sectionMode === "gamepad"
        width: parent.width
        spacing: Math.round(10 * panel.uiScale)

        ControlRow {
            id: swapAbRow
            title: "A/B 语义互换"
            subtitle: (panel.gamepadService && panel.gamepadService.swapAb)
                      ? "B 确认 · A 返回（原生直通应用豁免）"
                      : "A 确认 · B 返回（原生直通应用豁免）"
            controlType: "toggle"
            checked: panel.gamepadService && panel.gamepadService.swapAb === true
            enabled: panel.isSectionWritable
            navEnabled: panel.isSectionWritable
            mutedState: !panel.isSectionWritable
            activateAction: function() {
                if (panel.isSectionWritable && panel.gamepadService)
                    panel.gamepadService.setControlOption("swap_ab", !panel.gamepadService.swapAb)
            }
        }

        ControlRow {
            id: reserveGuideRow
            title: "原生直通游戏保留 Guide 键"
            subtitle: "开启后可通过 View 或 Alt+Tab 打开多任务"
            controlType: "toggle"
            checked: panel.gamepadService && panel.gamepadService.reserveGuideForSteam === true
            enabled: panel.isSectionWritable
            navEnabled: panel.isSectionWritable
            mutedState: !panel.isSectionWritable
            activateAction: function() {
                if (panel.isSectionWritable && panel.gamepadService)
                    panel.gamepadService.setControlOption("reserve_guide_for_steam", !panel.gamepadService.reserveGuideForSteam)
            }
        }
    }

    // -------------------------------------------------------------------------
    // 三端语义动作映射列表
    // -------------------------------------------------------------------------
    Column {
        visible: panel.isDeviceSection
        width: parent.width
        spacing: Math.round(8 * panel.uiScale)

        Repeater {
            model: panel.isDeviceSection ? panel.actionRows : []
            delegate: ControlRow {
                id: bindRow
                required property var modelData
                title: modelData.label
                subtitle: modelData.locked ? "核心动作 · 锁定"
                          : (modelData.required ? "不可留空" : "")
                controlType: modelData.locked ? "static" : "action"
                valueText: panel.bindingDisplay(modelData.id)
                actionLabel: panel.capturingAction === modelData.id
                             ? "等待按键..."
                             : panel.bindingDisplay(modelData.id)
                enabled: !modelData.locked && panel.isSectionWritable
                navEnabled: !modelData.locked && panel.isSectionWritable
                mutedState: !panel.isSectionWritable && !modelData.locked
                activateAction: function() { panel.startCapture(modelData.id, bindRow) }
            }
        }

        Item { width: 1; height: Math.round(4 * panel.uiScale) }

        ControlRow {
            id: resetRow
            title: "恢复默认键位"
            subtitle: "仅重置「" + panel.deviceLabel(panel.sectionMode) + "」键位"
            controlType: "action"
            actionLabel: "恢复默认"
            enabled: panel.isSectionWritable
            navEnabled: panel.isSectionWritable
            mutedState: !panel.isSectionWritable
            activateAction: function() {
                if (!panel.isSectionWritable || !panel.gamepadService) return
                panel.gamepadService.resetDeviceBindings(panel.sectionMode)
                panel.toastRequested("已恢复「" + panel.deviceLabel(panel.sectionMode) + "」默认键位")
            }
        }
    }

    // -------------------------------------------------------------------------
    // 按 app_id 的原生直通 / 映射策略
    // -------------------------------------------------------------------------
    Column {
        visible: panel.sectionMode === "app_policies"
        width: parent.width
        spacing: Math.round(10 * panel.uiScale)

        ControlRow {
            title: "刷新应用策略"
            controlType: "action"
            actionLabel: "立即刷新"
            enabled: panel.inputModeController !== null
            navEnabled: panel.inputModeController !== null
            activateAction: function() {
                if (panel.inputModeController) {
                    panel.inputModeController.refreshProfiles()
                    panel.toastRequested("已刷新应用输入策略")
                }
            }
        }

        ControlRow {
            visible: Boolean(panel.inputModeController && panel.inputModeController.hasExternalApp)
            title: "当前外部应用：" + (panel.inputModeController ? (panel.inputModeController.activeExternalAppName || panel.inputModeController.activeExternalAppId) : "")
            subtitle: panel.inputModeController ? panel.inputModeController.activeExternalAppId : ""
            controlType: "choice"
            valueText: panel.inputModeController ? panel.appModeLabel(panel.inputModeController.inputMode) : ""
            leftAction: function() {
                if (panel.inputModeController)
                    panel.cycleAppMode(panel.inputModeController.activeExternalAppId, panel.inputModeController.inputMode, -1)
            }
            rightAction: function() {
                if (panel.inputModeController)
                    panel.cycleAppMode(panel.inputModeController.activeExternalAppId, panel.inputModeController.inputMode, 1)
            }
            activateAction: function() {
                if (panel.inputModeController)
                    panel.cycleAppMode(panel.inputModeController.activeExternalAppId, panel.inputModeController.inputMode, 1)
            }
        }

        Repeater {
            model: panel.sectionMode === "app_policies" ? panel.savedProfileList : []
            delegate: ControlRow {
                required property var modelData
                title: modelData.appId
                subtitle: modelData.mode === "passthrough"
                          ? "豁免 A/B 语义互换"
                          : (modelData.mode === "app_mapped" ? "应用级语义映射" : "摇杆模拟指针")
                controlType: "choice"
                valueText: panel.appModeLabel(modelData.mode)
                leftAction: function() { panel.cycleAppMode(modelData.appId, modelData.mode, -1) }
                rightAction: function() { panel.cycleAppMode(modelData.appId, modelData.mode, 1) }
                activateAction: function() { panel.cycleAppMode(modelData.appId, modelData.mode, 1) }
            }
        }

        Text {
            visible: panel.savedProfileList.length === 0
                     && !(panel.inputModeController && panel.inputModeController.hasExternalApp)
            width: parent.width
            text: "暂无已保存的应用策略。启动第三方应用后可按 app_id 切换直通或映射模式。"
            wrapMode: Text.WordWrap
            font.family: panel.theme.fontFamily
            font.pixelSize: Math.round(13.5 * panel.uiScale)
            color: panel.inkMuted
            leftPadding: Math.round(4 * panel.uiScale)
        }
    }
}
