import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - Shell 统一输入服务 (InputService)
// =============================================================================
// 职责：
// 1. 为 Shell 内不同页面提供统一的输入面板调用入口；
// 2. 屏蔽面板内部状态机，页面只关心“请求输入 / 关闭 / 是否打开”；
// 3. 不持有输入引擎状态，引擎生命週期由 AetherisInputPanel 管理。
// =============================================================================

QtObject {
    id: inputService

    property var panel: null

    readonly property bool active: panel ? panel.active === true : false
    readonly property bool masked: panel ? panel.masked === true : false
    readonly property bool keyboardVisible: panel ? panel.showKeyboard === true : false

    signal opened()
    signal closed(bool accepted)

    function isOpen() {
        return active
    }

    // field 为 QML TextInput（需提供 text / cursorPosition / insert / remove）。
    // options:
    //   title, hint, tone ("paper"|"dark"), masked, allowEmpty, maxLength,
    //   showKeyboard, accepted(), canceled(), initialKey
    function requestInput(field, options) {
        if (!panel || !field)
            return false
        var opened = panel.openInput(field, options || {})
        if (opened)
            inputService.opened()
        return opened
    }

    // 实体键盘首次按键：以紧凑模式打开面板，并把当前按键交给 Fcitx 5。
    function requestCompactInput(field, options, key, text, modifiers, autoRepeat) {
        var opts = options || {}
        opts.showKeyboard = false
        opts.initialKey = {
            key: key,
            text: text || "",
            modifiers: modifiers || 0,
            autoRepeat: autoRepeat === true
        }
        return requestInput(field, opts)
    }

    function close(accepted) {
        if (!panel)
            return
        panel.close(accepted === true)
    }

    function toggleKeyboard() {
        if (panel)
            panel.toggleKeyboard()
    }

    function forwardKey(key, text, modifiers, autoRepeat) {
        if (panel)
            panel.forwardKey(key, text, modifiers, autoRepeat === true)
    }

    function setStatus(message) {
        if (panel)
            panel.statusMessage = message || ""
    }
}