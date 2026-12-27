import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 内置终端 (TerminalPage)
// =============================================================================
// 视觉与交互基准完全对齐 MusicPage：
// - 纯 Rust 后端 (aetheris-terminal-daemon) 负责 PTY 与 ANSI/VT100 解析
// - 默认以当前普通用户身份运行登录 shell，涉及 pacman 等提权命令显式确认后走 sudo
// - 名称「终端」旁不放任何图标
// - 所有操作指示统一只在底部 ActionBar 呈现
// =============================================================================

FocusScope {
    id: terminalPage

    required property Theme theme
    property var focusManager: null
    property var inputService: null
    property var systemService: null
    property var currentTime: new Date()

    signal backRequested()
    signal toastRequested(string msg)
    signal textInputModeChanged(bool active)

    function requestPageFocus(item) {
        if (!item) return false
        if (focusManager) return focusManager.requestPageFocus(item)
        item.forceActiveFocus()
        return true
    }

    // -------------------------------------------------------------------------
    // 主题令牌（与 MusicPage 完全同源）
    // -------------------------------------------------------------------------
    readonly property color bgBase: theme.paper
    readonly property color bgElevated: theme.paperElevated
    readonly property color surface: theme.paperCard
    readonly property color sunken: theme.paperSunken
    readonly property color lineSubtle: theme.hairline
    readonly property color lineStrong: theme.hairlineStrong
    readonly property color ink: theme.ink
    readonly property color inkSecondary: theme.inkSecondary
    readonly property color inkMuted: theme.inkMuted
    readonly property color accent: theme.accentWarm
    readonly property color danger: theme.dangerSoft
    readonly property color focusBorder: theme.focusInk
    readonly property color focusFill: theme.focusSurface
    readonly property string fontMain: theme.fontFamily
    readonly property string fontMono: theme.fontMono

    // -------------------------------------------------------------------------
    // 状态与焦点分区: sidebar | output | softkeys | prompt | confirm
    // -------------------------------------------------------------------------
    property string activeSection: "sidebar"
    property int selectedCommandIndex: 0
    property int selectedSoftKeyIndex: 0
    property int fontSizeStep: 0 // -2 .. +6
    readonly property int monoPixelSize: Math.max(12, Math.min(30, theme.scale.font(14 + fontSizeStep * 2)))
    readonly property real lineHeightPx: Math.round(monoPixelSize * 1.45)

    property bool promptOpen: false
    property string promptTitle: ""
    property string promptHint: ""
    property string promptValue: ""
    property var pendingCommand: null

    property bool confirmOpen: false
    property string confirmTitle: ""
    property string confirmCommandText: ""
    property string confirmNotice: ""
    property int confirmFocusIndex: 1 // 默认聚焦「取消」防误触

    property bool inputOpen: false
    readonly property bool overlayOpen: promptOpen || confirmOpen
    onOverlayOpenChanged: textInputModeChanged(overlayOpen)

    // 快捷软件维护命令（纯中文可读名称）
    readonly property var quickCommands: [
        { id: "sync",      title: "同步仓库索引", cmd: "sudo pacman -Sy",            needsArg: false, needsConfirm: true,  notice: "将向软件仓库同步最新索引，需要输入用户密码。" },
        { id: "search",    title: "搜索软件包",   cmd: "pacman -Ss ",                needsArg: true,  needsConfirm: false, argTitle: "搜索软件包", argHint: "输入软件名称或关键词" },
        { id: "install",   title: "安装软件包",   cmd: "sudo pacman -S ",            needsArg: true,  needsConfirm: true,  argTitle: "安装软件包", argHint: "输入要安装的软件包名称", notice: "将使用 pacman 安装该软件包，执行过程中可能需要输入用户密码。" },
        { id: "upgrade",   title: "更新系统",     cmd: "sudo pacman -Syu",           needsArg: false, needsConfirm: true,  notice: "将更新系统软件包，建议确认网络稳定与磁盘空间充足。" },
        { id: "remove",    title: "卸载软件包",   cmd: "sudo pacman -Rns ",          needsArg: true,  needsConfirm: true,  argTitle: "卸载软件包", argHint: "输入要卸载的软件包名称", notice: "将卸载指定软件包及不再需要的依赖，请确认名称无误。" },
        { id: "installed", title: "查看已安装",   cmd: "pacman -Qe | head -n 60",    needsArg: false, needsConfirm: false },
        { id: "clean",     title: "清理包缓存",   cmd: "sudo pacman -Sc",            needsArg: false, needsConfirm: true,  notice: "将清理旧版安装包缓存以释放空间。" },
        { id: "logs",      title: "查看系统日志", cmd: "journalctl --user -n 50 --no-pager", needsArg: false, needsConfirm: false }
    ]

    readonly property var softKeys: [
        { id: "keyboard", label: "键盘" },
        { id: "tab",      label: "Tab" },
        { id: "esc",      label: "Esc" },
        { id: "ctrlc",    label: "Ctrl+C" },
        { id: "enter",    label: "Enter" },
        { id: "bs",       label: "退格" },
        { id: "up",       label: "↑" },
        { id: "down",     label: "↓" },
        { id: "clear",    label: "清屏" },
        { id: "paste",    label: "粘贴" },
        { id: "fontDec",  label: "字号-" },
        { id: "fontInc",  label: "字号+" }
    ]

    // 底部 ActionBar（全系统唯一操作指示）
    readonly property var actionBarActions: {
        if (confirmOpen) {
            return [
                { id: "confirm", label: "执行", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "取消", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (promptOpen) {
            return [
                { id: "confirm", label: "下一步", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "取消", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        return [
            { id: "move", label: activeSection === "output" ? "滚动输出" : "移动", gamepad: "LS", remote: "DPAD", enabled: true },
            { id: "confirm", label: activeSection === "sidebar" ? "选择命令" : (activeSection === "softkeys" ? "触发按键" : "软键盘"), gamepad: "A", remote: "OK", enabled: true },
            { id: "keyboard", label: "软键盘", gamepad: "Y", remote: "", enabled: true },
            { id: "commands", label: "快捷命令", gamepad: "X", remote: "MENU", enabled: true },
            { id: "back", label: "返回", gamepad: "B", remote: "BACK", enabled: true }
        ]
    }

    // ANSI 16 色低饱和映射（适应明暗双主题）
    function ansiFgColor(code) {
        if (!code || code === 0) return terminalPage.ink
        if (code >= 0x01000000) {
            var r = ((code >> 16) & 0xFF) / 255.0
            var g = ((code >> 8) & 0xFF) / 255.0
            var b = (code & 0xFF) / 255.0
            return Qt.rgba(r, g, b, 1.0)
        }
        var dark = theme.isDarkMode
        var p16 = dark ? [
            "#2B2824", "#C26D64", "#7E9C74", "#B8995C",
            "#6D8FAF", "#9E7EA8", "#6EA0A0", "#D5CEC2",
            "#6E675D", "#D68278", "#94B38A", "#CFAF6E",
            "#84A5C7", "#B594BF", "#85B8B8", "#ECE7DD"
        ] : [
            "#2E2A24", "#A6564D", "#587654", "#9C7C3F",
            "#426A8C", "#7C5E87", "#487B7B", "#625B51",
            "#7D7468", "#B65F55", "#61835B", "#A9843D",
            "#4D779B", "#8D6D98", "#508A8A", "#23201B"
        ]
        if (code >= 1 && code <= 16)
            return p16[code - 1]
        var idx = code - 17
        if (idx >= 0 && idx < 16) return p16[idx]
        if (idx >= 16 && idx < 232) {
            var n = idx - 16
            var cr = Math.floor(n / 36) / 5.0
            var cg = (Math.floor(n / 6) % 6) / 5.0
            var cb = (n % 6) / 5.0
            return Qt.rgba(cr, cg, cb, 1.0)
        }
        if (idx >= 232 && idx <= 255) {
            var gray = (idx - 232) / 23.0
            return Qt.rgba(gray, gray, gray, 1.0)
        }
        return terminalPage.ink
    }

    function escapeHtml(s) {
        return String(s || "")
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;")
    }

    function renderLineHtml(spans) {
        if (!spans || spans.length === 0) return " "
        var out = ""
        for (var i = 0; i < spans.length; ++i) {
            var sp = spans[i]
            if (!sp || !sp.text) continue
            var text = escapeHtml(sp.text).replace(/ /g, "&nbsp;")
            var fg = ansiFgColor(sp.fg)
            var style = "color:" + fg + ";"
            if (sp.bold) style += "font-weight:600;"
            if (sp.italic) style += "font-style:italic;"
            if (sp.underline) style += "text-decoration:underline;"
            out += "<span style=\"" + style + "\">" + text + "</span>"
        }
        return out.length > 0 ? out : " "
    }

    // 纯 Rust PTY 会话（随 Loader 销毁立即释放进程与 FD；纯 QML 预览环境安全降级）
    property var session: null
    readonly property bool terminalReady: session !== null && session !== undefined

    QtObject {
        id: stubSession
        property bool running: false
        property int childPid: -1
        property string currentUser: "user"
        property string title: "终端"
        property int cols: 80
        property int rows: 24
        property int cursorRow: 0
        property int cursorCol: 0
        property bool cursorVisible: false
        property int scrollOffset: 0
        property int maxScroll: 0
        property bool altScreen: false
        property var lines: []
        property var plainLines: []
        function start(c, r) {}
        function stop() {}
        function sendText(t) {}
        function sendKey(k) {}
        function sendSignal(s) {}
        function resize(c, r) {}
        function scrollBy(d) {}
        function scrollToBottom() {}
        function requestSnapshot() {}
    }

    readonly property var activeSession: session ? session : stubSession

    function ensureSession() {
        if (session) return session
        if (typeof NativeTerminalAvailable !== "undefined" && NativeTerminalAvailable) {
            try {
                var obj = Qt.createQmlObject(
                    'import QtQuick\nimport Aetheris.Terminal 1.0\nTerminalSession {}',
                    terminalPage, "TerminalSessionInstance")
                if (obj) {
                    obj.errorOccurred.connect(function(msg) {
                        terminalPage.toastRequested(msg)
                    })
                    obj.sessionExited.connect(function(code) {
                        if (code !== 0)
                            terminalPage.toastRequested("终端会话已退出 (" + code + ")")
                    })
                    session = obj
                    return obj
                }
            } catch (e) {
                console.warn("[Aetheris Terminal] 创建会话失败:", e)
            }
        }
        return stubSession
    }

    TextInput {
        id: commandInputBuffer
        width: 1
        height: 1
        visible: false
        focus: false
    }

    TextInput {
        id: pasteBuffer
        width: 1
        height: 1
        visible: false
        focus: false
    }

    function computeTermSize() {
        var availW = Math.max(240, outputFrame.width - theme.scale.w(28))
        var availH = Math.max(120, outputFrame.height - theme.scale.h(24))
        var charW = Math.max(6.0, monoPixelSize * 0.56)
        var cols = Math.max(40, Math.min(180, Math.floor(availW / charW)))
        var rows = Math.max(10, Math.min(80, Math.floor(availH / lineHeightPx)))
        return { cols: cols, rows: rows }
    }

    function syncPtySize() {
        var sz = computeTermSize()
        activeSession.resize(sz.cols, sz.rows)
    }

    onFontSizeStepChanged: Qt.callLater(syncPtySize)

    Component.onCompleted: {
        var s = ensureSession()
        var sz = computeTermSize()
        s.start(sz.cols, sz.rows)
    }

    Component.onDestruction: {
        if (session) {
            session.stop()
            session.destroy()
            session = null
        }
    }

    function focusDefaultFocus() {
        requestPageFocus(terminalPage)
    }

    function captureFocusContext() {
        return {
            section: activeSection,
            commandIndex: selectedCommandIndex,
            softKeyIndex: selectedSoftKeyIndex
        }
    }

    function restoreFocusContext(ctx) {
        if (ctx && typeof ctx === "object") {
            if (typeof ctx.section === "string") activeSection = ctx.section
            if (typeof ctx.commandIndex === "number") selectedCommandIndex = ctx.commandIndex
            if (typeof ctx.softKeyIndex === "number") selectedSoftKeyIndex = ctx.softKeyIndex
        }
        requestPageFocus(terminalPage)
    }

    function openVirtualKeyboard() {
        if (!inputService) {
            toastRequested("软键盘服务不可用")
            return
        }
        commandInputBuffer.text = ""
        commandInputBuffer.cursorPosition = 0
        inputService.requestInput(commandInputBuffer, {
            title: "输入终端命令或密码",
            hint: "确认后将发送至当前终端会话",
            tone: theme.isDarkMode ? "dark" : "light",
            showKeyboard: true,
            logValue: false,
            accepted: function() {
                var val = String(commandInputBuffer.text || "")
                if (val.length > 0)
                    activeSession.sendText(val + "\r")
            }
        })
    }

    function triggerQuickCommand(item) {
        if (!item) return
        if (item.needsArg) {
            pendingCommand = item
            promptTitle = item.argTitle || item.title
            promptHint = item.argHint || "请输入参数"
            promptValue = ""
            promptOpen = true
            Qt.callLater(function() { promptInput.forceActiveFocus() })
            return
        }
        if (item.needsConfirm) {
            confirmTitle = item.title
            confirmCommandText = item.cmd
            confirmNotice = item.notice || "请确认是否将此命令填入并执行。"
            confirmFocusIndex = 1
            confirmOpen = true
            requestPageFocus(terminalPage)
            return
        }
        // 非破坏性只读命令：直接填入并执行
        activeSession.sendText(item.cmd + "\r")
        activeSection = "output"
    }

    function submitPrompt() {
        var arg = String(promptValue || "").trim()
        var item = pendingCommand
        promptOpen = false
        pendingCommand = null
        if (!item) return
        if (arg.length === 0) {
            toastRequested("未输入参数，已取消")
            requestPageFocus(terminalPage)
            return
        }
        var fullCmd = item.cmd + arg
        if (item.needsConfirm) {
            confirmTitle = item.title
            confirmCommandText = fullCmd
            confirmNotice = item.notice || "请确认后执行。"
            confirmFocusIndex = 1
            confirmOpen = true
        } else {
            // 搜索类命令直接填入并执行
            activeSession.sendText(fullCmd + "\r")
            activeSection = "output"
        }
        requestPageFocus(terminalPage)
    }

    function executeConfirmedCommand() {
        var cmd = confirmCommandText
        confirmOpen = false
        confirmCommandText = ""
        if (cmd.length > 0) {
            activeSession.sendText(cmd + "\r")
            activeSection = "output"
        }
        requestPageFocus(terminalPage)
    }

    function triggerSoftKey(id) {
        if (id === "keyboard") openVirtualKeyboard()
        else if (id === "tab") activeSession.sendKey("TAB")
        else if (id === "esc") activeSession.sendKey("ESC")
        else if (id === "ctrlc") activeSession.sendKey("CTRL+C")
        else if (id === "enter") activeSession.sendKey("ENTER")
        else if (id === "bs") activeSession.sendKey("BACKSPACE")
        else if (id === "up") activeSession.sendKey("UP")
        else if (id === "down") activeSession.sendKey("DOWN")
        else if (id === "clear") activeSession.sendKey("CTRL+L")
        else if (id === "paste") {
            pasteBuffer.text = ""
            pasteBuffer.paste()
            if (pasteBuffer.text.length > 0)
                activeSession.sendText(pasteBuffer.text)
            else
                toastRequested("剪贴板为空")
        } else if (id === "fontDec") {
            fontSizeStep = Math.max(-2, fontSizeStep - 1)
        } else if (id === "fontInc") {
            fontSizeStep = Math.min(6, fontSizeStep + 1)
        }
    }

    // -------------------------------------------------------------------------
    // 对外标准导航接口（供 Main.qml 手柄/遥控器分发）
    // -------------------------------------------------------------------------
    function handleBack() {
        if (confirmOpen) {
            confirmOpen = false
            requestPageFocus(terminalPage)
            return true
        }
        if (promptOpen) {
            promptOpen = false
            pendingCommand = null
            requestPageFocus(terminalPage)
            return true
        }
        backRequested()
        return true
    }

    function handleButtonA() {
        if (confirmOpen) {
            if (confirmFocusIndex === 0) executeConfirmedCommand()
            else handleBack()
            return true
        }
        if (promptOpen) {
            submitPrompt()
            return true
        }
        if (activeSection === "sidebar")
            triggerQuickCommand(quickCommands[selectedCommandIndex])
        else if (activeSection === "softkeys")
            triggerSoftKey(softKeys[selectedSoftKeyIndex].id)
        else
            openVirtualKeyboard()
        return true
    }

    function handleButtonX() {
        activeSection = (activeSection === "sidebar") ? "output" : "sidebar"
        return true
    }

    function handleButtonY() {
        openVirtualKeyboard()
        return true
    }

    function handleDpadLeft() { moveDirection(-1, 0) }
    function handleDpadRight() { moveDirection(1, 0) }
    function handleDpadUp() { moveDirection(0, -1) }
    function handleDpadDown() { moveDirection(0, 1) }

    function moveDirection(dx, dy) {
        if (confirmOpen) {
            if (dx !== 0) confirmFocusIndex = (dx < 0) ? 0 : 1
            return
        }
        if (promptOpen) return

        if (activeSection === "sidebar") {
            if (dy !== 0) {
                var next = selectedCommandIndex + dy
                if (next >= 0 && next < quickCommands.length)
                    selectedCommandIndex = next
                else if (dy > 0)
                    activeSection = "softkeys"
            } else if (dx > 0) {
                activeSection = "output"
            }
            return
        }
        if (activeSection === "output") {
            if (dx < 0) activeSection = "sidebar"
            else if (dy < 0) activeSession.scrollBy(3)
            else if (dy > 0) {
                if (activeSession.scrollOffset > 0) activeSession.scrollBy(-3)
                else activeSection = "softkeys"
            }
            return
        }
        if (activeSection === "softkeys") {
            if (dy < 0) activeSection = "output"
            else if (dx !== 0) {
                selectedSoftKeyIndex = Math.max(0, Math.min(softKeys.length - 1, selectedSoftKeyIndex + dx))
            }
        }
    }

    Keys.onPressed: function(event) {
        if (promptOpen && promptInput.activeFocus) {
            if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
                event.accepted = true
                handleBack()
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                event.accepted = true
                submitPrompt()
            }
            return
        }
        if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
            event.accepted = true
            handleBack()
        } else if (event.key === Qt.Key_Left) {
            event.accepted = true; moveDirection(-1, 0)
        } else if (event.key === Qt.Key_Right) {
            event.accepted = true; moveDirection(1, 0)
        } else if (event.key === Qt.Key_Up) {
            event.accepted = true; moveDirection(0, -1)
        } else if (event.key === Qt.Key_Down) {
            event.accepted = true; moveDirection(0, 1)
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Select) {
            event.accepted = true; handleButtonA()
        } else if (event.key === Qt.Key_Menu) {
            event.accepted = true; handleButtonX()
        } else if (event.text && event.text.length > 0 && activeSection === "output" && !overlayOpen) {
            event.accepted = true
            activeSession.sendText(event.text)
        }
    }

    // -------------------------------------------------------------------------
    // 主框架：严格复用 AppShellScaffold + SidebarNavItem + ActionPillButton
    // -------------------------------------------------------------------------
    AppShellScaffold {
        anchors.fill: parent
        theme: terminalPage.theme
        brandTitle: "终端"
        brandSubtitle: activeSession.running
            ? ("用户：" + (activeSession.currentUser || "user"))
            : "会话未启动"
        headerTitle: "终端"
        headerSubtitle: activeSession.running
            ? ((activeSession.title || "shell") + "  ·  " + activeSession.cols + "x" + activeSession.rows
               + (activeSession.scrollOffset > 0 ? ("  ·  回看 " + activeSession.scrollOffset + " 行") : ""))
            : "正在初始化会话"
        showBottomBar: true
        bottomBarHeight: theme.scale.h(64)

        sidebarContent: Flickable {
            anchors.fill: parent
            contentWidth: width
            contentHeight: sidebarCol.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
                id: sidebarCol
                width: parent.width
                spacing: theme.scale.h(4)

                Text {
                    text: "快捷维护"
                    font.family: terminalPage.fontMain
                    font.pixelSize: theme.pageMetaSize
                    font.weight: Font.Medium
                    color: terminalPage.inkMuted
                    leftPadding: theme.scale.w(12)
                    bottomPadding: theme.scale.h(4)
                }

                Repeater {
                    model: terminalPage.quickCommands
                    delegate: SidebarNavItem {
                        required property int index
                        required property var modelData
                        theme: terminalPage.theme
                        title: modelData.title
                        selected: terminalPage.selectedCommandIndex === index
                        focused: terminalPage.activeSection === "sidebar" && selected
                        onActivated: {
                            terminalPage.activeSection = "sidebar"
                            terminalPage.selectedCommandIndex = index
                            terminalPage.triggerQuickCommand(modelData)
                        }
                    }
                }

                Item { width: 1; height: theme.scale.h(12) }

                PluginExtensionSlot {
                    width: parent.width
                    theme: terminalPage.theme
                    systemService: terminalPage.systemService
                    entrypointKind: "terminal_command_provider"
                    displayMode: "sidebar"
                    sectionTitle: "扩展命令"
                    onToastRequested: function(msg) { terminalPage.toastRequested(msg) }
                }
            }
        }

        bottomBarContent: Flickable {
            anchors.fill: parent
            anchors.leftMargin: theme.pageContentPadH
            anchors.rightMargin: theme.pageContentPadH
            contentWidth: softKeyRow.implicitWidth
            contentHeight: height
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Row {
                id: softKeyRow
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.w(8)

                Repeater {
                    model: terminalPage.softKeys
                    delegate: ActionPillButton {
                        required property int index
                        required property var modelData
                        theme: terminalPage.theme
                        label: modelData.label
                        minWidth: theme.scale.w(56)
                        padH: theme.scale.w(12)
                        focused: terminalPage.activeSection === "softkeys"
                            && terminalPage.selectedSoftKeyIndex === index
                        onActivated: {
                            terminalPage.activeSection = "softkeys"
                            terminalPage.selectedSoftKeyIndex = index
                            terminalPage.triggerSoftKey(modelData.id)
                        }
                    }
                }
            }
        }

        // 终端输出画布（CJK 等宽对齐 + 平滑滚动）
        Rectangle {
            id: outputFrame
            anchors.fill: parent
            anchors.leftMargin: theme.pageContentPadH
            anchors.rightMargin: theme.pageContentPadH
            anchors.topMargin: theme.scale.h(14)
            anchors.bottomMargin: theme.scale.h(14)
            radius: theme.pageCardRadius
            color: theme.paperElevated
            border.width: terminalPage.activeSection === "output" ? theme.shellFocusBorderWidth : 1
            border.color: terminalPage.activeSection === "output" ? terminalPage.focusBorder : terminalPage.lineSubtle
            clip: true

            onWidthChanged: Qt.callLater(terminalPage.syncPtySize)
            onHeightChanged: Qt.callLater(terminalPage.syncPtySize)

            ListView {
                id: termLinesView
                anchors.fill: parent
                anchors.leftMargin: theme.scale.w(14)
                anchors.rightMargin: theme.scale.w(14)
                anchors.topMargin: theme.scale.h(12)
                anchors.bottomMargin: theme.scale.h(12)
                interactive: false
                clip: true
                model: activeSession.lines

                delegate: Text {
                    required property int index
                    required property var modelData
                    width: termLinesView.width
                    height: terminalPage.lineHeightPx
                    textFormat: Text.RichText
                    text: terminalPage.renderLineHtml(modelData)
                    font.family: terminalPage.fontMono
                    font.pixelSize: terminalPage.monoPixelSize
                    color: terminalPage.ink
                    verticalAlignment: Text.AlignVCenter
                    wrapMode: Text.NoWrap
                }
            }

            // 光标指示（仅在非回看态且光标可见时显示）
            Rectangle {
                visible: activeSession.running && activeSession.cursorVisible && activeSession.scrollOffset === 0
                x: theme.scale.w(14) + Math.round(activeSession.cursorCol * (terminalPage.monoPixelSize * 0.56))
                y: theme.scale.h(12) + Math.round(activeSession.cursorRow * terminalPage.lineHeightPx) + 2
                width: Math.max(2, Math.round(terminalPage.monoPixelSize * 0.55))
                height: Math.max(12, terminalPage.lineHeightPx - 4)
                color: terminalPage.accent
                opacity: 0.45
            }

            MouseArea {
                anchors.fill: parent
                onClicked: terminalPage.activeSection = "output"
                onWheel: function(wheel) {
                    if (wheel.angleDelta.y > 0) activeSession.scrollBy(3)
                    else if (wheel.angleDelta.y < 0) activeSession.scrollBy(-3)
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 参数输入弹窗（复用 AetherisModalFrame + ActionPillButton）
    // -------------------------------------------------------------------------
    AetherisModalFrame {
        anchors.fill: parent
        theme: terminalPage.theme
        open: terminalPage.promptOpen
        title: terminalPage.promptTitle
        dialogWidth: theme.scale.w(600)
        dialogHeight: theme.scale.h(220)
        onCloseRequested: terminalPage.handleBack()

        Column {
            anchors.fill: parent
            spacing: theme.scale.h(14)

            Rectangle {
                width: parent.width
                height: theme.scale.h(48)
                radius: theme.pageNavRadius
                color: terminalPage.surface
                border.width: promptInput.activeFocus ? theme.shellFocusBorderWidth : 1
                border.color: promptInput.activeFocus ? terminalPage.focusBorder : terminalPage.lineStrong

                Text {
                    visible: promptInput.text.length === 0
                    anchors.left: parent.left
                    anchors.leftMargin: theme.scale.w(14)
                    anchors.verticalCenter: parent.verticalCenter
                    text: terminalPage.promptHint
                    font.family: terminalPage.fontMain
                    font.pixelSize: theme.pageRowSubtitleSize
                    color: terminalPage.inkMuted
                }
                TextInput {
                    id: promptInput
                    anchors.fill: parent
                    anchors.margins: theme.scale.w(12)
                    font.family: terminalPage.fontMain
                    font.pixelSize: theme.pageRowTitleSize
                    color: terminalPage.ink
                    text: terminalPage.promptValue
                    onTextChanged: terminalPage.promptValue = text
                    Keys.onReturnPressed: terminalPage.submitPrompt()
                }
            }

            Row {
                anchors.right: parent.right
                spacing: theme.scale.w(10)

                ActionPillButton {
                    theme: terminalPage.theme
                    label: "取消"
                    onActivated: terminalPage.handleBack()
                }
                ActionPillButton {
                    theme: terminalPage.theme
                    variant: "primary"
                    label: "确定"
                    onActivated: terminalPage.submitPrompt()
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 敏感命令确认弹窗（复用 AetherisModalFrame + ActionPillButton）
    // -------------------------------------------------------------------------
    AetherisModalFrame {
        anchors.fill: parent
        theme: terminalPage.theme
        open: terminalPage.confirmOpen
        title: "确认执行：" + terminalPage.confirmTitle
        dialogWidth: theme.scale.w(620)
        dialogHeight: theme.scale.h(280)
        onCloseRequested: terminalPage.handleBack()

        Column {
            anchors.fill: parent
            spacing: theme.scale.h(12)

            Rectangle {
                width: parent.width
                height: theme.scale.h(46)
                radius: theme.pageNavRadius
                color: terminalPage.sunken
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: theme.scale.w(14)
                    anchors.right: parent.right
                    anchors.rightMargin: theme.scale.w(14)
                    anchors.verticalCenter: parent.verticalCenter
                    text: terminalPage.confirmCommandText
                    font.family: terminalPage.fontMono
                    font.pixelSize: theme.scale.font(14)
                    color: terminalPage.ink
                    elide: Text.ElideRight
                }
            }

            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                text: terminalPage.confirmNotice
                font.family: terminalPage.fontMain
                font.pixelSize: theme.pageRowSubtitleSize
                color: terminalPage.inkSecondary
            }

            Row {
                anchors.right: parent.right
                spacing: theme.scale.w(10)

                ActionPillButton {
                    theme: terminalPage.theme
                    variant: "primary"
                    label: "确认执行"
                    focused: terminalPage.confirmFocusIndex === 0
                    onActivated: terminalPage.executeConfirmedCommand()
                }
                ActionPillButton {
                    theme: terminalPage.theme
                    label: "取消"
                    focused: terminalPage.confirmFocusIndex === 1
                    onActivated: terminalPage.handleBack()
                }
            }
        }
    }
}
