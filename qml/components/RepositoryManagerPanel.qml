import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 软件源管理器 (RepositoryManagerPanel)
// =============================================================================
// 只读展示真实 pacman.conf / mirrorlist / 数据库状态；写入与 pacman -Sy
// 写操作需要独立特权系统管理服务完成（备份、校验、失败回滚、串行锁）。
// =============================================================================

FocusScope {
    id: panel

    required property Theme theme
    property var backend: null
    property bool active: false
    signal closed()
    signal toastRequested(string message)
    signal addRepositoryRequested()

    property int rowIndex: 0
    property int actionIndex: 0
    property string focusArea: "list"
    property string mode: ""
    property string confirmTitle: ""
    property string confirmText: ""
    property string confirmLabel: "确认"
    property bool confirmDanger: false
    property var pendingAction: null
    property string infoTitle: ""
    property string infoText: ""

    readonly property var repositories: backend ? backend.repositories : []
    readonly property var mirrors: backend ? backend.mirrors : []
    readonly property var rows: buildRows()
    readonly property var selectedRow: rows.length > 0
        ? rows[Math.max(0, Math.min(rowIndex, rows.length - 1))] : null
    readonly property var selectedRepo: selectedRow && selectedRow.kind === "repo"
        ? repositories[Math.max(0, Math.min(selectedRow.sourceIndex, repositories.length - 1))] : null
    readonly property var selectedMirror: selectedRow && selectedRow.kind === "mirror"
        ? mirrors[Math.max(0, Math.min(selectedRow.sourceIndex, mirrors.length - 1))] : null
    readonly property var actions: buildActions()
    readonly property bool busy: backend ? backend.busy : false
    readonly property var job: backend ? backend.job : ({})
    readonly property string jobState: job ? String(job.state || "idle") : "idle"
    readonly property var status: backend ? backend.repositoryStatus : ({})
    readonly property bool jobVisible: busy || jobState === "failed" || jobState === "succeeded"

    function buildRows() {
        var result = []
        for (var i = 0; i < repositories.length; ++i)
            result.push({ kind: "repo", sourceIndex: i, label: repositories[i].name || "" })
        for (var j = 0; j < mirrors.length; ++j)
            result.push({ kind: "mirror", sourceIndex: j, label: mirrors[j].host || mirrors[j].url || "" })
        return result
    }

    function mirrorColor(statusValue) {
        if (statusValue === "ok") return theme.successSoft
        if (statusValue === "slow") return theme.warningSoft
        if (statusValue === "failed") return theme.dangerSoft
        if (statusValue === "testing") return theme.accentWarm
        return theme.inkMuted
    }

    function mirrorLabel(statusValue) {
        if (statusValue === "ok") return "可用"
        if (statusValue === "slow") return "较慢"
        if (statusValue === "failed") return "失败"
        if (statusValue === "testing") return "测速中"
        return "未测试"
    }

    function buildActions() {
        var list = [
            { kind: "sync", label: "同步软件仓库索引", detail: "更新可用软件包索引，保留签名校验", risk: "low" },
            { kind: "test", label: "测试全部镜像", detail: "下载 core.db 测量真实速度与 HTTP 状态", risk: "low" },
            { kind: "restoreMirror", label: "恢复默认镜像", detail: "从初始备份恢复软件镜像列表", risk: "medium" },
            { kind: "restoreRepo", label: "恢复默认软件源配置", detail: "恢复初始软件源配置，核心仓库保持启用", risk: "high" },
            { kind: "addRepo", label: "添加第三方仓库", detail: "必须显式确认信任，签名验证保持开启", risk: "high" }
        ]
        if (selectedRepo) {
            if (!selectedRepo.official) {
                list.push({
                    kind: selectedRepo.enabled ? "disableRepo" : "enableRepo",
                    label: selectedRepo.enabled ? "禁用仓库 " + selectedRepo.name : "启用仓库 " + selectedRepo.name,
                    detail: "第三方仓库可在需要时停用，不会删除配置",
                    risk: "medium"
                })
                list.push({ kind: "removeRepo", label: "删除仓库 " + selectedRepo.name,
                            detail: "删除仓库配置段（不能删除 core/extra/multilib）", risk: "high" })
            }
        }
        if (selectedMirror) {
            list.push({ kind: "applyMirror", label: "应用镜像 " + (selectedMirror.host || ""),
                        detail: "写入 mirrorlist 并立即同步数据库；失败自动回滚", risk: "medium" })
        }
        return list
    }

    function open() {
        active = true
        mode = ""
        focusArea = "list"
        rowIndex = 0
        actionIndex = 0
        if (backend)
            backend.refresh()
        Qt.callLater(function() { panel.forceActiveFocus() })
    }

    function close() {
        if (mode !== "") {
            mode = ""
            return
        }
        active = false
        closed()
    }

    function handleGamepadAction(action) {
        if (!active) return
        if (mode === "confirm") {
            if (action === "confirm") { performPending(); return }
            if (action === "back") { mode = ""; return }
            return
        }
        if (mode === "info") {
            if (action === "back" || action === "confirm") mode = ""
            return
        }
        if (action === "up") {
            if (focusArea === "list" && rows.length > 0) rowIndex = Math.max(0, rowIndex - 1)
            else if (focusArea === "actions" && actions.length > 0) actionIndex = Math.max(0, actionIndex - 1)
            return
        }
        if (action === "down") {
            if (focusArea === "list" && rows.length > 0) rowIndex = Math.min(rows.length - 1, rowIndex + 1)
            else if (focusArea === "actions" && actions.length > 0) actionIndex = Math.min(actions.length - 1, actionIndex + 1)
            return
        }
        if (action === "right") {
            if (focusArea === "list" && actions.length > 0) { focusArea = "actions"; actionIndex = 0 }
            return
        }
        if (action === "left") {
            if (focusArea === "actions") focusArea = "list"
            return
        }
        if (action === "confirm") {
            if (focusArea === "list" && actions.length > 0) { focusArea = "actions"; actionIndex = 0 }
            else if (focusArea === "actions") activateAction()
            return
        }
        if (action === "back") close()
    }

    function activateAction() {
        if (actionIndex < 0 || actionIndex >= actions.length) return
        var action = actions[actionIndex]
        if (action.kind === "addRepo") {
            close()
            addRepositoryRequested()
            return
        }
        if (action.kind === "test") {
            if (backend) backend.testMirrors()
            return
        }
        if (action.kind === "sync") {
            confirmTitle = "同步软件仓库索引"
            confirmText = "将同步软件仓库索引；若后台更新正在运行，操作会被安全拒绝"
            confirmLabel = "同步"
            confirmDanger = false
        } else if (action.kind === "applyMirror") {
            confirmTitle = "应用镜像"
            confirmText = "将把所选镜像写入 mirrorlist，并立即执行同步。同步失败会自动恢复原镜像。"
            confirmLabel = "应用"
            confirmDanger = false
        } else if (action.kind === "restoreMirror") {
            confirmTitle = "恢复默认镜像"
            confirmText = "将从初始备份恢复 mirrorlist。当前自定义镜像会先备份。"
            confirmLabel = "恢复"
            confirmDanger = true
        } else if (action.kind === "restoreRepo") {
            confirmTitle = "恢复默认软件源配置"
            confirmText = "将恢复初始软件源配置，第三方仓库配置将被移除"
            confirmLabel = "恢复"
            confirmDanger = true
        } else if (action.kind === "removeRepo") {
            confirmTitle = "删除仓库"
            confirmText = "将从 pacman.conf 删除该仓库配置段。签名验证不会被关闭。"
            confirmLabel = "删除"
            confirmDanger = true
        } else if (action.kind === "disableRepo" || action.kind === "enableRepo") {
            confirmTitle = action.label
            confirmText = action.detail
            confirmLabel = action.kind === "disableRepo" ? "禁用" : "启用"
            confirmDanger = false
        }
        pendingAction = action
        mode = "confirm"
    }

    function performPending() {
        mode = ""
        if (!pendingAction || !backend) return
        var a = pendingAction
        if (a.kind === "sync") backend.syncDatabases()
        else if (a.kind === "applyMirror" && selectedMirror) backend.setMirror(String(selectedMirror.url || ""))
        else if (a.kind === "restoreMirror") backend.restoreMirrors()
        else if (a.kind === "restoreRepo") backend.restoreRepositories()
        else if (a.kind === "removeRepo" && selectedRepo) backend.removeRepository(String(selectedRepo.name))
        else if (a.kind === "disableRepo" && selectedRepo) backend.setRepositoryEnabled(String(selectedRepo.name), false)
        else if (a.kind === "enableRepo" && selectedRepo) backend.setRepositoryEnabled(String(selectedRepo.name), true)
        pendingAction = null
    }

    Connections {
        target: panel.backend
        ignoreUnknownSignals: true
        function onOperationFinished(ok, message) {
            if (!panel.active) return
            if (!ok) {
                panel.infoTitle = "操作失败"
                panel.infoText = message + (panel.backend ? "\n\n" + panel.backend.logTail(30) : "")
                panel.mode = "info"
            } else {
                panel.toastRequested(message)
            }
        }
    }

    visible: active
    anchors.fill: parent
    z: 1500
    focus: active

    Keys.onUpPressed: handleGamepadAction("up")
    Keys.onDownPressed: handleGamepadAction("down")
    Keys.onLeftPressed: handleGamepadAction("left")
    Keys.onRightPressed: handleGamepadAction("right")
    Keys.onReturnPressed: handleGamepadAction("confirm")
    Keys.onEnterPressed: handleGamepadAction("confirm")
    Keys.onSpacePressed: handleGamepadAction("confirm")

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0.08, 0.07, 0.06, 0.64)
        MouseArea { anchors.fill: parent; onClicked: panel.close() }
    }

    Rectangle {
        id: card
        anchors.centerIn: parent
        width: Math.min(parent.width - theme.scale.w(80), theme.scale.w(1440))
        height: Math.min(parent.height - theme.scale.h(70), theme.scale.h(830))
        radius: Math.round(22 * theme.uiScale)
        color: theme.paper
        border.width: 1
        border.color: theme.hairline
        clip: true

        Column {
            anchors.fill: parent
            anchors.margins: Math.round(26 * theme.uiScale)
            spacing: Math.round(14 * theme.uiScale)

            Row {
                width: parent.width
                spacing: Math.round(12 * theme.uiScale)

                LineGlyph {
                    width: Math.round(24 * theme.uiScale)
                    height: width
                    kind: "server"
                    stroke: theme.accentWarm
                    anchors.verticalCenter: parent.verticalCenter
                }
                Column {
                    spacing: Math.round(2 * theme.uiScale)
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        text: "软件源管理"
                        font.pixelSize: Math.round(23 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: theme.ink
                    }
                    Text {
                        text: "软件源 · 签名验证保持开启"
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkMuted
                    }
                }
                Item { width: parent.width - Math.round(600 * theme.uiScale); height: 1 }
                Text {
                    text: (status.databaseCount || 0) + " 个数据库"
                    font.pixelSize: Math.round(12 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: status.lockHeld ? theme.dangerSoft : theme.inkMuted
                    anchors.verticalCenter: parent.verticalCenter
                }
                Rectangle {
                    width: Math.round(84 * theme.uiScale)
                    height: Math.round(32 * theme.uiScale)
                    radius: height / 2
                    color: refreshMouse.containsMouse ? theme.paperHover : "transparent"
                    border.width: 1
                    border.color: theme.hairline
                    Text {
                        anchors.centerIn: parent
                        text: backend && (backend.refreshing || backend.mirrorTesting) ? "刷新中" : "刷新"
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                    MouseArea {
                        id: refreshMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: backend && !backend.refreshing
                        onClicked: backend.refresh()
                    }
                }
            }

            Rectangle { width: parent.width; height: 1; color: theme.hairline }

            Row {
                width: parent.width
                height: parent.height - Math.round(96 * theme.uiScale)
                spacing: Math.round(18 * theme.uiScale)

                // Repositories + mirrors
                Rectangle {
                    width: Math.round(470 * theme.uiScale)
                    height: parent.height
                    radius: Math.round(14 * theme.uiScale)
                    color: theme.paperSunken
                    clip: true

                    Column {
                        anchors.fill: parent
                        anchors.margins: Math.round(8 * theme.uiScale)
                        spacing: Math.round(4 * theme.uiScale)

                        Text {
                            text: "仓库 " + panel.repositories.length + " · 镜像 " + panel.mirrors.length
                            font.pixelSize: Math.round(12 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkMuted
                            leftPadding: Math.round(8 * theme.uiScale)
                            topPadding: Math.round(4 * theme.uiScale)
                        }

                        ListView {
                            id: rowList
                            width: parent.width
                            height: parent.height - Math.round(30 * theme.uiScale)
                            clip: true
                            model: panel.rows
                            spacing: Math.round(3 * theme.uiScale)
                            boundsBehavior: Flickable.StopAtBounds

                            delegate: Rectangle {
                                id: sourceRow
                                required property var modelData
                                required property int index
                                readonly property bool selected: panel.rowIndex === index
                                readonly property var repoData: modelData.kind === "repo"
                                    ? panel.repositories[modelData.sourceIndex] : null
                                readonly property var mirrorData: modelData.kind === "mirror"
                                    ? panel.mirrors[modelData.sourceIndex] : null
                                width: rowList.width
                                height: Math.round(58 * theme.uiScale)
                                radius: Math.round(10 * theme.uiScale)
                                color: selected
                                       ? (panel.focusArea === "list" ? theme.focusSurface : theme.paperHover)
                                       : "transparent"
                                border.width: selected && panel.focusArea === "list" ? 2 : 0
                                border.color: theme.accentWarm

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: Math.round(10 * theme.uiScale)
                                    anchors.rightMargin: Math.round(10 * theme.uiScale)
                                    spacing: Math.round(9 * theme.uiScale)

                                    LineGlyph {
                                        width: Math.round(18 * theme.uiScale)
                                        height: width
                                        kind: sourceRow.modelData.kind === "repo" ? "server" : "globe"
                                        stroke: sourceRow.modelData.kind === "repo"
                                                ? (sourceRow.repoData && sourceRow.repoData.official
                                                   ? theme.accentWarm : theme.accentSage)
                                                : panel.mirrorColor(sourceRow.mirrorData ? sourceRow.mirrorData.status : "")
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    Column {
                                        width: parent.width - Math.round(70 * theme.uiScale)
                                        spacing: Math.round(2 * theme.uiScale)
                                        anchors.verticalCenter: parent.verticalCenter
                                        Text {
                                            width: parent.width
                                            text: sourceRow.modelData.kind === "repo"
                                                  ? "[" + (sourceRow.repoData ? sourceRow.repoData.name : "") + "]"
                                                  : (sourceRow.mirrorData ? (sourceRow.mirrorData.host || sourceRow.mirrorData.url) : "")
                                            elide: Text.ElideRight
                                            font.pixelSize: Math.round(13 * theme.uiScale)
                                            font.weight: selected ? Font.DemiBold : Font.Normal
                                            font.family: theme.fontFamily
                                            color: theme.ink
                                        }
                                        Text {
                                            width: parent.width
                                            text: sourceRow.modelData.kind === "repo"
                                                  ? (sourceRow.repoData
                                                     ? (sourceRow.repoData.enabled ? "已启用" : "已禁用")
                                                       + " · " + (sourceRow.repoData.official ? "官方" : "第三方")
                                                       + " · " + (sourceRow.repoData.serverCount || 0) + " 镜像"
                                                     : "")
                                                  : (sourceRow.mirrorData
                                                     ? panel.mirrorLabel(sourceRow.mirrorData.status)
                                                       + (sourceRow.mirrorData.latencyMs > 0 ? " · " + sourceRow.mirrorData.latencyMs + " ms" : "")
                                                       + (sourceRow.mirrorData.speedKBps > 0 ? " · " + Math.round(sourceRow.mirrorData.speedKBps) + " KB/s" : "")
                                                     : "")
                                            elide: Text.ElideRight
                                            font.pixelSize: Math.round(12 * theme.uiScale)
                                            font.family: theme.fontFamily
                                            color: theme.inkMuted
                                        }
                                    }
                                    Rectangle {
                                        visible: sourceRow.modelData.kind === "mirror"
                                                 && sourceRow.mirrorData && sourceRow.mirrorData.active
                                        width: currentMirrorBadgeTxt.implicitWidth + Math.round(14 * theme.uiScale)
                                        height: Math.round(22 * theme.uiScale)
                                        radius: height / 2
                                        color: theme.accentWarm
                                        Text {
                                            id: currentMirrorBadgeTxt
                                            anchors.centerIn: parent
                                            text: "当前"
                                            font.pixelSize: Math.round(12 * theme.uiScale)
                                            font.family: theme.fontFamily
                                            color: "#FFFDF8"
                                        }
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        panel.rowIndex = index
                                        panel.focusArea = "list"
                                        panel.actionIndex = 0
                                    }
                                }
                            }
                        }
                    }
                }

                // Detail + actions
                Column {
                    width: parent.width - Math.round(488 * theme.uiScale)
                    height: parent.height
                    spacing: Math.round(10 * theme.uiScale)

                    Rectangle {
                        width: parent.width
                        height: Math.round(176 * theme.uiScale)
                        radius: Math.round(14 * theme.uiScale)
                        color: theme.paperCard
                        border.width: 1
                        border.color: theme.hairline

                        Column {
                            anchors.fill: parent
                            anchors.margins: Math.round(16 * theme.uiScale)
                            spacing: Math.round(5 * theme.uiScale)
                            Text {
                                width: parent.width
                                text: panel.selectedRow
                                      ? (panel.selectedRow.kind === "repo"
                                         ? "仓库 · " + (panel.selectedRepo ? panel.selectedRepo.name : "")
                                         : "镜像 · " + (panel.selectedMirror ? (panel.selectedMirror.host || "") : ""))
                                      : "未选择"
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(17 * theme.uiScale)
                                font.weight: Font.DemiBold
                                font.family: theme.fontFamily
                                color: theme.ink
                            }
                            Text {
                                width: parent.width
                                text: panel.selectedRow && panel.selectedRow.kind === "repo"
                                      ? ((panel.selectedRepo && panel.selectedRepo.enabled ? "已启用" : "已禁用")
                                         + " · 签名 " + (panel.selectedRepo ? panel.selectedRepo.sigLevel : "")
                                         + " · " + (panel.selectedRepo ? (panel.selectedRepo.serverCount || 0) : 0) + " 个镜像")
                                      : (panel.selectedMirror
                                         ? (panel.mirrorLabel(panel.selectedMirror.status)
                                            + " · HTTP " + (panel.selectedMirror.httpStatus || 0)
                                            + " · " + Math.round(panel.selectedMirror.speedKBps || 0) + " KB/s")
                                         : "")
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: theme.inkMuted
                            }
                            Text {
                                width: parent.width
                                visible: text.length > 0
                                text: panel.selectedRow && panel.selectedRow.kind === "mirror" && panel.selectedMirror
                                      ? String(panel.selectedMirror.url || "") : ""
                                wrapMode: Text.WrapAnywhere
                                maximumLineCount: 2
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                lineHeight: 1.2
                                font.family: theme.fontFamily
                                color: theme.inkSecondary
                            }
                            Text {
                                width: parent.width
                                text: panel.selectedRow && panel.selectedRow.kind === "mirror" && panel.selectedMirror
                                      && panel.selectedMirror.lastModified
                                      ? "镜像数据库时间 " + panel.selectedMirror.lastModified
                                      : (status.lastSync ? "本地数据库同步 " + status.lastSync : "尚未同步本地数据库")
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: theme.inkFaint
                            }
                        }
                    }

                    Text {
                        text: "操作"
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkMuted
                    }

                    ListView {
                        id: actionList
                        width: parent.width
                        height: Math.min(parent.height - Math.round(240 * theme.uiScale),
                                         Math.round(48 * theme.uiScale) * Math.max(1, panel.actions.length))
                        model: panel.actions
                        spacing: Math.round(4 * theme.uiScale)
                        clip: true

                        delegate: Rectangle {
                            required property var modelData
                            required property int index
                            readonly property bool focused: panel.focusArea === "actions"
                                                             && panel.actionIndex === index
                            width: actionList.width
                            height: Math.round(46 * theme.uiScale)
                            radius: Math.round(10 * theme.uiScale)
                            color: focused ? theme.focusSurface : theme.paperCard
                            border.width: focused ? 2 : 1
                            border.color: focused ? theme.accentWarm
                                                  : (modelData.risk === "high" ? theme.dangerSoft : theme.hairline)

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: Math.round(12 * theme.uiScale)
                                anchors.rightMargin: Math.round(12 * theme.uiScale)
                                spacing: Math.round(8 * theme.uiScale)
                                Column {
                                    width: parent.width - Math.round(28 * theme.uiScale)
                                    spacing: Math.round(2 * theme.uiScale)
                                    anchors.verticalCenter: parent.verticalCenter
                                    Text {
                                        width: parent.width
                                        text: modelData.label
                                        elide: Text.ElideRight
                                        font.pixelSize: Math.round(12.5 * theme.uiScale)
                                        font.weight: focused ? Font.DemiBold : Font.Normal
                                        font.family: theme.fontFamily
                                        color: modelData.risk === "high" ? theme.dangerSoft : theme.ink
                                    }
                                    Text {
                                        width: parent.width
                                        text: modelData.detail || ""
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                        font.pixelSize: Math.round(12 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: theme.inkMuted
                                    }
                                }
                                LineGlyph {
                                    width: Math.round(14 * theme.uiScale)
                                    height: width
                                    kind: "chevron-right"
                                    stroke: theme.inkFaint
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    panel.focusArea = "actions"
                                    panel.actionIndex = index
                                    panel.activateAction()
                                }
                            }
                        }
                    }

                    Rectangle {
                        visible: panel.jobVisible
                        width: parent.width
                        height: Math.round(92 * theme.uiScale)
                        radius: Math.round(10 * theme.uiScale)
                        color: theme.paperSunken
                        Column {
                            anchors.fill: parent
                            anchors.margins: Math.round(10 * theme.uiScale)
                            spacing: 2
                            Text {
                                width: parent.width
                                text: (panel.busy ? "执行中 · " : "") + String(panel.job.message || "")
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: panel.jobState === "failed" ? theme.dangerSoft : theme.inkSecondary
                            }
                            Repeater {
                                model: panel.job.log ? panel.job.log.slice(-4) : []
                                delegate: Text {
                                    width: parent.width
                                    text: modelData
                                    elide: Text.ElideRight
                                    maximumLineCount: 1
                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                    font.family: theme.fontFamily
                                    color: theme.inkMuted
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Rectangle {
        visible: panel.mode === "confirm"
        anchors.fill: parent
        z: 20
        color: Qt.rgba(0.06, 0.05, 0.04, 0.58)
        MouseArea { anchors.fill: parent; onClicked: panel.mode = "" }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - theme.scale.w(160), theme.scale.w(720))
            height: Math.round(300 * theme.uiScale)
            radius: Math.round(18 * theme.uiScale)
            color: theme.paperElevated
            border.width: 1
            border.color: panel.confirmDanger ? theme.dangerSoft : theme.hairline

            Column {
                anchors.fill: parent
                anchors.margins: Math.round(26 * theme.uiScale)
                spacing: Math.round(12 * theme.uiScale)
                Text {
                    text: panel.confirmTitle
                    font.pixelSize: Math.round(20 * theme.uiScale)
                    font.weight: Font.DemiBold
                    font.family: theme.fontFamily
                    color: panel.confirmDanger ? theme.dangerSoft : theme.ink
                }
                Text {
                    width: parent.width
                    text: panel.confirmText
                    wrapMode: Text.WordWrap
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    lineHeight: 1.25
                    font.family: theme.fontFamily
                    color: theme.inkSecondary
                }
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: Math.round(14 * theme.uiScale)
                    Rectangle {
                        width: Math.round(130 * theme.uiScale)
                        height: Math.round(44 * theme.uiScale)
                        radius: height / 2
                        color: theme.paperCard
                        border.width: 1
                        border.color: theme.hairline
                        Text {
                            anchors.centerIn: parent
                            text: "取消"
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkSecondary
                        }
                        MouseArea { anchors.fill: parent; onClicked: panel.mode = "" }
                    }
                    Rectangle {
                        width: Math.round(160 * theme.uiScale)
                        height: Math.round(44 * theme.uiScale)
                        radius: height / 2
                        color: panel.confirmDanger ? theme.dangerSoft : theme.accentWarm
                        Text {
                            anchors.centerIn: parent
                            text: panel.confirmLabel
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            font.weight: Font.DemiBold
                            font.family: theme.fontFamily
                            color: "#FFFDF8"
                        }
                        MouseArea { anchors.fill: parent; onClicked: panel.performPending() }
                    }
                }
            }
        }
    }

    Rectangle {
        visible: panel.mode === "info"
        anchors.fill: parent
        z: 30
        color: Qt.rgba(0.06, 0.05, 0.04, 0.64)
        MouseArea { anchors.fill: parent; onClicked: panel.mode = "" }
        Rectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - theme.scale.w(120), theme.scale.w(960))
            height: Math.min(parent.height - theme.scale.h(100), theme.scale.h(620))
            radius: Math.round(18 * theme.uiScale)
            color: theme.paperElevated
            border.width: 1
            border.color: theme.hairline
            Column {
                anchors.fill: parent
                anchors.margins: Math.round(22 * theme.uiScale)
                spacing: Math.round(10 * theme.uiScale)
                Row {
                    width: parent.width
                    Text {
                        width: parent.width - Math.round(120 * theme.uiScale)
                        text: panel.infoTitle
                        elide: Text.ElideRight
                        font.pixelSize: Math.round(18 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: theme.ink
                    }
                    Text {
                        text: "B 关闭"
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkFaint
                    }
                }
                Flickable {
                    width: parent.width
                    height: parent.height - Math.round(50 * theme.uiScale)
                    contentWidth: width
                    contentHeight: repositoryInfoText.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    Text {
                        id: repositoryInfoText
                        width: parent.width
                        text: panel.infoText
                        wrapMode: Text.WrapAnywhere
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                }
            }
        }
    }

    onActiveChanged: {
        if (active) forceActiveFocus()
    }
    onActionIndexChanged: {
        if (actionList && actionIndex >= 0)
            actionList.positionViewAtIndex(actionIndex, ListView.Contain)
    }
    onRowIndexChanged: {
        if (rowList && rowIndex >= 0)
            rowList.positionViewAtIndex(rowIndex, ListView.Contain)
    }
    onSelectedRowChanged: {
        var count = actions ? actions.length : 0
        if (actionIndex >= count) actionIndex = Math.max(0, count - 1)
    }
}
