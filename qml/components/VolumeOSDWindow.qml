import QtQuick
import QtQuick.Window
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 系统级 Wayland layer-shell 全局独立音量 OSD 窗口
// =============================================================================
// 由 InputModeController 通过 LayerShellQt::Window 挂载到 wlr-layer-shell
// 最高层 LayerOverlay（右上角锚定，exclusiveZone = -1，不挤压任何窗口）。
// 全程使用 KeyboardInteractivityNone + setActivateOnShow(false) +
// WindowDoesNotAcceptFocus + WindowTransparentForInput，确保绝不抢焦点、
// 不拦截鼠标/触摸事件，并可在主页、第三方全屏应用及多任务浮层之上独立显示。
// =============================================================================

Window {
    id: volumeOsdWin

    required property Theme theme
    readonly property alias contentRoot: contentContainer

    property int osdWidth: Math.round(286 * (theme ? theme.uiScale : 1.0))
    property int osdHeight: Math.round(54 * (theme ? theme.uiScale : 1.0))

    title: "aetheris-volume-osd"
    color: "transparent"
    flags: Qt.FramelessWindowHint
           | Qt.WindowStaysOnTopHint
           | Qt.WindowDoesNotAcceptFocus
           | Qt.WindowTransparentForInput
    width: osdWidth
    height: osdHeight
    visible: false

    Item {
        id: contentContainer
        anchors.fill: parent
    }
}
