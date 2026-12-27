import QtQuick
import QtQuick.Window
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 系统级 Wayland layer-shell 全局电源/系统菜单窗口
// =============================================================================
// 由 InputModeController 通过 LayerShellQt::Window 挂载到 wlr-layer-shell
// 的最高层 LayerOverlay（exclusiveZone = -1，覆盖 100% 屏幕并置于任何全屏
// 第三方应用之上）。打开时启用 KeyboardInteractivityExclusive 确保方向键/
// 键鼠/手柄立即接管菜单；关闭时立即隐藏并归还焦点给下层应用或 Aetheris 主界面。
// 故意不设置 Qt.WindowDoesNotAcceptFocus，保证菜单能够接收键盘输入。
// =============================================================================

Window {
    id: powerMenuWin

    required property Theme theme
    readonly property alias contentRoot: contentContainer

    signal closeRequested()

    title: "aetheris-power-menu"
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint
    width: Screen.width > 0 ? Screen.width : 1920
    height: Screen.height > 0 ? Screen.height : 1080
    visible: false

    onClosing: function(close) {
        close.accepted = false
        powerMenuWin.closeRequested()
    }

    Item {
        id: contentContainer
        anchors.fill: parent
    }
}
