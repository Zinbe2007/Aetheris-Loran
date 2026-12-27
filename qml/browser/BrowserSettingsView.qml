import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris Browser - 浏览器设置 (BrowserSettingsView)
// =============================================================================
// 复用 AetherisModalFrame + ListRowCard + ActionPillButton + PluginExtensionSlot，
// 默认缩放 150%（1.5），并预留 browser_search_provider 插件扩展槽。
// =============================================================================

FocusScope {
    id: settings

    required property Theme theme
    required property var palette
    required property var browser
    property var systemService: null
    property bool active: false
    property int focusIndex: 0

    property string capturing: ""       // "" | "keyboard" | "gamepad"
    property string captureKey: ""
    property string armedAction: ""

    signal closeRequested()

    readonly property var zoomLevels: [0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0]
    readonly property var searchEngines: [
        { name: "Bing", url: "https://www.bing.com/search?q=" },
        { name: "百度", url: "https://www.baidu.com/s?wd=" },
        { name: "DuckDuckGo", url: "https://duckduckgo.com/?q=" },
        { name: "Google", url: "https://www.google.com/search?q=" }
    ]

    readonly property var items: buildItems()

    function isOn(key, fallback) {
        if (!browser) return fallback
        var map = browser.settings || ({})
        return map[key] === undefined ? fallback : map[key] === true
    }

    function settingValue(key, fallback) {
        if (!browser) return fallback
        var map = browser.settings || ({})
        return map[key] === undefined ? fallback : map[key]
    }

    function searchEngineIndex() {
        var current = String(settingValue("searchEngine", "https://www.bing.com/search?q="))
        for (var i = 0; i < searchEngines.length; ++i) {
            if (searchEngines[i].url === current) return i
        }
        return 0
    }

    function searchEngineName() {
        return searchEngines[searchEngineIndex()].name
    }

    function buildItems() {
        var list = []
        if (!browser) return list
        list.push({ id: "memorySaver", kind: "toggle", title: "后台标签内存节省",
                    subtitle: "冻结后台标签以节省内存", value: isOn("memorySaver", true) })
        list.push({ id: "restoreSession", kind: "toggle", title: "启动时恢复标签页",
                    subtitle: "", value: isOn("restoreSession", true) })
        list.push({ id: "autoHideChrome", kind: "toggle", title: "控制栏自动隐藏",
                    subtitle: "无操作 9 秒后收起", value: isOn("autoHideChrome", true) })
        list.push({ id: "desktopUserAgent", kind: "toggle", title: "桌面版网站",
                    subtitle: "", value: isOn("desktopUserAgent", true) })
        list.push({ id: "searchEngine", kind: "choice", title: "搜索引擎",
                    subtitle: "", value: searchEngineName() })
        list.push({ id: "defaultZoom", kind: "zoom", title: "默认页面缩放",
                    subtitle: "",
                    value: String(Math.round(Number(settingValue("defaultZoom", 1.5)) * 100)) + "%" })
        list.push({ id: "clearData", kind: "action", title: "清除浏览数据",
                    subtitle: "历史记录、Cookie、缓存与站点数据" })
        list.push({ id: "clearDownloads", kind: "action", title: "清空下载记录",
                    subtitle: "不会删除已下载的文件" })

        list.push({ id: "group", kind: "header", title: "手柄按键", subtitle: "" })
        list.push({ id: "gamepad.confirm", kind: "binding", title: "确认 / 打开",
                    subtitle: String(settingValue("gamepad.confirm", "A")), bindingKey: "gamepad.confirm" })
        list.push({ id: "gamepad.back", kind: "binding", title: "返回",
                    subtitle: String(settingValue("gamepad.back", "B")), bindingKey: "gamepad.back" })
        list.push({ id: "gamepad.menu", kind: "binding", title: "呼出浏览器菜单",
                    subtitle: String(settingValue("gamepad.menu", "START")), bindingKey: "gamepad.menu" })
        list.push({ id: "gamepad.history", kind: "binding", title: "历史记录",
                    subtitle: String(settingValue("gamepad.history", "Y")), bindingKey: "gamepad.history" })
        list.push({ id: "gamepad.newTab", kind: "binding", title: "新建标签页",
                    subtitle: String(settingValue("gamepad.newTab", "X")), bindingKey: "gamepad.newTab" })
        list.push({ id: "gamepad.address", kind: "binding", title: "呼出地址栏",
                    subtitle: String(settingValue("gamepad.address", "VIEW")), bindingKey: "gamepad.address" })
        list.push({ id: "gamepad.prevTab", kind: "binding", title: "上一个标签",
                    subtitle: String(settingValue("gamepad.prevTab", "L1")), bindingKey: "gamepad.prevTab" })
        list.push({ id: "gamepad.nextTab", kind: "binding", title: "下一个标签",
                    subtitle: String(settingValue("gamepad.nextTab", "R1")), bindingKey: "gamepad.nextTab" })

        list.push({ id: "group", kind: "header", title: "键盘快捷键", subtitle: "" })
        list.push({ id: "keyboard.address", kind: "binding", title: "聚焦地址栏",
                    subtitle: String(settingValue("keyboard.address", "Ctrl+L")), bindingKey: "keyboard.address" })
        list.push({ id: "keyboard.newTab", kind: "binding", title: "新建标签页",
                    subtitle: String(settingValue("keyboard.newTab", "Ctrl+T")), bindingKey: "keyboard.newTab" })
        list.push({ id: "keyboard.closeTab", kind: "binding", title: "关闭标签页",
                    subtitle: String(settingValue("keyboard.closeTab", "Ctrl+W")), bindingKey: "keyboard.closeTab" })
        list.push({ id: "keyboard.reopenTab", kind: "binding", title: "恢复关闭的标签",
                    subtitle: String(settingValue("keyboard.reopenTab", "Ctrl+Shift+T")), bindingKey: "keyboard.reopenTab" })
        list.push({ id: "keyboard.find", kind: "binding", title: "网页查找",
                    subtitle: String(settingValue("keyboard.find", "Ctrl+F")), bindingKey: "keyboard.find" })
        list.push({ id: "keyboard.tabs", kind: "binding", title: "标签页总览",
                    subtitle: String(settingValue("keyboard.tabs", "Ctrl+Tab")), bindingKey: "keyboard.tabs" })

        list.push({ id: "resetKeys", kind: "action", title: "恢复默认按键",
                    subtitle: "" })
        return list
    }

    function focusable(index) {
        var item = items[index]
        return item && item.kind !== "header"
    }

    function normalize() {
        if (focusIndex >= items.length) focusIndex = Math.max(0, items.length - 1)
        if (focusIndex < 0) focusIndex = 0
        while (focusIndex < items.length && !focusable(focusIndex)) focusIndex++
        if (focusIndex >= items.length) focusIndex = Math.max(0, items.length - 1)
    }

    function focusDefault() {
        focusIndex = 0
        normalize()
        forceActiveFocus()
    }

    function moveFocus(direction) {
        normalize()
        if (direction === "up") {
            var prev = focusIndex - 1
            while (prev >= 0 && !focusable(prev)) prev--
            if (prev >= 0) focusIndex = prev
        } else if (direction === "down") {
            var next = focusIndex + 1
            while (next < items.length && !focusable(next)) next++
            if (next < items.length) focusIndex = next
        } else if (direction === "left" || direction === "right") {
            var item = items[focusIndex]
            if (item && item.kind === "zoom") changeZoom(direction === "right" ? 1 : -1)
            else if (item && item.kind === "choice") cycleSearchEngine(direction === "right" ? 1 : -1)
        }
        armedAction = ""
        if (list) list.positionViewAtIndex(focusIndex, ListView.Contain)
    }

    function changeZoom(direction) {
        var current = Number(settingValue("defaultZoom", 1.5))
        var best = 0
        for (var i = 0; i < zoomLevels.length; ++i) {
            if (Math.abs(zoomLevels[i] - current) < Math.abs(zoomLevels[best] - current))
                best = i
        }
        best = Math.max(0, Math.min(zoomLevels.length - 1, best + direction))
        var value = zoomLevels[best]
        browser.setSetting("defaultZoom", value)
        browser.setZoom(browser.activeTabId, value)
    }

    function cycleZoom() { changeZoom(1) }

    function cycleSearchEngine(direction) {
        var index = searchEngineIndex() + direction
        if (index < 0) index = searchEngines.length - 1
        if (index >= searchEngines.length) index = 0
        browser.setSetting("searchEngine", searchEngines[index].url)
    }

    function beginCapture(item) {
        if (!item || !item.bindingKey) return
        captureKey = item.bindingKey
        capturing = item.bindingKey.indexOf("keyboard.") === 0 ? "keyboard" : "gamepad"
        forceActiveFocus()
    }

    function cancelCapture() {
        if (capturing !== "") {
            capturing = ""
            captureKey = ""
            return true
        }
        return false
    }

    function captureGamepad(action) {
        if (capturing !== "gamepad" || captureKey === "") return false
        browser.setSetting(captureKey, String(action))
        capturing = ""
        captureKey = ""
        return true
    }

    function keyToChord(event) {
        var parts = []
        if (event.modifiers & Qt.ControlModifier) parts.push("Ctrl")
        if (event.modifiers & Qt.AltModifier) parts.push("Alt")
        if (event.modifiers & Qt.ShiftModifier) parts.push("Shift")
        if (event.modifiers & Qt.MetaModifier) parts.push("Meta")

        var key = ""
        if (event.key >= Qt.Key_A && event.key <= Qt.Key_Z) key = String.fromCharCode(event.key).toUpperCase()
        else if (event.key >= Qt.Key_0 && event.key <= Qt.Key_9) key = String.fromCharCode(event.key)
        else if (event.key >= Qt.Key_F1 && event.key <= Qt.Key_F35) key = "F" + (event.key - Qt.Key_F1 + 1)
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) key = "Enter"
        else if (event.key === Qt.Key_Space) key = "Space"
        else if (event.key === Qt.Key_Tab) key = "Tab"
        else if (event.key === Qt.Key_Backtab) key = "Backtab"
        else if (event.key === Qt.Key_Escape) key = "Esc"
        else if (event.key === Qt.Key_Left) key = "Left"
        else if (event.key === Qt.Key_Right) key = "Right"
        else if (event.key === Qt.Key_Up) key = "Up"
        else if (event.key === Qt.Key_Down) key = "Down"
        else if (event.key === Qt.Key_Home) key = "Home"
        else if (event.key === Qt.Key_End) key = "End"
        else if (event.key === Qt.Key_PageUp) key = "PageUp"
        else if (event.key === Qt.Key_PageDown) key = "PageDown"
        else if (event.text !== "") key = String(event.text).toUpperCase()
        if (key === "") return ""
        parts.push(key)
        return parts.join("+")
    }

    function activate() {
        normalize()
        var item = items[focusIndex]
        if (!item || item.kind === "header") return
        if (item.kind === "toggle") {
            browser.setSetting(item.id, !isOn(item.id, true))
            armedAction = ""
        } else if (item.kind === "zoom") {
            cycleZoom()
        } else if (item.kind === "choice") {
            cycleSearchEngine(1)
        } else if (item.kind === "binding") {
            beginCapture(item)
        } else if (item.id === "clearData" || item.id === "clearDownloads") {
            if (armedAction !== item.id) { armedAction = item.id; return }
            armedAction = ""
            if (item.id === "clearData") browser.clearBrowsingData()
            else browser.clearDownloads()
        } else if (item.id === "resetKeys") {
            var defaults = {
                "gamepad.confirm": "A", "gamepad.back": "B", "gamepad.menu": "START",
                "gamepad.history": "Y", "gamepad.address": "VIEW", "gamepad.newTab": "X",
                "gamepad.prevTab": "L1", "gamepad.nextTab": "R1",
                "keyboard.address": "Ctrl+L", "keyboard.newTab": "Ctrl+T",
                "keyboard.closeTab": "Ctrl+W", "keyboard.reopenTab": "Ctrl+Shift+T",
                "keyboard.find": "Ctrl+F", "keyboard.tabs": "Ctrl+Tab"
            }
            for (var key in defaults)
                browser.setSetting(key, defaults[key])
        }
    }

    Keys.onUpPressed: function(event) { if (capturing !== "") { event.accepted = false; return } event.accepted = true; moveFocus("up") }
    Keys.onDownPressed: function(event) { if (capturing !== "") { event.accepted = false; return } event.accepted = true; moveFocus("down") }
    Keys.onLeftPressed: function(event) { if (capturing !== "") { event.accepted = false; return } event.accepted = true; moveFocus("left") }
    Keys.onRightPressed: function(event) { if (capturing !== "") { event.accepted = false; return } event.accepted = true; moveFocus("right") }
    Keys.onReturnPressed: function(event) { if (capturing !== "") { event.accepted = false; return } event.accepted = true; activate() }
    Keys.onEnterPressed: function(event) { if (capturing !== "") { event.accepted = false; return } event.accepted = true; activate() }
    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
            if (cancelCapture()) { event.accepted = true; return }
        }
        if (capturing === "keyboard") {
            var chord = keyToChord(event)
            if (chord === "" || chord === "Ctrl" || chord === "Alt" || chord === "Shift" || chord === "Meta") return
            browser.setSetting(captureKey, chord)
            capturing = ""
            captureKey = ""
            event.accepted = true
        }
    }

    onActiveChanged: {
        if (active) focusDefault()
        else { cancelCapture(); armedAction = "" }
    }

    AetherisModalFrame {
        anchors.fill: parent
        theme: settings.theme
        open: settings.active
        title: "浏览器设置"
        subtitle: settings.capturing !== "" ? "请按下新的按键以绑定（返回取消）" : ""
        dialogWidth: settings.theme.scale.w(980)
        dialogHeight: settings.theme.scale.h(700)
        showCloseButton: true
        onCloseRequested: settings.closeRequested()

        Column {
            anchors.fill: parent
            spacing: settings.theme.scale.h(10)

            ListView {
                id: list
                width: parent.width
                height: parent.height - (searchPluginSlot.hasEntries ? searchPluginSlot.height + settings.theme.scale.h(12) : 0)
                spacing: settings.theme.scale.h(6)
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: settings.items

                delegate: Item {
                    required property int index
                    required property var modelData
                    readonly property bool isHeader: modelData.kind === "header"
                    readonly property bool rowFocused: settings.active && settings.focusIndex === index
                    readonly property bool isCapturingThis: settings.capturing !== "" && settings.captureKey === modelData.bindingKey
                    width: list.width
                    height: isHeader ? settings.theme.scale.h(34) : settings.theme.pageRowHeight

                    Text {
                        visible: isHeader
                        anchors.left: parent.left
                        anchors.leftMargin: settings.theme.scale.w(4)
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: settings.theme.scale.h(4)
                        text: modelData.title
                        font.family: settings.theme.fontFamily
                        font.pixelSize: settings.theme.pageMetaSize
                        font.weight: Font.DemiBold
                        color: settings.theme.inkMuted
                    }

                    ListRowCard {
                        visible: !isHeader
                        anchors.fill: parent
                        theme: settings.theme
                        title: modelData.title
                        subtitle: isCapturingThis ? "等待按键输入…" : (modelData.subtitle || "")
                        focused: rowFocused
                        metaText: {
                            if (modelData.kind === "toggle") return modelData.value ? "已开启" : "已关闭"
                            if (modelData.kind === "zoom" || modelData.kind === "choice") return String(modelData.value || "")
                            if (modelData.kind === "action" && settings.armedAction === modelData.id) return "再次确认"
                            return ""
                        }
                        onActivated: {
                            settings.focusIndex = index
                            settings.activate()
                        }
                    }
                }
            }

            PluginExtensionSlot {
                id: searchPluginSlot
                width: parent.width
                theme: settings.theme
                systemService: settings.systemService
                entrypointKind: "browser_search_provider"
                displayMode: "rows"
                sectionTitle: "扩展搜索引擎"
            }
        }
    }
}
