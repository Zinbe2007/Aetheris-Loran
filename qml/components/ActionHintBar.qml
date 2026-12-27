import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 全局唯一底部操作提示条 (ActionHintBar)
// =============================================================================
// 全系统唯一的操作指示实现（严禁任何页面或覆盖层自行手写底栏/圆标）。
// 视觉样式（A 绿色圆标 #587654、B 棕红圆标 #985A52、X/Y/LR/MENU 描边与字号、
// 底栏高度 48*uiScale、米白纸感底色 theme.paperElevated 与 1px 顶分割线）
// 仅在此组件与 ControllerKeyGlyph 内部定义一次。
//
// 支持通过 `hints`（或兼容别名 `actions`）传入语义提示数组，自动随：
//   - 页面上下文（首页 / 设置 / 第三方应用指针模式 / 后台多任务）
//   - 输入设备类型（gamepad / remote / keyboard_mouse）
// 动态切换显示内容。无有效提示时自动收起 (height=0) 并释放 exclusiveZone。
// =============================================================================

Item {
    id: bar

    property var theme: null
    property string deviceType: "unknown"   // gamepad | remote | keyboard_mouse | unknown
    // 可选兜底设备类型（默认键鼠，修复无遥控器环境下底栏空白问题）
    property string fallbackDeviceType: "keyboard_mouse"
    property var actions: []
    property alias hints: bar.actions
    property bool autoHidden: false
    property bool alwaysVisible: false
    property string modeBadge: ""
    // 单一数据源：由 Rust 实时广播的按键映射状态
    property bool swapAb: false
    property var effectiveBindings: ({})

    readonly property string normalizedDevice: {
        if (deviceType === "gamepad") return "gamepad"
        if (deviceType === "remote") return "remote"
        if (deviceType === "keyboard_mouse" || deviceType === "keyboardMouse") return "keyboard_mouse"
        if (fallbackDeviceType === "gamepad" || fallbackDeviceType === "remote"
                || fallbackDeviceType === "keyboard_mouse")
            return fallbackDeviceType
        return "unknown"
    }
    readonly property bool supported: alwaysVisible
                                      || normalizedDevice === "gamepad"
                                      || normalizedDevice === "remote"
                                      || normalizedDevice === "keyboard_mouse"
    readonly property bool isKeyboardMouse: normalizedDevice === "keyboard_mouse"
    readonly property real uiScale: theme ? theme.uiScale : 1.0
    readonly property int barHeight: Math.round(48 * uiScale)
    readonly property color barBg: theme ? theme.paperElevated : "#FAF7F0"
    readonly property color barLine: theme ? theme.hairline : "#DCD3C4"
    readonly property color barInk: theme ? theme.ink : "#2E2A24"
    readonly property color barInkSecondary: theme ? theme.inkSecondary : "#625B51"

    readonly property var projected: {
        var result = []
        if (!actions || actions.length === 0)
            return result
        var dev = normalizedDevice
        if (dev === "unknown")
            return result
        for (var i = 0; i < actions.length; ++i) {
            var action = actions[i]
            if (!action || action.enabled === false)
                continue
            var key = ""
            var lbl = String(action.label || "")
            var kbdBadge = false
            var useGlyphInKbd = false
            if (dev === "gamepad") {
                var dynamicGp = dynamicActionKey("gamepad", action.id)
                if (dynamicGp !== null) {
                    key = dynamicGp
                } else {
                    key = action.gamepad !== undefined ? String(action.gamepad) : defaultGamepadKey(action.id)
                }
                if (action.gamepadLabel !== undefined)
                    lbl = String(action.gamepadLabel)
            } else if (dev === "remote") {
                var dynamicRm = dynamicActionKey("remote", action.id)
                if (dynamicRm !== null) {
                    key = dynamicRm
                } else {
                    key = action.remote !== undefined ? String(action.remote) : defaultRemoteKey(action.id)
                }
                if (action.remoteLabel !== undefined)
                    lbl = String(action.remoteLabel)
            } else if (dev === "keyboard_mouse") {
                if (action.glyphInKbd === true) {
                    var dynamicKbdGlyph = dynamicActionKey("gamepad", action.id)
                    key = dynamicKbdGlyph !== null ? dynamicKbdGlyph
                          : (action.gamepad !== undefined ? String(action.gamepad) : defaultGamepadKey(action.id))
                    useGlyphInKbd = true
                } else {
                    var dynamicKbd = dynamicActionKey("keyboard_mouse", action.id)
                    key = dynamicKbd !== null ? dynamicKbd
                          : (action.kbd !== undefined ? String(action.kbd) : defaultKbdKey(action.id))
                    lbl = action.kbdLabel !== undefined ? String(action.kbdLabel) : defaultKbdLabel(action.id, lbl)
                    kbdBadge = true
                }
            }
            if (key.length === 0)
                continue
            result.push({
                id: String(action.id || i),
                key: key,
                label: lbl,
                kbdBadge: kbdBadge && !useGlyphInKbd
            })
        }
        return result
    }

    ListModel {
        id: actionListModel
    }

    function syncModel() {
        var list = bar.projected || []
        var i = 0
        var existingCount = actionListModel.count
        var minLen = Math.min(existingCount, list.length)
        for (i = 0; i < minLen; ++i) {
            var row = actionListModel.get(i)
            var target = list[i]
            if (row.actionId !== target.id)
                actionListModel.setProperty(i, "actionId", target.id)
            if (row.key !== target.key)
                actionListModel.setProperty(i, "key", target.key)
            if (row.label !== target.label)
                actionListModel.setProperty(i, "label", target.label)
            if (row.kbdBadge !== target.kbdBadge)
                actionListModel.setProperty(i, "kbdBadge", target.kbdBadge)
        }
        if (list.length > existingCount) {
            for (i = existingCount; i < list.length; ++i) {
                actionListModel.append({
                    actionId: list[i].id,
                    key: list[i].key,
                    label: list[i].label,
                    kbdBadge: list[i].kbdBadge
                })
            }
        } else if (existingCount > list.length) {
            actionListModel.remove(list.length, existingCount - list.length)
        }
    }

    onProjectedChanged: syncModel()
    Component.onCompleted: syncModel()

    // Return live bound keycap (or null to fall back to action's declared glyph).
    // Guarantees swap_ab and custom rebinds update EVERY page immediately.
    function dynamicActionKey(dev, id) {
        if (dev === "gamepad") {
            if (id === "confirm" || id === "open" || id === "play" || id === "click")
                return resolveBoundKey("gamepad", "confirm")
            if (id === "back" || id === "cancel")
                return resolveBoundKey("gamepad", "back")
            if (id === "mute")
                return resolveBoundKey("gamepad", "mute")
            if (id === "volume") {
                var vd = resolveBoundKey("gamepad", "volume_down")
                var vu = resolveBoundKey("gamepad", "volume_up")
                return (vd.length > 0 && vu.length > 0) ? (vd + "/" + vu) : ""
            }
            if (id === "multitask" || id === "system")
                return resolveBoundKey("gamepad", "open_multitask")
            if (id === "prevTab")
                return resolveBoundKey("gamepad", "prev_tab")
            if (id === "nextTab")
                return resolveBoundKey("gamepad", "next_tab")
            if (id === "menu" || id === "options" || id === "details" || id === "close")
                return resolveBoundKey("gamepad", "context_menu")
            if (id === "search" || id === "drawer" || id === "queue")
                return resolveBoundKey("gamepad", "search")
        } else if (dev === "remote") {
            if (id === "confirm" || id === "open" || id === "play")
                return resolveBoundKey("remote", "confirm")
            if (id === "back" || id === "cancel")
                return resolveBoundKey("remote", "back")
            if (id === "home")
                return resolveBoundKey("remote", "home")
            if (id === "multitask" || id === "system")
                return resolveBoundKey("remote", "open_multitask")
            if (id === "menu" || id === "options" || id === "details" || id === "close")
                return resolveBoundKey("remote", "context_menu")
            if (id === "search" || id === "drawer" || id === "queue")
                return resolveBoundKey("remote", "search")
            if (id === "volume") {
                var rvd = resolveBoundKey("remote", "volume_down")
                var rvu = resolveBoundKey("remote", "volume_up")
                return (rvd.length > 0 && rvu.length > 0) ? (rvd + "/" + rvu) : ""
            }
            if (id === "mute")
                return resolveBoundKey("remote", "mute")
            if (id === "prevTab")
                return resolveBoundKey("remote", "prev_tab")
            if (id === "nextTab")
                return resolveBoundKey("remote", "next_tab")
        } else if (dev === "keyboard_mouse") {
            if (id === "confirm" || id === "open" || id === "play")
                return formatKbdKey(resolveBoundKey("keyboard_mouse", "confirm"))
            if (id === "back" || id === "cancel")
                return formatKbdKey(resolveBoundKey("keyboard_mouse", "back"))
            if (id === "multitask" || id === "system")
                return formatKbdKey(resolveBoundKey("keyboard_mouse", "open_multitask"))
            if (id === "menu" || id === "options" || id === "details")
                return formatKbdKey(resolveBoundKey("keyboard_mouse", "context_menu"))
            if (id === "search" || id === "drawer" || id === "queue")
                return formatKbdKey(resolveBoundKey("keyboard_mouse", "search"))
            if (id === "prevTab")
                return formatKbdKey(resolveBoundKey("keyboard_mouse", "prev_tab"))
            if (id === "nextTab")
                return formatKbdKey(resolveBoundKey("keyboard_mouse", "next_tab"))
            if (id === "volume") {
                var kvd = resolveBoundKey("keyboard_mouse", "volume_down")
                var kvu = resolveBoundKey("keyboard_mouse", "volume_up")
                return (kvd.length > 0 && kvu.length > 0) ? (formatKbdKey(kvd) + "/" + formatKbdKey(kvu)) : ""
            }
            if (id === "mute")
                return formatKbdKey(resolveBoundKey("keyboard_mouse", "mute"))
        }
        return null
    }

    function formatKbdKey(tok) {
        var t = String(tok || "")
        if (t === "ENTER") return "Enter"
        if (t === "ESC") return "Esc"
        if (t === "ALT+TAB") return "Alt+Tab"
        if (t === "CONTEXT_MENU") return "Menu"
        if (t === "CTRL+K") return "Ctrl+K"
        if (t === "PGUP") return "PgUp"
        if (t === "PGDN") return "PgDn"
        if (t === "XF86VOL-") return "Vol-"
        if (t === "XF86VOL+") return "Vol+"
        if (t === "XF86MUTE") return "静音键"
        return t
    }

    function resolveBoundKey(dev, actionId) {
        var bindings = (effectiveBindings && effectiveBindings[dev]) ? effectiveBindings[dev] : null
        if (bindings && bindings[actionId] !== undefined)
            return String(bindings[actionId] || "")
        if (dev === "gamepad") {
            if (actionId === "confirm") return swapAb ? "B" : "A"
            if (actionId === "back") return swapAb ? "A" : "B"
            if (actionId === "open_multitask") return "GUIDE"
            if (actionId === "context_menu") return "X"
            if (actionId === "search") return "Y"
            if (actionId === "prev_tab") return "LB"
            if (actionId === "next_tab") return "RB"
            if (actionId === "volume_down") return "LT"
            if (actionId === "volume_up") return "RT"
            if (actionId === "mute") return "R3"
        } else if (dev === "remote") {
            if (actionId === "confirm") return "OK"
            if (actionId === "back") return "BACK"
            if (actionId === "open_multitask") return "APPSELECT"
            if (actionId === "context_menu") return "MENU"
            if (actionId === "prev_tab") return "CH-"
            if (actionId === "next_tab") return "CH+"
            if (actionId === "volume_down") return "VOL-"
            if (actionId === "volume_up") return "VOL+"
            if (actionId === "mute") return "MUTE"
        } else if (dev === "keyboard_mouse") {
            if (actionId === "confirm") return "ENTER"
            if (actionId === "back") return "ESC"
            if (actionId === "open_multitask") return "ALT+TAB"
            if (actionId === "context_menu") return "CONTEXT_MENU"
            if (actionId === "search") return "CTRL+K"
            if (actionId === "prev_tab") return "PGUP"
            if (actionId === "next_tab") return "PGDN"
            if (actionId === "volume_down") return "XF86VOL-"
            if (actionId === "volume_up") return "XF86VOL+"
            if (actionId === "mute") return "XF86MUTE"
        }
        return ""
    }

    function defaultGamepadKey(id) {
        if (id === "confirm" || id === "open" || id === "play" || id === "click") return resolveBoundKey("gamepad", "confirm")
        if (id === "back" || id === "cancel") return resolveBoundKey("gamepad", "back")
        if (id === "rightClick" || id === "menu" || id === "options" || id === "details" || id === "close") return resolveBoundKey("gamepad", "context_menu")
        if (id === "sort" || id === "queue" || id === "drawer" || id === "search") return resolveBoundKey("gamepad", "search")
        if (id === "prevTab") return resolveBoundKey("gamepad", "prev_tab")
        if (id === "nextTab") return resolveBoundKey("gamepad", "next_tab")
        if (id === "switch") return "LR"
        if (id === "move") return "LS"
        if (id === "scroll") return "RS"
        if (id === "mute") return resolveBoundKey("gamepad", "mute")
        if (id === "volume") {
            var vd = resolveBoundKey("gamepad", "volume_down")
            var vu = resolveBoundKey("gamepad", "volume_up")
            if (vd.length > 0 && vu.length > 0) return vd + "/" + vu
            return ""
        }
        if (id === "multitask" || id === "system") return resolveBoundKey("gamepad", "open_multitask")
        return ""
    }

    function defaultRemoteKey(id) {
        if (id === "confirm" || id === "open" || id === "play") return resolveBoundKey("remote", "confirm")
        if (id === "back" || id === "cancel") return resolveBoundKey("remote", "back")
        if (id === "close") return "MENU"
        if (id === "switch") return "LR"
        if (id === "menu" || id === "options" || id === "details") return resolveBoundKey("remote", "context_menu")
        if (id === "home") return "HOME"
        if (id === "move") return "DPAD"
        if (id === "playPause") return "PLAYPAUSE"
        if (id === "prevTab") return resolveBoundKey("remote", "prev_tab")
        if (id === "nextTab") return resolveBoundKey("remote", "next_tab")
        if (id === "volume") return "VOL"
        if (id === "mute") return resolveBoundKey("remote", "mute")
        if (id === "multitask" || id === "system") return "长按 Home"
        return ""
    }

    function defaultKbdKey(id) {
        if (id === "confirm" || id === "open" || id === "play") return "Enter"
        if (id === "back" || id === "cancel") return "Esc"
        if (id === "prevTab") return "PgUp"
        if (id === "nextTab") return "PgDn"
        if (id === "menu" || id === "options" || id === "details") return "右键 / Menu"
        if (id === "search") return "Ctrl+K"
        if (id === "close") return "Delete"
        if (id === "mute") return "静音键"
        if (id === "multitask" || id === "system") return "Alt+Tab"
        return ""
    }

    function defaultKbdLabel(id, fallback) {
        if (id === "back" || id === "cancel") return "返回"
        if (id === "multitask" || id === "system") return "多任务"
        return fallback
    }

    readonly property bool barActive: supported && projected.length > 0
    readonly property bool hasContent: barActive
    height: barActive ? barHeight : 0
    opacity: (barActive && !autoHidden) ? 1.0 : 0.0
    visible: height > 0 && opacity > 0.001

    Behavior on opacity {
        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
    }

    Rectangle {
        visible: bar.barActive
        anchors.fill: parent
        color: bar.barBg

        Rectangle {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: 1
            color: bar.barLine
        }
    }

    Rectangle {
        visible: bar.barActive && bar.modeBadge.length > 0
        anchors.left: parent.left
        anchors.leftMargin: Math.round(24 * bar.uiScale)
        anchors.verticalCenter: parent.verticalCenter
        height: Math.round(24 * bar.uiScale)
        width: badgeText.implicitWidth + Math.round(18 * bar.uiScale)
        radius: Math.round(12 * bar.uiScale)
        color: Qt.rgba(bar.barInk.r, bar.barInk.g, bar.barInk.b, 0.10)
        border.width: 1
        border.color: bar.barLine

        Text {
            id: badgeText
            anchors.centerIn: parent
            text: bar.modeBadge
            font.family: bar.theme ? bar.theme.fontFamily : "MiSans"
            font.pixelSize: Math.round(12 * bar.uiScale)
            font.weight: Font.DemiBold
            color: bar.barInk
        }
    }

    Row {
        id: actionRow
        visible: bar.barActive
        anchors.centerIn: parent
        spacing: Math.round(24 * bar.uiScale)

        Repeater {
            model: actionListModel

            delegate: Row {
                required property string key
                required property string label
                required property bool kbdBadge
                spacing: Math.round(7 * bar.uiScale)
                anchors.verticalCenter: parent.verticalCenter

                ControllerKeyGlyph {
                    visible: !kbdBadge
                    width: Math.round(24 * bar.uiScale)
                    height: width
                    kind: key
                    ink: bar.barInk
                    anchors.verticalCenter: parent.verticalCenter
                }

                Rectangle {
                    visible: kbdBadge
                    height: Math.round(24 * bar.uiScale)
                    width: kbdText.implicitWidth + Math.round(14 * bar.uiScale)
                    radius: Math.round(6 * bar.uiScale)
                    color: Qt.rgba(bar.barInk.r, bar.barInk.g, bar.barInk.b, 0.08)
                    border.width: 1
                    border.color: Qt.rgba(bar.barInk.r, bar.barInk.g, bar.barInk.b, 0.28)
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        id: kbdText
                        anchors.centerIn: parent
                        text: key
                        color: bar.barInk
                        font.pixelSize: Math.round(12 * bar.uiScale)
                        font.family: bar.theme ? bar.theme.fontFamily : "MiSans"
                        font.weight: Font.DemiBold
                    }
                }

                Text {
                    text: label
                    color: bar.barInkSecondary
                    font.pixelSize: Math.round(13 * bar.uiScale)
                    font.family: bar.theme ? bar.theme.fontFamily : "MiSans"
                    font.weight: Font.Medium
                    elide: Text.ElideRight
                    width: Math.min(implicitWidth, Math.round(136 * bar.uiScale))
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }
}
