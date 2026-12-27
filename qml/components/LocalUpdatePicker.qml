import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 遥控器/手柄本地更新包选择器 (LocalUpdatePicker)
// =============================================================================
// 复用 NativeSystemAppsBridge 进行目录浏览（用户目录 / 下载 / 已挂载 USB 外部存储），
// 仅展示目录与 Arch `.pkg.tar.zst` 包，支持选中单包或选定包含更新包的当前目录。
// 不调用无法用手柄操作的桌面 GTK 文件对话框。
// =============================================================================

FocusScope {
    id: picker

    required property Theme theme
    property var bridge: (typeof NativeSystemAppsBridge !== "undefined") ? NativeSystemAppsBridge : null
    property string titleText: "选择本地更新包"
    property string currentPath: ""
    property string parentPath: ""
    property var roots: []
    property var entries: []
    property int pkgCountInCurrentDir: 0
    property string errorMessage: ""

    property string focusZone: "list" // "roots" | "list" | "actions"
    property int rootIndex: 0
    property int listIndex: 0
    property int actionIndex: 0 // 0: 上一级, 1: 使用此目录, 2: 取消 (dynamically computed)

    readonly property var actionButtons: {
        var btns = []
        if (parentPath.length > 0)
            btns.push({ id: "up", label: "上一级", primary: false })
        if (pkgCountInCurrentDir > 0 && currentPath.length > 0)
            btns.push({ id: "use_dir", label: "使用此目录", primary: true })
        btns.push({ id: "cancel", label: "取消", primary: false })
        return btns
    }

    readonly property var actionBarActions: [
        { id: "move", label: "移动", gamepad: "LS", remote: "DPAD", enabled: true },
        { id: "confirm", label: "打开 / 选择", enabled: true },
        { id: "back", label: "返回更新页", enabled: true }
    ]

    signal selected(string path)
    signal cancelled()

    visible: true
    focus: true

    function isPkgFile(name) {
        return String(name || "").toLowerCase().endsWith(".pkg.tar.zst")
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

        if (bridge && typeof bridge.homePath === "function") {
            var hp = String(bridge.homePath() || "")
            if (hp.length > 0) {
                pushRoot("下载目录", hp + "/Downloads")
                pushRoot("用户主目录", hp)
            }
        }
        if (bridge && typeof bridge.getQuickAccessBookmarks === "function") {
            var bms = bridge.getQuickAccessBookmarks() || []
            for (var i = 0; i < bms.length; ++i) {
                var bm = bms[i]
                if (!bm || !bm.path) continue
                pushRoot(String(bm.name || "位置"), String(bm.path))
            }
        }
        if (bridge && typeof bridge.getStorageDevices === "function") {
            var devs = bridge.getStorageDevices() || []
            for (var d = 0; d < devs.length; ++d) {
                var dev = devs[d]
                if (!dev || !dev.rootPath) continue
                var rp = String(dev.rootPath)
                if (rp === "/" || rp === "/boot" || rp === "/boot/efi" || rp === "/efi") continue
                pushRoot(String(dev.name || dev.label || rp), rp)
            }
        }
        roots = out
    }

    function loadDirectory(path) {
        if (!bridge || typeof bridge.scanDirectory !== "function") {
            errorMessage = "本地文件浏览服务不可用"
            entries = []
            pkgCountInCurrentDir = 0
            return
        }
        var target = String(path || "")
        if (target.length === 0) {
            if (typeof bridge.homePath === "function") {
                var dl = String(bridge.homePath() || "") + "/Downloads"
                if (typeof bridge.directoryExists === "function" && bridge.directoryExists(dl))
                    target = dl
                else
                    target = String(bridge.homePath() || "/")
            } else {
                target = "/"
            }
        }

        currentPath = target
        parentPath = computeParentPath(target)
        errorMessage = ""
        pkgCountInCurrentDir = 0

        if (typeof bridge.directoryReadable === "function" && !bridge.directoryReadable(target)) {
            errorMessage = "目录无读取权限：" + target
            entries = []
            focusZone = roots.length > 0 ? "roots" : "actions"
            actionIndex = 0
            return
        }

        var raw = bridge.scanDirectory(target, "") || []
        var dirs = []
        var pkgs = []
        var hasChecksum = false
        var hasManifest = false

        for (var i = 0; i < raw.length; ++i) {
            var e = raw[i]
            if (!e) continue
            var name = String(e.name || "")
            if (name === "." || name === "..") continue
            if (e.isDir) {
                dirs.push({
                    name: name,
                    filePath: String(e.filePath || ""),
                    isDir: true,
                    isParent: false,
                    isPkg: false,
                    sizeString: "文件夹"
                })
            } else if (isPkgFile(name)) {
                pkgs.push({
                    name: name,
                    filePath: String(e.filePath || ""),
                    isDir: false,
                    isParent: false,
                    isPkg: true,
                    sizeString: String(e.sizeString || "")
                })
            } else if (name.toLowerCase().endsWith(".sha256") || name === "SHA256SUMS") {
                hasChecksum = true
            } else if (name === "manifest.json") {
                hasManifest = true
            }
        }

        dirs.sort(function(a, b) { return a.name.localeCompare(b.name) })
        pkgs.sort(function(a, b) { return a.name.localeCompare(b.name) })

        var out = []
        if (parentPath.length > 0 && parentPath !== currentPath) {
            out.push({
                name: "返回上一级目录 (..)",
                filePath: parentPath,
                isDir: true,
                isParent: true,
                isPkg: false,
                sizeString: "上级目录"
            })
        }
        for (var p = 0; p < pkgs.length; ++p) {
            pkgs[p].metaBadge = hasChecksum ? "附带校验" : (hasManifest ? "附带清单" : "Arch 本地包")
            out.push(pkgs[p])
        }
        for (var d = 0; d < dirs.length; ++d) {
            out.push(dirs[d])
        }

        pkgCountInCurrentDir = pkgs.length
        entries = out
        listIndex = 0
        actionIndex = 0
        if (entryListView && entries.length > 0)
            entryListView.positionViewAtIndex(0, ListView.Contain)
        focusZone = entries.length > 0 ? "list" : (roots.length > 0 ? "roots" : "actions")
    }

    function activateActionButton(idx) {
        if (idx < 0 || idx >= actionButtons.length) return
        var id = actionButtons[idx].id
        if (id === "up" && parentPath.length > 0) {
            loadDirectory(parentPath)
        } else if (id === "use_dir" && currentPath.length > 0) {
            selected(currentPath)
        } else {
            cancelled()
        }
    }

    function activateCurrent() {
        if (focusZone === "roots") {
            if (rootIndex >= 0 && rootIndex < roots.length)
                loadDirectory(String(roots[rootIndex].path || ""))
            return
        }
        if (focusZone === "actions") {
            activateActionButton(actionIndex)
            return
        }
        if (listIndex < 0 || listIndex >= entries.length) return
        var item = entries[listIndex]
        if (!item) return
        if (item.isDir || item.isParent) {
            loadDirectory(String(item.filePath || ""))
        } else if (item.isPkg) {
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
                } else {
                    focusZone = "actions"
                    actionIndex = 0
                }
            } else if (focusZone === "list") {
                if (listIndex < entries.length - 1) {
                    listIndex++
                    entryListView.positionViewAtIndex(listIndex, ListView.Contain)
                } else {
                    focusZone = "actions"
                    actionIndex = 0
                }
            } else if (focusZone === "actions") {
                if (roots.length > 0) focusZone = "roots"
                else if (entries.length > 0) { focusZone = "list"; listIndex = 0 }
            }
            return true
        }
        if (action === "left") {
            if (focusZone === "roots" && roots.length > 0)
                rootIndex = (rootIndex - 1 + roots.length) % roots.length
            else if (focusZone === "actions" && actionButtons.length > 0)
                actionIndex = (actionIndex - 1 + actionButtons.length) % actionButtons.length
            return true
        }
        if (action === "right") {
            if (focusZone === "roots" && roots.length > 0)
                rootIndex = (rootIndex + 1) % roots.length
            else if (focusZone === "actions" && actionButtons.length > 0)
                actionIndex = (actionIndex + 1) % actionButtons.length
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
        width: Math.min(Math.round(980 * theme.uiScale), parent.width - Math.round(72 * theme.uiScale))
        height: Math.min(Math.round(640 * theme.uiScale), parent.height - Math.round(72 * theme.uiScale))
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
                    kind: "package"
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
                    text: "· 仅显示 .pkg.tar.zst 与目录"
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkMuted
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // 快捷目录（下载、用户目录、已挂载 USB/外部存储）
            Flickable {
                width: parent.width
                height: Math.round(38 * theme.uiScale)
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

            // 当前路径栏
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
                    text: picker.currentPath
                    elide: Text.ElideMiddle
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkSecondary
                }
            }

            // 文件列表
            Item {
                width: parent.width
                height: parent.height - Math.round(212 * theme.uiScale)

                ListView {
                    id: entryListView
                    anchors.fill: parent
                    clip: true
                    spacing: Math.round(6 * theme.uiScale)
                    model: picker.entries
                    visible: picker.entries.length > 0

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
                                kind: modelData.isParent ? "arrow-up" : (modelData.isDir ? "folder" : "package")
                                stroke: modelData.isPkg ? theme.accentWarm : theme.iconInk
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                width: parent.width - Math.round(236 * theme.uiScale)
                                text: String(modelData.name || "")
                                elide: Text.ElideMiddle
                                font.pixelSize: Math.round(15 * theme.uiScale)
                                font.weight: focusedRow ? Font.DemiBold : Font.Normal
                                font.family: theme.fontFamily
                                color: theme.ink
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                width: Math.round(180 * theme.uiScale)
                                horizontalAlignment: Text.AlignRight
                                text: modelData.isPkg
                                      ? ((modelData.metaBadge || "Arch 包")
                                         + (modelData.sizeString ? (" · " + modelData.sizeString) : ""))
                                      : String(modelData.sizeString || "")
                                elide: Text.ElideRight
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: modelData.isPkg ? theme.accentWarm : theme.inkMuted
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
                        spacing: Math.round(8 * theme.uiScale)
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: picker.errorMessage.length > 0
                                  ? picker.errorMessage
                                  : "当前目录没有 .pkg.tar.zst 更新包"
                            font.pixelSize: Math.round(15 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: picker.errorMessage.length > 0 ? theme.dangerSoft : theme.inkSecondary
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "请切换上方快捷目录（如下载或 USB 存储）"
                            font.pixelSize: Math.round(13 * theme.uiScale)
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

                Repeater {
                    model: picker.actionButtons
                    delegate: Rectangle {
                        height: Math.round(42 * theme.uiScale)
                        width: Math.max(Math.round(112 * theme.uiScale), btnLbl.implicitWidth + Math.round(36 * theme.uiScale))
                        radius: theme.radiusPill
                        readonly property bool focusedBtn: picker.focusZone === "actions" && picker.actionIndex === index
                        color: focusedBtn
                               ? (modelData.primary ? theme.focusInk : theme.focusSurface)
                               : (modelData.primary ? theme.accentWarm : theme.paperCard)
                        border.width: focusedBtn ? theme.shellFocusBorderWidth : 1
                        border.color: focusedBtn ? theme.focusWarm : theme.hairline

                        Text {
                            id: btnLbl
                            anchors.centerIn: parent
                            text: String(modelData.label || "")
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            font.weight: modelData.primary ? Font.DemiBold : Font.Normal
                            font.family: theme.fontFamily
                            color: modelData.primary
                                   ? (focusedBtn ? theme.focusInkText : theme.onMedia)
                                   : theme.ink
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                picker.focusZone = "actions"
                                picker.actionIndex = index
                                picker.activateActionButton(index)
                            }
                        }
                    }
                }
            }
        }
    }
}
