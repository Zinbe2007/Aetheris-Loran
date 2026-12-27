import QtQuick
import QtQuick.Window
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 系统级 Wayland layer-shell 底部操作提示栏窗口
// =============================================================================
// 由 InputModeController 通过 LayerShellQt::Window 挂载到 wlr-layer-shell
// 的底部边缘（LayerTop + AnchorBottom|Left|Right + 动态 exclusiveZone）。
// 仅在 Wayland 会话下激活；非 Wayland 环境自动回退至主窗口内嵌 ControllerActionBar。
// =============================================================================

Window {
    id: actionBarWin

    required property Theme theme
    property string deviceType: "unknown"
    property var actions: []
    property string modeBadge: ""
    property bool barVisible: true
    property int barHeight: Math.round(48 * (theme ? theme.uiScale : 1.0))
    property bool swapAb: false
    property var effectiveBindings: ({})
    readonly property bool hasContent: innerBar.hasContent

    title: "aetheris-action-bar"
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.WindowDoesNotAcceptFocus
    width: Screen.width > 0 ? Screen.width : 1920
    height: barHeight
    visible: false

    ActionHintBar {
        id: innerBar
        anchors.fill: parent
        theme: actionBarWin.theme
        deviceType: actionBarWin.deviceType
        hints: actionBarWin.actions
        modeBadge: actionBarWin.modeBadge
        swapAb: actionBarWin.swapAb
        effectiveBindings: actionBarWin.effectiveBindings
        alwaysVisible: false
        autoHidden: !actionBarWin.barVisible
    }
}
