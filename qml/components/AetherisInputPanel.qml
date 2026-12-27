import QtQuick
import "../theme"
import "../services"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏原生输入面板 (AetherisInputPanel)
// =============================================================================
// 职责：
// 1. 统一承载 Shell 内所有文本输入场景（搜索、Wi-Fi 密码、账号、文件名等）；
// 2. 通过 Fcitx5InputEngine 的标准 D-Bus InputContext 协议获取真实拼音候选；
// 3. 同时支持遥控器 / 手柄 D-Pad 与实体键盘，实体键盘不需要弹出完整键盘；
// 4. 在打开前记录焦点上下文，关闭后恢复目标输入框或原页面焦点；
// 5. 引擎不可用时降级为英文/数字直输，不阻塞 Shell、不伪造候选。
// =============================================================================

FocusScope {
    id: panel

    required property Theme theme
    property var focusManager: null
    property var systemService: null

    // 会话状态
    property bool active: false
    property bool closing: false
    property bool closingGuard: false
    property var target: null
    property var focusContext: null

    // 调用参数
    property string title: "输入"
    property string hint: ""
    property string tone: "paper"
    property bool masked: false
    property bool allowEmpty: true
    property int maxLength: -1
    property bool showKeyboard: true
    property bool logValue: true
    property string statusMessage: ""

    property var acceptedCallback: null
    property var canceledCallback: null

    // 焦点与候选
    property string focusArea: "keyboard"   // keyboard | candidates | text
    property int keyRow: 0
    property int keyCol: 0
    property bool symbols: false
    property bool shift: false
    property int candidateCursor: 0
    property bool pendingAccept: false
    property int pendingCandidateIndex: -1

    // 始终跟随全局 Theme 明暗主题（与 MusicPage 完全统一，不再使用硬编码异构深色）
    readonly property bool dark: theme.isDarkMode
    readonly property bool engineUsable: engine.available && engine.sessionActive
    readonly property string committedText: target ? String(target.text || "") : ""
    readonly property string maskedText: "●".repeat(committedText.length)
    readonly property string displayBase: masked ? maskedText : committedText
    readonly property int targetCursor: target
        ? Math.max(0, Math.min(committedText.length, Number(target.cursorPosition) || 0))
        : 0
    readonly property string preedit: engine.preedit
    // 词库插件扩展槽（未安装插件时直接透传 Fcitx5 候选，零副作用）
    readonly property var pluginDictEntries: (systemService && typeof systemService.pluginEntrypoints === "function")
        ? (systemService.pluginEntrypoints("ime_dictionary_provider") || [])
        : []
    readonly property var pluginThemeEntries: (systemService && typeof systemService.pluginEntrypoints === "function")
        ? (systemService.pluginEntrypoints("ime_theme_provider") || [])
        : []
    readonly property var pluginThemeMeta: (pluginThemeEntries.length > 0 && pluginThemeEntries[0].entrypoint && pluginThemeEntries[0].entrypoint.metadata)
        ? pluginThemeEntries[0].entrypoint.metadata
        : ({})
    property var pluginCandidates: []
    readonly property var candidates: {
        var base = engine.candidates || []
        if (!pluginCandidates || pluginCandidates.length === 0)
            return base
        return base.concat(pluginCandidates)
    }
    readonly property int candidateCount: candidates ? candidates.length : 0
    readonly property string displayValue: committedText + (masked ? "" : preedit)

    // 皮肤插件覆盖槽（未安装皮肤插件时 100% 使用 MusicPage 基准 Theme 令牌）
    readonly property color surfaceColor: pluginThemeMeta.surfaceColor ? pluginThemeMeta.surfaceColor : theme.paperElevated
    readonly property color cardColor: pluginThemeMeta.keyColor ? pluginThemeMeta.keyColor : theme.paperCard
    readonly property color sunkenColor: theme.paperSunken
    readonly property color textColor: theme.ink
    readonly property color secondaryColor: theme.inkSecondary
    readonly property color mutedColor: theme.inkMuted
    readonly property color lineColor: theme.hairline
    readonly property color accentColor: pluginThemeMeta.accentColor ? pluginThemeMeta.accentColor : theme.accentWarm
    readonly property color accentSoftColor: Qt.rgba(accentColor.r, accentColor.g, accentColor.b, 0.14)
    readonly property color scrimColor: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.38)

    signal closed(bool accepted)

    z: 900
    visible: active || closingGuard || scrim.opacity > 0.001
    enabled: active || closingGuard

    // 生产环境由 main.cpp 注入 NativeInputEngine；QML 预览环境使用显式降级桩。
    property var engine: (typeof NativeInputEngine !== "undefined" && NativeInputEngine)
                         ? NativeInputEngine : fallbackEngine

    InputEngineStub {
        id: fallbackEngine
    }

    Connections {
        target: panel.engine
        ignoreUnknownSignals: true

        function onCommitText(text) { panel.handleEngineCommit(text) }
        function onDeleteSurroundingText(offset, count) { panel.handleEngineDelete(offset, count) }
        function onEngineError(message) {
            panel.statusMessage = message
            console.warn("[AetherisInputPanel] 引擎错误: " + message)
        }
        function onAvailabilityChanged() {
            if (panel.engine.available && panel.active)
                panel.statusMessage = ""
            else if (!panel.engine.available && panel.active)
                panel.statusMessage = panel.engine.lastError
        }
    }

    Timer {
        id: closeGuardTimer
        interval: 260
        repeat: false
        onTriggered: panel.closingGuard = false
    }

    Timer {
        id: statusClearTimer
        interval: 3200
        repeat: false
        onTriggered: panel.statusMessage = ""
    }

    Timer {
        id: candidateCommitTimer
        interval: 450
        repeat: false
        onTriggered: {
            if (panel.pendingCandidateIndex < 0) return
            var item = panel.candidates[panel.pendingCandidateIndex]
            if (item && item.text) {
                console.warn("[AetherisInputPanel] Fcitx5 候选提交超时，使用已返回候选文本兜底")
                panel.insertText(item.text)
            }
            panel.pendingCandidateIndex = -1
            engine.reset()
        }
    }

    Timer {
        interval: 350
        repeat: true
        running: panel.active
        onTriggered: {
            if (!panel.active) return
            if (!panel.target) {
                console.warn("[AetherisInputPanel] 输入目标已销毁，关闭面板")
                panel.close(false)
            }
        }
    }

    onActiveChanged: {
        if (active) {
            forceActiveFocus()
            Qt.callLater(function() { if (panel.active) panel.forceActiveFocus() })
        }
    }

    onCandidateCountChanged: {
        if (candidateCursor >= candidateCount)
            candidateCursor = Math.max(0, candidateCount - 1)
        if (candidateCount === 0 && focusArea === "candidates")
            focusArea = showKeyboard ? "keyboard" : "text"
        if (focusArea === "candidates" && candidateStrip)
            candidateStrip.ensureVisible()
    }

    onStatusMessageChanged: {
        if (statusMessage !== "")
            statusClearTimer.restart()
    }

    onShowKeyboardChanged: {
        if (!active) return
        if (!showKeyboard) {
            focusArea = candidateCount > 0 ? "candidates" : "text"
        } else {
            focusArea = "keyboard"
            clampKeyboardFocus()
        }
    }

    // -------------------------------------------------------------------------
    // 打开 / 关闭
    // -------------------------------------------------------------------------
    function openInput(field, options) {
        if (!field) return false
        options = options || {}

        if (active) {
            if (target === field) {
                if (options.initialKey) handleInitialKey(options.initialKey)
                return true
            }
            close(false)
        }

        closing = false
        closingGuard = false
        pendingAccept = false
        pendingCandidateIndex = -1
        candidateCommitTimer.stop()
        statusClearTimer.stop()
        statusMessage = ""

        target = field
        title = options.title !== undefined ? String(options.title) : "输入"
        hint = options.hint !== undefined ? String(options.hint) : ""
        tone = options.tone !== undefined ? String(options.tone) : "paper"
        masked = options.masked === true
            || (field.echoMode !== undefined && field.echoMode === TextInput.Password)
        allowEmpty = options.allowEmpty !== false
        maxLength = options.maxLength !== undefined ? Number(options.maxLength) : -1
        showKeyboard = options.showKeyboard !== false
        logValue = options.logValue !== false
        acceptedCallback = options.accepted || null
        canceledCallback = options.canceled || null

        symbols = false
        shift = false
        keyRow = 0
        keyCol = 0
        candidateCursor = 0
        focusArea = showKeyboard ? "keyboard" : (candidateCount > 0 ? "candidates" : "text")
        focusContext = focusManager ? focusManager.captureContext() : null

        engine.setSensitiveMode(masked || !logValue)
        active = true
        if (!masked) {
            const started = engine.beginSession()
            if (!started) {
                statusMessage = engine.lastError !== ""
                    ? engine.lastError
                    : "Fcitx 5 未就绪，当前仅支持英文 / 数字直输"
                console.warn("[AetherisInputPanel] 引擎会话启动失败，进入降级模式")
            }
        } else {
            engine.endSession()
        }

        forceActiveFocus()
        console.info("[AetherisInputPanel] 打开输入面板 target=" + field.objectName
                     + " masked=" + masked + " keyboard=" + showKeyboard
                     + " engine=" + engine.available)

        if (options.initialKey)
            Qt.callLater(function() { if (panel.active) panel.handleInitialKey(options.initialKey) })

        return true
    }

    function close(accepted) {
        if (!active || closing)
            return
        if (accepted && !allowEmpty && displayValue.trim().length === 0) {
            statusMessage = "请输入内容后再完成"
            statusClearTimer.restart()
            return
        }

        closing = true
        const field = target
        const ctx = focusContext
        const onAccepted = acceptedCallback
        const onCanceled = canceledCallback

        active = false
        pendingAccept = false
        pendingCandidateIndex = -1
        candidateCommitTimer.stop()
        engine.reset()
        engine.endSession()
        engine.setSensitiveMode(false)

        target = null
        acceptedCallback = null
        canceledCallback = null
        focusContext = null

        if (accepted && onAccepted)
            onAccepted()
        else if (!accepted && onCanceled)
            onCanceled()

        if (focusManager)
            focusManager.suppressRepairUntil = Date.now() + 360

        if (!active)
            restoreFocusTo(field, ctx)

        closingGuard = true
        closeGuardTimer.restart()
        closing = false
        closed(accepted)
        console.info("[AetherisInputPanel] 关闭输入面板 accepted=" + accepted
                     + " focusRestored=" + (focusManager ? focusManager.ownsFocus(focusManager.focusOwnerItem()) : "n/a"))
    }

    function restoreFocusTo(field, ctx) {
        try {
            if (focusManager && ctx) {
                if (focusManager.restoreContext(ctx))
                    return true
            }
            if (field && field.text !== undefined && field.visible !== false
                    && typeof field.forceActiveFocus === "function") {
                field.forceActiveFocus()
                return true
            }
            if (focusManager)
                return focusManager.focusDefault(focusManager.activeView)
        } catch (e) {
            console.warn("[AetherisInputPanel] 焦点恢复失败: " + e)
        }
        return false
    }

    // -------------------------------------------------------------------------
    // 文本编辑
    // -------------------------------------------------------------------------
    function insertText(text) {
        if (!target || !text)
            return
        var value = String(text)
        var start = Number(target.selectionStart)
        var end = Number(target.selectionEnd)
        if (!isNaN(start) && !isNaN(end) && start !== end)
            target.remove(Math.min(start, end), Math.max(start, end))

        if (maxLength > 0) {
            var room = maxLength - String(target.text || "").length
            if (room <= 0) {
                statusMessage = "已达到最大输入长度"
                statusClearTimer.restart()
                return
            }
            if (value.length > room)
                value = value.slice(0, room)
        }

        var pos = Math.max(0, Number(target.cursorPosition) || 0)
        target.insert(pos, value)
        target.cursorPosition = pos + value.length
        if (masked || !logValue)
            console.info("[AetherisInputPanel] 敏感字段注入 " + value.length + " 个字符")
        else
            console.info("[AetherisInputPanel] 注入文本 target="
                         + (target.objectName || "unnamed") + " value=" + value)
        statusMessage = ""
    }

    function backspaceTarget() {
        if (!target)
            return
        var start = Number(target.selectionStart)
        var end = Number(target.selectionEnd)
        if (!isNaN(start) && !isNaN(end) && start !== end) {
            target.remove(Math.min(start, end), Math.max(start, end))
            return
        }
        var pos = Math.max(0, Number(target.cursorPosition) || 0)
        if (pos > 0)
            target.remove(pos - 1, pos)
    }

    function moveTargetCursor(delta) {
        if (!target) return
        var pos = Math.max(0, Number(target.cursorPosition) || 0)
        target.cursorPosition = Math.max(0, Math.min(committedText.length, pos + delta))
    }

    function clearTarget() {
        if (!target) return
        target.remove(0, String(target.text || "").length)
        target.cursorPosition = 0
        engine.reset()
        candidateCursor = 0
    }

    function handleEngineCommit(text) {
        candidateCommitTimer.stop()
        pendingCandidateIndex = -1
        insertText(text)
        candidateCursor = 0
        if (pendingAccept) {
            pendingAccept = false
            close(true)
        }
    }

    function handleEngineDelete(offset, count) {
        if (!target || count <= 0) return
        var cursor = Math.max(0, Number(target.cursorPosition) || 0)
        var start = Math.max(0, Math.min(String(target.text || "").length, cursor + offset))
        var end = Math.max(start, Math.min(String(target.text || "").length, start + count))
        target.remove(start, end)
    }

    // -------------------------------------------------------------------------
    // 键盘动作
    // -------------------------------------------------------------------------
    function commitCandidate(index) {
        if (index < 0 || index >= candidateCount)
            return
        var item = candidates[index]
        if (!item) return
        if (!engine.available || !engine.sessionActive) {
            insertText(item.text)
            return
        }
        pendingCandidateIndex = index
        candidateCommitTimer.restart()
        engine.selectCandidate(index)
        console.info("[AetherisInputPanel] 选择候选 #" + index + " " + item.text)
    }

    function accept() {
        if (displayValue.trim().length === 0 && !allowEmpty) {
            statusMessage = "请输入内容后再完成"
            statusClearTimer.restart()
            return
        }
        if (!masked && engine.sessionActive && preedit.length > 0) {
            if (candidateCount > 0) {
                pendingAccept = true
                commitCandidate(candidateCursor)
            } else {
                engine.reset()
                close(true)
            }
            return
        }
        close(true)
    }

    function handleBack() {
        if (!masked && engine.sessionActive && (preedit.length > 0 || candidateCount > 0)) {
            engine.reset()
            candidateCursor = 0
            statusMessage = ""
            return
        }
        close(false)
    }

    function handleConfirm() {
        if (focusArea === "candidates" && candidateCount > 0)
            commitCandidate(candidateCursor)
        else if (focusArea === "keyboard")
            activateKeyAt(keyRow, keyCol)
        else
            accept()
    }

    function activateKeyAt(row, col) {
        var key = keyboard.keyAt(row, col)
        if (!key) return
        keyRow = row
        keyCol = col
        handleKeyAction(key.label, key.action)
    }

    function routeCharacter(text) {
        if (!text) return
        statusMessage = ""
        if (masked) {
            insertText(shift ? text.toUpperCase() : text)
            return
        }
        // 数字选词：直接按候选数组索引调用 SelectCandidate，避免 Fcitx 内部
        // placeholder 导致数字键与面板显示的候选序号错位。
        if (engineUsable && preedit.length > 0 && candidateCount > 0
                && /^[1-9]$/.test(text)) {
            const index = Number(text) - 1
            if (index < candidateCount) {
                commitCandidate(index)
                return
            }
        }
        if (engineUsable) {
            var handled = engine.processKey(0, shift ? text.toUpperCase() : text, shift ? Qt.ShiftModifier : 0)
            if (!handled)
                insertText(shift ? text.toUpperCase() : text)
        } else {
            insertText(shift ? text.toUpperCase() : text)
        }
    }

    function routeBackspace() {
        statusMessage = ""
        if (masked) {
            backspaceTarget()
            return
        }
        if (engineUsable && engine.processKey(Qt.Key_Backspace, "", 0)) {
            candidateCursor = 0
            return
        }
        backspaceTarget()
    }

    function routeSpace() {
        statusMessage = ""
        if (!masked && engineUsable && (preedit.length > 0 || candidateCount > 0)) {
            if (candidateCount > 0)
                commitCandidate(candidateCursor)
            else
                engine.processKey(Qt.Key_Space, " ", 0)
            return
        }
        if (!masked && engineUsable && engine.processKey(Qt.Key_Space, " ", 0))
            return
        insertText(" ")
    }

    function routeReturn() {
        if (!masked && engineUsable && (preedit.length > 0 || candidateCount > 0)) {
            if (candidateCount > 0)
                commitCandidate(candidateCursor)
            else
                engine.processKey(Qt.Key_Return, "", 0)
            return
        }
        accept()
    }

    function routeDelete() {
        if (!masked && engineUsable && engine.processKey(Qt.Key_Delete, "", 0))
            return
        if (!target) return
        var pos = Math.max(0, Number(target.cursorPosition) || 0)
        if (pos < committedText.length)
            target.remove(pos, pos + 1)
    }

    function handleKeyAction(label, action) {
        statusMessage = ""
        if (action === "char") {
            routeCharacter(label)
        } else if (action === "backspace") {
            routeBackspace()
        } else if (action === "space") {
            routeSpace()
        } else if (action === "language") {
            toggleLanguage()
        } else if (action === "symbols") {
            symbols = !symbols
            keyRow = 0
            keyCol = 0
            focusArea = "keyboard"
        } else if (action === "shift") {
            shift = !shift
        } else if (action === "clear") {
            clearTarget()
        } else if (action === "cursorLeft") {
            moveTargetCursor(-1)
        } else if (action === "cursorRight") {
            moveTargetCursor(1)
        } else if (action === "cancel") {
            close(false)
        } else if (action === "accept") {
            accept()
        }
    }

    function toggleLanguage() {
        if (masked) {
            statusMessage = "密码输入仅支持英文 / 数字"
            statusClearTimer.restart()
            return
        }
        if (!engine.available) {
            statusMessage = "输入引擎未运行，无法切换中文"
            statusClearTimer.restart()
            return
        }
        engine.toggleLanguage()
        statusMessage = engine.chineseMode ? "已切换到中文拼音" : "已切换到英文"
        statusClearTimer.restart()
    }

    function toggleKeyboard() {
        showKeyboard = !showKeyboard
    }

    // -------------------------------------------------------------------------
    // 空间焦点
    // -------------------------------------------------------------------------
    function clampKeyboardFocus() {
        var rows = keyboard.rows
        if (!rows || rows.length === 0) return
        keyRow = Math.max(0, Math.min(keyRow, rows.length - 1))
        keyCol = Math.max(0, Math.min(keyCol, rows[keyRow].length - 1))
    }

    function moveFocus(dx, dy) {
        statusMessage = ""
        if (focusArea === "candidates") {
            if (dx !== 0 && candidateCount > 0)
                candidateCursor = (candidateCursor + dx + candidateCount) % candidateCount
            if (dy > 0 && showKeyboard) {
                focusArea = "keyboard"
                keyRow = 0
                clampKeyboardFocus()
            } else if (dy > 0) {
                focusArea = "text"
            }
            return
        }

        if (focusArea === "text") {
            if (dx !== 0) {
                moveTargetCursor(dx)
            } else if (dy > 0) {
                if (showKeyboard) {
                    focusArea = "keyboard"
                    keyRow = 0
                    clampKeyboardFocus()
                } else if (candidateCount > 0) {
                    focusArea = "candidates"
                }
            } else if (dy < 0 && candidateCount > 0) {
                focusArea = "candidates"
            }
            return
        }

        // keyboard
        var rows = keyboard.rows
        if (!rows || rows.length === 0) return
        if (dx !== 0) {
            var len = rows[keyRow].length
            keyCol = (keyCol + dx + len) % len
        }
        if (dy !== 0) {
            var nextRow = keyRow + dy
            if (nextRow < 0) {
                if (candidateCount > 0)
                    focusArea = "candidates"
            } else if (nextRow >= rows.length) {
                keyRow = rows.length - 1
                clampKeyboardFocus()
            } else {
                keyRow = nextRow
                keyCol = Math.min(keyCol, rows[keyRow].length - 1)
            }
        }
    }

    function moveCandidate(delta) {
        if (candidateCount === 0) return
        candidateCursor = (candidateCursor + delta + candidateCount) % candidateCount
        candidateStrip.ensureVisible()
    }

    // -------------------------------------------------------------------------
    // 实体键盘
    // -------------------------------------------------------------------------
    function handlePhysicalKey(event) {
        var key = event.key
        var text = event.text || ""
        var mods = event.modifiers

        if (key === Qt.Key_Control || key === Qt.Key_Shift || key === Qt.Key_Alt
                || key === Qt.Key_Meta || key === Qt.Key_AltGr)
            return false

        if ((mods & Qt.ControlModifier) && key === Qt.Key_Space) {
            toggleLanguage()
            return true
        }
        if (key === Qt.Key_Tab || key === Qt.Key_Backtab) {
            toggleKeyboard()
            return true
        }
        if (key === Qt.Key_Escape || key === Qt.Key_Back) {
            handleBack()
            return true
        }
        if (key === Qt.Key_Return || key === Qt.Key_Enter) {
            routeReturn()
            return true
        }
        if (key === Qt.Key_Select) {
            handleConfirm()
            return true
        }
        if (key === Qt.Key_Backspace) {
            routeBackspace()
            return true
        }
        if (key === Qt.Key_Delete) {
            routeDelete()
            return true
        }
        if (key === Qt.Key_Space && text === " ") {
            routeSpace()
            return true
        }

        if (key === Qt.Key_Left || key === Qt.Key_Right
                || key === Qt.Key_Up || key === Qt.Key_Down) {
            if (showKeyboard && !(mods & Qt.ShiftModifier)) {
                moveFocus(key === Qt.Key_Left ? -1 : (key === Qt.Key_Right ? 1 : 0),
                          key === Qt.Key_Up ? -1 : (key === Qt.Key_Down ? 1 : 0))
            } else if (key === Qt.Key_Left) {
                moveTargetCursor(-1)
            } else if (key === Qt.Key_Right) {
                moveTargetCursor(1)
            } else if (candidateCount > 0) {
                moveCandidate(key === Qt.Key_Up ? -1 : 1)
            }
            return true
        }

        if (key === Qt.Key_Home) {
            if (target) target.cursorPosition = 0
            return true
        }
        if (key === Qt.Key_End) {
            if (target) target.cursorPosition = committedText.length
            return true
        }

        if (text.length > 0) {
            routeCharacter(text)
            return true
        }
        return false
    }

    function handleInitialKey(initialKey) {
        if (!initialKey) return
        if (masked) {
            if (initialKey.text && initialKey.text.length > 0)
                insertText(initialKey.text)
            else if (initialKey.key === Qt.Key_Backspace)
                backspaceTarget()
            return
        }
        if (initialKey.key === Qt.Key_Backspace) {
            routeBackspace()
        } else if (initialKey.text && initialKey.text.length > 0) {
            routeCharacter(initialKey.text)
        } else if (initialKey.key === Qt.Key_Space) {
            routeSpace()
        }
    }

    // 供 InputService 从实体键盘首键调用
    function forwardKey(key, text, modifiers, autoRepeat) {
        if (!active) return
        if (masked) {
            if (text && text.length > 0) insertText(text)
            else if (key === Qt.Key_Backspace) backspaceTarget()
            return
        }
        if (key === Qt.Key_Backspace) routeBackspace()
        else if (key === Qt.Key_Space && (!text || text === " ")) routeSpace()
        else if (text && text.length > 0) routeCharacter(text)
    }

    Keys.onPressed: function(event) {
        if (!panel.active) return
        if (panel.handlePhysicalKey(event))
            event.accepted = true
    }

    // -------------------------------------------------------------------------
    // 视觉层
    // -------------------------------------------------------------------------
    Rectangle {
        id: scrim
        anchors.fill: parent
        color: panel.scrimColor
        opacity: panel.active ? 1.0 : 0.0
        Behavior on opacity {
            NumberAnimation { duration: panel.theme.animDurationNormal; easing.type: Easing.OutCubic }
        }

        MouseArea {
            anchors.fill: parent
            onClicked: panel.close(false)
        }
    }

    Rectangle {
        id: sheet
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: panel.theme.bottomBarHeight + panel.theme.spacingMd
        width: Math.min(panel.width - panel.theme.safeMarginH * 2,
                        Math.round(1180 * panel.theme.uiScale))
        height: Math.min(panel.height - panel.theme.bottomBarHeight - panel.theme.safeMarginV * 2,
                         Math.max(contentColumn.implicitHeight,
                                  Math.round((panel.showKeyboard ? 600 : 280) * panel.theme.uiScale))
                         + panel.theme.spacingMd * 2)
        radius: panel.theme.pageModalRadius
        color: panel.surfaceColor
        border.width: 1
        border.color: panel.lineColor
        clip: true
        opacity: panel.active ? 1.0 : 0.0
        scale: panel.active ? 1.0 : 0.985
        transformOrigin: Item.Bottom

        Behavior on opacity {
            NumberAnimation { duration: panel.theme.animDurationNormal; easing.type: Easing.OutCubic }
        }
        Behavior on scale {
            NumberAnimation { duration: panel.theme.animDurationNormal; easing.type: Easing.OutCubic }
        }

        // 阻止点击穿透到遮罩
        MouseArea { anchors.fill: parent }

        Column {
            id: contentColumn
            anchors.fill: parent
            anchors.margins: panel.theme.spacingMd
            spacing: panel.theme.spacingSm

            // 标题 / 状态 / 键盘开关 / 关闭
            Item {
                id: header
                width: parent.width
                height: Math.max(headerTitle.implicitHeight, Math.round(36 * panel.theme.uiScale))

                Column {
                    id: headerTitle
                    anchors.left: parent.left
                    anchors.right: headerControls.left
                    anchors.rightMargin: panel.theme.spacingMd
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Math.round(2 * panel.theme.uiScale)

                    Text {
                        width: parent.width
                        text: panel.title
                        elide: Text.ElideRight
                        font.pixelSize: panel.theme.fontHeading
                        font.weight: Font.DemiBold
                        font.family: panel.theme.fontFamily
                        color: panel.textColor
                    }
                    Text {
                        visible: panel.hint !== ""
                        width: parent.width
                        text: panel.hint
                        elide: Text.ElideRight
                        font.pixelSize: panel.theme.scale.font(12)
                        font.family: panel.theme.fontFamily
                        color: panel.mutedColor
                    }
                }

                Row {
                    id: headerControls
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: panel.theme.spacingSm

                    Rectangle {
                        id: statusPill
                        anchors.verticalCenter: parent.verticalCenter
                        width: statusText.implicitWidth + Math.round(panel.theme.spacingMd)
                        height: Math.round(32 * panel.theme.uiScale)
                        radius: height / 2
                        color: panel.engineUsable ? panel.accentSoftColor
                                                  : (panel.masked ? panel.sunkenColor : panel.accentSoftColor)
                        border.width: 1
                        border.color: panel.engineUsable ? panel.accentColor : panel.lineColor

                        Text {
                            id: statusText
                            anchors.centerIn: parent
                            text: panel.masked ? "密码输入" : engine.statusText
                            font.pixelSize: panel.theme.scale.font(9.5)
                            font.family: panel.theme.fontFamily
                            font.weight: Font.DemiBold
                            color: panel.textColor
                        }
                    }

                    Rectangle {
                        id: keyboardToggle
                        anchors.verticalCenter: parent.verticalCenter
                        width: keyboardToggleText.implicitWidth + Math.round(panel.theme.spacingLg)
                        height: Math.round(32 * panel.theme.uiScale)
                        radius: height / 2
                        color: keyboardToggleMouse.containsMouse ? panel.accentSoftColor : "transparent"
                        border.width: 1
                        border.color: panel.lineColor

                        Text {
                            id: keyboardToggleText
                            anchors.centerIn: parent
                            text: panel.showKeyboard ? "收起键盘" : "屏幕键盘"
                            font.pixelSize: panel.theme.scale.font(9.5)
                            font.family: panel.theme.fontFamily
                            color: panel.secondaryColor
                        }
                        MouseArea {
                            id: keyboardToggleMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: panel.toggleKeyboard()
                        }
                    }

                    Rectangle {
                        id: closeButton
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.round(36 * panel.theme.uiScale)
                        height: width
                        radius: width / 2
                        color: closeMouse.containsMouse ? panel.accentSoftColor : "transparent"
                        border.width: 1
                        border.color: panel.lineColor

                        Text {
                            anchors.centerIn: parent
                            text: "×"
                            font.pixelSize: panel.theme.scale.font(17)
                            font.family: panel.theme.fontFamily
                            color: panel.secondaryColor
                        }
                        MouseArea {
                            id: closeMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: panel.close(false)
                        }
                    }
                }
            }

            // 输入文本显示（含 preedit 与光标）
            Rectangle {
                width: parent.width
                height: Math.round(84 * panel.theme.uiScale)
                radius: Math.round(panel.theme.radiusMd * 0.9)
                color: panel.sunkenColor
                border.width: 1
                border.color: panel.focusArea === "text" ? panel.accentColor : panel.lineColor

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.IBeamCursor
                    onClicked: panel.focusArea = "text"
                }

                Text {
                    id: displayText
                    anchors.fill: parent
                    anchors.leftMargin: panel.theme.spacingMd
                    anchors.rightMargin: panel.theme.spacingMd
                    anchors.topMargin: panel.theme.spacingSm
                    anchors.bottomMargin: panel.theme.spacingSm
                    verticalAlignment: Text.AlignVCenter
                    text: panel.buildDisplayHtml()
                    textFormat: Text.RichText
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    font.pixelSize: panel.theme.scale.font(panel.masked ? 20 : 18)
                    font.family: panel.theme.fontFamily
                    color: panel.textColor
                    lineHeight: 1.25
                }

                Text {
                    visible: panel.committedText.length === 0 && panel.preedit.length === 0
                    anchors.left: parent.left
                    anchors.leftMargin: panel.theme.spacingMd
                    anchors.verticalCenter: parent.verticalCenter
                    text: panel.masked ? "输入密码…" : "输入文字…"
                    font.pixelSize: panel.theme.scale.font(15)
                    font.family: panel.theme.fontFamily
                    color: panel.mutedColor
                }
            }

            // 组合文本 / 引擎提示
            Row {
                width: parent.width
                height: Math.round(22 * panel.theme.uiScale)

                Text {
                    id: compositionText
                    text: panel.compositionLabel()
                    font.pixelSize: panel.theme.scale.font(10.5)
                    font.family: panel.theme.fontFamily
                    color: panel.preedit.length > 0 ? panel.accentColor : panel.mutedColor
                    elide: Text.ElideRight
                    width: Math.max(0, parent.width * 0.58)
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item {
                    width: Math.max(0, parent.width - compositionText.width - statusHint.width)
                    height: 1
                }

                Text {
                    id: statusHint
                    text: panel.statusLine()
                    font.pixelSize: panel.theme.scale.font(12)
                    font.family: panel.theme.fontFamily
                    color: panel.statusMessage !== "" ? panel.accentColor : panel.mutedColor
                    elide: Text.ElideRight
                    horizontalAlignment: Text.AlignRight
                    width: Math.max(0, parent.width * 0.4)
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // 候选词
            InputCandidateStrip {
                id: candidateStrip
                width: parent.width
                theme: panel.theme
                dark: panel.dark
                candidates: panel.candidates
                cursor: panel.candidateCursor
                hasPrevPage: engine.hasPrevPage
                hasNextPage: engine.hasNextPage
                focusActive: panel.focusArea === "candidates"
                emptyText: panel.candidateEmptyText()

                onCandidateActivated: function(index) {
                    panel.focusArea = "candidates"
                    panel.commitCandidate(index)
                }
                onPreviousPageRequested: {
                    engine.previousPage()
                    panel.candidateCursor = 0
                }
                onNextPageRequested: {
                    engine.nextPage()
                    panel.candidateCursor = 0
                }
            }

            // 遥控器屏幕键盘
            InputKeyboard {
                id: keyboard
                width: parent.width
                visible: panel.showKeyboard
                theme: panel.theme
                dark: panel.dark
                symbols: panel.symbols
                shift: panel.shift
                chineseMode: engine.chineseMode
                chineseAvailable: engine.chineseAvailable
                masked: panel.masked
                focusRow: panel.keyRow
                focusCol: panel.keyCol
                focusActive: panel.focusArea === "keyboard"

                onKeyActivated: function(label, action) {
                    panel.handleKeyAction(label, action)
                }
            }

            // 底部提示已统一收口至全局底部 ActionBar
        }
    }

    // -------------------------------------------------------------------------
    // 显示辅助
    // -------------------------------------------------------------------------
    function escapeHtml(value) {
        return String(value)
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;")
            .replace(/"/g, "&quot;")
            .replace(/'/g, "&#39;")
    }

    function buildDisplayHtml() {
        var base = masked ? maskedText : committedText
        var pos = Math.max(0, Math.min(base.length, targetCursor))
        var before = escapeHtml(base.slice(0, pos))
        var after = escapeHtml(base.slice(pos))
        var accent = String(accentColor)
        var caret = "<span style='color:" + accent + ";'>▏</span>"
        if (!masked && preedit.length > 0) {
            return before + "<span style='color:" + accent + ";font-weight:600;'>"
                    + escapeHtml(preedit) + "</span>" + caret + after
        }
        return before + caret + after
    }

    function compositionLabel() {
        if (masked)
            return "密码输入 · 不显示明文组合"
        if (statusMessage !== "")
            return statusMessage
        if (!engine.available)
            return "输入引擎未运行 · 当前为英文 / 数字直输降级模式"
        if (preedit.length > 0)
            return "拼音 · " + preedit
        if (engine.chineseMode)
            return "拼音输入 · 输入字母后选择候选"
        return "英文输入 · 可直接键入字母与数字"
    }

    function statusLine() {
        if (!engine.available)
            return "Fcitx 5 未启动"
        if (!engine.clientSideCandidates && preedit.length > 0)
            return "Fcitx 5 未返回客户端候选"
        if (engine.statusDetail !== "")
            return engine.statusDetail
        if (masked)
            return "已屏蔽明文与中文候选"
        return engine.currentInputMethodLabel + " · " + (engine.chineseMode ? "中文" : "英文")
    }

    function candidateEmptyText() {
        if (masked)
            return "密码输入不显示候选词"
        if (!engine.available)
            return "输入引擎未运行 · 可继续输入英文 / 数字"
        if (engine.starting)
            return "正在启动 Fcitx 5 输入引擎…"
        if (preedit.length > 0)
            return "正在等待候选词…"
        return "拼音候选词将在这里显示"
    }

    Component.onCompleted: {
        if (engine && engine.initialize)
            engine.initialize()
        console.info("[AetherisInputPanel] 大屏输入面板已加载")
    }
}