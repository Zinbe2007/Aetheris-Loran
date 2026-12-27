import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 首次启动原生手柄应用输入模式弹窗
// =============================================================================
// 遵循 MiSans 与暖米白/炭墨低饱和大屏视觉语言，复用 AetherisModalFrame。
// 支持手柄 D-Pad / A / B 与键盘 方向键 / Tab / Enter / Esc 全流程操作。
// =============================================================================

FocusScope {
    id: dialog
    z: 1050
    anchors.fill: parent

    required property Theme theme
    property bool isOpen: false
    property string appId: ""
    property string appName: ""
    property string detectReason: ""
    // 0: 保持原生直通 (passthrough) | 1: 开启指针模式 (pointer)
    property int selectedIndex: 0

    signal modeSelected(string mode)
    signal dismissed()

    visible: opacity > 0.001
    opacity: isOpen ? 1.0 : 0.0

    Behavior on opacity {
        NumberAnimation {
            duration: dialog.theme.animDurationFast
            easing.type: Easing.OutCubic
        }
    }

    function openForApp(id, name, reason) {
        appId = id || ""
        appName = name || id || ""
        detectReason = reason || ""
        selectedIndex = 0
        isOpen = true
        forceActiveFocus()
    }

    function close() {
        isOpen = false
    }

    function moveSelection(delta) {
        var next = selectedIndex + delta
        if (next < 0) next = 1
        if (next > 1) next = 0
        selectedIndex = next
    }

    function confirmSelection() {
        var chosen = (selectedIndex === 0) ? "passthrough" : "pointer"
        isOpen = false
        modeSelected(chosen)
    }

    Keys.onLeftPressed: moveSelection(-1)
    Keys.onRightPressed: moveSelection(1)
    Keys.onUpPressed: moveSelection(-1)
    Keys.onDownPressed: moveSelection(1)
    Keys.onTabPressed: moveSelection(1)
    Keys.onBacktabPressed: moveSelection(-1)
    Keys.onReturnPressed: confirmSelection()
    Keys.onEnterPressed: confirmSelection()
    Keys.onSelectPressed: confirmSelection()
    Keys.onSpacePressed: confirmSelection()
    Keys.onEscapePressed: { isOpen = false; dismissed() }
    Keys.onBackPressed: { isOpen = false; dismissed() }

    AetherisModalFrame {
        id: frame
        anchors.fill: parent
        theme: dialog.theme
        open: dialog.isOpen
        mode: "dialog"
        title: "检测到支持手柄的应用"
        subtitle: dialog.appName.length > 0
                  ? (dialog.appName + (dialog.appId.length > 0 && dialog.appId !== dialog.appName ? "  ·  " + dialog.appId : ""))
                  : dialog.appId
        dialogWidth: dialog.theme.scale.w(680)
        dialogHeight: dialog.theme.scale.h(320)
        showCloseButton: false

        onCloseRequested: {
            dialog.isOpen = false
            dialog.dismissed()
        }

        Column {
            anchors.fill: parent
            spacing: Math.round(20 * dialog.theme.uiScale)

            Text {
                width: parent.width
                text: "检测到该应用可能支持手柄控制，是否开启虚拟指针模式？（后续可在系统菜单中随时切换）"
                wrapMode: Text.WordWrap
                lineHeight: 1.45
                font.family: dialog.theme.fontFamily
                font.pixelSize: Math.round(16 * dialog.theme.uiScale)
                color: dialog.theme.inkSecondary
            }

            Row {
                width: parent.width
                spacing: Math.round(14 * dialog.theme.uiScale)

                Rectangle {
                    id: btnPassthrough
                    width: (parent.width - parent.spacing) / 2
                    height: Math.round(86 * dialog.theme.uiScale)
                    radius: Math.round(14 * dialog.theme.uiScale)
                    readonly property bool focused: dialog.selectedIndex === 0
                    color: focused ? dialog.theme.focusInk : dialog.theme.paperCard
                    border.width: focused ? 2 : 1
                    border.color: focused ? dialog.theme.accentWarm : dialog.theme.hairlineStrong
                    scale: focused ? 1.02 : 1.0

                    Behavior on color { ColorAnimation { duration: 110 } }
                    Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                    Column {
                        anchors.centerIn: parent
                        width: parent.width - Math.round(28 * dialog.theme.uiScale)
                        spacing: Math.round(4 * dialog.theme.uiScale)

                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: "保持原生直通"
                            font.family: dialog.theme.fontFamily
                            font.pixelSize: Math.round(17 * dialog.theme.uiScale)
                            font.weight: Font.DemiBold
                            color: btnPassthrough.focused ? dialog.theme.focusInkText : dialog.theme.ink
                        }

                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: "隐藏底栏 · 全屏直通手柄"
                            font.family: dialog.theme.fontFamily
                            font.pixelSize: Math.round(12.5 * dialog.theme.uiScale)
                            color: btnPassthrough.focused ? dialog.theme.focusInkTextMuted : dialog.theme.inkMuted
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: dialog.selectedIndex = 0
                        onClicked: {
                            dialog.selectedIndex = 0
                            dialog.confirmSelection()
                        }
                    }
                }

                Rectangle {
                    id: btnPointer
                    width: (parent.width - parent.spacing) / 2
                    height: Math.round(86 * dialog.theme.uiScale)
                    radius: Math.round(14 * dialog.theme.uiScale)
                    readonly property bool focused: dialog.selectedIndex === 1
                    color: focused ? dialog.theme.focusInk : dialog.theme.paperCard
                    border.width: focused ? 2 : 1
                    border.color: focused ? dialog.theme.accentWarm : dialog.theme.hairlineStrong
                    scale: focused ? 1.02 : 1.0

                    Behavior on color { ColorAnimation { duration: 110 } }
                    Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                    Column {
                        anchors.centerIn: parent
                        width: parent.width - Math.round(28 * dialog.theme.uiScale)
                        spacing: Math.round(4 * dialog.theme.uiScale)

                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: "开启指针模式"
                            font.family: dialog.theme.fontFamily
                            font.pixelSize: Math.round(17 * dialog.theme.uiScale)
                            font.weight: Font.DemiBold
                            color: btnPointer.focused ? dialog.theme.focusInkText : dialog.theme.ink
                        }

                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: "常驻底栏 · 左摇杆模拟鼠标"
                            font.family: dialog.theme.fontFamily
                            font.pixelSize: Math.round(12.5 * dialog.theme.uiScale)
                            color: btnPointer.focused ? dialog.theme.focusInkTextMuted : dialog.theme.inkMuted
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: dialog.selectedIndex = 1
                        onClicked: {
                            dialog.selectedIndex = 1
                            dialog.confirmSelection()
                        }
                    }
                }
            }

            Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: "选择将被记住，之后可随时切换"
                font.family: dialog.theme.fontFamily
                font.pixelSize: Math.round(12 * dialog.theme.uiScale)
                color: dialog.theme.inkMuted
                elide: Text.ElideRight
            }
        }
    }
}
