import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 页面缩放面板 (BrowserZoomPanel)
// =============================================================================
// 对齐 MusicPage 弹窗与 ActionPillButton 规范，默认大屏缩放基准 150%。
// =============================================================================

FocusScope {
    id: zoomPanel

    required property Theme theme
    required property var palette
    property bool active: false
    property int focusIndex: 1
    property real currentZoom: 1.5

    signal zoomOutRequested()
    signal zoomResetRequested()
    signal zoomInRequested()
    signal closeRequested()

    function focusDefault() {
        focusIndex = 1
        forceActiveFocus()
    }

    function moveFocus(direction) {
        if (direction === "left") focusIndex = Math.max(0, focusIndex - 1)
        else if (direction === "right") focusIndex = Math.min(2, focusIndex + 1)
    }

    function activate() {
        if (focusIndex === 0) zoomPanel.zoomOutRequested()
        else if (focusIndex === 1) zoomPanel.zoomResetRequested()
        else zoomPanel.zoomInRequested()
    }

    visible: opacity > 0.001
    opacity: active ? 1.0 : 0.0
    Behavior on opacity { NumberAnimation { duration: zoomPanel.theme.animDurationFast } }

    onActiveChanged: {
        if (active) focusDefault()
    }

    Keys.onLeftPressed: function(event) { event.accepted = true; moveFocus("left") }
    Keys.onRightPressed: function(event) { event.accepted = true; moveFocus("right") }
    Keys.onReturnPressed: function(event) { event.accepted = true; activate() }
    Keys.onEnterPressed: function(event) { event.accepted = true; activate() }

    Rectangle {
        anchors.fill: parent
        radius: zoomPanel.theme.pageModalRadius
        color: zoomPanel.theme.paperElevated
        border.width: 1
        border.color: zoomPanel.theme.hairline

        Column {
            anchors.centerIn: parent
            spacing: zoomPanel.theme.scale.h(16)

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "页面缩放（默认 150%）"
                color: zoomPanel.theme.inkMuted
                font.pixelSize: zoomPanel.theme.pageRowSubtitleSize
                font.family: zoomPanel.theme.fontFamily
            }

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: zoomPanel.theme.scale.w(12)

                ActionPillButton {
                    theme: zoomPanel.theme
                    label: "−"
                    minWidth: zoomPanel.theme.scale.w(78)
                    focused: zoomPanel.active && zoomPanel.focusIndex === 0
                    onActivated: { zoomPanel.focusIndex = 0; zoomPanel.zoomOutRequested() }
                }
                ActionPillButton {
                    theme: zoomPanel.theme
                    variant: "primary"
                    label: String(Math.round(zoomPanel.currentZoom * 100)) + "%"
                    minWidth: zoomPanel.theme.scale.w(140)
                    focused: zoomPanel.active && zoomPanel.focusIndex === 1
                    onActivated: { zoomPanel.focusIndex = 1; zoomPanel.zoomResetRequested() }
                }
                ActionPillButton {
                    theme: zoomPanel.theme
                    label: "+"
                    minWidth: zoomPanel.theme.scale.w(78)
                    focused: zoomPanel.active && zoomPanel.focusIndex === 2
                    onActivated: { zoomPanel.focusIndex = 2; zoomPanel.zoomInRequested() }
                }
            }
        }
    }
}
