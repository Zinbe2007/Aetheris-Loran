import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 通用列表行卡片 (ListRowCard)
// =============================================================================
// 严格对齐 MusicPage trackRow 规格：
// - 默认高度 theme.pageRowHeight (64), 圆角 theme.pageRowRadius (12)
// - 焦点态: focusSurface + shellFocusBorderWidth focusInk 描边
// - 当前态: paperSunken + accentWarmSoft 描边
// =============================================================================

Rectangle {
    id: rowCard

    required property Theme theme
    property string title: ""
    property string subtitle: ""
    property string glyph: ""
    property string metaText: ""
    property bool focused: false
    property bool current: false
    property bool itemEnabled: true
    property real rowHeight: theme.pageRowHeight

    property alias leading: leadingSlot.data
    property alias trailing: trailingSlot.data

    signal activated()

    width: parent ? parent.width : theme.scale.w(600)
    height: rowHeight
    radius: theme.pageRowRadius
    opacity: itemEnabled ? 1.0 : 0.48

    color: focused
        ? theme.focusSurface
        : (current
            ? theme.paperSunken
            : (hoverHandler.hovered && itemEnabled ? theme.paperHover : theme.paperCard))
    border.width: focused ? theme.shellFocusBorderWidth : 1
    border.color: focused
        ? theme.focusInk
        : (current ? theme.accentWarmSoft : theme.hairline)

    Behavior on color { ColorAnimation { duration: rowCard.theme.animDurationFast } }
    Behavior on border.color { ColorAnimation { duration: rowCard.theme.animDurationFast } }

    HoverHandler { id: hoverHandler }

    Item {
        id: leadingSlot
        anchors.left: parent.left
        anchors.leftMargin: rowCard.theme.scale.w(16)
        anchors.verticalCenter: parent.verticalCenter
        width: childrenRect.width
        height: childrenRect.height
    }

    Rectangle {
        id: glyphBox
        visible: rowCard.glyph.length > 0 && leadingSlot.children.length === 0
        anchors.left: parent.left
        anchors.leftMargin: rowCard.theme.scale.w(16)
        anchors.verticalCenter: parent.verticalCenter
        width: rowCard.theme.scale.w(40)
        height: rowCard.theme.scale.w(40)
        radius: rowCard.theme.scale.w(8)
        color: rowCard.theme.paperSunken

        LineGlyph {
            anchors.centerIn: parent
            width: rowCard.theme.scale.w(18)
            height: rowCard.theme.scale.w(18)
            kind: rowCard.glyph
            stroke: rowCard.current
                    ? rowCard.theme.accentWarm
                    : (rowCard.focused ? rowCard.theme.ink : rowCard.theme.inkSecondary)
        }
    }

    readonly property real textLeftMargin: {
        if (leadingSlot.children.length > 0)
            return rowCard.theme.scale.w(16) + leadingSlot.width + rowCard.theme.scale.w(14)
        if (glyphBox.visible)
            return rowCard.theme.scale.w(16) + glyphBox.width + rowCard.theme.scale.w(14)
        return rowCard.theme.scale.w(16)
    }

    Column {
        anchors.left: parent.left
        anchors.leftMargin: rowCard.textLeftMargin
        anchors.right: metaLabel.visible ? metaLabel.left : trailingSlot.left
        anchors.rightMargin: rowCard.theme.scale.w(14)
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2

        Text {
            width: parent.width
            text: rowCard.title
            font.family: rowCard.theme.fontFamily
            font.pixelSize: rowCard.theme.pageRowTitleSize
            font.weight: (rowCard.focused || rowCard.current) ? Font.Medium : Font.Normal
            color: rowCard.current ? rowCard.theme.accentWarm : rowCard.theme.ink
            elide: Text.ElideRight
        }

        Text {
            visible: rowCard.subtitle.length > 0
            width: parent.width
            text: rowCard.subtitle
            font.family: rowCard.theme.fontFamily
            font.pixelSize: rowCard.theme.pageRowSubtitleSize
            color: rowCard.theme.inkMuted
            elide: Text.ElideRight
        }
    }

    Text {
        id: metaLabel
        visible: rowCard.metaText.length > 0
        anchors.right: trailingSlot.children.length > 0 ? trailingSlot.left : parent.right
        anchors.rightMargin: rowCard.theme.scale.w(14)
        anchors.verticalCenter: parent.verticalCenter
        text: rowCard.metaText
        font.family: rowCard.theme.fontFamily
        font.pixelSize: rowCard.theme.pageRowSubtitleSize
        color: rowCard.theme.inkMuted
    }

    Row {
        id: trailingSlot
        anchors.right: parent.right
        anchors.rightMargin: rowCard.theme.scale.w(16)
        anchors.verticalCenter: parent.verticalCenter
        spacing: rowCard.theme.scale.w(8)
    }

    MouseArea {
        anchors.fill: parent
        enabled: rowCard.itemEnabled
        cursorShape: Qt.PointingHandCursor
        onClicked: rowCard.activated()
    }
}
