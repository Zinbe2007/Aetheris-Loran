import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 网页焦点提示环 (WebFocusRing)
// =============================================================================
// 大屏视觉反馈原则：清晰、克制、不遮挡内容。
//   * 只绘制描边与轻微外发光，不改变网页自身样式；
//   * 位置与尺寸来自受控脚本返回的 getBoundingClientRect（CSS px）；
//   * 完全不可交互（不接收鼠标/焦点），避免影响网页原有行为。
// =============================================================================

Item {
    id: ring

    required property Theme theme

    property rect targetRect: Qt.rect(0, 0, 0, 0)
    property real zoom: 1.0
    property bool shown: false
    property bool subtle: false      // 文本输入 / 表单控件使用更轻的描边

    readonly property color strokeColor: theme.focusWarm
    readonly property color glowColor: Qt.rgba(theme.focusWarm.r, theme.focusWarm.g,
                                               theme.focusWarm.b, 0.32)

    x: Math.round(targetRect.x * zoom) - border.width
    y: Math.round(targetRect.y * zoom) - border.width
    width: Math.max(0, Math.round(targetRect.width * zoom) + border.width * 2)
    height: Math.max(0, Math.round(targetRect.height * zoom) + border.width * 2)

    opacity: shown && width > 2 && height > 2 ? 1.0 : 0.0
    visible: opacity > 0.01
    enabled: false

    Behavior on opacity {
        NumberAnimation { duration: theme.animDurationFast; easing.type: Easing.OutCubic }
    }
    Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
    Behavior on y { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
    Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
    Behavior on height { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

    // 外发光
    Rectangle {
        anchors.fill: parent
        anchors.margins: -3
        radius: border.radius + 3
        color: "transparent"
        border.width: 5
        border.color: ring.glowColor
        opacity: 0.55
    }

    Rectangle {
        id: border
        anchors.fill: parent
        radius: Math.min(10, height / 2)
        color: ring.subtle
               ? Qt.rgba(ring.theme.paper.r, ring.theme.paper.g, ring.theme.paper.b, 0.10)
               : Qt.rgba(ring.theme.paper.r, ring.theme.paper.g, ring.theme.paper.b, 0.06)
        border.width: Math.max(2, Math.round(3 * ring.theme.uiScale))
        border.color: ring.strokeColor
    }
}