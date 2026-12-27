import QtQuick
import "../theme"
import "../services"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 本地音乐播放器 (MusicPage)
// =============================================================================
// 设计规范：
// - 暖米白非拟物视觉体系 (theme.paper / ink / hairline / accentWarm)
// - 全局唯一字体 MiSans
// - 10 英尺大屏遥控器 / 手柄优先（方向键 / Enter / Esc / Tab）
// - 纯本地音乐播放：歌曲 / 专辑 / 艺术家 / 文件夹 / 收藏 / 最近播放 / 歌单
// - 无在线登录墙、无假数据、无死按钮
// =============================================================================

FocusScope {
    id: musicPage

    required property Theme theme
    property var focusManager: null
    required property MusicService musicService
    property ShellInterface shellInterface: null
    property var systemService: null
    property var inputService: null
    property var currentTime: new Date()

    signal backRequested()
    signal toastRequested(string msg)
    signal textInputModeChanged(bool active)

    function requestPageFocus(item) {
        if (!item) return false
        if (focusManager) return focusManager.requestPageFocus(item)
        item.forceActiveFocus()
        return true
    }

    // -------------------------------------------------------------------------
    // 主题令牌（零高饱和品牌色）
    // -------------------------------------------------------------------------
    readonly property color bgBase: theme.paper
    readonly property color bgElevated: theme.paperElevated
    readonly property color surface: theme.paperCard
    readonly property color surfaceHover: theme.paperHover
    readonly property color sunken: theme.paperSunken
    readonly property color lineSubtle: theme.hairline
    readonly property color lineStrong: theme.hairlineStrong
    readonly property color ink: theme.ink
    readonly property color inkSecondary: theme.inkSecondary
    readonly property color inkMuted: theme.inkMuted
    readonly property color accent: theme.accentWarm
    readonly property color accentSoft: theme.accentWarmSoft
    readonly property color danger: theme.dangerSoft
    readonly property color focusBorder: theme.focusInk
    readonly property color focusFill: theme.focusSurface
    readonly property string fontMain: theme.fontFamily

    // -------------------------------------------------------------------------
    // 分类视图
    // -------------------------------------------------------------------------
    readonly property var sidebarItems: [
        { id: "songs",     title: "歌曲",     glyph: "music" },
        { id: "albums",    title: "专辑",     glyph: "album" },
        { id: "artists",   title: "艺术家",   glyph: "user" },
        { id: "folders",   title: "文件夹",   glyph: "folder" },
        { id: "favorites", title: "收藏",     glyph: "heart" },
        { id: "recent",    title: "最近播放", glyph: "clock" },
        { id: "playlists", title: "歌单",     glyph: "queue" }
    ]

    property int selectedSidebarIndex: 0
    readonly property string baseMode: sidebarItems[selectedSidebarIndex] ? sidebarItems[selectedSidebarIndex].id : "songs"
    readonly property bool detailOpen: musicService.detailKind !== ""
    readonly property string currentMode: detailOpen ? "detail" : baseMode

    // 焦点区域: sidebar | topbar | content | player
    property string activeSection: "sidebar" // sidebar | topbar | empty | content | player
    property int selectedTopbarIndex: 0
    property int emptyFocusIndex: 0
    property int selectedItemIndex: 0
    property int selectedPlayerControl: 2
    property bool sliderScrubbing: false

    // 目录管理与纯遥控器文件夹浏览器状态
    property bool folderBrowserOpen: false
    property int folderBrowserIndex: 0
    property int dirsFocusIndex: 0
    readonly property bool hasDirectories: musicService.directories && musicService.directories.length > 0
    readonly property bool emptyHasActions: musicPage.currentItemCount === 0
        && (musicPage.baseMode === "songs" || musicPage.baseMode === "albums"
            || musicPage.baseMode === "artists" || musicPage.baseMode === "folders")
    readonly property var quickDirItems: {
        var list = [{ label: "~/Music（默认音乐目录）", path: "~/Music" }]
        var mounts = musicService.mountPoints || []
        for (var i = 0; i < mounts.length; ++i) {
            var m = mounts[i]
            if (!m || !m.path) continue
            list.push({
                label: (m.kind === "network" ? "NAS · " : "存储 · ") + (m.name || m.path),
                path: m.path
            })
        }
        return list
    }
    // 统一音量源：优先 Shell 全局 systemService，同步 VolumeOSD
    readonly property int effectiveVolume: systemService ? Math.round(systemService.volume) : musicService.volume
    readonly property bool effectiveMuted: systemService ? Boolean(systemService.isMuted) : musicService.muted

    function adjustVolume(delta) {
        if (systemService && systemService.adjustVolume) {
            systemService.adjustVolume(delta)
        } else {
            musicService.setVolume(musicService.volume + delta)
        }
    }

    function toggleVolumeMute() {
        if (systemService && systemService.toggleMute) {
            systemService.toggleMute()
        } else {
            musicService.toggleMute()
        }
    }

    // 覆层状态
    property bool searchOpen: false
    property bool queueOpen: false
    property bool lyricsOpen: false
    property bool dirsOpen: false
    property bool playlistModalOpen: false
    property bool warningsExpanded: false

    property string searchText: ""
    property int searchResultIndex: 0
    property int queueFocusIndex: 0
    property string newDirPath: ""
    property string newPlaylistName: ""
    property int playlistFocusIndex: 0
    property var pendingTrackForPlaylist: null

    readonly property bool overlayOpen: searchOpen || queueOpen || lyricsOpen || dirsOpen || playlistModalOpen
    readonly property bool textEntryActive: searchOpen || dirsOpen || playlistModalOpen
    onTextEntryActiveChanged: textInputModeChanged(textEntryActive)
    // 统一警告/损坏文件列表（供顶部警告条展开展示完整路径与错误原因）
    readonly property var allWarningEntries: {
        var out = []
        var dirs = musicService.warnings || []
        for (var i = 0; i < dirs.length; ++i) {
            out.push({
                kind: "目录警告",
                title: dirs[i].reason || "目录不可读取",
                path: dirs[i].path || ""
            })
        }
        var list = musicService.songs || []
        for (var j = 0; j < list.length; ++j) {
            if (list[j] && (list[j].status === "corrupt" || list[j].status === "unreadable")) {
                out.push({
                    kind: "异常音频",
                    title: list[j].error_message || "音频文件损坏或不可读取",
                    path: list[j].path || list[j].title || ""
                })
            }
        }
        return out
    }
    readonly property bool hasWarningBanner: allWarningEntries.length > 0

    // 四组搜索结果的扁平可导航列表（tracks / albums / artists / playlists）
    readonly property var searchFlatItems: {
        var rows = []
        var res = musicService.searchResults || {}
        var groups = [
            { key: "tracks",    label: "歌曲",   kind: "track" },
            { key: "albums",    label: "专辑",   kind: "albums" },
            { key: "artists",   label: "艺术家", kind: "artists" },
            { key: "playlists", label: "歌单",   kind: "playlists" }
        ]
        for (var g = 0; g < groups.length; ++g) {
            var arr = res[groups[g].key] || []
            if (arr.length === 0) continue
            for (var i = 0; i < arr.length; ++i) {
                var item = arr[i]
                rows.push({
                    isFirstInGroup: (i === 0),
                    groupLabel: groups[g].label + " (" + arr.length + ")",
                    itemKind: groups[g].kind,
                    raw: item,
                    title: item.title || "未命名",
                    subtitle: groups[g].kind === "track"
                        ? ((item.artist || "未知艺术家") + " · " + (item.album || "未知专辑"))
                        : (item.subtitle || ((item.track_count || 0) + " 首曲目"))
                })
            }
        }
        return rows
    }

    function activateSearchRow(rowIndex) {
        var rows = searchFlatItems
        if (rowIndex < 0 || rowIndex >= rows.length) return
        var row = rows[rowIndex]
        if (row.itemKind === "track") {
            musicService.playTrack(row.raw)
            closeSearch()
        } else {
            closeSearch()
            var targetIdx = row.itemKind === "albums" ? 1
                          : (row.itemKind === "artists" ? 2 : 6)
            switchCategory(targetIdx)
            musicService.openCollection(row.itemKind, row.raw)
            activeSection = "content"
            selectedItemIndex = 0
        }
    }

    readonly property int corruptTrackCount: {
        var count = 0
        var list = musicService.songs || []
        for (var i = 0; i < list.length; ++i) {
            if (list[i] && (list[i].status === "corrupt" || list[i].status === "unreadable"))
                count++
        }
        return count
    }

    onVisibleChanged: {
        if (!visible && overlayOpen) closeOverlays()
        if (visible && musicService) {
            musicService.refreshLibrary()
            Qt.callLater(function() {
                if (typeof musicPage !== "undefined" && musicPage
                        && typeof musicPage.requestPageFocus === "function")
                    musicPage.requestPageFocus(musicPage)
            })
        }
    }

    // 底部控制器提示栏
    readonly property var actionBarActions: {
        if (lyricsOpen) {
            return [
                { id: "confirm", label: "播放 / 暂停", gamepad: "A", remote: "OK", enabled: true },
                { id: "prevTab", label: "上一首", gamepad: "LB", remote: "", enabled: true },
                { id: "nextTab", label: "下一首", gamepad: "RB", remote: "", enabled: true },
                { id: "queue", label: "队列", gamepad: "Y", remote: "", enabled: true },
                { id: "back", label: "关闭歌词", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (queueOpen) {
            return [
                { id: "confirm", label: "播放此首", gamepad: "A", remote: "OK", enabled: true },
                { id: "menu", label: "移出队列", gamepad: "X", remote: "MENU", enabled: true },
                { id: "back", label: "关闭队列", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (dirsOpen) {
            return [
                { id: "confirm", label: "确认 / 添加", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "关闭目录", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (searchOpen) {
            return [
                { id: "confirm", label: "播放选中", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "关闭搜索", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (playlistModalOpen) {
            return [
                { id: "confirm", label: "确认", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "取消", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (activeSection === "content" && isTrackListMode) {
            return [
                { id: "move", label: "移动", gamepad: "LS", remote: "DPAD", enabled: true },
                { id: "confirm", label: "播放", gamepad: "A", remote: "OK", enabled: true },
                { id: "menu", label: "搜索", gamepad: "X", remote: "MENU", enabled: true },
                { id: "queue", label: "队列", gamepad: "Y", remote: "", enabled: true },
                { id: "playPause", label: "播放/暂停", gamepad: "", remote: "PLAYPAUSE", enabled: true },
                { id: "back", label: detailOpen ? "返回上级" : "返回", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        return [
            { id: "move", label: "移动", gamepad: "LS", remote: "DPAD", enabled: true },
            { id: "confirm", label: "选择", gamepad: "A", remote: "OK", enabled: true },
            { id: "menu", label: "搜索", gamepad: "X", remote: "MENU", enabled: true },
            { id: "queue", label: "队列", gamepad: "Y", remote: "", enabled: true },
            { id: "prevTab", label: "上一分类", gamepad: "LB", remote: "", enabled: true },
            { id: "nextTab", label: "下一分类", gamepad: "RB", remote: "", enabled: true },
            { id: "back", label: detailOpen ? "返回上级" : "返回", gamepad: "B", remote: "BACK", enabled: true }
        ]
    }

    // -------------------------------------------------------------------------
    // 列表模型
    // -------------------------------------------------------------------------
    readonly property bool isTrackListMode: currentMode === "songs"
        || currentMode === "favorites"
        || currentMode === "recent"
        || currentMode === "detail"

    readonly property var currentTracks: {
        if (currentMode === "detail") return musicService.detailTracks || []
        if (currentMode === "favorites") return musicService.favorites || []
        if (currentMode === "recent") return musicService.recentTracks || []
        return musicService.songs || []
    }

    readonly property var currentCards: {
        if (currentMode === "albums") return musicService.albums || []
        if (currentMode === "artists") return musicService.artists || []
        if (currentMode === "folders") return musicService.folders || []
        if (currentMode === "playlists") return musicService.playlists || []
        return []
    }

    readonly property int currentItemCount: isTrackListMode ? currentTracks.length : currentCards.length

    readonly property string modeTitle: {
        if (detailOpen) return musicService.detailTitle || "列表"
        return sidebarItems[selectedSidebarIndex] ? sidebarItems[selectedSidebarIndex].title : "本地音乐"
    }

    readonly property string modeSubtitle: {
        if (detailOpen) {
            var parts = []
            if (musicService.detailSubtitle) parts.push(musicService.detailSubtitle)
            parts.push(currentTracks.length + " 首曲目")
            return parts.join("  ·  ")
        }
        if (baseMode === "songs") return musicService.songs.length + " 首本地曲目"
        if (baseMode === "albums") return musicService.albums.length + " 张专辑"
        if (baseMode === "artists") return musicService.artists.length + " 位艺术家"
        if (baseMode === "folders") return musicService.folders.length + " 个文件夹"
        if (baseMode === "favorites") return musicService.favorites.length + " 首收藏"
        if (baseMode === "recent") return musicService.recentTracks.length + " 条最近播放"
        if (baseMode === "playlists") return musicService.playlists.length + " 个歌单"
        return ""
    }

    onCurrentItemCountChanged: {
        if (currentItemCount <= 0) {
            selectedItemIndex = 0
            if (activeSection === "content") activeSection = "sidebar"
        } else if (selectedItemIndex >= currentItemCount) {
            selectedItemIndex = currentItemCount - 1
        }
    }

    // -------------------------------------------------------------------------
    // 覆层控制
    // -------------------------------------------------------------------------
    function closeOverlays() {
        searchOpen = false
        queueOpen = false
        lyricsOpen = false
        dirsOpen = false
        playlistModalOpen = false
        pendingTrackForPlaylist = null
        requestPageFocus(musicPage)
    }

    function openSearch() {
        closeOverlays()
        searchOpen = true
        searchResultIndex = 0
        searchText = musicService.searchQuery || ""
        Qt.callLater(function() { searchInput.forceActiveFocus() })
    }

    function closeSearch() {
        searchOpen = false
        requestPageFocus(musicPage)
    }

    function openQueue() {
        closeOverlays()
        queueOpen = true
        queueFocusIndex = Math.max(0, musicService.queueIndex)
    }

    function openLyrics() {
        closeOverlays()
        lyricsOpen = true
        if (musicService.currentTrack && !musicService.currentLyrics)
            musicService.loadLyricsForTrack(musicService.currentTrack)
    }

    function openDirs() {
        closeOverlays()
        dirsOpen = true
        folderBrowserOpen = false
        dirsFocusIndex = 0
        musicService.refreshMounts()
    }

    function openFolderBrowser(startPath) {
        folderBrowserOpen = true
        folderBrowserIndex = 0
        musicService.listDirectory(startPath || "")
    }

    function closeFolderBrowser() {
        folderBrowserOpen = false
        requestPageFocus(musicPage)
    }

    function dirManagerTotalItems() {
        // 0..quickDirItems.length-1: quick chips
        // quickCount: 浏览文件夹
        // quickCount+1: 添加并扫描
        // quickCount+2..end: 已添加目录移除项
        return quickDirItems.length + 2 + (musicService.directories ? musicService.directories.length : 0)
    }

    function folderBrowserEntries() {
        var rows = []
        var listing = musicService.dirListing || {}
        // 0: 确认选择当前目录并扫描
        rows.push({ kind: "select_current", label: "选择当前目录并扫描", path: listing.current || "" })
        // 1 (可选): 返回上级
        if (listing.parent) {
            rows.push({ kind: "parent", label: ".. 返回上级目录", path: listing.parent })
        }
        var subs = listing.entries || []
        for (var i = 0; i < subs.length; ++i) {
            rows.push({
                kind: "subdir",
                label: subs[i].name,
                path: subs[i].path,
                readable: subs[i].readable !== false
            })
        }
        return rows
    }

    function openPlaylistModal(track) {
        closeOverlays()
        pendingTrackForPlaylist = track || null
        newPlaylistName = ""
        playlistFocusIndex = 0
        playlistModalOpen = true
    }

    // -------------------------------------------------------------------------
    // 对外标准导航接口（供 Main.qml 手柄/遥控器分发与测试使用）
    // -------------------------------------------------------------------------
    function focusFirstItem() {
        if (currentItemCount > 0) {
            activeSection = "content"
            selectedItemIndex = 0
        } else {
            activeSection = "sidebar"
            selectedSidebarIndex = 0
        }
        requestPageFocus(musicPage)
    }

    function previousCategory() {
        if (lyricsOpen) {
            musicService.previous()
            return
        }
        switchCategory((selectedSidebarIndex + sidebarItems.length - 1) % sidebarItems.length)
    }

    function nextCategory() {
        if (lyricsOpen) {
            musicService.next(false)
            return
        }
        switchCategory((selectedSidebarIndex + 1) % sidebarItems.length)
    }

    function handleButtonX() {
        if (queueOpen && queueFocusIndex >= 0 && queueFocusIndex < musicService.queue.length) {
            musicService.removeFromQueue(queueFocusIndex)
            queueFocusIndex = Math.min(queueFocusIndex, Math.max(0, musicService.queue.length - 1))
            return true
        }
        openSearch()
        return true
    }

    function handleButtonY() {
        if (queueOpen) closeOverlays()
        else openQueue()
        return true
    }

    function handleButtonB() {
        return handleBack()
    }

    function handleDpadLeft() {
        moveDirection(-1, 0)
    }

    function handleDpadRight() {
        moveDirection(1, 0)
    }

    function handleDpadUp() {
        moveDirection(0, -1)
    }

    function handleDpadDown() {
        moveDirection(0, 1)
    }

    function handleButtonA() {
        if (lyricsOpen) {
            musicService.togglePlayPause()
        } else if (queueOpen) {
            if (queueFocusIndex >= 0 && queueFocusIndex < musicService.queue.length)
                musicService.playQueueIndex(queueFocusIndex)
        } else if (searchOpen) {
            activateSearchRow(searchResultIndex)
        } else if (dirsOpen) {
            if (folderBrowserOpen) {
                var rows = folderBrowserEntries()
                if (folderBrowserIndex >= 0 && folderBrowserIndex < rows.length) {
                    var row = rows[folderBrowserIndex]
                    if (row.kind === "select_current" && row.path) {
                        musicService.addDirectory(row.path)
                        closeFolderBrowser()
                    } else if (row.kind === "parent" && row.path) {
                        folderBrowserIndex = 0
                        musicService.listDirectory(row.path)
                    } else if (row.kind === "subdir") {
                        if (row.readable === false) {
                            musicService.notify("该目录不可读取，请检查权限")
                        } else {
                            folderBrowserIndex = 0
                            musicService.listDirectory(row.path)
                        }
                    }
                }
                return true
            }
            var qLen = quickDirItems.length
            if (dirsFocusIndex >= 0 && dirsFocusIndex < qLen) {
                musicService.addDirectory(quickDirItems[dirsFocusIndex].path)
            } else if (dirsFocusIndex === qLen) {
                openFolderBrowser("")
            } else if (dirsFocusIndex === qLen + 1) {
                if (newDirPath.trim().length > 0) {
                    musicService.addDirectory(newDirPath)
                    newDirPath = ""
                } else {
                    dirPathInput.forceActiveFocus()
                }
            } else {
                var remIdx = dirsFocusIndex - (qLen + 2)
                if (remIdx >= 0 && remIdx < musicService.directories.length) {
                    musicService.removeDirectory(musicService.directories[remIdx])
                    dirsFocusIndex = Math.max(0, Math.min(dirsFocusIndex, dirManagerTotalItems() - 1))
                }
            }
        } else if (playlistModalOpen) {
            if (playlistFocusIndex === 0) {
                if (newPlaylistName.trim().length > 0) {
                    musicService.createPlaylist(newPlaylistName)
                    newPlaylistName = ""
                } else {
                    playlistNameInput.forceActiveFocus()
                }
            } else {
                var pIdx = playlistFocusIndex - 1
                if (pIdx >= 0 && pIdx < musicService.playlists.length && pendingTrackForPlaylist) {
                    musicService.addTrackToPlaylist(musicService.playlists[pIdx].id, pendingTrackForPlaylist)
                    closeOverlays()
                }
            }
        } else if (activeSection === "sidebar") {
            if (currentItemCount > 0) activeSection = "content"
            else if (emptyHasActions) { activeSection = "empty"; emptyFocusIndex = 0 }
            else activeSection = "topbar"
        } else if (activeSection === "empty") {
            if (emptyFocusIndex === 0) openDirs()
            else if (hasDirectories) musicService.rescanLibrary()
        } else if (activeSection === "warning") {
            warningsExpanded = !warningsExpanded
        } else if (activeSection === "topbar") {
            activateTopbarControl()
        } else if (activeSection === "content") {
            activateCurrentContentItem()
        } else if (activeSection === "player") {
            activatePlayerControl()
        }
        return true
    }

    function switchCategory(index) {
        var next = Math.max(0, Math.min(sidebarItems.length - 1, index))
        musicService.closeDetail()
        selectedSidebarIndex = next
        selectedItemIndex = 0
    }

    function activateCurrentContentItem() {
        if (isTrackListMode) {
            if (selectedItemIndex >= 0 && selectedItemIndex < currentTracks.length) {
                musicService.playCollection(currentTracks, selectedItemIndex)
            }
            return
        }
        if (selectedItemIndex >= 0 && selectedItemIndex < currentCards.length) {
            var card = currentCards[selectedItemIndex]
            var kind = baseMode === "albums" ? "albums"
                     : (baseMode === "artists" ? "artists"
                     : (baseMode === "folders" ? "folders" : "playlists"))
            musicService.openCollection(kind, card)
            selectedItemIndex = 0
        }
    }

    function focusDefaultFocus() {
        requestPageFocus(musicPage)
    }

    function captureFocusContext() {
        return {
            section: activeSection,
            sidebarIndex: selectedSidebarIndex,
            itemIndex: selectedItemIndex,
            topbarIndex: selectedTopbarIndex,
            playerControl: selectedPlayerControl
        }
    }

    function restoreFocusContext(ctx) {
        if (ctx && typeof ctx === "object") {
            if (typeof ctx.sidebarIndex === "number")
                selectedSidebarIndex = Math.max(0, Math.min(sidebarItems.length - 1, ctx.sidebarIndex))
            if (typeof ctx.itemIndex === "number")
                selectedItemIndex = Math.max(0, ctx.itemIndex)
            if (typeof ctx.topbarIndex === "number")
                selectedTopbarIndex = Math.max(0, ctx.topbarIndex)
            if (typeof ctx.playerControl === "number")
                selectedPlayerControl = Math.max(0, ctx.playerControl)
            if (typeof ctx.section === "string" && ctx.section.length > 0)
                activeSection = ctx.section
        }
        requestPageFocus(musicPage)
    }

    function handleBack() {
        if (sliderScrubbing) {
            sliderScrubbing = false
            return true
        }
        if (dirsOpen && folderBrowserOpen) {
            closeFolderBrowser()
            return true
        }
        if (overlayOpen) {
            closeOverlays()
            return true
        }
        if (detailOpen) {
            musicService.closeDetail()
            activeSection = "content"
            selectedItemIndex = 0
            return true
        }
        backRequested()
        return true
    }

    function handleActionButton(actionId) {
        if (actionId === "back") return handleBack()
        if (actionId === "menu") {
            if (queueOpen && queueFocusIndex >= 0 && queueFocusIndex < musicService.queue.length) {
                musicService.removeFromQueue(queueFocusIndex)
                queueFocusIndex = Math.min(queueFocusIndex, Math.max(0, musicService.queue.length - 1))
                return true
            }
            openSearch()
            return true
        }
        if (actionId === "queue") {
            if (queueOpen) closeOverlays()
            else openQueue()
            return true
        }
        if (actionId === "prevTab") {
            switchCategory((selectedSidebarIndex + sidebarItems.length - 1) % sidebarItems.length)
            return true
        }
        if (actionId === "nextTab") {
            switchCategory((selectedSidebarIndex + 1) % sidebarItems.length)
            return true
        }
        return false
    }

    // 底部播放器控件列表：0=收藏 1=上一首 2=播放/暂停 3=下一首 4=随机 5=循环 6=进度条 7=歌词 8=队列
    readonly property int playerControlCount: 9
    function activatePlayerControl() {
        if (selectedPlayerControl === 0) musicService.toggleFavorite(musicService.currentTrack)
        else if (selectedPlayerControl === 1) musicService.previous()
        else if (selectedPlayerControl === 2) musicService.togglePlayPause()
        else if (selectedPlayerControl === 3) musicService.next(false)
        else if (selectedPlayerControl === 4) musicService.toggleShuffle()
        else if (selectedPlayerControl === 5) musicService.cycleRepeat()
        else if (selectedPlayerControl === 6) sliderScrubbing = !sliderScrubbing
        else if (selectedPlayerControl === 7) openLyrics()
        else if (selectedPlayerControl === 8) openQueue()
    }

    // 顶栏按钮：0=搜索 1=目录管理 2=重新扫描（无目录时禁用）
    readonly property int topbarControlCount: hasDirectories ? 3 : 2
    function activateTopbarControl() {
        if (selectedTopbarIndex === 0) openSearch()
        else if (selectedTopbarIndex === 1) openDirs()
        else if (selectedTopbarIndex === 2 && hasDirectories) musicService.rescanLibrary()
    }

    function cycleZone() {
        if (activeSection === "sidebar") {
            if (currentItemCount > 0) activeSection = "content"
            else if (emptyHasActions) { activeSection = "empty"; emptyFocusIndex = 0 }
            else activeSection = "topbar"
        } else if (activeSection === "empty") activeSection = "player"
        else if (activeSection === "content") activeSection = "player"
        else if (activeSection === "player") activeSection = "topbar"
        else activeSection = "sidebar"
    }

    function gridColumns() {
        if (isTrackListMode) return 1
        var w = Math.max(400, contentArea.width - theme.scale.w(64))
        return Math.max(2, Math.floor(w / theme.scale.w(240)))
    }

    function moveDirection(dx, dy) {
        if (queueOpen) {
            if (dy !== 0 && musicService.queue.length > 0) {
                queueFocusIndex = Math.max(0, Math.min(musicService.queue.length - 1, queueFocusIndex + dy))
            }
            return
        }
        if (lyricsOpen) {
            if (dx !== 0) musicService.seekBy(dx * 5)
            if (dy !== 0) adjustVolume(-dy * 5)
            return
        }
        if (dirsOpen) {
            if (folderBrowserOpen) {
                var fbRows = folderBrowserEntries()
                if (dy !== 0 && fbRows.length > 0) {
                    folderBrowserIndex = Math.max(0, Math.min(fbRows.length - 1, folderBrowserIndex + dy))
                } else if (dx < 0) {
                    var parentPath = (musicService.dirListing && musicService.dirListing.parent) ? musicService.dirListing.parent : ""
                    if (parentPath) {
                        folderBrowserIndex = 0
                        musicService.listDirectory(parentPath)
                    } else {
                        closeFolderBrowser()
                    }
                }
                return
            }
            var dirTotal = dirManagerTotalItems()
            if (dy !== 0 && dirTotal > 0) {
                dirsFocusIndex = Math.max(0, Math.min(dirTotal - 1, dirsFocusIndex + dy))
            } else if (dx !== 0 && dirsFocusIndex < quickDirItems.length) {
                dirsFocusIndex = Math.max(0, Math.min(quickDirItems.length - 1, dirsFocusIndex + dx))
            }
            return
        }
        if (searchOpen) {
            var total = searchFlatItems.length
            if (dy !== 0 && total > 0) searchResultIndex = Math.max(0, Math.min(total - 1, searchResultIndex + dy))
            return
        }
        if (playlistModalOpen) {
            var plTotal = musicService.playlists.length + 1
            if (dy !== 0) playlistFocusIndex = Math.max(0, Math.min(plTotal - 1, playlistFocusIndex + dy))
            return
        }

        if (activeSection === "player" && sliderScrubbing) {
            if (dx !== 0) musicService.seekBy(dx * 5)
            return
        }

        if (activeSection === "sidebar") {
            if (dy !== 0) {
                var nextIdx = selectedSidebarIndex + dy
                if (nextIdx >= 0 && nextIdx < sidebarItems.length) {
                    switchCategory(nextIdx)
                } else if (dy > 0) {
                    activeSection = "player"
                    selectedPlayerControl = 2
                }
            } else if (dx > 0) {
                if (currentItemCount > 0) activeSection = "content"
                else if (emptyHasActions) { activeSection = "empty"; emptyFocusIndex = 0 }
                else activeSection = "topbar"
            }
            return
        }

        if (activeSection === "empty") {
            if (dx < 0) {
                if (emptyFocusIndex > 0) emptyFocusIndex = 0
                else activeSection = "sidebar"
            } else if (dx > 0 && hasDirectories) {
                emptyFocusIndex = 1
            } else if (dy < 0) {
                activeSection = "topbar"
            } else if (dy > 0) {
                activeSection = "player"
            }
            return
        }

        if (activeSection === "warning") {
            if (dx < 0) activeSection = "sidebar"
            else if (dy < 0) activeSection = "topbar"
            else if (dy > 0) activeSection = currentItemCount > 0 ? "content" : (emptyHasActions ? "empty" : "player")
            return
        }

        if (activeSection === "topbar") {
            if (dx !== 0) {
                var nt = selectedTopbarIndex + dx
                if (nt < 0) activeSection = "sidebar"
                else selectedTopbarIndex = Math.min(topbarControlCount - 1, nt)
            } else if (dy > 0) {
                if (hasWarningBanner) activeSection = "warning"
                else if (currentItemCount > 0) activeSection = "content"
                else if (emptyHasActions) { activeSection = "empty"; emptyFocusIndex = 0 }
                else activeSection = "player"
            }
            return
        }

        if (activeSection === "content") {
            var cols = gridColumns()
            if (isTrackListMode) {
                if (dx < 0) activeSection = "sidebar"
                else if (dy < 0) {
                    if (selectedItemIndex > 0) selectedItemIndex -= 1
                    else activeSection = hasWarningBanner ? "warning" : "topbar"
                } else if (dy > 0) {
                    if (selectedItemIndex + 1 < currentItemCount) selectedItemIndex += 1
                    else activeSection = "player"
                }
            } else {
                if (dx < 0) {
                    if (selectedItemIndex % cols === 0) activeSection = "sidebar"
                    else selectedItemIndex -= 1
                } else if (dx > 0) {
                    if (selectedItemIndex + 1 < currentItemCount) selectedItemIndex += 1
                } else if (dy < 0) {
                    if (selectedItemIndex - cols >= 0) selectedItemIndex -= cols
                    else activeSection = hasWarningBanner ? "warning" : "topbar"
                } else if (dy > 0) {
                    if (selectedItemIndex + cols < currentItemCount) selectedItemIndex += cols
                    else activeSection = "player"
                }
            }
            ensureContentVisible()
            return
        }

        if (activeSection === "player") {
            if (dy < 0) {
                activeSection = currentItemCount > 0 ? "content" : "sidebar"
            } else if (dx !== 0) {
                selectedPlayerControl = Math.max(0, Math.min(playerControlCount - 1, selectedPlayerControl + dx))
            }
        }
    }

    function ensureContentVisible() {
        if (isTrackListMode && trackListView && selectedItemIndex >= 0) {
            trackListView.positionViewAtIndex(selectedItemIndex, ListView.Contain)
        } else if (!isTrackListMode && cardGridView && selectedItemIndex >= 0) {
            cardGridView.positionViewAtIndex(selectedItemIndex, GridView.Contain)
        }
    }

    // -------------------------------------------------------------------------
    // 键盘 / 遥控器 / 手柄按键处理
    // -------------------------------------------------------------------------
    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
            event.accepted = true
            handleBack()
            return
        }
        if (event.key === Qt.Key_Tab && !textEntryActive) {
            event.accepted = true
            cycleZone()
            return
        }
        if (event.key === Qt.Key_Left) {
            event.accepted = true
            moveDirection(-1, 0)
        } else if (event.key === Qt.Key_Right) {
            event.accepted = true
            moveDirection(1, 0)
        } else if (event.key === Qt.Key_Up) {
            event.accepted = true
            moveDirection(0, -1)
        } else if (event.key === Qt.Key_Down) {
            event.accepted = true
            moveDirection(0, 1)
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Select) {
            event.accepted = true
            handleButtonA()
        } else if (event.key === Qt.Key_Space && !textEntryActive) {
            event.accepted = true
            musicService.togglePlayPause()
        } else if ((event.key === Qt.Key_PageUp || event.key === Qt.Key_BracketLeft) && !textEntryActive) {
            event.accepted = true
            musicService.previous()
        } else if ((event.key === Qt.Key_PageDown || event.key === Qt.Key_BracketRight) && !textEntryActive) {
            event.accepted = true
            musicService.next(false)
        } else if (event.key === Qt.Key_F && !textEntryActive && isTrackListMode && activeSection === "content") {
            event.accepted = true
            if (selectedItemIndex >= 0 && selectedItemIndex < currentTracks.length)
                musicService.toggleFavorite(currentTracks[selectedItemIndex])
        } else if (event.key === Qt.Key_P && !textEntryActive && isTrackListMode && activeSection === "content") {
            event.accepted = true
            if (selectedItemIndex >= 0 && selectedItemIndex < currentTracks.length)
                openPlaylistModal(currentTracks[selectedItemIndex])
        }
    }

    // -------------------------------------------------------------------------
    // 背景
    // -------------------------------------------------------------------------
    Rectangle {
        anchors.fill: parent
        color: musicPage.bgBase
    }

    // -------------------------------------------------------------------------
    // 左侧导航栏
    // -------------------------------------------------------------------------
    Rectangle {
        id: sidebar
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: playerBar.top
        width: theme.scale.w(248)
        color: musicPage.bgElevated

        Rectangle {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 1
            color: musicPage.lineSubtle
        }

        Column {
            anchors.fill: parent
            anchors.margins: theme.scale.w(22)
            spacing: theme.scale.h(6)

            // 品牌标题（打开后名称旁不放图标）
            Item {
                width: parent.width
                height: theme.scale.h(56)
                Column {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2
                    Text {
                        text: "音乐"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(20)
                        font.weight: Font.DemiBold
                        color: musicPage.ink
                    }
                    Text {
                        text: musicService.backendReady ? "离线索引已就绪" : "服务连接中"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(12)
                        color: musicPage.inkMuted
                    }
                }
            }

            Rectangle {
                width: parent.width
                height: 1
                color: musicPage.lineSubtle
            }

            Item { width: 1; height: theme.scale.h(6) }

            Repeater {
                model: musicPage.sidebarItems
                Rectangle {
                    width: parent.width
                    height: theme.scale.h(46)
                    radius: theme.scale.w(10)
                    readonly property bool selected: musicPage.selectedSidebarIndex === index
                    readonly property bool focused: musicPage.activeSection === "sidebar" && selected
                    color: focused ? musicPage.focusFill : (selected ? musicPage.sunken : "transparent")
                    border.width: focused ? theme.shellFocusBorderWidth : 0
                    border.color: focused ? musicPage.focusBorder : "transparent"

                    Row {
                        anchors.left: parent.left
                        anchors.leftMargin: theme.scale.w(14)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: theme.scale.w(12)

                        LineGlyph {
                            width: theme.scale.w(18)
                            height: theme.scale.w(18)
                            anchors.verticalCenter: parent.verticalCenter
                            kind: modelData.glyph
                            stroke: selected ? musicPage.ink : musicPage.inkSecondary
                        }
                        Text {
                            text: modelData.title
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(16)
                            font.weight: selected ? Font.Medium : Font.Normal
                            color: selected ? musicPage.ink : musicPage.inkSecondary
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            musicPage.switchCategory(index)
                            musicPage.activeSection = "sidebar"
                        }
                    }
                }
            }

            Item {
                width: parent.width
                height: Math.max(theme.scale.h(16), sidebar.height - theme.scale.h(540))
            }
        }
    }

    // -------------------------------------------------------------------------
    // 主内容区
    // -------------------------------------------------------------------------
    Item {
        id: contentArea
        anchors.left: sidebar.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: playerBar.top

        // 顶栏
        Item {
            id: topHeader
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: theme.scale.w(36)
            anchors.rightMargin: theme.scale.w(36)
            height: theme.scale.h(92)

            Column {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.h(3)
                Text {
                    text: musicPage.modeTitle
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(30)
                    font.weight: Font.DemiBold
                    color: musicPage.ink
                }
                Text {
                    text: musicPage.modeSubtitle
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(14)
                    color: musicPage.inkMuted
                }
            }

            Row {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.w(10)

                Repeater {
                    model: [
                        { label: "搜索" },
                        { label: "目录管理" },
                        { label: musicService.scanning ? "扫描中…" : "重新扫描" }
                    ]
                    Rectangle {
                        width: theme.scale.w(index === 1 ? 112 : 96)
                        height: theme.scale.h(40)
                        radius: theme.scale.w(20)
                        readonly property bool isDisabled: index === 2 && !musicPage.hasDirectories
                        readonly property bool focused: !isDisabled && musicPage.activeSection === "topbar" && musicPage.selectedTopbarIndex === index
                        opacity: isDisabled ? 0.42 : 1.0
                        color: focused ? musicPage.focusFill : musicPage.surface
                        border.width: focused ? theme.shellFocusBorderWidth : 1
                        border.color: focused ? musicPage.focusBorder : musicPage.lineSubtle

                        Text {
                            anchors.centerIn: parent
                            text: modelData.label
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(14)
                            font.weight: focused ? Font.Medium : Font.Normal
                            color: focused ? musicPage.ink : musicPage.inkSecondary
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                musicPage.activeSection = "topbar"
                                musicPage.selectedTopbarIndex = index
                                musicPage.activateTopbarControl()
                            }
                        }
                    }
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: musicPage.lineSubtle
            }
        }

        // 目录/损坏文件异常提示条（支持遥控器聚焦并按确认展开完整路径与原因）
        Rectangle {
            id: warningBanner
            visible: musicPage.hasWarningBanner
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: topHeader.bottom
            anchors.leftMargin: theme.scale.w(36)
            anchors.rightMargin: theme.scale.w(36)
            anchors.topMargin: theme.scale.h(12)
            height: !visible ? 0
                : (musicPage.warningsExpanded
                    ? Math.min(theme.scale.h(220), theme.scale.h(52) + musicPage.allWarningEntries.length * theme.scale.h(52))
                    : theme.scale.h(44))
            Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            radius: theme.scale.w(10)
            clip: true
            readonly property bool focused: musicPage.activeSection === "warning"
            color: focused ? musicPage.focusFill : musicPage.sunken
            border.width: focused ? theme.shellFocusBorderWidth : 1
            border.color: focused ? musicPage.focusBorder : musicPage.danger

            Item {
                id: warningHeader
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: theme.scale.h(44)
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: theme.scale.w(16)
                    anchors.right: warningToggleLabel.left
                    anchors.rightMargin: theme.scale.w(12)
                    anchors.verticalCenter: parent.verticalCenter
                    text: {
                        if (musicPage.corruptTrackCount > 0 && musicService.warnings && musicService.warnings.length > 0)
                            return "发现 " + musicPage.allWarningEntries.length + " 条异常（目录警告与损坏音频），播放队列将自动跳过"
                        if (musicPage.corruptTrackCount > 0)
                            return "检测到 " + musicPage.corruptTrackCount + " 个损坏或不可读音频文件，播放队列将自动跳过"
                        if (musicService.warnings && musicService.warnings.length > 0)
                            return "索引提示：" + musicService.warnings[0].reason
                        return ""
                    }
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(13)
                    color: musicPage.danger
                    elide: Text.ElideMiddle
                }
                Text {
                    id: warningToggleLabel
                    anchors.right: parent.right
                    anchors.rightMargin: theme.scale.w(16)
                    anchors.verticalCenter: parent.verticalCenter
                    text: musicPage.warningsExpanded ? "收起详情" : "查看详情"
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(12)
                    font.weight: Font.Medium
                    color: musicPage.inkSecondary
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: {
                        musicPage.activeSection = "warning"
                        musicPage.warningsExpanded = !musicPage.warningsExpanded
                    }
                }
            }

            ListView {
                visible: musicPage.warningsExpanded
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: warningHeader.bottom
                anchors.bottom: parent.bottom
                anchors.leftMargin: theme.scale.w(16)
                anchors.rightMargin: theme.scale.w(16)
                anchors.bottomMargin: theme.scale.h(8)
                clip: true
                spacing: theme.scale.h(6)
                model: musicPage.allWarningEntries
                delegate: Column {
                    width: ListView.view.width
                    spacing: 2
                    Text {
                        width: parent.width
                        text: "[" + modelData.kind + "] " + modelData.title
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(12)
                        font.weight: Font.Medium
                        color: musicPage.danger
                        elide: Text.ElideRight
                    }
                    Text {
                        width: parent.width
                        text: modelData.path
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(12)
                        color: musicPage.inkSecondary
                        elide: Text.ElideMiddle
                    }
                }
            }
        }

        // 空状态
        Item {
            visible: musicPage.currentItemCount === 0
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: warningBanner.bottom
            anchors.bottom: parent.bottom
            anchors.margins: theme.scale.w(40)

            Column {
                anchors.centerIn: parent
                spacing: theme.scale.h(16)
                width: Math.min(parent.width, theme.scale.w(560))

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: theme.scale.w(68)
                    height: theme.scale.w(68)
                    radius: theme.scale.w(18)
                    color: musicPage.sunken
                    border.width: 1
                    border.color: musicPage.lineSubtle
                    LineGlyph {
                        anchors.centerIn: parent
                        width: theme.scale.w(28)
                        height: theme.scale.w(28)
                        kind: "music"
                        stroke: musicPage.inkMuted
                    }
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(24)
                    font.weight: Font.Medium
                    color: musicPage.ink
                    text: {
                        if (musicPage.baseMode === "favorites") return "还没有收藏曲目"
                        if (musicPage.baseMode === "recent") return "还没有播放记录"
                        if (musicPage.baseMode === "playlists") return "还没有自定义歌单"
                        if (musicService.directories.length === 0) return "尚未添加本地音乐目录"
                        return "当前目录暂无可播放的音频文件"
                    }
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(15)
                    color: musicPage.inkSecondary
                    text: {
                        if (musicPage.baseMode === "favorites") return "收藏喜欢的曲目后，会集中显示在这里。"
                        if (musicPage.baseMode === "recent") return "开始播放本地音乐后，这里会自动记录最近播放过的曲目。"
                        if (musicPage.baseMode === "playlists") return "创建歌单后可以自由归档喜欢的曲目。"
                        return "支持 FLAC、WAV、MP3、M4A、OGG、OPUS 与同名 .lrc 歌词文件。点击右上角「目录管理」即可添加本机文件夹。"
                    }
                }

                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: theme.scale.w(12)
                    visible: musicPage.emptyHasActions

                    Rectangle {
                        width: theme.scale.w(156)
                        height: theme.scale.h(46)
                        radius: theme.scale.w(23)
                        readonly property bool focused: musicPage.activeSection === "empty" && musicPage.emptyFocusIndex === 0
                        color: focused ? musicPage.accent : musicPage.ink
                        border.width: focused ? theme.shellFocusBorderWidth + 1 : 0
                        border.color: focused ? musicPage.focusBorder : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "添加音乐目录"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(15)
                            font.weight: Font.Medium
                            color: musicPage.bgBase
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: musicPage.openDirs()
                        }
                    }

                    Rectangle {
                        visible: musicPage.hasDirectories
                        width: theme.scale.w(124)
                        height: theme.scale.h(46)
                        radius: theme.scale.w(23)
                        readonly property bool focused: musicPage.activeSection === "empty" && musicPage.emptyFocusIndex === 1
                        color: focused ? musicPage.focusFill : musicPage.surface
                        border.width: focused ? theme.shellFocusBorderWidth : 1
                        border.color: focused ? musicPage.focusBorder : musicPage.lineStrong
                        Text {
                            anchors.centerIn: parent
                            text: "重新扫描"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(15)
                            color: musicPage.ink
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: musicService.rescanLibrary()
                        }
                    }
                }
            }
        }

        // 歌曲列表视图（songs / favorites / recent / detail）
        ListView {
            id: trackListView
            visible: musicPage.isTrackListMode && musicPage.currentItemCount > 0
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: warningBanner.bottom
            anchors.bottom: parent.bottom
            anchors.leftMargin: theme.scale.w(36)
            anchors.rightMargin: theme.scale.w(36)
            anchors.topMargin: theme.scale.h(14)
            anchors.bottomMargin: theme.scale.h(14)
            clip: true
            spacing: theme.scale.h(6)
            model: musicPage.currentTracks

            delegate: Rectangle {
                id: trackRow
                width: trackListView.width
                height: theme.scale.h(64)
                radius: theme.scale.w(12)
                readonly property bool isCurrent: musicService.currentTrack && modelData.id
                    && musicService.currentTrack.id
                    && musicService.currentTrack.id.item_id === modelData.id.item_id
                readonly property bool isFocused: musicPage.activeSection === "content" && musicPage.selectedItemIndex === index
                readonly property bool isCorrupt: modelData.status === "corrupt" || modelData.status === "unreadable"

                color: isFocused ? musicPage.focusFill : (isCurrent ? musicPage.sunken : musicPage.surface)
                border.width: isFocused ? theme.shellFocusBorderWidth : 1
                border.color: isFocused ? musicPage.focusBorder : (isCurrent ? musicPage.accentSoft : musicPage.lineSubtle)

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: theme.scale.w(16)
                    anchors.rightMargin: theme.scale.w(16)
                    spacing: theme.scale.w(14)

                    // 序号
                    Text {
                        width: theme.scale.w(28)
                        anchors.verticalCenter: parent.verticalCenter
                        horizontalAlignment: Text.AlignRight
                        text: (index + 1)
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(14)
                        color: isCurrent ? musicPage.accent : musicPage.inkMuted
                    }

                    // 封面或简洁单字占位
                    Rectangle {
                        width: theme.scale.w(42)
                        height: theme.scale.w(42)
                        radius: theme.scale.w(8)
                        anchors.verticalCenter: parent.verticalCenter
                        color: musicPage.sunken
                        clip: true
                        Image {
                            anchors.fill: parent
                            source: modelData.artwork_uri || ""
                            sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                            fillMode: Image.PreserveAspectCrop
                            visible: Boolean(modelData.artwork_uri)
                            asynchronous: true
                        }
                        LineGlyph {
                            anchors.centerIn: parent
                            visible: isCorrupt
                            width: theme.scale.w(20)
                            height: theme.scale.w(20)
                            kind: "alert"
                            stroke: musicPage.danger
                        }
                        Text {
                            anchors.centerIn: parent
                            visible: !isCorrupt && !modelData.artwork_uri
                            text: (modelData.title && modelData.title.length > 0) ? modelData.title.charAt(0) : "乐"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(16)
                            font.weight: Font.Medium
                            color: musicPage.inkMuted
                        }
                    }

                    // 标题与艺术家
                    Column {
                        width: Math.max(theme.scale.w(160), trackRow.width - theme.scale.w(510))
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2
                        Text {
                            width: parent.width
                            text: modelData.title || "未命名曲目"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(16)
                            font.weight: (isCurrent || isFocused) ? Font.Medium : Font.Normal
                            color: isCorrupt ? musicPage.danger : (isCurrent ? musicPage.accent : musicPage.ink)
                            elide: Text.ElideRight
                        }
                        Text {
                            width: parent.width
                            text: isCorrupt
                                ? ("异常：" + (modelData.error_message || "无法读取"))
                                : ((modelData.artist || "未知艺术家") + "  ·  " + (modelData.album || "未知专辑"))
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(13)
                            color: isCorrupt ? musicPage.danger : musicPage.inkMuted
                            elide: Text.ElideRight
                        }
                    }

                    // 标签徽章
                    Row {
                        width: theme.scale.w(240)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: theme.scale.w(6)
                        Rectangle {
                            visible: Boolean(modelData.format)
                            width: fmtLabel.implicitWidth + theme.scale.w(14)
                            height: theme.scale.h(24)
                            radius: theme.scale.w(6)
                            color: musicPage.sunken
                            Text {
                                id: fmtLabel
                                anchors.centerIn: parent
                                text: modelData.format || ""
                                font.family: musicPage.fontMain
                                font.pixelSize: theme.scale.font(12)
                                color: musicPage.inkSecondary
                            }
                        }
                        Rectangle {
                            visible: modelData.has_lyrics === true
                            width: lrcLabel.implicitWidth + theme.scale.w(12)
                            height: theme.scale.h(24)
                            radius: theme.scale.w(6)
                            color: musicPage.sunken
                            border.width: 1
                            border.color: musicPage.lineSubtle
                            Text {
                                id: lrcLabel
                                anchors.centerIn: parent
                                text: "词"
                                font.family: musicPage.fontMain
                                font.pixelSize: theme.scale.font(12)
                                color: musicPage.accent
                            }
                        }
                        Rectangle {
                            visible: modelData.is_favorite === true
                            width: favLabel.implicitWidth + theme.scale.w(12)
                            height: theme.scale.h(24)
                            radius: theme.scale.w(6)
                            color: musicPage.sunken
                            Text {
                                id: favLabel
                                anchors.centerIn: parent
                                text: "已收藏"
                                font.family: musicPage.fontMain
                                font.pixelSize: theme.scale.font(12)
                                color: musicPage.accent
                            }
                        }
                    }

                    // 时长
                    Text {
                        width: theme.scale.w(64)
                        anchors.verticalCenter: parent.verticalCenter
                        horizontalAlignment: Text.AlignRight
                        text: musicService.formatTime((modelData.duration_ms || 0) / 1000)
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(13)
                        color: musicPage.inkMuted
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: {
                        musicPage.activeSection = "content"
                        musicPage.selectedItemIndex = index
                        musicService.playCollection(musicPage.currentTracks, index)
                    }
                }
            }
        }

        // 卡片网格视图（albums / artists / folders / playlists）
        GridView {
            id: cardGridView
            visible: !musicPage.isTrackListMode && musicPage.currentItemCount > 0
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: warningBanner.bottom
            anchors.bottom: parent.bottom
            anchors.leftMargin: theme.scale.w(36)
            anchors.rightMargin: theme.scale.w(36)
            anchors.topMargin: theme.scale.h(18)
            anchors.bottomMargin: theme.scale.h(18)
            clip: true
            cellWidth: theme.scale.w(240)
            cellHeight: theme.scale.h(268)
            model: musicPage.currentCards

            delegate: Item {
                width: cardGridView.cellWidth
                height: cardGridView.cellHeight
                readonly property bool isFocused: musicPage.activeSection === "content" && musicPage.selectedItemIndex === index

                Rectangle {
                    anchors.fill: parent
                    anchors.margins: theme.scale.w(10)
                    radius: theme.scale.w(14)
                    color: isFocused ? musicPage.focusFill : musicPage.surface
                    border.width: isFocused ? theme.shellFocusBorderWidth : 1
                    border.color: isFocused ? musicPage.focusBorder : musicPage.lineSubtle

                    Column {
                        anchors.fill: parent
                        anchors.margins: theme.scale.w(14)
                        spacing: theme.scale.h(10)

                        Rectangle {
                            width: parent.width
                            height: theme.scale.h(160)
                            radius: musicPage.baseMode === "artists" ? theme.scale.h(80) : theme.scale.w(10)
                            color: musicPage.sunken
                            clip: true
                            Image {
                                anchors.fill: parent
                                source: modelData.artwork_uri || ""
                                sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                                fillMode: Image.PreserveAspectCrop
                                visible: Boolean(modelData.artwork_uri)
                                asynchronous: true
                            }
                            LineGlyph {
                                anchors.centerIn: parent
                                visible: !modelData.artwork_uri
                                width: theme.scale.w(44)
                                height: theme.scale.w(44)
                                kind: musicPage.baseMode === "artists" ? "user"
                                    : (musicPage.baseMode === "folders" ? "folder"
                                    : (musicPage.baseMode === "playlists" ? "queue" : "album"))
                                stroke: musicPage.inkMuted
                            }
                        }

                        Text {
                            width: parent.width
                            text: modelData.title || "未命名"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(15)
                            font.weight: Font.Medium
                            color: musicPage.ink
                            elide: Text.ElideRight
                        }

                        Text {
                            width: parent.width
                            text: modelData.subtitle || ((modelData.track_count || 0) + " 首曲目")
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(12)
                            color: musicPage.inkMuted
                            elide: Text.ElideRight
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            musicPage.activeSection = "content"
                            musicPage.selectedItemIndex = index
                            musicPage.activateCurrentContentItem()
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 底部克制播放控制条
    // -------------------------------------------------------------------------
    Rectangle {
        id: playerBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: theme.scale.h(96)
        color: musicPage.bgElevated

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 1
            color: musicPage.lineSubtle
        }

        Row {
            anchors.fill: parent
            anchors.leftMargin: theme.scale.w(24)
            anchors.rightMargin: theme.scale.w(24)
            spacing: theme.scale.w(18)

            // 封面与曲目信息
            Row {
                width: theme.scale.w(320)
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.w(12)

                Rectangle {
                    width: theme.scale.w(54)
                    height: theme.scale.w(54)
                    radius: theme.scale.w(10)
                    color: musicPage.sunken
                    clip: true
                    Image {
                        anchors.fill: parent
                        source: musicService.currentArtwork
                        sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                        fillMode: Image.PreserveAspectCrop
                        visible: Boolean(musicService.currentArtwork)
                        asynchronous: true
                    }
                    Text {
                        anchors.centerIn: parent
                        visible: !musicService.currentArtwork
                        text: musicService.currentTitle ? musicService.currentTitle.charAt(0) : "乐"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(20)
                        color: musicPage.inkMuted
                    }
                }

                Column {
                    width: theme.scale.w(244)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2
                    Text {
                        width: parent.width
                        text: musicService.currentTitle || "未在播放"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(15)
                        font.weight: Font.Medium
                        color: musicPage.ink
                        elide: Text.ElideRight
                    }
                    Text {
                        width: parent.width
                        text: musicService.currentTrack
                            ? (musicService.currentArtist + (musicService.currentFormat ? " · " + musicService.currentFormat : ""))
                            : "从列表选择本地音频即可播放"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(12)
                        color: musicPage.inkMuted
                        elide: Text.ElideRight
                    }
                }
            }

            // 播控按钮组 (0..5)
            Row {
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.w(8)

                Repeater {
                    model: [
                        { glyph: (musicService.currentTrack && musicService.currentTrack.is_favorite) ? "heart" : "heart-outline", label: "", idx: 0, w: 42 },
                        { glyph: "skip-previous", label: "", idx: 1, w: 44 },
                        { glyph: musicService.isPlaying ? "pause" : "play", label: musicService.isPlaying ? "暂停" : "播放", idx: 2, w: 86 },
                        { glyph: "skip-next", label: "", idx: 3, w: 44 },
                        { glyph: "shuffle", label: "", idx: 4, w: 42, active: musicService.shuffleEnabled },
                        { glyph: musicService.repeatMode === "one" ? "repeat-one" : "repeat", label: "", idx: 5, w: 42, active: musicService.repeatMode !== "off" }
                    ]
                    Rectangle {
                        width: theme.scale.w(modelData.w)
                        height: theme.scale.h(40)
                        radius: theme.scale.w(20)
                        readonly property bool focused: musicPage.activeSection === "player" && musicPage.selectedPlayerControl === modelData.idx
                        readonly property bool isActive: modelData.active === true || (modelData.idx === 0 && musicService.currentTrack && musicService.currentTrack.is_favorite)
                        color: modelData.idx === 2
                            ? (focused ? musicPage.accent : musicPage.ink)
                            : (focused ? musicPage.focusFill : (isActive ? musicPage.sunken : musicPage.surface))
                        border.width: focused ? theme.shellFocusBorderWidth : 1
                        border.color: focused ? musicPage.focusBorder : (isActive ? musicPage.accent : musicPage.lineSubtle)

                        Row {
                            anchors.centerIn: parent
                            spacing: theme.scale.w(6)
                            LineGlyph {
                                width: theme.scale.w(18)
                                height: theme.scale.w(18)
                                anchors.verticalCenter: parent.verticalCenter
                                kind: modelData.glyph
                                stroke: modelData.idx === 2 ? musicPage.bgBase : (isActive ? musicPage.accent : musicPage.ink)
                            }
                            Text {
                                visible: modelData.label.length > 0
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                font.family: musicPage.fontMain
                                font.pixelSize: theme.scale.font(13)
                                font.weight: Font.Medium
                                color: modelData.idx === 2 ? musicPage.bgBase : musicPage.ink
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                musicPage.activeSection = "player"
                                musicPage.selectedPlayerControl = modelData.idx
                                musicPage.activatePlayerControl()
                            }
                        }
                    }
                }
            }

            // 进度条 (idx=6) — 支持点击/拖动跳转与手柄方向键微调
            Column {
                id: playerProgressColumn
                width: Math.max(theme.scale.w(160), playerBar.width - theme.scale.w(1090))
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.h(4)

                Item {
                    id: playerProgressControl
                    width: parent.width
                    height: theme.scale.h(24)

                    readonly property bool focused: musicPage.activeSection === "player" && musicPage.selectedPlayerControl === 6
                    property bool dragging: false
                    property real dragProgress: 0.0
                    readonly property real displayProgress: dragging
                        ? Math.max(0.0, Math.min(1.0, dragProgress))
                        : Math.max(0.0, Math.min(1.0, Number(musicService.progress) || 0.0))
                    readonly property bool interactiveHighlight: focused || musicPage.sliderScrubbing || dragging || progressHover.hovered

                    // 聚焦提示框（包围轨道与滑块）
                    Rectangle {
                        anchors.fill: parent
                        anchors.leftMargin: -theme.scale.w(6)
                        anchors.rightMargin: -theme.scale.w(6)
                        radius: theme.scale.h(12)
                        color: "transparent"
                        visible: playerProgressControl.focused || musicPage.sliderScrubbing
                        border.width: theme.shellFocusBorderWidth
                        border.color: musicPage.sliderScrubbing ? musicPage.accent : musicPage.focusBorder
                    }

                    // 轨道底槽
                    Rectangle {
                        id: progressTrack
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        height: theme.scale.h(6)
                        radius: height / 2
                        color: musicPage.sunken
                        border.width: 1
                        border.color: musicPage.lineSubtle

                        // 已播放进度条
                        Rectangle {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            radius: parent.radius
                            width: Math.max(0, Math.min(parent.width, parent.width * playerProgressControl.displayProgress))
                            color: (musicPage.sliderScrubbing || playerProgressControl.dragging || playerProgressControl.focused)
                                ? musicPage.accent
                                : musicPage.ink
                        }
                    }

                    // 可拖动的圆点滑块
                    Rectangle {
                        id: progressThumb
                        anchors.verticalCenter: progressTrack.verticalCenter
                        width: playerProgressControl.interactiveHighlight ? theme.scale.h(16) : theme.scale.h(12)
                        height: width
                        radius: width / 2
                        x: Math.max(0, Math.min(progressTrack.width - width,
                                               progressTrack.width * playerProgressControl.displayProgress - width / 2))
                        color: (musicPage.sliderScrubbing || playerProgressControl.dragging)
                            ? musicPage.accent
                            : musicPage.surface
                        border.width: Math.max(2, Math.round(2 * theme.uiScale))
                        border.color: (musicPage.sliderScrubbing || playerProgressControl.dragging || playerProgressControl.focused)
                            ? musicPage.accent
                            : musicPage.ink
                        visible: musicService.durationSec > 0 || playerProgressControl.interactiveHighlight

                        Behavior on width { NumberAnimation { duration: 100 } }
                        Behavior on height { NumberAnimation { duration: 100 } }
                    }

                    HoverHandler { id: progressHover }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        preventStealing: true

                        function ratioFor(mx) {
                            return Math.max(0.0, Math.min(1.0, mx / Math.max(1, width)))
                        }

                        onPressed: function(mouse) {
                            musicPage.activeSection = "player"
                            musicPage.selectedPlayerControl = 6
                            if (musicService.durationSec <= 0) return
                            playerProgressControl.dragging = true
                            playerProgressControl.dragProgress = ratioFor(mouse.x)
                        }
                        onPositionChanged: function(mouse) {
                            if (!playerProgressControl.dragging) return
                            playerProgressControl.dragProgress = ratioFor(mouse.x)
                        }
                        onReleased: function(mouse) {
                            if (!playerProgressControl.dragging) return
                            var ratio = ratioFor(mouse.x)
                            playerProgressControl.dragging = false
                            if (musicService.durationSec > 0)
                                musicService.seekTo(ratio * musicService.durationSec)
                        }
                        onCanceled: {
                            playerProgressControl.dragging = false
                        }
                    }
                }

                Row {
                    width: parent.width
                    Text {
                        text: playerProgressControl.dragging && musicService.durationSec > 0
                            ? musicService.formatTime(Math.round(playerProgressControl.displayProgress * musicService.durationSec))
                            : musicService.formattedPosition
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(12)
                        color: playerProgressControl.dragging ? musicPage.accent : musicPage.inkMuted
                        width: parent.width / 2
                    }
                    Text {
                        text: musicService.formattedDuration
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(12)
                        color: musicPage.inkMuted
                        horizontalAlignment: Text.AlignRight
                        width: parent.width / 2
                    }
                }
            }

            // 本地音量指示（与 Shell 全局 VolumeOSD 共享同一状态源）
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: theme.scale.w(82)
                height: theme.scale.h(40)
                radius: theme.scale.w(20)
                color: musicPage.surface
                border.width: 1
                border.color: musicPage.lineSubtle
                Row {
                    anchors.centerIn: parent
                    spacing: theme.scale.w(5)
                    LineGlyph {
                        width: theme.scale.w(17)
                        height: theme.scale.w(17)
                        anchors.verticalCenter: parent.verticalCenter
                        kind: musicPage.effectiveMuted || musicPage.effectiveVolume === 0 ? "volume-off" : "volume"
                        stroke: musicPage.inkSecondary
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: musicPage.effectiveMuted ? "静音" : (musicPage.effectiveVolume + "%")
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(12)
                        color: musicPage.inkSecondary
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: musicPage.toggleVolumeMute()
                }
            }

            // 歌词 (7) / 队列 (8)
            Row {
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.w(8)

                Repeater {
                    model: [
                        { label: "歌词", idx: 7 },
                        { label: "队列(" + musicService.queue.length + ")", idx: 8 }
                    ]
                    Rectangle {
                        width: theme.scale.w(index === 0 ? 64 : 84)
                        height: theme.scale.h(40)
                        radius: theme.scale.w(20)
                        readonly property bool focused: musicPage.activeSection === "player" && musicPage.selectedPlayerControl === modelData.idx
                        color: focused ? musicPage.focusFill : musicPage.surface
                        border.width: focused ? theme.shellFocusBorderWidth : 1
                        border.color: focused ? musicPage.focusBorder : musicPage.lineSubtle
                        Text {
                            anchors.centerIn: parent
                            text: modelData.label
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(13)
                            color: musicPage.ink
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                musicPage.activeSection = "player"
                                musicPage.selectedPlayerControl = modelData.idx
                                musicPage.activatePlayerControl()
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 歌词舞台覆层
    // -------------------------------------------------------------------------
    Rectangle {
        visible: musicPage.lyricsOpen
        anchors.fill: parent
        color: musicPage.bgBase

        Row {
            anchors.fill: parent
            anchors.margins: theme.scale.w(56)
            spacing: theme.scale.w(56)

            Column {
                width: theme.scale.w(380)
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.h(18)

                Rectangle {
                    width: theme.scale.w(320)
                    height: theme.scale.w(320)
                    radius: theme.scale.w(18)
                    color: musicPage.sunken
                    border.width: 1
                    border.color: musicPage.lineSubtle
                    clip: true
                    Image {
                        anchors.fill: parent
                        source: musicService.currentArtwork
                        sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                        fillMode: Image.PreserveAspectCrop
                        visible: Boolean(musicService.currentArtwork)
                        asynchronous: true
                    }
                    Text {
                        anchors.centerIn: parent
                        visible: !musicService.currentArtwork
                        text: musicService.currentTitle ? musicService.currentTitle.charAt(0) : "乐"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(88)
                        color: musicPage.inkMuted
                    }
                }

                Text {
                    width: parent.width
                    text: musicService.currentTitle || "未在播放"
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(26)
                    font.weight: Font.DemiBold
                    color: musicPage.ink
                    wrapMode: Text.WordWrap
                }
                Text {
                    width: parent.width
                    text: musicService.currentTrack
                        ? (musicService.currentArtist + "  ·  " + musicService.currentAlbum)
                        : ""
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(16)
                    color: musicPage.inkSecondary
                }
                Text {
                    width: parent.width
                    text: musicService.currentQualityLabel
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(13)
                    color: musicPage.inkMuted
                }

                Item { width: 1; height: theme.scale.h(6) }

                // 歌词舞台实时细进度条
                Column {
                    width: theme.scale.w(320)
                    spacing: theme.scale.h(6)

                    Item {
                        id: lyricsProgressControl
                        width: parent.width
                        height: theme.scale.h(20)
                        property bool dragging: false
                        property real dragProgress: 0.0
                        readonly property real displayProgress: dragging
                            ? Math.max(0.0, Math.min(1.0, dragProgress))
                            : Math.max(0.0, Math.min(1.0, Number(musicService.progress) || 0.0))

                        Rectangle {
                            id: lyricsTrack
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            height: theme.scale.h(6)
                            radius: height / 2
                            color: musicPage.sunken
                            border.width: 1
                            border.color: musicPage.lineSubtle

                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                radius: parent.radius
                                width: Math.max(0, Math.min(parent.width, parent.width * lyricsProgressControl.displayProgress))
                                color: lyricsProgressControl.dragging ? musicPage.accent : musicPage.ink
                            }
                        }

                        Rectangle {
                            anchors.verticalCenter: lyricsTrack.verticalCenter
                            width: lyricsProgressControl.dragging ? theme.scale.h(14) : theme.scale.h(12)
                            height: width
                            radius: width / 2
                            x: Math.max(0, Math.min(lyricsTrack.width - width,
                                                   lyricsTrack.width * lyricsProgressControl.displayProgress - width / 2))
                            color: lyricsProgressControl.dragging ? musicPage.accent : musicPage.surface
                            border.width: 2
                            border.color: lyricsProgressControl.dragging ? musicPage.accent : musicPage.ink
                            visible: musicService.durationSec > 0
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            preventStealing: true

                            function ratioFor(mx) {
                                return Math.max(0.0, Math.min(1.0, mx / Math.max(1, width)))
                            }

                            onPressed: function(mouse) {
                                if (musicService.durationSec <= 0) return
                                lyricsProgressControl.dragging = true
                                lyricsProgressControl.dragProgress = ratioFor(mouse.x)
                            }
                            onPositionChanged: function(mouse) {
                                if (!lyricsProgressControl.dragging) return
                                lyricsProgressControl.dragProgress = ratioFor(mouse.x)
                            }
                            onReleased: function(mouse) {
                                if (!lyricsProgressControl.dragging) return
                                var ratio = ratioFor(mouse.x)
                                lyricsProgressControl.dragging = false
                                if (musicService.durationSec > 0)
                                    musicService.seekTo(ratio * musicService.durationSec)
                            }
                            onCanceled: {
                                lyricsProgressControl.dragging = false
                            }
                        }
                    }

                    Row {
                        width: parent.width
                        Text {
                            width: parent.width / 3
                            text: lyricsProgressControl.dragging && musicService.durationSec > 0
                                ? musicService.formatTime(Math.round(lyricsProgressControl.displayProgress * musicService.durationSec))
                                : musicService.formattedPosition
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(13)
                            color: lyricsProgressControl.dragging ? musicPage.accent : musicPage.inkSecondary
                        }
                        Text {
                            width: parent.width / 3
                            horizontalAlignment: Text.AlignHCenter
                            text: "音量 " + musicPage.effectiveVolume + "%"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(12)
                            color: musicPage.inkMuted
                        }
                        Text {
                            width: parent.width / 3
                            horizontalAlignment: Text.AlignRight
                            text: musicService.formattedDuration
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(13)
                            color: musicPage.inkSecondary
                        }
                    }

                    Item { width: 1; height: theme.scale.h(6) }

                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter
                        spacing: theme.scale.w(10)

                        LineGlyph {
                            width: theme.scale.w(16)
                            height: width
                            kind: musicService.isPlaying ? "pause" : "play"
                            stroke: musicPage.inkSecondary
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Text {
                            text: musicService.isPlaying ? "正在播放" : "已暂停"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(12.5)
                            font.weight: Font.Medium
                            color: musicPage.inkSecondary
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                }
            }

            Item {
                width: parent.width - theme.scale.w(436)
                height: parent.height

                ListView {
                    visible: musicService.hasLyricsLines
                    anchors.fill: parent
                    clip: true
                    spacing: theme.scale.h(18)
                    model: musicService.hasLyricsLines ? musicService.currentLyrics.lines : []
                    currentIndex: musicService.activeLyricIndex
                    preferredHighlightBegin: height * 0.35
                    preferredHighlightEnd: height * 0.55
                    highlightRangeMode: ListView.ApplyRange

                    delegate: Text {
                        width: ListView.view.width
                        text: modelData.text
                        wrapMode: Text.WordWrap
                        readonly property bool isActiveLine: index === musicService.activeLyricIndex
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(isActiveLine ? 28 : 20)
                        font.weight: isActiveLine ? Font.DemiBold : Font.Normal
                        color: isActiveLine ? musicPage.ink : musicPage.inkMuted
                        opacity: isActiveLine ? 1.0 : 0.62
                        Behavior on font.pixelSize { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on color { ColorAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }
                }

                Column {
                    visible: !musicService.hasLyricsLines
                    anchors.centerIn: parent
                    spacing: theme.scale.h(10)
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: (musicService.currentLyrics && musicService.currentLyrics.plain_text)
                            ? musicService.currentLyrics.plain_text
                            : "暂无本地歌词"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(20)
                        color: musicPage.inkSecondary
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        width: Math.min(theme.scale.w(560), parent.parent.width)
                    }
                    Text {
                        visible: false
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: ""
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(14)
                        color: musicPage.inkMuted
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 播放队列覆层
    // -------------------------------------------------------------------------
    Rectangle {
        visible: musicPage.queueOpen
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.38)
        MouseArea { anchors.fill: parent; onClicked: musicPage.closeOverlays() }

        Rectangle {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.bottomMargin: playerBar.height
            width: theme.scale.w(460)
            color: musicPage.bgElevated
            border.width: 1
            border.color: musicPage.lineSubtle
            MouseArea { anchors.fill: parent }

            Column {
                anchors.fill: parent
                anchors.margins: theme.scale.w(24)
                spacing: theme.scale.h(12)

                Text {
                    text: "播放队列 · " + musicService.queue.length + " 首"
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(22)
                    font.weight: Font.DemiBold
                    color: musicPage.ink
                }

                ListView {
                    width: parent.width
                    height: parent.height - theme.scale.h(60)
                    clip: true
                    spacing: theme.scale.h(6)
                    model: musicService.queue

                    delegate: Rectangle {
                        width: parent.width
                        height: theme.scale.h(60)
                        radius: theme.scale.w(10)
                        readonly property bool focused: musicPage.queueFocusIndex === index
                        readonly property bool current: index === musicService.queueIndex
                        color: focused ? musicPage.focusFill
                            : (current ? Qt.rgba(musicPage.accent.r, musicPage.accent.g, musicPage.accent.b, 0.14) : musicPage.surface)
                        border.width: focused ? theme.shellFocusBorderWidth : 1
                        border.color: focused ? musicPage.focusBorder : (current ? musicPage.accent : musicPage.lineSubtle)

                        Row {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.margins: theme.scale.w(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: theme.scale.w(10)
                            LineGlyph {
                                visible: current
                                width: theme.scale.w(16)
                                height: theme.scale.w(16)
                                anchors.verticalCenter: parent.verticalCenter
                                kind: musicService.isPlaying ? "play" : "pause"
                                stroke: musicPage.accent
                            }
                            Column {
                                width: current ? (parent.width - theme.scale.w(26)) : parent.width
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2
                                Text {
                                    width: parent.width
                                    text: modelData.title || "未命名曲目"
                                    font.family: musicPage.fontMain
                                    font.pixelSize: theme.scale.font(15)
                                    font.weight: current ? Font.DemiBold : Font.Normal
                                    color: current ? musicPage.accent : musicPage.ink
                                    elide: Text.ElideRight
                                }
                                Text {
                                    width: parent.width
                                    text: modelData.artist || "未知艺术家"
                                    font.family: musicPage.fontMain
                                    font.pixelSize: theme.scale.font(12)
                                    color: musicPage.inkMuted
                                    elide: Text.ElideRight
                                }
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: musicService.playQueueIndex(index)
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 本地搜索覆层
    // -------------------------------------------------------------------------
    Rectangle {
        visible: musicPage.searchOpen
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.38)
        MouseArea { anchors.fill: parent; onClicked: musicPage.closeSearch() }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - theme.scale.w(120), theme.scale.w(780))
            height: Math.min(parent.height - theme.scale.h(120), theme.scale.h(620))
            radius: theme.scale.w(18)
            color: musicPage.bgElevated
            border.width: 1
            border.color: musicPage.lineSubtle
            MouseArea { anchors.fill: parent }

            Column {
                anchors.fill: parent
                anchors.margins: theme.scale.w(28)
                spacing: theme.scale.h(14)

                Text {
                    text: "搜索本地音乐"
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(22)
                    font.weight: Font.DemiBold
                    color: musicPage.ink
                }

                Rectangle {
                    width: parent.width
                    height: theme.scale.h(48)
                    radius: theme.scale.w(10)
                    color: musicPage.surface
                    border.width: 1
                    border.color: musicPage.lineStrong

                    Text {
                        visible: searchInput.text.length === 0
                        anchors.left: parent.left
                        anchors.leftMargin: theme.scale.w(14)
                        anchors.verticalCenter: parent.verticalCenter
                        text: "输入歌名、艺术家、专辑或文件名…"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(15)
                        color: musicPage.inkMuted
                    }
                    TextInput {
                        id: searchInput
                        anchors.fill: parent
                        anchors.margins: theme.scale.w(12)
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(16)
                        color: musicPage.ink
                        text: musicPage.searchText
                        onTextChanged: {
                            musicPage.searchText = text
                            musicPage.searchResultIndex = 0
                            musicService.searchLocal(text)
                        }
                        Keys.onDownPressed: musicPage.moveDirection(0, 1)
                        Keys.onUpPressed: musicPage.moveDirection(0, -1)
                        Keys.onReturnPressed: musicPage.activateSearchRow(musicPage.searchResultIndex)
                    }
                }

                Item {
                    width: parent.width
                    height: parent.height - theme.scale.h(128)
                    Text {
                        visible: musicPage.searchFlatItems.length === 0
                        anchors.centerIn: parent
                        text: musicPage.searchText.trim().length === 0
                            ? "输入关键词实时检索歌曲、专辑、艺术家与歌单"
                            : "未找到匹配的本地内容"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(15)
                        color: musicPage.inkMuted
                    }
                    ListView {
                        id: searchResultsList
                        anchors.fill: parent
                        clip: true
                        spacing: theme.scale.h(6)
                        model: musicPage.searchFlatItems
                        currentIndex: musicPage.searchResultIndex

                        delegate: Column {
                            width: ListView.view.width
                            spacing: theme.scale.h(4)

                            Text {
                                visible: modelData.isFirstInGroup
                                topPadding: index === 0 ? 0 : theme.scale.h(8)
                                bottomPadding: theme.scale.h(2)
                                text: modelData.groupLabel
                                font.family: musicPage.fontMain
                                font.pixelSize: theme.scale.font(12)
                                font.weight: Font.DemiBold
                                color: musicPage.inkMuted
                            }

                            Rectangle {
                                width: parent.width
                                height: theme.scale.h(56)
                                radius: theme.scale.w(10)
                                readonly property bool focused: index === musicPage.searchResultIndex
                                color: focused ? musicPage.focusFill : musicPage.surface
                                border.width: focused ? theme.shellFocusBorderWidth : 1
                                border.color: focused ? musicPage.focusBorder : musicPage.lineSubtle
                                Row {
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.margins: theme.scale.w(14)
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: theme.scale.w(10)
                                    LineGlyph {
                                        width: theme.scale.w(18)
                                        height: theme.scale.w(18)
                                        anchors.verticalCenter: parent.verticalCenter
                                        kind: modelData.itemKind === "track" ? "music"
                                            : (modelData.itemKind === "albums" ? "album"
                                            : (modelData.itemKind === "artists" ? "user" : "queue"))
                                        stroke: musicPage.inkSecondary
                                    }
                                    Column {
                                        width: parent.width - theme.scale.w(28)
                                        anchors.verticalCenter: parent.verticalCenter
                                        Text {
                                            width: parent.width
                                            text: modelData.title
                                            font.family: musicPage.fontMain
                                            font.pixelSize: theme.scale.font(15)
                                            color: musicPage.ink
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            width: parent.width
                                            text: modelData.subtitle
                                            font.family: musicPage.fontMain
                                            font.pixelSize: theme.scale.font(12)
                                            color: musicPage.inkMuted
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: musicPage.activateSearchRow(index)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 本地目录管理与插件状态覆层
    // -------------------------------------------------------------------------
    Rectangle {
        visible: musicPage.dirsOpen
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.38)
        MouseArea { anchors.fill: parent; onClicked: musicPage.closeOverlays() }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - theme.scale.w(120), theme.scale.w(760))
            height: Math.min(parent.height - theme.scale.h(120), theme.scale.h(580))
            radius: theme.scale.w(18)
            color: musicPage.bgElevated
            border.width: 1
            border.color: musicPage.lineSubtle
            MouseArea { anchors.fill: parent }

            Column {
                visible: !musicPage.folderBrowserOpen
                anchors.fill: parent
                anchors.margins: theme.scale.w(28)
                spacing: theme.scale.h(12)

                Text {
                    text: "本地音乐目录管理"
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(22)
                    font.weight: Font.DemiBold
                    color: musicPage.ink
                }

                // 快捷目录添加：~/Music + Rust 枚举的外部存储/NAS 挂载点
                Row {
                    width: parent.width
                    spacing: theme.scale.w(8)
                    Repeater {
                        model: musicPage.quickDirItems
                        Rectangle {
                            height: theme.scale.h(38)
                            width: Math.min(theme.scale.w(240), qChipText.implicitWidth + theme.scale.w(28))
                            radius: theme.scale.w(19)
                            readonly property bool focused: musicPage.dirsFocusIndex === index
                            color: focused ? musicPage.focusFill : musicPage.sunken
                            border.width: focused ? theme.shellFocusBorderWidth : 1
                            border.color: focused ? musicPage.focusBorder : musicPage.lineSubtle
                            Text {
                                id: qChipText
                                anchors.centerIn: parent
                                width: parent.width - theme.scale.w(20)
                                horizontalAlignment: Text.AlignHCenter
                                elide: Text.ElideMiddle
                                text: modelData.label
                                font.family: musicPage.fontMain
                                font.pixelSize: theme.scale.font(13)
                                color: musicPage.ink
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: musicService.addDirectory(modelData.path)
                            }
                        }
                    }
                }

                // 纯方向键文件夹浏览入口
                Rectangle {
                    width: parent.width
                    height: theme.scale.h(44)
                    radius: theme.scale.w(10)
                    readonly property bool focused: musicPage.dirsFocusIndex === musicPage.quickDirItems.length
                    color: focused ? musicPage.focusFill : musicPage.surface
                    border.width: focused ? theme.shellFocusBorderWidth : 1
                    border.color: focused ? musicPage.focusBorder : musicPage.lineStrong
                    Row {
                        anchors.left: parent.left
                        anchors.leftMargin: theme.scale.w(14)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: theme.scale.w(10)
                        LineGlyph {
                            width: theme.scale.w(18)
                            height: theme.scale.w(18)
                            anchors.verticalCenter: parent.verticalCenter
                            kind: "folder"
                            stroke: musicPage.ink
                        }
                        Text {
                            text: "浏览文件夹（纯方向键选择，无需输入路径）"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(14)
                            color: musicPage.ink
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: musicPage.openFolderBrowser("")
                    }
                }

                Row {
                    width: parent.width
                    spacing: theme.scale.w(10)
                    Rectangle {
                        width: parent.width - theme.scale.w(130)
                        height: theme.scale.h(46)
                        radius: theme.scale.w(10)
                        color: musicPage.surface
                        border.width: dirPathInput.activeFocus ? theme.shellFocusBorderWidth : 1
                        border.color: dirPathInput.activeFocus ? musicPage.focusBorder : musicPage.lineStrong
                        Text {
                            visible: dirPathInput.text.length === 0
                            anchors.left: parent.left
                            anchors.leftMargin: theme.scale.w(14)
                            anchors.verticalCenter: parent.verticalCenter
                            text: "~/Music 或 /mnt/media/music"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(14)
                            color: musicPage.inkMuted
                        }
                        TextInput {
                            id: dirPathInput
                            anchors.fill: parent
                            anchors.margins: theme.scale.w(12)
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(15)
                            color: musicPage.ink
                            text: musicPage.newDirPath
                            onTextChanged: musicPage.newDirPath = text
                            Keys.onReturnPressed: {
                                if (musicService.addDirectory(text)) musicPage.newDirPath = ""
                            }
                        }
                    }
                    Rectangle {
                        width: theme.scale.w(120)
                        height: theme.scale.h(46)
                        radius: theme.scale.w(10)
                        readonly property bool focused: musicPage.dirsFocusIndex === musicPage.quickDirItems.length + 1
                        color: focused ? musicPage.accent : musicPage.ink
                        border.width: focused ? theme.shellFocusBorderWidth : 0
                        border.color: focused ? musicPage.focusBorder : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "添加并扫描"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(14)
                            color: musicPage.bgBase
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                if (musicService.addDirectory(musicPage.newDirPath))
                                    musicPage.newDirPath = ""
                            }
                        }
                    }
                }

                ListView {
                    width: parent.width
                    height: Math.max(theme.scale.h(100), parent.height - theme.scale.h(308))
                    clip: true
                    spacing: theme.scale.h(8)
                    model: musicService.directories

                    delegate: Rectangle {
                        width: parent.width
                        height: theme.scale.h(50)
                        radius: theme.scale.w(10)
                        readonly property bool focused: musicPage.dirsFocusIndex === musicPage.quickDirItems.length + 2 + index
                        color: focused ? musicPage.focusFill : musicPage.surface
                        border.width: focused ? theme.shellFocusBorderWidth : 1
                        border.color: focused ? musicPage.focusBorder : musicPage.lineSubtle
                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: theme.scale.w(14)
                            anchors.right: removeBtn.left
                            anchors.rightMargin: theme.scale.w(12)
                            anchors.verticalCenter: parent.verticalCenter
                            text: modelData
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(14)
                            color: musicPage.ink
                            elide: Text.ElideMiddle
                        }
                        Rectangle {
                            id: removeBtn
                            anchors.right: parent.right
                            anchors.rightMargin: theme.scale.w(10)
                            anchors.verticalCenter: parent.verticalCenter
                            width: theme.scale.w(72)
                            height: theme.scale.h(32)
                            radius: theme.scale.w(16)
                            color: parent.focused ? musicPage.danger : musicPage.sunken
                            Text {
                                anchors.centerIn: parent
                                text: "移除"
                                font.family: musicPage.fontMain
                                font.pixelSize: theme.scale.font(12)
                                color: parent.parent.focused ? musicPage.bgBase : musicPage.danger
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: musicService.removeDirectory(modelData)
                            }
                        }
                    }
                }

                Rectangle {
                    width: parent.width
                    height: theme.scale.h(54)
                    radius: theme.scale.w(10)
                    color: musicPage.sunken
                    Text {
                        anchors.fill: parent
                        anchors.margins: theme.scale.w(12)
                        wrapMode: Text.WordWrap
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(12)
                        color: musicPage.inkSecondary
                        text: "已注册数据源：" + (musicService.providers.length > 0
                            ? musicService.providers.map(function(p) { return p.descriptor.name }).join("、")
                            : "音乐")
                    }
                }
            }

            // 纯方向键文件夹浏览视图
            Column {
                visible: musicPage.folderBrowserOpen
                anchors.fill: parent
                anchors.margins: theme.scale.w(28)
                spacing: theme.scale.h(12)

                Row {
                    width: parent.width
                    spacing: theme.scale.w(10)
                    Text {
                        text: "选择本地音乐文件夹"
                        font.family: musicPage.fontMain
                        font.pixelSize: theme.scale.font(22)
                        font.weight: Font.DemiBold
                        color: musicPage.ink
                    }
                }

                Text {
                    width: parent.width
                    text: "当前路径：" + (musicService.dirListing.current || "读取中…")
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(13)
                    color: musicPage.inkSecondary
                    elide: Text.ElideMiddle
                }

                Text {
                    visible: Boolean(musicService.dirListing.error)
                    width: parent.width
                    text: musicService.dirListing.error || ""
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(13)
                    color: musicPage.danger
                }

                ListView {
                    id: folderBrowserList
                    width: parent.width
                    height: parent.height - theme.scale.h(150)
                    clip: true
                    spacing: theme.scale.h(6)
                    model: musicPage.folderBrowserEntries()
                    currentIndex: musicPage.folderBrowserIndex

                    delegate: Rectangle {
                        width: parent.width
                        height: theme.scale.h(46)
                        radius: theme.scale.w(10)
                        readonly property bool focused: musicPage.folderBrowserIndex === index
                        readonly property bool isAction: modelData.kind === "select_current"
                        color: isAction
                            ? (focused ? musicPage.accent : musicPage.ink)
                            : (focused ? musicPage.focusFill : musicPage.surface)
                        border.width: focused ? theme.shellFocusBorderWidth : 1
                        border.color: focused ? musicPage.focusBorder : musicPage.lineSubtle
                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: theme.scale.w(14)
                            anchors.right: parent.right
                            anchors.rightMargin: theme.scale.w(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: theme.scale.w(10)
                            LineGlyph {
                                width: theme.scale.w(18)
                                height: theme.scale.w(18)
                                anchors.verticalCenter: parent.verticalCenter
                                kind: isAction ? "check" : (modelData.kind === "parent" ? "arrow-up" : "folder")
                                stroke: isAction ? musicPage.bgBase : (modelData.readable === false ? musicPage.danger : musicPage.inkSecondary)
                            }
                            Text {
                                width: parent.width - theme.scale.w(30)
                                text: modelData.label + (modelData.readable === false ? "（无权限）" : "")
                                font.family: musicPage.fontMain
                                font.pixelSize: theme.scale.font(14)
                                color: isAction ? musicPage.bgBase : (modelData.readable === false ? musicPage.danger : musicPage.ink)
                                elide: Text.ElideRight
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                musicPage.folderBrowserIndex = index
                                musicPage.handleButtonA()
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 歌单创建 / 添加曲目覆层
    // -------------------------------------------------------------------------
    Rectangle {
        visible: musicPage.playlistModalOpen
        anchors.fill: parent
        color: Qt.rgba(theme.scrim.r, theme.scrim.g, theme.scrim.b, 0.38)
        MouseArea { anchors.fill: parent; onClicked: musicPage.closeOverlays() }

        Rectangle {
            anchors.centerIn: parent
            width: theme.scale.w(520)
            height: theme.scale.h(420)
            radius: theme.scale.w(18)
            color: musicPage.bgElevated
            border.width: 1
            border.color: musicPage.lineSubtle
            MouseArea { anchors.fill: parent }

            Column {
                anchors.fill: parent
                anchors.margins: theme.scale.w(24)
                spacing: theme.scale.h(12)

                Text {
                    text: musicPage.pendingTrackForPlaylist ? "添加到歌单" : "新建歌单"
                    font.family: musicPage.fontMain
                    font.pixelSize: theme.scale.font(20)
                    font.weight: Font.DemiBold
                    color: musicPage.ink
                }

                Row {
                    width: parent.width
                    spacing: theme.scale.w(8)
                    Rectangle {
                        width: parent.width - theme.scale.w(96)
                        height: theme.scale.h(42)
                        radius: theme.scale.w(10)
                        color: musicPage.surface
                        border.width: 1
                        border.color: musicPage.lineStrong
                        TextInput {
                            id: playlistNameInput
                            anchors.fill: parent
                            anchors.margins: theme.scale.w(10)
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(14)
                            color: musicPage.ink
                            text: musicPage.newPlaylistName
                            onTextChanged: musicPage.newPlaylistName = text
                            Keys.onReturnPressed: {
                                musicService.createPlaylist(text)
                                musicPage.newPlaylistName = ""
                            }
                        }
                    }
                    Rectangle {
                        width: theme.scale.w(88)
                        height: theme.scale.h(42)
                        radius: theme.scale.w(10)
                        color: musicPage.ink
                        Text {
                            anchors.centerIn: parent
                            text: "创建"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(14)
                            color: musicPage.bgBase
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                musicService.createPlaylist(musicPage.newPlaylistName)
                                musicPage.newPlaylistName = ""
                            }
                        }
                    }
                }

                ListView {
                    width: parent.width
                    height: parent.height - theme.scale.h(112)
                    clip: true
                    spacing: theme.scale.h(6)
                    model: musicService.playlists

                    delegate: Rectangle {
                        width: parent.width
                        height: theme.scale.h(48)
                        radius: theme.scale.w(10)
                        color: musicPage.surface
                        border.width: 1
                        border.color: musicPage.lineSubtle
                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: theme.scale.w(14)
                            anchors.verticalCenter: parent.verticalCenter
                            text: modelData.title + " · " + (modelData.track_count || 0) + " 首"
                            font.family: musicPage.fontMain
                            font.pixelSize: theme.scale.font(14)
                            color: musicPage.ink
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                if (musicPage.pendingTrackForPlaylist) {
                                    musicService.addTrackToPlaylist(modelData.id, musicPage.pendingTrackForPlaylist)
                                    musicPage.closeOverlays()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
