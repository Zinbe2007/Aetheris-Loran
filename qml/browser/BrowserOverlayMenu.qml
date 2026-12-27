import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 模态快捷菜单抽屉 (BrowserOverlayMenu)
// =============================================================================
// 严格对齐 Aetheris 本地音乐应用抽屉规格：
//   * 绝对模态锁：完全吞掉方向键、点击、悬停和鼠标滚轮事件，严禁穿透到底层 WebView
//   * 列表超出高度时仅在菜单内部 ListView 滚动（StopAtBounds + positionViewAtIndex）
//   * 内置快捷档位缩放（150% / 125% / 100%），方向键左右切换，A 键立即应用
//   * 精简实用：刷新、前进、收藏、缩放档位、新建/关闭标签、返回起始页、顶栏显隐、
//     以及常用管理入口（标签页/历史/收藏/下载/查找/设置/退出）
// =============================================================================

FocusScope {
    id: menu

    required property Theme theme
    required property var browser
    property var systemService: null
    property bool active: false
    property bool toolbarVisible: true
    property bool loading: false
    property int focusIndex: 0
    property int zoomPresetIndex: 0    // 0: 150%, 1: 125%, 2: 100%

    readonly property var zoomPresets: [
        { label: "150%", value: 1.5 },
        { label: "125%", value: 1.25 },
        { label: "100%", value: 1.0 }
    ]

    signal actionRequested(string action)
    signal zoomSelected(real zoomValue)
    signal closeRequested()

    readonly property real currentZoom: {
        if (!browser) return 1.5
        var info = browser.activeTabInfo
        if (info && info.zoom !== undefined)
            return Number(info.zoom)
        var s = browser.settings || ({})
        return s["defaultZoom"] !== undefined ? Number(s["defaultZoom"]) : 1.5
    }

    readonly property bool activeBookmarked: {
        if (!browser) return false
        var url = String(browser.activeUrl || "")
        if (url === "") return false
        var list = browser.bookmarks || []
        for (var i = 0; i < list.length; ++i) {
            if (String(list[i].url || "") === url) return true
        }
        return false
    }

    readonly property var items: [
        { id: loading ? "stop" : "reload", kind: "row", glyph: loading ? "close" : "refresh",
          title: loading ? "停止加载" : "刷新", subtitle: "" },
        { id: "forward",   kind: "row",  glyph: "chevron-right", title: "前进",
          subtitle: (browser && browser.activeCanGoForward) ? "" : "无前进历史" },
        { id: "bookmark",  kind: "row",  glyph: "star",
          title: activeBookmarked ? "取消收藏" : "收藏当前页", subtitle: "" },
        { id: "zoom",      kind: "zoom", glyph: "resize",        title: "页面缩放",
          subtitle: "" },
        { id: "newTab",    kind: "row",  glyph: "plus",          title: "新建标签页", subtitle: "" },
        { id: "closeTab",  kind: "row",  glyph: "close",         title: "关闭当前标签", subtitle: "" },
        { id: "home",      kind: "row",  glyph: "home",          title: "返回起始页", subtitle: "" },
        { id: "toggleToolbar", kind: "row", glyph: "display",
          title: toolbarVisible ? "隐藏顶栏" : "显示顶栏",
          subtitle: "" },
        { id: "tabs",      kind: "row",  glyph: "layers",        title: "标签页管理", subtitle: String(browser ? browser.tabCount : 1) + " 个打开标签" },
        { id: "history",   kind: "row",  glyph: "clock",         title: "历史记录", subtitle: "" },
        { id: "bookmarks", kind: "row",  glyph: "star",          title: "收藏夹", subtitle: "" },
        { id: "downloads", kind: "row",  glyph: "download",      title: "下载管理", subtitle: "" },
        { id: "find",      kind: "row",  glyph: "search",        title: "页内查找", subtitle: "" },
        { id: "desktop",   kind: "row",  glyph: "display",
          title: (browser && browser.settings && browser.settings["desktopUserAgent"] === false) ? "切回桌面版" : "切换移动版",
          subtitle: "" },
        { id: "private",   kind: "row",  glyph: "shield",
          title: (browser && browser.privateMode) ? "退出隐私浏览" : "开启隐私浏览",
          subtitle: (browser && browser.privateMode) ? "不保存浏览记录" : "" },
        { id: "settings",  kind: "row",  glyph: "settings",      title: "浏览器设置", subtitle: "" },
        { id: "exit",      kind: "row",  glyph: "close",         title: "退出浏览器", subtitle: "" }
    ]

    function syncZoomPresetIndex() {
        var z = currentZoom
        var best = 0
        for (var i = 0; i < zoomPresets.length; ++i) {
            if (Math.abs(zoomPresets[i].value - z) < Math.abs(zoomPresets[best].value - z))
                best = i
        }
        zoomPresetIndex = best
    }

    function focusDefault() {
        focusIndex = 0
        syncZoomPresetIndex()
        forceActiveFocus()
        Qt.callLater(function() {
            if (menuList)
                menuList.positionViewAtIndex(0, ListView.Beginning)
        })
    }

    function moveFocus(direction) {
        if (direction === "up") {
            focusIndex = Math.max(0, focusIndex - 1)
            if (menuList)
                menuList.positionViewAtIndex(focusIndex, ListView.Contain)
        } else if (direction === "down") {
            focusIndex = Math.min(items.length - 1, focusIndex + 1)
            if (menuList)
                menuList.positionViewAtIndex(focusIndex, ListView.Contain)
        } else if (direction === "left" || direction === "right") {
            var cur = items[focusIndex]
            if (cur && cur.kind === "zoom") {
                if (direction === "left")
                    zoomPresetIndex = Math.max(0, zoomPresetIndex - 1)
                else
                    zoomPresetIndex = Math.min(zoomPresets.length - 1, zoomPresetIndex + 1)
                menu.zoomSelected(zoomPresets[zoomPresetIndex].value)
            }
        }
    }

    function activate() {
        var item = items[focusIndex]
        if (!item) return
        if (item.kind === "zoom") {
            menu.zoomSelected(zoomPresets[zoomPresetIndex].value)
            return
        }
        menu.actionRequested(item.id)
    }

    Keys.onUpPressed: function(event) { event.accepted = true; moveFocus("up") }
    Keys.onDownPressed: function(event) { event.accepted = true; moveFocus("down") }
    Keys.onLeftPressed: function(event) { event.accepted = true; moveFocus("left") }
    Keys.onRightPressed: function(event) { event.accepted = true; moveFocus("right") }
    Keys.onReturnPressed: function(event) { event.accepted = true; activate() }
    Keys.onEnterPressed: function(event) { event.accepted = true; activate() }
    Keys.onSelectPressed: function(event) { event.accepted = true; activate() }
    Keys.onPressed: function(event) {
        // 严格吞掉其他方向/导航键，绝不向下渗透
        if (event.key !== Qt.Key_Escape && event.key !== Qt.Key_Back)
            event.accepted = true
    }

    onActiveChanged: {
        if (active) focusDefault()
    }

    // 模态遮罩：全屏截获鼠标点击与滚轮，杜绝滚动穿透到底层 WebView
    Rectangle {
        anchors.fill: parent
        opacity: menu.active ? 1.0 : 0.0
        visible: opacity > 0.001
        color: Qt.rgba(menu.theme.scrim.r, menu.theme.scrim.g, menu.theme.scrim.b, 0.40)

        Behavior on opacity { NumberAnimation { duration: menu.theme.animDurationFast } }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            onClicked: menu.closeRequested()
            onWheel: function(wheel) { wheel.accepted = true }
        }
    }

    // 右侧抽屉面板
    Rectangle {
        id: drawer
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        width: Math.min(parent.width * 0.88, menu.theme.scale.w(460))
        color: menu.theme.paperElevated
        border.width: 1
        border.color: menu.theme.hairline
        clip: true

        visible: menu.active
        opacity: menu.active ? 1.0 : 0.0
        Behavior on opacity { NumberAnimation { duration: menu.theme.animDurationFast } }

        // 吞掉抽屉内空白区域的滚轮与点击
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            onWheel: function(wheel) { wheel.accepted = true }
        }

        // 抽屉标题栏
        Item {
            id: header
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: menu.theme.scale.w(28)
            anchors.rightMargin: menu.theme.scale.w(28)
            height: menu.theme.scale.h(68)

            Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: "菜单"
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.pageModalTitleSize
                font.weight: Font.DemiBold
                color: menu.theme.ink
            }

            Text {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: String(Math.round(menu.currentZoom * 100)) + "% 缩放"
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.pageMetaSize
                color: menu.theme.inkMuted
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: menu.theme.hairline
            }
        }

        // 内部滚动菜单列表（Strictly contained inside drawer）
        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: header.bottom
            anchors.bottom: parent.bottom
            anchors.leftMargin: menu.theme.scale.w(22)
            anchors.rightMargin: menu.theme.scale.w(22)
            anchors.topMargin: menu.theme.scale.h(14)
            anchors.bottomMargin: menu.theme.scale.h(14)
            spacing: menu.theme.scale.h(10)

            ListView {
                id: menuList
                width: parent.width
                height: parent.height - (pluginMenuSlot.hasEntries
                    ? pluginMenuSlot.height + menu.theme.scale.h(10)
                    : 0)
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                spacing: menu.theme.scale.h(6)
                model: menu.items

                // 滚轮只驱动菜单内部滚动并立刻 accepted，严禁到达底层 WebView
                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.NoButton
                    propagateComposedEvents: true
                    onWheel: function(wheel) {
                        var dy = wheel.angleDelta.y
                        if (dy !== 0) {
                            var maxY = Math.max(0, menuList.contentHeight - menuList.height)
                            menuList.contentY = Math.max(0, Math.min(maxY, menuList.contentY - dy * 0.6))
                        }
                        wheel.accepted = true
                    }
                }

                delegate: Item {
                    required property int index
                    required property var modelData
                    readonly property bool isZoomRow: modelData.kind === "zoom"
                    readonly property bool rowFocused: menu.active && menu.focusIndex === index
                    width: menuList.width
                    height: isZoomRow ? menu.theme.scale.h(74) : menu.theme.scale.h(58)

                    // 普通动作行
                    ListRowCard {
                        visible: !isZoomRow
                        anchors.fill: parent
                        theme: menu.theme
                        rowHeight: parent.height
                        glyph: modelData.glyph
                        title: modelData.title
                        subtitle: modelData.subtitle
                        focused: rowFocused
                        onActivated: {
                            menu.focusIndex = index
                            menu.actionRequested(modelData.id)
                        }
                    }

                    // 缩放快捷档位行（150% / 125% / 100%）
                    Rectangle {
                        visible: isZoomRow
                        anchors.fill: parent
                        radius: menu.theme.pageRowRadius
                        color: rowFocused ? menu.theme.focusSurface : menu.theme.paperCard
                        border.width: rowFocused ? menu.theme.shellFocusBorderWidth : 1
                        border.color: rowFocused ? menu.theme.focusInk : menu.theme.hairline

                        Row {
                            anchors.fill: parent
                            anchors.leftMargin: menu.theme.scale.w(16)
                            anchors.rightMargin: menu.theme.scale.w(14)
                            spacing: menu.theme.scale.w(10)

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "缩放"
                                font.family: menu.theme.fontFamily
                                font.pixelSize: menu.theme.pageRowTitleSize
                                font.weight: rowFocused ? Font.Medium : Font.Normal
                                color: menu.theme.ink
                                width: menu.theme.scale.w(54)
                            }

                            Row {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: menu.theme.scale.w(8)

                                Repeater {
                                    model: menu.zoomPresets
                                    delegate: ActionPillButton {
                                        required property int index
                                        required property var modelData
                                        theme: menu.theme
                                        label: modelData.label
                                        minWidth: menu.theme.scale.w(78)
                                        height: menu.theme.scale.h(38)
                                        padH: menu.theme.scale.w(12)
                                        active: Math.abs(menu.currentZoom - modelData.value) < 0.03
                                        focused: rowFocused && menu.zoomPresetIndex === index
                                        variant: (Math.abs(menu.currentZoom - modelData.value) < 0.03)
                                            ? "primary" : "secondary"
                                        onActivated: {
                                            menu.focusIndex = 3
                                            menu.zoomPresetIndex = index
                                            menu.zoomSelected(modelData.value)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            PluginExtensionSlot {
                id: pluginMenuSlot
                width: parent.width
                theme: menu.theme
                systemService: menu.systemService
                entrypointKind: "browser_menu_action"
                contextPayload: ({
                    url: menu.browser ? String(menu.browser.activeUrl || "") : "",
                    title: menu.browser ? String(menu.browser.activeTitle || "") : ""
                })
                displayMode: "rows"
                sectionTitle: "扩展动作"
            }
        }
    }
}
