import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 遥控器/手柄本地插件包与路径选择器 (PluginImportPicker)
// =============================================================================
// 仅负责展示 Rust browse_fs 返回的目录与 .aethplug/manifest 目录，不含文件解析。
// =============================================================================

FocusScope {
    id: picker

    required property Theme theme
    property var systemService: null
    property string mode: "package" // "package" | "path_file" | "path_dir"
    property string titleText: mode === "package" ? "导入本地插件包" : "选择本地路径"
    property string initialPath: ""

    property string currentPath: ""
    property string parentPath: ""
    property var roots: []
    property var entries: []
    property string errorMessage: ""
    property string focusZone: "list" // "roots" | "list" | "actions"
    property int rootIndex: 0
    property int listIndex: 0
    property int actionIndex: 0 // 0: 上一级, 1: 选择当前目录(path_dir), 2: 取消

    signal selected(string path)
    signal cancelled()

    visible: true

    readonly property var displayEntries: {
        var out = []
        if (parentPath && parentPath.length > 0 && parentPath !== currentPath) {
            out.push({ name: "返回上一级目录 (..)", path: parentPath, kind: "parent", size_bytes: 0, readable: true })
        }
        for (var i = 0; i < entries.length; ++i) {
            var e = entries[i]
            if (!e) continue
            if (mode === "path_dir" && e.kind !== "dir" && e.kind !== "manifest_dir")
                continue
            out.push(e)
        }
        return out
    }

    function loadDirectory(path) {
        if (!systemService || typeof systemService.pluginBrowseLocal !== "function") {
            errorMessage = "插件宿主服务不可用"
            entries = []
            return
        }
        var res = systemService.pluginBrowseLocal(path || "")
        currentPath = String(res.current_path || "")
        parentPath = res.parent_path ? String(res.parent_path) : ""
        roots = res.roots || []
        entries = res.entries || []
        errorMessage = (res.ok === false && res.error) ? String(res.error) : ""
        listIndex = 0
        if (entryListView && displayEntries.length > 0)
            entryListView.positionViewAtIndex(0, ListView.Contain)
        if (displayEntries.length === 0 && roots.length > 0)
            focusZone = "actions"
        else
            focusZone = "list"
    }

    function formatSize(bytes) {
        var n = Number(bytes || 0)
        if (n <= 0) return ""
        if (n < 1024) return n + " B"
        if (n < 1024 * 1024) return (n / 1024).toFixed(1) + " KB"
        return (n / (1024 * 1024)).toFixed(2) + " MB"
    }

    function kindLabel(kind) {
        if (kind === "aethplug") return "插件包 (.aethplug)"
        if (kind === "manifest_dir") return "插件目录 (含清单)"
        if (kind === "parent") return "上级目录"
        return "文件夹"
    }

    function kindIcon(kind) {
        if (kind === "aethplug") return "package"
        if (kind === "manifest_dir") return "apps"
        if (kind === "parent") return "arrow-up"
        return "folder"
    }

    function activateCurrent() {
        if (focusZone === "roots") {
            if (rootIndex >= 0 && rootIndex < roots.length)
                loadDirectory(String(roots[rootIndex].path || ""))
            return
        }
        if (focusZone === "actions") {
            if (actionIndex === 0 && parentPath.length > 0) loadDirectory(parentPath)
            else if (actionIndex === 1 && mode === "path_dir" && currentPath.length > 0) selected(currentPath)
            else cancelled()
            return
        }
        if (listIndex < 0 || listIndex >= displayEntries.length) return
        var item = displayEntries[listIndex]
        if (!item) return
        if (item.kind === "parent") {
            loadDirectory(String(item.path))
        } else if (item.kind === "dir") {
            if (item.readable === false) {
                errorMessage = "目录无读取权限：" + String(item.name)
                return
            }
            loadDirectory(String(item.path))
        } else if (item.kind === "aethplug" || item.kind === "manifest_dir") {
            selected(String(item.path))
        }
    }

    function handleGamepadAction(action) {
        if (action === "back") {
            cancelled()
            return true
        }
        if (action === "up") {
            if (focusZone === "actions") {
                if (displayEntries.length > 0) focusZone = "list"
                else if (roots.length > 0) focusZone = "roots"
            } else if (focusZone === "list") {
                if (listIndex > 0) {
                    listIndex--
                    entryListView.positionViewAtIndex(listIndex, ListView.Contain)
                } else if (roots.length > 0) {
                    focusZone = "roots"
                }
            }
            return true
        }
        if (action === "down") {
            if (focusZone === "roots") {
                if (displayEntries.length > 0) { focusZone = "list"; listIndex = 0 }
                else focusZone = "actions"
            } else if (focusZone === "list") {
                if (listIndex < displayEntries.length - 1) {
                    listIndex++
                    entryListView.positionViewAtIndex(listIndex, ListView.Contain)
                } else {
                    focusZone = "actions"
                    actionIndex = 0
                }
            }
            return true
        }
        if (action === "left") {
            if (focusZone === "roots" && roots.length > 0)
                rootIndex = (rootIndex - 1 + roots.length) % roots.length
            else if (focusZone === "actions")
                actionIndex = Math.max(0, actionIndex - 1)
            return true
        }
        if (action === "right") {
            if (focusZone === "roots" && roots.length > 0)
                rootIndex = (rootIndex + 1) % roots.length
            else if (focusZone === "actions") {
                var maxAct = (mode === "path_dir") ? 2 : 1
                actionIndex = Math.min(maxAct, actionIndex + 1)
            }
            return true
        }
        if (action === "confirm") {
            activateCurrent()
            return true
        }
        return true
    }

    Keys.onUpPressed: function(event) { handleGamepadAction("up"); event.accepted = true }
    Keys.onDownPressed: function(event) { handleGamepadAction("down"); event.accepted = true }
    Keys.onLeftPressed: function(event) { handleGamepadAction("left"); event.accepted = true }
    Keys.onRightPressed: function(event) { handleGamepadAction("right"); event.accepted = true }
    Keys.onReturnPressed: function(event) { handleGamepadAction("confirm"); event.accepted = true }
    Keys.onEnterPressed: function(event) { handleGamepadAction("confirm"); event.accepted = true }
    Keys.onSelectPressed: function(event) { handleGamepadAction("confirm"); event.accepted = true }

    Component.onCompleted: {
        loadDirectory(initialPath)
        Qt.callLater(function() { picker.forceActiveFocus() })
    }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(picker.theme.scrim.r, picker.theme.scrim.g, picker.theme.scrim.b, 0.56)
        MouseArea { anchors.fill: parent; onClicked: {} }
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(Math.round(960 * theme.uiScale), parent.width - Math.round(96 * theme.uiScale))
        height: Math.min(Math.round(640 * theme.uiScale), parent.height - Math.round(96 * theme.uiScale))
        radius: theme.radiusLg
        color: theme.paperElevated
        border.width: 1
        border.color: theme.hairlineStrong

        Column {
            anchors.fill: parent
            anchors.margins: Math.round(24 * theme.uiScale)
            spacing: Math.round(14 * theme.uiScale)

            Row {
                width: parent.width
                spacing: Math.round(12 * theme.uiScale)

                LineGlyph {
                    width: Math.round(22 * theme.uiScale)
                    height: Math.round(22 * theme.uiScale)
                    kind: "folder"
                    stroke: theme.accentWarm
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: picker.titleText
                    font.pixelSize: Math.round(22 * theme.uiScale)
                    font.weight: Font.Bold
                    font.family: theme.fontFamily
                    color: theme.ink
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // 快捷位置栏
            Row {
                width: parent.width
                spacing: Math.round(8 * theme.uiScale)
                visible: picker.roots.length > 0

                Repeater {
                    model: picker.roots
                    delegate: Rectangle {
                        height: Math.round(34 * theme.uiScale)
                        width: rootLbl.implicitWidth + Math.round(24 * theme.uiScale)
                        radius: theme.radiusPill
                        readonly property bool focusedChip: picker.focusZone === "roots" && picker.rootIndex === index
                        color: focusedChip ? theme.focusSurface : theme.paperCard
                        border.width: focusedChip ? theme.shellFocusBorderWidth : 1
                        border.color: focusedChip ? theme.focusWarm : theme.hairline

                        Text {
                            id: rootLbl
                            anchors.centerIn: parent
                            text: String(modelData.name || "")
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            font.weight: focusedChip ? Font.DemiBold : Font.Normal
                            font.family: theme.fontFamily
                            color: focusedChip ? theme.ink : theme.inkSecondary
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                picker.focusZone = "roots"
                                picker.rootIndex = index
                                picker.loadDirectory(String(modelData.path || ""))
                            }
                        }
                    }
                }
            }

            // 当前路径条
            Rectangle {
                width: parent.width
                height: Math.round(38 * theme.uiScale)
                radius: theme.radiusSm
                color: theme.paperSunken
                border.width: 1
                border.color: theme.hairline

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: Math.round(12 * theme.uiScale)
                    text: picker.currentPath.length > 0 ? picker.currentPath : "未选择目录"
                    elide: Text.ElideMiddle
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkSecondary
                }
            }

            // 错误或空提示
            Rectangle {
                visible: picker.errorMessage.length > 0
                width: parent.width
                height: errLbl.implicitHeight + Math.round(16 * theme.uiScale)
                radius: theme.radiusSm
                color: Qt.rgba(theme.dangerSoft.r, theme.dangerSoft.g, theme.dangerSoft.b, 0.12)
                border.width: 1
                border.color: theme.dangerSoft

                Text {
                    id: errLbl
                    anchors.fill: parent
                    anchors.margins: Math.round(8 * theme.uiScale)
                    text: picker.errorMessage
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.dangerSoft
                }
            }

            // 文件/目录列表
            Item {
                width: parent.width
                height: parent.height - Math.round(215 * theme.uiScale)

                ListView {
                    id: entryListView
                    anchors.fill: parent
                    clip: true
                    spacing: Math.round(6 * theme.uiScale)
                    model: picker.displayEntries
                    visible: picker.displayEntries.length > 0

                    delegate: Rectangle {
                        width: entryListView.width
                        height: Math.round(54 * theme.uiScale)
                        radius: theme.radiusMd
                        readonly property bool focusedRow: picker.focusZone === "list" && picker.listIndex === index
                        color: focusedRow ? theme.focusSurface : theme.paperCard
                        border.width: focusedRow ? theme.shellFocusBorderWidth : 1
                        border.color: focusedRow ? theme.focusWarm : theme.hairline

                        Row {
                            anchors.fill: parent
                            anchors.leftMargin: Math.round(14 * theme.uiScale)
                            anchors.rightMargin: Math.round(14 * theme.uiScale)
                            spacing: Math.round(12 * theme.uiScale)

                            LineGlyph {
                                width: Math.round(20 * theme.uiScale)
                                height: Math.round(20 * theme.uiScale)
                                kind: picker.kindIcon(modelData.kind)
                                stroke: (modelData.kind === "aethplug" || modelData.kind === "manifest_dir")
                                        ? theme.accentWarm : theme.iconInk
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                width: parent.width - Math.round(230 * theme.uiScale)
                                text: String(modelData.name || "")
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(15 * theme.uiScale)
                                font.weight: focusedRow ? Font.DemiBold : Font.Normal
                                font.family: theme.fontFamily
                                color: modelData.readable === false ? theme.inkMuted : theme.ink
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                width: Math.round(170 * theme.uiScale)
                                horizontalAlignment: Text.AlignRight
                                text: picker.kindLabel(modelData.kind)
                                      + (Number(modelData.size_bytes || 0) > 0 ? (" · " + picker.formatSize(modelData.size_bytes)) : "")
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: (modelData.kind === "aethplug" || modelData.kind === "manifest_dir")
                                       ? theme.accentWarm : theme.inkMuted
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                picker.focusZone = "list"
                                picker.listIndex = index
                                picker.activateCurrent()
                            }
                        }
                    }
                }

                Rectangle {
                    visible: picker.displayEntries.length === 0
                    anchors.fill: parent
                    radius: theme.radiusMd
                    color: theme.paperCard
                    border.width: 1
                    border.color: theme.hairline

                    Column {
                        anchors.centerIn: parent
                        spacing: Math.round(8 * theme.uiScale)
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "当前目录没有可用的插件包 (.aethplug) 或插件清单目录"
                            font.pixelSize: Math.round(15 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkSecondary
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "可选择上方快捷路径或返回上一级继续浏览"
                            font.pixelSize: Math.round(13 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkMuted
                        }
                    }
                }
            }

            // 底部按钮行
            Row {
                anchors.right: parent.right
                spacing: Math.round(10 * theme.uiScale)

                Rectangle {
                    visible: picker.parentPath.length > 0
                    height: Math.round(40 * theme.uiScale)
                    width: Math.round(120 * theme.uiScale)
                    radius: theme.radiusPill
                    readonly property bool focusedBtn: picker.focusZone === "actions" && picker.actionIndex === 0
                    color: focusedBtn ? theme.focusSurface : theme.paperCard
                    border.width: focusedBtn ? theme.shellFocusBorderWidth : 1
                    border.color: focusedBtn ? theme.focusWarm : theme.hairline

                    Text {
                        anchors.centerIn: parent
                        text: "上一级"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.ink
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: picker.loadDirectory(picker.parentPath)
                    }
                }

                Rectangle {
                    visible: picker.mode === "path_dir"
                    height: Math.round(40 * theme.uiScale)
                    width: Math.round(150 * theme.uiScale)
                    radius: theme.radiusPill
                    readonly property bool focusedBtn: picker.focusZone === "actions" && picker.actionIndex === 1
                    color: focusedBtn ? theme.focusInk : theme.paperCard
                    border.width: focusedBtn ? theme.shellFocusBorderWidth : 1
                    border.color: focusedBtn ? theme.focusWarm : theme.hairline

                    Text {
                        anchors.centerIn: parent
                        text: "选择此目录"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.weight: Font.DemiBold
                        font.family: theme.fontFamily
                        color: parent.focusedBtn ? theme.focusInkText : theme.ink
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: picker.selected(picker.currentPath)
                    }
                }

                Rectangle {
                    height: Math.round(40 * theme.uiScale)
                    width: Math.round(110 * theme.uiScale)
                    radius: theme.radiusPill
                    readonly property bool focusedBtn: picker.focusZone === "actions"
                        && picker.actionIndex === (picker.mode === "path_dir" ? 2 : 1)
                    color: focusedBtn ? theme.focusSurface : theme.paperCard
                    border.width: focusedBtn ? theme.shellFocusBorderWidth : 1
                    border.color: focusedBtn ? theme.focusWarm : theme.hairline

                    Text {
                        anchors.centerIn: parent
                        text: "取消"
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: picker.cancelled()
                    }
                }
            }
        }
    }
}
