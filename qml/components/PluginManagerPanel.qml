import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏插件管理中心 (PluginManagerPanel)
// =============================================================================
// 全生命周期管理（筛选列表、空状态导入引导、只读预检导入、安装进度、反向依赖卸载、
// 单插件动态设置、全局安全模式/兼容信息与异常隔离）；重型弹窗全部按需 Loader 懒加载。
// =============================================================================

FocusScope {
    id: panel

    required property Theme theme
    property var systemService: null
    property var inputService: null
    property bool active: true
    property bool openImportImmediately: false

    property var allPlugins: []
    property var hostStatus: ({})
    property int filterIndex: 0 // 0: 全部, 1: 已启用, 2: 未启用, 3: 异常与兼容
    property string focusZone: "header" // "header" | "filters" | "list" | "actions" | "empty" | "error_detail"
    property int headerIndex: 0 // 0: 导入本地插件, 1: 全局设置, 2: 关闭
    property int pluginIndex: 0
    property int actionIndex: 0
    property string errorDetailTitle: ""
    property string errorDetailBody: ""

    signal closed()
    signal toastRequested(string message)

    visible: active

    readonly property var filterTabs: [
        { id: "all", label: "全部" },
        { id: "enabled", label: "已启用" },
        { id: "disabled", label: "未启用" },
        { id: "attention", label: "异常与兼容" }
    ]

    readonly property var filteredPlugins: {
        var f = filterTabs[filterIndex] ? filterTabs[filterIndex].id : "all"
        var out = []
        for (var i = 0; i < allPlugins.length; ++i) {
            var p = allPlugins[i]
            if (!p) continue
            var lc = String(p.lifecycle || "")
            if (f === "enabled" && p.enabled !== true) continue
            if (f === "disabled" && p.enabled === true) continue
            if (f === "attention" && lc !== "legacy_api" && lc !== "error"
                    && lc !== "deprecated_api_unsupported" && lc !== "pending_restart")
                continue
            out.push(p)
        }
        return out
    }

    readonly property var selectedPlugin: (pluginIndex >= 0 && pluginIndex < filteredPlugins.length)
        ? filteredPlugins[pluginIndex] : null

    readonly property var currentActions: {
        var p = selectedPlugin
        if (!p) return []
        var list = []
        var lc = String(p.lifecycle || "")
        if (lc !== "deprecated_api_unsupported") {
            list.push({ id: "toggle", label: p.enabled === true ? "停用" : "启用" })
        }
        if (p.has_settings_schema === true) {
            list.push({ id: "settings", label: "设置" })
        }
        if (p.last_error || p.manifest_error) {
            list.push({ id: "error_detail", label: "错误详情" })
        }
        if (p.enabled === true && !p.quarantined) {
            list.push({ id: "quarantine", label: "隔离" })
        }
        list.push({ id: "uninstall", label: "卸载" })
        return list
    }

    readonly property bool subModalActive: importLoader.active || preflightLoader.active
        || uninstallLoader.active || settingsLoader.active || globalLoader.active
        || focusZone === "error_detail"

    function refreshAll(preferredIndex) {
        if (systemService && typeof systemService.installedPlugins === "function")
            allPlugins = systemService.installedPlugins() || []
        else
            allPlugins = []
        if (systemService && typeof systemService.pluginHostStatus === "function")
            hostStatus = systemService.pluginHostStatus() || ({})
        if (typeof preferredIndex === "number")
            pluginIndex = preferredIndex
        if (filteredPlugins.length === 0) {
            pluginIndex = 0
            if (focusZone === "list" || focusZone === "actions")
                focusZone = "empty"
        } else {
            pluginIndex = Math.max(0, Math.min(pluginIndex, filteredPlugins.length - 1))
            if (focusZone === "empty")
                focusZone = "list"
        }
        if (actionIndex >= currentActions.length)
            actionIndex = Math.max(0, currentActions.length - 1)
    }

    function statusLabel(p) {
        if (!p) return ""
        var lc = String(p.lifecycle || "")
        if (lc === "legacy_api") return "旧版接口 · 暂不支持新特性"
        if (lc === "deprecated_api_unsupported") return "接口已停止支持"
        if (lc === "pending_restart") return "待重启生效"
        if (lc === "error") return p.quarantined ? "已隔离出错" : "异常"
        if (lc === "enabled") return hostStatus.safe_mode === true ? "安全模式挂起" : "已启用"
        return "已安装未启用"
    }

    function statusColor(p) {
        if (!p) return theme.inkMuted
        var lc = String(p.lifecycle || "")
        if (lc === "enabled") return hostStatus.safe_mode === true ? theme.warningSoft : theme.successSoft
        if (lc === "legacy_api" || lc === "pending_restart") return theme.warningSoft
        if (lc === "error" || lc === "deprecated_api_unsupported") return theme.dangerSoft
        return theme.inkMuted
    }

    function openImportFlow() {
        importLoader.restoreZone = focusZone
        importLoader.active = true
    }

    function openGlobalSettings() {
        globalLoader.restoreZone = focusZone
        globalLoader.active = true
    }

    function openPreflightFor(sourcePath) {
        if (!systemService || typeof systemService.pluginPreflight !== "function") return
        var rep = systemService.pluginPreflight(sourcePath)
        if (!rep || (!rep.manifest && rep.ok === false)) {
            errorDetailTitle = "插件包预检失败"
            errorDetailBody = String((rep && rep.message) || "无法解析所选插件包")
            focusZone = "error_detail"
            return
        }
        preflightLoader.sourcePath = sourcePath
        preflightLoader.reportData = rep
        preflightLoader.restoreZone = focusZone
        preflightLoader.active = true
    }

    function triggerPluginAction(actId) {
        var p = selectedPlugin
        if (!p || !systemService) return
        if (actId === "toggle") {
            var next = !(p.enabled === true)
            var res = systemService.pluginSetEnabled(String(p.id), next, false)
            if (res && res.ok === true) {
                toastRequested(next ? ("已启用插件：" + p.name) : ("已停用插件：" + p.name))
                refreshAll(pluginIndex)
            } else {
                errorDetailTitle = (next ? "启用失败 · " : "停用失败 · ") + String(p.name || p.id)
                errorDetailBody = String((res && res.message) || "操作被拒绝")
                focusZone = "error_detail"
            }
        } else if (actId === "settings") {
            settingsLoader.pluginId = String(p.id)
            settingsLoader.pluginName = String(p.name || p.id)
            settingsLoader.restoreZone = focusZone
            settingsLoader.active = true
        } else if (actId === "quarantine") {
            var q = systemService.pluginQuarantine(String(p.id))
            if (q && q.ok === true) {
                toastRequested("已隔离并禁用插件：" + p.name)
                refreshAll(pluginIndex)
            }
        } else if (actId === "error_detail") {
            errorDetailTitle = "插件错误详情 · " + String(p.name || p.id)
            var parts = []
            if (p.manifest_error) parts.push("清单/结构错误：" + String(p.manifest_error))
            if (p.last_error) parts.push("运行错误 [" + String(p.last_error.code) + "]：" + String(p.last_error.message))
            if (p.compatibility && p.compatibility.reason) parts.push("兼容性说明：" + String(p.compatibility.reason))
            errorDetailBody = parts.join("\n\n") || "无详细错误记录"
            focusZone = "error_detail"
        } else if (actId === "uninstall") {
            uninstallLoader.pluginData = p
            uninstallLoader.restoreIndex = pluginIndex
            uninstallLoader.active = true
        }
    }

    function restoreFocusTo(zone) {
        if (filteredPlugins.length === 0 && (zone === "list" || zone === "actions"))
            focusZone = "empty"
        else if (zone && zone !== "error_detail")
            focusZone = zone
        else
            focusZone = filteredPlugins.length > 0 ? "list" : "empty"
        Qt.callLater(function() { panel.forceActiveFocus() })
    }

    function handleGamepadAction(action) {
        if (!active) return false
        if (importLoader.active && importLoader.item)
            return importLoader.item.handleGamepadAction(action)
        if (preflightLoader.active && preflightLoader.item)
            return preflightLoader.item.handleGamepadAction(action)
        if (uninstallLoader.active && uninstallLoader.item)
            return uninstallLoader.item.handleGamepadAction(action)
        if (settingsLoader.active && settingsLoader.item)
            return settingsLoader.item.handleGamepadAction(action)
        if (globalLoader.active && globalLoader.item)
            return globalLoader.item.handleGamepadAction(action)
        if (focusZone === "error_detail") {
            if (action === "back" || action === "confirm") {
                focusZone = filteredPlugins.length > 0 ? "actions" : "empty"
            }
            return true
        }

        if (action === "back") {
            if (focusZone === "actions") { focusZone = "list"; return true }
            active = false
            closed()
            return true
        }
        if (action === "up") {
            if (focusZone === "actions" || focusZone === "list") {
                if (pluginIndex > 0) {
                    pluginIndex--
                    actionIndex = 0
                    pluginListView.positionViewAtIndex(pluginIndex, ListView.Contain)
                } else {
                    focusZone = "filters"
                }
            } else if (focusZone === "empty" || focusZone === "filters") {
                focusZone = "header"
            }
            return true
        }
        if (action === "down") {
            if (focusZone === "header") {
                focusZone = "filters"
            } else if (focusZone === "filters") {
                focusZone = filteredPlugins.length > 0 ? "list" : "empty"
            } else if (focusZone === "list" || focusZone === "actions") {
                if (pluginIndex < filteredPlugins.length - 1) {
                    pluginIndex++
                    actionIndex = 0
                    pluginListView.positionViewAtIndex(pluginIndex, ListView.Contain)
                }
            }
            return true
        }
        if (action === "left") {
            if (focusZone === "header") headerIndex = (headerIndex + 2) % 3
            else if (focusZone === "filters") {
                filterIndex = (filterIndex + filterTabs.length - 1) % filterTabs.length
                refreshAll(0)
            } else if (focusZone === "actions") {
                if (actionIndex > 0) actionIndex--
                else focusZone = "list"
            }
            return true
        }
        if (action === "right") {
            if (focusZone === "header") headerIndex = (headerIndex + 1) % 3
            else if (focusZone === "filters") {
                filterIndex = (filterIndex + 1) % filterTabs.length
                refreshAll(0)
            } else if (focusZone === "list" && currentActions.length > 0) {
                focusZone = "actions"
                actionIndex = 0
            } else if (focusZone === "actions" && currentActions.length > 0) {
                actionIndex = (actionIndex + 1) % currentActions.length
            }
            return true
        }
        if (action === "confirm") {
            if (focusZone === "header") {
                if (headerIndex === 0) openImportFlow()
                else if (headerIndex === 1) openGlobalSettings()
                else { active = false; closed() }
            } else if (focusZone === "filters") {
                focusZone = filteredPlugins.length > 0 ? "list" : "empty"
            } else if (focusZone === "empty") {
                openImportFlow()
            } else if (focusZone === "list" && currentActions.length > 0) {
                focusZone = "actions"
                actionIndex = 0
            } else if (focusZone === "actions" && actionIndex >= 0 && actionIndex < currentActions.length) {
                triggerPluginAction(currentActions[actionIndex].id)
            }
            return true
        }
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
        refreshAll(0)
        focusZone = filteredPlugins.length > 0 ? "list" : "empty"
        Qt.callLater(function() {
            panel.forceActiveFocus()
            if (openImportImmediately)
                openImportFlow()
        })
    }

    Rectangle {
        anchors.fill: parent
        color: theme.paper

        Column {
            anchors.fill: parent
            anchors.leftMargin: theme.safeMarginH
            anchors.rightMargin: theme.safeMarginH
            anchors.topMargin: theme.safeMarginV
            anchors.bottomMargin: theme.safeMarginV + theme.bottomBarHeight
            spacing: Math.round(14 * theme.uiScale)

            // 顶栏
            Row {
                width: parent.width
                height: Math.round(54 * theme.uiScale)
                spacing: Math.round(12 * theme.uiScale)

                Column {
                    width: parent.width - Math.round(450 * theme.uiScale)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Math.round(2 * theme.uiScale)

                    Row {
                        spacing: Math.round(10 * theme.uiScale)
                        Text {
                            text: "插件管理中心"
                            font.pixelSize: Math.round(26 * theme.uiScale)
                            font.weight: Font.Bold
                            font.family: theme.fontFamily
                            color: theme.ink
                        }

                        Rectangle {
                            visible: panel.hostStatus.safe_mode === true
                            height: Math.round(26 * theme.uiScale)
                            width: smTxt.implicitWidth + Math.round(16 * theme.uiScale)
                            radius: theme.radiusPill
                            color: Qt.rgba(theme.warningSoft.r, theme.warningSoft.g, theme.warningSoft.b, 0.16)
                            border.width: 1
                            border.color: theme.warningSoft
                            anchors.verticalCenter: parent.verticalCenter
                            Text {
                                id: smTxt
                                anchors.centerIn: parent
                                text: "安全模式"
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.weight: Font.DemiBold
                                font.family: theme.fontFamily
                                color: theme.warningSoft
                            }
                        }
                    }

                    Text {
                        text: "已安装 " + String(panel.allPlugins.length) + " 个插件"
                        font.pixelSize: Math.round(13 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                }

                Row {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Math.round(10 * theme.uiScale)

                    Repeater {
                        model: [
                            { label: "导入本地插件", idx: 0 },
                            { label: "全局设置", idx: 1 },
                            { label: "返回", idx: 2 }
                        ]
                        delegate: Rectangle {
                            height: Math.round(42 * theme.uiScale)
                            width: hLbl.implicitWidth + Math.round(28 * theme.uiScale)
                            radius: theme.radiusPill
                            readonly property bool focusedBtn: panel.focusZone === "header" && panel.headerIndex === modelData.idx
                            color: focusedBtn ? theme.focusInk : theme.paperCard
                            border.width: focusedBtn ? theme.shellFocusBorderWidth : 1
                            border.color: focusedBtn ? theme.focusWarm : theme.hairline

                            Text {
                                id: hLbl
                                anchors.centerIn: parent
                                text: modelData.label
                                font.pixelSize: Math.round(14 * theme.uiScale)
                                font.weight: focusedBtn ? Font.DemiBold : Font.Normal
                                font.family: theme.fontFamily
                                color: focusedBtn ? theme.focusInkText : theme.ink
                            }

                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    panel.focusZone = "header"
                                    panel.headerIndex = modelData.idx
                                    panel.handleGamepadAction("confirm")
                                }
                            }
                        }
                    }
                }
            }

            // 筛选栏
            Row {
                width: parent.width
                spacing: Math.round(8 * theme.uiScale)

                Repeater {
                    model: panel.filterTabs
                    delegate: Rectangle {
                        height: Math.round(36 * theme.uiScale)
                        width: fLbl.implicitWidth + Math.round(26 * theme.uiScale)
                        radius: theme.radiusPill
                        readonly property bool selected: panel.filterIndex === index
                        readonly property bool focusedChip: panel.focusZone === "filters" && selected
                        color: focusedChip ? theme.focusSurface : (selected ? theme.paperElevated : theme.paperCard)
                        border.width: focusedChip ? theme.shellFocusBorderWidth : 1
                        border.color: focusedChip ? theme.focusWarm : (selected ? theme.accentWarm : theme.hairline)

                        Text {
                            id: fLbl
                            anchors.centerIn: parent
                            text: modelData.label
                            font.pixelSize: Math.round(13.5 * theme.uiScale)
                            font.weight: selected ? Font.DemiBold : Font.Normal
                            font.family: theme.fontFamily
                            color: selected ? theme.ink : theme.inkSecondary
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                panel.filterIndex = index
                                panel.refreshAll(0)
                                panel.focusZone = panel.filteredPlugins.length > 0 ? "list" : "empty"
                            }
                        }
                    }
                }
            }

            // 主列表与空状态
            Item {
                width: parent.width
                height: parent.height - Math.round(130 * theme.uiScale)

                ListView {
                    id: pluginListView
                    anchors.fill: parent
                    clip: true
                    spacing: Math.round(10 * theme.uiScale)
                    visible: panel.filteredPlugins.length > 0
                    model: panel.filteredPlugins

                    delegate: Rectangle {
                        width: pluginListView.width
                        height: Math.round(92 * theme.uiScale)
                        radius: theme.radiusMd
                        readonly property bool isSelected: panel.pluginIndex === index
                        readonly property bool rowFocused: isSelected && (panel.focusZone === "list" || panel.focusZone === "actions")
                        color: rowFocused ? theme.focusSurface : theme.paperCard
                        border.width: rowFocused ? theme.shellFocusBorderWidth : 1
                        border.color: rowFocused ? theme.focusWarm : theme.hairline

                        Row {
                            anchors.fill: parent
                            anchors.margins: Math.round(16 * theme.uiScale)
                            spacing: Math.round(14 * theme.uiScale)

                            Rectangle {
                                width: Math.round(46 * theme.uiScale)
                                height: Math.round(46 * theme.uiScale)
                                radius: theme.radiusMd
                                color: theme.paperSunken
                                anchors.verticalCenter: parent.verticalCenter

                                LineGlyph {
                                    anchors.centerIn: parent
                                    width: Math.round(22 * theme.uiScale)
                                    height: Math.round(22 * theme.uiScale)
                                    kind: modelData.icon ? String(modelData.icon) : "apps"
                                    stroke: panel.statusColor(modelData)
                                }
                            }

                            Column {
                                width: parent.width - Math.round(430 * theme.uiScale)
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Math.round(4 * theme.uiScale)

                                Row {
                                    width: parent.width
                                    spacing: Math.round(8 * theme.uiScale)

                                    Text {
                                        text: String(modelData.name || modelData.id)
                                              + (modelData.version ? (" · v" + String(modelData.version)) : "")
                                        font.pixelSize: Math.round(16 * theme.uiScale)
                                        font.weight: Font.DemiBold
                                        font.family: theme.fontFamily
                                        color: theme.ink
                                    }

                                    Rectangle {
                                        height: Math.round(22 * theme.uiScale)
                                        width: badgeTxt.implicitWidth + Math.round(14 * theme.uiScale)
                                        radius: theme.radiusPill
                                        color: Qt.rgba(panel.statusColor(modelData).r,
                                                       panel.statusColor(modelData).g,
                                                       panel.statusColor(modelData).b, 0.14)
                                        border.width: 1
                                        border.color: panel.statusColor(modelData)
                                        anchors.verticalCenter: parent.verticalCenter

                                        Text {
                                            id: badgeTxt
                                            anchors.centerIn: parent
                                            text: panel.statusLabel(modelData)
                                            font.pixelSize: Math.round(12 * theme.uiScale)
                                            font.weight: Font.Medium
                                            font.family: theme.fontFamily
                                            color: panel.statusColor(modelData)
                                        }
                                    }
                                }

                                Text {
                                    width: parent.width
                                    elide: Text.ElideRight
                                    font.pixelSize: Math.round(13 * theme.uiScale)
                                    font.family: theme.fontFamily
                                    color: (modelData.last_error || modelData.manifest_error)
                                           ? theme.dangerSoft : theme.inkSecondary
                                    text: {
                                        if (modelData.manifest_error)
                                            return "异常：" + String(modelData.manifest_error)
                                        if (modelData.last_error)
                                            return "最近错误：" + String(modelData.last_error.message)
                                        return String(modelData.description || "")
                                               + (modelData.origin ? (" · 来源：" + String(modelData.origin)) : "")
                                    }
                                }
                            }

                            // 行内操作按钮
                            Row {
                                visible: isSelected
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Math.round(8 * theme.uiScale)

                                Repeater {
                                    model: isSelected ? panel.currentActions : []
                                    delegate: Rectangle {
                                        height: Math.round(36 * theme.uiScale)
                                        width: actTxt.implicitWidth + Math.round(22 * theme.uiScale)
                                        radius: theme.radiusPill
                                        readonly property bool actFocused: panel.focusZone === "actions" && panel.actionIndex === index
                                        color: actFocused ? theme.focusInk : theme.paperElevated
                                        border.width: actFocused ? theme.shellFocusBorderWidth : 1
                                        border.color: actFocused ? theme.focusWarm : theme.hairlineStrong

                                        Text {
                                            id: actTxt
                                            anchors.centerIn: parent
                                            text: String(modelData.label || "")
                                            font.pixelSize: Math.round(13 * theme.uiScale)
                                            font.weight: actFocused ? Font.DemiBold : Font.Normal
                                            font.family: theme.fontFamily
                                            color: actFocused ? theme.focusInkText : theme.ink
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: {
                                                panel.focusZone = "actions"
                                                panel.actionIndex = index
                                                panel.triggerPluginAction(modelData.id)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        MouseArea {
                            z: -1
                            anchors.fill: parent
                            onClicked: {
                                panel.pluginIndex = index
                                panel.focusZone = "list"
                                panel.actionIndex = 0
                            }
                        }
                    }
                }

                // 空状态（支持方向键聚焦并确认导入）
                Rectangle {
                    visible: panel.filteredPlugins.length === 0
                    anchors.fill: parent
                    radius: theme.radiusLg
                    color: theme.paperCard
                    border.width: 1
                    border.color: theme.hairline

                    Column {
                        anchors.centerIn: parent
                        spacing: Math.round(14 * theme.uiScale)
                        width: Math.min(Math.round(580 * theme.uiScale), parent.width - Math.round(64 * theme.uiScale))

                        LineGlyph {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: Math.round(36 * theme.uiScale)
                            height: Math.round(36 * theme.uiScale)
                            kind: "package"
                            stroke: theme.accentWarm
                        }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: panel.allPlugins.length === 0
                                  ? "尚未安装任何可选插件"
                                  : "当前筛选条件下没有匹配的插件"
                            font.pixelSize: Math.round(19 * theme.uiScale)
                            font.weight: Font.Bold
                            font.family: theme.fontFamily
                            color: theme.ink
                        }

                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            text: "在线媒体源与额外存储提供方均以按需扩展方式运行，默认不安装、不占用核心系统。可通过本地 .aethplug 插件包或清单目录导入。"
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkSecondary
                        }

                        Rectangle {
                            id: emptyImportButton
                            anchors.horizontalCenter: parent.horizontalCenter
                            height: Math.round(46 * theme.uiScale)
                            width: Math.round(200 * theme.uiScale)
                            radius: theme.radiusPill
                            readonly property bool emptyFocused: panel.focusZone === "empty"
                            color: emptyFocused ? theme.focusInk : theme.paperElevated
                            border.width: emptyFocused ? theme.shellFocusBorderWidth : 1
                            border.color: emptyFocused ? theme.focusWarm : theme.hairlineStrong
                            scale: emptyFocused ? 1.03 : 1.0

                            Text {
                                anchors.centerIn: parent
                                text: "导入本地插件"
                                font.pixelSize: Math.round(15 * theme.uiScale)
                                font.weight: Font.DemiBold
                                font.family: theme.fontFamily
                                color: emptyImportButton.emptyFocused ? theme.focusInkText : theme.ink
                            }

                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    panel.focusZone = "empty"
                                    panel.openImportFlow()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // 错误详情弹窗
    Rectangle {
        visible: panel.focusZone === "error_detail"
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.58)

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(Math.round(720 * theme.uiScale), parent.width - Math.round(96 * theme.uiScale))
            height: errDetailCol.implicitHeight + Math.round(48 * theme.uiScale)
            radius: theme.radiusLg
            color: theme.paperElevated
            border.width: 1
            border.color: theme.dangerSoft

            Column {
                id: errDetailCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Math.round(24 * theme.uiScale)
                spacing: Math.round(14 * theme.uiScale)

                Text {
                    width: parent.width
                    text: panel.errorDetailTitle
                    font.pixelSize: Math.round(20 * theme.uiScale)
                    font.weight: Font.Bold
                    font.family: theme.fontFamily
                    color: theme.dangerSoft
                }

                Text {
                    width: parent.width
                    wrapMode: Text.Wrap
                    text: panel.errorDetailBody
                    font.pixelSize: Math.round(14 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.ink
                }

                Rectangle {
                    anchors.right: parent.right
                    height: Math.round(40 * theme.uiScale)
                    width: Math.round(120 * theme.uiScale)
                    radius: theme.radiusPill
                    color: theme.focusInk
                    border.width: theme.shellFocusBorderWidth
                    border.color: theme.focusWarm

                    Text {
                        anchors.centerIn: parent
                        text: "关闭"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.focusInkText
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: panel.restoreFocusTo("actions")
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 以下全部重型子流程使用 Loader 按需懒加载，关闭即释放
    // -------------------------------------------------------------------------
    Loader {
        id: importLoader
        anchors.fill: parent
        active: false
        visible: active && !preflightLoader.active
        enabled: active && !preflightLoader.active
        property string restoreZone: "list"

        sourceComponent: PluginImportPicker {
            theme: panel.theme
            systemService: panel.systemService
            mode: "package"
            onSelected: function(path) {
                // 保持选择器存活，预检取消时可原样回到原目录与原焦点
                panel.openPreflightFor(path)
            }
            onCancelled: {
                importLoader.active = false
                panel.restoreFocusTo(importLoader.restoreZone)
            }
        }
    }

    Loader {
        id: preflightLoader
        anchors.fill: parent
        active: false
        property string sourcePath: ""
        property var reportData: null
        property string restoreZone: "list"

        sourceComponent: PluginPreflightDialog {
            theme: panel.theme
            systemService: panel.systemService
            sourcePath: preflightLoader.sourcePath
            report: preflightLoader.reportData
            onInstalled: function(result) {
                preflightLoader.active = false
                importLoader.active = false
                panel.toastRequested("已安装插件：" + String((result && result.name) || ""))
                panel.refreshAll(0)
                panel.restoreFocusTo("list")
            }
            onClosed: {
                preflightLoader.active = false
                if (importLoader.active && importLoader.item) {
                    Qt.callLater(function() {
                        if (importLoader.item) importLoader.item.forceActiveFocus()
                    })
                } else {
                    panel.restoreFocusTo(preflightLoader.restoreZone)
                }
            }
        }
    }

    Loader {
        id: uninstallLoader
        anchors.fill: parent
        active: false
        property var pluginData: ({})
        property int restoreIndex: 0

        sourceComponent: PluginUninstallDialog {
            theme: panel.theme
            systemService: panel.systemService
            plugin: uninstallLoader.pluginData
            onUninstalled: function(res) {
                uninstallLoader.active = false
                if (res && res.ok === true) {
                    panel.toastRequested(String(res.message || "已卸载插件"))
                    var nextIdx = Math.max(0, Math.min(uninstallLoader.restoreIndex, panel.filteredPlugins.length - 2))
                    panel.refreshAll(nextIdx)
                    panel.restoreFocusTo(panel.filteredPlugins.length > 0 ? "list" : "empty")
                } else {
                    panel.errorDetailTitle = "卸载失败"
                    panel.errorDetailBody = String((res && res.message) || "未知错误")
                    panel.focusZone = "error_detail"
                }
            }
            onClosed: {
                uninstallLoader.active = false
                panel.restoreFocusTo("actions")
            }
        }
    }

    Loader {
        id: settingsLoader
        anchors.fill: parent
        active: false
        property string pluginId: ""
        property string pluginName: ""
        property string restoreZone: "actions"

        sourceComponent: PluginSettingsDialog {
            theme: panel.theme
            systemService: panel.systemService
            inputService: panel.inputService
            pluginId: settingsLoader.pluginId
            pluginName: settingsLoader.pluginName
            onSaved: function() {
                panel.toastRequested("已保存插件设置")
                panel.refreshAll(panel.pluginIndex)
            }
            onClosed: {
                settingsLoader.active = false
                panel.restoreFocusTo(settingsLoader.restoreZone)
            }
        }
    }

    Loader {
        id: globalLoader
        anchors.fill: parent
        active: false
        property string restoreZone: "header"

        sourceComponent: PluginGlobalSettingsDialog {
            theme: panel.theme
            systemService: panel.systemService
            onUpdated: {
                panel.refreshAll(panel.pluginIndex)
                panel.toastRequested("插件全局设置已更新")
            }
            onClosed: {
                globalLoader.active = false
                panel.restoreFocusTo(globalLoader.restoreZone)
            }
        }
    }
}
