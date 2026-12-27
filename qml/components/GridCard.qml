import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 通用网格卡片 (GridCard)
// =============================================================================
// 严格对齐 MusicPage cardGridView 卡片规格：
// - 圆角 theme.pageCardRadius (14), 内边距 scale.w(14)
// - 焦点态: focusSurface 底 + shellFocusBorderWidth focusInk 描边
// =============================================================================

Rectangle {
    id: card

    required property Theme theme
    property bool focused: false
    property bool selected: false
    property bool itemEnabled: true
    property real innerMargin: theme.scale.w(14)

    default property alias content: bodySlot.data

    signal activated()

    radius: theme.pageCardRadius
    opacity: itemEnabled ? 1.0 : 0.48
    color: focused
        ? theme.focusSurface
        : (selected
            ? theme.paperSunken
            : (hoverHandler.hovered && itemEnabled ? theme.paperHover : theme.paperCard))
    border.width: focused ? theme.shellFocusBorderWidth : 1
    border.color: focused
        ? theme.focusInk
        : (selected ? theme.accentWarmSoft : theme.hairline)

    Behavior on color { ColorAnimation { duration: card.theme.animDurationFast } }
    Behavior on border.color { ColorAnimation { duration: card.theme.animDurationFast } }

    HoverHandler { id: hoverHandler }

    Item {
        id: bodySlot
        anchors.fill: parent
        anchors.margins: card.innerMargin
    }

    MouseArea {
        anchors.fill: parent
        enabled: card.itemEnabled
        cursorShape: Qt.PointingHandCursor
        onClicked: card.activated()
    }
}
