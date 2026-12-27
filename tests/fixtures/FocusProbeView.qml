import QtQuick

// 测试用动态扩展视图：验证 FocusManager 对 Loader 动态页面的注册、默认焦点、
// 上下文捕获与恢复。不属于生产页面。
FocusScope {
    id: probe

    property var theme: null
    property var shellInterface: null
    property var systemService: null
    property var params: ({})
    property int focusIndex: 0
    property int activationCount: 0
    property int backCount: 0

    function focusDefaultFocus() {
        probe.forceActiveFocus()
    }

    function captureFocusContext() {
        return { index: focusIndex }
    }

    function restoreFocusContext(ctx) {
        if (ctx && typeof ctx.index === "number")
            focusIndex = Math.max(0, Math.min(2, ctx.index))
        probe.forceActiveFocus()
    }

    // 手柄不走 QML Keys 链，由 Main.dispatchDynamicGamepad 调用这些可选接口。
    function handleDpadLeft() { focusIndex = Math.max(0, focusIndex - 1) }
    function handleDpadRight() { focusIndex = Math.min(2, focusIndex + 1) }
    function handleButtonA() { activationCount++ }
    function handleBack() { backCount++ }

    Rectangle {
        anchors.fill: parent
        color: "#1b1f27"
    }

    Text {
        anchors.centerIn: parent
        text: "FOCUS PROBE " + probe.focusIndex
        color: "#ffffff"
        font.pixelSize: 32
    }

    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Right) {
            probe.focusIndex = Math.min(2, probe.focusIndex + 1)
            event.accepted = true
        } else if (event.key === Qt.Key_Left) {
            probe.focusIndex = Math.max(0, probe.focusIndex - 1)
            event.accepted = true
        }
    }
}