import QtQuick
import QtQuick.Window
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 系统级 Wayland layer-shell 大屏后台多任务窗口
// =============================================================================
// 由 InputModeController 通过 LayerShellQt::Window 挂载到 wlr-layer-shell
// 最高层 LayerOverlay（exclusiveZone = -1，100% 全屏覆盖任意全屏第三方应用）。
// 打开时启用 KeyboardInteractivityExclusive 抢占手柄、遥控器与键盘输入；
// 关闭时立即隐藏并归还焦点。故意不设置 Qt.WindowDoesNotAcceptFocus。
// =============================================================================

Window {
    id: taskSwitcherWin

    required property Theme theme
    readonly property alias contentRoot: contentContainer

    signal closeRequested()

    title: "aetheris-task-switcher"
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint
    width: Screen.width > 0 ? Screen.width : 1920
    height: Screen.height > 0 ? Screen.height : 1080
    visible: false

    onClosing: function(close) {
        close.accepted = false
        taskSwitcherWin.closeRequested()
    }

    Item {
        id: contentContainer
        anchors.fill: parent
    }
}
