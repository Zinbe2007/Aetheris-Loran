import QtQuick
import QtQuick.Window

// =============================================================================
// Aetheris Input · 外部 Qt 应用输入探针
// =============================================================================
// 用途：在独立 Qt 进程中通过标准 QT_IM_MODULE=fcitx5 前端连接 Fcitx 5，
// 验证第三方应用无需 Aetheris 面板即可使用系统输入法协议提交中文。
// 仅用于自动化测试，不作为生产界面。
// =============================================================================

Window {
    id: probe
    width: 720
    height: 220
    visible: true
    title: "Aetheris External IME Probe"
    color: "#F3EFE6"

    Text {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: 18
        text: "外部应用输入探针（标准 QT_IM_MODULE=fcitx5）"
        font.pixelSize: 16
        color: "#625B51"
    }

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 18
        height: 96
        radius: 12
        color: "#FAF7F0"
        border.width: 2
        border.color: input.activeFocus ? "#A9714F" : "#DCD3C4"

        TextInput {
            id: input
            objectName: "externalImeInput"
            anchors.fill: parent
            anchors.margins: 14
            verticalAlignment: TextInput.AlignVCenter
            font.pixelSize: 28
            color: "#2E2A24"
            focus: true
            clip: true
            inputMethodHints: Qt.ImhNoPredictiveText

            onTextChanged: {
                console.log("PROBE_TEXT=" + text)
            }
        }
    }
}