import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 历史 / 收藏 / 下载统一大屏列表 (BrowserLibraryView)
// =============================================================================
// 复用 AetherisModalFrame + ListRowCard + AetherisEmptyState + ActionPillButton。
// =============================================================================

FocusScope {
    id: library

    required property Theme theme
    required property var palette
    required property var browser
    required property string mode
    property bool active: false
    property int focusIndex: 0
    property bool clearArmed: false

    signal closeRequested()
    signal openUrlRequested(string url)

    readonly property var items: {
        if (mode === "history") return browser.privateMode ? [] : browser.history
        if (mode === "bookmarks") return browser.bookmarks
        return browser.downloads
    }

    readonly property var entries: {
        var out = []
        for (var i = 0; i < items.length; ++i)
            out.push(items[i])
        if (items.length > 0)
            out.push({ __clear: true })
        return out
    }

    readonly property string title: mode === "history" ? "历史记录"
        : (mode === "bookmarks" ? "收藏夹" : "下载管理")
    readonly property string subtitle: (mode === "history" ? "最近访问的站点"
        : (mode === "bookmarks" ? "已保存的网站" : "已下载的网页文件"))
        + "  ·  " + items.length + " 项"

    function normalize() {
        if (focusIndex >= entries.length)
            focusIndex = Math.max(0, entries.length - 1)
        if (focusIndex < 0)
            focusIndex = 0
    }

    function focusDefault() {
        focusIndex = 0
        clearArmed = false
        normalize()
        forceActiveFocus()
    }

    function moveFocus(direction) {
        normalize()
        if (direction === "up") focusIndex = Math.max(0, focusIndex - 1)
        else if (direction === "down") focusIndex = Math.min(entries.length - 1, focusIndex + 1)
        else return
        clearArmed = false
        if (list) list.positionViewAtIndex(focusIndex, ListView.Contain)
    }

    function activate() {
        normalize()
        var item = entries[focusIndex]
        if (!item) return
        if (item.__clear) {
            if (!clearArmed) { clearArmed = true; return }
            clearAll()
            clearArmed = false
            return
        }
        clearArmed = false
        if (mode === "downloads") {
            if (item.state === "completed") browser.openDownload(item.path)
            else if (item.state === "progress" || item.state === "requested") browser.cancelDownload(item.id)
            return
        }
        openUrlRequested(String(item.url))
    }

    function removeCurrent() {
        normalize()
        var item = entries[focusIndex]
        if (!item || item.__clear) return
        if (mode === "history") browser.removeHistory(String(item.url))
        else if (mode === "bookmarks") browser.removeBookmark(String(item.url))
        else if (item.state === "progress" || item.state === "requested") browser.cancelDownload(item.id)
        else browser.removeDownload(item.id)
        normalize()
    }

    function clearAll() {
        if (mode === "history") browser.clearHistory()
        else if (mode === "bookmarks") browser.clearBookmarks()
        else browser.clearDownloads()
        focusIndex = 0
        clearArmed = false
    }

    function formatTime(ms) {
        var n = Number(ms || 0)
        if (n <= 0) return ""
        var d = new Date(n)
        var now = new Date()
        var sameDay = d.getFullYear() === now.getFullYear()
            && d.getMonth() === now.getMonth() && d.getDate() === now.getDate()
        var hh = String(d.getHours()).padStart(2, "0")
        var mm = String(d.getMinutes()).padStart(2, "0")
        return sameDay ? ("今天 " + hh + ":" + mm) : ((d.getMonth() + 1) + "月" + d.getDate() + "日 " + hh + ":" + mm)
    }

    function formatBytes(n) {
        var value = Number(n || 0)
        if (value <= 0) return ""
        if (value < 1024) return value + " B"
        if (value < 1024 * 1024) return (value / 1024).toFixed(1) + " KB"
        if (value < 1024 * 1024 * 1024) return (value / 1024 / 1024).toFixed(1) + " MB"
        return (value / 1024 / 1024 / 1024).toFixed(2) + " GB"
    }

    function hostOf(url) {
        var s = String(url || "").replace(/^https?:\/\//, "").replace(/^www\./, "")
        var slash = s.indexOf("/")
        return slash >= 0 ? s.substring(0, slash) : s
    }

    Keys.onUpPressed: function(event) { event.accepted = true; moveFocus("up") }
    Keys.onDownPressed: function(event) { event.accepted = true; moveFocus("down") }
    Keys.onReturnPressed: function(event) { event.accepted = true; activate() }
    Keys.onEnterPressed: function(event) { event.accepted = true; activate() }
    Keys.onDeletePressed: function(event) { event.accepted = true; removeCurrent() }

    onActiveChanged: { if (active) focusDefault() }
    onModeChanged: { clearArmed = false; if (active) focusDefault() }
    onItemsChanged: { clearArmed = false; normalize() }

    AetherisModalFrame {
        anchors.fill: parent
        theme: library.theme
        open: library.active
        title: library.title
        subtitle: library.subtitle
        dialogWidth: library.theme.scale.w(960)
        dialogHeight: library.theme.scale.h(680)
        showCloseButton: true
        onCloseRequested: library.closeRequested()

        Item {
            anchors.fill: parent

            AetherisEmptyState {
                visible: library.items.length === 0
                anchors.fill: parent
                theme: library.theme
                glyph: library.mode === "downloads" ? "download"
                    : (library.mode === "bookmarks" ? "star" : "clock")
                title: library.mode === "downloads" ? "还没有下载记录"
                    : (library.mode === "bookmarks" ? "还没有收藏站点" : "还没有浏览历史")
                description: ""
            }

            ListView {
                id: list
                visible: library.items.length > 0
                anchors.fill: parent
                spacing: library.theme.scale.h(6)
                model: library.entries
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                delegate: Item {
                    required property int index
                    required property var modelData
                    readonly property bool isClear: modelData.__clear === true
                    readonly property bool rowFocused: library.active && library.focusIndex === index
                    width: list.width
                    height: library.theme.pageRowHeight

                    ActionPillButton {
                        visible: isClear
                        anchors.centerIn: parent
                        theme: library.theme
                        variant: "danger"
                        glyph: "trash"
                        label: library.clearArmed ? "再次确认清空" : "清空列表"
                        minWidth: library.theme.scale.w(180)
                        focused: rowFocused
                        onActivated: { library.focusIndex = index; library.activate() }
                    }

                    ListRowCard {
                        visible: !isClear
                        anchors.fill: parent
                        theme: library.theme
                        focused: rowFocused
                        glyph: library.mode === "downloads" ? "download"
                            : (library.mode === "bookmarks" ? "star" : "clock")
                        title: isClear ? ""
                            : (library.mode === "downloads"
                                ? String(modelData.fileName || "")
                                : (modelData.title ? String(modelData.title) : library.hostOf(modelData.url)))
                        subtitle: isClear ? ""
                            : (library.mode === "downloads"
                                ? (modelData.state === "completed"
                                    ? library.formatBytes(modelData.totalBytes) + " · 已完成"
                                    : (modelData.state === "interrupted"
                                        ? ("失败 · " + (modelData.error || "网络错误"))
                                        : (library.formatBytes(modelData.receivedBytes) + " / " + library.formatBytes(modelData.totalBytes))))
                                : String(modelData.url || ""))
                        metaText: isClear ? ""
                            : (library.mode === "downloads"
                                ? (modelData.state === "completed" ? "打开" : (modelData.state === "progress" ? "取消" : ""))
                                : library.formatTime(modelData.visitedAt || modelData.createdAt))
                        onActivated: { library.focusIndex = index; library.activate() }
                    }
                }
            }
        }
    }
}
