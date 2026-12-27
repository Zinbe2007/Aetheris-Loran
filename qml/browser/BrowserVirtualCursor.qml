import QtQuick
import "../theme"

// =============================================================================
// Aetheris Browser - 高对比度虚拟鼠标光标 (BrowserVirtualCursor)
// =============================================================================
// 纯视觉呈现层，不截获鼠标/滚轮/键盘事件（所有事件由 BrowserShell 状态机统一裁决）：
//   * 双对比环（浅色外圈 + 深墨中圈 + 陶土暖色/鼠尾草状态色），确保在纯白与
//     纯黑网页上都保持高对比度清晰可见
//   * 支持 3 种悬停语义: default (普通) | link (可点击) | input (文本输入)
// =============================================================================

Item {
    id: cursorLayer

    required property Theme theme
    property real cursorX: 0
    property real cursorY: 0
    property bool shown: false
    property string cursorKind: "default"    // default | link | input
    property bool clicking: false

    visible: opacity > 0.001
    opacity: shown ? 1.0 : 0.0
    enabled: false

    Behavior on opacity {
        NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
    }

    Item {
        id: cursorRing
        readonly property real baseSize: cursorLayer.cursorKind === "link"
            ? cursorLayer.theme.scale.w(38)
            : (cursorLayer.cursorKind === "input"
                ? cursorLayer.theme.scale.w(34)
                : cursorLayer.theme.scale.w(30))
        readonly property real renderScale: cursorLayer.clicking ? 0.84 : 1.0

        width: baseSize
        height: baseSize
        x: cursorLayer.cursorX - width / 2
        y: cursorLayer.cursorY - height / 2
        scale: renderScale

        Behavior on width { NumberAnimation { duration: 100; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 100; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 80; easing.type: Easing.OutCubic } }

        // 深墨外描边阴影环（保证在纯白/高亮度网页上锐利可见）
        Rectangle {
            anchors.fill: parent
            anchors.margins: -2
            radius: width / 2
            color: "transparent"
            border.width: 2
            border.color: Qt.rgba(0.11, 0.10, 0.09, 0.58)
        }

        // 高亮米白主对比环（保证在纯黑/深色网页上锐利可见）
        Rectangle {
            anchors.fill: parent
            radius: width / 2
            color: {
                if (cursorLayer.cursorKind === "link")
                    return Qt.rgba(cursorLayer.theme.accentWarm.r,
                                   cursorLayer.theme.accentWarm.g,
                                   cursorLayer.theme.accentWarm.b, 0.22)
                if (cursorLayer.cursorKind === "input")
                    return Qt.rgba(cursorLayer.theme.accentSage.r,
                                   cursorLayer.theme.accentSage.g,
                                   cursorLayer.theme.accentSage.b, 0.20)
                return Qt.rgba(0.98, 0.97, 0.94, 0.22)
            }
            border.width: Math.max(2.5, Math.round(3 * cursorLayer.theme.uiScale / 1.5))
            border.color: "#FCF9F2"
        }

        // 内状态描边环
        Rectangle {
            anchors.fill: parent
            anchors.margins: 2.5
            radius: width / 2
            color: "transparent"
            border.width: Math.max(1.5, Math.round(2 * cursorLayer.theme.uiScale / 1.5))
            border.color: cursorLayer.cursorKind === "link"
                ? cursorLayer.theme.accentWarm
                : (cursorLayer.cursorKind === "input"
                    ? cursorLayer.theme.accentSage
                    : "#2E2A24")
        }

        // 中心定位点（普通/链接态）
        Rectangle {
            visible: cursorLayer.cursorKind !== "input"
            anchors.centerIn: parent
            width: Math.max(5, Math.round(6 * cursorLayer.theme.uiScale / 1.5))
            height: width
            radius: width / 2
            color: cursorLayer.cursorKind === "link"
                ? cursorLayer.theme.accentWarm
                : "#2E2A24"
            border.width: 1
            border.color: "#FCF9F2"
        }

        // I-beam 输入竖条（输入态）
        Rectangle {
            visible: cursorLayer.cursorKind === "input"
            anchors.centerIn: parent
            width: 3
            height: Math.round(14 * cursorLayer.theme.uiScale / 1.5)
            radius: 1.5
            color: cursorLayer.theme.accentSage
            border.width: 0.5
            border.color: "#FCF9F2"
        }
    }
}
