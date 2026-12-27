import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 插件系统全局设置弹窗 (PluginGlobalSettingsDialog)
// =============================================================================

FocusScope {
    id: dlg

    required property Theme theme
    property var systemService: null
    property var hostStatus: ({})
    property int focusIndex: 0 // 0: 安全模式开关, 1: 禁用全部出错插件, 2: 关闭

    signal updated()
    signal closed()

    visible: true

    function refreshStatus() {
        if (systemService && typeof systemService.pluginHostStatus === "function")
            hostStatus = systemService.pluginHostStatus()
    }

    function formatBytes(bytes) {
        var n = Number(bytes || 0)
        if (n < 1024) return n + " B"
        if (n < 1024 * 1024) return (n / 1024).toFixed(1) + " KB"
        return (n / (1024 * 1024)).toFixed(2) + " MB"
    }

    function toggleSafeMode() {
        if (!systemService || typeof systemService.pluginSetSafeMode !== "function") return
        var next = !(hostStatus.safe_mode === true)
        var res = systemService.pluginSetSafeMode(next)
        if (res && res.ok === true && res.status)
            hostStatus = res.status
        else
            refreshStatus()
        updated()
    }

    function disableAllErrored() {
        if (!systemService || typeof systemService.pluginDisableErrored !== "function") return
        systemService.pluginDisableErrored()
        refreshStatus()
        updated()
    }

    function activateCurrent() {
        if (focusIndex === 0) toggleSafeMode()
        else if (focusIndex === 1) disableAllErrored()
        else closed()
    }

    function handleGamepadAction(action) {
        if (action === "up") focusIndex = (focusIndex + 2) % 3
        else if (action === "down") focusIndex = (focusIndex + 1) % 3
        else if (action === "left" || action === "right") { if (focusIndex === 0) toggleSafeMode() }
        else if (action === "confirm") activateCurrent()
        else if (action === "back") closed()
        return true
    }

    Keys.onUpPressed: handleGamepadAction("up")
    Keys.onDownPressed: handleGamepadAction("down")
    Keys.onLeftPressed: handleGamepadAction("left")
    Keys.onRightPressed: handleGamepadAction("right")
    Keys.onReturnPressed: handleGamepadAction("confirm")
    Keys.onEnterPressed: handleGamepadAction("confirm")
    Keys.onSelectPressed: handleGamepadAction("confirm")

    Component.onCompleted: {
        refreshStatus()
        Qt.callLater(function() { dlg.forceActiveFocus() })
    }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.58)
        MouseArea { anchors.fill: parent; onClicked: {} }
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(Math.round(740 * theme.uiScale), parent.width - Math.round(96 * theme.uiScale))
        height: contentCol.implicitHeight + Math.round(48 * theme.uiScale)
        radius: theme.radiusLg
        color: theme.paperElevated
        border.width: 1
        border.color: theme.hairlineStrong

        Column {
            id: contentCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Math.round(24 * theme.uiScale)
            spacing: Math.round(14 * theme.uiScale)

            Text {
                text: "插件系统全局设置"
                font.pixelSize: Math.round(21 * theme.uiScale)
                font.weight: Font.Bold
                font.family: theme.fontFamily
                color: theme.ink
            }

            Rectangle {
                width: parent.width
                height: infoTxt.implicitHeight + Math.round(18 * theme.uiScale)
                radius: theme.radiusMd
                color: theme.paperCard
                border.width: 1
                border.color: theme.hairline

                Text {
                    id: infoTxt
                    anchors.fill: parent
                    anchors.margins: Math.round(10 * theme.uiScale)
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(13.5 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkSecondary
                    text: "已安装 " + String(dlg.hostStatus.total_installed || 0) + " 个扩展"
                          + "  ·  已启用：" + String(dlg.hostStatus.enabled_count || 0)
                          + "\n空间占用：" + dlg.formatBytes(dlg.hostStatus.disk_usage_bytes)
                          + "  ·  兼容版本：v" + String(dlg.hostStatus.host_api_version || 2)
                          + "\n旧版兼容：" + String(dlg.hostStatus.legacy_count || 0)
                          + "  ·  出错：" + String(dlg.hostStatus.error_count || 0)
                          + "  ·  已停止支持：" + String(dlg.hostStatus.deprecated_count || 0)
                }
            }

            Rectangle {
                width: parent.width
                height: Math.round(54 * theme.uiScale)
                radius: theme.radiusMd
                color: dlg.focusIndex === 0 ? theme.focusSurface : theme.paperCard
                border.width: dlg.focusIndex === 0 ? theme.shellFocusBorderWidth : 1
                border.color: dlg.focusIndex === 0 ? theme.focusWarm : theme.hairline

                Row {
                    anchors.fill: parent
                    anchors.margins: Math.round(14 * theme.uiScale)
                    spacing: Math.round(12 * theme.uiScale)

                    Text {
                        width: parent.width - Math.round(130 * theme.uiScale)
                        text: "安全模式（仅核心壳层启动，挂起全部可选插件）"
                        elide: Text.ElideRight
                        font.pixelSize: Math.round(14.5 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.ink
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        width: Math.round(100 * theme.uiScale)
                        horizontalAlignment: Text.AlignRight
                        text: dlg.hostStatus.safe_mode === true ? "已开启" : "已关闭"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: dlg.hostStatus.safe_mode === true ? theme.warningSoft : theme.successSoft
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: { dlg.focusIndex = 0; dlg.toggleSafeMode() }
                }
            }

            Rectangle {
                width: parent.width
                height: Math.round(50 * theme.uiScale)
                radius: theme.radiusMd
                color: dlg.focusIndex === 1 ? theme.focusSurface : theme.paperCard
                border.width: dlg.focusIndex === 1 ? theme.shellFocusBorderWidth : 1
                border.color: dlg.focusIndex === 1 ? theme.focusWarm : theme.hairline

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.leftMargin: Math.round(14 * theme.uiScale)
                    text: "一键禁用并隔离全部出错/过旧插件"
                    font.pixelSize: Math.round(14.5 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: (Number(dlg.hostStatus.error_count || 0) + Number(dlg.hostStatus.deprecated_count || 0)) > 0
                           ? theme.dangerSoft : theme.inkSecondary
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: { dlg.focusIndex = 1; dlg.disableAllErrored() }
                }
            }

            Row {
                anchors.right: parent.right
                Rectangle {
                    height: Math.round(42 * theme.uiScale)
                    width: Math.round(120 * theme.uiScale)
                    radius: theme.radiusPill
                    color: dlg.focusIndex === 2 ? theme.focusInk : theme.paperCard
                    border.width: dlg.focusIndex === 2 ? theme.shellFocusBorderWidth : 1
                    border.color: dlg.focusIndex === 2 ? theme.focusWarm : theme.hairline

                    Text {
                        anchors.centerIn: parent
                        text: "完成"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: dlg.focusIndex === 2 ? theme.focusInkText : theme.ink
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: dlg.closed()
                    }
                }
            }
        }
    }
}
