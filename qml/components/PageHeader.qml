import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 通用页面头部 (PageHeader)
// =============================================================================
// 遵循 MusicPage 视觉基准：
// - 干净克制的标题排版，打开软件后名称旁不放置任何图标
// - 统一高度 (92 * uiScale)、字号字重 (30 / DemiBold)、副标题 (14 / inkMuted)
// - 底部仅保留一条 1px 柔和分隔线
// =============================================================================

Item {
    id: header

    required property Theme theme
    property string title: ""
    property string subtitle: ""
    property bool showDivider: true
    property alias trailing: trailingSlot.data

    height: theme.pageHeaderHeight

    Column {
        anchors.left: parent.left
        anchors.right: trailingSlot.left
        anchors.rightMargin: theme.scale.w(16)
        anchors.verticalCenter: parent.verticalCenter
        spacing: theme.scale.h(3)

        Text {
            width: parent.width
            text: header.title
            font.family: header.theme.fontFamily
            font.pixelSize: header.theme.pageHeaderTitleSize
            font.weight: Font.DemiBold
            color: header.theme.ink
            elide: Text.ElideRight
        }

        Text {
            width: parent.width
            visible: header.subtitle.length > 0
            text: header.subtitle
            font.family: header.theme.fontFamily
            font.pixelSize: header.theme.pageHeaderSubtitleSize
            color: header.theme.inkMuted
            elide: Text.ElideRight
        }
    }

    Row {
        id: trailingSlot
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: header.theme.scale.w(10)
    }

    Rectangle {
        visible: header.showDivider
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: header.theme.hairline
    }
}
