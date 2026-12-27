import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 标准化插件 UI 扩展槽 (PluginExtensionSlot)
// =============================================================================
// 为未来 Rust 插件系统提供统一扩展挂载点：
// - 自动通过 systemService.pluginEntrypoints(entrypointKind) 发现扩展
// - 监听 systemService.pluginsChanged 动态刷新
// - 未安装任何插件或 service 不可用时零占位、零报错、零死入口
// =============================================================================

Item {
    id: slot

    required property Theme theme
    property var systemService: null
    property string entrypointKind: ""
    property var contextPayload: ({})
    property string displayMode: "rows" // pills | sidebar | rows | cards
    property string sectionTitle: ""
    property bool focused: false
    property int focusedIndex: -1

    property var entries: []
    readonly property int count: entries ? entries.length : 0
    readonly property bool hasEntries: count > 0

    signal entryInvoked(int index, var entry)
    signal actionResult(bool ok, string message, var data)
    signal toastRequested(string message)

    visible: hasEntries
    implicitHeight: hasEntries ? contentLayout.implicitHeight : 0
    height: hasEntries ? implicitHeight : 0

    function refreshEntries() {
        if (!systemService || typeof systemService.pluginEntrypoints !== "function" || entrypointKind === "") {
            entries = []
            return
        }
        try {
            var list = systemService.pluginEntrypoints(entrypointKind)
            entries = Array.isArray(list) ? list : []
        } catch (e) {
            console.warn("[PluginExtensionSlot] refresh failed (" + entrypointKind + "):", e)
            entries = []
        }
    }

    function invokeEntry(index, extraPayload) {
        if (!entries || index < 0 || index >= entries.length)
            return false
        var entry = entries[index]
        if (!entry || !entry.entrypoint)
            return false
        entryInvoked(index, entry)
        if (!systemService || typeof systemService.invokePluginAction !== "function") {
            actionResult(false, "插件宿主不可用", null)
            return false
        }
        var merged = Object.assign({}, contextPayload || {}, extraPayload || {})
        var pluginId = String(entry.plugin_id || "")
        var action = String(entry.entrypoint.action || "describe")
        var res = systemService.invokePluginAction(pluginId, action, merged)
        var ok = Boolean(res && res.ok === true)
        var msg = String((res && res.message) || (ok ? (entry.entrypoint.label + "：已执行") : "插件动作执行失败"))
        actionResult(ok, msg, res)
        if (msg.length > 0)
            toastRequested(msg)
        return ok
    }

    function entryLabel(item) {
        return (item && item.entrypoint && item.entrypoint.label) ? String(item.entrypoint.label) : "插件扩展"
    }

    function entryDesc(item) {
        return (item && item.entrypoint && item.entrypoint.description) ? String(item.entrypoint.description) : ""
    }

    function entryGlyph(item) {
        return (item && item.entrypoint && item.entrypoint.icon) ? String(item.entrypoint.icon) : "layers"
    }

    onSystemServiceChanged: refreshEntries()
    onEntrypointKindChanged: refreshEntries()
    Component.onCompleted: refreshEntries()

    Connections {
        target: slot.systemService
        ignoreUnknownSignals: true
        function onPluginsChanged() { slot.refreshEntries() }
    }

    Column {
        id: contentLayout
        width: parent.width
        spacing: slot.theme.scale.h(6)

        Text {
            visible: slot.hasEntries && slot.sectionTitle.length > 0
            text: slot.sectionTitle
            font.family: slot.theme.fontFamily
            font.pixelSize: slot.theme.pageMetaSize
            font.weight: Font.Medium
            color: slot.theme.inkMuted
            leftPadding: slot.displayMode === "sidebar" ? slot.theme.scale.w(12) : 0
        }

        // pills 模式
        Flow {
            visible: slot.displayMode === "pills"
            width: parent.width
            spacing: slot.theme.scale.w(8)

            Repeater {
                model: slot.displayMode === "pills" ? slot.entries : []
                delegate: ActionPillButton {
                    required property int index
                    required property var modelData
                    theme: slot.theme
                    label: slot.entryLabel(modelData)
                    glyph: slot.entryGlyph(modelData)
                    focused: slot.focused && slot.focusedIndex === index
                    onActivated: slot.invokeEntry(index, null)
                }
            }
        }

        // sidebar 模式
        Column {
            visible: slot.displayMode === "sidebar"
            width: parent.width
            spacing: slot.theme.scale.h(4)

            Repeater {
                model: slot.displayMode === "sidebar" ? slot.entries : []
                delegate: SidebarNavItem {
                    required property int index
                    required property var modelData
                    theme: slot.theme
                    title: slot.entryLabel(modelData)
                    glyph: slot.entryGlyph(modelData)
                    focused: slot.focused && slot.focusedIndex === index
                    onActivated: slot.invokeEntry(index, null)
                }
            }
        }

        // rows 模式
        Column {
            visible: slot.displayMode === "rows"
            width: parent.width
            spacing: slot.theme.scale.h(6)

            Repeater {
                model: slot.displayMode === "rows" ? slot.entries : []
                delegate: ListRowCard {
                    required property int index
                    required property var modelData
                    theme: slot.theme
                    title: slot.entryLabel(modelData)
                    subtitle: slot.entryDesc(modelData)
                    glyph: slot.entryGlyph(modelData)
                    focused: slot.focused && slot.focusedIndex === index
                    onActivated: slot.invokeEntry(index, null)
                }
            }
        }

        // cards 模式
        Flow {
            visible: slot.displayMode === "cards"
            width: parent.width
            spacing: slot.theme.scale.w(12)

            Repeater {
                model: slot.displayMode === "cards" ? slot.entries : []
                delegate: GridCard {
                    required property int index
                    required property var modelData
                    theme: slot.theme
                    width: slot.theme.scale.w(220)
                    height: slot.theme.scale.h(112)
                    focused: slot.focused && slot.focusedIndex === index
                    onActivated: slot.invokeEntry(index, null)

                    Column {
                        anchors.fill: parent
                        spacing: slot.theme.scale.h(6)
                        LineGlyph {
                            width: slot.theme.scale.w(20)
                            height: slot.theme.scale.w(20)
                            kind: slot.entryGlyph(modelData)
                            stroke: slot.theme.inkSecondary
                        }
                        Text {
                            width: parent.width
                            text: slot.entryLabel(modelData)
                            font.family: slot.theme.fontFamily
                            font.pixelSize: slot.theme.pageRowTitleSize
                            font.weight: Font.Medium
                            color: slot.theme.ink
                            elide: Text.ElideRight
                        }
                        Text {
                            visible: slot.entryDesc(modelData).length > 0
                            width: parent.width
                            text: slot.entryDesc(modelData)
                            font.family: slot.theme.fontFamily
                            font.pixelSize: slot.theme.pageMetaSize
                            color: slot.theme.inkMuted
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }
}
