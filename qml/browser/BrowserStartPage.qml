import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 大屏起始页 (BrowserStartPage)
// =============================================================================
// 严格对齐 Aetheris 本地音乐应用视觉风格（暖米白非拟物、MiSans、无多余 app 图标）：
//   * 居中大热区搜索/网址框（支持直接键入回车跳转，或手柄 A 唤醒软键盘）
//   * 常用站点快捷磁贴网格（支持添加/移除）
//   * 最近访问 / 收藏夹入口切换（空时展示简洁可聚焦状态）
//   * 全程方向键 / 左摇杆导航与 A 键确认，内部滚动不穿透底层 WebView
// =============================================================================

FocusScope {
    id: startPage

    required property Theme theme
    required property var browser
    property var inputService: null
    property var systemService: null
    property bool active: false

    // 焦点区域: search | quick | sectionTabs | list
    property string focusSection: "search"
    property int focusIndex: 0
    property string listTab: "recent"          // recent | bookmarks
    property bool editingSearch: false
    property bool addModalOpen: false
    property string addTitleText: ""
    property string addUrlText: ""
    property int addModalFocusIndex: 0

    signal navigateRequested(string url)
    signal openTabsRequested()
    signal openHistoryRequested()
    signal openBookmarksRequested()
    signal openDownloadsRequested()
    signal openSettingsRequested()
    signal openMenuRequested()
    signal editingStateChanged(bool editing)

    readonly property var quickItems: {
        var list = (browser && browser.quickLinks) ? browser.quickLinks : []
        var out = []
        for (var i = 0; i < list.length; ++i) {
            out.push({
                kind: "site",
                title: String(list[i].title || siteHost(list[i].url)),
                url: String(list[i].url || ""),
                pinned: list[i].pinned === true
            })
        }
        out.push({ kind: "add", title: "添加站点", url: "", pinned: false })
        return out
    }

    readonly property var listItems: {
        if (!browser) return []
        if (listTab === "bookmarks")
            return (browser.bookmarks || []).slice(0, 8)
        if (browser.privateMode)
            return []
        return (browser.history || []).slice(0, 8)
    }

    readonly property int quickColumns: {
        var w = Math.max(480, innerColumn.width)
        return Math.max(2, Math.min(4, Math.floor((w + theme.scale.w(16)) / theme.scale.w(280))))
    }

    function siteHost(url) {
        var s = String(url || "").replace(/^https?:\/\//, "").replace(/^www\./, "")
        var slash = s.indexOf("/")
        return slash >= 0 ? s.substring(0, slash) : s
    }

    function siteInitial(item) {
        var t = String((item && item.title) || siteHost(item ? item.url : "")).trim()
        return t.length > 0 ? t.substring(0, 1).toUpperCase() : "网"
    }

    function focusDefault() {
        focusSection = "search"
        focusIndex = 0
        exitSearchEdit()
        forceActiveFocus()
        ensureVisible(0)
    }

    function focusCurrent() {
        normalizeFocus()
        forceActiveFocus()
    }

    function focusSearchForInput(openVirtualKeyboard) {
        focusSection = "search"
        focusIndex = 0
        editingSearch = true
        editingStateChanged(true)
        searchInput.forceActiveFocus()
        if (openVirtualKeyboard === true && inputService) {
            searchBuffer.text = searchInput.text
            searchBuffer.cursorPosition = searchBuffer.text.length
            inputService.requestInput(searchBuffer, {
                title: "搜索或输入网址",
                hint: "输入网址，或直接搜索互联网",
                tone: theme.isDarkMode ? "dark" : "light",
                showKeyboard: true,
                logValue: false,
                accepted: function() {
                    var value = String(searchBuffer.text).trim()
                    startPage.editingSearch = false
                    startPage.editingStateChanged(false)
                    if (value !== "")
                        startPage.submitSearch(value)
                },
                canceled: function() {
                    startPage.exitSearchEdit()
                }
            })
        }
    }

    function exitSearchEdit() {
        if (!editingSearch && !searchInput.activeFocus)
            return
        editingSearch = false
        editingStateChanged(false)
        startPage.forceActiveFocus()
    }

    function submitSearch(raw) {
        var val = String(raw || "").trim()
        if (val === "")
            return
        var target = browser ? browser.resolveInput(val) : val
        searchInput.text = ""
        editingSearch = false
        editingStateChanged(false)
        Qt.callLater(function() { startPage.navigateRequested(target) })
    }

    function ensureVisible(targetY) {
        if (!scroller) return
        var maxY = Math.max(0, scroller.contentHeight - scroller.height)
        scroller.contentY = Math.max(0, Math.min(maxY, targetY))
    }

    function normalizeFocus() {
        if (focusSection === "quick") {
            focusIndex = Math.max(0, Math.min(Math.max(0, quickItems.length - 1), focusIndex))
        } else if (focusSection === "sectionTabs") {
            focusIndex = Math.max(0, Math.min(3, focusIndex))
        } else if (focusSection === "list") {
            if (listItems.length === 0) {
                focusSection = "sectionTabs"
                focusIndex = 0
            } else {
                focusIndex = Math.max(0, Math.min(listItems.length - 1, focusIndex))
            }
        } else {
            focusSection = "search"
            focusIndex = 0
        }
    }

    function scrollToSection() {
        if (focusSection === "search") {
            ensureVisible(0)
        } else if (focusSection === "quick") {
            ensureVisible(Math.max(0, quickSection.y - theme.scale.h(40)))
        } else if (focusSection === "sectionTabs") {
            ensureVisible(Math.max(0, listSection.y - theme.scale.h(40)))
        } else if (focusSection === "list") {
            var rowY = listSection.y + theme.scale.h(56) + focusIndex * theme.scale.h(70)
            if (rowY < scroller.contentY)
                ensureVisible(rowY - theme.scale.h(20))
            else if (rowY + theme.scale.h(70) > scroller.contentY + scroller.height)
                ensureVisible(rowY + theme.scale.h(90) - scroller.height)
        }
    }

    function moveFocus(direction) {
        if (addModalOpen) {
            if (direction === "up") addModalFocusIndex = Math.max(0, addModalFocusIndex - 1)
            else if (direction === "down") addModalFocusIndex = Math.min(2, addModalFocusIndex + 1)
            return
        }
        if (editingSearch)
            return
        normalizeFocus()
        var cols = quickColumns

        if (focusSection === "search") {
            if (direction === "down") { focusSection = "quick"; focusIndex = 0 }
        } else if (focusSection === "quick") {
            if (direction === "left") {
                if (focusIndex > 0) focusIndex -= 1
            } else if (direction === "right") {
                if (focusIndex + 1 < quickItems.length) focusIndex += 1
            } else if (direction === "up") {
                if (focusIndex - cols >= 0) focusIndex -= cols
                else { focusSection = "search"; focusIndex = 0 }
            } else if (direction === "down") {
                if (focusIndex + cols < quickItems.length) focusIndex += cols
                else { focusSection = "sectionTabs"; focusIndex = (listTab === "recent" ? 0 : 1) }
            }
        } else if (focusSection === "sectionTabs") {
            if (direction === "left") focusIndex = Math.max(0, focusIndex - 1)
            else if (direction === "right") focusIndex = Math.min(3, focusIndex + 1)
            else if (direction === "up") { focusSection = "quick"; focusIndex = 0 }
            else if (direction === "down" && listItems.length > 0) {
                focusSection = "list"
                focusIndex = 0
            }
        } else if (focusSection === "list") {
            if (direction === "up") {
                if (focusIndex > 0) focusIndex -= 1
                else { focusSection = "sectionTabs"; focusIndex = (listTab === "recent" ? 0 : 1) }
            } else if (direction === "down") {
                if (focusIndex + 1 < listItems.length) focusIndex += 1
            }
        }
        scrollToSection()
    }

    function activate() {
        if (addModalOpen) {
            if (addModalFocusIndex === 0) addUrlInput.forceActiveFocus()
            else if (addModalFocusIndex === 1) addTitleInput.forceActiveFocus()
            else submitAddModal()
            return
        }
        normalizeFocus()
        if (focusSection === "search") {
            if (searchInput.text.trim().length > 0) submitSearch(searchInput.text)
            else focusSearchForInput(true)
        } else if (focusSection === "quick") {
            var q = quickItems[focusIndex]
            if (!q) return
            if (q.kind === "add") openAddModal()
            else startPage.navigateRequested(q.url)
        } else if (focusSection === "sectionTabs") {
            if (focusIndex === 0) listTab = "recent"
            else if (focusIndex === 1) listTab = "bookmarks"
            else if (focusIndex === 2) startPage.openHistoryRequested()
            else startPage.openBookmarksRequested()
        } else if (focusSection === "list") {
            var item = listItems[focusIndex]
            if (item && item.url)
                startPage.navigateRequested(String(item.url))
        }
    }

    function removeFocusedQuickLink() {
        if (focusSection !== "quick" || !browser) return
        var item = quickItems[focusIndex]
        if (!item || item.kind !== "site") return
        browser.removeQuickLink(item.url)
        normalizeFocus()
    }

    function openAddModal() {
        addTitleText = ""
        addUrlText = ""
        addModalFocusIndex = 0
        addModalOpen = true
        Qt.callLater(function() { addUrlInput.forceActiveFocus() })
    }

    function closeAddModal() {
        addModalOpen = false
        startPage.forceActiveFocus()
    }

    function submitAddModal() {
        var url = String(addUrlText || "").trim()
        if (url === "" || !browser) return
        if (browser.addQuickLink(addTitleText.trim(), url))
            closeAddModal()
    }

    TextInput {
        id: searchBuffer
        width: 1; height: 1
        visible: false; focus: false
        objectName: "browserAddressInput"
    }

    Keys.onPressed: function(event) {
        if (addModalOpen) {
            if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
                event.accepted = true
                closeAddModal()
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                event.accepted = true
                submitAddModal()
            }
            return
        }
        if (editingSearch || searchInput.activeFocus) {
            if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
                event.accepted = true
                exitSearchEdit()
            } else if (event.key === Qt.Key_Down) {
                event.accepted = true
                exitSearchEdit()
                focusSection = "quick"
                focusIndex = 0
                scrollToSection()
            }
            return
        }
        if (event.key === Qt.Key_Left) { event.accepted = true; moveFocus("left") }
        else if (event.key === Qt.Key_Right) { event.accepted = true; moveFocus("right") }
        else if (event.key === Qt.Key_Up) { event.accepted = true; moveFocus("up") }
        else if (event.key === Qt.Key_Down) { event.accepted = true; moveFocus("down") }
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Select) {
            event.accepted = true
            activate()
        } else if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) {
            if (focusSection === "quick") {
                event.accepted = true
                removeFocusedQuickLink()
            }
        } else if (focusSection === "search" && event.text && event.text.length > 0) {
            event.accepted = true
            editingSearch = true
            editingStateChanged(true)
            searchInput.forceActiveFocus()
            searchInput.insert(searchInput.cursorPosition, event.text)
        }
    }

    onActiveChanged: {
        if (active)
            Qt.callLater(focusCurrent)
        else
            exitSearchEdit()
    }

    // 暖米白纯平面背景（与本地音乐应用一致，无额外装饰图标）
    Rectangle {
        anchors.fill: parent
        color: startPage.theme.paper
    }

    // 吸收背景点击与滚轮，隔离底层 WebView
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true
        onWheel: function(wheel) {
            var delta = wheel.angleDelta.y
            if (delta !== 0) {
                var maxY = Math.max(0, scroller.contentHeight - scroller.height)
                scroller.contentY = Math.max(0, Math.min(maxY, scroller.contentY - delta * 0.6))
            }
            wheel.accepted = true
        }
    }

    Flickable {
        id: scroller
        anchors.fill: parent
        contentWidth: width
        contentHeight: Math.max(height, innerColumn.implicitHeight + startPage.theme.scale.h(72))
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Column {
            id: innerColumn
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            anchors.topMargin: startPage.theme.scale.h(38)
            width: Math.min(parent.width - startPage.theme.scale.w(160), startPage.theme.scale.w(1180))
            spacing: startPage.theme.scale.h(22)

            // ---- 极简纯文字标题区（严禁多余 app 图标） ----------------------
            Column {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: startPage.theme.scale.h(6)

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: startPage.browser && startPage.browser.privateMode ? "隐私浏览" : "网络浏览"
                    font.family: startPage.theme.fontFamily
                    font.pixelSize: startPage.theme.scale.font(34)
                    font.weight: Font.DemiBold
                    color: startPage.theme.ink
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: startPage.browser && startPage.browser.privateMode
                        ? "关闭标签后不保留浏览记录"
                        : "默认缩放 150%"
                    font.family: startPage.theme.fontFamily
                    font.pixelSize: startPage.theme.pageHeaderSubtitleSize
                    color: startPage.theme.inkMuted
                }
            }

            // ---- 居中大热区搜索 / 网址框 ------------------------------------
            Rectangle {
                id: searchCard
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, startPage.theme.scale.w(880))
                height: startPage.theme.scale.h(64)
                radius: startPage.theme.pagePillRadius
                readonly property bool isFocused: startPage.active
                    && (startPage.focusSection === "search" || startPage.editingSearch || searchInput.activeFocus)
                color: isFocused ? startPage.theme.focusSurface : startPage.theme.paperCard
                border.width: isFocused ? startPage.theme.shellFocusBorderWidth : 1
                border.color: isFocused ? startPage.theme.focusInk : startPage.theme.hairlineStrong

                Behavior on color { ColorAnimation { duration: startPage.theme.animDurationFast } }

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: startPage.theme.scale.w(24)
                    anchors.rightMargin: startPage.theme.scale.w(12)
                    spacing: startPage.theme.scale.w(14)

                    LineGlyph {
                        anchors.verticalCenter: parent.verticalCenter
                        width: startPage.theme.scale.w(22)
                        height: width
                        kind: "search"
                        stroke: searchCard.isFocused ? startPage.theme.ink : startPage.theme.inkMuted
                    }

                    Item {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - startPage.theme.scale.w(156)
                        height: parent.height

                        Text {
                            visible: searchInput.text.length === 0
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: "搜索互联网或输入网址"
                            font.family: startPage.theme.fontFamily
                            font.pixelSize: startPage.theme.scale.font(18)
                            color: startPage.theme.inkMuted
                            elide: Text.ElideRight
                        }

                        TextInput {
                            id: searchInput
                            anchors.fill: parent
                            verticalAlignment: TextInput.AlignVCenter
                            font.family: startPage.theme.fontFamily
                            font.pixelSize: startPage.theme.scale.font(18)
                            color: startPage.theme.ink
                            selectionColor: startPage.theme.accentWarmSoft
                            selectedTextColor: startPage.theme.ink
                            selectByMouse: true
                            clip: true

                            onActiveFocusChanged: {
                                if (activeFocus) {
                                    startPage.focusSection = "search"
                                    startPage.focusIndex = 0
                                    startPage.editingSearch = true
                                    startPage.editingStateChanged(true)
                                }
                            }

                            onAccepted: startPage.submitSearch(text)
                        }
                    }

                    ActionPillButton {
                        anchors.verticalCenter: parent.verticalCenter
                        theme: startPage.theme
                        variant: "primary"
                        label: "前往"
                        minWidth: startPage.theme.scale.w(94)
                        height: startPage.theme.scale.h(46)
                        onActivated: startPage.submitSearch(searchInput.text)
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    anchors.rightMargin: startPage.theme.scale.w(120)
                    cursorShape: Qt.IBeamCursor
                    onClicked: startPage.focusSearchForInput(false)
                }
            }

            // ---- 常用站点快捷磁贴网格 ----------------------------------------
            Column {
                id: quickSection
                width: parent.width
                spacing: startPage.theme.scale.h(14)

                Text {
                    text: "常用站点"
                    font.family: startPage.theme.fontFamily
                    font.pixelSize: startPage.theme.scale.font(17)
                    font.weight: Font.DemiBold
                    color: startPage.theme.inkSecondary
                }

                Grid {
                    id: quickGrid
                    width: parent.width
                    columns: startPage.quickColumns
                    columnSpacing: startPage.theme.scale.w(16)
                    rowSpacing: startPage.theme.scale.h(16)

                    readonly property real tileW: Math.floor(
                        (width - (columns - 1) * columnSpacing) / Math.max(1, columns))

                    Repeater {
                        model: startPage.quickItems
                        delegate: GridCard {
                            required property int index
                            required property var modelData
                            theme: startPage.theme
                            width: quickGrid.tileW
                            height: startPage.theme.scale.h(86)
                            focused: startPage.active
                                && !startPage.editingSearch
                                && !startPage.addModalOpen
                                && startPage.focusSection === "quick"
                                && startPage.focusIndex === index

                            onActivated: {
                                startPage.focusSection = "quick"
                                startPage.focusIndex = index
                                startPage.activate()
                            }

                            Row {
                                anchors.fill: parent
                                spacing: startPage.theme.scale.w(14)

                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: startPage.theme.scale.w(48)
                                    height: width
                                    radius: startPage.theme.scale.w(12)
                                    color: startPage.theme.paperSunken

                                    LineGlyph {
                                        visible: modelData.kind === "add"
                                        anchors.centerIn: parent
                                        width: startPage.theme.scale.w(20)
                                        height: width
                                        kind: "plus"
                                        stroke: startPage.theme.inkSecondary
                                    }

                                    Text {
                                        visible: modelData.kind !== "add"
                                        anchors.centerIn: parent
                                        text: startPage.siteInitial(modelData)
                                        font.family: startPage.theme.fontFamily
                                        font.pixelSize: startPage.theme.scale.font(19)
                                        font.weight: Font.DemiBold
                                        color: startPage.theme.inkSecondary
                                    }
                                }

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - startPage.theme.scale.w(62)
                                    spacing: 3

                                    Text {
                                        width: parent.width
                                        text: modelData.title
                                        font.family: startPage.theme.fontFamily
                                        font.pixelSize: startPage.theme.pageRowTitleSize
                                        font.weight: Font.Medium
                                        color: startPage.theme.ink
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        width: parent.width
                                        text: modelData.kind === "add"
                                            ? "固定快捷网址"
                                            : startPage.siteHost(modelData.url)
                                        font.family: startPage.theme.fontFamily
                                        font.pixelSize: startPage.theme.pageMetaSize
                                        color: startPage.theme.inkMuted
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ---- 最近访问 / 收藏入口 ----------------------------------------
            Column {
                id: listSection
                width: parent.width
                spacing: startPage.theme.scale.h(14)

                Item {
                    width: parent.width
                    height: startPage.theme.scale.h(42)

                    Row {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: startPage.theme.scale.w(10)

                        ActionPillButton {
                            theme: startPage.theme
                            label: "最近访问"
                            active: startPage.listTab === "recent"
                            focused: startPage.active
                                && !startPage.editingSearch
                                && !startPage.addModalOpen
                                && startPage.focusSection === "sectionTabs"
                                && startPage.focusIndex === 0
                            onActivated: {
                                startPage.listTab = "recent"
                                startPage.focusSection = "sectionTabs"
                                startPage.focusIndex = 0
                            }
                        }

                        ActionPillButton {
                            theme: startPage.theme
                            label: "收藏"
                            active: startPage.listTab === "bookmarks"
                            focused: startPage.active
                                && !startPage.editingSearch
                                && !startPage.addModalOpen
                                && startPage.focusSection === "sectionTabs"
                                && startPage.focusIndex === 1
                            onActivated: {
                                startPage.listTab = "bookmarks"
                                startPage.focusSection = "sectionTabs"
                                startPage.focusIndex = 1
                            }
                        }
                    }

                    Row {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: startPage.theme.scale.w(10)

                        ActionPillButton {
                            theme: startPage.theme
                            label: "全部历史"
                            focused: startPage.active
                                && !startPage.editingSearch
                                && !startPage.addModalOpen
                                && startPage.focusSection === "sectionTabs"
                                && startPage.focusIndex === 2
                            onActivated: startPage.openHistoryRequested()
                        }

                        ActionPillButton {
                            theme: startPage.theme
                            label: "全部收藏"
                            focused: startPage.active
                                && !startPage.editingSearch
                                && !startPage.addModalOpen
                                && startPage.focusSection === "sectionTabs"
                                && startPage.focusIndex === 3
                            onActivated: startPage.openBookmarksRequested()
                        }
                    }
                }

                AetherisEmptyState {
                    visible: startPage.listItems.length === 0
                    width: parent.width
                    height: startPage.theme.scale.h(152)
                    theme: startPage.theme
                    glyph: startPage.listTab === "bookmarks" ? "star" : "clock"
                    title: startPage.listTab === "bookmarks"
                        ? "还没有收藏网站"
                        : (startPage.browser && startPage.browser.privateMode ? "隐私模式不记录历史" : "暂无最近访问")
                    description: ""
                }

                Column {
                    visible: startPage.listItems.length > 0
                    width: parent.width
                    spacing: startPage.theme.scale.h(8)

                    Repeater {
                        model: startPage.listItems
                        delegate: ListRowCard {
                            required property int index
                            required property var modelData
                            theme: startPage.theme
                            rowHeight: startPage.theme.scale.h(62)
                            glyph: startPage.listTab === "bookmarks" ? "star" : "globe"
                            title: String(modelData.title || startPage.siteHost(modelData.url))
                            subtitle: String(modelData.url || "")
                            metaText: startPage.siteHost(modelData.url)
                            focused: startPage.active
                                && !startPage.editingSearch
                                && !startPage.addModalOpen
                                && startPage.focusSection === "list"
                                && startPage.focusIndex === index
                            onActivated: {
                                startPage.focusSection = "list"
                                startPage.focusIndex = index
                                startPage.navigateRequested(String(modelData.url))
                            }
                        }
                    }
                }
            }

            // 插件扩展槽（未安装插件时自动隐藏）
            PluginExtensionSlot {
                width: parent.width
                theme: startPage.theme
                systemService: startPage.systemService
                entrypointKind: "browser_start_widget"
                displayMode: "cards"
                sectionTitle: "扩展"
            }
        }
    }

    // ---- 添加快捷站点弹窗 ----------------------------------------------------
    AetherisModalFrame {
        anchors.fill: parent
        theme: startPage.theme
        open: startPage.addModalOpen
        title: "添加常用站点"
        subtitle: ""
        dialogWidth: startPage.theme.scale.w(560)
        dialogHeight: startPage.theme.scale.h(320)
        onCloseRequested: startPage.closeAddModal()

        Column {
            anchors.fill: parent
            spacing: startPage.theme.scale.h(14)

            Rectangle {
                width: parent.width
                height: startPage.theme.scale.h(48)
                radius: startPage.theme.pageNavRadius
                color: startPage.theme.paperCard
                border.width: addUrlInput.activeFocus ? startPage.theme.shellFocusBorderWidth : 1
                border.color: addUrlInput.activeFocus ? startPage.theme.focusInk : startPage.theme.hairlineStrong

                Text {
                    visible: addUrlInput.text.length === 0
                    anchors.left: parent.left
                    anchors.leftMargin: startPage.theme.scale.w(14)
                    anchors.verticalCenter: parent.verticalCenter
                    text: "网址，例如 https://example.com"
                    font.family: startPage.theme.fontFamily
                    font.pixelSize: startPage.theme.pageRowSubtitleSize
                    color: startPage.theme.inkMuted
                }

                TextInput {
                    id: addUrlInput
                    anchors.fill: parent
                    anchors.margins: startPage.theme.scale.w(12)
                    font.family: startPage.theme.fontFamily
                    font.pixelSize: startPage.theme.pageRowTitleSize
                    color: startPage.theme.ink
                    text: startPage.addUrlText
                    onTextChanged: startPage.addUrlText = text
                    onAccepted: startPage.submitAddModal()
                }
            }

            Rectangle {
                width: parent.width
                height: startPage.theme.scale.h(48)
                radius: startPage.theme.pageNavRadius
                color: startPage.theme.paperCard
                border.width: addTitleInput.activeFocus ? startPage.theme.shellFocusBorderWidth : 1
                border.color: addTitleInput.activeFocus ? startPage.theme.focusInk : startPage.theme.hairlineStrong

                Text {
                    visible: addTitleInput.text.length === 0
                    anchors.left: parent.left
                    anchors.leftMargin: startPage.theme.scale.w(14)
                    anchors.verticalCenter: parent.verticalCenter
                    text: "站点名称（可选）"
                    font.family: startPage.theme.fontFamily
                    font.pixelSize: startPage.theme.pageRowSubtitleSize
                    color: startPage.theme.inkMuted
                }

                TextInput {
                    id: addTitleInput
                    anchors.fill: parent
                    anchors.margins: startPage.theme.scale.w(12)
                    font.family: startPage.theme.fontFamily
                    font.pixelSize: startPage.theme.pageRowTitleSize
                    color: startPage.theme.ink
                    text: startPage.addTitleText
                    onTextChanged: startPage.addTitleText = text
                    onAccepted: startPage.submitAddModal()
                }
            }

            Row {
                anchors.right: parent.right
                spacing: startPage.theme.scale.w(10)

                ActionPillButton {
                    theme: startPage.theme
                    label: "取消"
                    onActivated: startPage.closeAddModal()
                }
                ActionPillButton {
                    theme: startPage.theme
                    variant: "primary"
                    label: "添加"
                    focused: startPage.addModalFocusIndex === 2
                    onActivated: startPage.submitAddModal()
                }
            }
        }
    }
}
