import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 插件卸载确认与反向依赖处理弹窗 (PluginUninstallDialog)
// =============================================================================

FocusScope {
    id: dlg

    required property Theme theme
    property var systemService: null
    property var plugin: ({})

    property bool purgeData: false
    property var affectedPlugins: []
    property bool hasDependents: affectedPlugins.length > 0
    property int focusIndex: 0 // 0: 保留/彻底删除开关, 1: 确认卸载(或一并停用后卸载), 2: 取消

    signal uninstalled(var result)
    signal closed()

    visible: true

    function performUninstall(cascade) {
        if (!systemService || typeof systemService.pluginUninstall !== "function") return
        var res = systemService.pluginUninstall(String(plugin.id || ""), purgeData, cascade === true)
        if (res && res.blocked_by_dependents === true) {
            affectedPlugins = res.affected_plugins || []
            focusIndex = 1
            return
        }
        if (res && res.ok === true) {
            uninstalled(res)
        } else {
            uninstalled(res)
        }
    }

    function stepFocus(delta) {
        focusIndex = (focusIndex + delta + 3) % 3
    }

    function activateCurrent() {
        if (focusIndex === 0) purgeData = !purgeData
        else if (focusIndex === 1) performUninstall(hasDependents)
        else closed()
    }

    function handleGamepadAction(action) {
        if (action === "up" || action === "left") stepFocus(-1)
        else if (action === "down" || action === "right") stepFocus(1)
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
        focusIndex = 2
        // 仅用于只读预检是否被其他已启用插件依赖：通过查看插件列表反向关系或尝试无级联查询
        Qt.callLater(function() { dlg.forceActiveFocus() })
    }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.58)
        MouseArea { anchors.fill: parent; onClicked: {} }
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(Math.round(620 * theme.uiScale), parent.width - Math.round(96 * theme.uiScale))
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
                width: parent.width
                text: "卸载插件「" + String(dlg.plugin.name || dlg.plugin.id || "") + "」？"
                font.pixelSize: Math.round(21 * theme.uiScale)
                font.weight: Font.Bold
                font.family: theme.fontFamily
                color: theme.ink
            }

            Text {
                width: parent.width
                wrapMode: Text.Wrap
                text: dlg.hasDependents
                      ? "以下插件依赖此插件，直接卸载将留下孤立损坏依赖："
                      : "您可以选择仅移除插件程序（保留配置），或彻底清除插件配置与数据"
                font.pixelSize: Math.round(14 * theme.uiScale)
                font.family: theme.fontFamily
                color: theme.inkSecondary
            }

            Rectangle {
                visible: dlg.hasDependents
                width: parent.width
                height: depTxt.implicitHeight + Math.round(16 * theme.uiScale)
                radius: theme.radiusSm
                color: Qt.rgba(theme.warningSoft.r, theme.warningSoft.g, theme.warningSoft.b, 0.14)
                border.width: 1
                border.color: theme.warningSoft

                Text {
                    id: depTxt
                    anchors.fill: parent
                    anchors.margins: Math.round(8 * theme.uiScale)
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.ink
                    text: dlg.affectedPlugins.map(function(a) {
                        var stateLabel = a.enabled === false ? "未启用" : "已启用"
                        return "• " + String(a.name || a.id) + " (v" + String(a.version || "") + ", " + stateLabel + ", 要求 " + String(a.required_range || "*") + ")"
                    }).join("\n")
                }
            }

            Rectangle {
                width: parent.width
                height: Math.round(46 * theme.uiScale)
                radius: theme.radiusMd
                color: dlg.focusIndex === 0 ? theme.focusSurface : theme.paperCard
                border.width: dlg.focusIndex === 0 ? theme.shellFocusBorderWidth : 1
                border.color: dlg.focusIndex === 0 ? theme.focusWarm : theme.hairline

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.leftMargin: Math.round(14 * theme.uiScale)
                    text: dlg.purgeData ? "数据处理：彻底删除插件配置与数据" : "数据处理：保留配置（重装后可恢复）"
                    font.pixelSize: Math.round(14 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: dlg.purgeData ? theme.dangerSoft : theme.ink
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: { dlg.focusIndex = 0; dlg.purgeData = !dlg.purgeData }
                }
            }

            Row {
                anchors.right: parent.right
                spacing: Math.round(10 * theme.uiScale)

                Rectangle {
                    height: Math.round(42 * theme.uiScale)
                    width: Math.round(110 * theme.uiScale)
                    radius: theme.radiusPill
                    color: dlg.focusIndex === 2 ? theme.focusSurface : theme.paperCard
                    border.width: dlg.focusIndex === 2 ? theme.shellFocusBorderWidth : 1
                    border.color: dlg.focusIndex === 2 ? theme.focusWarm : theme.hairline

                    Text {
                        anchors.centerIn: parent
                        text: "取消"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: dlg.closed()
                    }
                }

                Rectangle {
                    height: Math.round(42 * theme.uiScale)
                    width: dlg.hasDependents ? Math.round(230 * theme.uiScale) : Math.round(140 * theme.uiScale)
                    radius: theme.radiusPill
                    color: dlg.focusIndex === 1 ? theme.dangerSoft : Qt.rgba(theme.dangerSoft.r, theme.dangerSoft.g, theme.dangerSoft.b, 0.14)
                    border.width: dlg.focusIndex === 1 ? theme.shellFocusBorderWidth : 1
                    border.color: dlg.focusIndex === 1 ? theme.focusWarm : theme.dangerSoft

                    Text {
                        anchors.centerIn: parent
                        text: dlg.hasDependents ? "一并停用受影响插件后卸载" : "确认卸载"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.weight: Font.Bold
                        font.family: theme.fontFamily
                        color: dlg.focusIndex === 1 ? "#FFFFFF" : theme.dangerSoft
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: { dlg.focusIndex = 1; dlg.performUninstall(dlg.hasDependents) }
                    }
                }
            }
        }
    }
}
