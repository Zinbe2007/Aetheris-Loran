import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 单插件动态设置弹窗 (PluginSettingsDialog)
// =============================================================================
// 完全根据 Rust 返回的框架无关 settings_schema 动态渲染控件：
// 开关 (boolean)、数值/滑块 (integer/number)、单选 (select)、文本 (string)、路径 (path)。
// 对超出插件 target_api_version 的字段优雅降级展示兼容提示；含恢复默认、校验反馈与未保存退出确认。
// =============================================================================

FocusScope {
    id: dlg

    required property Theme theme
    property var systemService: null
    property var inputService: null
    property string pluginId: ""
    property string pluginName: ""

    property var schemaFields: []
    property var draftValues: ({})
    property int targetApiVersion: 2
    property int hostApiVersion: 2
    property bool dirty: false
    property string validationError: ""
    property string statusFeedback: ""
    property int fieldIndex: 0
    property int buttonIndex: 0 // 0: 恢复默认, 1: 保存, 2: 关闭
    property string focusZone: "fields" // "fields" | "buttons" | "discard"
    property int discardChoice: 0 // 0: 继续编辑, 1: 放弃修改并退出
    property string editingTextKey: ""

    signal saved(var settingsView)
    signal closed()

    visible: true

    function loadSettings() {
        if (!systemService || typeof systemService.pluginGetSettings !== "function") {
            validationError = "插件宿主服务不可用"
            return
        }
        var res = systemService.pluginGetSettings(pluginId)
        if (!res || res.ok !== true || !res.settings) {
            validationError = String((res && res.message) || "无法加载插件设置")
            return
        }
        var s = res.settings
        pluginName = String(s.plugin_name || pluginName || pluginId)
        targetApiVersion = Number(s.target_api_version || 1)
        hostApiVersion = Number(s.host_api_version || 2)
        schemaFields = s.fields || []
        draftValues = Object.assign({}, s.values || ({}))
        dirty = false
        validationError = ""
        fieldIndex = 0
        focusZone = schemaFields.length > 0 ? "fields" : "buttons"
    }

    function valueFor(field) {
        if (!field) return ""
        var k = String(field.key || "")
        if (draftValues && draftValues.hasOwnProperty(k))
            return draftValues[k]
        return field.current_value !== undefined ? field.current_value : field.default_value
    }

    function setDraft(key, val) {
        var next = Object.assign({}, draftValues || ({}))
        next[String(key)] = val
        draftValues = next
        dirty = true
        validationError = ""
        statusFeedback = ""
    }

    function fieldDisplayValue(field) {
        if (!field) return ""
        var v = valueFor(field)
        var t = String(field.type || "string")
        if (t === "boolean") return v === true ? "开启" : "关闭"
        if (t === "select") {
            var opts = field.options || []
            for (var i = 0; i < opts.length; ++i) {
                if (opts[i].value === v) return String(opts[i].label || opts[i].value)
            }
        }
        return String(v === undefined || v === null ? "" : v)
    }

    function adjustField(field, delta) {
        if (!field || field.gated_by_target_api === true) return
        var t = String(field.type || "string")
        var k = String(field.key)
        var cur = valueFor(field)
        if (t === "boolean") {
            setDraft(k, !(cur === true))
            return
        }
        if (t === "integer" || t === "number") {
            var step = Number(field.step || (t === "integer" ? 1 : 0.5))
            var nextNum = Number(cur || 0) + delta * step
            if (field.min !== undefined && field.min !== null)
                nextNum = Math.max(Number(field.min), nextNum)
            if (field.max !== undefined && field.max !== null)
                nextNum = Math.min(Number(field.max), nextNum)
            if (t === "integer") nextNum = Math.round(nextNum)
            else nextNum = Math.round(nextNum * 1000) / 1000
            setDraft(k, nextNum)
            return
        }
        if (t === "select") {
            var opts = field.options || []
            if (opts.length === 0) return
            var idx = 0
            for (var i = 0; i < opts.length; ++i) {
                if (opts[i].value === cur) { idx = i; break }
            }
            idx = (idx + delta + opts.length) % opts.length
            setDraft(k, opts[idx].value)
        }
    }

    function activateField(field) {
        if (!field || field.gated_by_target_api === true) return
        var t = String(field.type || "string")
        if (t === "boolean" || t === "select") {
            adjustField(field, 1)
            return
        }
        if (t === "path") {
            pathPickerLoader.pathKind = String(field.path_kind || "directory")
            pathPickerLoader.targetKey = String(field.key)
            pathPickerLoader.startPath = String(valueFor(field) || "")
            pathPickerLoader.active = true
            return
        }
        if (t === "string" || t === "integer" || t === "number") {
            editingTextKey = String(field.key)
            hiddenInput.text = String(valueFor(field) || "")
            if (inputService && typeof inputService.requestInput === "function") {
                inputService.requestInput(hiddenInput, {
                    title: String(field.label || field.key),
                    hint: String(field.description || ("默认值：" + String(field.default_value || ""))),
                    tone: "paper",
                    allowEmpty: !field.required,
                    showKeyboard: true,
                    accepted: function() {
                        var raw = hiddenInput.text
                        if (t === "integer") {
                            var parsedInt = parseInt(raw, 10)
                            if (isNaN(parsedInt)) {
                                validationError = String(field.label || field.key) + " 必须为有效整数"
                            } else {
                                setDraft(editingTextKey, parsedInt)
                            }
                        } else if (t === "number") {
                            var parsedNum = Number(raw)
                            if (isNaN(parsedNum)) {
                                validationError = String(field.label || field.key) + " 必须为有效数字"
                            } else {
                                setDraft(editingTextKey, parsedNum)
                            }
                        } else {
                            setDraft(editingTextKey, raw)
                        }
                        if (dlg) dlg.forceActiveFocus()
                    },
                    canceled: function() { if (dlg) dlg.forceActiveFocus() }
                })
            }
        }
    }

    function saveChanges() {
        if (!systemService || typeof systemService.pluginSetConfig !== "function") return
        var res = systemService.pluginSetConfig(pluginId, draftValues)
        if (res && res.ok === true && res.settings) {
            schemaFields = res.settings.fields || schemaFields
            draftValues = Object.assign({}, res.settings.values || draftValues)
            dirty = false
            validationError = ""
            statusFeedback = "配置已保存（运行中的插件需重启后生效）"
            saved(res.settings)
        } else {
            validationError = String((res && res.message) || "保存校验失败")
            statusFeedback = ""
        }
    }

    function resetToDefaults() {
        if (!systemService || typeof systemService.pluginResetConfig !== "function") return
        var res = systemService.pluginResetConfig(pluginId)
        if (res && res.ok === true && res.settings) {
            schemaFields = res.settings.fields || schemaFields
            draftValues = Object.assign({}, res.settings.values || ({}))
            dirty = false
            validationError = ""
            statusFeedback = "已恢复默认配置"
            saved(res.settings)
        } else {
            validationError = String((res && res.message) || "恢复默认失败")
        }
    }

    function requestClose() {
        if (dirty) {
            focusZone = "discard"
            discardChoice = 0
        } else {
            closed()
        }
    }

    function handleGamepadAction(action) {
        if (pathPickerLoader.active && pathPickerLoader.item)
            return pathPickerLoader.item.handleGamepadAction(action)
        if (action === "back") { handleBackKey(); return true }
        if (action === "confirm") { activateKey(); return true }
        if (action === "up") {
            if (focusZone === "discard") return true
            if (focusZone === "buttons") {
                if (schemaFields.length > 0) focusZone = "fields"
            } else if (fieldIndex > 0) {
                fieldIndex--
                fieldListView.positionViewAtIndex(fieldIndex, ListView.Contain)
            }
            return true
        }
        if (action === "down") {
            if (focusZone === "discard") return true
            if (focusZone === "fields") {
                if (fieldIndex < schemaFields.length - 1) {
                    fieldIndex++
                    fieldListView.positionViewAtIndex(fieldIndex, ListView.Contain)
                } else {
                    focusZone = "buttons"
                    buttonIndex = 1
                }
            }
            return true
        }
        if (action === "left") {
            if (focusZone === "discard") { discardChoice = 0; return true }
            if (focusZone === "buttons") buttonIndex = (buttonIndex + 2) % 3
            else if (fieldIndex >= 0 && fieldIndex < schemaFields.length)
                adjustField(schemaFields[fieldIndex], -1)
            return true
        }
        if (action === "right") {
            if (focusZone === "discard") { discardChoice = 1; return true }
            if (focusZone === "buttons") buttonIndex = (buttonIndex + 1) % 3
            else if (fieldIndex >= 0 && fieldIndex < schemaFields.length)
                adjustField(schemaFields[fieldIndex], 1)
            return true
        }
        return true
    }

    Keys.onUpPressed: handleGamepadAction("up")
    Keys.onDownPressed: handleGamepadAction("down")
    Keys.onLeftPressed: handleGamepadAction("left")
    Keys.onRightPressed: handleGamepadAction("right")
    Keys.onReturnPressed: handleGamepadAction("confirm")
    Keys.onEnterPressed: handleGamepadAction("confirm")
    Keys.onSelectPressed: handleGamepadAction("confirm")

    function activateKey() {
        if (focusZone === "discard") {
            if (discardChoice === 0) focusZone = "fields"
            else closed()
            return
        }
        if (focusZone === "buttons") {
            if (buttonIndex === 0) resetToDefaults()
            else if (buttonIndex === 1) saveChanges()
            else requestClose()
            return
        }
        if (fieldIndex >= 0 && fieldIndex < schemaFields.length)
            activateField(schemaFields[fieldIndex])
    }

    function handleBackKey() {
        if (pathPickerLoader.active) {
            pathPickerLoader.active = false
            dlg.forceActiveFocus()
            return
        }
        if (focusZone === "discard") {
            focusZone = "fields"
            return
        }
        requestClose()
    }

    Component.onCompleted: {
        loadSettings()
        Qt.callLater(function() { dlg.forceActiveFocus() })
    }

    TextInput {
        id: hiddenInput
        visible: false
    }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.58)
        MouseArea { anchors.fill: parent; onClicked: {} }
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(Math.round(860 * theme.uiScale), parent.width - Math.round(96 * theme.uiScale))
        height: Math.min(Math.round(640 * theme.uiScale), parent.height - Math.round(96 * theme.uiScale))
        radius: theme.radiusLg
        color: theme.paperElevated
        border.width: 1
        border.color: theme.hairlineStrong

        Column {
            anchors.fill: parent
            anchors.margins: Math.round(24 * theme.uiScale)
            spacing: Math.round(12 * theme.uiScale)

            Row {
                width: parent.width
                spacing: Math.round(12 * theme.uiScale)

                Text {
                    text: "插件设置 · " + (dlg.pluginName.length > 0 ? dlg.pluginName : dlg.pluginId)
                    font.pixelSize: Math.round(21 * theme.uiScale)
                    font.weight: Font.Bold
                    font.family: theme.fontFamily
                    color: theme.ink
                }

                Text {
                    visible: dlg.dirty
                    text: "未保存修改"
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.warningSoft
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // 校验错误或保存成功反馈
            Rectangle {
                id: feedbackRect
                visible: dlg.validationError.length > 0 || dlg.statusFeedback.length > 0
                width: parent.width
                height: fbTxt.implicitHeight + Math.round(14 * theme.uiScale)
                radius: theme.radiusSm
                color: dlg.validationError.length > 0
                       ? Qt.rgba(theme.dangerSoft.r, theme.dangerSoft.g, theme.dangerSoft.b, 0.12)
                       : Qt.rgba(theme.successSoft.r, theme.successSoft.g, theme.successSoft.b, 0.12)
                border.width: 1
                border.color: dlg.validationError.length > 0 ? theme.dangerSoft : theme.successSoft

                Text {
                    id: fbTxt
                    anchors.fill: parent
                    anchors.margins: Math.round(8 * theme.uiScale)
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: dlg.validationError.length > 0 ? theme.dangerSoft : theme.successSoft
                    text: dlg.validationError.length > 0 ? dlg.validationError : dlg.statusFeedback
                }
            }

            ListView {
                id: fieldListView
                width: parent.width
                height: Math.max(Math.round(180 * theme.uiScale),
                                 parent.height - Math.round(140 * theme.uiScale)
                                 - (feedbackRect.visible ? (feedbackRect.height + Math.round(12 * theme.uiScale)) : 0))
                bottomMargin: Math.round(12 * theme.uiScale)
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                spacing: Math.round(8 * theme.uiScale)
                model: dlg.schemaFields

                delegate: Rectangle {
                    width: fieldListView.width
                    height: rowCol.implicitHeight + Math.round(20 * theme.uiScale)
                    radius: theme.radiusMd
                    readonly property bool gated: modelData.gated_by_target_api === true
                    readonly property bool focusedRow: dlg.focusZone === "fields" && dlg.fieldIndex === index
                    opacity: gated ? 0.55 : 1.0
                    color: focusedRow ? theme.focusSurface : theme.paperCard
                    border.width: focusedRow ? theme.shellFocusBorderWidth : 1
                    border.color: focusedRow ? theme.focusWarm : theme.hairline

                    Row {
                        anchors.fill: parent
                        anchors.margins: Math.round(12 * theme.uiScale)
                        spacing: Math.round(12 * theme.uiScale)

                        Column {
                            id: rowCol
                            width: parent.width - Math.round(240 * theme.uiScale)
                            spacing: Math.round(4 * theme.uiScale)

                            Text {
                                width: parent.width
                                text: String(modelData.label || modelData.key)
                                font.pixelSize: Math.round(15 * theme.uiScale)
                                font.weight: Font.DemiBold
                                font.family: theme.fontFamily
                                color: theme.ink
                            }

                            Text {
                                width: parent.width
                                wrapMode: Text.Wrap
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: gated ? theme.warningSoft : theme.inkMuted
                                text: gated
                                      ? String(modelData.gated_reason || "受 target_api_version 限制，已忽略")
                                      : ((modelData.description ? (String(modelData.description) + " · ") : "")
                                         + "默认值：" + String(modelData.default_value === undefined ? "-" : modelData.default_value))
                            }
                        }

                        Rectangle {
                            width: Math.round(220 * theme.uiScale)
                            height: Math.round(38 * theme.uiScale)
                            radius: theme.radiusSm
                            anchors.verticalCenter: parent.verticalCenter
                            color: theme.paperSunken
                            border.width: 1
                            border.color: theme.hairline

                            Text {
                                anchors.centerIn: parent
                                width: parent.width - Math.round(16 * theme.uiScale)
                                horizontalAlignment: Text.AlignHCenter
                                elide: Text.ElideMiddle
                                text: gated ? "暂不支持" : dlg.fieldDisplayValue(modelData)
                                font.pixelSize: Math.round(14 * theme.uiScale)
                                font.weight: Font.Medium
                                font.family: theme.fontFamily
                                color: theme.ink
                            }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            dlg.focusZone = "fields"
                            dlg.fieldIndex = index
                            dlg.activateField(modelData)
                        }
                    }
                }
            }

            Row {
                anchors.right: parent.right
                spacing: Math.round(10 * theme.uiScale)

                Rectangle {
                    height: Math.round(42 * theme.uiScale)
                    width: Math.round(124 * theme.uiScale)
                    radius: theme.radiusPill
                    readonly property bool fb: dlg.focusZone === "buttons" && dlg.buttonIndex === 0
                    color: fb ? theme.focusSurface : theme.paperCard
                    border.width: fb ? theme.shellFocusBorderWidth : 1
                    border.color: fb ? theme.focusWarm : theme.hairline
                    Text {
                        anchors.centerIn: parent
                        text: "恢复默认"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                    MouseArea { anchors.fill: parent; onClicked: dlg.resetToDefaults() }
                }

                Rectangle {
                    height: Math.round(42 * theme.uiScale)
                    width: Math.round(124 * theme.uiScale)
                    radius: theme.radiusPill
                    readonly property bool fb: dlg.focusZone === "buttons" && dlg.buttonIndex === 1
                    color: fb ? theme.focusInk : theme.paperCard
                    border.width: fb ? theme.shellFocusBorderWidth : 1
                    border.color: fb ? theme.focusWarm : theme.hairline
                    Text {
                        anchors.centerIn: parent
                        text: "保存设置"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: parent.fb ? theme.focusInkText : theme.ink
                    }
                    MouseArea { anchors.fill: parent; onClicked: dlg.saveChanges() }
                }

                Rectangle {
                    height: Math.round(42 * theme.uiScale)
                    width: Math.round(104 * theme.uiScale)
                    radius: theme.radiusPill
                    readonly property bool fb: dlg.focusZone === "buttons" && dlg.buttonIndex === 2
                    color: fb ? theme.focusSurface : theme.paperCard
                    border.width: fb ? theme.shellFocusBorderWidth : 1
                    border.color: fb ? theme.focusWarm : theme.hairline
                    Text {
                        anchors.centerIn: parent
                        text: "返回"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                    MouseArea { anchors.fill: parent; onClicked: dlg.requestClose() }
                }
            }
        }
    }

    // 未保存修改退出确认层
    Rectangle {
        visible: dlg.focusZone === "discard"
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.56)

        Rectangle {
            anchors.centerIn: parent
            width: Math.round(460 * theme.uiScale)
            height: discardCol.implicitHeight + Math.round(40 * theme.uiScale)
            radius: theme.radiusLg
            color: theme.paperElevated
            border.width: 1
            border.color: theme.hairlineStrong

            Column {
                id: discardCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Math.round(20 * theme.uiScale)
                spacing: Math.round(14 * theme.uiScale)

                Text {
                    text: "放弃未保存的设置修改？"
                    font.pixelSize: Math.round(19 * theme.uiScale)
                    font.weight: Font.Bold
                    font.family: theme.fontFamily
                    color: theme.ink
                }

                Text {
                    width: parent.width
                    wrapMode: Text.Wrap
                    text: "当前有尚未保存的更改，返回将丢失本次调整。"
                    font.pixelSize: Math.round(13.5 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkSecondary
                }

                Row {
                    anchors.right: parent.right
                    spacing: Math.round(10 * theme.uiScale)

                    Rectangle {
                        width: Math.round(130 * theme.uiScale)
                        height: Math.round(40 * theme.uiScale)
                        radius: theme.radiusPill
                        color: dlg.discardChoice === 0 ? theme.focusSurface : theme.paperCard
                        border.width: dlg.discardChoice === 0 ? theme.shellFocusBorderWidth : 1
                        border.color: dlg.discardChoice === 0 ? theme.focusWarm : theme.hairline
                        Text { anchors.centerIn: parent; text: "继续编辑"; font.pixelSize: Math.round(14 * theme.uiScale); font.family: theme.fontFamily; color: theme.ink }
                        MouseArea { anchors.fill: parent; onClicked: dlg.focusZone = "fields" }
                    }

                    Rectangle {
                        width: Math.round(130 * theme.uiScale)
                        height: Math.round(40 * theme.uiScale)
                        radius: theme.radiusPill
                        color: dlg.discardChoice === 1 ? theme.dangerSoft : theme.paperCard
                        border.width: dlg.discardChoice === 1 ? theme.shellFocusBorderWidth : 1
                        border.color: dlg.discardChoice === 1 ? theme.focusWarm : theme.dangerSoft
                        Text { anchors.centerIn: parent; text: "放弃并退出"; font.pixelSize: Math.round(14 * theme.uiScale); font.family: theme.fontFamily; color: dlg.discardChoice === 1 ? "#FFFFFF" : theme.dangerSoft }
                        MouseArea { anchors.fill: parent; onClicked: dlg.closed() }
                    }
                }
            }
        }
    }

    // 按需懒加载本地路径选择器（仅用于 Path 类型字段）
    Loader {
        id: pathPickerLoader
        anchors.fill: parent
        active: false
        property string pathKind: "directory"
        property string targetKey: ""
        property string startPath: ""

        sourceComponent: PluginImportPicker {
            theme: dlg.theme
            systemService: dlg.systemService
            mode: pathPickerLoader.pathKind === "directory" ? "path_dir" : "path_file"
            titleText: pathPickerLoader.pathKind === "directory" ? "选择目录路径" : "选择文件路径"
            initialPath: pathPickerLoader.startPath
            onSelected: function(path) {
                if (dlg) dlg.setDraft(pathPickerLoader.targetKey, path)
                pathPickerLoader.active = false
                Qt.callLater(function() { if (dlg) dlg.forceActiveFocus() })
            }
            onCancelled: {
                pathPickerLoader.active = false
                Qt.callLater(function() { if (dlg) dlg.forceActiveFocus() })
            }
        }
    }
}
