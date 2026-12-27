import QtQuick
import QtQuick.Shapes

// =============================================================================
// Aetheris 观澜 · Loran - 极简高对比单色网络状态矢量图标 (NetworkIcon)
// =============================================================================
// 形态区分：
// - wired:    RJ45 网口/有线拓扑形态（矩形外框 + 底部卡扣缺口 + 针脚）
// - wireless: 标准扇形三段信号波纹（按真实 signalStrength 分档点亮）
// - limited:  保留原网络形态并在右下角叠加克制的感叹提示
// - off/unplugged/unavailable/disconnected: 降低对比度或叠加斜线，一眼区别于受限
// =============================================================================

Item {
    id: root

    // "wired" | "wireless" | "none"
    property string mode: "none"
    // "connected" | "limited" | "disconnected" | "unplugged" | "off" | "unavailable"
    property string connectionState: "disconnected"
    // 0..100 for wireless signal tiers
    property int signalStrength: 0
    // Optional hardware hint when mode === "none"
    property bool hasWireless: false
    property color stroke: "#554C41"
    property color badgeCutout: "#F3EFE6"

    implicitWidth: 20
    implicitHeight: 20

    readonly property string effectiveMode: {
        if (mode === "wired" || mode === "ethernet") return "wired"
        if (mode === "wireless" || mode === "wifi") return "wireless"
        return hasWireless ? "wireless" : "wired"
    }
    readonly property bool isLimited: connectionState === "limited"
    readonly property bool isConnected: connectionState === "connected"
    readonly property bool isOffOrUnplugged: connectionState === "off" || connectionState === "unplugged" || connectionState === "unavailable"
    readonly property bool isIdleDisconnected: connectionState === "disconnected"
    readonly property int signalTier: {
        if (!isConnected && !isLimited) return 0
        if (signalStrength >= 72) return 3
        if (signalStrength >= 42) return 2
        if (signalStrength >= 16) return 1
        return 0
    }
    readonly property real baseScale: Math.min(width, height) / 24.0
    readonly property real activeOpacity: isConnected ? 1.0 : (isLimited ? 0.95 : (isIdleDisconnected ? 0.55 : 0.45))

    Item {
        id: canvas
        width: 24
        height: 24
        anchors.centerIn: parent
        scale: root.baseScale
        transformOrigin: Item.Center

        // ---------------------------------------------------------------------
        // 有线：RJ45 网口轮廓 + 顶部 4 针触点 + 底部卡扣缺口
        // ---------------------------------------------------------------------
        Shape {
            id: wiredShape
            anchors.fill: parent
            visible: root.effectiveMode === "wired"
            opacity: root.activeOpacity
            preferredRendererType: Shape.CurveRenderer

            // RJ45 外壳
            ShapePath {
                strokeColor: root.stroke
                strokeWidth: 1.85
                fillColor: "transparent"
                joinStyle: ShapePath.RoundJoin
                capStyle: ShapePath.RoundCap

                startX: 5.0; startY: 5.0
                PathLine { x: 19.0; y: 5.0 }
                PathLine { x: 19.0; y: 15.6 }
                PathLine { x: 15.2; y: 15.6 }
                PathLine { x: 15.2; y: 18.6 }
                PathLine { x: 8.8; y: 18.6 }
                PathLine { x: 8.8; y: 15.6 }
                PathLine { x: 5.0; y: 15.6 }
                PathLine { x: 5.0; y: 5.0 }
            }

            // 4 根金属触点针脚
            ShapePath {
                strokeColor: root.stroke
                strokeWidth: 1.6
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap

                PathMove { x: 8.4; y: 5.4 }
                PathLine { x: 8.4; y: 9.6 }
                PathMove { x: 10.8; y: 5.4 }
                PathLine { x: 10.8; y: 9.6 }
                PathMove { x: 13.2; y: 5.4 }
                PathLine { x: 13.2; y: 9.6 }
                PathMove { x: 15.6; y: 5.4 }
                PathLine { x: 15.6; y: 9.6 }
            }

            // 已连接时底部实心小横杠强化“已插稳连通”
            ShapePath {
                strokeColor: "transparent"
                fillColor: root.isConnected ? root.stroke : "transparent"
                startX: 10.2; startY: 16.0
                PathLine { x: 13.8; y: 16.0 }
                PathLine { x: 13.8; y: 17.6 }
                PathLine { x: 10.2; y: 17.6 }
                PathLine { x: 10.2; y: 16.0 }
            }
        }

        // ---------------------------------------------------------------------
        // 无线：标准扇形三段信号波纹 + 中心圆点（按信号分档）
        // ---------------------------------------------------------------------
        Item {
            id: wifiShape
            anchors.fill: parent
            visible: root.effectiveMode === "wireless"

            // 外环 (tier 3)
            Shape {
                anchors.fill: parent
                opacity: (root.isConnected || root.isLimited)
                         ? (root.signalTier >= 3 ? 1.0 : 0.24)
                         : root.activeOpacity
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                    strokeColor: root.stroke
                    strokeWidth: 1.95
                    fillColor: "transparent"
                    capStyle: ShapePath.RoundCap
                    PathAngleArc {
                        centerX: 12; centerY: 18.6
                        radiusX: 12.6; radiusY: 12.6
                        startAngle: -134; sweepAngle: 88
                    }
                }
            }

            // 中环 (tier 2)
            Shape {
                anchors.fill: parent
                opacity: (root.isConnected || root.isLimited)
                         ? (root.signalTier >= 2 ? 1.0 : 0.24)
                         : root.activeOpacity
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                    strokeColor: root.stroke
                    strokeWidth: 1.95
                    fillColor: "transparent"
                    capStyle: ShapePath.RoundCap
                    PathAngleArc {
                        centerX: 12; centerY: 18.6
                        radiusX: 8.6; radiusY: 8.6
                        startAngle: -132; sweepAngle: 84
                    }
                }
            }

            // 内环 (tier 1)
            Shape {
                anchors.fill: parent
                opacity: (root.isConnected || root.isLimited)
                         ? (root.signalTier >= 1 ? 1.0 : 0.24)
                         : root.activeOpacity
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                    strokeColor: root.stroke
                    strokeWidth: 1.95
                    fillColor: "transparent"
                    capStyle: ShapePath.RoundCap
                    PathAngleArc {
                        centerX: 12; centerY: 18.6
                        radiusX: 4.8; radiusY: 4.8
                        startAngle: -130; sweepAngle: 80
                    }
                }
            }

            // 底部信号基点
            Rectangle {
                width: 3.6
                height: 3.6
                radius: 1.8
                x: 12 - width / 2
                y: 18.6 - height / 2
                color: root.stroke
                opacity: (root.isConnected || root.isLimited) ? 1.0 : root.activeOpacity
            }
        }

        // ---------------------------------------------------------------------
        // 关闭 / 未插网线 / 未检测到：简洁斜线（与受限感叹号严格区分）
        // ---------------------------------------------------------------------
        Shape {
            anchors.fill: parent
            visible: root.isOffOrUnplugged
            preferredRendererType: Shape.CurveRenderer

            // 镂空描边
            ShapePath {
                strokeColor: root.badgeCutout
                strokeWidth: 3.4
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                startX: 4.2; startY: 4.2
                PathLine { x: 19.8; y: 19.8 }
            }

            // 主斜线
            ShapePath {
                strokeColor: root.stroke
                strokeWidth: 1.85
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                startX: 4.2; startY: 4.2
                PathLine { x: 19.8; y: 19.8 }
            }
        }

        // ---------------------------------------------------------------------
        // 受限状态：右下角极简高对比感叹号（保留底层有线/无线形态）
        // ---------------------------------------------------------------------
        Item {
            visible: root.isLimited
            x: 14.5
            y: 13.0
            width: 8.5
            height: 9.5

            Rectangle {
                anchors.centerIn: parent
                width: 7.4
                height: 9.4
                radius: 3.7
                color: root.badgeCutout
            }

            Rectangle {
                width: 2.1
                height: 4.2
                radius: 1.05
                anchors.horizontalCenter: parent.horizontalCenter
                y: 1.1
                color: root.stroke
            }

            Rectangle {
                width: 2.1
                height: 2.1
                radius: 1.05
                anchors.horizontalCenter: parent.horizontalCenter
                y: 6.4
                color: root.stroke
            }
        }
    }
}
