import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 网络存储 (WebDAV) 大屏面板
// =============================================================================
// 交互原则：
//   1. 所有操作都能用方向键 + 确认 + 返回完成，鼠标只是补充；
//   2. 焦点区域显式建模（服务器 / 文件网格 / 操作栏 / 传输 / 表单 / 选择器），
//      不依赖隐式 Qt 焦点链，避免“看不见的控件抢焦点”；
//   3. 删除、覆盖等破坏性操作默认焦点落在“取消”；
//   4. 网络请求全部异步，UI 只消费状态，不阻塞渲染线程。
// =============================================================================

FocusScope {
    id: panel

    required property Theme theme
    property var backend: null
    property var inputService: null
    property var systemService: null
    property string profileHint: ""
    property bool active: false

    // 底部控制器提示栏：按面板模式给出真实可用的 WebDAV 操作。
    readonly property var actionBarActions: {
        if (mode === "browser") {
            return [
                { id: "confirm", label: "打开 / 下载", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "返回上级", gamepad: "B", remote: "BACK", enabled: true },
                { id: "menu", label: "文件操作", gamepad: "X", remote: "MENU", enabled: true }
            ]
        }
        if (mode === "form") {
            return [
                { id: "confirm", label: "保存配置", gamepad: "A", remote: "OK", enabled: backend ? backend.busy !== true : false },
                { id: "back", label: "取消", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (mode === "transfers") {
            return [
                { id: "back", label: "返回服务器", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        return [
            { id: "confirm", label: "连接 / 选择", gamepad: "A", remote: "OK", enabled: true },
            { id: "back", label: "关闭", gamepad: "B", remote: "BACK", enabled: true },
            { id: "menu", label: "添加服务器", gamepad: "X", remote: "MENU", enabled: true }
        ]
    }

    signal closed()

    // ---- 模式与焦点 ---------------------------------------------------------
    property string mode: "servers"          // servers | browser | form | picker | transfers
    property string focusArea: "servers"     // servers | serverActions | grid | rail | form | picker | transfers
    property int serverIndex: 0
    property int serverActionIndex: 0
    property int gridIndex: 0
    property int railIndex: 0
    property int formField: 0
    property int pickerIndex: 0
    property int transferIndex: 0
    property int pickerColumns: 3

    // ---- 弹窗 / 提示 --------------------------------------------------------
    property string confirmKind: ""
    property string confirmTitle: ""
    property string confirmText: ""
    property string confirmAccept: "确认"
    property int confirmIndex: 1
    property string conflictTransferId: ""
    property string pendingServerId: ""
    property string toastText: ""
    property string testMessage: ""
    property bool selfSigned: false
    property string pickerDir: ""
    property var pickerEntries: []
    property var formData: ({})

    // ---- 后端只读视图 -------------------------------------------------------
    readonly property var servers: backend ? backend.servers : []
    readonly property var entries: backend ? backend.entries : []
    readonly property var transfers: backend ? backend.transfers : []
    readonly property string currentPath: backend ? backend.currentPath : "/"
    readonly property bool busy: backend ? backend.busy : false
    readonly property bool loading: backend ? backend.loading : false
    readonly property string statusText: backend ? backend.statusMessage : ""
    readonly property var currentServer: {
        var id = backend ? backend.currentServerId : ""
        return (backend && id !== "") ? backend.currentServer() : ({})
    }
    readonly property var selectedServer: (serverIndex >= 0 && serverIndex < servers.length)
                                          ? servers[serverIndex] : null
    readonly property int columns: 4

    readonly property var serverActions: [
        { key: "connect", label: "连接", icon: "login" },
        { key: "test", label: "测试连接", icon: "wifi" },
        { key: "edit", label: "编辑配置", icon: "settings" },
        { key: "delete", label: "删除服务器", icon: "trash" },
        { key: "add", label: "添加服务器", icon: "plus" }
    ]
    readonly property var railActions: [
        { key: "refresh", label: "刷新目录", icon: "refresh" },
        { key: "up", label: "上一级", icon: "arrow-up" },
        { key: "mkdir", label: "新建文件夹", icon: "folder" },
        { key: "upload", label: "上传文件", icon: "cloud" },
        { key: "download", label: "下载选中", icon: "download" },
        { key: "delete", label: "删除选中", icon: "trash" },
        { key: "transfers", label: "传输队列", icon: "queue" },
        { key: "servers", label: "服务器", icon: "server" }
    ]

    visible: active
    focus: active
    enabled: active

    // ---- 生命周期 -----------------------------------------------------------
    function profileId() {
        if (systemService && systemService.currentUser
                && String(systemService.currentUser.id || "").length > 0)
            return String(systemService.currentUser.id)
        if (profileHint.length > 0)
            return profileHint
        return "shared"
    }

    function open() {
        console.log("[WebDav] panel open profile=" + profileId()
                    + " user=" + (systemService && systemService.currentUser
                                  ? String(systemService.currentUser.id || "") : "none"))
        if (backend)
            backend.setProfile(profileId())
        mode = "servers"
        focusArea = "servers"
        serverIndex = 0
        serverActionIndex = 0
        gridIndex = 0
        railIndex = 0
        confirmKind = ""
        testMessage = ""
        active = true
        forceActiveFocus()
    }

    function close() {
        active = false
        confirmKind = ""
        closed()
    }

    function notify(message) {
        toastText = message
        toastTimer.restart()
    }

    function clampIndices() {
        if (serverIndex >= servers.length) serverIndex = Math.max(0, servers.length - 1)
        if (serverIndex < 0) serverIndex = 0
        if (gridIndex >= entries.length) gridIndex = Math.max(0, entries.length - 1)
        if (gridIndex < 0) gridIndex = 0
        if (transferIndex >= transfers.length) transferIndex = Math.max(0, transfers.length - 1)
        if (transferIndex < 0) transferIndex = 0
        if (pickerIndex >= pickerEntries.length) pickerIndex = Math.max(0, pickerEntries.length - 1)
        if (pickerIndex < 0) pickerIndex = 0
    }

    Connections {
        target: panel.backend
        ignoreUnknownSignals: true
        function onServersChanged() { panel.clampIndices() }
        function onEntriesChanged() {
            panel.gridIndex = 0
            panel.clampIndices()
        }
        function onTransfersChanged() { panel.clampIndices() }
        function onServerTestFinished(id, ok, message) {
            panel.testMessage = message
            panel.notify(message)
        }
        function onListingFailed(message) {
            panel.notify(message)
        }
        function onOperationFinished(message, ok) {
            panel.notify(message)
        }
        function onTransferConflict(id, name, upload) {
            panel.conflictTransferId = id
            panel.showConfirm("overwrite",
                              "目标已存在",
                              (upload ? "服务器上已有同名文件：" : "本地已有同名文件：") + name
                              + "\n是否覆盖？",
                              "覆盖")
        }
        function onToast(message) {
            panel.notify(message)
        }
    }

    onActiveChanged: {
        if (active) {
            if (mode === "browser" && backend && backend.currentServerId !== "")
                backend.refresh()
        }
    }

    // ---- 操作实现 -----------------------------------------------------------
    function beginAddServer() {
        formData = { id: "", name: "", url: "", username: "", password: "", allowSelfSigned: false }
        mode = "form"
        focusArea = "form"
        formField = 0
        selfSigned = false
        Qt.callLater(function() {
            nameField.text = ""
            urlField.text = ""
            userField.text = ""
            passwordField.text = ""
        })
    }

    function beginEditServer() {
        var s = selectedServer
        if (!s) return
        formData = {
            id: String(s.id || ""),
            name: String(s.name || ""),
            url: String(s.url || ""),
            username: String(s.username || ""),
            password: "",
            allowSelfSigned: s.allowSelfSigned === true
        }
        selfSigned = s.allowSelfSigned === true
        mode = "form"
        focusArea = "form"
        formField = 0
        Qt.callLater(function() {
            nameField.text = formData.name
            urlField.text = formData.url
            userField.text = formData.username
            passwordField.text = ""
        })
    }

    function saveForm() {
        if (!backend) return
        var data = {
            id: String(formData.id || ""),
            name: nameField.text,
            url: urlField.text,
            username: userField.text,
            password: passwordField.text,
            allowSelfSigned: selfSigned
        }
        var result = backend.saveServer(data)
        notify(String(result.message || ""))
        if (result.ok === true) {
            mode = "servers"
            focusArea = "servers"
            testMessage = ""
            // 选中新保存的服务器
            var list = backend.servers
            for (var i = 0; i < list.length; ++i) {
                if (String(list[i].id) === String(result.id)) {
                    serverIndex = i
                    break
                }
            }
        }
    }

    function connectSelected() {
        var s = selectedServer
        if (!s || !backend) return
        backend.connectServer(String(s.id))
        mode = "browser"
        focusArea = "grid"
        gridIndex = 0
    }

    function executeServerAction() {
        var action = serverActions[serverActionIndex]
        if (!action) return
        if (action.key === "connect") {
            connectSelected()
        } else if (action.key === "test") {
            if (selectedServer) backend.testServer(String(selectedServer.id))
        } else if (action.key === "edit") {
            beginEditServer()
        } else if (action.key === "delete") {
            if (!selectedServer) return
            pendingServerId = String(selectedServer.id)
            showConfirm("deleteServer", "删除服务器",
                        "确定删除“" + String(selectedServer.name) + "”吗？\n本地凭据会一并删除。",
                        "删除")
        } else if (action.key === "add") {
            beginAddServer()
        }
    }

    function executeRailAction() {
        var action = railActions[railIndex]
        if (!action || !backend) return
        if (action.key === "refresh") {
            backend.refresh()
        } else if (action.key === "up") {
            backend.goUp()
        } else if (action.key === "mkdir") {
            beginNewFolder()
        } else if (action.key === "upload") {
            beginUpload()
        } else if (action.key === "download") {
            downloadSelected()
        } else if (action.key === "delete") {
            promptDeleteEntry()
        } else if (action.key === "transfers") {
            mode = "transfers"
            focusArea = "transfers"
            transferIndex = 0
        } else if (action.key === "servers") {
            mode = "servers"
            focusArea = "servers"
        }
    }

    function beginNewFolder() {
        if (!backend || !inputService) return
        folderInput.text = ""
        inputService.requestInput(folderInput, {
            title: "新建文件夹",
            hint: "输入目录名称",
            allowEmpty: false,
            maxLength: 120,
            accepted: function() {
                var result = backend.createFolder(folderInput.text)
                panel.notify(String(result.message || ""))
            },
            canceled: function() {
                panel.forceActiveFocus()
            }
        })
    }

    function beginUpload() {
        pickerDir = backend ? backend.homePath : ""
        pickerEntries = backend ? backend.localEntries(pickerDir) : []
        pickerIndex = 0
        mode = "picker"
        focusArea = "picker"
    }

    function selectPickerEntry() {
        if (!backend || pickerIndex < 0 || pickerIndex >= pickerEntries.length) return
        var item = pickerEntries[pickerIndex]
        if (item.isDir === true) {
            pickerDir = String(item.path)
            pickerEntries = backend.localEntries(pickerDir)
            pickerIndex = 0
        } else {
            backend.uploadLocal(String(item.path))
            mode = "browser"
            focusArea = "rail"
            railIndex = railActions.length - 1
        }
    }

    function downloadSelected() {
        if (!backend || gridIndex < 0 || gridIndex >= entries.length) {
            notify("请先选择一个文件")
            return
        }
        var entry = entries[gridIndex]
        if (entry.isDir === true) {
            notify("文件夹请进入后选择文件下载")
            return
        }
        backend.downloadEntry(gridIndex)
    }

    function promptDeleteEntry() {
        if (gridIndex < 0 || gridIndex >= entries.length) {
            notify("请先选择一个文件")
            return
        }
        var entry = entries[gridIndex]
        showConfirm("deleteEntry", "删除确认",
                    "确定删除“" + String(entry.name) + "”吗？" + (entry.isDir ? "\n目录及其内容将被删除。" : ""),
                    "删除")
    }

    function showConfirm(kind, title, text, acceptLabel) {
        confirmKind = kind
        confirmTitle = title
        confirmText = text
        confirmAccept = acceptLabel || "确认"
        confirmIndex = 1
        focusArea = "confirm"
        forceActiveFocus()
    }

    function hideConfirm() {
        confirmKind = ""
        focusArea = (mode === "browser") ? "grid" : (mode === "servers" ? "servers" : mode)
        forceActiveFocus()
    }

    function acceptConfirm() {
        if (confirmKind === "deleteEntry") {
            var result = backend.deleteEntry(gridIndex)
            notify(String(result.message || ""))
        } else if (confirmKind === "deleteServer") {
            var removed = backend.removeServer(pendingServerId)
            notify(String(removed.message || ""))
            mode = "servers"
            focusArea = "servers"
        } else if (confirmKind === "overwrite") {
            backend.resolveConflict(conflictTransferId, true)
            mode = "transfers"
            focusArea = "transfers"
        }
        confirmKind = ""
        forceActiveFocus()
    }

    function cancelConfirm() {
        if (confirmKind === "overwrite")
            backend.resolveConflict(conflictTransferId, false)
        hideConfirm()
    }

    function executeTransferAction() {
        if (transferIndex < 0 || transferIndex >= transfers.length) return
        var t = transfers[transferIndex]
        var status = String(t.status || "")
        if (status === "running") {
            backend.cancelTransfer(String(t.id))
        } else if (status === "failed" || status === "canceled") {
            backend.retryTransfer(String(t.id))
        } else if (status === "conflict") {
            conflictTransferId = String(t.id)
            showConfirm("overwrite", "目标已存在", "是否覆盖“" + String(t.name) + "”？", "覆盖")
        }
    }

    // ---- 控制器入口 ---------------------------------------------------------
    function handleGamepadAction(action) {
        if (!active) return false

        if (confirmKind !== "") {
            if (action === "left" || action === "right" || action === "up" || action === "down") {
                confirmIndex = confirmIndex === 0 ? 1 : 0
                return true
            }
            if (action === "confirm") {
                if (confirmIndex === 0) acceptConfirm()
                else cancelConfirm()
                return true
            }
            if (action === "back") {
                cancelConfirm()
                return true
            }
            return true
        }

        if (mode === "form") return handleFormAction(action)
        if (mode === "picker") return handlePickerAction(action)
        if (mode === "transfers") return handleTransfersAction(action)
        if (mode === "browser") return handleBrowserAction(action)
        return handleServersAction(action)
    }

    function handleServersAction(action) {
        if (servers.length === 0) {
            if (action === "confirm") beginAddServer()
            if (action === "back") close()
            return true
        }
        if (action === "up") {
            if (focusArea === "serverActions") {
                serverActionIndex = (serverActionIndex - 1 + serverActions.length) % serverActions.length
            } else {
                serverIndex = (serverIndex - 1 + servers.length) % servers.length
            }
        } else if (action === "down") {
            if (focusArea === "serverActions") {
                serverActionIndex = (serverActionIndex + 1) % serverActions.length
            } else {
                serverIndex = (serverIndex + 1) % servers.length
            }
        } else if (action === "right") {
            focusArea = "serverActions"
        } else if (action === "left") {
            focusArea = "servers"
        } else if (action === "confirm") {
            if (focusArea === "servers") connectSelected()
            else executeServerAction()
        } else if (action === "back") {
            if (focusArea === "serverActions") focusArea = "servers"
            else close()
        }
        return true
    }

    function handleBrowserAction(action) {
        if (action === "right") {
            if (focusArea === "grid") {
                // 空目录没有任何格子可向右走；必须允许直接进入右侧操作栏，
                // 否则“上传文件/新建文件夹/传输队列”在空目录下永远不可达。
                if (entries.length === 0) {
                    focusArea = "rail"
                    railIndex = 0
                    return true
                }
                var col = gridIndex % columns
                if (col === columns - 1 || gridIndex === entries.length - 1) {
                    focusArea = "rail"
                    railIndex = 0
                } else if (gridIndex < entries.length - 1) {
                    gridIndex += 1
                }
            }
        } else if (action === "left") {
            if (focusArea === "rail") {
                focusArea = "grid"
                gridIndex = Math.max(0, Math.min(entries.length - 1, gridIndex))
            } else if (entries.length > 0 && gridIndex % columns > 0) {
                gridIndex -= 1
            }
        } else if (action === "up") {
            if (focusArea === "rail") {
                railIndex = (railIndex - 1 + railActions.length) % railActions.length
            } else if (gridIndex - columns >= 0) {
                gridIndex -= columns
            }
        } else if (action === "down") {
            if (focusArea === "rail") {
                railIndex = (railIndex + 1) % railActions.length
            } else if (gridIndex + columns < entries.length) {
                gridIndex += columns
            }
        } else if (action === "confirm") {
            if (focusArea === "rail") {
                executeRailAction()
            } else if (gridIndex >= 0 && gridIndex < entries.length) {
                var entry = entries[gridIndex]
                if (entry.isDir === true) {
                    backend.list(String(entry.path))
                    gridIndex = 0
                } else {
                    backend.downloadEntry(gridIndex)
                }
            }
        } else if (action === "back") {
            if (focusArea === "rail") {
                focusArea = "grid"
            } else if (currentPath !== "/" && currentPath !== "") {
                backend.goUp()
            } else {
                mode = "servers"
                focusArea = "servers"
            }
        }
        return true
    }

    function handleFormAction(action) {
        var maxField = 6   // 0..3 fields, 4 toggle, 5 save, 6 cancel
        if (action === "up") {
            formField = (formField - 1 + maxField + 1) % (maxField + 1)
        } else if (action === "down") {
            formField = (formField + 1) % (maxField + 1)
        } else if (action === "left" || action === "right") {
            if (formField === 4) selfSigned = !selfSigned
            else if (formField === 5) formField = 6
            else if (formField === 6) formField = 5
        } else if (action === "confirm") {
            if (formField === 0) nameField.openPanel(true)
            else if (formField === 1) urlField.openPanel(true)
            else if (formField === 2) userField.openPanel(true)
            else if (formField === 3) passwordField.openPanel(true)
            else if (formField === 4) selfSigned = !selfSigned
            else if (formField === 5) saveForm()
            else if (formField === 6) cancelForm()
        } else if (action === "back") {
            cancelForm()
        }
        return true
    }

    function cancelForm() {
        mode = "servers"
        focusArea = "servers"
        testMessage = ""
        forceActiveFocus()
    }

    function handlePickerAction(action) {
        if (action === "up") {
            if (pickerIndex - pickerColumns >= 0) pickerIndex -= pickerColumns
        } else if (action === "down") {
            if (pickerIndex + pickerColumns < pickerEntries.length) pickerIndex += pickerColumns
        } else if (action === "left") {
            if (pickerIndex % pickerColumns > 0) pickerIndex -= 1
        } else if (action === "right") {
            if (pickerIndex % pickerColumns < pickerColumns - 1
                    && pickerIndex + 1 < pickerEntries.length) pickerIndex += 1
        } else if (action === "confirm") {
            selectPickerEntry()
        } else if (action === "back") {
            mode = "browser"
            focusArea = "rail"
        }
        return true
    }

    function handleTransfersAction(action) {
        if (transfers.length === 0) {
            if (action === "back") { mode = "browser"; focusArea = "grid" }
            return true
        }
        if (action === "up") {
            transferIndex = (transferIndex - 1 + transfers.length) % transfers.length
        } else if (action === "down") {
            transferIndex = (transferIndex + 1) % transfers.length
        } else if (action === "confirm") {
            executeTransferAction()
        } else if (action === "back") {
            mode = "browser"
            focusArea = "grid"
        }
        return true
    }

    function handleBack() {
        if (!active) return false
        if (confirmKind !== "") { cancelConfirm(); return true }
        if (mode === "form") { cancelForm(); return true }
        if (mode === "picker" || mode === "transfers") {
            mode = "browser"
            focusArea = "grid"
            return true
        }
        if (mode === "browser") {
            if (focusArea === "rail") { focusArea = "grid"; return true }
            if (currentPath !== "/" && currentPath !== "") { backend.goUp(); return true }
            mode = "servers"
            focusArea = "servers"
            return true
        }
        close()
        return true
    }

    Keys.onPressed: function(event) {
        var handled = true
        if (event.key === Qt.Key_Up) handleGamepadAction("up")
        else if (event.key === Qt.Key_Down) handleGamepadAction("down")
        else if (event.key === Qt.Key_Left) handleGamepadAction("left")
        else if (event.key === Qt.Key_Right) handleGamepadAction("right")
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) handleGamepadAction("confirm")
        else if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) handleBack()
        else handled = false
        if (handled) event.accepted = true
    }

    // ---- 视觉 ---------------------------------------------------------------
    readonly property color bg: theme.paper
    readonly property color card: theme.paperCard
    readonly property color cardHover: theme.paperHover
    readonly property color ink: theme.ink
    readonly property color inkSecondary: theme.inkSecondary
    readonly property color inkMuted: theme.inkMuted
    readonly property color accent: theme.accentWarm
    readonly property color line: theme.hairline
    readonly property color focusColor: theme.focusWarm

    Rectangle {
        anchors.fill: parent
        color: panel.bg

        // 顶部栏
        Item {
            id: header
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: Math.round(78 * theme.uiScale)

            Rectangle {
                anchors.left: parent.left
                anchors.leftMargin: Math.round(36 * theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                width: Math.round(42 * theme.uiScale)
                height: width
                radius: width / 2
                color: panel.focusArea === "header" ? panel.cardHover : "transparent"
                border.width: 1
                border.color: panel.line
                LineGlyph {
                    anchors.centerIn: parent
                    width: Math.round(20 * theme.uiScale)
                    height: width
                    kind: "chevron-left"
                    stroke: panel.ink
                    strokeThickness: 1.8
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: panel.handleBack()
                }
            }

            Text {
                anchors.left: parent.left
                anchors.leftMargin: Math.round(96 * theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                text: "网络存储"
                font.family: theme.fontFamily
                font.pixelSize: Math.round(24 * theme.uiScale)
                font.weight: Font.DemiBold
                color: panel.ink
            }
            Text {
                anchors.left: parent.left
                anchors.leftMargin: Math.round(96 + 112 * theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                text: panel.mode === "browser"
                      ? ("· " + String(panel.currentServer.name || ""))
                      : "· WebDAV"
                font.family: theme.fontFamily
                font.pixelSize: Math.round(14 * theme.uiScale)
                color: panel.inkMuted
            }

            Text {
                anchors.right: parent.right
                anchors.rightMargin: Math.round(36 * theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                text: panel.statusText
                font.family: theme.fontFamily
                font.pixelSize: Math.round(13 * theme.uiScale)
                color: panel.busy ? panel.accent : panel.inkMuted
                elide: Text.ElideRight
                width: parent.width * 0.34
                horizontalAlignment: Text.AlignRight
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: panel.line
            }
        }

        // 主体
        Item {
            id: body
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: header.bottom
            anchors.bottom: footer.top
            anchors.leftMargin: Math.round(36 * theme.uiScale)
            anchors.rightMargin: Math.round(36 * theme.uiScale)
            anchors.topMargin: Math.round(18 * theme.uiScale)
            clip: true

            // ---------------- 服务器列表 ----------------
            Row {
                anchors.fill: parent
                visible: panel.mode === "servers"

                Item {
                    width: Math.round(parent.width * 0.48)
                    height: parent.height

                    Text {
                        id: serverTitle
                        text: panel.servers.length === 0 ? "还没有网络存储" : "已保存的服务器"
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(17 * theme.uiScale)
                        font.weight: Font.DemiBold
                        color: panel.ink
                    }
                    Text {
                        anchors.top: serverTitle.bottom
                        anchors.topMargin: Math.round(4 * theme.uiScale)
                        text: panel.servers.length === 0
                              ? "添加一个 WebDAV 服务器后即可浏览和传输文件。"
                              : "选择服务器后按确认键连接。"
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(13 * theme.uiScale)
                        color: panel.inkMuted
                    }

                    ListView {
                        id: serverList
                        anchors.top: serverTitle.bottom
                        anchors.topMargin: Math.round(44 * theme.uiScale)
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        clip: true
                        spacing: Math.round(10 * theme.uiScale)
                        model: panel.servers
                        currentIndex: panel.serverIndex
                        boundsBehavior: Flickable.StopAtBounds
                        onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)

                        delegate: Rectangle {
                            width: serverList.width
                            height: Math.round(78 * theme.uiScale)
                            radius: Math.round(theme.radiusMd * 1.2)
                            color: panel.focusArea === "servers" && index === panel.serverIndex
                                   ? panel.cardHover : panel.card
                            border.width: panel.focusArea === "servers" && index === panel.serverIndex
                                          ? Math.round(2 * theme.uiScale) : 1
                            border.color: panel.focusArea === "servers" && index === panel.serverIndex
                                          ? panel.focusColor : panel.line

                            Rectangle {
                                anchors.left: parent.left
                                anchors.leftMargin: Math.round(18 * theme.uiScale)
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.round(40 * theme.uiScale)
                                height: width
                                radius: width / 2
                                color: panel.bg
                                LineGlyph {
                                    anchors.centerIn: parent
                                    width: Math.round(20 * theme.uiScale)
                                    height: width
                                    kind: "cloud"
                                    stroke: panel.accent
                                }
                            }
                            Column {
                                anchors.left: parent.left
                                anchors.leftMargin: Math.round(72 * theme.uiScale)
                                anchors.right: parent.right
                                anchors.rightMargin: Math.round(18 * theme.uiScale)
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Math.round(3 * theme.uiScale)
                                Text {
                                    width: parent.width
                                    text: String(modelData.name || "")
                                    font.family: theme.fontFamily
                                    font.pixelSize: Math.round(16 * theme.uiScale)
                                    font.weight: Font.DemiBold
                                    color: panel.ink
                                    elide: Text.ElideRight
                                }
                                Text {
                                    width: parent.width
                                    text: String(modelData.url || "")
                                    font.family: theme.fontFamily
                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                    color: panel.inkMuted
                                    elide: Text.ElideRight
                                }
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    panel.serverIndex = index
                                    panel.focusArea = "servers"
                                    panel.connectSelected()
                                }
                            }
                        }
                    }

                    Text {
                        visible: panel.servers.length === 0
                        anchors.top: parent.top
                        anchors.topMargin: Math.round(150 * theme.uiScale)
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "＋"
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(44 * theme.uiScale)
                        color: panel.accent
                    }
                    Text {
                        visible: panel.servers.length === 0
                        anchors.top: parent.top
                        anchors.topMargin: Math.round(210 * theme.uiScale)
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "按确认键添加服务器"
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        color: panel.inkSecondary
                    }
                }

                Item {
                    width: Math.round(28 * theme.uiScale)
                    height: 1
                }

                // 服务器详情 / 操作
                Rectangle {
                    width: parent.width - Math.round(parent.width * 0.48) - Math.round(28 * theme.uiScale)
                    height: parent.height
                    radius: Math.round(theme.radiusMd * 1.4)
                    color: panel.card
                    border.width: 1
                    border.color: panel.line

                    Column {
                        anchors.fill: parent
                        anchors.margins: Math.round(26 * theme.uiScale)
                        spacing: Math.round(10 * theme.uiScale)
                        visible: panel.selectedServer !== null

                        Text {
                            width: parent.width
                            text: panel.selectedServer ? String(panel.selectedServer.name || "") : ""
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(22 * theme.uiScale)
                            font.weight: Font.DemiBold
                            color: panel.ink
                            elide: Text.ElideRight
                        }
                        Text {
                            width: parent.width
                            text: panel.selectedServer ? String(panel.selectedServer.url || "") : ""
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            color: panel.inkMuted
                            wrapMode: Text.WrapAnywhere
                        }
                        Text {
                            width: parent.width
                            text: panel.selectedServer
                                  ? ("账户：" + (String(panel.selectedServer.username || "").length > 0
                                               ? String(panel.selectedServer.username) : "匿名"))
                                  : ""
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            color: panel.inkSecondary
                        }
                        Text {
                            width: parent.width
                            visible: panel.testMessage.length > 0
                            text: panel.testMessage
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            color: panel.accent
                            wrapMode: Text.WordWrap
                        }

                        Rectangle {
                            width: parent.width
                            height: 1
                            color: panel.line
                        }

                        Repeater {
                            model: panel.serverActions
                            delegate: Rectangle {
                                width: parent.width
                                height: Math.round(50 * theme.uiScale)
                                radius: Math.round(theme.radiusSm * 1.2)
                                color: panel.focusArea === "serverActions" && index === panel.serverActionIndex
                                       ? panel.cardHover : "transparent"
                                border.width: panel.focusArea === "serverActions" && index === panel.serverActionIndex
                                              ? Math.round(2 * theme.uiScale) : 1
                                border.color: panel.focusArea === "serverActions" && index === panel.serverActionIndex
                                              ? panel.focusColor : panel.line

                                LineGlyph {
                                    anchors.left: parent.left
                                    anchors.leftMargin: Math.round(16 * theme.uiScale)
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: Math.round(18 * theme.uiScale)
                                    height: width
                                    kind: String(modelData.icon)
                                    stroke: index === 3 ? theme.dangerSoft : panel.ink
                                }
                                Text {
                                    anchors.left: parent.left
                                    anchors.leftMargin: Math.round(48 * theme.uiScale)
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: String(modelData.label)
                                    font.family: theme.fontFamily
                                    font.pixelSize: Math.round(15 * theme.uiScale)
                                    color: index === 3 ? theme.dangerSoft : panel.ink
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        panel.focusArea = "serverActions"
                                        panel.serverActionIndex = index
                                        panel.executeServerAction()
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: panel.selectedServer === null
                        text: "选择或添加一个 WebDAV 服务器"
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(15 * theme.uiScale)
                        color: panel.inkMuted
                    }
                }
            }

            // ---------------- 文件浏览器 ----------------
            Column {
                anchors.fill: parent
                visible: panel.mode === "browser"
                spacing: Math.round(12 * theme.uiScale)

                Rectangle {
                    width: parent.width
                    height: Math.round(46 * theme.uiScale)
                    radius: Math.round(theme.radiusSm)
                    color: panel.card
                    border.width: 1
                    border.color: panel.line

                    LineGlyph {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(14 * theme.uiScale)
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.round(18 * theme.uiScale)
                        height: width
                        kind: "folder"
                        stroke: panel.accent
                    }
                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(42 * theme.uiScale)
                        anchors.right: parent.right
                        anchors.rightMargin: Math.round(14 * theme.uiScale)
                        anchors.verticalCenter: parent.verticalCenter
                        text: panel.currentPath
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        color: panel.ink
                        elide: Text.ElideMiddle
                    }
                }

                Row {
                    width: parent.width
                    height: parent.height - Math.round(58 * theme.uiScale)
                    spacing: Math.round(14 * theme.uiScale)

                    Item {
                        width: parent.width - Math.round(210 * theme.uiScale) - parent.spacing
                        height: parent.height

                        GridView {
                            id: fileGrid
                            anchors.fill: parent
                            cellWidth: Math.max(1, width / panel.columns)
                            cellHeight: Math.round(cellWidth * 0.42)
                            clip: true
                            model: panel.entries
                            currentIndex: panel.gridIndex
                            boundsBehavior: Flickable.StopAtBounds
                            onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, GridView.Contain)

                            delegate: Rectangle {
                                width: fileGrid.cellWidth - Math.round(12 * theme.uiScale)
                                height: fileGrid.cellHeight - Math.round(12 * theme.uiScale)
                                radius: Math.round(theme.radiusMd)
                                color: panel.focusArea === "grid" && index === panel.gridIndex
                                       ? panel.cardHover : panel.card
                                border.width: panel.focusArea === "grid" && index === panel.gridIndex
                                              ? Math.round(2.5 * theme.uiScale) : 1
                                border.color: panel.focusArea === "grid" && index === panel.gridIndex
                                              ? panel.focusColor : panel.line

                                LineGlyph {
                                    anchors.left: parent.left
                                    anchors.leftMargin: Math.round(16 * theme.uiScale)
                                    anchors.top: parent.top
                                    anchors.topMargin: Math.round(14 * theme.uiScale)
                                    width: Math.round(26 * theme.uiScale)
                                    height: width
                                    kind: modelData.isDir ? "folder" : "file"
                                    stroke: modelData.isDir ? panel.accent : panel.inkSecondary
                                }
                                Text {
                                    anchors.left: parent.left
                                    anchors.leftMargin: Math.round(52 * theme.uiScale)
                                    anchors.right: parent.right
                                    anchors.rightMargin: Math.round(12 * theme.uiScale)
                                    anchors.top: parent.top
                                    anchors.topMargin: Math.round(16 * theme.uiScale)
                                    text: String(modelData.name || "")
                                    font.family: theme.fontFamily
                                    font.pixelSize: Math.round(14 * theme.uiScale)
                                    font.weight: Font.Medium
                                    color: panel.ink
                                    elide: Text.ElideMiddle
                                }
                                Text {
                                    anchors.left: parent.left
                                    anchors.leftMargin: Math.round(16 * theme.uiScale)
                                    anchors.right: parent.right
                                    anchors.rightMargin: Math.round(12 * theme.uiScale)
                                    anchors.bottom: parent.bottom
                                    anchors.bottomMargin: Math.round(12 * theme.uiScale)
                                    text: panel.backend ? panel.backend.entrySubtitle(modelData) : ""
                                    font.family: theme.fontFamily
                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                    color: panel.inkMuted
                                    elide: Text.ElideRight
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        panel.focusArea = "grid"
                                        panel.gridIndex = index
                                        if (modelData.isDir === true)
                                            panel.backend.list(String(modelData.path))
                                        else
                                            panel.backend.downloadEntry(index)
                                    }
                                }
                            }
                        }

                        Text {
                            anchors.centerIn: parent
                            visible: panel.entries.length === 0 && !panel.loading
                            text: "此目录为空\n按右侧“上传文件”添加内容"
                            horizontalAlignment: Text.AlignHCenter
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            color: panel.inkMuted
                        }
                        Text {
                            anchors.centerIn: parent
                            visible: panel.loading
                            text: "正在读取目录…"
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            color: panel.accent
                        }
                    }

                    // 操作栏
                    Rectangle {
                        width: Math.round(210 * theme.uiScale)
                        height: parent.height
                        radius: Math.round(theme.radiusMd * 1.2)
                        color: panel.card
                        border.width: 1
                        border.color: panel.line

                        Column {
                            anchors.fill: parent
                            anchors.margins: Math.round(12 * theme.uiScale)
                            spacing: Math.round(6 * theme.uiScale)

                            Repeater {
                                model: panel.railActions
                                delegate: Rectangle {
                                    width: parent.width
                                    height: Math.round(42 * theme.uiScale)
                                    radius: Math.round(theme.radiusSm)
                                    color: panel.focusArea === "rail" && index === panel.railIndex
                                           ? panel.cardHover : "transparent"
                                    border.width: panel.focusArea === "rail" && index === panel.railIndex
                                                  ? Math.round(2 * theme.uiScale) : 0
                                    border.color: panel.focusColor

                                    LineGlyph {
                                        anchors.left: parent.left
                                        anchors.leftMargin: Math.round(12 * theme.uiScale)
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: Math.round(17 * theme.uiScale)
                                        height: width
                                        kind: String(modelData.icon)
                                        stroke: (index === 5) ? theme.dangerSoft : panel.ink
                                    }
                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: Math.round(40 * theme.uiScale)
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: String(modelData.label)
                                        font.family: theme.fontFamily
                                        font.pixelSize: Math.round(13 * theme.uiScale)
                                        color: (index === 5) ? theme.dangerSoft : panel.ink
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            panel.focusArea = "rail"
                                            panel.railIndex = index
                                            panel.executeRailAction()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ---------------- 服务器表单 ----------------
            Item {
                anchors.fill: parent
                visible: panel.mode === "form"

                Rectangle {
                    anchors.centerIn: parent
                    width: Math.round(760 * theme.uiScale)
                    height: Math.round(560 * theme.uiScale)
                    radius: Math.round(theme.radiusMd * 1.5)
                    color: panel.card
                    border.width: 1
                    border.color: panel.line

                    Column {
                        anchors.fill: parent
                        anchors.margins: Math.round(30 * theme.uiScale)
                        spacing: Math.round(10 * theme.uiScale)

                        Text {
                            text: String(panel.formData.id || "").length > 0 ? "编辑 WebDAV 服务器" : "添加 WebDAV 服务器"
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(20 * theme.uiScale)
                            font.weight: Font.DemiBold
                            color: panel.ink
                        }

                        Item {
                            width: parent.width
                            height: Math.round(64 * theme.uiScale)
                            Text {
                                text: "名称（可选）"
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                color: panel.inkMuted
                            }
                            AetherisTextField {
                                id: nameField
                                anchors.top: parent.top
                                anchors.topMargin: Math.round(18 * theme.uiScale)
                                width: parent.width
                                height: Math.round(46 * theme.uiScale)
                                theme: panel.theme
                                inputService: panel.inputService
                                title: "服务器名称"
                                hint: "例如：NAS 存储"
                            }
                            Rectangle {
                                anchors.fill: nameField
                                color: "transparent"
                                radius: Math.round(theme.radiusSm * 1.2)
                                border.width: panel.focusArea === "form" && panel.formField === 0
                                              ? Math.round(2 * theme.uiScale) : 0
                                border.color: panel.focusColor
                            }
                            MouseArea {
                                anchors.fill: nameField
                                onClicked: {
                                    panel.focusArea = "form"
                                    panel.formField = 0
                                    nameField.openPanel(true)
                                }
                            }
                        }

                        Item {
                            width: parent.width
                            height: Math.round(64 * theme.uiScale)
                            Text {
                                text: "服务器地址"
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                color: panel.inkMuted
                            }
                            AetherisTextField {
                                id: urlField
                                anchors.top: parent.top
                                anchors.topMargin: Math.round(18 * theme.uiScale)
                                width: parent.width
                                height: Math.round(46 * theme.uiScale)
                                theme: panel.theme
                                inputService: panel.inputService
                                title: "WebDAV 地址"
                                hint: "https://example.com/dav"
                            }
                            Rectangle {
                                anchors.fill: urlField
                                color: "transparent"
                                radius: Math.round(theme.radiusSm * 1.2)
                                border.width: panel.focusArea === "form" && panel.formField === 1
                                              ? Math.round(2 * theme.uiScale) : 0
                                border.color: panel.focusColor
                            }
                            MouseArea {
                                anchors.fill: urlField
                                onClicked: {
                                    panel.focusArea = "form"
                                    panel.formField = 1
                                    urlField.openPanel(true)
                                }
                            }
                        }

                        Item {
                            width: parent.width
                            height: Math.round(64 * theme.uiScale)
                            Text {
                                text: "用户名"
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                color: panel.inkMuted
                            }
                            AetherisTextField {
                                id: userField
                                anchors.top: parent.top
                                anchors.topMargin: Math.round(18 * theme.uiScale)
                                width: parent.width
                                height: Math.round(46 * theme.uiScale)
                                theme: panel.theme
                                inputService: panel.inputService
                                title: "用户名"
                                hint: "留空表示匿名"
                            }
                            Rectangle {
                                anchors.fill: userField
                                color: "transparent"
                                radius: Math.round(theme.radiusSm * 1.2)
                                border.width: panel.focusArea === "form" && panel.formField === 2
                                              ? Math.round(2 * theme.uiScale) : 0
                                border.color: panel.focusColor
                            }
                            MouseArea {
                                anchors.fill: userField
                                onClicked: {
                                    panel.focusArea = "form"
                                    panel.formField = 2
                                    userField.openPanel(true)
                                }
                            }
                        }

                        Item {
                            width: parent.width
                            height: Math.round(64 * theme.uiScale)
                            Text {
                                text: "密码"
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                color: panel.inkMuted
                            }
                            AetherisTextField {
                                id: passwordField
                                anchors.top: parent.top
                                anchors.topMargin: Math.round(18 * theme.uiScale)
                                width: parent.width
                                height: Math.round(46 * theme.uiScale)
                                theme: panel.theme
                                inputService: panel.inputService
                                title: "密码"
                                hint: "留空表示不修改已保存密码"
                                masked: true
                            }
                            Rectangle {
                                anchors.fill: passwordField
                                color: "transparent"
                                radius: Math.round(theme.radiusSm * 1.2)
                                border.width: panel.focusArea === "form" && panel.formField === 3
                                              ? Math.round(2 * theme.uiScale) : 0
                                border.color: panel.focusColor
                            }
                            MouseArea {
                                anchors.fill: passwordField
                                onClicked: {
                                    panel.focusArea = "form"
                                    panel.formField = 3
                                    passwordField.openPanel(true)
                                }
                            }
                        }

                        Rectangle {
                            width: parent.width
                            height: Math.round(44 * theme.uiScale)
                            radius: Math.round(theme.radiusSm)
                            color: panel.focusArea === "form" && panel.formField === 4
                                   ? panel.cardHover : "transparent"
                            border.width: panel.focusArea === "form" && panel.formField === 4
                                          ? Math.round(2 * theme.uiScale) : 1
                            border.color: panel.focusArea === "form" && panel.formField === 4
                                          ? panel.focusColor : panel.line
                            Text {
                                anchors.left: parent.left
                                anchors.leftMargin: Math.round(14 * theme.uiScale)
                                anchors.verticalCenter: parent.verticalCenter
                                text: "允许自签名 / 不受信任证书"
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(13 * theme.uiScale)
                                color: panel.ink
                            }
                            Text {
                                anchors.right: parent.right
                                anchors.rightMargin: Math.round(16 * theme.uiScale)
                                anchors.verticalCenter: parent.verticalCenter
                                text: panel.selfSigned ? "已开启" : "关闭"
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(13 * theme.uiScale)
                                color: panel.selfSigned ? theme.warningSoft : panel.inkMuted
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    panel.focusArea = "form"
                                    panel.formField = 4
                                    panel.selfSigned = !panel.selfSigned
                                }
                            }
                        }

                        Row {
                            width: parent.width
                            height: Math.round(48 * theme.uiScale)
                            spacing: Math.round(12 * theme.uiScale)

                            Repeater {
                                model: [
                                    { label: "保存", key: "save" },
                                    { label: "取消", key: "cancel" }
                                ]
                                delegate: Rectangle {
                                    width: (parent.width - parent.spacing) / 2
                                    height: parent.height
                                    radius: Math.round(theme.radiusSm)
                                    color: panel.focusArea === "form" && panel.formField === (index + 5)
                                           ? panel.cardHover : panel.bg
                                    border.width: panel.focusArea === "form" && panel.formField === (index + 5)
                                                  ? Math.round(2 * theme.uiScale) : 1
                                    border.color: panel.focusArea === "form" && panel.formField === (index + 5)
                                                  ? panel.focusColor : panel.line
                                    Text {
                                        anchors.centerIn: parent
                                        text: String(modelData.label)
                                        font.family: theme.fontFamily
                                        font.pixelSize: Math.round(14 * theme.uiScale)
                                        font.weight: Font.Medium
                                        color: index === 0 ? panel.accent : panel.ink
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            panel.focusArea = "form"
                                            panel.formField = index + 5
                                            if (index === 0) panel.saveForm()
                                            else panel.cancelForm()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ---------------- 本地文件选择器 ----------------
            Column {
                anchors.fill: parent
                visible: panel.mode === "picker"
                spacing: Math.round(12 * theme.uiScale)

                Text {
                    text: "选择要上传的文件 · " + panel.pickerDir
                    font.family: theme.fontFamily
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    color: panel.inkMuted
                    elide: Text.ElideMiddle
                    width: parent.width
                }

                GridView {
                    id: pickerGrid
                    width: parent.width
                    height: parent.height - Math.round(28 * theme.uiScale)
                    cellWidth: width / panel.pickerColumns
                    cellHeight: Math.round(cellWidth * 0.30)
                    clip: true
                    model: panel.pickerEntries
                    currentIndex: panel.pickerIndex
                    boundsBehavior: Flickable.StopAtBounds
                    onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, GridView.Contain)

                    delegate: Rectangle {
                        width: pickerGrid.cellWidth - Math.round(12 * theme.uiScale)
                        height: pickerGrid.cellHeight - Math.round(12 * theme.uiScale)
                        radius: Math.round(theme.radiusMd)
                        color: panel.focusArea === "picker" && index === panel.pickerIndex
                               ? panel.cardHover : panel.card
                        border.width: panel.focusArea === "picker" && index === panel.pickerIndex
                                      ? Math.round(2.5 * theme.uiScale) : 1
                        border.color: panel.focusArea === "picker" && index === panel.pickerIndex
                                      ? panel.focusColor : panel.line

                        LineGlyph {
                            anchors.left: parent.left
                            anchors.leftMargin: Math.round(14 * theme.uiScale)
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.round(22 * theme.uiScale)
                            height: width
                            kind: modelData.isDir ? "folder" : "file"
                            stroke: modelData.isDir ? panel.accent : panel.inkSecondary
                        }
                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: Math.round(46 * theme.uiScale)
                            anchors.right: parent.right
                            anchors.rightMargin: Math.round(10 * theme.uiScale)
                            anchors.verticalCenter: parent.verticalCenter
                            text: String(modelData.name || "")
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            elide: Text.ElideMiddle
                            color: panel.ink
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                panel.focusArea = "picker"
                                panel.pickerIndex = index
                                panel.selectPickerEntry()
                            }
                        }
                    }
                }
            }

            // ---------------- 传输队列 ----------------
            Column {
                anchors.fill: parent
                visible: panel.mode === "transfers"
                spacing: Math.round(10 * theme.uiScale)

                Row {
                    width: parent.width
                    height: Math.round(36 * theme.uiScale)
                    Text {
                        text: "传输队列"
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(17 * theme.uiScale)
                        font.weight: Font.DemiBold
                        color: panel.ink
                    }
                    Item { width: parent.width - 260 * theme.uiScale; height: 1 }
                    Rectangle {
                        width: Math.round(150 * theme.uiScale)
                        height: Math.round(32 * theme.uiScale)
                        radius: Math.round(theme.radiusSm)
                        color: panel.card
                        border.width: 1
                        border.color: panel.line
                        Text {
                            anchors.centerIn: parent
                            text: "清除已完成"
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(12 * theme.uiScale)
                            color: panel.inkSecondary
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: panel.backend.clearFinishedTransfers()
                        }
                    }
                }

                ListView {
                    id: transferList
                    width: parent.width
                    height: parent.height - Math.round(46 * theme.uiScale)
                    clip: true
                    spacing: Math.round(8 * theme.uiScale)
                    model: panel.transfers
                    currentIndex: panel.transferIndex
                    boundsBehavior: Flickable.StopAtBounds
                    onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)

                    delegate: Rectangle {
                        width: transferList.width
                        height: Math.round(72 * theme.uiScale)
                        radius: Math.round(theme.radiusMd)
                        color: panel.focusArea === "transfers" && index === panel.transferIndex
                               ? panel.cardHover : panel.card
                        border.width: panel.focusArea === "transfers" && index === panel.transferIndex
                                      ? Math.round(2 * theme.uiScale) : 1
                        border.color: panel.focusArea === "transfers" && index === panel.transferIndex
                                      ? panel.focusColor : panel.line

                        LineGlyph {
                            anchors.left: parent.left
                            anchors.leftMargin: Math.round(16 * theme.uiScale)
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.round(22 * theme.uiScale)
                            height: width
                            kind: modelData.direction === "upload" ? "cloud" : "download"
                            stroke: panel.accent
                        }
                        Column {
                            anchors.left: parent.left
                            anchors.leftMargin: Math.round(52 * theme.uiScale)
                            anchors.right: parent.right
                            anchors.rightMargin: Math.round(16 * theme.uiScale)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Math.round(5 * theme.uiScale)
                            Text {
                                width: parent.width
                                text: String(modelData.name || "")
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(14 * theme.uiScale)
                                color: panel.ink
                                elide: Text.ElideMiddle
                            }
                            Rectangle {
                                width: parent.width
                                height: Math.round(5 * theme.uiScale)
                                radius: height / 2
                                color: panel.bg
                                Rectangle {
                                    width: parent.width * (modelData.total > 0
                                                           ? Math.max(0, Math.min(1, modelData.bytes / modelData.total))
                                                           : (modelData.status === "done" ? 1 : 0))
                                    height: parent.height
                                    radius: parent.radius
                                    color: modelData.status === "failed" ? theme.dangerSoft
                                           : (modelData.status === "done" ? theme.successSoft : panel.accent)
                                }
                            }
                            Text {
                                width: parent.width
                                text: String(modelData.message || "") + " · "
                                      + (panel.backend ? panel.backend.formatSize(modelData.bytes) : "")
                                      + (modelData.total > 0 ? (" / " + panel.backend.formatSize(modelData.total)) : "")
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                color: panel.inkMuted
                                elide: Text.ElideRight
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                panel.focusArea = "transfers"
                                panel.transferIndex = index
                                panel.executeTransferAction()
                            }
                        }
                    }
                }

                Text {
                    visible: panel.transfers.length === 0
                    width: parent.width
                    height: Math.round(80 * theme.uiScale)
                    text: "暂无传输任务"
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    font.family: theme.fontFamily
                    font.pixelSize: Math.round(14 * theme.uiScale)
                    color: panel.inkMuted
                }
            }
        }

        // 底部提示
        Item {
            id: footer
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Math.round(44 * theme.uiScale)

            Text {
                anchors.centerIn: parent
                text: panel.confirmKind !== ""
                      ? "◀ ▶ 选择    OK 确认    返回 取消"
                      : "方向键 选择    OK 进入/执行    返回 上一级"
                font.family: theme.fontFamily
                font.pixelSize: Math.round(12 * theme.uiScale)
                color: panel.inkMuted
            }
        }

        // 确认弹窗
        Rectangle {
            anchors.fill: parent
            visible: panel.confirmKind !== ""
            color: Qt.rgba(0.16, 0.14, 0.12, 0.55)
            z: 50

            Rectangle {
                anchors.centerIn: parent
                width: Math.round(520 * theme.uiScale)
                height: Math.round(250 * theme.uiScale)
                radius: Math.round(theme.radiusMd * 1.4)
                color: panel.card
                border.width: 1
                border.color: panel.line

                Column {
                    anchors.fill: parent
                    anchors.margins: Math.round(28 * theme.uiScale)
                    spacing: Math.round(12 * theme.uiScale)

                    Text {
                        text: panel.confirmTitle
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(19 * theme.uiScale)
                        font.weight: Font.DemiBold
                        color: panel.ink
                    }
                    Text {
                        width: parent.width
                        text: panel.confirmText
                        wrapMode: Text.WordWrap
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(13 * theme.uiScale)
                        color: panel.inkSecondary
                    }
                    Item { width: 1; height: Math.round(10 * theme.uiScale) }
                    Row {
                        width: parent.width
                        height: Math.round(46 * theme.uiScale)
                        spacing: Math.round(12 * theme.uiScale)
                        Repeater {
                            model: [
                                { label: panel.confirmAccept, value: 0 },
                                { label: "取消", value: 1 }
                            ]
                            delegate: Rectangle {
                                width: (parent.width - parent.spacing) / 2
                                height: parent.height
                                radius: Math.round(theme.radiusSm)
                                color: panel.confirmIndex === modelData.value ? panel.cardHover : panel.bg
                                border.width: panel.confirmIndex === modelData.value
                                              ? Math.round(2 * theme.uiScale) : 1
                                border.color: panel.confirmIndex === modelData.value
                                              ? panel.focusColor : panel.line
                                Text {
                                    anchors.centerIn: parent
                                    text: String(modelData.label)
                                    font.family: theme.fontFamily
                                    font.pixelSize: Math.round(14 * theme.uiScale)
                                    color: modelData.value === 0 ? theme.dangerSoft : panel.ink
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        panel.confirmIndex = modelData.value
                                        if (modelData.value === 0) panel.acceptConfirm()
                                        else panel.cancelConfirm()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Toast
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: footer.top
            anchors.bottomMargin: Math.round(10 * theme.uiScale)
            width: Math.min(parent.width * 0.7, toastLabel.implicitWidth + Math.round(44 * theme.uiScale))
            height: Math.round(38 * theme.uiScale)
            radius: height / 2
            color: panel.ink
            opacity: panel.toastText.length > 0 ? 0.94 : 0
            visible: opacity > 0

            Text {
                id: toastLabel
                anchors.centerIn: parent
                text: panel.toastText
                font.family: theme.fontFamily
                font.pixelSize: Math.round(12 * theme.uiScale)
                color: panel.bg
            }
        }

        Timer {
            id: toastTimer
            interval: 3200
            onTriggered: panel.toastText = ""
        }
    }

    // 隐藏的输入承载对象：新建目录使用统一大屏输入面板
    TextInput {
        id: folderInput
        visible: false
        width: 1
        height: 1
    }
}
