import QtQuick 2.15
import QtQuick.Window 2.15
import SddmComponents 2.0

// =============================================================================
// Aetheris 观澜 · Loran — SDDM 回退登录主题
// =============================================================================
// 正常启动使用 Autologin + Relogin，不显示本界面。
// 仅在自动登录失败、维护模式或用户主动注销时作为品牌化的恢复入口出现。
// 不包含 KDE/Breeze 默认桌面元素。
// =============================================================================

Rectangle {
    id: root
    width: Screen.width
    height: Screen.height
    color: "#F3EFE6"

    property int sessionIndex: sessionModel.lastIndex >= 0 ? sessionModel.lastIndex : 0
    property string clockText: Qt.formatDateTime(new Date(), "HH:mm")

    Background {
        anchors.fill: parent
        source: config.background
        fillMode: Image.PreserveAspectCrop
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: root.clockText = Qt.formatDateTime(new Date(), "HH:mm")
    }

    // 品牌字标（与 Shell 首页一致：陶土圆点 + MiSans 字标）
    Item {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.leftMargin: 96
        anchors.topMargin: 64
        width: 520
        height: 110

        Image {
            width: 44
            height: 44
            source: "logo.svg"
            sourceSize: Qt.size(96, 96)
            fillMode: Image.PreserveAspectFit
            smooth: true
            anchors.verticalCenter: wordmark.verticalCenter
        }
        Text {
            id: wordmark
            anchors.left: parent.left
            anchors.leftMargin: 58
            text: "Aetheris"
            font.family: "MiSans"
            font.pixelSize: 52
            font.weight: Font.Normal
            color: "#2E2A24"
        }
        Text {
            anchors.left: parent.left
            anchors.leftMargin: 40
            anchors.top: wordmark.bottom
            anchors.topMargin: 2
            text: "观澜 · Loran"
            font.family: "MiSans"
            font.pixelSize: 18
            color: "#6B6155"
        }
    }

    // 登录卡片
    Rectangle {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.rightMargin: 120
        width: 480
        height: 540
        radius: 28
        color: "#FCFAF5"
        border.width: 1
        border.color: "#DCD3C4"

        Column {
            anchors.fill: parent
            anchors.margins: 40
            spacing: 14

            Text {
                text: "登录 Aetheris"
                font.family: "MiSans"
                font.pixelSize: 24
                font.weight: Font.DemiBold
                color: "#2E2A24"
            }
            Text {
                text: root.clockText + "   ·   " + sddm.hostName
                font.family: "MiSans"
                font.pixelSize: 13
                color: "#8E8577"
            }

            Item { width: 1; height: 10 }

            Text {
                text: "系统账户"
                font.family: "MiSans"
                font.pixelSize: 12
                color: "#8E8577"
            }
            TextBox {
                id: userField
                width: parent.width
                height: 52
                text: userModel.lastUser
                color: "#FAF7F0"
                borderColor: "#DCD3C4"
                focusColor: "#A9714F"
                hoverColor: "#C7BCAC"
                textColor: "#2E2A24"
                font.family: "MiSans"
                font.pixelSize: 17
                radius: 10
                KeyNavigation.tab: passwordField
                Keys.onReturnPressed: passwordField.focus = true
            }

            Text {
                text: "系统密码"
                font.family: "MiSans"
                font.pixelSize: 12
                color: "#8E8577"
            }
            PasswordBox {
                id: passwordField
                width: parent.width
                height: 52
                color: "#FAF7F0"
                borderColor: "#DCD3C4"
                focusColor: "#A9714F"
                hoverColor: "#C7BCAC"
                textColor: "#2E2A24"
                font.family: "MiSans"
                font.pixelSize: 17
                radius: 10
                KeyNavigation.tab: loginButton
                Keys.onReturnPressed: root.doLogin()
            }

            Text {
                id: errorText
                width: parent.width
                height: 20
                text: ""
                font.family: "MiSans"
                font.pixelSize: 12
                color: "#A6564D"
                wrapMode: Text.WordWrap
            }

            Button {
                id: loginButton
                width: parent.width
                height: 50
                text: "登录"
                color: "#A9714F"
                activeColor: "#B9825F"
                pressedColor: "#8E5B3F"
                borderColor: "#A9714F"
                textColor: "#FFFDF8"
                font.family: "MiSans"
                font.pixelSize: 16
                onClicked: root.doLogin()
            }

            Row {
                width: parent.width
                spacing: 12
                height: 44

                Button {
                    width: (parent.width - parent.spacing) / 2
                    height: 40
                    text: "重启"
                    color: "#F1EBE0"
                    activeColor: "#E8DFD2"
                    pressedColor: "#DDD2C1"
                    borderColor: "#C7BCAC"
                    textColor: "#625B51"
                    font.family: "MiSans"
                    font.pixelSize: 13
                    onClicked: sddm.reboot()
                }
                Button {
                    width: (parent.width - parent.spacing) / 2
                    height: 40
                    text: "关机"
                    color: "#F1EBE0"
                    activeColor: "#E8DFD2"
                    pressedColor: "#DDD2C1"
                    borderColor: "#C7BCAC"
                    textColor: "#A6564D"
                    font.family: "MiSans"
                    font.pixelSize: 13
                    onClicked: sddm.powerOff()
                }
            }
        }
    }

    Text {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 28
        text: "恢复入口：Ctrl+Alt+F2 进入 TTY · 开机按住 Esc 显示 GRUB 菜单"
        font.family: "MiSans"
        font.pixelSize: 11
        color: "#8E8577"
    }

    function doLogin() {
        errorText.text = ""
        if (userField.text.length === 0) {
            errorText.text = "请输入系统账户"
            return
        }
        sddm.login(userField.text, passwordField.text, root.sessionIndex)
    }

    Connections {
        target: sddm
        function onLoginFailed() {
            errorText.text = "登录失败，请检查账户与密码"
            passwordField.text = ""
            passwordField.focus = true
        }
        function onInformationMessage(message) {
            errorText.text = String(message)
        }
    }

    Component.onCompleted: {
        if (userField.text.length > 0)
            passwordField.focus = true
        else
            userField.focus = true
    }
}
