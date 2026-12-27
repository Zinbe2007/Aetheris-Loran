import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 网页查找面板 (BrowserFindPanel)
// =============================================================================
// 对齐 MusicPage 视觉令牌与 ActionPillButton / LineGlyph。
// =============================================================================

FocusScope {
    id: findPanel

    required property Theme theme
    required property var palette
    property bool active: false
    property int focusIndex: 0
    property string query: ""
    property int matches: 0
    property int activeMatch: 0

    signal editRequested()
    signal previousRequested()
    signal nextRequested()
    signal closeRequested()

    readonly property var actions: [
        { id: "edit",  glyph: "keyboard",     label: "输入" },
        { id: "prev",  glyph: "arrow-up",     label: "上一个" },
        { id: "next",  glyph: "chevron-down", label: "下一个" },
        { id: "close", glyph: "close",        label: "关闭" }
    ]

    function focusDefault() {
        focusIndex = 0
        forceActiveFocus()
    }

    function moveFocus(direction) {
        if (direction === "left") focusIndex = Math.max(0, focusIndex - 1)
        else if (direction === "right") focusIndex = Math.min(actions.length - 1, focusIndex + 1)
        else forceActiveFocus()
    }

    function activate() {
        if (focusIndex === 0) findPanel.editRequested()
        else if (focusIndex === 1) findPanel.previousRequested()
        else if (focusIndex === 2) findPanel.nextRequested()
        else findPanel.closeRequested()
    }

    visible: opacity > 0.001
    opacity: active ? 1.0 : 0.0
    Behavior on opacity { NumberAnimation { duration: findPanel.theme.animDurationFast } }

    onActiveChanged: {
        if (active) focusDefault()
    }

    Keys.onLeftPressed: function(event) { event.accepted = true; moveFocus("left") }
    Keys.onRightPressed: function(event) { event.accepted = true; moveFocus("right") }
    Keys.onReturnPressed: function(event) { event.accepted = true; activate() }
    Keys.onEnterPressed: function(event) { event.accepted = true; activate() }
    Keys.onPressed: function(event) {
        if (event.text && event.text.length > 0) {
            findPanel.editRequested()
            event.accepted = true
        }
    }

    Rectangle {
        anchors.fill: parent
        color: findPanel.theme.paperElevated
        radius: findPanel.theme.pageModalRadius
        border.width: 1
        border.color: findPanel.theme.hairline

        Row {
            anchors.fill: parent
            anchors.leftMargin: findPanel.theme.scale.w(20)
            anchors.rightMargin: findPanel.theme.scale.w(14)
            spacing: findPanel.theme.scale.w(10)

            LineGlyph {
                anchors.verticalCenter: parent.verticalCenter
                width: findPanel.theme.scale.w(18)
                height: width
                kind: "search"
                stroke: findPanel.theme.accentWarm
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(120, parent.width - findPanel.theme.scale.w(420))
                text: findPanel.query !== "" ? findPanel.query : "在当前页面查找…"
                color: findPanel.query !== "" ? findPanel.theme.ink : findPanel.theme.inkMuted
                font.pixelSize: findPanel.theme.pageRowTitleSize
                font.family: findPanel.theme.fontFamily
                elide: Text.ElideRight
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: findPanel.matches > 0
                    ? (findPanel.activeMatch + 1) + " / " + findPanel.matches
                    : "0 / 0"
                color: findPanel.theme.inkMuted
                font.pixelSize: findPanel.theme.pageRowSubtitleSize
                font.family: findPanel.theme.fontFamily
            }

            Repeater {
                model: findPanel.actions
                delegate: ActionPillButton {
                    required property int index
                    required property var modelData
                    anchors.verticalCenter: parent.verticalCenter
                    theme: findPanel.theme
                    label: modelData.label
                    glyph: modelData.glyph
                    minWidth: findPanel.theme.scale.w(64)
                    padH: findPanel.theme.scale.w(12)
                    focused: findPanel.active && findPanel.focusIndex === index
                    onActivated: {
                        findPanel.focusIndex = index
                        findPanel.activate()
                    }
                }
            }
        }
    }
}
