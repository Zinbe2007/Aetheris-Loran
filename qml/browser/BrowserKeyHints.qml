import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 底部防闪烁按键提示栏 (BrowserKeyHints)
// =============================================================================
// 严格对齐 Aetheris 本地音乐应用视觉规范（暖米白/低饱和炭墨、MiSans 字体）：
//   * 屏幕底部唯一按键提示条，去掉页面其他零碎提示
//   * 使用持久 ListModel 原地更新 + 120ms 模式切换迟滞，彻底杜绝闪烁
//   * 按 inputMode 动态切换:
//       - WebBrowse: [LS] 光标  [RS] 滚动  [A] 点击  [B] 返回  [X] 地址栏  [Y] 菜单
//       - StartPage: [LS] 移动  [A] 打开  [X] 搜索  [Y] 菜单  [B] 退出
//       - Toolbar:   [LS] 切换  [A] 确认  [X] 输入  [Y] 菜单  [B] 收起
//       - Overlay:   [↑↓] 选择  [A] 确认  [B] 关闭
// =============================================================================

Item {
    id: hints

    required property Theme theme
    property string inputMode: "StartPage"    // StartPage | WebBrowse | Toolbar | Overlay
    property string overlayKind: ""           // "" | menu | tabs | library | settings | find | zoom
    property string deviceType: "keyboard_mouse" // keyboard_mouse | gamepad | remote
    property bool editingText: false
    property bool suppressed: false           // 系统弹窗 / 全局输入法打开时隐藏

    readonly property string normalizedDevice: {
        if (deviceType === "gamepad") return "gamepad"
        if (deviceType === "remote") return "remote"
        return "keyboard_mouse"
    }

    readonly property int barHeight: theme.scale.h(46)
    property string _stableMode: "StartPage"
    property string _stableOverlay: ""
    property string _stableDevice: "keyboard_mouse"
    property bool _stableEditing: false

    height: suppressed ? 0 : barHeight
    opacity: suppressed ? 0.0 : 1.0
    visible: opacity > 0.001

    Behavior on opacity {
        NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
    }

    // 迟滞防闪烁：避免瞬态模式抖动导致提示文字闪烁
    Timer {
        id: modeSyncTimer
        interval: 100
        repeat: false
        onTriggered: {
            hints._stableMode = hints.inputMode
            hints._stableOverlay = hints.overlayKind
            hints._stableDevice = hints.normalizedDevice
            hints._stableEditing = hints.editingText
            hints.syncModel()
        }
    }

    onNormalizedDeviceChanged: {
        modeSyncTimer.stop()
        _stableMode = inputMode
        _stableOverlay = overlayKind
        _stableDevice = normalizedDevice
        _stableEditing = editingText
        syncModel()
    }

    onInputModeChanged: {
        // 进出 Overlay 立即切换（无延迟），其余模式过渡加 100ms 防抖
        if (inputMode === "Overlay" || _stableMode === "Overlay") {
            modeSyncTimer.stop()
            _stableMode = inputMode
            _stableOverlay = overlayKind
            _stableEditing = editingText
            syncModel()
        } else {
            modeSyncTimer.restart()
        }
    }
    onOverlayKindChanged: modeSyncTimer.restart()
    onEditingTextChanged: {
        modeSyncTimer.stop()
        _stableEditing = editingText
        syncModel()
    }

    ListModel {
        id: hintModel
    }

    function computeHints() {
        const dev = _stableDevice

        // Keyboard/mouse mode: NEVER show gamepad glyphs (A/B/X/Y/LS/RS/LB/RB).
        if (dev === "keyboard_mouse") {
            if (_stableEditing) {
                return [
                    { key: "Enter", label: "前往",     glyphKind: "BADGE" },
                    { key: "Esc",   label: "取消输入", glyphKind: "BADGE" }
                ]
            }
            if (_stableMode === "Overlay") {
                if (_stableOverlay === "tabs") {
                    return [
                        { key: "UD",  label: "切换",     glyphKind: "BADGE" },
                        { key: "Enter", label: "打开",   glyphKind: "BADGE" },
                        { key: "Del", label: "关闭标签", glyphKind: "BADGE" },
                        { key: "Esc", label: "关闭",     glyphKind: "BADGE" }
                    ]
                }
                if (_stableOverlay === "find" || _stableOverlay === "zoom") {
                    return [
                        { key: "LR",    label: "调节", glyphKind: "BADGE" },
                        { key: "Enter", label: "确认", glyphKind: "BADGE" },
                        { key: "Esc",   label: "关闭", glyphKind: "BADGE" }
                    ]
                }
                return [
                    { key: "UD",    label: "选择", glyphKind: "BADGE" },
                    { key: "Enter", label: "确认", glyphKind: "BADGE" },
                    { key: "Esc",   label: "关闭", glyphKind: "BADGE" }
                ]
            }
            if (_stableMode === "Toolbar") {
                return [
                    { key: "点击",   label: "操作",   glyphKind: "BADGE" },
                    { key: "Ctrl+L", label: "地址栏", glyphKind: "BADGE" },
                    { key: "F5",     label: "刷新",   glyphKind: "BADGE" },
                    { key: "Esc",    label: "收起",   glyphKind: "BADGE" }
                ]
            }
            if (_stableMode === "WebBrowse") {
                return [
                    { key: "Alt+←",    label: "后退",   glyphKind: "BADGE" },
                    { key: "Ctrl+L",   label: "地址栏", glyphKind: "BADGE" },
                    { key: "Ctrl+T",   label: "新标签", glyphKind: "BADGE" },
                    { key: "Ctrl+Tab", label: "切标签", glyphKind: "BADGE" },
                    { key: "F10",      label: "菜单",   glyphKind: "BADGE" }
                ]
            }
            // StartPage (keyboard_mouse)
            return [
                { key: "点击",   label: "打开",   glyphKind: "BADGE" },
                { key: "Ctrl+L", label: "搜索",   glyphKind: "BADGE" },
                { key: "Ctrl+T", label: "新标签", glyphKind: "BADGE" },
                { key: "F10",    label: "菜单",   glyphKind: "BADGE" },
                { key: "Esc",    label: "退出",   glyphKind: "BADGE" }
            ]
        }

        // Remote mode: TV remote hints
        if (dev === "remote") {
            if (_stableEditing) {
                return [
                    { key: "OK",   label: "前往",     glyphKind: "OK" },
                    { key: "BACK", label: "取消输入", glyphKind: "BACK" }
                ]
            }
            if (_stableMode === "Overlay") {
                return [
                    { key: "DPAD", label: "选择", glyphKind: "DPAD" },
                    { key: "OK",   label: "确认", glyphKind: "OK" },
                    { key: "BACK", label: "关闭", glyphKind: "BACK" }
                ]
            }
            return [
                { key: "DPAD", label: "移动", glyphKind: "DPAD" },
                { key: "OK",   label: "确认", glyphKind: "OK" },
                { key: "BACK", label: "返回", glyphKind: "BACK" },
                { key: "MENU", label: "菜单", glyphKind: "MENU" }
            ]
        }

        // Gamepad mode
        if (_stableEditing) {
            return [
                { key: "Enter", label: "前往",     glyphKind: "BADGE" },
                { key: "B",     label: "取消输入", glyphKind: "B" }
            ]
        }
        if (_stableMode === "Overlay") {
            if (_stableOverlay === "tabs") {
                return [
                    { key: "DPAD", label: "切换",     glyphKind: "DPAD" },
                    { key: "A",    label: "打开",     glyphKind: "A" },
                    { key: "X",    label: "关闭标签", glyphKind: "X" },
                    { key: "B",    label: "关闭",     glyphKind: "B" }
                ]
            }
            if (_stableOverlay === "find" || _stableOverlay === "zoom") {
                return [
                    { key: "LR", label: "调节", glyphKind: "DPAD" },
                    { key: "A",  label: "确认", glyphKind: "A" },
                    { key: "B",  label: "关闭", glyphKind: "B" }
                ]
            }
            return [
                { key: "UD", label: "选择", glyphKind: "DPAD" },
                { key: "A",  label: "确认", glyphKind: "A" },
                { key: "B",  label: "关闭", glyphKind: "B" }
            ]
        }
        if (_stableMode === "Toolbar") {
            return [
                { key: "LS", label: "切换", glyphKind: "LS" },
                { key: "A",  label: "确认", glyphKind: "A" },
                { key: "X",  label: "输入", glyphKind: "X" },
                { key: "Y",  label: "菜单", glyphKind: "Y" },
                { key: "B",  label: "收起", glyphKind: "B" }
            ]
        }
        if (_stableMode === "WebBrowse") {
            return [
                { key: "LS", label: "光标",   glyphKind: "LS" },
                { key: "RS", label: "滚动",   glyphKind: "RS" },
                { key: "A",  label: "点击",   glyphKind: "A" },
                { key: "B",  label: "返回",   glyphKind: "B" },
                { key: "X",  label: "地址栏", glyphKind: "X" },
                { key: "Y",  label: "菜单",   glyphKind: "Y" },
                { key: "LB", label: "切标签", glyphKind: "BADGE" }
            ]
        }
        // StartPage
        return [
            { key: "LS", label: "移动",   glyphKind: "LS" },
            { key: "A",  label: "打开",   glyphKind: "A" },
            { key: "X",  label: "搜索",   glyphKind: "X" },
            { key: "Y",  label: "菜单",   glyphKind: "Y" },
            { key: "B",  label: "退出",   glyphKind: "B" }
        ]
    }

    // 原地更新 ListModel，避免 Repeater 委托反复销毁/重建造成的闪烁
    function syncModel() {
        var list = computeHints()
        var existing = hintModel.count
        var minLen = Math.min(existing, list.length)
        for (var i = 0; i < minLen; ++i) {
            var row = hintModel.get(i)
            var next = list[i]
            if (row.key !== next.key) hintModel.setProperty(i, "key", next.key)
            if (row.label !== next.label) hintModel.setProperty(i, "label", next.label)
            if (row.glyphKind !== next.glyphKind) hintModel.setProperty(i, "glyphKind", next.glyphKind)
        }
        if (list.length > existing) {
            for (var j = existing; j < list.length; ++j)
                hintModel.append(list[j])
        } else if (existing > list.length) {
            hintModel.remove(list.length, existing - list.length)
        }
    }

    Component.onCompleted: {
        _stableMode = inputMode
        _stableOverlay = overlayKind
        _stableDevice = normalizedDevice
        _stableEditing = editingText
        syncModel()
    }

    // 吸收鼠标/滚轮，防止穿透到底层 WebView
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true
        onWheel: function(wheel) { wheel.accepted = true }
    }

    Rectangle {
        anchors.fill: parent
        color: hints.theme.paperElevated

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 1
            color: hints.theme.hairline
        }

        Row {
            id: hintRow
            anchors.centerIn: parent
            spacing: hints.theme.scale.w(24)

            Repeater {
                model: hintModel

                delegate: Row {
                    required property string key
                    required property string label
                    required property string glyphKind
                    spacing: hints.theme.scale.w(7)
                    anchors.verticalCenter: parent.verticalCenter

                    // 方向键/键鼠提示用清晰胶囊文字，手柄/遥控器使用统一矢量按键图标
                    Rectangle {
                        visible: glyphKind === "BADGE" || key === "UD" || key === "LR" || key === "Enter" || key === "LB"
                        anchors.verticalCenter: parent.verticalCenter
                        height: hints.theme.scale.h(22)
                        width: badgeLabel.implicitWidth + hints.theme.scale.w(12)
                        radius: hints.theme.scale.w(6)
                        color: "transparent"
                        border.width: 1.5
                        border.color: hints.theme.inkSecondary

                        Text {
                            id: badgeLabel
                            anchors.centerIn: parent
                            text: key === "UD" ? "↑↓"
                                : (key === "LR" ? "←→"
                                : (key === "LB" ? "LB/RB" : key))
                            font.family: hints.theme.fontFamily
                            font.pixelSize: hints.theme.scale.font(10.5)
                            font.weight: Font.DemiBold
                            color: hints.theme.ink
                        }
                    }

                    ControllerKeyGlyph {
                        visible: !(glyphKind === "BADGE" || key === "UD" || key === "LR" || key === "Enter" || key === "LB")
                        anchors.verticalCenter: parent.verticalCenter
                        width: hints.theme.scale.w(22)
                        height: width
                        kind: glyphKind
                        ink: hints.theme.ink
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: label
                        font.family: hints.theme.fontFamily
                        font.pixelSize: hints.theme.scale.font(12.5)
                        font.weight: Font.Medium
                        color: hints.theme.inkSecondary
                    }
                }
            }
        }
    }
}
