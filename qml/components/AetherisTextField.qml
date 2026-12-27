import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 统一大屏输入框 (AetherisTextField)
// =============================================================================
// 职责：
// 1. 为 Shell 页面提供统一的文本输入外观与 Aetheris 输入面板接入；
// 2. 点击 / 遥控器确认时打开完整屏幕键盘；
// 3. 实体键盘首次输入时以紧凑模式打开面板（只显示组合文本与候选词）；
// 4. 未注入 InputService 时退回 Qt 原生 TextInput 行为，便于独立预览。
// =============================================================================

Item {
    id: field

    required property Theme theme
    property var inputService: null

    property string text: ""
    property int cursorPosition: 0
    property int echoMode: TextInput.Normal
    property alias inputMethodHints: input.inputMethodHints
    property alias maximumLength: input.maximumLength
    property alias inputObjectName: input.objectName
    property bool masked: false
    property bool allowEmpty: true
    property int maxLength: -1
    property string title: "输入"
    property string hint: ""
    property string tone: "paper"
    property bool openOnClick: true
    property bool openOnKey: true

    readonly property bool panelOpen: inputService ? inputService.isOpen() : false
    readonly property bool dark: tone === "dark"
    readonly property bool hasInputFocus: input.activeFocus || field.activeFocus

    implicitHeight: Math.round(56 * theme.uiScale)
    height: implicitHeight

    signal accepted()
    signal editingFinished()

    function openPanel(showKeyboard) {
        if (!inputService) {
            input.forceActiveFocus()
            return false
        }
        return inputService.requestInput(input, {
            title: field.title,
            hint: field.hint,
            tone: field.tone,
            masked: field.masked,
            allowEmpty: field.allowEmpty,
            maxLength: field.maxLength,
            showKeyboard: showKeyboard !== false,
            accepted: function() {
                field.accepted()
                field.editingFinished()
            },
            canceled: function() {
                field.editingFinished()
            }
        })
    }

    Rectangle {
        anchors.fill: parent
        radius: Math.round(theme.radiusSm * 1.2)
        color: field.dark ? "#27242A" : theme.paperElevated
        border.width: (field.panelOpen || field.hasInputFocus)
                      ? Math.max(2, Math.round(2.2 * theme.uiScale)) : 1
        border.color: field.panelOpen
            ? (field.dark ? "#D6A47A" : theme.accentWarm)
            : (field.hasInputFocus
               ? theme.focusWarm
               : (field.dark ? "#454047" : theme.hairline))
        scale: field.hasInputFocus && !field.panelOpen ? 1.01 : 1.0

        Behavior on border.color { ColorAnimation { duration: theme.animDurationFast } }
        Behavior on scale { NumberAnimation { duration: theme.animDurationFast } }
    }

    TextInput {
        id: input
        objectName: "aetherisTextField"
        anchors.fill: parent
        anchors.leftMargin: theme.spacingMd
        anchors.rightMargin: theme.spacingMd
        verticalAlignment: TextInput.AlignVCenter
        font.pixelSize: theme.scale.font(15)
        font.family: theme.fontFamily
        color: field.dark ? "#F6F1E8" : theme.ink
        selectionColor: field.dark ? "#D6A47A" : theme.accentWarm
        selectedTextColor: field.dark ? "#201C18" : theme.onMedia
        clip: true
        readOnly: field.inputService !== null
        selectByMouse: field.inputService === null
        echoMode: field.masked ? TextInput.Password : TextInput.Normal
        passwordCharacter: "●"

        onTextChanged: field.text = text
        onCursorPositionChanged: field.cursorPosition = cursorPosition
        onAccepted: {
            // inputService 存在时，单行输入框的 Enter 语义是“进入大屏输入面板”，
            // 而不是静默结束编辑；无输入服务时保留 Qt 原生 accepted 行为。
            if (field.inputService && field.openOnClick)
                field.openPanel(true)
            else
                field.accepted()
        }

        Keys.onReturnPressed: function(event) {
            if (field.inputService && field.openOnClick) {
                field.openPanel(true)
                event.accepted = true
            }
        }
        Keys.onEnterPressed: function(event) {
            if (field.inputService && field.openOnClick) {
                field.openPanel(true)
                event.accepted = true
            }
        }
        Keys.onSelectPressed: function(event) {
            if (field.inputService && field.openOnClick) {
                field.openPanel(true)
                event.accepted = true
            }
        }

        Keys.onPressed: function(event) {
            if (!field.openOnKey || !field.inputService || field.inputService.isOpen())
                return
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                return
            if (event.text.length > 0 || event.key === Qt.Key_Backspace) {
                var opts = {
                    title: field.title,
                    hint: field.hint,
                    tone: field.tone,
                    masked: field.masked,
                    allowEmpty: field.allowEmpty,
                    maxLength: field.maxLength
                }
                field.inputService.requestCompactInput(input, opts, event.key, event.text,
                                                      event.modifiers, event.isAutoRepeat)
                event.accepted = true
            }
        }
    }

    Text {
        anchors.left: parent.left
        anchors.leftMargin: theme.spacingMd
        anchors.verticalCenter: parent.verticalCenter
        visible: input.text.length === 0
        text: field.hint !== "" ? field.hint : "输入文字…"
        font.pixelSize: theme.scale.font(13)
        font.family: theme.fontFamily
        color: field.dark ? "#8E8579" : theme.inkMuted
    }

    MouseArea {
        anchors.fill: parent
        enabled: field.openOnClick && field.inputService !== null
        cursorShape: Qt.IBeamCursor
        onClicked: field.openPanel(true)
    }
}