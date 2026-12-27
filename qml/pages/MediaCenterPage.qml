import QtQuick
import "../theme"
import "../services"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 10-Foot 影视 (MediaCenterPage)
// 视觉语言：极简深色媒体库 · 大画幅横向卡片流 · 白色焦点描边 · 蓝色观看进度
// 说明：本次仅重构视觉样式，所有业务状态、播控接口、遥控器导航逻辑保持不变。
// =============================================================================

FocusScope {
    id: mediaCenterPage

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

    required property MediaService mediaService
    property ShellInterface shellInterface: null
    property var systemService: null
    property var currentTime: new Date()

    signal backRequested()
    signal toastRequested(string msg)


    // -------------------------------------------------------------------------
    // 极简影音调色板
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
    // 媒体承载底色的前景由 Theme 统一计算；不在页面里硬编码白色。
    readonly property color onMediaContent: theme.foregroundFor(theme.heroInk)
    readonly property color onMediaContentMuted: theme.foregroundFor(theme.heroInk, "secondary")
    readonly property color accentWarm: theme.accentWarm
    readonly property color paperHover: theme.paperHover
    readonly property color inkMuted: theme.inkMuted
    readonly property color paperSunken: theme.paperSunken
    readonly property color paperCard: theme.paperCard
    readonly property color paperElevated: theme.paperElevated

    // -------------------------------------------------------------------------
    // 空间焦点管理状态机 (保持原有交互接口)
    // "sidebar" (左侧导航) | "content" (海报/切片) | "infoModal" (详情弹窗)
    // -------------------------------------------------------------------------
    property string activeSection: "sidebar"
    property int selectedSidebarIndex: 0
    property int selectedItemIndex: 0
    property int selectedEpisodeIndex: 0
    property bool isInfoModalOpen: false

    // 底部控制器提示栏：影视页真实支持的操作。
    readonly property var actionBarActions: {
        if (isInfoModalOpen) {
            return [
                { id: "back", label: "关闭详情", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (isSubmenuOpen) {
            return [
                { id: "confirm", label: "应用筛选", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "关闭筛选", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        return [
            { id: "move", label: "移动", gamepad: "LS", remote: "DPAD", enabled: true },
            { id: "confirm", label: "播放 / 选择", gamepad: "A", remote: "OK", enabled: true },
            { id: "menu", label: "筛选", gamepad: "X", remote: "MENU", enabled: true },
            { id: "prevTab", label: "上一分类", gamepad: "LB", remote: "", enabled: true },
            { id: "nextTab", label: "下一分类", gamepad: "RB", remote: "", enabled: true },
            { id: "back", label: "返回", gamepad: "B", remote: "BACK", enabled: true }
        ]
    }

    // 左侧导航类目模型
    readonly property var sidebarItems: [
        { id: "movies",      title: "电影",     glyph: "film" },
        { id: "tvshows",     title: "剧集",     glyph: "tv" },
        { id: "in_progress", title: "继续观看", glyph: "clock" },
        { id: "top_rated",   title: "评分排序", glyph: "star" },
        { id: "sources",     title: "媒体来源", glyph: "folder" },
        { id: "settings",    title: "播放设置", glyph: "settings" }
    ]

    readonly property string activeCategoryTitle: sidebarItems[selectedSidebarIndex] ? sidebarItems[selectedSidebarIndex].title : "影视库"

    // -------------------------------------------------------------------------
    // 二级菜单 (弹窗)：每个一级分类的浏览 / 筛选 / 快捷操作
    // -------------------------------------------------------------------------
    readonly property var submenuConfig: [
        [
            { id: "all", label: "全部电影", desc: "完整电影媒体库" },
            { id: "high", label: "评分 8.5+", desc: "评分 8.5 以上" },
            { id: "recent", label: "最近上映", desc: "按发行年份从新到旧" }
        ],
        [
            { id: "all", label: "全部剧集", desc: "完整剧集与分集资源" },
            { id: "watching", label: "正在追", desc: "存在断点续播进度" },
            { id: "animation", label: "动画剧集", desc: "动画与番剧" },
            { id: "recent", label: "最近更新", desc: "按发行年份从新到旧" }
        ],
        [
            { id: "all", label: "全部记录", desc: "所有断点续播记录" },
            { id: "movies", label: "电影", desc: "仅显示电影记录" },
            { id: "tvshows", label: "剧集", desc: "仅显示剧集记录" },
            { id: "recent", label: "最近观看", desc: "按已观看时长排序" }
        ],
        [
            { id: "all", label: "评分排序", desc: "按真实评分从高到低" },
            { id: "top9", label: "9.0 分以上", desc: "评分不低于 9.0" },
            { id: "top85", label: "8.5 分以上", desc: "评分不低于 8.5" },
            { id: "top8", label: "8.0 分以上", desc: "评分不低于 8.0" }
        ],
        [
            { id: "all", label: "全部来源", desc: "显示所有媒体来源" },
            { id: "local", label: "本地硬盘", desc: "本机磁盘媒体目录" },
            { id: "usb", label: "USB 外接盘", desc: "移动硬盘与 U 盘" },
            { id: "nas", label: "NAS 共享", desc: "SMB / NFS 网络共享" }
        ],
        [
            { id: "overview", label: "播放与刮削", desc: "媒体中心播放与元数据选项" },
            { id: "scraper", label: "元数据来源", desc: "本地 NFO / 文件名" },
            { id: "hwdec", label: "GPU 硬件解码", desc: "mpv 硬解通道" },
            { id: "resume", label: "断点续播", desc: "观看进度记忆" },
            { id: "settings", label: "前往系统设置", desc: "打开媒体中心全局设置" }
        ]
    ]

    property bool isSubmenuOpen: false
    property int submenuIndex: 0
    property int activeSubmenuIndex: 0
    property string activeSourceFilter: "all"

    readonly property var currentSubmenuOptions: submenuConfig[selectedSidebarIndex] ? submenuConfig[selectedSidebarIndex] : []
    readonly property string activeSubmenuLabel: currentSubmenuOptions[activeSubmenuIndex]
        ? currentSubmenuOptions[activeSubmenuIndex].label : activeCategoryTitle
    readonly property bool submenuFilterActive: activeSubmenuIndex !== 0

    function sourceTypeOf(path) {
        var p = String(path || "")
        var sources = (mediaService && mediaService.scanSources) ? mediaService.scanSources : []
        for (var i = 0; i < sources.length; ++i) {
            var src = sources[i]
            if (src && src.path && p.indexOf(src.path) === 0)
                return String(src.type || "local")
        }
        if (p.indexOf("/media/") === 0 || p.indexOf("/run/media/") === 0) return "usb"
        if (p.indexOf("/mnt/nas") === 0 || p.indexOf("/media/nas") === 0) return "nas"
        return "local"
    }

    function sourceMatches(item) {
        if (activeSourceFilter === "all") return true
        return sourceTypeOf(item.filePath) === activeSourceFilter
    }

    // 动态根据左侧分类与真实来源过滤媒体库
    readonly property var baseCategoryMedia: {
        var all = ((mediaService && mediaService.mediaLibrary) ? mediaService.mediaLibrary : []).filter(sourceMatches)
        if (selectedSidebarIndex === 0) { // 电影
            return all.filter(function(item) { return item.type !== "tv" })
        } else if (selectedSidebarIndex === 1) { // 剧集
            return all.filter(function(item) { return item.type === "tv" })
        } else if (selectedSidebarIndex === 2) { // 继续观看 (有进度的项目)
            return all.filter(function(item) { return item.progressPercent > 0 })
        } else if (selectedSidebarIndex === 3) { // 豆瓣高分
            return all.slice().sort(function(a, b) {
                var ra = parseFloat(a.rating || "0")
                var rb = parseFloat(b.rating || "0")
                return rb - ra
            })
        }
        return all
    }

    readonly property var currentCategoryMedia: applySubmenuFilter(baseCategoryMedia)

    function applySubmenuFilter(list) {
        var result = list ? list.slice() : []
        if (selectedSidebarIndex > 3) return result

        var option = currentSubmenuOptions[activeSubmenuIndex]
        if (!option || option.id === "all") return result

        if (selectedSidebarIndex === 0) { // 电影
            if (option.id === "high") {
                return result.filter(function(item) { return (parseFloat(item.rating) || 0) >= 8.5 })
            }
            if (option.id === "recent") {
                return result.sort(function(a, b) {
                    return (parseInt(b.year) || 0) - (parseInt(a.year) || 0)
                })
            }
        } else if (selectedSidebarIndex === 1) { // 剧集
            if (option.id === "watching") {
                return result.filter(function(item) {
                    var progress = Number(item.progressPercent) || 0
                    return progress > 0 && progress < 100
                })
            }
            if (option.id === "animation") {
                return result.filter(function(item) {
                    var text = String(item.title || "") + " " + tagsText(item)
                    return text.indexOf("动画") >= 0 || text.indexOf("番剧") >= 0
                })
            }
            if (option.id === "recent") {
                return result.sort(function(a, b) {
                    return (parseInt(b.year) || 0) - (parseInt(a.year) || 0)
                })
            }
        } else if (selectedSidebarIndex === 2) { // 继续观看
            if (option.id === "movies") {
                return result.filter(function(item) { return item.type !== "tv" })
            }
            if (option.id === "tvshows") {
                return result.filter(function(item) { return item.type === "tv" })
            }
            if (option.id === "recent") {
                return result.sort(function(a, b) {
                    return watchedSecondsOf(b) - watchedSecondsOf(a)
                })
            }
        } else if (selectedSidebarIndex === 3) { // 评分排序
            var threshold = option.id === "top9" ? 9.0 : (option.id === "top85" ? 8.5 : (option.id === "top8" ? 8.0 : 0))
            return result.filter(function(item) { return (parseFloat(item.rating) || 0) >= threshold })
        }
        return result
    }

    onSelectedSidebarIndexChanged: {
        isSubmenuOpen = false
        submenuIndex = 0
        activeSubmenuIndex = 0
        activeSourceFilter = "all"
        selectedItemIndex = 0
        selectedEpisodeIndex = 0
        activeSection = "sidebar"
    }

    // 当前聚焦影片
    readonly property var currentSelectedMedia: {
        if (currentCategoryMedia && currentCategoryMedia.length > selectedItemIndex && selectedItemIndex >= 0) {
            return currentCategoryMedia[selectedItemIndex]
        }
        return (currentCategoryMedia && currentCategoryMedia.length > 0) ? currentCategoryMedia[0] : null
    }

    // 当前剧目分集切片
    readonly property var currentEpisodes: (currentSelectedMedia && currentSelectedMedia.episodes) ? currentSelectedMedia.episodes : []

    // -------------------------------------------------------------------------
    // 通用时间格式化 (用于继续观看卡片的时间码)
    // -------------------------------------------------------------------------
    function timecode(totalSeconds) {
        var s = Math.max(0, Math.round(Number(totalSeconds) || 0))
        var h = Math.floor(s / 3600)
        var m = Math.floor((s % 3600) / 60)
        var sec = s % 60
        var hh = (h < 10 ? "0" : "") + h
        var mm = (m < 10 ? "0" : "") + m
        var ss = (sec < 10 ? "0" : "") + sec
        return hh + ":" + mm + ":" + ss
    }

    function watchedSecondsOf(item) {
        if (!item) return 0
        if (item.watchedSec !== undefined && item.watchedSec !== null) return Number(item.watchedSec)
        var total = Number(item.durationSec) || 0
        return total * (Number(item.progressPercent) || 0) / 100.0
    }

    function formatRating(value) {
        var n = Number(value)
        if (isNaN(n)) return ""
        return n.toFixed(1)
    }

    function tagsText(item) {
        if (!item || item.tags === undefined || item.tags === null) return ""
        if (Array.isArray(item.tags)) return item.tags.join(" ")
        return String(item.tags)
    }

    // =========================================================================
    // 极简线性图标 (复用 components/LineGlyph)
    // =========================================================================
    component Glyph: LineGlyph {}

    // -------------------------------------------------------------------------
    // 1. 纯平面纸感背景（严格对齐 MusicPage，移除环境渐变）
    // -------------------------------------------------------------------------
    Rectangle {
        anchors.fill: parent
        color: mediaCenterPage.bgBase
    }

    // -------------------------------------------------------------------------
    // 2. 主布局：极简左侧导航 (248px) + 媒体库内容画布（严格对齐 MusicPage）
    // -------------------------------------------------------------------------
    Row {
        anchors.fill: parent

        // ---------------------------------------------------------------------
        // 2.1 左侧主导航
        // ---------------------------------------------------------------------
        Rectangle {
            id: sidebarPanel
            width: mediaCenterPage.theme.pageSidebarWidth
            height: parent.height
            color: mediaCenterPage.paperElevated

            Rectangle {
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 1
                color: mediaCenterPage.lineSubtle
            }

            // 品牌标识（纯文字，打开后名称旁不放任何图标）
            Item {
                id: brandBlock
                anchors.top: parent.top
                anchors.topMargin: mediaCenterPage.theme.pageSidebarPad
                anchors.left: parent.left
                anchors.leftMargin: mediaCenterPage.theme.pageSidebarPad
                anchors.right: parent.right
                anchors.rightMargin: mediaCenterPage.theme.pageSidebarPad
                height: mediaCenterPage.theme.scale.h(56)

                Column {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    Text {
                        text: "影视"
                        font.pixelSize: mediaCenterPage.theme.pageBrandTitleSize
                        font.weight: Font.DemiBold
                        font.family: mediaCenterPage.theme.fontFamily
                        color: mediaCenterPage.textPrimary
                    }
                    Text {
                        text: mediaCenterPage.mediaService.isScanning ? "正在刷新媒体库" : "媒体库已就绪"
                        font.pixelSize: mediaCenterPage.theme.scale.font(12)
                        font.family: mediaCenterPage.theme.fontFamily
                        color: mediaCenterPage.textMuted
                    }
                }
            }

            Rectangle {
                id: brandSep
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: mediaCenterPage.theme.pageSidebarPad
                anchors.rightMargin: mediaCenterPage.theme.pageSidebarPad
                anchors.top: brandBlock.bottom
                anchors.topMargin: mediaCenterPage.theme.scale.h(6)
                height: 1
                color: mediaCenterPage.lineSubtle
            }

            // 导航列表（统一复用 SidebarNavItem）
            Column {
                id: navColumn
                anchors.top: brandSep.bottom
                anchors.topMargin: mediaCenterPage.theme.scale.h(12)
                anchors.left: parent.left
                anchors.leftMargin: mediaCenterPage.theme.pageSidebarPad
                anchors.right: parent.right
                anchors.rightMargin: mediaCenterPage.theme.pageSidebarPad
                spacing: mediaCenterPage.theme.scale.h(6)

                Repeater {
                    model: mediaCenterPage.sidebarItems

                    SidebarNavItem {
                        required property var modelData
                        required property int index
                        theme: mediaCenterPage.theme
                        title: modelData.title
                        glyph: modelData.glyph
                        selected: mediaCenterPage.selectedSidebarIndex === index
                        focused: selected && mediaCenterPage.activeSection === "sidebar"
                        onActivated: {
                            mediaCenterPage.selectedSidebarIndex = index
                            mediaCenterPage.activeSection = "sidebar"
                            mediaCenterPage.selectedItemIndex = 0
                            mediaCenterPage.selectedEpisodeIndex = 0
                        }
                    }
                }

                Item { width: 1; height: mediaCenterPage.theme.scale.h(10) }

                PluginExtensionSlot {
                    width: parent.width
                    theme: mediaCenterPage.theme
                    systemService: mediaCenterPage.systemService
                    entrypointKind: "media_source"
                    displayMode: "sidebar"
                    sectionTitle: "扩展片源"
                    onToastRequested: function(msg) { mediaCenterPage.toastRequested(msg) }
                }
            }
        }

        // ---------------------------------------------------------------------
        // 2.2 右侧媒体库主画布
        // ---------------------------------------------------------------------
        Item {
            id: mainStage
            width: parent.width - sidebarPanel.width
            height: parent.height

            // A. 统一页面头部（复用 PageHeader，移除旧返回圆按钮与多余时钟）
            PageHeader {
                id: topStatusBar
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: mediaCenterPage.theme.pageContentPadH
                anchors.rightMargin: mediaCenterPage.theme.pageContentPadH
                theme: mediaCenterPage.theme
                title: mediaCenterPage.activeCategoryTitle
                subtitle: mediaCenterPage.mediaService.isScanning
                    ? "正在扫描媒体库…"
                    : ""

                trailing: Row {
                    spacing: mediaCenterPage.theme.scale.w(8)

                    PluginExtensionSlot {
                        theme: mediaCenterPage.theme
                        systemService: mediaCenterPage.systemService
                        entrypointKind: "video_action"
                        contextPayload: ({
                            category: mediaCenterPage.activeCategoryTitle,
                            selectedTitle: mediaCenterPage.currentSelectedMedia ? String(mediaCenterPage.currentSelectedMedia.title || "") : ""
                        })
                        displayMode: "pills"
                        onToastRequested: function(msg) { mediaCenterPage.toastRequested(msg) }
                    }

                    ActionPillButton {
                        theme: mediaCenterPage.theme
                        glyph: "sliders"
                        label: mediaCenterPage.submenuFilterActive ? mediaCenterPage.activeSubmenuLabel : "筛选"
                        active: mediaCenterPage.isSubmenuOpen || mediaCenterPage.submenuFilterActive
                        minWidth: mediaCenterPage.theme.scale.w(86)
                        onActivated: mediaCenterPage.handleButtonX()
                    }

                    ActionPillButton {
                        theme: mediaCenterPage.theme
                        glyph: "refresh"
                        label: mediaCenterPage.mediaService.isScanning ? "扫描中…" : "重新扫描"
                        minWidth: mediaCenterPage.theme.scale.w(104)
                        onActivated: {
                            mediaCenterPage.mediaService.scanAll()
                            mediaCenterPage.toastRequested("已发起媒体库刮削与扫描")
                        }
                    }
                }
            }

            // -----------------------------------------------------------------
            // B. 内容卡片区
            // -----------------------------------------------------------------
            Item {
                id: contentArea
                anchors.top: topStatusBar.bottom
                anchors.topMargin: mediaCenterPage.theme.scale.h(16)
                anchors.left: parent.left
                anchors.leftMargin: mediaCenterPage.theme.pageContentPadH
                anchors.right: parent.right
                anchors.rightMargin: mediaCenterPage.theme.pageContentPadH
                anchors.bottom: parent.bottom
                anchors.bottomMargin: mediaCenterPage.theme.scale.h(14)
                                       + (playerOsd.visible ? playerOsd.height + mediaCenterPage.theme.scale.h(14) : 0)

                // =============================================================
                // C.1 电影 / 评分排序：2:3 海报墙
                // =============================================================
                Item {
                    id: moviePosterView
                    anchors.fill: parent
                    visible: (selectedSidebarIndex === 0 || selectedSidebarIndex === 3)

                    Item {
                        id: posterHeader
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: mediaCenterPage.theme.scale.h(28)

                        Text {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: mediaCenterPage.activeSubmenuLabel
                            font.pixelSize: mediaCenterPage.theme.scale.font(18)
                            font.weight: Font.Bold
                            font.family: mediaCenterPage.theme.fontFamily
                            color: mediaCenterPage.textPrimary
                        }
                    }

                    ListView {
                        id: posterListView
                        anchors.top: posterHeader.bottom
                        anchors.topMargin: mediaCenterPage.theme.scale.h(18)
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        orientation: ListView.Horizontal
                        spacing: mediaCenterPage.theme.scale.w(22)
                        model: mediaCenterPage.currentCategoryMedia
                        currentIndex: mediaCenterPage.selectedItemIndex
                        boundsBehavior: Flickable.StopAtBounds
                        clip: false

                        onCurrentIndexChanged: {
                            if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
                        }

                        delegate: Item {
                            id: posterCard
                            width: mediaCenterPage.theme.scale.w(154)
                            height: mediaCenterPage.theme.scale.h(286)

                            required property var modelData
                            required property int index

                            readonly property bool isFocused: (mediaCenterPage.activeSection === "content" && mediaCenterPage.selectedItemIndex === index)
                            readonly property bool hovered: posterMouse.containsMouse
                            readonly property bool hasProgress: modelData.progressPercent > 0 && modelData.progressPercent < 100

                            z: isFocused ? 2 : (hovered ? 1 : 0)

                            Item {
                                id: posterVisual
                                width: parent.width
                                height: mediaCenterPage.theme.scale.h(238)
                                scale: posterCard.isFocused ? 1.045 : (posterCard.hovered ? 1.015 : 1.0)
                                transformOrigin: Item.Center

                                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: mediaCenterPage.theme.scale.w(12)
                                    color: mediaCenterPage.surface
                                    clip: true

                                    Image {
                                        anchors.fill: parent
                                        source: posterCard.modelData.poster
                                        sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                    }
                                    Text {
                                        visible: !posterCard.modelData.poster
                                        anchors.centerIn: parent
                                        text: "无海报"
                                        font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                        color: mediaCenterPage.textMuted
                                    }

                                    // 图片底部轻微压暗，保证角标可读
                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        height: parent.height * 0.28
                                        gradient: Gradient {
                                            orientation: Gradient.Vertical
                                            GradientStop { position: 0.0; color: "transparent" }
                                            GradientStop { position: 1.0; color: "#99000000" }
                                        }
                                    }

                                    // 评分角标
                                    Rectangle {
                                        anchors.top: parent.top
                                        anchors.right: parent.right
                                        anchors.topMargin: mediaCenterPage.theme.scale.h(9)
                                        anchors.rightMargin: mediaCenterPage.theme.scale.w(9)
                                        height: mediaCenterPage.theme.scale.h(22)
                                        width: posterRating.implicitWidth + mediaCenterPage.theme.scale.w(14)
                                        radius: height / 2
                                        color: Qt.rgba(0.02, 0.02, 0.03, 0.62)
                                        visible: posterCard.modelData.rating !== undefined
                                                 && posterCard.modelData.rating !== null
                                                 && posterCard.modelData.rating > 0

                                        Row {
                                            id: posterRating
                                            anchors.centerIn: parent
                                            spacing: mediaCenterPage.theme.scale.w(3)

                                            Glyph {
                                                kind: "star"
                                                width: mediaCenterPage.theme.scale.w(11)
                                                height: mediaCenterPage.theme.scale.w(11)
                                                stroke: mediaCenterPage.gold
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            Text {
                                                text: (posterCard.modelData.rating !== undefined ? mediaCenterPage.formatRating(posterCard.modelData.rating) : "")
                                                font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                                font.weight: Font.DemiBold
                                                color: mediaCenterPage.gold
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }
                                    }

                                    // 底部蓝色观看进度
                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        height: mediaCenterPage.theme.scale.h(3)
                                        color: mediaCenterPage.textMuted
                                        visible: posterCard.hasProgress

                                        Rectangle {
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.bottom: parent.bottom
                                            width: parent.width * (posterCard.modelData.progressPercent / 100.0)
                                            color: mediaCenterPage.progressBlue
                                        }
                                    }

                                    // 焦点播放提示
                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: mediaCenterPage.theme.scale.w(46)
                                        height: mediaCenterPage.theme.scale.w(46)
                                        radius: width / 2
                                        color: Qt.rgba(0.02, 0.02, 0.03, 0.68)
                                        border.color: Qt.rgba(1, 1, 1, 0.8)
                                        border.width: 1.2
                                        opacity: posterCard.isFocused ? 1.0 : 0.0
                                        scale: posterCard.isFocused ? 1.0 : 0.82
                                        visible: opacity > 0.01

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                        Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                                        Glyph {
                                            anchors.centerIn: parent
                                            width: mediaCenterPage.theme.scale.w(15)
                                            height: mediaCenterPage.theme.scale.w(15)
                                            kind: "play"
                                            stroke: "#FFFFFF"
                                        }
                                    }
                                }

                                // 白色焦点描边
                                Rectangle {
                                    anchors.fill: parent
                                    radius: mediaCenterPage.theme.scale.w(12)
                                    color: "transparent"
                                    border.color: mediaCenterPage.onMediaContent
                                    border.width: mediaCenterPage.theme.scale.w(2.5)
                                    visible: posterCard.isFocused
                                }

                                // 柔和外发光
                                Rectangle {
                                    anchors.fill: parent
                                    anchors.margins: mediaCenterPage.theme.scale.w(-3)
                                    radius: mediaCenterPage.theme.scale.w(15)
                                    color: "transparent"
                                    border.color: Qt.rgba(0.97, 0.95, 0.91, 0.16)
                                    border.width: mediaCenterPage.theme.scale.w(4)
                                    visible: posterCard.isFocused
                                }

                                MouseArea {
                                    id: posterMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        mediaCenterPage.selectedItemIndex = posterCard.index
                                        mediaCenterPage.activeSection = "content"
                                        mediaCenterPage.mediaService.playMedia(posterCard.modelData)
                                    }
                                }
                            }

                            // 卡片下方标题 / 年份
                            Column {
                                anchors.top: posterVisual.bottom
                                anchors.topMargin: mediaCenterPage.theme.scale.h(14)
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: mediaCenterPage.theme.scale.h(3)

                                Text {
                                    text: posterCard.modelData.title
                                    width: parent.width
                                    font.pixelSize: mediaCenterPage.theme.scale.font(13)
                                    font.weight: Font.DemiBold
                                    font.family: mediaCenterPage.theme.fontFamily
                                    color: posterCard.isFocused ? mediaCenterPage.textPrimary : mediaCenterPage.textSecondary
                                    elide: Text.ElideRight
                                }

                                Text {
                                    visible: text.length > 0
                                    text: posterCard.modelData.year || ""
                                    width: parent.width
                                    font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                    color: mediaCenterPage.textMuted
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    // 空状态（复用 AetherisEmptyState，支持操作与重新扫描）
                    AetherisEmptyState {
                        anchors.fill: parent
                        visible: mediaCenterPage.currentCategoryMedia.length === 0
                        theme: mediaCenterPage.theme
                        glyph: "film"
                        title: "媒体库暂无影片"
                        description: "添加媒体目录后重新扫描"
                        primaryActionLabel: "重新扫描"
                        onPrimaryActionTriggered: {
                            mediaCenterPage.mediaService.scanAll()
                            mediaCenterPage.toastRequested("已发起媒体库刮削与扫描")
                        }
                    }
                }

                // =============================================================
                // C.2 剧集：16:9 分集卡片
                // =============================================================
                Item {
                    id: tvEpisodesView
                    anchors.fill: parent
                    visible: (selectedSidebarIndex === 1)

                    Item {
                        id: episodeHeader
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: mediaCenterPage.theme.scale.h(28)

                        Text {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: (mediaCenterPage.currentSelectedMedia ? mediaCenterPage.currentSelectedMedia.title : "剧集")
                                  + " · " + mediaCenterPage.activeSubmenuLabel
                            font.pixelSize: mediaCenterPage.theme.scale.font(18)
                            font.weight: Font.Bold
                            font.family: mediaCenterPage.theme.fontFamily
                            color: mediaCenterPage.textPrimary
                            width: parent.width * 0.7
                            elide: Text.ElideRight
                        }

                        Text {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: mediaCenterPage.currentEpisodes.length + " 集"
                            font.pixelSize: mediaCenterPage.theme.scale.font(12)
                            color: mediaCenterPage.textMuted
                        }
                    }

                    ListView {
                        id: episodeListView
                        anchors.top: episodeHeader.bottom
                        anchors.topMargin: mediaCenterPage.theme.scale.h(18)
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        orientation: ListView.Horizontal
                        spacing: mediaCenterPage.theme.scale.w(22)
                        model: mediaCenterPage.currentEpisodes
                        currentIndex: mediaCenterPage.selectedEpisodeIndex
                        boundsBehavior: Flickable.StopAtBounds
                        clip: false

                        onCurrentIndexChanged: {
                            if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
                        }

                        delegate: Item {
                            id: epCard
                            width: mediaCenterPage.theme.scale.w(300)
                            height: mediaCenterPage.theme.scale.h(202)

                            required property var modelData
                            required property int index

                            readonly property bool isFocused: (mediaCenterPage.activeSection === "content" && mediaCenterPage.selectedEpisodeIndex === index)
                            readonly property bool hovered: epMouse.containsMouse

                            z: isFocused ? 2 : (hovered ? 1 : 0)

                            Item {
                                id: epVisual
                                width: parent.width
                                height: mediaCenterPage.theme.scale.h(169)
                                scale: epCard.isFocused ? 1.04 : (epCard.hovered ? 1.012 : 1.0)
                                transformOrigin: Item.Center

                                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: mediaCenterPage.theme.scale.w(12)
                                    color: mediaCenterPage.surface
                                    clip: true

                                    Image {
                                        anchors.fill: parent
                                        source: epCard.modelData.still || Qt.resolvedUrl("../../assets/wallpapers/default_wallpaper.jpg")
                                        sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                    }

                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        height: parent.height * 0.45
                                        gradient: Gradient {
                                            orientation: Gradient.Vertical
                                            GradientStop { position: 0.0; color: "transparent" }
                                            GradientStop { position: 1.0; color: "#99000000" }
                                        }
                                    }

                                    // 集数角标
                                    Rectangle {
                                        anchors.top: parent.top
                                        anchors.left: parent.left
                                        anchors.topMargin: mediaCenterPage.theme.scale.h(9)
                                        anchors.leftMargin: mediaCenterPage.theme.scale.w(9)
                                        height: mediaCenterPage.theme.scale.h(22)
                                        width: epBadge.implicitWidth + mediaCenterPage.theme.scale.w(14)
                                        radius: height / 2
                                        color: Qt.rgba(0.02, 0.02, 0.03, 0.64)

                                        Text {
                                            id: epBadge
                                            anchors.centerIn: parent
                                            text: "EP " + (epCard.index + 1)
                                            font.pixelSize: mediaCenterPage.theme.scale.font(9.5)
                                            font.weight: Font.Bold
                                            font.letterSpacing: 0.5
                                            color: mediaCenterPage.textPrimary
                                        }
                                    }

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: mediaCenterPage.theme.scale.w(44)
                                        height: mediaCenterPage.theme.scale.w(44)
                                        radius: width / 2
                                        color: Qt.rgba(0.02, 0.02, 0.03, 0.66)
                                        border.color: Qt.rgba(1, 1, 1, 0.8)
                                        border.width: 1.2
                                        opacity: epCard.isFocused ? 1.0 : 0.0
                                        visible: opacity > 0.01

                                        Behavior on opacity { NumberAnimation { duration: 150 } }

                                        Glyph {
                                            anchors.centerIn: parent
                                            width: mediaCenterPage.theme.scale.w(14)
                                            height: mediaCenterPage.theme.scale.w(14)
                                            kind: "play"
                                            stroke: "#FFFFFF"
                                        }
                                    }
                                }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: mediaCenterPage.theme.scale.w(12)
                                    color: "transparent"
                                    border.color: mediaCenterPage.onMediaContent
                                    border.width: mediaCenterPage.theme.scale.w(2.5)
                                    visible: epCard.isFocused
                                }

                                MouseArea {
                                    id: epMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        mediaCenterPage.selectedEpisodeIndex = epCard.index
                                        mediaCenterPage.activeSection = "content"
                                        mediaCenterPage.mediaService.playEpisode(mediaCenterPage.currentSelectedMedia, epCard.modelData)
                                    }
                                }
                            }

                            Column {
                                anchors.top: epVisual.bottom
                                anchors.topMargin: mediaCenterPage.theme.scale.h(12)
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: mediaCenterPage.theme.scale.h(3)

                                Text {
                                    text: epCard.modelData.title
                                    width: parent.width
                                    font.pixelSize: mediaCenterPage.theme.scale.font(12.5)
                                    font.weight: Font.DemiBold
                                    font.family: mediaCenterPage.theme.fontFamily
                                    color: epCard.isFocused ? mediaCenterPage.textPrimary : mediaCenterPage.textSecondary
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    AetherisEmptyState {
                        anchors.fill: parent
                        visible: mediaCenterPage.currentEpisodes.length === 0
                        theme: mediaCenterPage.theme
                        glyph: "tv"
                        title: "暂无可播放的分集"
                        description: ""
                    }
                }

                // =============================================================
                // C.3 继续观看：16:9 横向历史卡片
                // =============================================================
                Item {
                    id: continueWatchingView
                    anchors.fill: parent
                    visible: (selectedSidebarIndex === 2)

                    Item {
                        id: continueHeader
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: mediaCenterPage.theme.scale.h(28)

                        Text {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: "继续观看 · " + mediaCenterPage.activeSubmenuLabel
                            font.pixelSize: mediaCenterPage.theme.scale.font(18)
                            font.weight: Font.Bold
                            font.family: mediaCenterPage.theme.fontFamily
                            color: mediaCenterPage.textPrimary
                        }

                        Text {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: "观看进度已自动同步 · 共 " + mediaCenterPage.currentCategoryMedia.length + " 部"
                            font.pixelSize: mediaCenterPage.theme.scale.font(12)
                            color: mediaCenterPage.textMuted
                        }
                    }

                    ListView {
                        id: continueListView
                        anchors.top: continueHeader.bottom
                        anchors.topMargin: mediaCenterPage.theme.scale.h(18)
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        orientation: ListView.Horizontal
                        spacing: mediaCenterPage.theme.scale.w(22)
                        model: mediaCenterPage.currentCategoryMedia
                        currentIndex: mediaCenterPage.selectedItemIndex
                        boundsBehavior: Flickable.StopAtBounds
                        clip: false

                        onCurrentIndexChanged: {
                            if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
                        }

                        delegate: Item {
                            id: inprogCard
                            width: mediaCenterPage.theme.scale.w(300)
                            height: mediaCenterPage.theme.scale.h(231)

                            required property var modelData
                            required property int index

                            readonly property bool isFocused: (mediaCenterPage.activeSection === "content" && mediaCenterPage.selectedItemIndex === index)
                            readonly property bool hovered: inprogMouse.containsMouse

                            z: isFocused ? 2 : (hovered ? 1 : 0)

                            Item {
                                id: inprogVisual
                                width: parent.width
                                height: mediaCenterPage.theme.scale.h(169)
                                scale: inprogCard.isFocused ? 1.04 : (inprogCard.hovered ? 1.012 : 1.0)
                                transformOrigin: Item.Center

                                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: mediaCenterPage.theme.scale.w(12)
                                    color: mediaCenterPage.surface
                                    clip: true

                                    Image {
                                        anchors.fill: parent
                                        source: inprogCard.modelData.backdrop || inprogCard.modelData.poster
                                        sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                    }

                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        height: parent.height * 0.5
                                        gradient: Gradient {
                                            orientation: Gradient.Vertical
                                            GradientStop { position: 0.0; color: "transparent" }
                                            GradientStop { position: 1.0; color: "#B3000000" }
                                        }
                                    }

                                    // 时间码角标 (与网易爆米花一致的观看时间显示)
                                    Rectangle {
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        anchors.rightMargin: mediaCenterPage.theme.scale.w(9)
                                        anchors.bottomMargin: mediaCenterPage.theme.scale.h(9)
                                        height: mediaCenterPage.theme.scale.h(24)
                                        width: inprogTime.implicitWidth + mediaCenterPage.theme.scale.w(14)
                                        radius: height / 2
                                        color: Qt.rgba(0.02, 0.02, 0.03, 0.66)

                                        Text {
                                            id: inprogTime
                                            anchors.centerIn: parent
                                            text: mediaCenterPage.timecode(mediaCenterPage.watchedSecondsOf(inprogCard.modelData))
                                                  + " / "
                                                  + mediaCenterPage.timecode(inprogCard.modelData.durationSec)
                                            font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                            font.weight: Font.DemiBold
                                            color: mediaCenterPage.textPrimary
                                        }
                                    }

                                    // 底部蓝色进度
                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        height: mediaCenterPage.theme.scale.h(3)
                                        color: mediaCenterPage.textMuted

                                        Rectangle {
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.bottom: parent.bottom
                                            width: parent.width * Math.min(1.0, (inprogCard.modelData.progressPercent || 0) / 100.0)
                                            color: mediaCenterPage.progressBlue
                                        }
                                    }

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: mediaCenterPage.theme.scale.w(46)
                                        height: mediaCenterPage.theme.scale.w(46)
                                        radius: width / 2
                                        color: Qt.rgba(0.02, 0.02, 0.03, 0.68)
                                        border.color: Qt.rgba(1, 1, 1, 0.85)
                                        border.width: 1.2
                                        opacity: inprogCard.isFocused ? 1.0 : 0.0
                                        visible: opacity > 0.01

                                        Behavior on opacity { NumberAnimation { duration: 150 } }

                                        Glyph {
                                            anchors.centerIn: parent
                                            width: mediaCenterPage.theme.scale.w(15)
                                            height: mediaCenterPage.theme.scale.w(15)
                                            kind: "play"
                                            stroke: "#FFFFFF"
                                        }
                                    }
                                }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: mediaCenterPage.theme.scale.w(12)
                                    color: "transparent"
                                    border.color: mediaCenterPage.onMediaContent
                                    border.width: mediaCenterPage.theme.scale.w(2.5)
                                    visible: inprogCard.isFocused
                                }

                                MouseArea {
                                    id: inprogMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        mediaCenterPage.selectedItemIndex = inprogCard.index
                                        mediaCenterPage.activeSection = "content"
                                        mediaCenterPage.mediaService.playMedia(inprogCard.modelData)
                                    }
                                }
                            }

                            Column {
                                anchors.top: inprogVisual.bottom
                                anchors.topMargin: mediaCenterPage.theme.scale.h(12)
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: mediaCenterPage.theme.scale.h(3)

                                Text {
                                    text: inprogCard.modelData.title
                                    width: parent.width
                                    font.pixelSize: mediaCenterPage.theme.scale.font(13)
                                    font.weight: Font.DemiBold
                                    font.family: mediaCenterPage.theme.fontFamily
                                    color: inprogCard.isFocused ? mediaCenterPage.textPrimary : mediaCenterPage.textSecondary
                                    elide: Text.ElideRight
                                }

                                Text {
                                    text: "继续观看 · " + (inprogCard.modelData.progressPercent || 0) + "%"
                                    width: parent.width
                                    font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                    color: mediaCenterPage.textMuted
                                }
                            }
                        }
                    }

                    AetherisEmptyState {
                        anchors.fill: parent
                        visible: mediaCenterPage.currentCategoryMedia.length === 0
                        theme: mediaCenterPage.theme
                        glyph: "clock"
                        title: "暂无观看记录"
                        description: ""
                    }
                }

                // =============================================================
                // C.4 媒体来源
                // =============================================================
                Item {
                    id: storageSourcesView
                    anchors.fill: parent
                    visible: (selectedSidebarIndex === 4)

                    Item {
                        id: sourcesHeader
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: mediaCenterPage.theme.scale.h(34)

                        Column {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: mediaCenterPage.theme.scale.h(3)

                            Text {
                                text: "存储与网络"
                                font.pixelSize: mediaCenterPage.theme.scale.font(18)
                                font.weight: Font.Bold
                                font.family: mediaCenterPage.theme.fontFamily
                                color: mediaCenterPage.textPrimary
                            }

                        }

                        Rectangle {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: rescanLabel.implicitWidth + mediaCenterPage.theme.scale.w(30)
                            height: mediaCenterPage.theme.scale.h(34)
                            radius: height / 2
                            color: rescanMouse.containsMouse ? Qt.rgba(0.18, 0.16, 0.14, 0.10) : Qt.rgba(0.18, 0.16, 0.14, 0.05)
                            border.color: mediaCenterPage.lineSubtle
                            border.width: 1

                            Behavior on color { ColorAnimation { duration: 140 } }

                            Text {
                                id: rescanLabel
                                anchors.centerIn: parent
                                text: "重新扫描全部来源"
                                font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                color: mediaCenterPage.textSecondary
                            }

                            MouseArea {
                                id: rescanMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    mediaCenterPage.mediaService.scanAll()
                                    mediaCenterPage.toastRequested("已发起全部媒体来源扫描")
                                }
                            }
                        }
                    }

                    Row {
                        id: sourcesRow
                        anchors.top: sourcesHeader.bottom
                        anchors.topMargin: mediaCenterPage.theme.scale.h(22)
                        anchors.left: parent.left
                        anchors.right: parent.right
                        spacing: mediaCenterPage.theme.scale.w(20)

                        // 本地硬盘
                        Rectangle {
                            width: (sourcesRow.width - sourcesRow.spacing * 2) / 3
                            height: mediaCenterPage.theme.scale.h(196)
                            radius: mediaCenterPage.theme.scale.w(16)
                            color: mediaCenterPage.surface
                            opacity: mediaCenterPage.activeSourceFilter === "all" ||
                                     mediaCenterPage.activeSourceFilter === "local" ? 1.0 : 0.42
                            border.color: mediaCenterPage.activeSourceFilter === "local"
                                          ? mediaCenterPage.focusWhite : mediaCenterPage.lineSubtle
                            border.width: mediaCenterPage.activeSourceFilter === "local" ? 2 : 1

                            Behavior on opacity { NumberAnimation { duration: 160 } }
                            Behavior on border.color { ColorAnimation { duration: 160 } }

                            Column {
                                anchors.fill: parent
                                anchors.margins: mediaCenterPage.theme.scale.w(22)
                                spacing: mediaCenterPage.theme.scale.h(10)

                                Row {
                                    spacing: mediaCenterPage.theme.scale.w(12)

                                    Rectangle {
                                        width: mediaCenterPage.theme.scale.w(38)
                                        height: mediaCenterPage.theme.scale.w(38)
                                        radius: mediaCenterPage.theme.scale.w(11)
                                        color: Qt.rgba(0.18, 0.16, 0.14, 0.06)

                                        Glyph {
                                            anchors.centerIn: parent
                                            width: mediaCenterPage.theme.scale.w(18)
                                            height: mediaCenterPage.theme.scale.w(18)
                                            kind: "server"
                                            stroke: mediaCenterPage.textPrimary
                                        }
                                    }

                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 2

                                        Text {
                                            text: "本地硬盘"
                                            font.pixelSize: mediaCenterPage.theme.scale.font(14)
                                            font.weight: Font.DemiBold
                                            color: mediaCenterPage.textPrimary
                                        }

                                        Text {
                                            text: mediaCenterPage.mediaService
                                                  && mediaCenterPage.mediaService.scanSources
                                                  && mediaCenterPage.mediaService.scanSources.length > 0
                                                ? (mediaCenterPage.mediaService.scanSources[0].path
                                                   || mediaCenterPage.mediaService.scanSources[0].name
                                                   || "本地媒体目录")
                                                : "本地媒体目录"
                                            font.pixelSize: mediaCenterPage.theme.scale.font(9.5)
                                            color: mediaCenterPage.textMuted
                                        }
                                    }
                                }

                                Item { width: 1; height: mediaCenterPage.theme.scale.h(2) }

                                Row {
                                    spacing: mediaCenterPage.theme.scale.w(7)

                                    Rectangle {
                                        width: 6; height: 6; radius: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: "#4ADE80"
                                    }

                                    Text {
                                        text: (mediaCenterPage.mediaService && mediaCenterPage.mediaService.mediaLibrary
                                                     && mediaCenterPage.mediaService.mediaLibrary.length > 0)
                                                ? "已索引" : "暂无媒体"
                                        font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                        color: mediaCenterPage.textSecondary
                                    }
                                }

                                Text {
                                    text: "共索引 " + (mediaCenterPage.mediaService && mediaCenterPage.mediaService.mediaLibrary
                                                              ? mediaCenterPage.mediaService.mediaLibrary.length : 0) + " 部媒体"
                                    font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                    color: mediaCenterPage.textMuted
                                }

                                Text {
                                    text: "本地文件 · 未启用虚构片单"
                                    font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                    color: mediaCenterPage.textMuted
                                }
                            }
                        }

                        // USB 外接盘
                        Rectangle {
                            width: (sourcesRow.width - sourcesRow.spacing * 2) / 3
                            height: mediaCenterPage.theme.scale.h(196)
                            radius: mediaCenterPage.theme.scale.w(16)
                            color: mediaCenterPage.surface
                            opacity: mediaCenterPage.activeSourceFilter === "all" ||
                                     mediaCenterPage.activeSourceFilter === "usb" ? 1.0 : 0.42
                            border.color: mediaCenterPage.activeSourceFilter === "usb"
                                          ? mediaCenterPage.focusWhite : mediaCenterPage.lineSubtle
                            border.width: mediaCenterPage.activeSourceFilter === "usb" ? 2 : 1

                            Behavior on opacity { NumberAnimation { duration: 160 } }
                            Behavior on border.color { ColorAnimation { duration: 160 } }

                            Column {
                                anchors.fill: parent
                                anchors.margins: mediaCenterPage.theme.scale.w(22)
                                spacing: mediaCenterPage.theme.scale.h(10)

                                Row {
                                    spacing: mediaCenterPage.theme.scale.w(12)

                                    Rectangle {
                                        width: mediaCenterPage.theme.scale.w(38)
                                        height: mediaCenterPage.theme.scale.w(38)
                                        radius: mediaCenterPage.theme.scale.w(11)
                                        color: Qt.rgba(0.18, 0.16, 0.14, 0.06)

                                        Glyph {
                                            anchors.centerIn: parent
                                            width: mediaCenterPage.theme.scale.w(18)
                                            height: mediaCenterPage.theme.scale.w(18)
                                            kind: "usb"
                                            stroke: mediaCenterPage.textPrimary
                                        }
                                    }

                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 2

                                        Text {
                                            text: "USB 外接盘"
                                            font.pixelSize: mediaCenterPage.theme.scale.font(14)
                                            font.weight: Font.DemiBold
                                            color: mediaCenterPage.textPrimary
                                        }

                                        Text {
                                            text: "/media/..."
                                            font.pixelSize: mediaCenterPage.theme.scale.font(9.5)
                                            color: mediaCenterPage.textMuted
                                        }
                                    }
                                }

                                Item { width: 1; height: mediaCenterPage.theme.scale.h(2) }

                                Row {
                                    spacing: mediaCenterPage.theme.scale.w(7)

                                    Rectangle {
                                        width: 6; height: 6; radius: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: mediaCenterPage.progressBlue
                                    }

                                    Text {
                                        text: "即插即用监听中"
                                        font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                        color: mediaCenterPage.textSecondary
                                    }
                                }

                                Text {
                                    text: "NTFS · exFAT · ext4"
                                    font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                    color: mediaCenterPage.textMuted
                                }

                                Text {
                                    text: "插入后自动刮削封面"
                                    font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                    color: mediaCenterPage.textMuted
                                }
                            }
                        }

                        // NAS
                        Rectangle {
                            width: (sourcesRow.width - sourcesRow.spacing * 2) / 3
                            height: mediaCenterPage.theme.scale.h(196)
                            radius: mediaCenterPage.theme.scale.w(16)
                            color: mediaCenterPage.surface
                            opacity: mediaCenterPage.activeSourceFilter === "all" ||
                                     mediaCenterPage.activeSourceFilter === "nas" ? 1.0 : 0.42
                            border.color: mediaCenterPage.activeSourceFilter === "nas"
                                          ? mediaCenterPage.focusWhite : mediaCenterPage.lineSubtle
                            border.width: mediaCenterPage.activeSourceFilter === "nas" ? 2 : 1

                            Behavior on opacity { NumberAnimation { duration: 160 } }
                            Behavior on border.color { ColorAnimation { duration: 160 } }

                            Column {
                                anchors.fill: parent
                                anchors.margins: mediaCenterPage.theme.scale.w(22)
                                spacing: mediaCenterPage.theme.scale.h(10)

                                Row {
                                    spacing: mediaCenterPage.theme.scale.w(12)

                                    Rectangle {
                                        width: mediaCenterPage.theme.scale.w(38)
                                        height: mediaCenterPage.theme.scale.w(38)
                                        radius: mediaCenterPage.theme.scale.w(11)
                                        color: Qt.rgba(0.18, 0.16, 0.14, 0.06)

                                        Glyph {
                                            anchors.centerIn: parent
                                            width: mediaCenterPage.theme.scale.w(18)
                                            height: mediaCenterPage.theme.scale.w(18)
                                            kind: "folder"
                                            stroke: mediaCenterPage.textPrimary
                                        }
                                    }

                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 2

                                        Text {
                                            text: "网络共享"
                                            font.pixelSize: mediaCenterPage.theme.scale.font(14)
                                            font.weight: Font.DemiBold
                                            color: mediaCenterPage.textPrimary
                                        }

                                        Text {
                                            text: "尚未添加媒体来源"
                                            font.pixelSize: mediaCenterPage.theme.scale.font(9.5)
                                            color: mediaCenterPage.textMuted
                                        }
                                    }
                                }

                                Item { width: 1; height: mediaCenterPage.theme.scale.h(2) }

                                Row {
                                    spacing: mediaCenterPage.theme.scale.w(7)

                                    Rectangle {
                                        width: 6; height: 6; radius: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: "#4ADE80"
                                    }

                                    Text {
                                        text: "需在文件管理器中挂载"
                                        font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                        color: mediaCenterPage.textSecondary
                                    }
                                }

                                Text {
                                    text: "未连接"
                                    font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                    color: mediaCenterPage.textMuted
                                }

                                Text {
                                    text: "挂载后自动扫描"
                                    font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                    color: mediaCenterPage.textMuted
                                }
                            }
                        }
                    }
                }

                // =============================================================
                // C.5 播放设置
                // =============================================================
                Item {
                    id: settingsGuidanceView
                    anchors.fill: parent
                    visible: (selectedSidebarIndex === 5)

                    Column {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        spacing: mediaCenterPage.theme.scale.h(18)

                        Column {
                            spacing: mediaCenterPage.theme.scale.h(4)

                            Text {
                                text: "播放与刮削"
                                font.pixelSize: mediaCenterPage.theme.scale.font(18)
                                font.weight: Font.Bold
                                font.family: mediaCenterPage.theme.fontFamily
                                color: mediaCenterPage.textPrimary
                            }

                        }

                        Rectangle {
                            width: parent.width
                            height: mediaCenterPage.theme.scale.h(258)
                            radius: mediaCenterPage.theme.scale.w(18)
                            color: mediaCenterPage.surface
                            border.color: mediaCenterPage.lineSubtle
                            border.width: 1

                            Column {
                                anchors.fill: parent
                                anchors.margins: mediaCenterPage.theme.scale.w(28)
                                spacing: mediaCenterPage.theme.scale.h(14)

                                Row {
                                    spacing: mediaCenterPage.theme.scale.w(12)

                                    Rectangle {
                                        width: mediaCenterPage.theme.scale.w(42)
                                        height: mediaCenterPage.theme.scale.w(42)
                                        radius: mediaCenterPage.theme.scale.w(12)
                                        color: Qt.rgba(0.18, 0.16, 0.14, 0.06)

                                        Glyph {
                                            anchors.centerIn: parent
                                            width: mediaCenterPage.theme.scale.w(20)
                                            height: mediaCenterPage.theme.scale.w(20)
                                            kind: "settings"
                                            stroke: mediaCenterPage.textPrimary
                                        }
                                    }

                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 3

                                        Text {
                                            text: "媒体中心设置"
                                            font.pixelSize: mediaCenterPage.theme.scale.font(16)
                                            font.weight: Font.DemiBold
                                            color: mediaCenterPage.textPrimary
                                        }

                                        Text {
                                            text: "系统设置 → 应用 → 媒体中心"
                                            font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                            color: mediaCenterPage.textMuted
                                        }
                                    }
                                }


                                Row {
                                    spacing: mediaCenterPage.theme.scale.w(12)

                                    Rectangle {
                                        width: mediaCenterPage.theme.scale.w(160)
                                        height: mediaCenterPage.theme.scale.h(58)
                                        radius: mediaCenterPage.theme.scale.w(12)
                                        color: Qt.rgba(0.18, 0.16, 0.14, 0.04)
                                        border.color: Qt.rgba(0.18, 0.16, 0.14, 0.06)
                                        border.width: 1

                                        Column {
                                            anchors.centerIn: parent
                                            spacing: 3

                                            Text {
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                text: "元数据刮削"
                                                font.pixelSize: mediaCenterPage.theme.scale.font(9.5)
                                                color: mediaCenterPage.textMuted
                                            }

                                            Text {
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                text: "本地元数据"
                                                font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                                font.weight: Font.DemiBold
                                                color: mediaCenterPage.textPrimary
                                            }
                                        }
                                    }

                                    Rectangle {
                                        width: mediaCenterPage.theme.scale.w(160)
                                        height: mediaCenterPage.theme.scale.h(58)
                                        radius: mediaCenterPage.theme.scale.w(12)
                                        color: Qt.rgba(0.18, 0.16, 0.14, 0.04)
                                        border.color: Qt.rgba(0.18, 0.16, 0.14, 0.06)
                                        border.width: 1

                                        Column {
                                            anchors.centerIn: parent
                                            spacing: 3

                                            Text {
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                text: "硬件解码"
                                                font.pixelSize: mediaCenterPage.theme.scale.font(9.5)
                                                color: mediaCenterPage.textMuted
                                            }

                                            Text {
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                text: "mpv GPU"
                                                font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                                font.weight: Font.DemiBold
                                                color: mediaCenterPage.textPrimary
                                            }
                                        }
                                    }

                                    Rectangle {
                                        width: mediaCenterPage.theme.scale.w(160)
                                        height: mediaCenterPage.theme.scale.h(58)
                                        radius: mediaCenterPage.theme.scale.w(12)
                                        color: Qt.rgba(0.18, 0.16, 0.14, 0.04)
                                        border.color: Qt.rgba(0.18, 0.16, 0.14, 0.06)
                                        border.width: 1

                                        Column {
                                            anchors.centerIn: parent
                                            spacing: 3

                                            Text {
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                text: "断点续播"
                                                font.pixelSize: mediaCenterPage.theme.scale.font(9.5)
                                                color: mediaCenterPage.textMuted
                                            }

                                            Text {
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                text: "已启用"
                                                font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                                font.weight: Font.DemiBold
                                                color: mediaCenterPage.textPrimary
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    width: settingsBtnLabel.implicitWidth + mediaCenterPage.theme.scale.w(34)
                                    height: mediaCenterPage.theme.scale.h(36)
                                    radius: height / 2
                                    color: settingsBtnMouse.containsMouse ? Qt.rgba(0.18, 0.16, 0.14, 0.14) : Qt.rgba(0.18, 0.16, 0.14, 0.07)
                                    border.color: Qt.rgba(0.18, 0.16, 0.14, 0.12)
                                    border.width: 1

                                    Behavior on color { ColorAnimation { duration: 140 } }

                                    Text {
                                        id: settingsBtnLabel
                                        anchors.centerIn: parent
                                        text: "前往系统设置"
                                        font.pixelSize: mediaCenterPage.theme.scale.font(12)
                                        font.weight: Font.DemiBold
                                        color: mediaCenterPage.textPrimary
                                    }

                                    MouseArea {
                                        id: settingsBtnMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (mediaCenterPage.shellInterface) {
                                                mediaCenterPage.shellInterface.navigateTo("settings")
                                            } else {
                                                mediaCenterPage.toastRequested("请从顶栏齿轮进入设置")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 2.5 二级菜单弹窗 (筛选 / 浏览方式 / 快捷动作)
    // =========================================================================
    Rectangle {
        id: submenuOverlay
        anchors.fill: parent
        color: Qt.rgba(0.165, 0.141, 0.118, 0.42)
        opacity: mediaCenterPage.isSubmenuOpen ? 1 : 0
        visible: opacity > 0
        z: 80

        Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

        MouseArea {
            anchors.fill: parent
            onClicked: mediaCenterPage.closeSubmenu()
        }

        FocusScope {
            id: submenuFocus
            anchors.fill: parent
            focus: mediaCenterPage.isSubmenuOpen

            Keys.onUpPressed: mediaCenterPage.submenuUp()
            Keys.onDownPressed: mediaCenterPage.submenuDown()
            Keys.onReturnPressed: mediaCenterPage.applySubmenuSelection()
            Keys.onEnterPressed: mediaCenterPage.applySubmenuSelection()

            Rectangle {
                id: submenuPanel
                anchors.top: parent.top
                anchors.topMargin: mediaCenterPage.theme.scale.h(96)
                anchors.right: parent.right
                anchors.rightMargin: mediaCenterPage.theme.pageContentPadH
                width: Math.min(mediaCenterPage.theme.scale.w(392), parent.width * 0.44)
                height: submenuContent.implicitHeight + mediaCenterPage.theme.scale.h(40)
                radius: mediaCenterPage.theme.pageModalRadius
                color: mediaCenterPage.paperElevated
                border.width: 1
                border.color: mediaCenterPage.lineSubtle
                scale: mediaCenterPage.isSubmenuOpen ? 1.0 : 0.97
                transformOrigin: Item.TopRight
                clip: true

                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                MouseArea { anchors.fill: parent }

                Column {
                    id: submenuContent
                    anchors.top: parent.top
                    anchors.topMargin: mediaCenterPage.theme.scale.h(20)
                    anchors.left: parent.left
                    anchors.leftMargin: mediaCenterPage.theme.scale.w(20)
                    anchors.right: parent.right
                    anchors.rightMargin: mediaCenterPage.theme.scale.w(20)
                    spacing: mediaCenterPage.theme.scale.h(8)

                    Item {
                        width: parent.width
                        height: submenuHeaderColumn.implicitHeight

                        Column {
                            id: submenuHeaderColumn
                            anchors.left: parent.left
                            anchors.top: parent.top
                            spacing: mediaCenterPage.theme.scale.h(2)

                            Text {
                                text: mediaCenterPage.activeCategoryTitle
                                font.pixelSize: mediaCenterPage.theme.scale.font(18)
                                font.weight: Font.Bold
                                font.family: mediaCenterPage.theme.fontFamily
                                color: mediaCenterPage.textPrimary
                            }
                        }
                    }

                    Rectangle {
                        width: parent.width
                        height: 1
                        color: mediaCenterPage.lineSubtle
                    }

                    Repeater {
                        model: mediaCenterPage.currentSubmenuOptions

                        delegate: Rectangle {
                            id: submenuOption
                            required property var modelData
                            required property int index

                            readonly property bool highlighted: mediaCenterPage.submenuIndex === index
                            readonly property bool applied: mediaCenterPage.activeSubmenuIndex === index
                            property bool hovered: optionMouse.containsMouse

                            width: parent.width
                            height: mediaCenterPage.theme.scale.h(52)
                            radius: mediaCenterPage.theme.scale.w(10)
                            color: highlighted
                                   ? mediaCenterPage.focusSurface
                                   : (hovered ? mediaCenterPage.surfaceHover : "transparent")
                            border.width: highlighted ? 1.4 : 0
                            border.color: highlighted ? mediaCenterPage.focusWhite : "transparent"

                            Behavior on color { ColorAnimation { duration: 120 } }
                            Behavior on border.color { ColorAnimation { duration: 120 } }

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: mediaCenterPage.theme.scale.w(14)
                                anchors.rightMargin: mediaCenterPage.theme.scale.w(14)
                                spacing: mediaCenterPage.theme.scale.w(10)

                                Rectangle {
                                    width: mediaCenterPage.theme.scale.w(4)
                                    height: mediaCenterPage.theme.scale.h(18)
                                    radius: width / 2
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: mediaCenterPage.accent
                                    visible: submenuOption.applied
                                }

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - mediaCenterPage.theme.scale.w(58)
                                    spacing: mediaCenterPage.theme.scale.h(2)

                                    Text {
                                        text: submenuOption.modelData.label
                                        width: parent.width
                                        elide: Text.ElideRight
                                        font.pixelSize: mediaCenterPage.theme.scale.font(13.5)
                                        font.weight: Font.DemiBold
                                        font.family: mediaCenterPage.theme.fontFamily
                                        color: mediaCenterPage.textPrimary
                                    }

                                    Text {
                                        text: submenuOption.modelData.desc
                                        width: parent.width
                                        elide: Text.ElideRight
                                        font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                        font.family: mediaCenterPage.theme.fontFamily
                                        color: mediaCenterPage.textMuted
                                    }
                                }

                                Item { width: 1; height: 1 }

                                Glyph {
                                    width: mediaCenterPage.theme.scale.w(15)
                                    height: width
                                    anchors.verticalCenter: parent.verticalCenter
                                    visible: submenuOption.applied
                                    kind: "check"
                                    stroke: mediaCenterPage.accent
                                    strokeThickness: 1.7
                                }
                            }

                            MouseArea {
                                id: optionMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    mediaCenterPage.submenuIndex = index
                                    mediaCenterPage.applySubmenuSelection()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 3. 影片详情弹窗 (按 [I] 唤起 · 极简深色详情页)
    // =========================================================================
    Rectangle {
        id: infoModalOverlay
        anchors.fill: parent
        color: Qt.rgba(0.165, 0.141, 0.118, 0.55)
        opacity: mediaCenterPage.isInfoModalOpen ? 1 : 0
        visible: opacity > 0
        z: 90

        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

        Rectangle {
            id: infoCard
            anchors.centerIn: parent
            width: Math.min(mediaCenterPage.theme.scale.w(1090), parent.width * 0.88)
            height: Math.min(mediaCenterPage.theme.scale.h(650), parent.height * 0.86)
            radius: mediaCenterPage.theme.pageModalRadius
            color: mediaCenterPage.paperElevated
            border.color: mediaCenterPage.lineSubtle
            border.width: 1
            clip: true
            scale: mediaCenterPage.isInfoModalOpen ? 1.0 : 0.97

            Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

            Row {
                anchors.fill: parent
                anchors.margins: mediaCenterPage.theme.scale.w(30)
                spacing: mediaCenterPage.theme.scale.w(34)

                // 左侧海报
                Item {
                    width: mediaCenterPage.theme.scale.w(300)
                    height: parent.height

                    Rectangle {
                        anchors.centerIn: parent
                        width: mediaCenterPage.theme.scale.w(292)
                        height: mediaCenterPage.theme.scale.h(438)
                        radius: mediaCenterPage.theme.scale.w(14)
                        color: mediaCenterPage.surface
                        clip: true
                        border.color: mediaCenterPage.lineSubtle
                        border.width: 1

                        Image {
                            anchors.fill: parent
                            source: mediaCenterPage.currentSelectedMedia ? mediaCenterPage.currentSelectedMedia.poster : ""
                            sourceSize: Qt.size(Math.max(1, Math.round(width * 2)), Math.max(1, Math.round(height * 2)))
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                        }
                    }

                    Rectangle {
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.topMargin: mediaCenterPage.theme.scale.h(3)
                        height: mediaCenterPage.theme.scale.h(30)
                        width: modalScore.implicitWidth + mediaCenterPage.theme.scale.w(22)
                        radius: height / 2
                        color: mediaCenterPage.paperSunken
                        border.color: mediaCenterPage.lineSubtle
                        border.width: 1
                        visible: mediaCenterPage.currentSelectedMedia
                                 && mediaCenterPage.currentSelectedMedia.rating !== undefined
                                 && mediaCenterPage.currentSelectedMedia.rating > 0

                        Row {
                            id: modalScore
                            anchors.centerIn: parent
                            spacing: mediaCenterPage.theme.scale.w(3)

                            Glyph {
                                kind: "star"
                                width: mediaCenterPage.theme.scale.w(12)
                                height: mediaCenterPage.theme.scale.w(12)
                                stroke: mediaCenterPage.gold
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                text: mediaCenterPage.currentSelectedMedia
                                          ? ((mediaCenterPage.currentSelectedMedia.rating > 0)
                                             ? (mediaCenterPage.currentSelectedMedia.ratingSource || "评分") + " " + mediaCenterPage.formatRating(mediaCenterPage.currentSelectedMedia.rating)
                                             : "评分未获取")
                                          : "评分未获取"
                                font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                                font.weight: Font.DemiBold
                                color: mediaCenterPage.gold
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }
                }

                // 右侧信息
                Item {
                    width: parent.width - mediaCenterPage.theme.scale.w(334)
                    height: parent.height

                    Column {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        spacing: mediaCenterPage.theme.scale.h(12)

                        Text {
                            text: mediaCenterPage.currentSelectedMedia ? mediaCenterPage.currentSelectedMedia.title : "媒体详情"
                            width: parent.width
                            font.pixelSize: mediaCenterPage.theme.scale.font(28)
                            font.weight: Font.Bold
                            font.family: mediaCenterPage.theme.fontFamily
                            color: mediaCenterPage.textPrimary
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }

                        Row {
                            spacing: mediaCenterPage.theme.scale.w(10)

                            Text {
                                text: mediaCenterPage.currentSelectedMedia ? (mediaCenterPage.currentSelectedMedia.year || "年份未知") : "年份未知"
                                font.pixelSize: mediaCenterPage.theme.scale.font(11.5)
                                color: mediaCenterPage.textSecondary
                            }

                            Rectangle { width: 3; height: 3; radius: 1.5; color: mediaCenterPage.textMuted; anchors.verticalCenter: parent.verticalCenter }

                            Text {
                                text: mediaCenterPage.currentSelectedMedia ? (mediaCenterPage.currentSelectedMedia.duration || "时长未知") : "时长未知"
                                font.pixelSize: mediaCenterPage.theme.scale.font(11.5)
                                color: mediaCenterPage.textSecondary
                            }

                            Rectangle { width: 3; height: 3; radius: 1.5; color: mediaCenterPage.textMuted; anchors.verticalCenter: parent.verticalCenter }

                            Text {
                                text: mediaCenterPage.currentSelectedMedia ? (mediaCenterPage.currentSelectedMedia.resolution || "画质未知") : "画质未知"
                                font.pixelSize: mediaCenterPage.theme.scale.font(11.5)
                                color: mediaCenterPage.textSecondary
                            }

                            Rectangle { width: 3; height: 3; radius: 1.5; color: mediaCenterPage.textMuted; anchors.verticalCenter: parent.verticalCenter }

                            Text {
                                text: mediaCenterPage.currentSelectedMedia ? (mediaCenterPage.currentSelectedMedia.audio || "音轨未知") : "音轨未知"
                                font.pixelSize: mediaCenterPage.theme.scale.font(11.5)
                                color: mediaCenterPage.textSecondary
                            }
                        }

                        Rectangle {
                            width: parent.width
                            height: 1
                            color: mediaCenterPage.lineSubtle
                        }

                        Item { width: 1; height: mediaCenterPage.theme.scale.h(3) }

                        Text {
                            text: mediaCenterPage.currentSelectedMedia ? mediaCenterPage.currentSelectedMedia.description : ""
                            width: parent.width
                            font.pixelSize: mediaCenterPage.theme.scale.font(12)
                            font.family: mediaCenterPage.theme.fontFamily
                            color: mediaCenterPage.textSecondary
                            lineHeight: 1.55
                            wrapMode: Text.Wrap
                            maximumLineCount: 3
                            elide: Text.ElideRight
                        }
                    }

                    // 底部操作
                    Row {
                        anchors.left: parent.left
                        anchors.bottom: parent.bottom
                        spacing: mediaCenterPage.theme.scale.w(12)

                        Rectangle {
                            width: mediaCenterPage.theme.scale.w(138)
                            height: mediaCenterPage.theme.scale.h(42)
                            radius: height / 2
                            color: modalPlayMouse.containsMouse ? mediaCenterPage.paperHover : mediaCenterPage.focusSurface

                            Behavior on color { ColorAnimation { duration: 140 } }

                            Row {
                                anchors.centerIn: parent
                                spacing: mediaCenterPage.theme.scale.w(8)

                                Glyph {
                                    width: mediaCenterPage.theme.scale.w(12)
                                    height: mediaCenterPage.theme.scale.w(12)
                                    anchors.verticalCenter: parent.verticalCenter
                                    kind: "play"
                                    stroke: "#0A0A0C"
                                }

                                Text {
                                    text: "播放"
                                    font.pixelSize: mediaCenterPage.theme.scale.font(12.5)
                                    font.weight: Font.Bold
                                    color: "#0A0A0C"
                                }
                            }

                            MouseArea {
                                id: modalPlayMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    mediaCenterPage.isInfoModalOpen = false
                                    if (mediaCenterPage.currentSelectedMedia) {
                                        mediaCenterPage.mediaService.playMedia(mediaCenterPage.currentSelectedMedia)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 4. 悬浮播控条 (播放时浮现)
    // =========================================================================
    Rectangle {
        id: playerOsd
        visible: (mediaService.playbackState !== "stopped")
        anchors.bottom: parent.bottom
        anchors.bottomMargin: mediaCenterPage.theme.scale.h(18)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.horizontalCenterOffset: sidebarPanel.width / 2
        width: mainStage.width - mediaCenterPage.theme.scale.w(80)
        height: mediaCenterPage.theme.scale.h(68)
        radius: mediaCenterPage.theme.scale.w(18)
        color: Qt.rgba(0.125, 0.11, 0.095, 0.96)
        border.color: Qt.rgba(0.95, 0.92, 0.87, 0.10)
        border.width: 1
        z: 80

        Row {
            anchors.fill: parent
            anchors.leftMargin: mediaCenterPage.theme.scale.w(16)
            anchors.rightMargin: mediaCenterPage.theme.scale.w(18)
            spacing: mediaCenterPage.theme.scale.w(16)

            // 播放 / 暂停
            Rectangle {
                width: mediaCenterPage.theme.scale.w(40)
                height: mediaCenterPage.theme.scale.w(40)
                radius: width / 2
                color: "#FFFFFF"
                anchors.verticalCenter: parent.verticalCenter

                Glyph {
                    anchors.centerIn: parent
                    width: mediaCenterPage.theme.scale.w(13)
                    height: mediaCenterPage.theme.scale.w(13)
                    kind: "play"
                    stroke: "#0A0A0C"
                    visible: mediaService.playbackState !== "playing"
                }

                Row {
                    anchors.centerIn: parent
                    spacing: mediaCenterPage.theme.scale.w(3)
                    visible: mediaService.playbackState === "playing"

                    Rectangle { width: 3; height: 12; radius: 1.5; color: "#0A0A0C" }
                    Rectangle { width: 3; height: 12; radius: 1.5; color: "#0A0A0C" }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mediaService.togglePlayPause()
                }
            }

            // 片名、规格与进度
            Item {
                width: parent.width - mediaCenterPage.theme.scale.w(390)
                height: parent.height
                anchors.verticalCenter: parent.verticalCenter

                Column {
                    anchors.fill: parent
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: mediaCenterPage.theme.scale.h(7)

                    Row {
                        spacing: mediaCenterPage.theme.scale.w(10)

                        Text {
                            text: mediaService.currentTitle
                            font.pixelSize: mediaCenterPage.theme.scale.font(12.5)
                            font.weight: Font.DemiBold
                            color: mediaCenterPage.onMediaContent
                            width: Math.min(implicitWidth, parent.parent.width * 0.62)
                            elide: Text.ElideRight
                        }

                    }

                    Rectangle {
                        width: parent.width
                        height: mediaCenterPage.theme.scale.h(4)
                        radius: height / 2
                        color: Qt.rgba(1, 1, 1, 0.12)

                        Rectangle {
                            height: parent.height
                            width: parent.width * mediaService.progress
                            radius: height / 2
                            color: mediaCenterPage.progressBlue
                        }
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mediaService.playerViewRequested()
                }
            }

            // 时间、全屏与停止
            Row {
                anchors.verticalCenter: parent.verticalCenter
                spacing: mediaCenterPage.theme.scale.w(12)

                Text {
                    text: mediaService.formattedPosition + " / " + mediaService.formattedDuration
                    font.pixelSize: mediaCenterPage.theme.scale.font(10.5)
                    color: mediaCenterPage.onMediaContentMuted
                    anchors.verticalCenter: parent.verticalCenter
                }

                Rectangle {
                    width: mediaCenterPage.theme.scale.h(32)
                    height: mediaCenterPage.theme.scale.h(32)
                    radius: height / 2
                    color: fullscreenMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.12) : Qt.rgba(1, 1, 1, 0.06)
                    border.color: Qt.rgba(0.97, 0.95, 0.91, 0.14)
                    border.width: 1
                    anchors.verticalCenter: parent.verticalCenter

                    Behavior on color { ColorAnimation { duration: 140 } }

                    Row {
                        anchors.centerIn: parent
                        spacing: mediaCenterPage.theme.scale.w(6)

                        Glyph {
                            width: mediaCenterPage.theme.scale.w(12)
                            height: mediaCenterPage.theme.scale.w(12)
                            anchors.verticalCenter: parent.verticalCenter
                            kind: "fullscreen"
                            stroke: mediaCenterPage.onMediaContentMuted
                            strokeThickness: 1.7
                        }

                    }

                    MouseArea {
                        id: fullscreenMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: mediaService.playerViewRequested()
                    }
                }

                Rectangle {
                    width: mediaCenterPage.theme.scale.h(32)
                    height: mediaCenterPage.theme.scale.h(32)
                    radius: height / 2
                    color: stopMouse.containsMouse ? Qt.rgba(1, 0.35, 0.35, 0.18) : "transparent"
                    border.color: Qt.rgba(0.97, 0.95, 0.91, 0.14)
                    border.width: 1
                    anchors.verticalCenter: parent.verticalCenter

                    Behavior on color { ColorAnimation { duration: 140 } }

                    Glyph {
                        anchors.centerIn: parent
                        width: mediaCenterPage.theme.scale.w(13)
                        height: width
                        kind: "cancel"
                        stroke: stopMouse.containsMouse ? "#E4A29B" : mediaCenterPage.onMediaContentMuted
                        strokeThickness: 1.8
                    }

                    MouseArea {
                        id: stopMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: mediaService.stop()
                    }
                }
            }
        }
    }

    // =========================================================================
    // 5. 二级菜单 (弹窗) 与空间焦点调度
    // =========================================================================
    function openSubmenu() {
        if (isInfoModalOpen) return
        submenuIndex = activeSubmenuIndex
        isSubmenuOpen = true
        Qt.callLater(function() {
            if (mediaCenterPage.isSubmenuOpen) submenuFocus.forceActiveFocus()
        })
    }

    function closeSubmenu() {
        if (!isSubmenuOpen) return
        isSubmenuOpen = false
        Qt.callLater(function() {
            if (!mediaCenterPage.isSubmenuOpen && !mediaCenterPage.isInfoModalOpen) {
                requestPageFocus(mediaCenterPage)
            }
        })
    }

    function submenuUp() {
        var count = currentSubmenuOptions.length
        if (count === 0) return
        submenuIndex = (submenuIndex - 1 + count) % count
    }

    function submenuDown() {
        var count = currentSubmenuOptions.length
        if (count === 0) return
        submenuIndex = (submenuIndex + 1) % count
    }

    function applySubmenuSelection() {
        var option = currentSubmenuOptions[submenuIndex]
        if (!option) {
            closeSubmenu()
            return
        }

        // 媒体来源：高亮对应存储卡片
        if (selectedSidebarIndex === 4) {
            activeSubmenuIndex = submenuIndex
            activeSourceFilter = option.id
            activeSection = "content"
            closeSubmenu()
            toastRequested("媒体来源: " + option.label)
            return
        }

        // 播放设置：快捷动作
        if (selectedSidebarIndex === 5) {
            activeSubmenuIndex = 0
            closeSubmenu()
            if (option.id === "settings") {
                if (shellInterface) shellInterface.navigateTo("settings")
                else toastRequested("请从顶栏齿轮进入设置")
            } else if (option.id === "scraper") {
                if (mediaCenterPage.mediaService && mediaCenterPage.mediaService.nativeEngine) {
                    mediaCenterPage.mediaService.nativeEngine.scraperSource = "nfo"
                    toastRequested("元数据来源：本地 NFO / 文件名（外部刮削未配置）")
                } else {
                    toastRequested("原生媒体引擎不可用")
                }
            } else if (option.id === "hwdec") {
                if (mediaCenterPage.mediaService && mediaCenterPage.mediaService.nativeEngine) {
                    var engine = mediaCenterPage.mediaService.nativeEngine
                    engine.hwdecEnabled = !engine.hwdecEnabled
                    toastRequested(engine.hwdecEnabled ? "mpv GPU 硬件解码已开启" : "mpv GPU 硬件解码已关闭")
                } else {
                    toastRequested("原生媒体引擎不可用")
                }
            } else if (option.id === "resume") {
                if (mediaCenterPage.mediaService && mediaCenterPage.mediaService.nativeEngine) {
                    var engine2 = mediaCenterPage.mediaService.nativeEngine
                    engine2.resumeEnabled = !engine2.resumeEnabled
                    toastRequested(engine2.resumeEnabled ? "断点续播已开启" : "断点续播已关闭")
                } else {
                    toastRequested("原生媒体引擎不可用")
                }
            }
            return
        }

        // 媒体库分类筛选
        activeSubmenuIndex = submenuIndex
        selectedItemIndex = 0
        selectedEpisodeIndex = 0
        activeSection = "content"
        closeSubmenu()
    }

    function previousCategory() {
        if (isInfoModalOpen) return
        if (isSubmenuOpen) closeSubmenu()
        selectedSidebarIndex = selectedSidebarIndex > 0 ? selectedSidebarIndex - 1 : sidebarItems.length - 1
        activeSection = "sidebar"
    }

    function nextCategory() {
        if (isInfoModalOpen) return
        if (isSubmenuOpen) closeSubmenu()
        selectedSidebarIndex = selectedSidebarIndex < sidebarItems.length - 1 ? selectedSidebarIndex + 1 : 0
        activeSection = "sidebar"
    }

    function handleButtonX() {
        if (isInfoModalOpen) return
        if (isSubmenuOpen) closeSubmenu()
        else openSubmenu()
    }

    function handleDpadUp() {
        if (isSubmenuOpen) { submenuUp(); return }
        if (isInfoModalOpen) return

        if (activeSection === "sidebar") {
            selectedSidebarIndex = selectedSidebarIndex > 0 ? selectedSidebarIndex - 1 : sidebarItems.length - 1
            selectedItemIndex = 0
            selectedEpisodeIndex = 0
        }
    }

    function handleDpadDown() {
        if (isSubmenuOpen) { submenuDown(); return }
        if (isInfoModalOpen) return

        if (activeSection === "sidebar") {
            selectedSidebarIndex = selectedSidebarIndex < sidebarItems.length - 1 ? selectedSidebarIndex + 1 : 0
            selectedItemIndex = 0
            selectedEpisodeIndex = 0
        }
    }

    function handleDpadLeft() {
        if (isSubmenuOpen || isInfoModalOpen) return

        if (activeSection === "content") {
            if (selectedSidebarIndex === 1) {
                if (selectedEpisodeIndex > 0) selectedEpisodeIndex--
                else activeSection = "sidebar"
            } else {
                if (selectedItemIndex > 0) selectedItemIndex--
                else activeSection = "sidebar"
            }
        }
    }

    function handleDpadRight() {
        if (isSubmenuOpen || isInfoModalOpen) return

        if (activeSection === "sidebar") {
            if (selectedSidebarIndex === 5) return
            // 空媒体库也必须能把焦点移到内容区（显示空态），
            // 否则遥控器右方向键看起来“失效”，用户无法判断是否还有内容。
            activeSection = "content"
        } else if (activeSection === "content") {
            if (selectedSidebarIndex === 1) {
                if (selectedEpisodeIndex < currentEpisodes.length - 1) selectedEpisodeIndex++
            } else {
                if (selectedItemIndex < currentCategoryMedia.length - 1) selectedItemIndex++
            }
        }
    }

    function handleButtonA() {
        if (isSubmenuOpen) {
            applySubmenuSelection()
            return
        }
        if (isInfoModalOpen) {
            isInfoModalOpen = false
            if (currentSelectedMedia) mediaService.playMedia(currentSelectedMedia)
            return
        }

        if (activeSection === "sidebar") {
            if (selectedSidebarIndex === 5) {
                if (shellInterface) shellInterface.navigateTo("settings")
                else toastRequested("请从顶栏齿轮进入设置")
            } else {
                activeSection = "content"
            }
        } else if (activeSection === "content") {
            if (selectedSidebarIndex === 1) {
                if (selectedEpisodeIndex >= 0 && currentEpisodes.length > selectedEpisodeIndex) {
                    mediaService.playEpisode(currentSelectedMedia, currentEpisodes[selectedEpisodeIndex])
                    toastRequested("正在播放: " + currentSelectedMedia.title + " " + currentEpisodes[selectedEpisodeIndex].title)
                }
            } else if (currentSelectedMedia) {
                mediaService.playMedia(currentSelectedMedia)
                toastRequested("正在播放: " + currentSelectedMedia.title)
            }
        }
    }

    function handleBack() {
        if (isSubmenuOpen) {
            closeSubmenu()
        } else if (isInfoModalOpen) {
            isInfoModalOpen = false
        } else if (activeSection === "content") {
            activeSection = "sidebar"
        } else {
            backRequested()
        }
    }

    // =========================================================================
    // 6. 遥控器与键盘空间导航调度
    // =========================================================================
    Keys.onPressed: function(event) {
        // 二级菜单打开时优先处理
        if (isSubmenuOpen) {
            if (event.key === Qt.Key_Up) {
                mediaCenterPage.submenuUp()
            } else if (event.key === Qt.Key_Down) {
                mediaCenterPage.submenuDown()
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space
                || event.key === Qt.Key_Select) {
                mediaCenterPage.applySubmenuSelection()
            } else if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back ||
                       event.key === Qt.Key_X) {
                mediaCenterPage.closeSubmenu()
            }
            event.accepted = true
            return
        }

        // 详情弹窗打开时优先处理
        if (isInfoModalOpen) {
            if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back || event.key === Qt.Key_I) {
                isInfoModalOpen = false
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space
                || event.key === Qt.Key_Select) {
                isInfoModalOpen = false
                if (currentSelectedMedia) mediaService.playMedia(currentSelectedMedia)
            }
            event.accepted = true
            return
        }

        // [I] 媒体详情 · [X] 二级菜单 · [P/F] 全屏播放器
        if (event.key === Qt.Key_I) {
            isInfoModalOpen = true
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_X) {
            mediaCenterPage.openSubmenu()
            event.accepted = true
            return
        }
        if ((event.key === Qt.Key_P || event.key === Qt.Key_F) && mediaService.playbackState !== "stopped") {
            mediaService.playerViewRequested()
            event.accepted = true
            return
        }

        if (event.key === Qt.Key_Left) {
            mediaCenterPage.handleDpadLeft()
            event.accepted = true
        } else if (event.key === Qt.Key_Right) {
            mediaCenterPage.handleDpadRight()
            event.accepted = true
        } else if (event.key === Qt.Key_Up) {
            mediaCenterPage.handleDpadUp()
            event.accepted = true
        } else if (event.key === Qt.Key_Down) {
            mediaCenterPage.handleDpadDown()
            event.accepted = true
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space
                || event.key === Qt.Key_Select) {
            mediaCenterPage.handleButtonA()
            event.accepted = true
        }
    }

    // 辅助外部焦点调度方法
    function focusFirstItem() {
        isSubmenuOpen = false
        isInfoModalOpen = false
        selectedItemIndex = 0
        selectedEpisodeIndex = 0
        var hasContent = (selectedSidebarIndex === 1)
                         ? currentEpisodes.length > 0
                         : currentCategoryMedia.length > 0
        activeSection = hasContent ? "content" : "sidebar"
        requestPageFocus(mediaCenterPage)
    }

    function focusDefaultFocus() {
        // 保留 activeSection / 索引 / 已打开详情；焦点落回页面根即可继续导航。
        if (isSubmenuOpen) {
            requestPageFocus(submenuFocus)
            return
        }
        requestPageFocus(mediaCenterPage)
    }

    function captureFocusContext() {
        return {
            section: activeSection,
            sidebarIndex: selectedSidebarIndex,
            itemIndex: selectedItemIndex,
            episodeIndex: selectedEpisodeIndex,
            submenuOpen: isSubmenuOpen,
            infoOpen: isInfoModalOpen
        }
    }

    function restoreFocusContext(ctx) {
        if (!ctx) { focusFirstItem(); return }

        if (typeof ctx.sidebarIndex === "number" && sidebarItems.length > 0)
            selectedSidebarIndex = Math.max(0, Math.min(sidebarItems.length - 1, ctx.sidebarIndex))

        // 侧栏切换后内容模型可能同步变化，再做索引收敛
        var mediaCount = (selectedSidebarIndex === 1) ? currentEpisodes.length : currentCategoryMedia.length
        if (typeof ctx.itemIndex === "number")
            selectedItemIndex = Math.max(0, Math.min(Math.max(0, mediaCount - 1), ctx.itemIndex))
        if (typeof ctx.episodeIndex === "number" && currentEpisodes.length > 0)
            selectedEpisodeIndex = Math.max(0, Math.min(currentEpisodes.length - 1, ctx.episodeIndex))

        // 瞬时弹层不跨页面恢复，回到其下层的稳定位置
        isSubmenuOpen = false
        isInfoModalOpen = false

        var hasContent = mediaCount > 0
        var section = ctx.section
        if (section !== "sidebar" && section !== "content")
            section = hasContent ? "content" : "sidebar"
        if (section === "content" && (!hasContent || selectedSidebarIndex === 5))
            section = "sidebar"

        activeSection = section
        requestPageFocus(mediaCenterPage)
    }

    // 空分类或筛选结果变化时，把焦点从空内容区收回侧栏，避免“焦点悬空”
    onCurrentCategoryMediaChanged: {
        if (selectedItemIndex >= currentCategoryMedia.length) {
            selectedItemIndex = Math.max(0, currentCategoryMedia.length - 1)
        }
        if (currentCategoryMedia.length === 0 && activeSection === "content") {
            activeSection = "sidebar"
        }
    }

    onCurrentEpisodesChanged: {
        if (selectedEpisodeIndex >= currentEpisodes.length) {
            selectedEpisodeIndex = Math.max(0, currentEpisodes.length - 1)
        }
        if (selectedSidebarIndex === 1 && currentEpisodes.length === 0 && activeSection === "content") {
            activeSection = "sidebar"
        }
    }

}
