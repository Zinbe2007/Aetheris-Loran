import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 极简高热区顶栏 (BrowserToolbar)
// =============================================================================
// 严格对齐 Aetheris 本地音乐应用暖色非拟物设计语言：
//   * 仅保留 7 个核心控件: 后退 / 前进 / 刷新·停止 / 合并地址·搜索栏 / 收藏 / 标签页 / 菜单
//   * 无多余 app 图标，大热区高间距适配 10-foot 大屏与手柄操作
//   * 地址栏支持键盘直输与 Enter 立即跳转/搜索；手柄 A 可呼出虚拟键盘
//   * 支持一键切换显隐（全屏沉浸浏览）
// =============================================================================

FocusScope {
    id: toolbar

    required property Theme theme
    required property var browser
    property bool active: false          // 当前是否处于 Toolbar 焦点模式
    property bool shown: true            // 是否显示（支持全屏沉浸隐藏）
    property bool loading: false
    property int progress: 0
    property int focusIndex: 3           // 默认聚焦合并地址/搜索栏
    property bool addressEditing: false

    readonly property int barHeight: theme.scale.h(78)

    signal actionRequested(string action)         // back | forward | reload | stop | bookmark | tabs | menu
    signal navigateSubmitted(string input)
    signal addressKeyboardRequested()
    signal exitToolbarRequested()                 // 下方向键 / B 退出顶栏回到 WebBrowse
    signal editingStateChanged(bool editing)

    readonly property var controls: [
        "back", "forward", "reload", "address", "bookmark", "tabs", "menu"
    ]

    readonly property bool isBookmarked: {
        var url = browser ? String(browser.activeUrl || "") : ""
        if (url === "") return false
        var list = browser.bookmarks || []
        for (var i = 0; i < list.length; ++i) {
            if (String(list[i].url || "") === url)
                return true
        }
        return false
    }

    readonly property string displayUrl: {
        if (!browser) return ""
        var u = String(browser.activeUrl || "")
        return (u === "about:blank") ? "" : u
    }

    function setFocusIndex(idx) {
        focusIndex = Math.max(0, Math.min(controls.length - 1, idx))
    }

    function focusDefault() {
        exitAddressEdit()
        focusIndex = 3
        forceActiveFocus()
    }

    function focusAddressForInput(openVirtualKeyboard) {
        focusIndex = 3
        addressEditing = true
        editingStateChanged(true)
        addressInput.text = toolbar.displayUrl
        addressInput.forceActiveFocus()
        addressInput.selectAll()
        if (openVirtualKeyboard === true)
            toolbar.addressKeyboardRequested()
    }

    function exitAddressEdit() {
        if (!addressEditing && !addressInput.activeFocus)
            return
        addressEditing = false
        editingStateChanged(false)
        addressInput.deselect()
        addressInput.text = toolbar.displayUrl
        toolbar.forceActiveFocus()
    }

    function submitAddress() {
        var raw = String(addressInput.text || "").trim()
        addressEditing = false
        editingStateChanged(false)
        if (raw !== "")
            toolbar.navigateSubmitted(raw)
        else
            toolbar.exitToolbarRequested()
    }

    function moveFocus(direction) {
        if (addressEditing)
            return
        if (direction === "left") {
            focusIndex = (focusIndex + controls.length - 1) % controls.length
        } else if (direction === "right") {
            focusIndex = (focusIndex + 1) % controls.length
        } else if (direction === "down") {
            toolbar.exitToolbarRequested()
        }
    }

    function activateFocused() {
        if (addressEditing) {
            submitAddress()
            return
        }
        var id = controls[focusIndex]
        if (!id) return
        if (id === "address") {
            focusAddressForInput(true)
            return
        }
        if (id === "reload" && toolbar.loading) {
            toolbar.actionRequested("stop")
            return
        }
        toolbar.actionRequested(id)
    }

    function isControlFocused(id) {
        return toolbar.active && !toolbar.addressEditing && controls[focusIndex] === id
    }

    onShownChanged: {
        if (!shown)
            exitAddressEdit()
    }
    onActiveChanged: {
        if (!active)
            exitAddressEdit()
    }
    onDisplayUrlChanged: {
        if (!addressEditing && !addressInput.activeFocus)
            addressInput.text = displayUrl
    }

    Keys.onLeftPressed: function(event) {
        if (addressEditing) { event.accepted = false; return }
        event.accepted = true
        moveFocus("left")
    }
    Keys.onRightPressed: function(event) {
        if (addressEditing) { event.accepted = false; return }
        event.accepted = true
        moveFocus("right")
    }
    Keys.onDownPressed: function(event) {
        if (addressEditing) { event.accepted = true; exitAddressEdit(); return }
        event.accepted = true
        moveFocus("down")
    }
    Keys.onUpPressed: function(event) {
        event.accepted = true
    }
    Keys.onReturnPressed: function(event) {
        event.accepted = true
        activateFocused()
    }
    Keys.onEnterPressed: function(event) {
        event.accepted = true
        activateFocused()
    }

    visible: height > 0.5
    height: shown ? barHeight : 0
    clip: true

    Behavior on height {
        NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
    }

    // 吸收顶栏上的所有点击与滚轮，杜绝穿透到底层网页
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true
        onWheel: function(wheel) { wheel.accepted = true }
    }

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: toolbar.barHeight
        color: toolbar.theme.paperElevated

        // 底部分隔线
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1
            color: toolbar.theme.hairline
        }

        // 加载进度条（仅载入中显示）
        Rectangle {
            visible: toolbar.loading
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 2.5
            color: toolbar.theme.paperSunken

            Rectangle {
                height: parent.height
                width: parent.width * Math.max(0.03, Math.min(1.0, toolbar.progress / 100.0))
                color: toolbar.theme.accentWarm
                Behavior on width { NumberAnimation { duration: 110 } }
            }
        }

        // 左侧导航簇: 后退 / 前进 / 刷新·停止
        Row {
            id: leftCluster
            anchors.left: parent.left
            anchors.leftMargin: toolbar.theme.scale.w(28)
            anchors.verticalCenter: parent.verticalCenter
            spacing: toolbar.theme.scale.w(10)

            ActionPillButton {
                theme: toolbar.theme
                glyph: "chevron-left"
                minWidth: toolbar.theme.scale.w(54)
                height: toolbar.theme.scale.h(48)
                padH: toolbar.theme.scale.w(14)
                disabled: !toolbar.browser || !toolbar.browser.activeCanGoBack
                focused: toolbar.isControlFocused("back")
                onActivated: {
                    toolbar.focusIndex = 0
                    toolbar.actionRequested("back")
                }
            }

            ActionPillButton {
                theme: toolbar.theme
                glyph: "chevron-right"
                minWidth: toolbar.theme.scale.w(54)
                height: toolbar.theme.scale.h(48)
                padH: toolbar.theme.scale.w(14)
                disabled: !toolbar.browser || !toolbar.browser.activeCanGoForward
                focused: toolbar.isControlFocused("forward")
                onActivated: {
                    toolbar.focusIndex = 1
                    toolbar.actionRequested("forward")
                }
            }

            ActionPillButton {
                theme: toolbar.theme
                glyph: toolbar.loading ? "close" : "refresh"
                minWidth: toolbar.theme.scale.w(54)
                height: toolbar.theme.scale.h(48)
                padH: toolbar.theme.scale.w(14)
                focused: toolbar.isControlFocused("reload")
                onActivated: {
                    toolbar.focusIndex = 2
                    toolbar.actionRequested(toolbar.loading ? "stop" : "reload")
                }
            }
        }

        // 中央合并地址 / 搜索栏（高热区 + 原生 TextInput 直达跳转）
        Rectangle {
            id: addressBox
            anchors.left: leftCluster.right
            anchors.leftMargin: toolbar.theme.scale.w(16)
            anchors.right: rightCluster.left
            anchors.rightMargin: toolbar.theme.scale.w(16)
            anchors.verticalCenter: parent.verticalCenter
            height: toolbar.theme.scale.h(50)
            radius: toolbar.theme.pagePillRadius
            readonly property bool boxFocused: toolbar.isControlFocused("address")
                || toolbar.addressEditing
                || addressInput.activeFocus
            color: boxFocused ? toolbar.theme.focusSurface : toolbar.theme.paperCard
            border.width: boxFocused ? toolbar.theme.shellFocusBorderWidth : 1
            border.color: boxFocused ? toolbar.theme.focusInk : toolbar.theme.hairlineStrong

            Behavior on color { ColorAnimation { duration: toolbar.theme.animDurationFast } }

            Row {
                anchors.fill: parent
                anchors.leftMargin: toolbar.theme.scale.w(18)
                anchors.rightMargin: toolbar.theme.scale.w(16)
                spacing: toolbar.theme.scale.w(10)

                LineGlyph {
                    anchors.verticalCenter: parent.verticalCenter
                    width: toolbar.theme.scale.w(18)
                    height: width
                    kind: (toolbar.browser && toolbar.browser.privateMode) ? "shield" : "search"
                    stroke: (toolbar.browser && toolbar.browser.privateMode)
                        ? toolbar.theme.accentWarm
                        : (addressBox.boxFocused ? toolbar.theme.ink : toolbar.theme.inkMuted)
                }

                Item {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - toolbar.theme.scale.w(108)
                    height: parent.height

                    Text {
                        visible: addressInput.text.length === 0
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: "搜索或输入网址"
                        font.family: toolbar.theme.fontFamily
                        font.pixelSize: toolbar.theme.pageRowTitleSize
                        color: toolbar.theme.inkMuted
                        elide: Text.ElideRight
                    }

                    TextInput {
                        id: addressInput
                        anchors.fill: parent
                        verticalAlignment: TextInput.AlignVCenter
                        font.family: toolbar.theme.fontFamily
                        font.pixelSize: toolbar.theme.pageRowTitleSize
                        color: toolbar.theme.ink
                        selectionColor: toolbar.theme.accentWarmSoft
                        selectedTextColor: toolbar.theme.ink
                        selectByMouse: true
                        clip: true
                        text: toolbar.displayUrl

                        onActiveFocusChanged: {
                            if (activeFocus) {
                                toolbar.focusIndex = 3
                                toolbar.addressEditing = true
                                toolbar.editingStateChanged(true)
                            }
                        }

                        onAccepted: toolbar.submitAddress()

                        Keys.onEscapePressed: function(event) {
                            event.accepted = true
                            toolbar.exitAddressEdit()
                        }
                    }
                }

                // 精简状态标签（加载百分比 / 隐私标识）
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: toolbar.loading || (toolbar.browser && toolbar.browser.privateMode)
                    text: toolbar.loading
                        ? (Math.max(0, Math.min(100, Math.round(toolbar.progress))) + "%")
                        : "隐私"
                    font.family: toolbar.theme.fontFamily
                    font.pixelSize: toolbar.theme.pageMetaSize
                    font.weight: Font.Medium
                    color: toolbar.theme.accentWarm
                }
            }

            MouseArea {
                anchors.fill: parent
                enabled: !toolbar.addressEditing
                cursorShape: Qt.IBeamCursor
                onClicked: toolbar.focusAddressForInput(false)
            }
        }

        // 右侧操作簇: 收藏 / 标签页 / 菜单
        Row {
            id: rightCluster
            anchors.right: parent.right
            anchors.rightMargin: toolbar.theme.scale.w(28)
            anchors.verticalCenter: parent.verticalCenter
            spacing: toolbar.theme.scale.w(10)

            ActionPillButton {
                theme: toolbar.theme
                glyph: "star"
                minWidth: toolbar.theme.scale.w(54)
                height: toolbar.theme.scale.h(48)
                padH: toolbar.theme.scale.w(14)
                active: toolbar.isBookmarked
                focused: toolbar.isControlFocused("bookmark")
                onActivated: {
                    toolbar.focusIndex = 4
                    toolbar.actionRequested("bookmark")
                }
            }

            ActionPillButton {
                theme: toolbar.theme
                glyph: "layers"
                label: String(toolbar.browser ? toolbar.browser.tabCount : 1)
                minWidth: toolbar.theme.scale.w(78)
                height: toolbar.theme.scale.h(48)
                padH: toolbar.theme.scale.w(16)
                focused: toolbar.isControlFocused("tabs")
                onActivated: {
                    toolbar.focusIndex = 5
                    toolbar.actionRequested("tabs")
                }
            }

            ActionPillButton {
                theme: toolbar.theme
                glyph: "sliders"
                label: "菜单"
                minWidth: toolbar.theme.scale.w(92)
                height: toolbar.theme.scale.h(48)
                padH: toolbar.theme.scale.w(16)
                focused: toolbar.isControlFocused("menu")
                onActivated: {
                    toolbar.focusIndex = 6
                    toolbar.actionRequested("menu")
                }
            }
        }
    }
}
