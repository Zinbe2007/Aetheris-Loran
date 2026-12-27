import QtQuick
import "../theme"
import "../services"

// =============================================================================
// Aetheris 观澜 · Loran - 全局通知覆盖层 (NotificationOverlay)
// =============================================================================
// 挂在 Main.qml 根节点，与页面切换无关；错误不会因离开 Home 而丢失。
// 底部留出 Dock 安全区，最多 4 条，支持自动消失与手动关闭。
// =============================================================================

Item {
    id: overlay

    required property Theme theme
    property bool avoidTopRightOsd: false
    property real osdReservedHeight: 0

    anchors.fill: parent
    // 低于输入面板(900)/电源弹窗，避免遮住系统面板的操作栏。
    z: 850

    function colorFor(level) {
        if (level === NotificationCenter.success) return overlay.theme.successSoft
        if (level === NotificationCenter.warning) return overlay.theme.warningSoft
        if (level === NotificationCenter.error) return overlay.theme.dangerSoft
        return overlay.theme.accentWarm
    }

    Column {
        id: stack

        // 顶部居中轻量通知区：避开右上角音量 OSD 与页面右侧操作按钮，避免遮挡交互控件。
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: Math.round(18 * overlay.theme.uiScale)
        spacing: Math.round(8 * overlay.theme.uiScale)

        Repeater {
            model: NotificationCenter.model

            delegate: Rectangle {
                id: card

                required property int notificationId
                required property string message
                required property int level
                required property int timeoutMs

                width: Math.min(Math.round(380 * overlay.theme.uiScale),
                                overlay.width - 2 * overlay.theme.safeMarginH)
                height: Math.max(Math.round(46 * overlay.theme.uiScale),
                                 textItem.implicitHeight + Math.round(20 * overlay.theme.uiScale))
                radius: Math.round(12 * overlay.theme.uiScale)
                color: overlay.theme.paperElevated
                border.width: 1
                border.color: overlay.theme.hairlineStrong
                opacity: 0.0
                scale: 0.96

                Rectangle {
                    width: Math.round(4 * overlay.theme.uiScale)
                    height: parent.height - Math.round(14 * overlay.theme.uiScale)
                    radius: width / 2
                    anchors.left: parent.left
                    anchors.leftMargin: Math.round(10 * overlay.theme.uiScale)
                    anchors.verticalCenter: parent.verticalCenter
                    color: overlay.colorFor(card.level)
                }

                Text {
                    id: textItem
                    anchors.left: parent.left
                    anchors.leftMargin: Math.round(26 * overlay.theme.uiScale)
                    anchors.right: closeArea.left
                    anchors.rightMargin: Math.round(8 * overlay.theme.uiScale)
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Math.round(70 * overlay.theme.uiScale)
                    text: card.message
                    wrapMode: Text.Wrap
                    maximumLineCount: 4
                    elide: Text.ElideRight
                    font.pixelSize: Math.round(13.5 * overlay.theme.uiScale)
                    font.weight: Font.Medium
                    font.family: overlay.theme.fontFamily
                    color: overlay.theme.ink
                }

                MouseArea {
                    id: closeArea
                    width: Math.round(36 * overlay.theme.uiScale)
                    height: parent.height
                    anchors.right: parent.right
                    cursorShape: Qt.PointingHandCursor
                    onClicked: NotificationCenter.dismiss(card.notificationId)
                    Text {
                        anchors.centerIn: parent
                        text: "×"
                        font.pixelSize: Math.round(18 * overlay.theme.uiScale)
                        color: overlay.theme.inkMuted
                    }
                }

                Timer {
                    interval: card.level === NotificationCenter.error
                              ? Math.max(5000, card.timeoutMs)
                              : Math.max(2000, card.timeoutMs)
                    running: card.timeoutMs > 0
                    repeat: false
                    onTriggered: NotificationCenter.dismiss(card.notificationId)
                }

                NumberAnimation on opacity {
                    to: 1.0
                    duration: overlay.theme.animDurationFast
                    easing.type: Easing.OutCubic
                }
                NumberAnimation on scale {
                    to: 1.0
                    duration: overlay.theme.animDurationFast
                    easing.type: Easing.OutCubic
                }
            }
        }
    }
}