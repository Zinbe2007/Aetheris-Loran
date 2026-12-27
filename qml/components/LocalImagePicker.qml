import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 遥控器/手柄本地壁纸图片选择器 (LocalImagePicker)
// =============================================================================
// 复用 NativeSystemAppsBridge 进行目录浏览与图片元数据校验，
// 仅展示目录与 JPG / JPEG / PNG / WebP 图片，不调用桌面原生文件对话框。
// =============================================================================

FocusScope {
    id: picker

    required property Theme theme
    property var bridge: (typeof NativeSystemAppsBridge !== "undefined") ? NativeSystemAppsBridge : null
    property string titleText: "选择本地壁纸图片"
    property string currentPath: ""
    property string parentPath: ""
    property var roots: []
    property var entries: []
    property string errorMessage: ""
    property var previewInfo: null

    property string focusZone: "list" // "roots" | "list" | "actions"
    property int rootIndex: 0
    property int listIndex: 0
    property int actionIndex: 0 // 0: 上一级, 1: 取消

    readonly property var actionBarActions: [
        { id: "move", label: "移动", gamepad: "LS", remote: "DPAD", enabled: true },
        { id: "confirm", label: "打开 / 导入", enabled: true },
        { id: "back", label: "返回壁纸", enabled: true }
    ]

    signal selected(string path)
    signal cancelled()

    visible: true
    focus: true

    function isAllowedImageSuffix(suffix) {
        var s = String(suffix || "").toLowerCase()
        return s === "jpg" || s === "jpeg" || s === "png" || s === "webp"
    }

    function computeParentPath(p) {
        var s = String(p || "")
        while (s.length > 1 && s.endsWith("/"))
            s = s.slice(0, -1)
        if (s === "" || s === "/") return ""
        var idx = s.lastIndexOf("/")
        if (idx <= 0) return "/"
        return s.slice(0, idx)
    }

    function initRoots() {
        var out = []
        var seen = ({})
        function pushRoot(name, path) {
            var p = String(path || "")
            if (p.length === 0 || seen[p]) return
            if (bridge && typeof bridge.directoryExists === "function" && !bridge.directoryExists(p))
                return
            seen[p] = true
            out.push({ name: name, path: p })
        }

        if (bridge && typeof bridge.getQuickAccessBookmarks === "function") {
            var bms = bridge.getQuickAccessBookmarks() || []
            for (var i = 0; i < bms.length; ++i) {
                var bm = bms[i]
                if (!bm || !bm.path) continue
                pushRoot(String(bm.name || "位置"), String(bm.path))
            }
        }
        if (out.length === 0 && bridge && typeof bridge.homePath === "function") {
            var hp = bridge.homePath()
            pushRoot("个人主目录", hp)
            pushRoot("照片与相册", hp + "/Pictures")
            pushRoot("下载内容", hp + "/Downloads")
        }
        if (bridge && typeof bridge.getStorageDevices === "function") {
            var devs = bridge.getStorageDevices() || []
            for (var d = 0; d < devs.length; ++d) {
                var dev = devs[d]
                if (!dev || !dev.rootPath) continue
                var rp = String(dev.rootPath)
                if (rp === "/") continue
                pushRoot(String(dev.name || dev.label || rp), rp)
            }
        }
        roots = out
    }

    function updatePreview() {
        previewInfo = null
        if (listIndex < 0 || listIndex >= entries.length) return
        var item = entries[listIndex]
        if (!item || item.isDir || !item.isImage) return
        if (bridge && typeof bridge.inspectImageFile === "function") {
            previewInfo = bridge.inspectImageFile(String(item.filePath || ""))
        } else {
            previewInfo = {
                ok: true,
                name: item.name,
                fileUrl: "file://" + String(item.filePath || ""),
                width: 0,
                height: 0,
                format: String(item.suffix || "").toUpperCase(),
                sizeString: String(item.sizeString || "")
            }
        }
    }

    function loadDirectory(path) {
        if (!bridge || typeof bridge.scanDirectory !== "function") {
            errorMessage = "本地文件浏览服务不可用"
            entries = []
            previewInfo = null
            return
        }
        var target = String(path || "")
        if (target.length === 0 && typeof bridge.homePath === "function") {
            var pics = bridge.homePath() + "/Pictures"
            if (typeof bridge.directoryExists === "function" && bridge.directoryExists(pics))
                target = pics
            else
                target = bridge.homePath()
        }
        if (target.length === 0) target = "/"

        currentPath = target
        parentPath = computeParentPath(target)
        errorMessage = ""

        if (typeof bridge.directoryReadable === "function" && !bridge.directoryReadable(target)) {
            errorMessage = "目录无读取权限：" + target
            entries = []
            previewInfo = null
            focusZone = parentPath.length > 0 ? "actions" : (roots.length > 0 ? "roots" : "actions")
            return
        }

        var raw = bridge.scanDirectory(target, "image") || []
        var filtered = []
        if (parentPath.length > 0 && parentPath !== currentPath) {
            filtered.push({
                name: "返回上一级目录 (..)",
                filePath: parentPath,
                isDir: true,
                isParent: true,
                isImage: false,
                suffix: "",
                sizeString: "上级目录"
            })
        }
        for (var i = 0; i < raw.length; ++i) {
            var e = raw[i]
            if (!e) continue
            if (e.isDir) {
                filtered.push({
                    name: String(e.name || ""),
                    filePath: String(e.filePath || ""),
                    isDir: true,
                    isParent: false,
                    isImage: false,
                    suffix: "",
                    sizeString: "文件夹"
                })
            } else if (isAllowedImageSuffix(e.suffix)) {
                filtered.push({
                    name: String(e.name || ""),
                    filePath: String(e.filePath || ""),
                    isDir: false,
                    isParent: false,
                    isImage: true,
                    suffix: String(e.suffix || "").toUpperCase(),
                    sizeString: String(e.sizeString || "")
                })
            }
        }
        entries = filtered
        listIndex = 0
        if (entryListView && entries.length > 0)
            entryListView.positionViewAtIndex(0, ListView.Contain)
        focusZone = entries.length > 0 ? "list" : (roots.length > 0 ? "roots" : "actions")
        updatePreview()
    }

    function activateCurrent() {
        if (focusZone === "roots") {
            if (rootIndex >= 0 && rootIndex < roots.length)
                loadDirectory(String(roots[rootIndex].path || ""))
            return
        }
        if (focusZone === "actions") {
            if (parentPath.length > 0 && actionIndex === 0)
                loadDirectory(parentPath)
            else
                cancelled()
            return
        }
        if (listIndex < 0 || listIndex >= entries.length) return
        var item = entries[listIndex]
        if (!item) return
        if (item.isDir || item.isParent) {
            loadDirectory(String(item.filePath || ""))
        } else if (item.isImage) {
            selected(String(item.filePath || ""))
        }
    }

    function handleGamepadAction(action) {
        if (action === "back") {
            cancelled()
            return true
        }
        if (action === "up") {
            if (focusZone === "actions") {
                if (entries.length > 0) focusZone = "list"
                else if (roots.length > 0) focusZone = "roots"
            } else if (focusZone === "list") {
                if (listIndex > 0) {
                    listIndex--
                    entryListView.positionViewAtIndex(listIndex, ListView.Contain)
                    updatePreview()
                } else if (roots.length > 0) {
                    focusZone = "roots"
                } else {
                    focusZone = "actions"
                    actionIndex = 0
                }
            } else if (focusZone === "roots") {
                focusZone = "actions"
                actionIndex = 0
            }
            return true
        }
        if (action === "down") {
            if (focusZone === "roots") {
                if (entries.length > 0) {
                    focusZone = "list"
                    listIndex = 0
                    updatePreview()
                } else {
                    focusZone = "actions"
                    actionIndex = 0
                }
            } else if (focusZone === "list") {
                if (listIndex < entries.length - 1) {
                    listIndex++
                    entryListView.positionViewAtIndex(listIndex, ListView.Contain)
                    updatePreview()
                } else {
                    focusZone = "actions"
                    actionIndex = 0
                }
            } else if (focusZone === "actions") {
                if (roots.length > 0) focusZone = "roots"
                else if (entries.length > 0) { focusZone = "list"; listIndex = 0; updatePreview() }
            }
            return true
        }
        if (action === "left") {
            if (focusZone === "roots" && roots.length > 0)
                rootIndex = (rootIndex - 1 + roots.length) % roots.length
            else if (focusZone === "actions") {
                var minA = 0
                var maxA = parentPath.length > 0 ? 1 : 0
                actionIndex = (actionIndex - 1 + (maxA - minA + 1)) % (maxA - minA + 1)
            }
            return true
        }
        if (action === "right") {
            if (focusZone === "roots" && roots.length > 0)
                rootIndex = (rootIndex + 1) % roots.length
            else if (focusZone === "actions") {
                var countA = parentPath.length > 0 ? 2 : 1
                actionIndex = (actionIndex + 1) % countA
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
    Keys.onSpacePressed: function(event) { handleGamepadAction("confirm"); event.accepted = true }
    Keys.onSelectPressed: function(event) { handleGamepadAction("confirm"); event.accepted = true }
    Keys.onEscapePressed: function(event) { handleGamepadAction("back"); event.accepted = true }
    Keys.onBackPressed: function(event) { handleGamepadAction("back"); event.accepted = true }

    Component.onCompleted: {
        initRoots()
        loadDirectory("")
        Qt.callLater(function() { picker.forceActiveFocus() })
    }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(picker.theme.scrim.r, picker.theme.scrim.g, picker.theme.scrim.b, 0.58)
        MouseArea { anchors.fill: parent; onClicked: {} }
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(Math.round(1080 * theme.uiScale), parent.width - Math.round(72 * theme.uiScale))
        height: Math.min(Math.round(680 * theme.uiScale), parent.height - Math.round(72 * theme.uiScale))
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
                spacing: Math.round(10 * theme.uiScale)

                LineGlyph {
                    width: Math.round(22 * theme.uiScale)
                    height: Math.round(22 * theme.uiScale)
                    kind: "image"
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

                Text {
                    text: "· 支持 JPG / JPEG / PNG / WebP"
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkMuted
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // 快捷位置
            Flickable {
                width: parent.width
                height: Math.round(36 * theme.uiScale)
                contentWidth: rootsRow.implicitWidth
                clip: true
                visible: picker.roots.length > 0

                Row {
                    id: rootsRow
                    spacing: Math.round(8 * theme.uiScale)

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
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    picker.focusZone = "roots"
                                    picker.rootIndex = index
                                    picker.loadDirectory(String(modelData.path || ""))
                                }
                            }
                        }
                    }
                }
            }

            // 当前路径条
            Rectangle {
                width: parent.width
                height: Math.round(36 * theme.uiScale)
                radius: theme.radiusSm
                color: theme.paperSunken
                border.width: 1
                border.color: theme.hairline

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: Math.round(12 * theme.uiScale)
                    text: picker.currentPath
                    elide: Text.ElideMiddle
                    font.pixelSize: Math.round(12 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkSecondary
                }
            }

            // 主内容：左侧列表 + 右侧预览
            Row {
                width: parent.width
                height: parent.height - Math.round(210 * theme.uiScale)
                spacing: Math.round(16 * theme.uiScale)

                Item {
                    width: parent.width - previewBox.width - Math.round(16 * theme.uiScale)
                    height: parent.height

                    ListView {
                        id: entryListView
                        anchors.fill: parent
                        clip: true
                        spacing: Math.round(6 * theme.uiScale)
                        model: picker.entries
                        visible: picker.entries.length > 0

                        delegate: Rectangle {
                            width: entryListView.width
                            height: Math.round(50 * theme.uiScale)
                            radius: theme.radiusMd
                            readonly property bool focusedRow: picker.focusZone === "list" && picker.listIndex === index
                            color: focusedRow ? theme.focusSurface : theme.paperCard
                            border.width: focusedRow ? theme.shellFocusBorderWidth : 1
                            border.color: focusedRow ? theme.focusWarm : theme.hairline

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: Math.round(14 * theme.uiScale)
                                anchors.rightMargin: Math.round(14 * theme.uiScale)
                                spacing: Math.round(10 * theme.uiScale)

                                LineGlyph {
                                    width: Math.round(18 * theme.uiScale)
                                    height: Math.round(18 * theme.uiScale)
                                    kind: modelData.isParent ? "arrow-up" : (modelData.isDir ? "folder" : "image")
                                    stroke: modelData.isImage ? theme.accentWarm : theme.iconInk
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    width: parent.width - Math.round(150 * theme.uiScale)
                                    text: String(modelData.name || "")
                                    elide: Text.ElideRight
                                    font.pixelSize: Math.round(14 * theme.uiScale)
                                    font.weight: focusedRow ? Font.DemiBold : Font.Normal
                                    font.family: theme.fontFamily
                                    color: theme.ink
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    width: Math.round(112 * theme.uiScale)
                                    horizontalAlignment: Text.AlignRight
                                    text: modelData.isImage
                                          ? (modelData.suffix + " · " + modelData.sizeString)
                                          : modelData.sizeString
                                    elide: Text.ElideRight
                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                    font.family: theme.fontFamily
                                    color: modelData.isImage ? theme.accentWarm : theme.inkMuted
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: {
                                    picker.focusZone = "list"
                                    picker.listIndex = index
                                    picker.updatePreview()
                                }
                                onClicked: {
                                    picker.focusZone = "list"
                                    picker.listIndex = index
                                    picker.activateCurrent()
                                }
                            }
                        }
                    }

                    Rectangle {
                        visible: picker.entries.length === 0
                        anchors.fill: parent
                        radius: theme.radiusMd
                        color: theme.paperCard
                        border.width: 1
                        border.color: theme.hairline

                        Column {
                            anchors.centerIn: parent
                            spacing: Math.round(6 * theme.uiScale)
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: picker.errorMessage.length > 0
                                      ? picker.errorMessage
                                      : "当前目录没有可选的图片或子目录"
                                font.pixelSize: Math.round(14 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: picker.errorMessage.length > 0 ? theme.dangerSoft : theme.inkSecondary
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: "可切换上方快捷位置，支持 JPG / JPEG / PNG / WebP"
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: theme.inkMuted
                            }
                        }
                    }
                }

                // 右侧预览卡片（按卡片尺寸异步解码，不缓存大图）
                Rectangle {
                    id: previewBox
                    width: Math.round(280 * theme.uiScale)
                    height: parent.height
                    radius: theme.radiusMd
                    color: theme.paperCard
                    border.width: 1
                    border.color: theme.hairline

                    Column {
                        anchors.fill: parent
                        anchors.margins: Math.round(14 * theme.uiScale)
                        spacing: Math.round(12 * theme.uiScale)

                        Rectangle {
                            width: parent.width
                            height: Math.round(width * 9 / 16)
                            radius: theme.radiusSm
                            color: theme.paperSunken
                            clip: true

                            Image {
                                anchors.fill: parent
                                visible: picker.previewInfo !== null && picker.previewInfo.ok === true
                                source: (picker.previewInfo && picker.previewInfo.fileUrl) ? picker.previewInfo.fileUrl : ""
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                                cache: false
                                sourceSize: Qt.size(Math.max(1, Math.round(width * 1.5)),
                                                    Math.max(1, Math.round(height * 1.5)))
                            }

                            Text {
                                anchors.centerIn: parent
                                visible: !picker.previewInfo || picker.previewInfo.ok !== true
                                text: (picker.previewInfo && picker.previewInfo.error)
                                      ? picker.previewInfo.error
                                      : "选中图片以预览"
                                width: parent.width - Math.round(20 * theme.uiScale)
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: theme.inkMuted
                            }
                        }

                        Text {
                            width: parent.width
                            text: picker.previewInfo ? String(picker.previewInfo.name || "") : "未选择图片"
                            elide: Text.ElideMiddle
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            font.weight: Font.DemiBold
                            font.family: theme.fontFamily
                            color: theme.ink
                        }

                        Text {
                            width: parent.width
                            visible: picker.previewInfo !== null && picker.previewInfo.ok === true
                            text: {
                                if (!picker.previewInfo) return ""
                                var parts = []
                                if (picker.previewInfo.format) parts.push(picker.previewInfo.format)
                                if (picker.previewInfo.width > 0 && picker.previewInfo.height > 0)
                                    parts.push(picker.previewInfo.width + "×" + picker.previewInfo.height)
                                if (picker.previewInfo.sizeString) parts.push(picker.previewInfo.sizeString)
                                return parts.join(" · ")
                            }
                            wrapMode: Text.WordWrap
                            font.pixelSize: Math.round(12 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkSecondary
                        }

                        Text {
                            width: parent.width
                            text: "选定后会复制到 Aetheris 用户目录保存，原文件移动或删除不影响壁纸显示。"
                            wrapMode: Text.WordWrap
                            font.pixelSize: Math.round(12 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.inkMuted
                        }
                    }
                }
            }

            // 底部按钮
            Row {
                anchors.right: parent.right
                spacing: Math.round(10 * theme.uiScale)

                Rectangle {
                    visible: picker.parentPath.length > 0
                    height: Math.round(40 * theme.uiScale)
                    width: Math.round(112 * theme.uiScale)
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
                        cursorShape: Qt.PointingHandCursor
                        onClicked: picker.loadDirectory(picker.parentPath)
                    }
                }

                Rectangle {
                    height: Math.round(40 * theme.uiScale)
                    width: Math.round(112 * theme.uiScale)
                    radius: theme.radiusPill
                    readonly property bool focusedBtn: picker.focusZone === "actions"
                        && picker.actionIndex === (picker.parentPath.length > 0 ? 1 : 0)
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
                        cursorShape: Qt.PointingHandCursor
                        onClicked: picker.cancelled()
                    }
                }
            }
        }
    }
}
