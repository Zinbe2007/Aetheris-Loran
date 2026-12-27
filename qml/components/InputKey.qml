import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏输入面板单键 (InputKey)
// =============================================================================
// 职责：统一的按键视觉、10-Foot 焦点高亮、鼠标点击与宽键比例。
// 本组件不处理输入语义，所有动作由 InputKeyboard / AetherisInputPanel 决定。
// =============================================================================

Item {
    id: key

    required property Theme theme
    property string label: ""
    property string hint: ""
    property bool focused: false
    property bool active: false
    property bool primary: false
    property bool dark: false
    property real widthUnits: 1.0

    readonly property real keyHeight: Math.round(46 * theme.uiScale)
    readonly property real baseWidth: Math.round(58 * theme.uiScale)
    readonly property color surfaceColor: theme.paperCard
    readonly property color surfaceActiveColor: theme.paperSunken
    readonly property color lineColor: theme.hairline
    readonly property color textColor: theme.ink
    readonly property color mutedColor: theme.inkMuted
    readonly property color focusBgColor: theme.focusSurface
    readonly property color focusTextColor: theme.ink
    readonly property color accentColor: theme.accentWarm

    implicitWidth: Math.round(baseWidth * widthUnits)
    implicitHeight: keyHeight
    width: implicitWidth
    height: implicitHeight

    signal activated()

    Rectangle {
        id: background
        anchors.fill: parent
        radius: theme.pageNavRadius
        color: key.primary
            ? (key.focused ? theme.accentWarm : theme.ink)
            : (key.focused
                ? key.focusBgColor
                : (key.active ? key.surfaceActiveColor : key.surfaceColor))
        border.width: key.focused ? theme.shellFocusBorderWidth : 1
        border.color: key.focused
            ? theme.focusInk
            : (key.primary ? theme.ink : key.lineColor)

        scale: key.focused ? 1.035 : 1.0
        Behavior on scale {
            NumberAnimation { duration: theme.animDurationFast; easing.type: Easing.OutCubic }
        }
        Behavior on color {
            ColorAnimation { duration: theme.animDurationFast }
        }

        Column {
            anchors.centerIn: parent
            spacing: Math.round(1 * theme.uiScale)

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: key.label
                font.pixelSize: theme.scale.font(key.label.length > 2 ? 11 : 14)
                font.weight: (key.focused || key.primary) ? Font.DemiBold : Font.Medium
                font.family: theme.fontFamily
                color: key.primary
                    ? theme.focusInkText
                    : (key.focused ? key.focusTextColor : key.textColor)
            }

            Text {
                visible: key.hint !== ""
                anchors.horizontalCenter: parent.horizontalCenter
                text: key.hint
                font.pixelSize: theme.scale.font(7.5)
                font.family: theme.fontFamily
                color: key.focused ? key.focusTextColor : key.mutedColor
                opacity: 0.86
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: key.activated()
    }
}