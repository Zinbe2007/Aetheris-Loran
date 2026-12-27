import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 大屏标签页总览 (BrowserTabSwitcher)
// =============================================================================
// 复用 AetherisModalFrame + GridCard + ActionPillButton + LineGlyph。
// =============================================================================

FocusScope {
    id: switcher

    required property Theme theme
    required property var palette
    required property var browser
    property bool active: false
    property int focusIndex: 0

    signal closeRequested()
    signal tabActivated()
    signal newTabRequested()
    signal reopenRequested()

    readonly property int columns: 3
    readonly property var entries: buildEntries()

    function buildEntries() {
        var out = []
        var tabs = browser ? (browser.tabSummaries || []) : []
        for (var i = 0; i < tabs.length; ++i) {
            var tab = tabs[i]
            out.push({
                kind: "tab",
                tabId: tab.tabId,
                title: tab.title,
                url: tab.url,
                preview: tab.preview,
                active: tab.active,
                audible: tab.audible,
                muted: tab.muted,
                loading: tab.loading
            })
        }
        out.push({ kind: "new" })
        if (browser && browser.closedTabs && browser.closedTabs.length > 0)
            out.push({ kind: "reopen", url: browser.closedTabs[0].url })
        return out
    }

    readonly property int tabCount: browser ? (browser.tabSummaries || []).length : 0

    function normalize() {
        if (focusIndex >= entries.length) focusIndex = Math.max(0, entries.length - 1)
        if (focusIndex < 0) focusIndex = 0
    }

    function focusDefault() {
        focusIndex = 0
        for (var i = 0; i < entries.length; ++i) {
            if (entries[i].kind === "tab" && entries[i].active) { focusIndex = i; break }
        }
        normalize()
        forceActiveFocus()
        Qt.callLater(function() {
            if (grid) grid.positionViewAtIndex(switcher.focusIndex, GridView.Contain)
        })
    }

    function moveFocus(direction) {
        normalize()
        if (direction === "left") focusIndex = Math.max(0, focusIndex - 1)
        else if (direction === "right") focusIndex = Math.min(entries.length - 1, focusIndex + 1)
        else if (direction === "up") focusIndex = Math.max(0, focusIndex - columns)
        else if (direction === "down") focusIndex = Math.min(entries.length - 1, focusIndex + columns)
        if (grid) grid.positionViewAtIndex(focusIndex, GridView.Contain)
    }

    function activate() {
        normalize()
        var entry = entries[focusIndex]
        if (!entry) return
        if (entry.kind === "tab") {
            browser.activateTab(entry.tabId)
            switcher.tabActivated()
        } else if (entry.kind === "new") {
            switcher.newTabRequested()
        } else if (entry.kind === "reopen") {
            switcher.reopenRequested()
        }
    }

    function closeCurrent() {
        normalize()
        var entry = entries[focusIndex]
        if (entry && entry.kind === "tab")
            browser.closeTab(entry.tabId)
        normalize()
        Qt.callLater(function() {
            if (grid) grid.positionViewAtIndex(switcher.focusIndex, GridView.Contain)
        })
    }

    function reopenClosed() { switcher.reopenRequested() }

    function siteHost(url) {
        var s = String(url || "").replace(/^https?:\/\//, "").replace(/^www\./, "")
        var slash = s.indexOf("/")
        return slash >= 0 ? s.substring(0, slash) : s
    }

    Keys.onLeftPressed: function(event) { event.accepted = true; moveFocus("left") }
    Keys.onRightPressed: function(event) { event.accepted = true; moveFocus("right") }
    Keys.onUpPressed: function(event) { event.accepted = true; moveFocus("up") }
    Keys.onDownPressed: function(event) { event.accepted = true; moveFocus("down") }
    Keys.onReturnPressed: function(event) { event.accepted = true; activate() }
    Keys.onEnterPressed: function(event) { event.accepted = true; activate() }
    Keys.onDeletePressed: function(event) { event.accepted = true; closeCurrent() }

    onActiveChanged: { if (active) focusDefault() }
    onEntriesChanged: {
        normalize()
        Qt.callLater(function() {
            if (grid && switcher.active)
                grid.positionViewAtIndex(switcher.focusIndex, GridView.Contain)
        })
    }

    AetherisModalFrame {
        anchors.fill: parent
        theme: switcher.theme
        open: switcher.active
        title: switcher.browser && switcher.browser.privateMode ? "隐私标签页" : "标签页管理"
        subtitle: switcher.tabCount + " 个打开  ·  "
            + (switcher.browser && switcher.browser.closedTabs ? switcher.browser.closedTabs.length : 0)
            + " 个最近关闭"
        dialogWidth: switcher.theme.scale.w(1120)
        dialogHeight: switcher.theme.scale.h(720)
        showCloseButton: true
        onCloseRequested: switcher.closeRequested()

        GridView {
            id: grid
            anchors.fill: parent
            clip: true
            cacheBuffer: Math.round(switcher.theme.scale.h(480))
            boundsBehavior: Flickable.StopAtBounds
            model: switcher.entries
            cellWidth: Math.floor(width / switcher.columns)
            cellHeight: switcher.theme.scale.h(228)
            currentIndex: switcher.focusIndex

            delegate: Item {
                required property int index
                required property var modelData
                width: grid.cellWidth
                height: grid.cellHeight
                readonly property bool cardFocused: switcher.active && switcher.focusIndex === index

                GridCard {
                    anchors.fill: parent
                    anchors.margins: switcher.theme.scale.w(8)
                    theme: switcher.theme
                    focused: cardFocused
                    selected: modelData.kind === "tab" && modelData.active === true
                    onActivated: { switcher.focusIndex = index; switcher.activate() }

                    // 新建 / 恢复卡片
                    Column {
                        visible: modelData.kind !== "tab"
                        anchors.centerIn: parent
                        spacing: switcher.theme.scale.h(8)

                        LineGlyph {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: switcher.theme.scale.w(28)
                            height: width
                            kind: modelData.kind === "new" ? "plus" : "restore"
                            stroke: cardFocused ? switcher.theme.accentWarm : switcher.theme.inkSecondary
                        }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: modelData.kind === "new" ? "新建标签页" : "恢复关闭的标签"
                            font.family: switcher.theme.fontFamily
                            font.pixelSize: switcher.theme.pageRowTitleSize
                            font.weight: Font.Medium
                            color: switcher.theme.ink
                        }
                    }

                    // 普通标签卡
                    Column {
                        visible: modelData.kind === "tab"
                        anchors.fill: parent
                        spacing: switcher.theme.scale.h(8)

                        Rectangle {
                            width: parent.width
                            height: switcher.theme.scale.h(120)
                            radius: switcher.theme.scale.w(8)
                            color: switcher.theme.paperSunken
                            clip: true

                            Image {
                                anchors.fill: parent
                                visible: Boolean(modelData.preview)
                                source: modelData.preview || ""
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                            }
                            LineGlyph {
                                visible: !modelData.preview
                                anchors.centerIn: parent
                                width: switcher.theme.scale.w(28)
                                height: width
                                kind: "globe"
                                stroke: switcher.theme.inkMuted
                            }
                        }

                        Text {
                            width: parent.width
                            text: modelData.title || "新标签页"
                            font.family: switcher.theme.fontFamily
                            font.pixelSize: switcher.theme.pageRowTitleSize
                            font.weight: Font.Medium
                            color: switcher.theme.ink
                            elide: Text.ElideRight
                        }

                        Text {
                            width: parent.width
                            text: modelData.url ? switcher.siteHost(modelData.url) : "起始页"
                            font.family: switcher.theme.fontFamily
                            font.pixelSize: switcher.theme.pageMetaSize
                            color: switcher.theme.inkMuted
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }
}
