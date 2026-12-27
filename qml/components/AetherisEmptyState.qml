import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 通用空状态组件 (AetherisEmptyState)
// =============================================================================
// 严格对齐 MusicPage 空状态规格，支持方向键/遥控器聚焦与操作：
// - 居中排布，68px 圆角图标容器 + 24px Medium 标题 + 15px 次级说明
// - 可选主/次 ActionPillButton，通过 actionsFocused + focusedActionIndex 驱动焦点
// =============================================================================

Item {
    id: emptyState

    required property Theme theme
    property string glyph: "info"
    property string title: ""
    property string description: ""
    property string primaryActionLabel: ""
    property string secondaryActionLabel: ""
    property bool actionsFocused: false
    property int focusedActionIndex: 0

    signal primaryActionTriggered()
    signal secondaryActionTriggered()

    readonly property bool hasActions: primaryActionLabel.length > 0 || secondaryActionLabel.length > 0

    Column {
        anchors.centerIn: parent
        width: Math.min(parent.width - emptyState.theme.scale.w(48), emptyState.theme.scale.w(560))
        spacing: emptyState.theme.scale.h(16)

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: emptyState.theme.scale.w(68)
            height: emptyState.theme.scale.w(68)
            radius: emptyState.theme.scale.w(18)
            color: emptyState.theme.paperSunken
            border.width: 1
            border.color: emptyState.theme.hairline

            LineGlyph {
                anchors.centerIn: parent
                width: emptyState.theme.scale.w(28)
                height: emptyState.theme.scale.w(28)
                kind: emptyState.glyph
                stroke: emptyState.theme.inkMuted
            }
        }

        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            font.family: emptyState.theme.fontFamily
            font.pixelSize: emptyState.theme.scale.font(24)
            font.weight: Font.Medium
            color: emptyState.theme.ink
            text: emptyState.title
            wrapMode: Text.WordWrap
        }

        Text {
            visible: emptyState.description.length > 0
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            font.family: emptyState.theme.fontFamily
            font.pixelSize: emptyState.theme.scale.font(15)
            color: emptyState.theme.inkSecondary
            text: emptyState.description
        }

        Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: emptyState.theme.scale.w(12)
            visible: emptyState.hasActions

            ActionPillButton {
                visible: emptyState.primaryActionLabel.length > 0
                theme: emptyState.theme
                variant: "primary"
                label: emptyState.primaryActionLabel
                minWidth: emptyState.theme.scale.w(152)
                focused: emptyState.actionsFocused && emptyState.focusedActionIndex === 0
                onActivated: emptyState.primaryActionTriggered()
            }

            ActionPillButton {
                visible: emptyState.secondaryActionLabel.length > 0
                theme: emptyState.theme
                variant: "secondary"
                label: emptyState.secondaryActionLabel
                minWidth: emptyState.theme.scale.w(124)
                focused: emptyState.actionsFocused && emptyState.focusedActionIndex === 1
                onActivated: emptyState.secondaryActionTriggered()
            }
        }
    }
}
