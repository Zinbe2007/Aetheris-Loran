import QtQuick
import QtQuick.Shapes

// =============================================================================
// Aetheris 观澜 · Loran - 控制器按键矢量图形 (ControllerKeyGlyph)
// =============================================================================
// 仅使用 QML 矢量绘制，无第三方图标库、无 Emoji，遵循 Theme 极简低饱和语言：
//   手柄: "A" "B" "X" "Y" | "LB" "RB" | "LS" "RS" | "MENU"
//   遥控器: "OK" "BACK" "DPAD" "UP" "DOWN" "LEFT" "RIGHT" "MENU" "HOME" "PLAYPAUSE" "VOL"
// =============================================================================

Item {
    id: key

    property string kind: "A"
    property color ink: "#ECE7DD"
    property real lineWidth: 1.7
    property bool emphasized: false

    implicitWidth: 28
    implicitHeight: 28

    readonly property real scaleFactor: height / 30.0
    readonly property bool isFaceButton: kind === "A" || kind === "B"
                                         || kind === "X" || kind === "Y"
    readonly property bool isShoulder: kind === "LB" || kind === "RB"
                                         || kind === "LT" || kind === "RT"
                                         || kind === "CH-" || kind === "CH+"
    readonly property bool isStick: kind === "LS" || kind === "RS"
                                      || kind === "L3" || kind === "R3"
    readonly property bool isPillKey: kind === "GUIDE" || kind === "VIEW"
                                        || kind === "LT/RT" || kind === "PADDLE1"
                                        || kind === "PADDLE2" || kind === "PADDLE3"
                                        || kind === "PADDLE4" || kind === "SHARE"
                                        || kind === "APPSELECT" || kind === "MUTE"
                                        || kind === "UP/DOWN" || kind === "↑/↓"
    readonly property bool isArrow: kind === "UP" || kind === "DOWN"
                                    || kind === "LEFT" || kind === "RIGHT"
    readonly property bool isLeftRight: kind === "LR" || kind === "←/→"

    // ---- 手柄面键：A/B/X/Y（低饱和色，避免高饱和色块） ----
    Rectangle {
        visible: key.isFaceButton
        anchors.centerIn: parent
        width: Math.round(20 * key.scaleFactor)
        height: width
        radius: width / 2
        color: {
            if (key.kind === "A") return "#587654"
            if (key.kind === "B") return "#985A52"
            if (key.kind === "X") return "#4D6D86"
            return "#9A7A4A"
        }
        border.width: key.emphasized ? 1.5 : 0
        border.color: "#F8F4EB"

        Text {
            anchors.centerIn: parent
            text: key.kind
            color: "#F8F4EB"
            font.pixelSize: Math.round(10.5 * key.scaleFactor)
            font.weight: Font.DemiBold
            font.family: "MiSans"
        }
    }

    // ---- 手柄肩键：LB / RB ----
    Rectangle {
        visible: key.isShoulder
        anchors.centerIn: parent
        width: Math.round(26 * key.scaleFactor)
        height: Math.round(19 * key.scaleFactor)
        radius: Math.round(5 * key.scaleFactor)
        color: "transparent"
        border.width: key.lineWidth
        border.color: key.ink

        Text {
            anchors.centerIn: parent
            text: key.kind
            color: key.ink
            font.pixelSize: Math.round(8.5 * key.scaleFactor)
            font.weight: Font.DemiBold
            font.family: "MiSans"
        }
    }

    // ---- 通用胶囊按键：GUIDE / VIEW / LT/RT / PADDLE / APPSELECT / MUTE / ↑/↓ ----
    Rectangle {
        visible: key.isPillKey
        anchors.centerIn: parent
        width: Math.max(Math.round(26 * key.scaleFactor), pillKeyLabel.implicitWidth + Math.round(10 * key.scaleFactor))
        height: Math.round(19 * key.scaleFactor)
        radius: Math.round(5 * key.scaleFactor)
        color: Qt.rgba(key.ink.r, key.ink.g, key.ink.b, 0.08)
        border.width: Math.max(1.2, key.lineWidth * 0.85)
        border.color: key.ink

        Text {
            id: pillKeyLabel
            anchors.centerIn: parent
            text: {
                if (key.kind === "GUIDE") return "Guide"
                if (key.kind === "VIEW") return "View"
                if (key.kind === "APPSELECT") return "任务"
                if (key.kind === "UP/DOWN") return "↑/↓"
                return key.kind
            }
            color: key.ink
            font.pixelSize: Math.round(8.5 * key.scaleFactor)
            font.weight: Font.DemiBold
            font.family: "MiSans"
        }
    }

    // ---- 手柄摇杆：LS / RS ----
    Rectangle {
        visible: key.isStick
        anchors.centerIn: parent
        width: Math.round(21 * key.scaleFactor)
        height: width
        radius: width / 2
        color: "transparent"
        border.width: key.lineWidth
        border.color: key.ink

        Rectangle {
            anchors.centerIn: parent
            width: Math.round(15 * key.scaleFactor)
            height: width
            radius: width / 2
            color: Qt.rgba(key.ink.r, key.ink.g, key.ink.b, 0.14)
        }

        Text {
            anchors.centerIn: parent
            text: (key.kind === "LS" || key.kind === "L3") ? key.kind.replace("LS", "L") : key.kind.replace("RS", "R")
            color: key.ink
            font.pixelSize: Math.round((key.kind.length > 2 || key.kind === "L3" || key.kind === "R3") ? 7.5 * key.scaleFactor : 8.5 * key.scaleFactor)
            font.weight: Font.DemiBold
            font.family: "MiSans"
        }
    }

    // ---- 遥控器确认：圆形 OK ----
    Rectangle {
        visible: key.kind === "OK"
        anchors.centerIn: parent
        width: Math.round(21 * key.scaleFactor)
        height: width
        radius: width / 2
        color: "transparent"
        border.width: key.lineWidth
        border.color: key.ink

        Text {
            anchors.centerIn: parent
            text: "OK"
            color: key.ink
            font.pixelSize: Math.round(7.5 * key.scaleFactor)
            font.weight: Font.DemiBold
            font.family: "MiSans"
        }
    }

    // ---- 遥控器方向键：极简十字 ----
    Item {
        visible: key.kind === "DPAD"
        anchors.centerIn: parent
        width: Math.round(19 * key.scaleFactor)
        height: width

        Rectangle {
            anchors.centerIn: parent
            width: Math.round(17 * key.scaleFactor)
            height: Math.round(5.5 * key.scaleFactor)
            radius: Math.round(2 * key.scaleFactor)
            color: "transparent"
            border.width: Math.max(1.2, key.lineWidth * 0.8)
            border.color: key.ink
        }
        Rectangle {
            anchors.centerIn: parent
            width: Math.round(5.5 * key.scaleFactor)
            height: Math.round(17 * key.scaleFactor)
            radius: Math.round(2 * key.scaleFactor)
            color: "transparent"
            border.width: Math.max(1.2, key.lineWidth * 0.8)
            border.color: key.ink
        }
        Rectangle {
            anchors.centerIn: parent
            width: Math.round(3.5 * key.scaleFactor)
            height: width
            radius: width / 2
            color: key.ink
        }
    }

    // ---- 左右切换箭头（←/→） ----
    Shape {
        visible: key.isLeftRight
        anchors.centerIn: parent
        width: Math.round(24 * key.scaleFactor)
        height: Math.round(16 * key.scaleFactor)
        antialiasing: true

        ShapePath {
            strokeColor: key.ink
            strokeWidth: key.lineWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: Math.round(8.5 * key.scaleFactor)
            startY: Math.round(8 * key.scaleFactor)
            PathLine { x: Math.round(2.5 * key.scaleFactor); y: Math.round(8 * key.scaleFactor) }
            PathLine { x: Math.round(5.5 * key.scaleFactor); y: Math.round(4.5 * key.scaleFactor) }
            PathMove { x: Math.round(2.5 * key.scaleFactor); y: Math.round(8 * key.scaleFactor) }
            PathLine { x: Math.round(5.5 * key.scaleFactor); y: Math.round(11.5 * key.scaleFactor) }
            PathMove { x: Math.round(15.5 * key.scaleFactor); y: Math.round(8 * key.scaleFactor) }
            PathLine { x: Math.round(21.5 * key.scaleFactor); y: Math.round(8 * key.scaleFactor) }
            PathLine { x: Math.round(18.5 * key.scaleFactor); y: Math.round(4.5 * key.scaleFactor) }
            PathMove { x: Math.round(21.5 * key.scaleFactor); y: Math.round(8 * key.scaleFactor) }
            PathLine { x: Math.round(18.5 * key.scaleFactor); y: Math.round(11.5 * key.scaleFactor) }
        }
    }

    // ---- 单向箭头 ----
    Shape {
        visible: key.isArrow
        anchors.centerIn: parent
        width: Math.round(17 * key.scaleFactor)
        height: width
        antialiasing: true
        layer.enabled: false

        ShapePath {
            strokeColor: key.ink
            strokeWidth: key.lineWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: 0
            startY: 0
            PathPolyline {
                path: {
                    var s = Math.round(17 * key.scaleFactor)
                    var c = s / 2
                    var e = Math.round(s * 0.18)
                    if (key.kind === "UP")
                        return [Qt.point(c, e), Qt.point(e, s - e * 1.6),
                                Qt.point(s - e, s - e * 1.6)]
                    if (key.kind === "DOWN")
                        return [Qt.point(c, s - e), Qt.point(e, e * 1.6),
                                Qt.point(s - e, e * 1.6)]
                    if (key.kind === "LEFT")
                        return [Qt.point(e, c), Qt.point(s - e * 1.6, e),
                                Qt.point(s - e * 1.6, s - e)]
                    return [Qt.point(s - e, c), Qt.point(e * 1.6, e),
                            Qt.point(e * 1.6, s - e)]
                }
            }
        }
    }

    // ---- 返回 ----
    Shape {
        visible: key.kind === "BACK"
        anchors.centerIn: parent
        width: Math.round(18 * key.scaleFactor)
        height: width
        antialiasing: true

        ShapePath {
            strokeColor: key.ink
            strokeWidth: key.lineWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: Math.round(15 * key.scaleFactor)
            startY: Math.round(9 * key.scaleFactor)
            PathLine { x: Math.round(3 * key.scaleFactor); y: Math.round(9 * key.scaleFactor) }
            PathLine { x: Math.round(8 * key.scaleFactor); y: Math.round(4 * key.scaleFactor) }
            PathMove { x: Math.round(3 * key.scaleFactor); y: Math.round(9 * key.scaleFactor) }
            PathLine { x: Math.round(8 * key.scaleFactor); y: Math.round(14 * key.scaleFactor) }
        }
    }

    // ---- 菜单 ----
    Shape {
        visible: key.kind === "MENU"
        anchors.centerIn: parent
        width: Math.round(17 * key.scaleFactor)
        height: width
        antialiasing: true

        ShapePath {
            strokeColor: key.ink
            strokeWidth: key.lineWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: Math.round(2 * key.scaleFactor)
            startY: Math.round(5 * key.scaleFactor)
            PathLine { x: Math.round(15 * key.scaleFactor); y: Math.round(5 * key.scaleFactor) }
            PathMove { x: Math.round(2 * key.scaleFactor); y: Math.round(9 * key.scaleFactor) }
            PathLine { x: Math.round(15 * key.scaleFactor); y: Math.round(9 * key.scaleFactor) }
            PathMove { x: Math.round(2 * key.scaleFactor); y: Math.round(13 * key.scaleFactor) }
            PathLine { x: Math.round(15 * key.scaleFactor); y: Math.round(13 * key.scaleFactor) }
        }
    }

    // ---- 主页 ----
    Shape {
        visible: key.kind === "HOME"
        anchors.centerIn: parent
        width: Math.round(17 * key.scaleFactor)
        height: width
        antialiasing: true

        ShapePath {
            strokeColor: key.ink
            strokeWidth: key.lineWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: Math.round(2 * key.scaleFactor)
            startY: Math.round(8 * key.scaleFactor)
            PathLine { x: Math.round(8.5 * key.scaleFactor); y: Math.round(2 * key.scaleFactor) }
            PathLine { x: Math.round(15 * key.scaleFactor); y: Math.round(8 * key.scaleFactor) }
            PathMove { x: Math.round(4 * key.scaleFactor); y: Math.round(7 * key.scaleFactor) }
            PathLine { x: Math.round(4 * key.scaleFactor); y: Math.round(15 * key.scaleFactor) }
            PathLine { x: Math.round(13 * key.scaleFactor); y: Math.round(15 * key.scaleFactor) }
            PathLine { x: Math.round(13 * key.scaleFactor); y: Math.round(7 * key.scaleFactor) }
        }
    }

    // ---- 播放 / 暂停 ----
    Shape {
        visible: key.kind === "PLAYPAUSE"
        anchors.centerIn: parent
        width: Math.round(18 * key.scaleFactor)
        height: width
        antialiasing: true

        ShapePath {
            strokeColor: key.ink
            strokeWidth: key.lineWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: Math.round(2.5 * key.scaleFactor)
            startY: Math.round(4 * key.scaleFactor)
            PathLine { x: Math.round(9 * key.scaleFactor); y: Math.round(9 * key.scaleFactor) }
            PathLine { x: Math.round(2.5 * key.scaleFactor); y: Math.round(14 * key.scaleFactor) }
            PathLine { x: Math.round(2.5 * key.scaleFactor); y: Math.round(4 * key.scaleFactor) }
            PathMove { x: Math.round(12 * key.scaleFactor); y: Math.round(4.5 * key.scaleFactor) }
            PathLine { x: Math.round(12 * key.scaleFactor); y: Math.round(13.5 * key.scaleFactor) }
            PathMove { x: Math.round(15.5 * key.scaleFactor); y: Math.round(4.5 * key.scaleFactor) }
            PathLine { x: Math.round(15.5 * key.scaleFactor); y: Math.round(13.5 * key.scaleFactor) }
        }
    }

    // ---- 音量 ----
    Shape {
        visible: key.kind === "VOL"
        anchors.centerIn: parent
        width: Math.round(18 * key.scaleFactor)
        height: width
        antialiasing: true

        ShapePath {
            strokeColor: key.ink
            strokeWidth: key.lineWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: Math.round(3 * key.scaleFactor)
            startY: Math.round(7 * key.scaleFactor)
            PathLine { x: Math.round(6.5 * key.scaleFactor); y: Math.round(7 * key.scaleFactor) }
            PathLine { x: Math.round(10.5 * key.scaleFactor); y: Math.round(4 * key.scaleFactor) }
            PathLine { x: Math.round(10.5 * key.scaleFactor); y: Math.round(14 * key.scaleFactor) }
            PathLine { x: Math.round(6.5 * key.scaleFactor); y: Math.round(11 * key.scaleFactor) }
            PathLine { x: Math.round(3 * key.scaleFactor); y: Math.round(11 * key.scaleFactor) }
            PathLine { x: Math.round(3 * key.scaleFactor); y: Math.round(7 * key.scaleFactor) }
            PathMove { x: Math.round(13.5 * key.scaleFactor); y: Math.round(6.5 * key.scaleFactor) }
            PathLine { x: Math.round(13.5 * key.scaleFactor); y: Math.round(11.5 * key.scaleFactor) }
            PathMove { x: Math.round(16 * key.scaleFactor); y: Math.round(4.5 * key.scaleFactor) }
            PathLine { x: Math.round(16 * key.scaleFactor); y: Math.round(13.5 * key.scaleFactor) }
        }
    }
}
