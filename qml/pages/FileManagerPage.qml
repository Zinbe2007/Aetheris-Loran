import QtQuick
import "../theme"
import "../services"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 10-Foot 文件系统软件 (FileManagerPage)
// =============================================================================
// 职责：
// 1. 面向大屏终端的存储设备、快捷入口与目录资源树管理；
// 2. 手柄 / 遥控器 / 键盘 / 鼠标四种输入方式的完整空间导航；
// 3. 影视联动：打开视频文件自动进入全屏播放器；
// 4. 外接 USB 设备安全弹出、目录刷新与真实文件系统状态反馈；
// 5. 视觉语言与媒体中心、系统设置共用：近黑底、暖橙强调、白色焦点环、
//    Canvas 线性图标与克制的表面层次。
// =============================================================================

FocusScope {
    id: fileManagerPage

    property string ejectPendingPath: ""
    property int ejectConfirmIndex: 0

    // 内置轻量文本预览（text/plain 等），不启动终端/开发工具。
    property bool textViewerOpen: false
    property string textViewerTitle: ""
    property string textViewerContent: ""
    property string textViewerError: ""
    property string textViewerMime: ""
    property bool textViewerTruncated: false
    property real textViewerSize: 0
    property string textViewerReturnSection: "files"

    required property Theme theme
    // 由 Main.qml 注入：页面内异步回调请求焦点时必须先通过统一仲裁，
    // 不能在系统菜单/输入面板打开时把焦点抢回来。
    property var focusManager: null

    function requestPageFocus(item) {
        if (!item) return false
        if (focusManager) return focusManager.requestPageFocus(item)
        item.forceActiveFocus()
        return true
    }

    required property FileService fileService
    property ShellInterface shellInterface: null
    property var mediaService: null
    property var currentTime: new Date()
    // WebDAV 是文件应用的一等“网络位置”，复用既有 NativeWebDav 服务，
    // 不复制任何网络/加密/传输逻辑。
    property var webDavBackend: null
    property var inputService: null
    property var systemService: null
    property string profileHint: ""
    readonly property bool webDavPanelActive: webDavPanel ? webDavPanel.active === true : false
    property var _webDavReturnContext: null

    signal backRequested()
    signal toastRequested(string msg)

    // 底部控制器提示栏：面板/预览打开时显示对应层级真正可用的操作。
    readonly property var actionBarActions: {
        if (webDavPanelActive && webDavPanel)
            return webDavPanel.actionBarActions
        if (textViewerOpen) {
            return [
                { id: "back", label: "返回文件列表", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        var actions = [
            { id: "move", label: "移动", gamepad: "LS", remote: "DPAD", enabled: true },
            { id: "confirm", label: activeSection === "sidebar" ? "打开位置" : "打开",
              gamepad: "A", remote: "OK", enabled: true },
            { id: "back", label: "返回上级", gamepad: "B", remote: "BACK", enabled: true },
            { id: "filterPrev", label: "上一筛选", gamepad: "LB", remote: "", enabled: true },
            { id: "filterNext", label: "下一筛选", gamepad: "RB", remote: "", enabled: true }
        ]
        if (activeSection === "sidebar")
            actions.splice(2, 0, { id: "options", label: "设备选项", gamepad: "X", remote: "MENU", enabled: true })
        actions.push({ id: "system", label: "系统菜单", gamepad: "MENU", remote: "MENU", enabled: true })
        return actions
    }


    // -------------------------------------------------------------------------
    // 媒体中心同源调色板 (Cinematic Palette)
    // -------------------------------------------------------------------------
    readonly property color bgBase: theme.paper
    readonly property color bgElevated: theme.paperElevated
    readonly property color surface: theme.paperCard
    readonly property color surfaceHover: theme.paperHover
    readonly property color lineSubtle: theme.hairline
    readonly property color textPrimary: theme.ink
    readonly property color textSecondary: theme.inkSecondary
    readonly property color textMuted: theme.inkMuted
    readonly property color accent: theme.accentWarm
    readonly property color gold: theme.accentGold
    readonly property color progressBlue: theme.accentSage
    readonly property color focusWhite: theme.focusInk
    readonly property color focusSurface: theme.focusSurface
    readonly property color paperSunken: theme.paperSunken
    readonly property color paperCard: theme.paperCard
    readonly property color paperElevated: theme.paperElevated
    readonly property color accentWarm: theme.accentWarm
    readonly property color iconInk: theme.iconInk
    readonly property color focusInk: theme.focusInk
    readonly property color onMedia: theme.onMedia

    // 焦点区域: "sidebar" (快捷入口 / 存储设备) | "filter" (筛选标签) | "files" (文件网格)
    property string activeSection: "files"
    property int selectedSidebarIndex: 0
    property int selectedFilterIndex: 0
    property int selectedFileIndex: 0

    readonly property var currentFiles: (fileService && fileService.currentFileList) ? fileService.currentFileList : []
    readonly property var selectedFileItem: {
        if (!currentFiles || currentFiles.length === 0) return null
        var index = Math.max(0, Math.min(selectedFileIndex, currentFiles.length - 1))
        return currentFiles[index]
    }
    readonly property var currentDevice: fileService ? fileService.currentDevice : null
    readonly property int bookmarkCount: (fileService && fileService.bookmarks) ? fileService.bookmarks.length : 0

    // 当前路径对应的最具体侧边栏条目 (用于暖橙指示条，避免祖先条目同时高亮)
    readonly property int currentSidebarIndex: {
        var entries = sidebarEntries
        var best = 0
        var bestLength = -1
        for (var i = 0; i < entries.length; ++i) {
            var path = String(entries[i].path || "")
            if (path !== "" && isEntryCurrent(path) && path.length > bestLength) {
                best = i
                bestLength = path.length
            }
        }
        return best
    }

    readonly property var filterOptions: [
        { id: "all", label: "全部", glyph: "apps" },
        { id: "video", label: "视频", glyph: "film" },
        { id: "audio", label: "音频", glyph: "music" },
        { id: "image", label: "图片", glyph: "image" },
        { id: "document", label: "文档", glyph: "file" },
        { id: "package", label: "安装包", glyph: "package" }
    ]

    readonly property var sidebarEntries: {
        var entries = []
        var marks = (fileService && fileService.bookmarks) ? fileService.bookmarks : []
        for (var i = 0; i < marks.length; ++i) {
            var bookmark = marks[i]
            entries.push({
                kind: "bookmark",
                title: bookmark.name,
                path: bookmark.path,
                glyph: bookmark.glyph || "folder",
                removable: false,
                usagePercent: -1
            })
        }

        var devices = (fileService && fileService.storageDevices) ? fileService.storageDevices : []
        for (var j = 0; j < devices.length; ++j) {
            var device = devices[j]
            entries.push({
                kind: "device",
                title: device.name || device.rootPath || "存储设备",
                path: device.rootPath || "/",
                glyph: device.isRemovable ? "drive" : "server",
                removable: device.isRemovable === true,
                usagePercent: device.usagePercent !== undefined ? device.usagePercent : -1,
                freeString: device.freeString || "",
                totalString: device.totalString || ""
            })
        }
        // 网络位置作为最后一个稳定条目：服务器元数据只在面板打开时
        // setProfile 之后读取，避免跨配置域的 URL/用户名泄露。
        entries.push({
            kind: "webdav",
            title: "网络位置 / WebDAV",
            path: "",
            glyph: "cloud",
            removable: false,
            usagePercent: -1,
            trailingText: webDavEntryStatus()
        })
        return entries
    }

    readonly property int webDavEntryIndex: bookmarkCount
        + ((fileService && fileService.storageDevices) ? fileService.storageDevices.length : 0)

    function webDavEntryStatus() {
        if (!webDavBackend)
            return "不可用"
        if (webDavBackend.currentServerId !== undefined && webDavBackend.currentServerId !== "")
            return "已连接"
        var count = webDavBackend.servers ? webDavBackend.servers.length : 0
        return count > 0 ? (count + " 个服务器") : ""
    }

    function webDavProfileId() {
        if (systemService && systemService.currentUser && systemService.currentUser.id)
            return String(systemService.currentUser.id)
        if (profileHint && profileHint.length > 0)
            return String(profileHint)
        return "shared"
    }

    function openWebDav() {
        if (!webDavBackend) {
            toastRequested("WebDAV 服务不可用，无法打开网络位置")
            return
        }
        _webDavReturnContext = captureFocusContext()
        webDavPanel.open()
        if (focusManager) focusManager.pushLayer(webDavPanel)
    }

    function restoreAfterWebDav() {
        if (focusManager) focusManager.popLayer(webDavPanel)
        var ctx = _webDavReturnContext
        _webDavReturnContext = null
        if (ctx) {
            restoreFocusContext(ctx)
        } else if (webDavEntryIndex < sidebarEntries.length) {
            selectedSidebarIndex = webDavEntryIndex
            focusSidebar()
            ensureSidebarVisible()
        } else {
            focusSidebar()
        }
    }

    function closeWebDavPanel() {
        if (webDavPanel.active)
            webDavPanel.close()
    }

    function routeWebDav(action) {
        if (!webDavPanel.active)
            return false
        webDavPanel.handleGamepadAction(action)
        return true
    }

    readonly property string currentFolderName: {
        var path = fileService ? fileService.currentPath : ""
        if (!path || path === "/") return "系统根目录"
        if (path === fileService.homePath) return "个人主目录"
        var parts = path.split("/").filter(function(part) { return part.length > 0 })
        return parts.length > 0 ? parts[parts.length - 1] : "文件"
    }

    readonly property string activeFilterLabel: filterOptionLabel(fileService ? fileService.activeCategory : "all")
    readonly property int columnCount: {
        var available = (gridArea && gridArea.width > 0) ? gridArea.width : width
        var target = Math.floor(available / Math.max(1, theme.scale.w(320)))
        return Math.max(2, Math.min(5, target))
    }

    readonly property string emptyTitle: {
        if (!fileService.currentPathReadable) return "无法访问此目录"
        if (fileService.activeCategory !== "all" && currentFiles.length === 0)
            return "当前目录没有「" + activeFilterLabel + "」"
        return "此目录为空"
    }

    readonly property string emptyHint: {
        if (!fileService.currentPathReadable) return "请检查挂载状态，或返回上级目录"
        return ""
    }

    // -------------------------------------------------------------------------
    // 显示辅助
    // -------------------------------------------------------------------------
    function categoryLabel(category) {
        if (category === "directory") return "文件夹"
        if (category === "video") return "视频"
        if (category === "audio") return "音频"
        if (category === "image") return "图片"
        if (category === "document") return "文档"
        if (category === "package") return "安装包"
        return "文件"
    }

    function categoryGlyph(category) {
        if (category === "directory") return "folder"
        if (category === "video") return "film"
        if (category === "audio") return "music"
        if (category === "image") return "image"
        if (category === "document") return "file"
        if (category === "package") return "package"
        return "file"
    }

    function categoryColor(category) {
        if (category === "directory") return accent
        if (category === "video") return accent
        if (category === "audio") return gold
        if (category === "image") return progressBlue
        if (category === "package") return "#6F8A68"
        if (category === "document") return textSecondary
        return textMuted
    }

    function categoryActionGlyph(category) {
        if (category === "directory") return "chevron-right"
        if (category === "video" || category === "audio") return "play"
        if (category === "image") return "image"
        return ""
    }

    function filterOptionLabel(filterId) {
        for (var i = 0; i < filterOptions.length; ++i) {
            if (filterOptions[i].id === filterId) return filterOptions[i].label
        }
        return "全部"
    }

    function breadcrumbSegments() {
        var path = fileService.currentPath || "/"
        var segments = [{ label: "根目录", path: "/", last: path === "/" }]
        if (path === "/" || path === "") return segments

        var parts = path.split("/").filter(function(part) { return part.length > 0 })
        var accumulated = ""
        for (var i = 0; i < parts.length; ++i) {
            accumulated += "/" + parts[i]
            segments.push({
                label: accumulated === fileService.homePath ? "个人主目录" : parts[i],
                path: accumulated,
                last: i === parts.length - 1
            })
        }
        return segments
    }

    function isEntryCurrent(path) {
        if (!path) return false
        var current = fileService.currentPath || ""
        if (current === path) return true
        if (path === "/") return current.indexOf("/") === 0
        return current.indexOf(path + "/") === 0
    }

    // -------------------------------------------------------------------------
    // 焦点与导航
    // -------------------------------------------------------------------------
    function syncSidebarSelection() {
        var entries = sidebarEntries
        if (!entries || entries.length === 0) {
            selectedSidebarIndex = 0
            return
        }

        var bestIndex = 0
        var bestLength = -1
        for (var i = 0; i < entries.length; ++i) {
            var path = String(entries[i].path || "")
            if (path === "") continue
            if (isEntryCurrent(path) && path.length > bestLength) {
                bestIndex = i
                bestLength = path.length
            }
        }
        selectedSidebarIndex = bestIndex
    }

    function ensureSidebarVisible() {
        if (!sidebarFlickable) return
        var rowHeight = theme.scale.h(46)
        var approximateTop = selectedSidebarIndex * (rowHeight + theme.scale.h(4)) + theme.scale.h(48)
        var viewTop = sidebarFlickable.contentY
        var viewBottom = viewTop + sidebarFlickable.height
        if (approximateTop < viewTop) {
            sidebarFlickable.contentY = Math.max(0, approximateTop - theme.scale.h(12))
        } else if (approximateTop + rowHeight > viewBottom) {
            sidebarFlickable.contentY = Math.min(
                Math.max(0, sidebarFlickable.contentHeight - sidebarFlickable.height),
                approximateTop + rowHeight - sidebarFlickable.height + theme.scale.h(12))
        }
    }

    function ensureFileVisible() {
        if (!fileGridView || currentFiles.length === 0) return
        var index = Math.max(0, Math.min(selectedFileIndex, currentFiles.length - 1))
        Qt.callLater(function() {
            if (fileGridView) fileGridView.positionViewAtIndex(index, GridView.Contain)
        })
    }

    function focusSidebar() {
        activeSection = "sidebar"
        requestPageFocus(sidebarColumn)
        ensureSidebarVisible()
    }

    function focusFilter() {
        activeSection = "filter"
        selectedFilterIndex = Math.max(0, Math.min(selectedFilterIndex, filterOptions.length - 1))
        requestPageFocus(fileManagerPage)
    }

    function applyFilterIndex(index) {
        if (index < 0 || index >= filterOptions.length) return
        selectedFilterIndex = index
        fileService.setCategoryFilter(filterOptions[index].id)
        selectedFileIndex = 0
        if (currentFiles.length > 0) {
            activeSection = "files"
            requestPageFocus(fileManagerPage)
            ensureFileVisible()
        } else {
            activeSection = "filter"
            requestPageFocus(fileManagerPage)
        }
    }

    function syncFilterSelection() {
        var cur = fileService ? fileService.activeCategory : "all"
        for (var i = 0; i < filterOptions.length; ++i) {
            if (filterOptions[i].id === cur) {
                selectedFilterIndex = i
                return
            }
        }
        selectedFilterIndex = 0
    }

    function focusFiles() {
        activeSection = "files"
        requestPageFocus(fileManagerPage)
        ensureFileVisible()
    }

    function navigateSidebar(delta) {
        var count = sidebarEntries.length
        if (count === 0) return
        selectedSidebarIndex = (selectedSidebarIndex + delta + count) % count
        ensureSidebarVisible()
    }

    function activateSidebarEntry(index) {
        var entry = sidebarEntries[index]
        if (!entry) return
        selectedSidebarIndex = index
        if (entry.kind === "webdav") {
            openWebDav()
            return
        }
        fileService.browsePath(entry.path)
        activeSection = "files"
        selectedFileIndex = 0
        requestPageFocus(fileManagerPage)
        ensureFileVisible()
    }

    function selectFile(index) {
        if (currentFiles.length === 0) return
        selectedFileIndex = Math.max(0, Math.min(index, currentFiles.length - 1))
        ensureFileVisible()
    }

    function formatTextSize(bytes) {
        var value = Number(bytes) || 0
        if (value < 1024) return value + " B"
        if (value < 1024 * 1024) return (value / 1024).toFixed(1) + " KB"
        return (value / (1024 * 1024)).toFixed(2) + " MB"
    }

    function showTextViewer(fileItem, result) {
        textViewerReturnSection = activeSection
        textViewerTitle = fileItem && fileItem.name ? String(fileItem.name) : "文本预览"
        textViewerContent = result && result.text !== undefined ? String(result.text) : ""
        textViewerError = result && result.error ? String(result.error) : ""
        textViewerMime = result && result.mimeType ? String(result.mimeType) : ""
        textViewerTruncated = !!(result && result.truncated === true)
        textViewerSize = result && result.size !== undefined ? Number(result.size) : 0
        textViewerOpen = true
        Qt.callLater(function() {
            if (fileManagerPage.textViewerOpen)
                textViewerOverlay.forceActiveFocus()
        })
    }

    function closeTextViewer() {
        if (!textViewerOpen)
            return
        textViewerOpen = false
        textViewerTitle = ""
        textViewerContent = ""
        textViewerError = ""
        textViewerMime = ""
        textViewerTruncated = false
        textViewerSize = 0
        Qt.callLater(function() {
            if (textViewerReturnSection === "sidebar") focusSidebar()
            else focusFiles()
        })
    }

    function openSelectedFile() {
        if (!selectedFileItem) {
            toastRequested("当前目录没有可打开的项目")
            return
        }

        // document / other 先尝试内置文本预览；PDF、Office 等二进制文件
        // 会由 C++ 判定 isText=false，继续走原有外部关联程序。
        if (selectedFileItem.category === "document" || selectedFileItem.category === "other") {
            var preview = fileService.readTextFile(selectedFileItem.filePath)
            if (preview && preview.isText === true) {
                showTextViewer(selectedFileItem, preview)
                return
            }
        }

        fileService.openFile(selectedFileItem)
    }

    function navigateFiles(dx, dy) {
        var count = currentFiles.length
        if (count === 0) return

        var columns = Math.max(1, columnCount)
        var next = selectedFileIndex

        if (dx !== 0) {
            if (dx < 0) {
                if (selectedFileIndex % columns === 0) {
                    focusSidebar()
                    return
                }
                next = selectedFileIndex - 1
            } else {
                if (selectedFileIndex + 1 >= count) return
                if ((selectedFileIndex + 1) % columns === 0) return
                next = selectedFileIndex + 1
            }
        }

        if (dy !== 0) {
            next = selectedFileIndex + dy * columns
            if (next < 0 || next >= count) return
        }

        selectedFileIndex = Math.max(0, Math.min(count - 1, next))
        ensureFileVisible()
    }

    function handleDpadUp() {
        if (webDavPanel.active) { routeWebDav("up"); return }
        if (textViewerOpen) { textViewerOverlay.scrollBy(-110 * theme.uiScale); return }
        if (activeSection === "sidebar") {
            navigateSidebar(-1)
        } else if (activeSection === "filter") {
            // 已在筛选栏顶层
        } else {
            var columns = Math.max(1, columnCount)
            if (currentFiles.length === 0 || selectedFileIndex < columns) {
                syncFilterSelection()
                focusFilter()
            } else {
                navigateFiles(0, -1)
            }
        }
    }

    function handleDpadDown() {
        if (webDavPanel.active) { routeWebDav("down"); return }
        if (textViewerOpen) { textViewerOverlay.scrollBy(110 * theme.uiScale); return }
        if (activeSection === "sidebar") {
            navigateSidebar(1)
        } else if (activeSection === "filter") {
            if (currentFiles.length > 0) focusFiles()
        } else {
            navigateFiles(0, 1)
        }
    }

    function handleDpadLeft() {
        if (webDavPanel.active) { routeWebDav("left"); return }
        if (textViewerOpen) return
        if (activeSection === "filter") {
            if (selectedFilterIndex > 0) selectedFilterIndex--
            else focusSidebar()
        } else if (activeSection === "files") {
            navigateFiles(-1, 0)
        }
    }

    function handleDpadRight() {
        if (webDavPanel.active) { routeWebDav("right"); return }
        if (textViewerOpen) return
        if (activeSection === "sidebar") {
            if (currentFiles.length > 0) focusFiles()
            else { syncFilterSelection(); focusFilter() }
        } else if (activeSection === "filter") {
            if (selectedFilterIndex < filterOptions.length - 1) selectedFilterIndex++
        } else {
            navigateFiles(1, 0)
        }
    }

    function handleButtonA() {
        if (webDavPanel.active) { routeWebDav("confirm"); return }
        if (textViewerOpen) return
        if (activeSection === "sidebar") activateSidebarEntry(selectedSidebarIndex)
        else if (activeSection === "filter") applyFilterIndex(selectedFilterIndex)
        else openSelectedFile()
    }

    function cycleFilter(delta) {
        if (webDavPanel.active) return
        var index = 0
        for (var i = 0; i < filterOptions.length; ++i) {
            if (filterOptions[i].id === fileService.activeCategory) {
                index = i
                break
            }
        }
        index = (index + delta + filterOptions.length) % filterOptions.length
        selectedFilterIndex = index
        fileService.setCategoryFilter(filterOptions[index].id)
        selectedFileIndex = 0
        activeSection = currentFiles.length > 0 ? "files" : "filter"
        requestPageFocus(fileManagerPage)
        ensureFileVisible()
    }

    function requestEject(path) {
        if (!path) {
            toastRequested("当前存储设备不支持安全弹出")
            return
        }
        ejectPendingPath = path
        ejectConfirmIndex = 0
        forceActiveFocus()
    }

    function confirmEject() {
        var path = ejectPendingPath
        ejectPendingPath = ""
        if (mediaService && mediaService.isScanning)
            mediaService.cancelScan()
        if (path) fileService.ejectDevice(path)
    }

    function handleButtonX() {
        if (webDavPanel.active) return
        if (textViewerOpen) return
        var entry = sidebarEntries[selectedSidebarIndex]
        if (entry && entry.kind === "device") {
            if (entry.removable) requestEject(entry.path)
            else toastRequested("当前存储设备不支持安全弹出")
            return
        }
        if (currentDevice && currentDevice.isRemovable) {
            requestEject(currentDevice.rootPath)
            return
        }
        toastRequested("当前目录位于不可弹出的存储设备")
    }

    function handleBack() {
        // 弹出确认层优先于目录返回：否则 Esc 会上跳目录而确认框留在屏幕上。
        if (ejectPendingPath !== "") { ejectPendingPath = ""; return }
        if (webDavPanel.active) { webDavPanel.handleBack(); return }
        if (textViewerOpen) {
            closeTextViewer()
            return
        }
        if (fileService.currentPath === "/" || fileService.currentPath === fileService.homePath) {
            backRequested()
            return
        }
        fileService.navigateUp()
        selectedFileIndex = 0
    }

    function captureFocusContext() {
        return {
            section: activeSection,
            sidebarIndex: selectedSidebarIndex,
            fileIndex: selectedFileIndex,
            textViewerOpen: textViewerOpen
        }
    }

    function restoreFocusContext(ctx) {
        if (!ctx) { focusFirstItem(); return }
        if (ctx.textViewerOpen === true && textViewerOpen) {
            textViewerOverlay.forceActiveFocus()
            return
        }

        var sidebarCount = sidebarEntries.length
        if (typeof ctx.sidebarIndex === "number" && sidebarCount > 0)
            selectedSidebarIndex = Math.max(0, Math.min(sidebarCount - 1, ctx.sidebarIndex))

        var fileCount = currentFiles.length
        if (typeof ctx.fileIndex === "number" && fileCount > 0)
            selectedFileIndex = Math.max(0, Math.min(fileCount - 1, ctx.fileIndex))

        activeSection = (ctx.section === "sidebar" || fileCount === 0) ? "sidebar" : "files"
        if (activeSection === "sidebar") focusSidebar()
        else focusFiles()
    }

    function focusDefaultFocus() {
        focusFirstItem()
    }

    function focusFirstItem() {
        // 不重置 selectedFileIndex / activeSection：恢复失败时保留用户位置。
        syncSidebarSelection()
        if (currentFiles.length > 0 && activeSection === "files") {
            requestPageFocus(fileManagerPage)
            ensureFileVisible()
        } else {
            focusSidebar()
        }
    }

    // -------------------------------------------------------------------------
    // 主框架：严格复用 AppShellScaffold + SidebarNavItem + ActionPillButton
    //   + GridCard + AetherisEmptyState + AetherisModalFrame + PluginExtensionSlot
    // -------------------------------------------------------------------------
    AppShellScaffold {
        anchors.fill: parent
        theme: fileManagerPage.theme
        brandTitle: "文件"
        brandSubtitle: fileService && fileService.currentDevice
            ? String(fileService.currentDevice.name || "本地存储")
            : "本地存储"
        headerTitle: fileManagerPage.currentFolderName
        headerSubtitle: fileService ? String(fileService.currentPath || "/") : "/"

        headerActions: Row {
            spacing: theme.scale.w(8)

            PluginExtensionSlot {
                theme: fileManagerPage.theme
                systemService: fileManagerPage.systemService
                entrypointKind: "file_context_action"
                contextPayload: ({
                    path: fileService ? String(fileService.currentPath || "") : "",
                    selected: fileManagerPage.selectedFileItem ? String(fileManagerPage.selectedFileItem.filePath || "") : ""
                })
                displayMode: "pills"
                onToastRequested: function(msg) { fileManagerPage.toastRequested(msg) }
            }
        }

        sidebarContent: FocusScope {
            id: sidebarColumn
            anchors.fill: parent
            focus: fileManagerPage.activeSection === "sidebar"

            Flickable {
                id: sidebarFlickable
                anchors.fill: parent
                contentWidth: width
                contentHeight: sidebarContent.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                WheelHandler {
                    onWheel: function(event) {
                        var maxY = Math.max(0, sidebarFlickable.contentHeight - sidebarFlickable.height)
                        sidebarFlickable.contentY = Math.max(0, Math.min(maxY, sidebarFlickable.contentY - event.angleDelta.y * 0.5))
                    }
                }

                Column {
                    id: sidebarContent
                    width: parent.width
                    spacing: theme.scale.h(4)

                    Text {
                        text: "快速访问"
                        font.pixelSize: theme.pageMetaSize
                        font.weight: Font.Medium
                        font.family: theme.fontFamily
                        color: fileManagerPage.textMuted
                        leftPadding: theme.scale.w(12)
                        bottomPadding: theme.scale.h(2)
                    }

                    Repeater {
                        model: fileService.bookmarks
                        delegate: SidebarNavItem {
                            required property var modelData
                            required property int index
                            readonly property int entryIndex: index
                            theme: fileManagerPage.theme
                            title: modelData.name || "快捷入口"
                            glyph: modelData.glyph || "folder"
                            focused: fileManagerPage.activeSection === "sidebar"
                                && fileManagerPage.selectedSidebarIndex === entryIndex
                            selected: fileManagerPage.currentSidebarIndex === entryIndex
                            onActivated: {
                                fileManagerPage.selectedSidebarIndex = entryIndex
                                fileManagerPage.activateSidebarEntry(entryIndex)
                            }
                        }
                    }

                    Text {
                        text: "存储设备"
                        font.pixelSize: theme.pageMetaSize
                        font.weight: Font.Medium
                        font.family: theme.fontFamily
                        color: fileManagerPage.textMuted
                        leftPadding: theme.scale.w(12)
                        topPadding: theme.scale.h(12)
                        bottomPadding: theme.scale.h(2)
                    }

                    Repeater {
                        model: fileService.storageDevices
                        delegate: SidebarNavItem {
                            required property var modelData
                            required property int index
                            readonly property int entryIndex: fileManagerPage.bookmarkCount + index
                            theme: fileManagerPage.theme
                            title: modelData.name || modelData.rootPath || "存储设备"
                            glyph: modelData.isRemovable ? "drive" : "server"
                            trailingText: modelData.usagePercent !== undefined ? (modelData.usagePercent + "%") : ""
                            focused: fileManagerPage.activeSection === "sidebar"
                                && fileManagerPage.selectedSidebarIndex === entryIndex
                            selected: fileManagerPage.currentSidebarIndex === entryIndex
                            onActivated: {
                                fileManagerPage.selectedSidebarIndex = entryIndex
                                fileManagerPage.activateSidebarEntry(entryIndex)
                            }
                        }
                    }

                    Text {
                        visible: fileService.storageDevices.length === 0
                        width: parent.width
                        text: "未检测到可用存储设备"
                        wrapMode: Text.WordWrap
                        font.pixelSize: theme.pageMetaSize
                        font.family: theme.fontFamily
                        color: fileManagerPage.textMuted
                        leftPadding: theme.scale.w(12)
                        topPadding: theme.scale.h(4)
                    }

                    Text {
                        text: "网络位置"
                        font.pixelSize: theme.pageMetaSize
                        font.weight: Font.Medium
                        font.family: theme.fontFamily
                        color: fileManagerPage.textMuted
                        leftPadding: theme.scale.w(12)
                        topPadding: theme.scale.h(12)
                        bottomPadding: theme.scale.h(2)
                    }

                    SidebarNavItem {
                        theme: fileManagerPage.theme
                        title: "WebDAV 服务器"
                        glyph: "cloud"
                        trailingText: fileManagerPage.webDavEntryStatus()
                        focused: fileManagerPage.activeSection === "sidebar"
                            && fileManagerPage.selectedSidebarIndex === fileManagerPage.webDavEntryIndex
                        selected: fileManagerPage.webDavPanelActive
                        itemEnabled: fileManagerPage.webDavBackend !== null
                        onActivated: {
                            fileManagerPage.selectedSidebarIndex = fileManagerPage.webDavEntryIndex
                            fileManagerPage.activateSidebarEntry(fileManagerPage.webDavEntryIndex)
                        }
                    }

                    Item { width: 1; height: theme.scale.h(8) }

                    PluginExtensionSlot {
                        width: parent.width
                        theme: fileManagerPage.theme
                        systemService: fileManagerPage.systemService
                        entrypointKind: "storage_provider"
                        displayMode: "sidebar"
                        sectionTitle: "扩展存储"
                        onToastRequested: function(msg) { fileManagerPage.toastRequested(msg) }
                    }
                }
            }
        }

        // 主内容区：面包屑 + 筛选胶囊 + 文件网格 / 空状态
        FocusScope {
            id: contentArea
            anchors.fill: parent
            anchors.leftMargin: theme.pageContentPadH
            anchors.rightMargin: theme.pageContentPadH
            anchors.topMargin: theme.scale.h(14)
            anchors.bottomMargin: theme.scale.h(16)
            focus: fileManagerPage.activeSection === "files"

            // 面包屑路径条
            Flickable {
                id: breadcrumbFlickable
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: theme.scale.h(30)
                contentWidth: crumbsRow.implicitWidth
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Row {
                    id: crumbsRow
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: theme.scale.w(4)

                    Repeater {
                        model: fileManagerPage.breadcrumbSegments()
                        delegate: Row {
                            required property var modelData
                            spacing: theme.scale.w(4)
                            anchors.verticalCenter: parent.verticalCenter

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                font.pixelSize: theme.pageRowSubtitleSize
                                font.weight: modelData.last ? Font.Medium : Font.Normal
                                font.family: theme.fontFamily
                                color: modelData.last ? fileManagerPage.textPrimary : fileManagerPage.textMuted

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        fileService.browsePath(modelData.path)
                                        fileManagerPage.selectedFileIndex = 0
                                        fileManagerPage.activeSection = "files"
                                        requestPageFocus(fileManagerPage)
                                    }
                                }
                            }

                            LineGlyph {
                                visible: !modelData.last
                                width: theme.scale.w(12)
                                height: width
                                anchors.verticalCenter: parent.verticalCenter
                                kind: "chevron-right"
                                stroke: fileManagerPage.textMuted
                            }
                        }
                    }
                }
            }

            // 筛选胶囊栏（统一复用 ActionPillButton）
            Row {
                id: filterBar
                anchors.top: breadcrumbFlickable.bottom
                anchors.topMargin: theme.scale.h(10)
                anchors.left: parent.left
                anchors.right: parent.right
                height: theme.pageControlHeight
                spacing: theme.scale.w(8)

                Repeater {
                    model: fileManagerPage.filterOptions
                    delegate: ActionPillButton {
                        required property var modelData
                        required property int index
                        theme: fileManagerPage.theme
                        label: modelData.label
                        glyph: modelData.glyph
                        active: fileService.activeCategory === modelData.id
                        focused: fileManagerPage.activeSection === "filter"
                                 && fileManagerPage.selectedFilterIndex === index
                        minWidth: theme.scale.w(72)
                        padH: theme.scale.w(14)
                        onActivated: {
                            fileManagerPage.applyFilterIndex(index)
                        }
                    }
                }
            }

            // 文件网格 / 空状态
            Item {
                id: gridArea
                anchors.top: filterBar.bottom
                anchors.topMargin: theme.scale.h(16)
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom

                GridView {
                    id: fileGridView
                    anchors.fill: parent
                    visible: fileManagerPage.currentFiles.length > 0
                    cellWidth: Math.max(1, gridArea.width / Math.max(1, fileManagerPage.columnCount))
                    cellHeight: theme.scale.h(106)
                    model: fileManagerPage.currentFiles
                    currentIndex: fileManagerPage.selectedFileIndex
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    cacheBuffer: theme.scale.h(300)

                    onCurrentIndexChanged: {
                        if (currentIndex >= 0) positionViewAtIndex(currentIndex, GridView.Contain)
                    }

                    delegate: Item {
                        id: fileDelegate
                        width: fileGridView.cellWidth
                        height: fileGridView.cellHeight
                        required property var modelData
                        required property int index
                        readonly property bool isSelected: fileManagerPage.activeSection === "files"
                            && fileManagerPage.selectedFileIndex === index
                        readonly property string metaText: modelData.isDir
                            ? "文件夹"
                            : (fileManagerPage.categoryLabel(modelData.category) + " · " + (modelData.sizeString || ""))

                        GridCard {
                            anchors.fill: parent
                            anchors.margins: theme.scale.w(6)
                            theme: fileManagerPage.theme
                            focused: fileDelegate.isSelected
                            onActivated: {
                                fileManagerPage.selectedFileIndex = fileDelegate.index
                                fileManagerPage.activeSection = "files"
                                requestPageFocus(fileManagerPage)
                                fileManagerPage.openSelectedFile()
                            }

                            Row {
                                anchors.fill: parent
                                spacing: theme.scale.w(12)

                                Rectangle {
                                    width: theme.scale.w(44)
                                    height: width
                                    radius: theme.scale.w(10)
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: theme.paperSunken

                                    LineGlyph {
                                        width: theme.scale.w(20)
                                        height: width
                                        anchors.centerIn: parent
                                        kind: fileManagerPage.categoryGlyph(fileDelegate.modelData.category)
                                        stroke: fileManagerPage.categoryColor(fileDelegate.modelData.category)
                                    }
                                }

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - theme.scale.w(62)
                                    spacing: 2

                                    Text {
                                        width: parent.width
                                        text: fileDelegate.modelData.name || "未命名项目"
                                        elide: Text.ElideMiddle
                                        font.pixelSize: theme.pageRowTitleSize
                                        font.weight: fileDelegate.isSelected ? Font.Medium : Font.Normal
                                        font.family: theme.fontFamily
                                        color: fileManagerPage.textPrimary
                                    }

                                    Text {
                                        width: parent.width
                                        text: fileDelegate.metaText
                                        elide: Text.ElideRight
                                        font.pixelSize: theme.pageMetaSize
                                        font.family: theme.fontFamily
                                        color: fileManagerPage.textMuted
                                    }
                                }
                            }
                        }
                    }
                }

                AetherisEmptyState {
                    anchors.fill: parent
                    visible: fileManagerPage.currentFiles.length === 0
                    theme: fileManagerPage.theme
                    glyph: fileService.currentPathReadable ? "folder" : "alert"
                    title: fileManagerPage.emptyTitle
                    description: fileManagerPage.emptyHint
                    primaryActionLabel: fileService.activeCategory !== "all" ? "查看全部" : "返回上级"
                    onPrimaryActionTriggered: {
                        if (fileService.activeCategory !== "all") {
                            fileManagerPage.applyFilterIndex(0)
                        } else if (fileService.currentPath !== "/") {
                            fileService.navigateUp()
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 3. 输入分发
    // =========================================================================
    Keys.onPressed: function(event) {
        if (fileManagerPage.webDavPanel.active) {
            // 面板自己消费方向/确认/返回；未消费的键不能漏到后台文件列表。
            event.accepted = true
            return
        }
        if (fileManagerPage.ejectPendingPath !== "") {
            if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
                fileManagerPage.ejectConfirmIndex = 1 - fileManagerPage.ejectConfirmIndex
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
                       || event.key === Qt.Key_Space || event.key === Qt.Key_Select) {
                if (fileManagerPage.ejectConfirmIndex === 0) fileManagerPage.confirmEject()
                else fileManagerPage.ejectPendingPath = ""
            } else if (event.key === Qt.Key_Backspace || event.key === Qt.Key_Escape) {
                fileManagerPage.ejectPendingPath = ""
            }
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Backspace) {
            fileService.navigateUp()
            fileManagerPage.selectedFileIndex = 0
            event.accepted = true
        } else if (event.key === Qt.Key_Left) {
            fileManagerPage.handleDpadLeft()
            event.accepted = true
        } else if (event.key === Qt.Key_Right) {
            fileManagerPage.handleDpadRight()
            event.accepted = true
        } else if (event.key === Qt.Key_Up) {
            fileManagerPage.handleDpadUp()
            event.accepted = true
        } else if (event.key === Qt.Key_Down) {
            fileManagerPage.handleDpadDown()
            event.accepted = true
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space
                || event.key === Qt.Key_Select) {
            fileManagerPage.handleButtonA()
            event.accepted = true
        }
    }

    // =========================================================================
    // 4. 服务联动
    // =========================================================================
    Connections {
        target: fileService

        function onCurrentPathChanged() {
            fileManagerPage.selectedFileIndex = 0
            fileManagerPage.syncSidebarSelection()
            Qt.callLater(fileManagerPage.ensureFileVisible)
        }

        function onCurrentFileListChanged() {
            if (fileManagerPage.currentFiles.length === 0) {
                fileManagerPage.selectedFileIndex = 0
                // 空目录不再把焦点留在无可交互项的文件区
                if (fileManagerPage.activeSection === "files") {
                    fileManagerPage.activeSection = "sidebar"
                    if (fileManagerPage.activeFocus)
                        fileManagerPage.focusSidebar()
                }
            } else if (fileManagerPage.selectedFileIndex >= fileManagerPage.currentFiles.length) {
                fileManagerPage.selectedFileIndex = fileManagerPage.currentFiles.length - 1
            } else if (fileManagerPage.selectedFileIndex < 0) {
                fileManagerPage.selectedFileIndex = 0
            }
            Qt.callLater(fileManagerPage.ensureFileVisible)
        }

        function onStorageDevicesChanged() {
            fileManagerPage.syncSidebarSelection()
        }

        function onBookmarksChanged() {
            fileManagerPage.syncSidebarSelection()
        }
    }

    onVisibleChanged: {
        if (visible) {
            fileService.refresh()
            syncSidebarSelection()
        }
    }

    Component.onCompleted: {
        syncSidebarSelection()
        ensureFileVisible()
    }

    // 安全弹出二次确认（复用 AetherisModalFrame + ActionPillButton）
    AetherisModalFrame {
        anchors.fill: parent
        z: 500
        theme: fileManagerPage.theme
        open: fileManagerPage.ejectPendingPath !== ""
        title: "安全弹出存储设备？"
        subtitle: "请确保没有正在播放、复制或下载的文件。"
        dialogWidth: fileManagerPage.theme.scale.w(460)
        dialogHeight: fileManagerPage.theme.scale.h(210)
        onCloseRequested: fileManagerPage.ejectPendingPath = ""

        Row {
            anchors.centerIn: parent
            spacing: fileManagerPage.theme.scale.w(12)

            ActionPillButton {
                theme: fileManagerPage.theme
                variant: "danger"
                label: "确认弹出"
                minWidth: fileManagerPage.theme.scale.w(140)
                focused: fileManagerPage.ejectConfirmIndex === 0
                onActivated: fileManagerPage.confirmEject()
            }

            ActionPillButton {
                theme: fileManagerPage.theme
                label: "取消"
                minWidth: fileManagerPage.theme.scale.w(120)
                focused: fileManagerPage.ejectConfirmIndex === 1
                onActivated: fileManagerPage.ejectPendingPath = ""
            }
        }
    }

    // -------------------------------------------------------------------------
    // 内置文本预览（UTF-8，只读，限长）
    // -------------------------------------------------------------------------
    FocusScope {
        id: textViewerOverlay
        anchors.fill: parent
        z: 600
        visible: fileManagerPage.textViewerOpen
        enabled: visible
        focus: visible

        function scrollBy(delta) {
            if (!readerFlick.visible) return
            var maxY = Math.max(0, readerFlick.contentHeight - readerFlick.height)
            readerFlick.contentY = Math.max(0, Math.min(maxY, readerFlick.contentY + delta))
        }

        Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
                fileManagerPage.closeTextViewer()
                event.accepted = true
            } else if (event.key === Qt.Key_Up) {
                scrollBy(-Math.round(110 * fileManagerPage.theme.uiScale))
                event.accepted = true
            } else if (event.key === Qt.Key_Down) {
                scrollBy(Math.round(110 * fileManagerPage.theme.uiScale))
                event.accepted = true
            } else if (event.key === Qt.Key_PageUp) {
                scrollBy(-Math.round(readerFlick.height * 0.85))
                event.accepted = true
            } else if (event.key === Qt.Key_PageDown) {
                scrollBy(Math.round(readerFlick.height * 0.85))
                event.accepted = true
            }
        }

        Rectangle {
            anchors.fill: parent
            color: fileManagerPage.theme.scrim
            opacity: 0.72

            MouseArea {
                anchors.fill: parent
                onClicked: fileManagerPage.closeTextViewer()
            }
        }

        Rectangle {
            id: textViewerCard
            anchors.centerIn: parent
            width: Math.min(parent.width - 2 * fileManagerPage.theme.safeMarginH,
                            Math.round(1080 * fileManagerPage.theme.uiScale))
            height: Math.min(parent.height - 2 * fileManagerPage.theme.safeMarginV,
                             Math.round(700 * fileManagerPage.theme.uiScale))
            radius: Math.round(18 * fileManagerPage.theme.uiScale)
            color: fileManagerPage.theme.paperElevated
            border.width: 1
            border.color: fileManagerPage.theme.hairlineStrong

            MouseArea { anchors.fill: parent }

            Column {
                anchors.fill: parent
                anchors.margins: Math.round(26 * fileManagerPage.theme.uiScale)
                spacing: Math.round(14 * fileManagerPage.theme.uiScale)

                Row {
                    id: viewerHeader
                    width: parent.width
                    spacing: Math.round(14 * fileManagerPage.theme.uiScale)

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - closeButton.width - parent.spacing
                        spacing: 3

                        Text {
                            width: parent.width
                            text: fileManagerPage.textViewerTitle
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.pixelSize: Math.round(20 * fileManagerPage.theme.uiScale)
                            font.weight: Font.DemiBold
                            font.family: fileManagerPage.theme.fontFamily
                            color: fileManagerPage.theme.ink
                        }

                        Text {
                            width: parent.width
                            text: (fileManagerPage.textViewerSize === 0
                                   ? "空文件"
                                   : (fileManagerPage.textViewerMime
                                      + " · " + fileManagerPage.formatTextSize(fileManagerPage.textViewerSize)))
                                  + (fileManagerPage.textViewerTruncated
                                     ? " · 文件较大，仅显示前 256 KB" : "")
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.pixelSize: Math.round(12 * fileManagerPage.theme.uiScale)
                            font.family: fileManagerPage.theme.fontFamily
                            color: fileManagerPage.theme.textOnLightSecondary
                        }
                    }

                    Rectangle {
                        id: closeButton
                        width: Math.round(112 * fileManagerPage.theme.uiScale)
                        height: Math.round(36 * fileManagerPage.theme.uiScale)
                        radius: height / 2
                        color: fileManagerPage.theme.paperCard
                        border.width: 1
                        border.color: fileManagerPage.theme.hairlineStrong
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            anchors.centerIn: parent
                            text: "关闭 · Esc"
                            font.pixelSize: Math.round(12 * fileManagerPage.theme.uiScale)
                            font.family: fileManagerPage.theme.fontFamily
                            color: fileManagerPage.theme.inkSecondary
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: fileManagerPage.closeTextViewer()
                        }
                    }
                }

                Rectangle {
                    id: viewerSeparator
                    width: parent.width
                    height: 1
                    color: fileManagerPage.theme.hairline
                }

                Item {
                    width: parent.width
                    height: Math.max(0, parent.height - viewerHeader.height
                                     - viewerSeparator.height - viewerFooter.height
                                     - 3 * parent.spacing)

                    Flickable {
                        id: readerFlick
                        anchors.fill: parent
                        visible: fileManagerPage.textViewerError === ""
                                 && fileManagerPage.textViewerContent.length > 0
                        clip: true
                        contentWidth: width
                        contentHeight: readerText.implicitHeight
                        boundsBehavior: Flickable.StopAtBounds
                        flickableDirection: Flickable.VerticalFlick

                        Text {
                            id: readerText
                            width: readerFlick.width
                            text: fileManagerPage.textViewerContent
                            textFormat: Text.PlainText
                            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                            font.pixelSize: Math.round(15 * fileManagerPage.theme.uiScale)
                            font.family: fileManagerPage.theme.fontFamily
                            color: fileManagerPage.theme.ink
                            lineHeight: 1.55
                        }
                    }

                    // 空文件
                    Column {
                        anchors.centerIn: parent
                        width: Math.min(parent.width * 0.72, Math.round(520 * fileManagerPage.theme.uiScale))
                        spacing: Math.round(8 * fileManagerPage.theme.uiScale)
                        visible: fileManagerPage.textViewerError === ""
                                 && fileManagerPage.textViewerContent.length === 0

                        Text {
                            width: parent.width
                            text: "空文件"
                            horizontalAlignment: Text.AlignHCenter
                            font.pixelSize: Math.round(22 * fileManagerPage.theme.uiScale)
                            font.weight: Font.DemiBold
                            font.family: fileManagerPage.theme.fontFamily
                            color: fileManagerPage.theme.ink
                        }
                        Text {
                            width: parent.width
                            text: "该文件没有可显示的文本内容。"
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.WordWrap
                            font.pixelSize: Math.round(13 * fileManagerPage.theme.uiScale)
                            font.family: fileManagerPage.theme.fontFamily
                            color: fileManagerPage.theme.textOnLightSecondary
                        }
                    }

                    // 读取/解码错误
                    Column {
                        anchors.centerIn: parent
                        width: Math.min(parent.width * 0.76, Math.round(560 * fileManagerPage.theme.uiScale))
                        spacing: Math.round(8 * fileManagerPage.theme.uiScale)
                        visible: fileManagerPage.textViewerError !== ""

                        Text {
                            width: parent.width
                            text: "无法预览此文件"
                            horizontalAlignment: Text.AlignHCenter
                            font.pixelSize: Math.round(22 * fileManagerPage.theme.uiScale)
                            font.weight: Font.DemiBold
                            font.family: fileManagerPage.theme.fontFamily
                            color: fileManagerPage.theme.dangerSoft
                        }
                        Text {
                            width: parent.width
                            text: fileManagerPage.textViewerError
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.WordWrap
                            font.pixelSize: Math.round(13 * fileManagerPage.theme.uiScale)
                            font.family: fileManagerPage.theme.fontFamily
                            color: fileManagerPage.theme.textOnLightSecondary
                        }
                    }
                }

                Text {
                    id: viewerFooter
                    width: parent.width
                    text: "只读预览 · 不会执行文件内容"
                    horizontalAlignment: Text.AlignHCenter
                    font.pixelSize: Math.round(12 * fileManagerPage.theme.uiScale)
                    font.family: fileManagerPage.theme.fontFamily
                    color: fileManagerPage.theme.textOnLightSecondary
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 网络位置 / WebDAV 全屏面板（复用设置页同一个 NativeWebDav 服务）
    // -------------------------------------------------------------------------
    WebDavPanel {
        id: webDavPanel
        anchors.fill: parent
        theme: fileManagerPage.theme
        backend: fileManagerPage.webDavBackend
        inputService: fileManagerPage.inputService
        systemService: fileManagerPage.systemService
        profileHint: fileManagerPage.profileHint
        onClosed: fileManagerPage.restoreAfterWebDav()
    }

}
