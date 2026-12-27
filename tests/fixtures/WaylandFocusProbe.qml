import QtQuick
import QtQuick.Window

// =============================================================================
// Aetheris P0-K · 外部 Wayland 应用焦点探针
// =============================================================================
// 由 Aetheris Shell 的 AppManager 通过 QProcess 拉起（独立进程），用于验证：
//   1. 外部 Wayland 应用能在 labwc 下启动并映射窗口；
//   2. 应用退出后 Shell 能恢复焦点；
//   3. 退出后没有 qml/子进程残留。
// 仅用于自动化测试，不作为生产界面。
// =============================================================================

Window {
    id: root
    width: 720
    height: 420
    visible: true
    title: "Aetheris External Probe"
    color: "#1d3557"

    Column {
        anchors.centerIn: parent
        spacing: 18

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "EXTERNAL WAYLAND PROBE"
            color: "#f1faee"
            font.pixelSize: 30
            font.bold: true
        }

        Rectangle {
            width: 460
            height: 64
            radius: 12
            color: "#f1faee"

            TextInput {
                id: input
                anchors.fill: parent
                anchors.margins: 12
                verticalAlignment: TextInput.AlignVCenter
                font.pixelSize: 24
                color: "#1d3557"
                focus: true
                clip: true
                onTextChanged: console.log("EXTERNAL_PROBE_TEXT=" + text)
            }
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "该窗口将在 6 秒后自动退出"
            color: "#a8dadc"
            font.pixelSize: 16
        }
    }

    Component.onCompleted: console.log("EXTERNAL_PROBE_READY")

    Timer {
        interval: 6000
        running: true
        onTriggered: {
            console.log("EXTERNAL_PROBE_CLOSING")
            Qt.quit()
        }
    }
}
