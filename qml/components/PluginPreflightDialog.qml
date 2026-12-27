import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 插件安装预检与阶段进度弹窗 (PluginPreflightDialog)
// =============================================================================
// 确认前只读展示：元信息、API 兼容结论、依赖/冲突/权限/校验、升级降级与配置保留；
// 安装时展示 Rust 流式阶段进度与失败重试入口。
// =============================================================================

FocusScope {
    id: dlg

    required property Theme theme
    property var systemService: null
    property string sourcePath: ""
    property var report: null

    property bool preserveConfig: true
    property bool enableAfterInstall: true
    property bool installing: false
    property string installStage: ""
    property int installPercent: 0
    property string installMessage: ""
    property string installError: ""
    property int focusIndex: 0 // 0: 保留配置开关(若已安装), 1: 安装并启用开关, 2: 确认安装/重试, 3: 取消

    signal installed(var result)
    signal closed()

    visible: true

    readonly property var manifest: (report && report.manifest) ? report.manifest : ({})
    readonly property var compat: (report && report.compatibility) ? report.compatibility : ({})
    readonly property var issues: (report && report.issues) ? report.issues : []
    readonly property var warnings: (report && report.warnings) ? report.warnings : []
    readonly property bool preflightOk: !!(report && report.ok === true)
    readonly property bool alreadyInstalled: !!(report && report.relation && report.relation !== "new_install")
    readonly property bool installAllowed: preflightOk && !installing

    function relationText() {
        if (!report) return ""
        var rel = String(report.relation || "new_install")
        var oldV = String(report.existing_version || "")
        var newV = String(manifest.version || "")
        if (rel === "upgrade") return "升级安装（当前已安装 v" + oldV + " → 新版本 v" + newV + "）"
        if (rel === "downgrade") return "降级安装（当前已安装 v" + oldV + " → 目标 v" + newV + "）"
        if (rel === "reinstall") return "同版本覆盖安装（v" + newV + "）"
        return "全新安装（v" + newV + "）"
    }

    function compatBadgeText() {
        var st = String(compat.status || "")
        if (st === "compatible") return "完全兼容 · 宿主 API v" + String(compat.host_api_version || 2)
        if (st === "legacy_api") return "旧版兼容运行（目标 v" + String(compat.plugin_target_api_version || 1) + "，不含新版特性）"
        if (st === "host_api_too_old") return "当前系统版本过低，已拦截（需更新系统）"
        if (st === "deprecated_api_unsupported") return "接口过旧已停止支持（已拒绝）"
        return "预检异常"
    }

    function compatColor() {
        var st = String(compat.status || "")
        if (st === "compatible") return theme.successSoft
        if (st === "legacy_api") return theme.warningSoft
        return theme.dangerSoft
    }

    function beginInstall() {
        if (!installAllowed || !systemService) return
        installing = true
        installError = ""
        installPercent = 10
        installStage = "validate"
        installMessage = "正在提交安装请求..."
        systemService.pluginInstallAsync(sourcePath, true, enableAfterInstall, preserveConfig)
    }

    Connections {
        target: dlg.systemService
        ignoreUnknownSignals: true
        function onPluginInstallProgress(stage, percent, message) {
            if (!dlg.installing) return
            dlg.installStage = String(stage || "")
            dlg.installPercent = Number(percent || 0)
            dlg.installMessage = String(message || "")
        }
        function onPluginInstallFinished(result) {
            if (!dlg.installing) return
            dlg.installing = false
            if (result && result.ok === true) {
                dlg.installPercent = 100
                dlg.installMessage = "安装完成"
                dlg.installed(result)
            } else {
                dlg.installError = String((result && result.message) || "安装失败")
                dlg.focusIndex = 2
            }
        }
    }

    function visibleButtons() {
        var list = []
        if (alreadyInstalled && !installing) list.push(0)
        if (preflightOk && !installing) list.push(1)
        if (installAllowed || installError.length > 0) list.push(2)
        if (!installing) list.push(3)
        return list
    }

    function stepFocus(delta) {
        var btns = visibleButtons()
        if (btns.length === 0) return
        var pos = btns.indexOf(focusIndex)
        if (pos < 0) pos = 0
        pos = (pos + delta + btns.length) % btns.length
        focusIndex = btns[pos]
    }

    function activateCurrent() {
        if (focusIndex === 0 && alreadyInstalled && !installing) {
            preserveConfig = !preserveConfig
        } else if (focusIndex === 1 && preflightOk && !installing) {
            enableAfterInstall = !enableAfterInstall
        } else if (focusIndex === 2 && !installing) {
            if (installAllowed) beginInstall()
        } else if (focusIndex === 3 && !installing) {
            closed()
        }
    }

    function handleGamepadAction(action) {
        if (action === "up" || action === "left") stepFocus(-1)
        else if (action === "down" || action === "right") stepFocus(1)
        else if (action === "confirm") activateCurrent()
        else if (action === "back" && !installing) closed()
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
        focusIndex = preflightOk ? 2 : 3
        Qt.callLater(function() { dlg.forceActiveFocus() })
    }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.58)
        MouseArea { anchors.fill: parent; onClicked: {} }
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(Math.round(860 * theme.uiScale), parent.width - Math.round(96 * theme.uiScale))
        height: Math.min(Math.round(640 * theme.uiScale), parent.height - Math.round(96 * theme.uiScale))
        radius: theme.radiusLg
        color: theme.paperElevated
        border.width: 1
        border.color: theme.hairlineStrong

        Column {
            anchors.fill: parent
            anchors.margins: Math.round(24 * theme.uiScale)
            spacing: Math.round(14 * theme.uiScale)

            Row {
                width: parent.width
                spacing: Math.round(12 * theme.uiScale)

                LineGlyph {
                    width: Math.round(22 * theme.uiScale)
                    height: Math.round(22 * theme.uiScale)
                    kind: dlg.preflightOk ? "package" : "alert"
                    stroke: dlg.compatColor()
                    anchors.verticalCenter: parent.verticalCenter
                }

                Column {
                    width: parent.width - Math.round(36 * theme.uiScale)
                    spacing: Math.round(2 * theme.uiScale)

                    Text {
                        text: String(dlg.manifest.name || dlg.manifest.id || "插件预检")
                              + (dlg.manifest.version ? (" · v" + dlg.manifest.version) : "")
                        font.pixelSize: Math.round(21 * theme.uiScale)
                        font.weight: Font.Bold
                        font.family: theme.fontFamily
                        color: theme.ink
                    }

                    Text {
                        text: dlg.relationText() + " · 作者 " + String(dlg.manifest.author || "未知")
                              + (dlg.manifest.license ? (" · " + dlg.manifest.license) : "")
                        font.pixelSize: Math.round(13 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                }
            }

            // 兼容状态胶囊
            Rectangle {
                width: parent.width
                height: compatText.implicitHeight + Math.round(16 * theme.uiScale)
                radius: theme.radiusSm
                color: Qt.rgba(dlg.compatColor().r, dlg.compatColor().g, dlg.compatColor().b, 0.12)
                border.width: 1
                border.color: dlg.compatColor()

                Text {
                    id: compatText
                    anchors.fill: parent
                    anchors.margins: Math.round(8 * theme.uiScale)
                    text: dlg.compatBadgeText() + (dlg.compat.reason ? ("\n" + String(dlg.compat.reason)) : "")
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.ink
                }
            }

            // 预检详情滚动区
            Flickable {
                width: parent.width
                height: parent.height - Math.round(280 * theme.uiScale)
                contentWidth: width
                contentHeight: detailsCol.implicitHeight
                clip: true

                Column {
                    id: detailsCol
                    width: parent.width
                    spacing: Math.round(10 * theme.uiScale)

                    Text {
                        width: parent.width
                        visible: String(dlg.manifest.description || "").length > 0
                        text: String(dlg.manifest.description || "")
                        wrapMode: Text.Wrap
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }

                    // 拦截原因列表
                    Repeater {
                        model: dlg.issues
                        delegate: Rectangle {
                            width: detailsCol.width
                            height: issueTxt.implicitHeight + Math.round(14 * theme.uiScale)
                            radius: theme.radiusSm
                            color: Qt.rgba(theme.dangerSoft.r, theme.dangerSoft.g, theme.dangerSoft.b, 0.12)
                            border.width: 1
                            border.color: theme.dangerSoft

                            Text {
                                id: issueTxt
                                anchors.fill: parent
                                anchors.margins: Math.round(8 * theme.uiScale)
                                text: "拦截 [" + String(modelData.code || "error") + "]：" + String(modelData.message || "")
                                wrapMode: Text.Wrap
                                font.pixelSize: Math.round(13 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: theme.dangerSoft
                            }
                        }
                    }

                    // 警告 / 旧版兼容提示
                    Repeater {
                        model: dlg.warnings
                        delegate: Rectangle {
                            width: detailsCol.width
                            height: warnTxt.implicitHeight + Math.round(14 * theme.uiScale)
                            radius: theme.radiusSm
                            color: Qt.rgba(theme.warningSoft.r, theme.warningSoft.g, theme.warningSoft.b, 0.12)
                            border.width: 1
                            border.color: theme.warningSoft

                            Text {
                                id: warnTxt
                                anchors.fill: parent
                                anchors.margins: Math.round(8 * theme.uiScale)
                                text: "提示：" + String(modelData.message || "")
                                wrapMode: Text.Wrap
                                font.pixelSize: Math.round(13 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: theme.ink
                            }
                        }
                    }

                    // 权限与校验信息
                    Rectangle {
                        width: detailsCol.width
                        height: metaTxt.implicitHeight + Math.round(16 * theme.uiScale)
                        radius: theme.radiusMd
                        color: theme.paperCard
                        border.width: 1
                        border.color: theme.hairline

                        Text {
                            id: metaTxt
                            anchors.fill: parent
                            anchors.margins: Math.round(10 * theme.uiScale)
                            wrapMode: Text.Wrap
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkSecondary
                            text: {
                                var perms = (dlg.manifest.permissions || []).join("、") || "无额外权限"
                                var deps = Object.keys(dlg.manifest.depends || {}).map(function(k) {
                                    return k + " (" + dlg.manifest.depends[k] + ")"
                                }).join("、") || "无必需依赖"
                                var confs = Object.keys(dlg.manifest.conflicts || {}).map(function(k) {
                                    return k + " (" + dlg.manifest.conflicts[k] + ")"
                                }).join("、") || "无已知冲突"
                                var eps = (dlg.manifest.entrypoints || []).map(function(e) {
                                    return String(e.label || e.id) + " [" + String(e.kind) + "]"
                                }).join("、") || "无界面扩展点"
                                var chk = (dlg.report && dlg.report.checksum_verified) ? "SHA-256 校验通过" : "已记录包摘要（清单未声明固定哈希）"
                                return "校验：" + chk
                                    + "\n权限：" + perms
                                    + "\n依赖：" + deps
                                    + "\n冲突：" + confs
                                    + "\n扩展点：" + eps
                            }
                        }
                    }
                }
            }

            // 安装进度或失败提示
            Rectangle {
                visible: dlg.installing || dlg.installError.length > 0
                width: parent.width
                height: Math.round(54 * theme.uiScale)
                radius: theme.radiusSm
                color: theme.paperCard
                border.width: 1
                border.color: dlg.installError.length > 0 ? theme.dangerSoft : theme.hairline

                Column {
                    anchors.fill: parent
                    anchors.margins: Math.round(8 * theme.uiScale)
                    spacing: Math.round(6 * theme.uiScale)

                    Text {
                        width: parent.width
                        elide: Text.ElideRight
                        text: dlg.installError.length > 0
                              ? ("安装失败：" + dlg.installError)
                              : (dlg.installMessage + " (" + dlg.installPercent + "%)")
                        font.pixelSize: Math.round(13 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: dlg.installError.length > 0 ? theme.dangerSoft : theme.ink
                    }

                    Rectangle {
                        visible: dlg.installing
                        width: parent.width
                        height: Math.round(6 * theme.uiScale)
                        radius: height / 2
                        color: theme.paperSunken

                        Rectangle {
                            height: parent.height
                            width: Math.max(0, Math.min(1, dlg.installPercent / 100)) * parent.width
                            radius: height / 2
                            color: theme.accentWarm
                        }
                    }
                }
            }

            // 选项与操作按钮
            Row {
                width: parent.width
                spacing: Math.round(10 * theme.uiScale)

                Rectangle {
                    visible: dlg.alreadyInstalled && !dlg.installing
                    height: Math.round(40 * theme.uiScale)
                    width: Math.round(200 * theme.uiScale)
                    radius: theme.radiusPill
                    color: dlg.focusIndex === 0 ? theme.focusSurface : theme.paperCard
                    border.width: dlg.focusIndex === 0 ? theme.shellFocusBorderWidth : 1
                    border.color: dlg.focusIndex === 0 ? theme.focusWarm : theme.hairline

                    Text {
                        anchors.centerIn: parent
                        text: dlg.preserveConfig ? "保留现有配置：开启" : "保留现有配置：重置"
                        font.pixelSize: Math.round(13 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.ink
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: { dlg.focusIndex = 0; dlg.preserveConfig = !dlg.preserveConfig }
                    }
                }

                Rectangle {
                    visible: dlg.preflightOk && !dlg.installing
                    height: Math.round(40 * theme.uiScale)
                    width: Math.round(180 * theme.uiScale)
                    radius: theme.radiusPill
                    color: dlg.focusIndex === 1 ? theme.focusSurface : theme.paperCard
                    border.width: dlg.focusIndex === 1 ? theme.shellFocusBorderWidth : 1
                    border.color: dlg.focusIndex === 1 ? theme.focusWarm : theme.hairline

                    Text {
                        anchors.centerIn: parent
                        text: dlg.enableAfterInstall ? "安装后启用：是" : "安装后启用：否"
                        font.pixelSize: Math.round(13 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.ink
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: { dlg.focusIndex = 1; dlg.enableAfterInstall = !dlg.enableAfterInstall }
                    }
                }

                Item { width: 1; height: 1 }

                Rectangle {
                    height: Math.round(42 * theme.uiScale)
                    width: Math.round(160 * theme.uiScale)
                    radius: theme.radiusPill
                    enabled: dlg.installAllowed
                    opacity: dlg.installAllowed ? 1.0 : 0.45
                    color: dlg.focusIndex === 2 && dlg.installAllowed ? theme.focusInk : theme.paperCard
                    border.width: dlg.focusIndex === 2 ? theme.shellFocusBorderWidth : 1
                    border.color: dlg.focusIndex === 2 ? theme.focusWarm : theme.hairline

                    Text {
                        anchors.centerIn: parent
                        text: dlg.installError.length > 0 ? "重试安装"
                              : (dlg.preflightOk ? "确认安装" : "不可安装")
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: (dlg.focusIndex === 2 && dlg.installAllowed) ? theme.focusInkText : theme.ink
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: { dlg.focusIndex = 2; dlg.beginInstall() }
                    }
                }

                Rectangle {
                    visible: !dlg.installing
                    height: Math.round(42 * theme.uiScale)
                    width: Math.round(110 * theme.uiScale)
                    radius: theme.radiusPill
                    color: dlg.focusIndex === 3 ? theme.focusSurface : theme.paperCard
                    border.width: dlg.focusIndex === 3 ? theme.shellFocusBorderWidth : 1
                    border.color: dlg.focusIndex === 3 ? theme.focusWarm : theme.hairline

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
            }
        }
    }
}
