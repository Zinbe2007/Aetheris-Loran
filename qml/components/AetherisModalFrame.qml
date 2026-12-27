import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 通用弹窗 / 抽屉框架 (AetherisModalFrame)
// =============================================================================
// 严格对齐 MusicPage 弹窗与队列抽屉视觉规格：
// - 柔和半透明遮罩 (theme.scrim, 0.38)
// - mode: "dialog" (居中圆角 18) | "drawer" (右侧贴边抽屉)
// - 统一标题 (22 DemiBold MiSans) + 可选副标题 + 1px hairline 分割线
// =============================================================================

Item {
    id: modal

    required property Theme theme
    property bool open: false
    property string mode: "dialog" // dialog | drawer
    property string title: ""
    property string subtitle: ""
    property real dialogWidth: theme.scale.w(760)
    property real dialogHeight: theme.scale.h(580)
    property real drawerWidth: theme.scale.w(460)
    property real bottomInset: 0
    property bool showHeader: title.length > 0
    property bool showCloseButton: false

    default property alias body: bodySlot.data
    property alias headerTrailing: trailingSlot.data

    signal closeRequested()

    visible: opacity > 0.001
    opacity: open ? 1.0 : 0.0
    Behavior on opacity { NumberAnimation { duration: modal.theme.animDurationFast; easing.type: Easing.OutCubic } }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(modal.theme.scrim.r, modal.theme.scrim.g, modal.theme.scrim.b, 0.38)
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            onWheel: function(wheel) { wheel.accepted = true }
            onClicked: function(mouse) {
                mouse.accepted = true
                modal.closeRequested()
            }
        }
    }

    Rectangle {
        id: surfaceCard
        readonly property bool isDrawer: modal.mode === "drawer"

        anchors.centerIn: isDrawer ? undefined : parent
        anchors.right: isDrawer ? parent.right : undefined
        anchors.top: isDrawer ? parent.top : undefined
        anchors.bottom: isDrawer ? parent.bottom : undefined
        anchors.bottomMargin: isDrawer ? modal.bottomInset : 0

        width: isDrawer
            ? Math.min(parent.width, modal.drawerWidth)
            : Math.min(parent.width - modal.theme.scale.w(120), modal.dialogWidth)
        height: isDrawer
            ? undefined
            : Math.min(parent.height - modal.theme.scale.h(96) - modal.bottomInset, modal.dialogHeight)
        radius: isDrawer ? 0 : modal.theme.pageModalRadius
        color: modal.theme.paperElevated
        border.width: 1
        border.color: modal.theme.hairline
        clip: true

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            onWheel: function(wheel) { wheel.accepted = true }
        }

        Item {
            id: headerArea
            visible: modal.showHeader
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: modal.theme.scale.w(28)
            anchors.rightMargin: modal.theme.scale.w(28)
            height: visible ? modal.theme.scale.h(modal.subtitle.length > 0 ? 74 : 62) : 0

            Column {
                anchors.left: parent.left
                anchors.right: trailingSlot.left
                anchors.rightMargin: modal.theme.scale.w(12)
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2

                Text {
                    width: parent.width
                    text: modal.title
                    font.family: modal.theme.fontFamily
                    font.pixelSize: modal.theme.pageModalTitleSize
                    font.weight: Font.DemiBold
                    color: modal.theme.ink
                    elide: Text.ElideRight
                }

                Text {
                    visible: modal.subtitle.length > 0
                    width: parent.width
                    text: modal.subtitle
                    font.family: modal.theme.fontFamily
                    font.pixelSize: modal.theme.pageRowSubtitleSize
                    color: modal.theme.inkMuted
                    elide: Text.ElideRight
                }
            }

            Row {
                id: trailingSlot
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: modal.theme.scale.w(8)

                ActionPillButton {
                    visible: modal.showCloseButton
                    theme: modal.theme
                    label: "关闭"
                    minWidth: modal.theme.scale.w(64)
                    onActivated: modal.closeRequested()
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: modal.theme.hairline
            }
        }

        Item {
            id: bodySlot
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: headerArea.bottom
            anchors.bottom: parent.bottom
            anchors.leftMargin: modal.theme.scale.w(28)
            anchors.rightMargin: modal.theme.scale.w(28)
            anchors.topMargin: modal.theme.scale.h(16)
            anchors.bottomMargin: modal.theme.scale.h(22)
        }
    }
}
