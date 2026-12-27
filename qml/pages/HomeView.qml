import QtQuick
import "../theme"
import "../models"
import "../components"
import "../services"

// =============================================================================
// Aetheris 观澜 · Loran - 主页视图总装组件 (HomeView)
// =============================================================================
// 职责：
// 1. 负责主页面的全景组装（背景壁纸、顶部状态栏、联动动态看板、底部启动船坞及按键指引）；
// 2. 维护主页焦点在看板操作按钮（TopShelf）与应用船坞（AppDock）之间的上下游走调度；
// 3. 响应应用启动与看板动作，调度气泡提示并向顶层广播业务信号。
// =============================================================================

FocusScope {
    id: homeView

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

    required property AppModel appModel

    property var pluginHomeEntries: []

    readonly property var dockEntries: {
        var source = appModel && appModel.entries ? appModel.entries : []
        var list = source.slice()
        var extras = pluginHomeEntries || []
        for (var i = 0; i < extras.length; ++i) {
            var ep = extras[i]
            if (!ep || !ep.entrypoint) continue
            list.push({
                appId: "plugin_ep:" + String(ep.plugin_id) + ":" + String(ep.entrypoint.id),
                title: String(ep.entrypoint.label || ep.plugin_name || ep.plugin_id),
                icon: String(ep.entrypoint.icon || "apps"),
                heroTitle: String(ep.entrypoint.label || ep.plugin_name),
                isPluginEntrypoint: true,
                pluginId: String(ep.plugin_id),
                pluginAction: String(ep.entrypoint.action || "describe")
            })
        }
        return list
    }
    onDockEntriesChanged: {
        if (selectedIndex >= dockEntries.length)
            selectedIndex = Math.max(0, dockEntries.length - 1)
    }

    required property AppService appService
    property var mediaService: null
    property var systemService: null
    // 单用户 0.9 的观看身份上下文；只用于展示，不参与切换/认证。
    property var activeProfile: null
    readonly property string profileDisplayName: (activeProfile
                                                  && String(activeProfile.id || "") !== "default"
                                                  && String(activeProfile.name || "") !== "本地用户")
                                                 ? String(activeProfile.name || "") : ""
    // 主窗口是否处于激活状态；由 Main.qml 绑定，页面独立预览时默认 true。
    property var shellWindow: null
    property bool windowActive: true

    // 预览空闲策略：窗口失焦、首页不可见或 15 秒无交互时暂停解码/渲染，
    // 保留最后一帧；任何导航/焦点变化会重新启动预览。
    property bool previewIdle: false
    readonly property int previewIdleTimeoutMs: 15000
    readonly property bool previewPlaybackActive: isMediaSelected && visible
                                                  && windowActive && !previewIdle

    property var currentTime: new Date()
    property int selectedIndex: 0
    property bool preferBuiltinSystemPages: true
    property var dynamicShelfOverrides: ({})

    readonly property alias appDock: appDock
    readonly property alias topShelf: topShelf
    readonly property alias movieHeroInfo: movieHeroInfo

    readonly property bool isMediaSelected: (selectedIndex === 0 || (currentApp && currentApp.appId === "media"))
    readonly property bool cinematicVideoAvailable: (typeof CinematicVideoAvailable === "undefined")
                                                     ? true : CinematicVideoAvailable
    readonly property bool videoPreviewVisible: isMediaSelected && cinematicVideoAvailable
                                                 && videoSurfaceLoader.item
                                                 && videoSurfaceLoader.item.videoOpacity > 0.01

    readonly property var activeWallpaper: (homeView.systemService && homeView.systemService.currentWallpaper)
                                           ? homeView.systemService.currentWallpaper
                                           : ({ id: "default", name: "默认条纹", kind: "default", source: "", isDark: false, complexity: 0.05 })
    readonly property bool hasCustomWallpaper: activeWallpaper
                                               && activeWallpaper.kind === "custom"
                                               && String(activeWallpaper.source || "").length > 0
                                               && customWallpaperImage.status !== Image.Error
    readonly property bool wallpaperIsDark: hasCustomWallpaper && activeWallpaper.isDark === true
    readonly property real wallpaperComplexity: hasCustomWallpaper ? Number(activeWallpaper.complexity || 0.2) : 0.05
    readonly property bool onDarkBackdrop: homeView.videoPreviewVisible || homeView.wallpaperIsDark

    function flushWallpaperNotice() {
        if (homeView.systemService && homeView.systemService.wallpaperNotice
                && homeView.systemService.wallpaperNotice.length > 0) {
            NotificationCenter.showInfo(homeView.systemService.wallpaperNotice)
            homeView.systemService.clearWallpaperNotice()
        }
    }

    MoviePreviewModel {
        id: homeMovieModel
    }

    readonly property alias movieModel: homeMovieModel
    readonly property bool hasMovies: homeMovieModel.count > 0

    function syncMovieModel() {
        homeMovieModel.clear()
        var library = (mediaService && mediaService.mediaLibrary) ? mediaService.mediaLibrary : []
        var accents = ["#C79A7B", "#B47B55", "#A8863F", "#A9714F", "#77856F"]
        for (var i = 0; i < library.length; ++i) {
            var item = library[i]
            if (!item || !item.filePath) continue
            var metaParts = []
            if (item.year) metaParts.push(item.year)
            if (item.resolution) metaParts.push(item.resolution)
            if (item.duration && item.duration !== "0 分钟") metaParts.push(item.duration)
            homeMovieModel.append({
                movieId: item.id || "",
                title: item.title || "未命名媒体",
                tag: (item.tags && item.tags.length > 0) ? item.tags.join(" · ")
                                                          : (item.type === "tv" ? "本地剧集" : "本地影片"),
                meta: metaParts.join(" · "),
                desc: item.description || "",
                videoUrl: item.filePath ? encodeURI("file://" + item.filePath) : "",
                filePath: item.filePath || "",
                poster: item.poster || "",
                accentColor: accents[i % accents.length]
            })
        }
        if (homeMovieModel.count > 0) {
            currentMovieIndex = Math.min(currentMovieIndex, homeMovieModel.count - 1)
        } else {
            currentMovieIndex = 0
        }
        if (videoSurfaceLoader && videoSurfaceLoader.item && currentMovie && currentMovie.videoUrl
                && homeView.previewPlaybackActive)
            videoSurfaceLoader.item.playSource(currentMovie.videoUrl)
    }

    Connections {
        target: (mediaService && mediaService.nativeEngine) ? mediaService.nativeEngine : null
        ignoreUnknownSignals: true
        function onMediaListChanged() { homeView.syncMovieModel() }
    }
    Connections {
        target: (homeView.systemService && homeView.systemService.backend) ? homeView.systemService.backend : null
        ignoreUnknownSignals: true
        function onWallpaperChanged() { homeView.flushWallpaperNotice() }
    }
    property int currentMovieIndex: 0
    property real previewProgress: 0.0
    property real movieDurationMs: 8000
    property real movieElapsedTime: 0

    readonly property var currentMovie: (homeMovieModel.count > currentMovieIndex && currentMovieIndex >= 0)
                                        ? homeMovieModel.get(currentMovieIndex)
                                        : null

    Timer {
        id: progressTickTimer
        // 降低静态页轮询唤醒频率：500ms (2 Hz) 配合动画足够平滑，大幅减少空闲 CPU 占用
        interval: 500
        repeat: true
        running: (homeView.isMediaSelected && homeView.hasMovies && homeView.visible
                  && homeView.windowActive && !homeView.previewIdle)
        onTriggered: {
            homeView.movieElapsedTime += 500
            if (homeView.movieElapsedTime >= homeView.movieDurationMs) {
                homeView.nextMovie()
            } else {
                homeView.previewProgress = homeView.movieElapsedTime / homeView.movieDurationMs
            }
        }
    }

    Timer {
        id: previewIdleTimer
        interval: homeView.previewIdleTimeoutMs
        repeat: false
        running: homeView.isMediaSelected && homeView.hasMovies && homeView.visible
                 && homeView.windowActive && !homeView.previewIdle
        onTriggered: homeView.previewIdle = true
    }

    // 仅用户主动导航/焦点变化调用；轮播自动切片不得重置空闲计时。
    function noteUserActivity() {
        if (!isMediaSelected || !hasMovies)
            return
        previewIdle = false
        if (visible && windowActive)
            previewIdleTimer.restart()
    }

    onSelectedIndexChanged: noteUserActivity()
    onVisibleChanged: {
        if (visible)
            noteUserActivity()
    }
    onWindowActiveChanged: {
        if (windowActive)
            noteUserActivity()
    }

    Connections {
        target: homeView.shellWindow
        ignoreUnknownSignals: true
        function onActiveFocusItemChanged() { homeView.noteUserActivity() }
    }

    function resetMovieTimer() {
        homeView.movieElapsedTime = 0
        homeView.previewProgress = 0.0
        progressTickTimer.restart()
    }

    function switchToMovie(index) {
        if (homeMovieModel.count <= 0 || index < 0 || index >= homeMovieModel.count) return
        if (videoSurfaceLoader.item) {
            videoSurfaceLoader.item.videoOpacity = 0.0
        }
        homeView.currentMovieIndex = index
        resetMovieTimer()
        sourceChangeTimer.restart()
    }

    Timer {
        id: sourceChangeTimer
        interval: 120
        repeat: false
        onTriggered: {
            var target = homeView.currentMovie
            if (target && target.videoUrl && homeView.previewPlaybackActive) {
                if (videoSurfaceLoader.item) {
                    videoSurfaceLoader.item.playSource(target.videoUrl)
                }
            }
        }
    }

    function nextMovie() {
        if (homeMovieModel.count <= 0) return
        var nextIdx = (homeView.currentMovieIndex + 1) % homeMovieModel.count
        switchToMovie(nextIdx)
    }

    function previousMovie() {
        if (homeMovieModel.count <= 0) return
        var prevIdx = (homeView.currentMovieIndex - 1 + homeMovieModel.count) % homeMovieModel.count
        switchToMovie(prevIdx)
    }

    onIsMediaSelectedChanged: {
        if (isMediaSelected) {
            previewIdle = false
            switchToMovie(currentMovieIndex)
        } else {
            previewIdleTimer.stop()
            if (videoSurfaceLoader.item) {
                videoSurfaceLoader.item.stopPlayback()
            }
        }
    }

    function appEntryAt(index) {
        var base = (appModel && dockEntries && index >= 0 && index < dockEntries.length)
                   ? dockEntries[index]
                   : null
        if (!base) return null
        if (dynamicShelfOverrides[base.appId]) {
            var over = dynamicShelfOverrides[base.appId]
            var merged = Object.assign({}, base)
            if (over.heroTitle) merged.heroTitle = over.heroTitle
            return merged
        }
        return base
    }

    readonly property var currentApp: appEntryAt(selectedIndex)

    signal appLaunched(string appId, string title)
    signal actionTriggered(string actionName)
    signal openDrawerRequested()
    signal openPlayerRequested()
    signal openSettingsRequested()

    // 底部控制器提示栏：动态从 Rust 配置投影实际键位（无硬编码组合键）。
    readonly property var actionBarActions: [
        { id: "move", label: "移动", gamepad: "LS", remote: "DPAD", enabled: true },
        { id: "confirm", label: "打开", enabled: true },
        { id: "drawer", label: "应用库", enabled: true },
        { id: "prevTab", label: "上一项", enabled: true },
        { id: "nextTab", label: "下一项", enabled: true },
        { id: "volume", label: "音量", enabled: true },
        { id: "mute", label: "静音", enabled: true },
        { id: "multitask", label: "多任务", enabled: true }
    ]
    signal openMediaRequested()
    signal browseRequested(string url)

    // 大屏内置网页浏览入口（Aetheris WebView 运行时）
    property string defaultBrowserUrl: ""
    property bool preferBuiltinBrowser: true
    signal openMusicRequested()
    signal openFilesRequested()

    function updateShelfContext(appId, title, tags, description, actionText, actionCmd) {
        var copy = Object.assign({}, dynamicShelfOverrides)
        copy[appId] = {
            heroTitle: title,
            actionCmd: actionCmd
        }
        dynamicShelfOverrides = copy
    }


    // =========================================================================
    // 1. 背景层：壁纸与全屏视频预览切片双模态底座
    // =========================================================================
    Item {
        id: backgroundLayer
        anchors.fill: parent

        // 最底层：全局统一纸感底 / 低饱和内置预设壁纸
        PaperBackground {
            anchors.fill: parent
            theme: homeView.theme
            wallpaper: homeView.activeWallpaper
            visible: !homeView.videoPreviewVisible
        }

        // 自定义本地壁纸（异步解码 + 按显示尺寸限制 sourceSize + 切换即释放旧缓存）
        Image {
            id: customWallpaperImage
            anchors.fill: parent
            visible: homeView.hasCustomWallpaper && !homeView.videoPreviewVisible
            source: (homeView.activeWallpaper && homeView.activeWallpaper.kind === "custom")
                    ? String(homeView.activeWallpaper.source || "")
                    : ""
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: false
            smooth: true
            sourceSize: Qt.size(
                Math.max(1, Math.min(3840, Math.round(backgroundLayer.width * Screen.devicePixelRatio))),
                Math.max(1, Math.min(2160, Math.round(backgroundLayer.height * Screen.devicePixelRatio)))
            )
            onStatusChanged: {
                if (status === Image.Error && homeView.systemService
                        && homeView.activeWallpaper && homeView.activeWallpaper.kind === "custom") {
                    homeView.systemService.handleWallpaperLoadError(String(homeView.activeWallpaper.id || ""))
                }
            }
        }

        // 可读性保护层：复杂或偏暗壁纸叠加轻量遮罩与定向柔光，保证标题/顶栏/船坞清晰
        Rectangle {
            anchors.fill: parent
            visible: homeView.hasCustomWallpaper && !homeView.videoPreviewVisible
            color: homeView.wallpaperIsDark
                   ? Qt.rgba(0.08, 0.07, 0.06, 0.22 + 0.14 * homeView.wallpaperComplexity)
                   : Qt.rgba(0.96, 0.94, 0.90, 0.20 + 0.18 * homeView.wallpaperComplexity)
        }
        Rectangle {
            anchors.fill: parent
            visible: homeView.hasCustomWallpaper && !homeView.videoPreviewVisible
            gradient: Gradient {
                GradientStop {
                    position: 0.00
                    color: homeView.wallpaperIsDark
                           ? Qt.rgba(0.06, 0.05, 0.04, 0.56)
                           : Qt.rgba(0.97, 0.95, 0.91, 0.58)
                }
                GradientStop { position: 0.24; color: "transparent" }
                GradientStop { position: 0.70; color: "transparent" }
                GradientStop {
                    position: 1.00
                    color: homeView.wallpaperIsDark
                           ? Qt.rgba(0.06, 0.05, 0.04, 0.62)
                           : Qt.rgba(0.97, 0.95, 0.91, 0.64)
                }
            }
        }
        Rectangle {
            anchors.fill: parent
            visible: homeView.hasCustomWallpaper && !homeView.videoPreviewVisible
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop {
                    position: 0.00
                    color: homeView.wallpaperIsDark
                           ? Qt.rgba(0.06, 0.05, 0.04, 0.42)
                           : Qt.rgba(0.97, 0.95, 0.91, 0.44)
                }
                GradientStop { position: 0.46; color: "transparent" }
                GradientStop { position: 1.00; color: "transparent" }
            }
        }

        // 媒体中心全屏视频切片背景
        Item {
            id: cinematicVideoLayer
            anchors.fill: parent
            visible: homeView.isMediaSelected && homeView.hasMovies

            // 渐变占位背景：仅在视频未加载或切源淡出时展示，彻底杜绝黑屏闪烁
            Rectangle {
                id: placeholderGradient
                anchors.fill: parent
                visible: homeView.videoPreviewVisible || (!homeView.hasCustomWallpaper && homeView.activeWallpaper.kind === "default")

                gradient: Gradient {
                    GradientStop {
                        position: 0.0
                        color: homeView.theme.isDarkMode ? "#1A1916" : "#F7F3EB"
                        Behavior on color { ColorAnimation { duration: 240 } }
                    }
                    GradientStop {
                        position: 1.0
                        color: homeView.theme.isDarkMode ? "#12110F" : "#EAE3D7"
                        Behavior on color { ColorAnimation { duration: 240 } }
                    }
                }
            }

            // 动态装载单一 MediaPlayer + VideoOutput 全屏表面；离开 Home 即卸载，
            // 避免页面不可见时仍保留解码器与后台帧更新。
            Loader {
                id: videoSurfaceLoader
                anchors.fill: parent
                // 预览超时后卸载视频表面：释放 MediaPlayer/VideoOutput 与解码缓冲，
                // 只保留底层渐变占位；用户再次交互时 previewIdle 复位并重新装载。
                active: homeView.isMediaSelected && homeView.cinematicVideoAvailable
                        && homeView.visible && !homeView.previewIdle
                asynchronous: true
                source: Qt.resolvedUrl("CinematicVideoSurface.qml")
                onLoaded: {
                    if (item) {
                        item.playbackActive = Qt.binding(function() {
                            return homeView.previewPlaybackActive
                        })
                        if (homeView.currentMovie && homeView.currentMovie.videoUrl)
                            item.playSource(homeView.currentMovie.videoUrl)
                    }
                }
            }
        }

        // 仅在播放全屏影像预览时压暗画面，保证米白文字与按钮可读
        Rectangle {
            anchors.fill: parent
            visible: homeView.videoPreviewVisible
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.00; color: "#E6151310" }
                GradientStop { position: 0.46; color: "#B3151310" }
                GradientStop { position: 0.78; color: "#40151310" }
                GradientStop { position: 1.00; color: "#14151310" }
            }
        }
        Rectangle {
            anchors.fill: parent
            visible: homeView.videoPreviewVisible
            gradient: Gradient {
                GradientStop { position: 0.00; color: "#8C151310" }
                GradientStop { position: 0.30; color: "#00151310" }
                GradientStop { position: 0.72; color: "#00151310" }
                GradientStop { position: 1.00; color: "#D9151310" }
            }
        }
    }

    // =========================================================================
    // 2. 顶部区域：状态栏组件 (TopBar)
    // =========================================================================
    TopBar {
        id: topBar
        theme: homeView.theme
        mediaService: homeView.mediaService
        systemService: homeView.systemService
        profileName: homeView.profileDisplayName
        currentTime: homeView.currentTime
        use24Hour: homeView.systemService ? homeView.systemService.timeFormat24h : true
        showClockOnLeft: false
        onMediaBackdrop: homeView.onDarkBackdrop
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right

        onOpenPlayerRequested: {
            homeView.openPlayerRequested()
        }

        onSettingsRequested: {
            homeView.openSettingsRequested()
        }

        onNavigateDown: {
            if (homeView.visible)
                homeView.focusHeroAction()
        }
    }

    // =========================================================================
    // 3. 底部留白（无文字操作提示，保持大屏干净）
    // =========================================================================
    Item {
        id: bottomBar
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: Math.round(14 * homeView.theme.uiScale)
    }

    // =========================================================================
    // =========================================================================
    // 4. 底部常用应用启动船坞 (AppDock)
    // =========================================================================
    AppDock {
        id: appDock
        theme: homeView.theme
        model: homeView.dockEntries
        selectedIndex: homeView.selectedIndex
        runningAppId: homeView.appService.runningAppId
        onDarkBackdrop: homeView.onDarkBackdrop
        z: 4
        anchors.bottom: bottomBar.top
        anchors.bottomMargin: Math.round(4 * homeView.theme.uiScale)
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: homeView.theme.safeMarginH
        anchors.rightMargin: homeView.theme.safeMarginH

        onItemSelected: function(index) {
            homeView.selectedIndex = index
        }

        onItemActivated: function(index) {
            homeView.selectedIndex = index
            var target = homeView.appEntryAt(index) || homeView.currentApp
            homeView.launchAppEntry(target)
        }

        onNavigateUp: {
            if (homeView.isMediaSelected && homeView.hasMovies)
                homeView.focusHeroAction()
            else
                homeView.focusTopBarFallback()
        }
    }

    // =========================================================================
    // 5. 核心动态内容看板 (MovieHeroInfo / TopShelf) - 居中约束并自适应内容最大宽度
    // =========================================================================
    Item {
        id: contentContainer
        anchors.top: topBar.bottom
        anchors.bottom: appDock.top
        anchors.horizontalCenter: parent.horizontalCenter
        width: homeView.theme.contentMaxWidth

        // 5.1 选中媒体中心时展示专属影院切片信息看板 (MovieHeroInfo)
        MovieHeroInfo {
            id: movieHeroInfo
            theme: homeView.theme
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(parent.width, Math.round(620 * homeView.theme.uiScale))
            visible: homeView.isMediaSelected && homeView.hasMovies
            opacity: (homeView.isMediaSelected && homeView.hasMovies) ? 1.0 : 0.0

            Behavior on opacity {
                NumberAnimation { duration: 200 }
            }

            title: homeView.currentMovie ? homeView.currentMovie.title : ""
            tag: homeView.currentMovie ? homeView.currentMovie.tag : ""
            meta: homeView.currentMovie ? homeView.currentMovie.meta : ""
            desc: homeView.currentMovie ? homeView.currentMovie.desc : ""
            accentColor: homeView.currentMovie ? homeView.currentMovie.accentColor : "#C79A7B"
            onDarkBackdrop: homeView.onDarkBackdrop

            carouselCount: homeMovieModel.count
            carouselIndex: homeView.currentMovieIndex
            carouselProgress: homeView.previewProgress

            onPlayRequested: {
                console.log("[HomeView] 用户点击播放当前预览影片: " + (homeView.currentMovie ? homeView.currentMovie.title : ""))
                homeView.openMediaRequested()
            }

            onBookmarkRequested: {
                if (!homeView.currentMovie || !homeView.currentMovie.movieId) {
                    NotificationCenter.showWarning("没有可收藏的媒体条目")
                    return
                }
                var added = false
                if (homeView.mediaService && homeView.mediaService.nativeEngine) {
                    added = homeView.mediaService.nativeEngine.toggleWatchlist(homeView.currentMovie.movieId)
                }
                NotificationCenter.showSuccess((added ? "已加入看单：《" : "已移出看单：《")
                                              + homeView.currentMovie.title + "》")
            }

            onCarouselItemClicked: function(idx) {
                homeView.noteUserActivity()
                homeView.switchToMovie(idx)
            }

            onCarouselMoveRequested: function(delta) {
                if (homeMovieModel.count <= 0) return
                homeView.noteUserActivity()
                var next = (homeView.currentMovieIndex + delta + homeMovieModel.count) % homeMovieModel.count
                homeView.switchToMovie(next)
                // 保持轮播条焦点，左右浏览时视觉焦点不跳回按钮
                Qt.callLater(function() {
                    if (homeView.isMediaSelected && homeView.movieHeroInfo.isCarouselFocused)
                        homeView.movieHeroInfo.forceCarouselFocus()
                })
            }

            onNavigateDown: {
                requestPageFocus(appDock)
            }

            onNavigateUp: {
                // 轮播条已是媒体看板最上层；优先进入正在播放胶囊，
                // 胶囊不可用时回退到右上角系统菜单，避免键盘路径焦点卡死。
                if (!homeView.focusMediaPill())
                    homeView.focusSystemEntry()
            }
        }

        // 5.1.1 媒体库为空时的真实空状态（不展示任何虚构影片）
        Column {
            visible: homeView.isMediaSelected && !homeView.hasMovies
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(parent.width, Math.round(620 * homeView.theme.uiScale))
            spacing: Math.round(12 * homeView.theme.uiScale)

            Text {
                text: "媒体库暂无影片"
                font.pixelSize: Math.round(34 * homeView.theme.uiScale)
                font.weight: Font.DemiBold
                font.family: homeView.theme.fontFamily
                color: homeView.onDarkBackdrop ? homeView.theme.textOnDark : homeView.theme.ink
            }
            Text {
                width: parent.width
                text: "连接 USB 或网络共享后自动扫描"
                wrapMode: Text.WordWrap
                font.pixelSize: Math.round(14 * homeView.theme.uiScale)
                font.family: homeView.theme.fontFamily
                color: homeView.onDarkBackdrop ? homeView.theme.textOnDarkSecondary : homeView.theme.inkSecondary
            }
        }

        // 5.2 选中其他常用应用时展示精简主标题看板 (TopShelf)
        TopShelf {
            id: topShelf
            theme: homeView.theme
            currentApp: homeView.currentApp
            onDarkBackdrop: homeView.onDarkBackdrop
            anchors.fill: parent
            visible: !homeView.isMediaSelected
            opacity: !homeView.isMediaSelected ? 1.0 : 0.0

            Behavior on opacity {
                NumberAnimation { duration: 200 }
            }
        }
    }

    // =========================================================================
    // 6. 全局通知：由 Main.qml 根层 NotificationOverlay 统一展示
    // =========================================================================
    function showToast(msg, level, timeout) {
        if (level === undefined)
            return NotificationCenter.showFromPage(msg, timeout)
        return NotificationCenter.show(msg, level, timeout)
    }
    Connections {
        target: homeView.appService
        function onAppStarted(appId, appName) {
            NotificationCenter.showSuccess(appName + " 已启动")
            homeView.appLaunched(appId, appName)
        }
        function onAppLaunchFailed(appId, errorMsg) {
            NotificationCenter.showError("启动失败：" + errorMsg)
        }
        function onAppExited(appId, exitCode) {
            NotificationCenter.showInfo(exitCode === 0 ? "应用已退出" : ("应用已退出（代码 " + exitCode + "）"))
            // 注意：全局焦点恢复由 Main.qml 统一协调管理，避免跨页面抢占竞争
        }
    }

    function captureFocusContext() {
        var section = "dock"
        var heroButton = 0

        if (topBar.isSystemFocused) {
            section = "topbarSystem"
        } else if (topBar.isPillFocused && topBar.mediaPillVisible) {
            section = "topbar"
        } else if (isMediaSelected) {
            if (movieHeroInfo.bookmarkButton && movieHeroInfo.bookmarkButton.activeFocus) {
                section = "mediaHero"
                heroButton = 1
            } else if (movieHeroInfo.isCarouselFocused) {
                section = "mediaHero"
                heroButton = -1
            } else if (movieHeroInfo.playButton && movieHeroInfo.playButton.activeFocus) {
                section = "mediaHero"
                heroButton = 0
            }
        }

        return {
            section: section,
            selectedIndex: selectedIndex,
            heroButton: heroButton,
            movieIndex: currentMovieIndex
        }
    }

    function restoreFocusContext(ctx) {
        if (!ctx) {
            focusDock()
            return
        }

        if (typeof ctx.selectedIndex === "number" && appModel && dockEntries &&
                ctx.selectedIndex >= 0 && ctx.selectedIndex < dockEntries.length) {
            selectedIndex = ctx.selectedIndex
        }

        if (typeof ctx.movieIndex === "number" && ctx.movieIndex >= 0 &&
                ctx.movieIndex < homeMovieModel.count) {
            currentMovieIndex = ctx.movieIndex
        }

        // 顶栏系统入口与播放胶囊是 Home 的持久焦点区，恢复时优先处理。
        if (ctx.section === "topbarSystem" || ctx.section === "topbarPower") {
            if (topBar.focusSystemEntry())
                return
        }
        if (ctx.section === "topbar") {
            if (focusMediaPill())
                return
            if (topBar.focusSystemEntry())
                return
        }

        if (isMediaSelected && hasMovies) {
            if (ctx.section === "mediaHero") {
                if (ctx.heroButton === -1 && movieHeroInfo.forceCarouselFocus())
                    return
                if (ctx.heroButton === 1)
                    movieHeroInfo.forceBookmarkFocus()
                else
                    movieHeroInfo.forcePlayFocus()
            } else {
                focusDock()
            }
            return
        }

        focusDock()
    }

    function focusDefaultFocus() {
        focusDock()
    }

    function focusMediaPill() {
        if (!homeView.visible || !topBar.mediaPillVisible)
            return false
        return topBar.focusMediaPill()
    }

    function focusSystemEntry() {
        if (!homeView.visible)
            return false
        return topBar.focusSystemEntry()
    }

    // 从内容区向上进入顶栏时的统一回退顺序：正在播放胶囊 → 设置。
    function focusTopBarFallback() {
        if (focusMediaPill())
            return true
        return focusSystemEntry()
    }

    readonly property bool isTopBarFocused: topBar.isPillFocused || topBar.isSystemFocused
    readonly property bool isSystemFocused: topBar.isSystemFocused
    readonly property bool isSystemLabelVisible: topBar.systemLabelVisible
    readonly property bool isMediaPillVisible: topBar.mediaPillVisible

    // 手柄 D-Pad 与键盘方向键共用同一套区域路由
    function handleDpadLeft() {
        if (topBar.isSystemFocused) {
            focusMediaPill()
            return
        }
        if (isTopBarFocused) return
        if (isMediaSelected && movieHeroInfo.isCarouselFocused) {
            movieHeroInfo.carouselMoveRequested(-1)
            return
        }
        if (isMediaSelected && movieHeroInfo.isHeroFocused) {
            movieHeroInfo.moveFocus(-1)
            return
        }
        if (!isDockFocused) focusDock()
        if (selectedIndex > 0) selectedIndex--
        else selectedIndex = dockEntries.length - 1
    }

    function handleDpadRight() {
        if (topBar.isPillFocused) {
            focusSystemEntry()
            return
        }
        if (isTopBarFocused) return
        if (isMediaSelected && movieHeroInfo.isCarouselFocused) {
            movieHeroInfo.carouselMoveRequested(1)
            return
        }
        if (isMediaSelected && movieHeroInfo.isHeroFocused) {
            movieHeroInfo.moveFocus(1)
            return
        }
        if (!isDockFocused) focusDock()
        if (selectedIndex < dockEntries.length - 1) selectedIndex++
        else selectedIndex = 0
    }

    function handleDpadUp() {
        if (isTopBarFocused) return
        if (isMediaSelected && movieHeroInfo.isCarouselFocused) {
            if (focusTopBarFallback())
                return
            return
        }
        if (isMediaSelected && movieHeroInfo.isHeroFocused) {
            if (movieHeroInfo.forceCarouselFocus())
                return
            if (focusTopBarFallback())
                return
            return
        }
        if (!isMediaSelected || !hasMovies) {
            focusTopBarFallback()
            return
        }
        focusHeroAction()
    }

    function handleDpadDown() {
        if (isTopBarFocused) {
            focusHeroAction()
            return
        }
        if (isMediaSelected && movieHeroInfo.isCarouselFocused) {
            movieHeroInfo.forcePlayFocus()
            return
        }
        focusDock()
    }

    function launchAppEntry(app) {
        if (!app) return
        if (app.appId === "apps") {
            homeView.openDrawerRequested()
        } else if (app.appId === "settings") {
            homeView.openSettingsRequested()
        } else if (app.appId === "media" && homeView.preferBuiltinSystemPages) {
            homeView.openMediaRequested()
        } else if (app.appId === "music" && homeView.preferBuiltinSystemPages) {
            homeView.openMusicRequested()
        } else if (app.appId === "files" && homeView.preferBuiltinSystemPages) {
            homeView.openFilesRequested()
        } else if (app.appId === "browser" && homeView.preferBuiltinBrowser) {
            homeView.showToast("正在打开浏览器…")
            homeView.browseRequested(homeView.defaultBrowserUrl)
        } else if (app.isPluginEntrypoint === true && homeView.systemService) {
            var res = homeView.systemService.invokePluginAction(String(app.pluginId || ""), String(app.pluginAction || "describe"), {})
            if (res && res.ok === true) {
                NotificationCenter.showSuccess(String(app.title || "插件") + " 已执行")
            } else {
                NotificationCenter.showError(String((res && res.message) || "插件扩展点调用失败"))
            }
        } else if (app.isRealApp && app.desktopFile) {
            homeView.showToast("正在启动 " + app.title + "...")
            homeView.appService.launch(app.appId, app.desktopFile, app.execCmd, app.title)
        } else {
            homeView.appLaunched(app.appId, app.title)
        }
    }

    // 提供外部直接调用气泡与焦点导航的接口
    function focusHeroAction() {
        if (isMediaSelected && hasMovies) {
            movieHeroInfo.forcePlayFocus()
        } else {
            requestPageFocus(appDock)
        }
    }

    // 身份切换后由 Main.qml 调用：清空上一位使用者的选中项与预览状态，
    // 回到 Dock 默认焦点，避免新身份继承旧身份的页面状态。
    function resetForProfileSwitch() {
        selectedIndex = 0
        currentMovieIndex = 0
        previewIdle = false
        if (videoSurfaceLoader.item) {
            videoSurfaceLoader.item.stopPlayback()
            videoSurfaceLoader.item.videoOpacity = 0.0
        }
        Qt.callLater(function() {
            if (homeView.visible)
                homeView.focusDefaultFocus()
        })
    }

    function focusDock() {
        requestPageFocus(appDock)
    }

    function activateCurrentApp() {
        var target = appEntryAt(selectedIndex) || currentApp
        launchAppEntry(target)
    }

    // 确认键统一入口：按当前焦点区域派发，避免顶部胶囊聚焦时误启动 Dock 应用。
    function activateFocusedControl() {
        if (topBar.isSystemFocused) {
            homeView.openSettingsRequested()
            return true
        }
        if (isTopBarFocused) {
            topBar.openPlayerRequested()
            return true
        }
        if (isHeroActionFocused) {
            triggerHeroAction()
            return true
        }
        if (isDockFocused) {
            activateCurrentApp()
            return true
        }
        focusDock()
        return false
    }

    function triggerHeroAction() {
        if (isMediaSelected && hasMovies) {
            if (movieHeroInfo.isCarouselFocused) {
                movieHeroInfo.forcePlayFocus()
                return
            }
            if (movieHeroInfo.focusedButtonIndex === 1) {
                movieHeroInfo.bookmarkRequested()
            } else {
                movieHeroInfo.playRequested()
            }
        }
    }

    readonly property bool isHeroActionFocused: isMediaSelected
                                                ? movieHeroInfo.isHeroFocused
                                                : false
    readonly property bool isDockFocused: appDock.activeFocus

    // 返回键统一由 Main.handleGlobalBack 路由（Home 内看板 → Dock）


    Component.onCompleted: {
        syncMovieModel()
        if (isMediaSelected)
            switchToMovie(0)
        Qt.callLater(homeView.flushWallpaperNotice)
    }
}
