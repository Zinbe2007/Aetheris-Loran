import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 通用侧栏导航项 (SidebarNavItem)
// =============================================================================
// 严格对齐 MusicPage 左侧导航项规格：
// - 高度 theme.pageNavItemHeight (46), 圆角 theme.pageNavRadius (10)
// - 焦点态: focusSurface 底 + shellFocusBorderWidth focusInk 描边
// - 选中态: paperSunken 底 + Font.Medium + ink 文字
// =============================================================================

Rectangle {
    id: navItem

    required property Theme theme
    property string title: ""
    property string glyph: ""
    property string trailingText: ""
    property bool selected: false
    property bool focused: false
    property bool itemEnabled: true
    property bool showGlyph: glyph.length > 0

    signal activated()

    width: parent ? parent.width : theme.scale.w(204)
    height: theme.pageNavItemHeight
    radius: theme.pageNavRadius
    opacity: itemEnabled ? 1.0 : 0.45

    color: focused
        ? theme.focusSurface
        : (selected
            ? theme.paperSunken
            : (hoverHandler.hovered && itemEnabled ? theme.paperHover : "transparent"))
    border.width: focused ? theme.shellFocusBorderWidth : 0
    border.color: focused ? theme.focusInk : "transparent"

    Behavior on color { ColorAnimation { duration: navItem.theme.animDurationFast } }

    HoverHandler { id: hoverHandler }

    Row {
        anchors.left: parent.left
        anchors.leftMargin: navItem.theme.scale.w(14)
        anchors.right: trailingLabel.visible ? trailingLabel.left : parent.right
        anchors.rightMargin: navItem.theme.scale.w(12)
        anchors.verticalCenter: parent.verticalCenter
        spacing: navItem.theme.scale.w(12)

        LineGlyph {
            visible: navItem.showGlyph
            width: navItem.theme.scale.w(18)
            height: navItem.theme.scale.w(18)
            anchors.verticalCenter: parent.verticalCenter
            kind: navItem.glyph
            stroke: (navItem.selected || navItem.focused)
                ? navItem.theme.ink
                : navItem.theme.inkSecondary
        }

        Text {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - (navItem.showGlyph ? navItem.theme.scale.w(30) : 0)
            text: navItem.title
            font.family: navItem.theme.fontFamily
            font.pixelSize: navItem.theme.pageNavTitleSize
            font.weight: (navItem.selected || navItem.focused) ? Font.Medium : Font.Normal
            color: (navItem.selected || navItem.focused)
                ? navItem.theme.ink
                : navItem.theme.inkSecondary
            elide: Text.ElideRight
        }
    }

    Text {
        id: trailingLabel
        visible: navItem.trailingText.length > 0
        anchors.right: parent.right
        anchors.rightMargin: navItem.theme.scale.w(12)
        anchors.verticalCenter: parent.verticalCenter
        text: navItem.trailingText
        font.family: navItem.theme.fontFamily
        font.pixelSize: navItem.theme.pageMetaSize
        color: navItem.theme.inkMuted
        elide: Text.ElideRight
        width: Math.min(implicitWidth, navItem.theme.scale.w(76))
        horizontalAlignment: Text.AlignRight
    }

    MouseArea {
        anchors.fill: parent
        enabled: navItem.itemEnabled
        cursorShape: Qt.PointingHandCursor
        onClicked: navItem.activated()
    }
}
