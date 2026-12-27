import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 通用胶囊操作按钮 (ActionPillButton)
// =============================================================================
// 严格对齐 MusicPage 顶栏与弹层操作按钮：
// - 高度 theme.pageControlHeight (40), 圆角 theme.pagePillRadius (20)
// - variant: "secondary" | "primary" | "danger"
// =============================================================================

Rectangle {
    id: pill

    required property Theme theme
    property string label: ""
    property string glyph: ""
    property string variant: "secondary" // secondary | primary | danger
    property bool focused: false
    property bool active: false
    property bool disabled: false
    property real minWidth: theme.scale.w(76)
    property real padH: theme.scale.w(18)

    signal activated()

    readonly property bool isPrimary: variant === "primary"
    readonly property bool isDanger: variant === "danger"

    implicitWidth: Math.max(minWidth, contentRow.implicitWidth + padH * 2)
    implicitHeight: theme.pageControlHeight
    width: implicitWidth
    height: implicitHeight
    radius: height / 2
    opacity: disabled ? 0.42 : 1.0

    color: {
        if (isPrimary)
            return focused ? theme.accentWarm : theme.ink
        if (isDanger)
            return focused ? theme.dangerSoft : theme.paperSunken
        if (focused)
            return theme.focusSurface
        if (active)
            return theme.paperSunken
        return hoverHandler.hovered && !disabled ? theme.paperHover : theme.paperCard
    }

    border.width: {
        if (focused && !disabled)
            return isPrimary ? (theme.shellFocusBorderWidth + 0.5) : theme.shellFocusBorderWidth
        if (isPrimary)
            return 0
        return 1
    }

    border.color: {
        if (focused && !disabled)
            return theme.focusInk
        if (active)
            return theme.accentWarm
        if (isDanger)
            return theme.dangerSoft
        return theme.hairline
    }

    Behavior on color { ColorAnimation { duration: pill.theme.animDurationFast } }
    Behavior on border.color { ColorAnimation { duration: pill.theme.animDurationFast } }

    HoverHandler { id: hoverHandler }

    Row {
        id: contentRow
        anchors.centerIn: parent
        spacing: pill.theme.scale.w(6)

        LineGlyph {
            visible: pill.glyph.length > 0
            width: pill.theme.scale.w(16)
            height: pill.theme.scale.w(16)
            anchors.verticalCenter: parent.verticalCenter
            kind: pill.glyph
            stroke: {
                if (pill.isPrimary) return pill.theme.focusInkText
                if (pill.isDanger) return pill.focused ? pill.theme.paper : pill.theme.dangerSoft
                if (pill.active) return pill.theme.accentWarm
                return (pill.focused ? pill.theme.ink : pill.theme.inkSecondary)
            }
        }

        Text {
            visible: pill.label.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: pill.label
            font.family: pill.theme.fontFamily
            font.pixelSize: pill.theme.pageHeaderSubtitleSize
            font.weight: (pill.focused || pill.isPrimary || pill.active) ? Font.Medium : Font.Normal
            color: {
                if (pill.isPrimary) return pill.theme.focusInkText
                if (pill.isDanger) return pill.focused ? pill.theme.paper : pill.theme.dangerSoft
                if (pill.active && !pill.focused) return pill.theme.accentWarm
                return (pill.focused ? pill.theme.ink : pill.theme.inkSecondary)
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: !pill.disabled
        cursorShape: Qt.PointingHandCursor
        onClicked: pill.activated()
    }
}
