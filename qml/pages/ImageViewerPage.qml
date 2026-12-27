import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏图片浏览器 (ImageViewerPage)
// =============================================================================
// 基准规范：
// - 精致非拟物大屏设计，严格复用系统与本地音乐应用 (MusicPage) 令牌：
//   MiSans 字体 / 圆角 / 线条 / 焦点高亮 / 底部 ControllerActionBar 联动自动隐藏
// - 功能：大图缩放、平移（方向键/手柄摇杆/鼠标拖拽）、上一张/下一张、
//   适应屏幕/1:1 原始尺寸切换、旋转、幻灯片自动播放、图片信息与扩展槽
// =============================================================================

FocusScope {
    id: imageViewerPage

    required property Theme theme
    property var focusManager: null
    property var nativeBridge: null
    property var systemService: null
    property var currentTime: new Date()
    property real bottomActionBarInset: 0

    // 对外暴露：Main.qml 绑定 ControllerActionBar.autoHidden = !hudVisible
    property bool hudVisible: true

    signal backRequested()
    signal toastRequested(string msg)

    function requestPageFocus(item) {
        if (!item) return false
        if (focusManager) return focusManager.requestPageFocus(item)
        item.forceActiveFocus()
        return true
    }

    // -------------------------------------------------------------------------
    // 设计令牌（对齐 MusicPage & Theme）
    // -------------------------------------------------------------------------
    readonly property string fontMain: theme.fontFamily
    readonly property color stageBg: theme.heroInk
    readonly property color panelGlass: Qt.rgba(theme.heroInk.r, theme.heroInk.g, theme.heroInk.b, 0.88)
    readonly property color mediaInk: theme.onMedia
    readonly property color mediaInkMuted: theme.onMediaMuted
    readonly property color mediaLine: Qt.rgba(theme.onMedia.r, theme.onMedia.g, theme.onMedia.b, 0.14)
    readonly property color mediaPillBg: Qt.rgba(theme.onMedia.r, theme.onMedia.g, theme.onMedia.b, 0.10)
    readonly property color mediaPillHover: Qt.rgba(theme.onMedia.r, theme.onMedia.g, theme.onMedia.b, 0.18)
    readonly property color accent: theme.accentWarm
    readonly property color focusRing: theme.focusWarm

    // -------------------------------------------------------------------------
    // 图片列表与视图状态
    // -------------------------------------------------------------------------
    property var imageList: []
    property int currentIndex: 0
    property string currentPath: ""
    property var currentInfo: ({})
    property bool loadFailed: false
    property string loadErrorText: ""

    property real zoomScale: 1.0
    property string fitMode: "fit" // fit | actual
    property real panX: 0
    property real panY: 0
    property int rotationAngle: 0 // 0 / 90 / 180 / 270 / ...
    property bool slideshowActive: false
    property bool infoOpen: false
    property bool toolbarFocused: false
    property int focusedToolIndex: 3 // 默认落在适应/1:1
    property string noticeText: ""

    readonly property var currentEntry: (currentIndex >= 0 && currentIndex < imageList.length)
        ? imageList[currentIndex] : null
    readonly property string currentUrl: {
        if (currentInfo && currentInfo.fileUrl) return String(currentInfo.fileUrl)
        if (currentEntry && currentEntry.fileUrl) return String(currentEntry.fileUrl)
        if (currentPath.startsWith("qrc:/") || currentPath.startsWith("file://")) return currentPath
        if (currentPath.length > 0) return "file://" + currentPath
        return ""
    }
    readonly property string currentName: {
        if (currentInfo && currentInfo.name) return String(currentInfo.name)
        if (currentEntry && currentEntry.name) return String(currentEntry.name)
        if (currentPath.length > 0) {
            var parts = currentPath.split("/")
            return parts[parts.length - 1]
        }
        return "图片"
    }
    readonly property int naturalWidth: {
        if (currentInfo && Number(currentInfo.width) > 0) return Number(currentInfo.width)
        return staticImage.implicitWidth > 0 ? staticImage.implicitWidth : 0
    }
    readonly property int naturalHeight: {
        if (currentInfo && Number(currentInfo.height) > 0) return Number(currentInfo.height)
        return staticImage.implicitHeight > 0 ? staticImage.implicitHeight : 0
    }
    readonly property bool isQuarterTurn: Math.abs(rotationAngle % 180) === 90
    readonly property real baseDisplayWidth: isQuarterTurn ? Math.max(1, stageContainer.height) : Math.max(1, stageContainer.width)
    readonly property real baseDisplayHeight: isQuarterTurn ? Math.max(1, stageContainer.width) : Math.max(1, stageContainer.height)
    readonly property real fittedRatio: {
        if (naturalWidth <= 0 || naturalHeight <= 0) return 1.0
        return Math.min(baseDisplayWidth / naturalWidth, baseDisplayHeight / naturalHeight)
    }
    readonly property real fittedWidth: naturalWidth > 0 ? naturalWidth * fittedRatio : baseDisplayWidth
    readonly property real fittedHeight: naturalHeight > 0 ? naturalHeight * fittedRatio : baseDisplayHeight
    readonly property real actualZoomMultiplier: {
        if (fittedRatio <= 0 || fittedRatio >= 0.99) return 1.6
        return Math.max(1.2, Math.min(5.0, 1.0 / fittedRatio))
    }
    readonly property real effectiveZoomPercent: Math.round(zoomScale * 100)
    readonly property bool isZoomed: zoomScale > 1.02
    readonly property bool isAnimated: currentInfo && currentInfo.animated === true
    readonly property real maxPanX: {
        var rw = (isQuarterTurn ? fittedHeight : fittedWidth) * zoomScale
        return Math.max(0, (rw - stageContainer.width) / 2)
    }
    readonly property real maxPanY: {
        var rh = (isQuarterTurn ? fittedWidth : fittedHeight) * zoomScale
        return Math.max(0, (rh - stageContainer.height) / 2)
    }
    readonly property string metaSummary: {
        var parts = []
        if (naturalWidth > 0 && naturalHeight > 0)
            parts.push(naturalWidth + " × " + naturalHeight)
        if (currentInfo && currentInfo.format)
            parts.push(String(currentInfo.format))
        if (currentInfo && currentInfo.sizeString)
            parts.push(String(currentInfo.sizeString))
        return parts.join("  ·  ")
    }

    readonly property var toolItems: [
        { id: "prev",      glyph: "chevron-left",  label: "" },
        { id: "next",      glyph: "chevron-right", label: "" },
        { id: "zoomOut",   glyph: "zoom-out",      label: "" },
        { id: "fitToggle", glyph: fitMode === "actual" ? "fit-screen" : "actual-size", label: fitMode === "actual" ? "适应" : "1:1" },
        { id: "zoomIn",    glyph: "zoom-in",       label: "" },
        { id: "rotate",    glyph: "rotate-right",  label: "" },
        { id: "slideshow", glyph: slideshowActive ? "pause" : "slideshow", label: slideshowActive ? "暂停" : "幻灯片" },
        { id: "info",      glyph: "info",          label: "信息" }
    ]

    // 底部控制器按键提示栏（与 hudVisible 同步自动平滑隐藏）
    readonly property var actionBarActions: {
        if (infoOpen) {
            return [
                { id: "back", label: "关闭信息", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (toolbarFocused) {
            return [
                { id: "move", label: "选择工具", gamepad: "LS", remote: "DPAD", enabled: true },
                { id: "confirm", label: "执行", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "收起工具栏", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (isZoomed) {
            return [
                { id: "move", label: "平移画面", gamepad: "LS", remote: "DPAD", enabled: true },
                { id: "confirm", label: "恢复适应", gamepad: "A", remote: "OK", enabled: true },
                { id: "prevTab", label: "缩小", gamepad: "LB", remote: "", enabled: true },
                { id: "nextTab", label: "放大", gamepad: "RB", remote: "", enabled: true },
                { id: "back", label: "还原缩放", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        return [
            { id: "move", label: "切换图片", gamepad: "LS", remote: "DPAD", enabled: true },
            { id: "confirm", label: "1:1 / 适应", gamepad: "A", remote: "OK", enabled: true },
            { id: "menu", label: "旋转", gamepad: "X", remote: "", enabled: true },
            { id: "queue", label: slideshowActive ? "暂停幻灯片" : "幻灯片", gamepad: "Y", remote: "", enabled: true },
            { id: "prevTab", label: "上一张", gamepad: "LB", remote: "", enabled: true },
            { id: "nextTab", label: "下一张", gamepad: "RB", remote: "", enabled: true },
            { id: "back", label: "退出", gamepad: "B", remote: "BACK", enabled: true }
        ]
    }

    // -------------------------------------------------------------------------
    // 自动隐藏与幻灯片定时器
    // -------------------------------------------------------------------------
    Timer {
        id: hudAutoHideTimer
        interval: imageViewerPage.slideshowActive ? 1800 : 3200
        repeat: false
        running: imageViewerPage.hudVisible
                 && !imageViewerPage.infoOpen
                 && !imageViewerPage.toolbarFocused
                 && !imageViewerPage.loadFailed
        onTriggered: {
            if (!imageViewerPage.infoOpen && !imageViewerPage.toolbarFocused && !imageViewerPage.loadFailed)
                imageViewerPage.hudVisible = false
        }
    }

    Timer {
        id: slideshowTimer
        interval: 4000
        repeat: true
        running: imageViewerPage.visible
                 && imageViewerPage.slideshowActive
                 && imageViewerPage.imageList.length > 1
                 && !imageViewerPage.infoOpen
                 && !imageViewerPage.isZoomed
        onTriggered: imageViewerPage.advanceImage(1, false)
    }

    Timer {
        id: noticeTimer
        interval: 1700
        repeat: false
        onTriggered: imageViewerPage.noticeText = ""
    }

    // -------------------------------------------------------------------------
    // 核心业务方法
    // -------------------------------------------------------------------------
    function wakeHud() {
        hudVisible = true
        if (!infoOpen && !toolbarFocused && !loadFailed)
            hudAutoHideTimer.restart()
        else
            hudAutoHideTimer.stop()
    }

    function showNotice(text) {
        noticeText = text
        noticeTimer.restart()
        wakeHud()
    }

    function normalizePath(raw) {
        var s = String(raw || "")
        if (s.startsWith("file://"))
            return decodeURIComponent(s.slice(7))
        return s
    }

    function resetTransform() {
        zoomScale = 1.0
        fitMode = "fit"
        panX = 0
        panY = 0
        rotationAngle = 0
    }

    function clampPan() {
        panX = Math.max(-maxPanX, Math.min(maxPanX, panX))
        panY = Math.max(-maxPanY, Math.min(maxPanY, panY))
    }

    function loadCurrentMetadata() {
        loadFailed = false
        loadErrorText = ""
        if (nativeBridge && typeof nativeBridge.inspectImageFile === "function"
                && !currentPath.startsWith("qrc:/")) {
            var info = nativeBridge.inspectImageFile(currentPath)
            currentInfo = info || {}
            if (info && info.ok === false) {
                loadFailed = true
                loadErrorText = String(info.error || "无法读取图片文件")
                hudVisible = true
            }
        } else {
            currentInfo = {
                ok: true,
                path: currentPath,
                fileUrl: currentPath.startsWith("qrc:/") || currentPath.startsWith("file://")
                    ? currentPath : ("file://" + currentPath),
                name: currentName,
                width: 0,
                height: 0,
                format: "",
                sizeString: "",
                animated: false
            }
        }
    }

    function openImage(filePath, siblingList) {
        var target = String(filePath || "")
        var list = []
        if (siblingList && siblingList.length > 0) {
            list = siblingList.slice()
        } else if (nativeBridge && typeof nativeBridge.listSiblingImages === "function"
                   && !target.startsWith("qrc:/")) {
            list = nativeBridge.listSiblingImages(target) || []
        }
        if (list.length === 0 && target.length > 0) {
            list = [{ name: target.split("/").pop(), filePath: target, fileUrl: target.startsWith("qrc:/") || target.startsWith("file://") ? target : ("file://" + target) }]
        }

        imageList = list
        var foundIdx = 0
        var normTarget = normalizePath(target)
        for (var i = 0; i < list.length; ++i) {
            var itemPath = normalizePath(list[i].filePath || list[i].path || "")
            if (itemPath === normTarget) { foundIdx = i; break }
        }
        currentIndex = foundIdx
        currentPath = (list[foundIdx] && (list[foundIdx].filePath || list[foundIdx].path))
            ? String(list[foundIdx].filePath || list[foundIdx].path) : target

        slideshowActive = false
        infoOpen = false
        toolbarFocused = false
        resetTransform()
        loadCurrentMetadata()
        wakeHud()
        requestPageFocus(imageViewerPage)
    }

    function advanceImage(delta, userAction) {
        if (imageList.length <= 1) {
            if (userAction)
                showNotice("当前目录仅此一张图片")
            return
        }
        var nextIdx = (currentIndex + delta + imageList.length) % imageList.length
        currentIndex = nextIdx
        var entry = imageList[nextIdx]
        currentPath = String((entry && (entry.filePath || entry.path)) || "")
        resetTransform()
        loadCurrentMetadata()
        if (userAction) wakeHud()
    }

    function previousImage() {
        advanceImage(-1, true)
    }

    function nextImage() {
        advanceImage(1, true)
    }

    function zoomTo(targetScale) {
        var clamped = Math.max(1.0, Math.min(5.0, targetScale))
        zoomScale = clamped
        if (clamped <= 1.02) {
            zoomScale = 1.0
            fitMode = "fit"
            panX = 0
            panY = 0
        } else {
            fitMode = "custom"
            slideshowActive = false
            clampPan()
        }
        wakeHud()
    }

    function zoomIn() {
        zoomTo(zoomScale * 1.35)
        showNotice("缩放 " + effectiveZoomPercent + "%")
    }

    function zoomOut() {
        zoomTo(zoomScale / 1.35)
        showNotice(isZoomed ? ("缩放 " + effectiveZoomPercent + "%") : "适应屏幕")
    }

    function toggleFitActual() {
        if (fitMode === "actual" || isZoomed) {
            zoomScale = 1.0
            fitMode = "fit"
            panX = 0
            panY = 0
            showNotice("适应屏幕")
        } else {
            zoomScale = actualZoomMultiplier
            fitMode = "actual"
            slideshowActive = false
            clampPan()
            showNotice("原始尺寸 (" + effectiveZoomPercent + "%)")
        }
    }

    function panBy(dx, dy) {
        if (!isZoomed) return
        panX = Math.max(-maxPanX, Math.min(maxPanX, panX + dx))
        panY = Math.max(-maxPanY, Math.min(maxPanY, panY + dy))
        wakeHud()
    }

    function rotateBy(deg) {
        rotationAngle = (rotationAngle + deg) % 360
        if (rotationAngle < 0) rotationAngle += 360
        clampPan()
        showNotice("旋转 " + rotationAngle + "°")
    }

    function toggleSlideshow() {
        if (imageList.length <= 1) {
            showNotice("当前目录仅此一张图片，无法开启幻灯片")
            return
        }
        slideshowActive = !slideshowActive
        if (slideshowActive && isZoomed) {
            zoomScale = 1.0
            fitMode = "fit"
            panX = 0
            panY = 0
        }
        showNotice(slideshowActive ? "幻灯片播放中" : "已暂停幻灯片")
    }

    function toggleInfo() {
        infoOpen = !infoOpen
        if (infoOpen) {
            hudVisible = true
            hudAutoHideTimer.stop()
        } else {
            wakeHud()
        }
    }

    function activateTool(index) {
        var item = toolItems[index]
        if (!item) return
        if (item.id === "prev") previousImage()
        else if (item.id === "next") nextImage()
        else if (item.id === "zoomOut") zoomOut()
        else if (item.id === "fitToggle") toggleFitActual()
        else if (item.id === "zoomIn") zoomIn()
        else if (item.id === "rotate") rotateBy(90)
        else if (item.id === "slideshow") toggleSlideshow()
        else if (item.id === "info") toggleInfo()
    }

    function focusDefaultFocus() {
        requestPageFocus(imageViewerPage)
    }

    function restoreFocusContext(ctx) {
        requestPageFocus(imageViewerPage)
    }

    // -------------------------------------------------------------------------
    // 统一输入处理器（遥控器 / 手柄 / 键盘）
    // -------------------------------------------------------------------------
    function handleDpadLeft() {
        if (infoOpen) return
        if (toolbarFocused) {
            focusedToolIndex = Math.max(0, focusedToolIndex - 1)
            wakeHud()
            return
        }
        if (isZoomed) {
            panBy(theme.scale.w(140), 0)
            return
        }
        previousImage()
    }

    function handleDpadRight() {
        if (infoOpen) return
        if (toolbarFocused) {
            focusedToolIndex = Math.min(toolItems.length - 1, focusedToolIndex + 1)
            wakeHud()
            return
        }
        if (isZoomed) {
            panBy(-theme.scale.w(140), 0)
            return
        }
        nextImage()
    }

    function handleDpadUp() {
        if (infoOpen) return
        if (toolbarFocused) {
            toolbarFocused = false
            wakeHud()
            return
        }
        if (isZoomed) {
            panBy(0, theme.scale.h(140))
            return
        }
        zoomIn()
    }

    function handleDpadDown() {
        if (infoOpen) return
        if (toolbarFocused) {
            toolbarFocused = false
            wakeHud()
            return
        }
        if (isZoomed) {
            panBy(0, -theme.scale.h(140))
            return
        }
        toolbarFocused = true
        wakeHud()
    }

    function handleButtonA() {
        if (infoOpen) return true
        if (toolbarFocused) {
            activateTool(focusedToolIndex)
            return true
        }
        toggleFitActual()
        return true
    }

    function handleButtonX() {
        if (infoOpen) { infoOpen = false; wakeHud(); return true }
        rotateBy(90)
        return true
    }

    function handleButtonY() {
        if (infoOpen) return false
        toggleSlideshow()
        return true
    }

    function handleButtonL1() {
        if (isZoomed) zoomOut()
        else previousImage()
        return true
    }

    function handleButtonR1() {
        if (isZoomed) zoomIn()
        else nextImage()
        return true
    }

    function handleStick(x, y) {
        if (infoOpen) return
        if (Math.abs(x) < 0.22 && Math.abs(y) < 0.22) return
        if (isZoomed) {
            panBy(-x * theme.scale.w(28), -y * theme.scale.h(28))
        }
    }

    function handleRightStick(x, y) {
        if (infoOpen) return
        if (Math.abs(y) < 0.35) return
        if (y < 0) zoomTo(zoomScale + 0.08)
        else zoomTo(zoomScale - 0.08)
    }

    // 返回 true 表示内部消费；false 表示退出图片浏览器返回上级视图
    function handleBack() {
        if (infoOpen) {
            infoOpen = false
            wakeHud()
            return true
        }
        if (toolbarFocused) {
            toolbarFocused = false
            wakeHud()
            return true
        }
        if (isZoomed) {
            zoomTo(1.0)
            return true
        }
        if (slideshowActive) {
            slideshowActive = false
            wakeHud()
            return true
        }
        return false
    }

    // -------------------------------------------------------------------------
    // 1. 画布背景与图片渲染层
    // -------------------------------------------------------------------------
    Rectangle {
        anchors.fill: parent
        color: imageViewerPage.stageBg
    }

    Item {
        id: stageContainer
        anchors.fill: parent
        clip: true

        Item {
            id: transformStage
            anchors.centerIn: parent
            width: imageViewerPage.baseDisplayWidth
            height: imageViewerPage.baseDisplayHeight
            scale: imageViewerPage.zoomScale
            rotation: imageViewerPage.rotationAngle
            transform: Translate {
                x: imageViewerPage.panX
                y: imageViewerPage.panY
            }

            Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on rotation { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

            Image {
                id: staticImage
                anchors.fill: parent
                visible: !imageViewerPage.isAnimated && !imageViewerPage.loadFailed && imageViewerPage.currentUrl.length > 0
                source: (!imageViewerPage.isAnimated && !imageViewerPage.loadFailed) ? imageViewerPage.currentUrl : ""
                fillMode: Image.PreserveAspectFit
                autoTransform: true
                asynchronous: true
                smooth: true
                mipmap: true
                cache: false

                onStatusChanged: {
                    if (status === Image.Error) {
                        imageViewerPage.loadFailed = true
                        imageViewerPage.loadErrorText = "图片解码失败或文件已损坏"
                        imageViewerPage.hudVisible = true
                    }
                }
            }

            AnimatedImage {
                anchors.fill: parent
                visible: imageViewerPage.isAnimated && !imageViewerPage.loadFailed && imageViewerPage.currentUrl.length > 0
                source: (imageViewerPage.isAnimated && !imageViewerPage.loadFailed) ? imageViewerPage.currentUrl : ""
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                smooth: true
                playing: imageViewerPage.visible && imageViewerPage.isAnimated
            }
        }

        // 错误空状态
        AetherisEmptyState {
            anchors.centerIn: parent
            visible: imageViewerPage.loadFailed
            width: Math.min(theme.scale.w(480), parent.width - theme.scale.w(96))
            theme: imageViewerPage.theme
            glyph: "image"
            title: "无法显示此图片"
            description: imageViewerPage.loadErrorText
            primaryActionLabel: "返回"
            onPrimaryActionTriggered: imageViewerPage.backRequested()
        }

        // 鼠标拖拽平移 / 滚轮缩放 / 单击显隐 HUD / 双击切换 1:1
        MouseArea {
            anchors.fill: parent
            enabled: !imageViewerPage.loadFailed && !imageViewerPage.infoOpen
            hoverEnabled: true
            cursorShape: imageViewerPage.isZoomed ? Qt.OpenHandCursor : (imageViewerPage.hudVisible ? Qt.ArrowCursor : Qt.BlankCursor)
            property real lastDragX: 0
            property real lastDragY: 0
            property bool didDrag: false

            onPressed: function(mouse) {
                if (!imageViewerPage.hudVisible)
                    imageViewerPage.wakeHud()
                lastDragX = mouse.x
                lastDragY = mouse.y
                didDrag = false
            }
            onPositionChanged: function(mouse) {
                if (pressed && imageViewerPage.isZoomed) {
                    var dx = mouse.x - lastDragX
                    var dy = mouse.y - lastDragY
                    if (Math.abs(dx) > 2 || Math.abs(dy) > 2) didDrag = true
                    lastDragX = mouse.x
                    lastDragY = mouse.y
                    imageViewerPage.panBy(dx, dy)
                } else if (!imageViewerPage.hudVisible) {
                    imageViewerPage.wakeHud()
                }
            }
            onClicked: {
                if (didDrag) return
                if (imageViewerPage.hudVisible) {
                    imageViewerPage.toolbarFocused = false
                    imageViewerPage.hudVisible = false
                } else {
                    imageViewerPage.wakeHud()
                }
            }
            onDoubleClicked: imageViewerPage.toggleFitActual()
            onWheel: function(wheel) {
                if (wheel.angleDelta.y > 0) imageViewerPage.zoomIn()
                else if (wheel.angleDelta.y < 0) imageViewerPage.zoomOut()
            }
        }
    }

    // -------------------------------------------------------------------------
    // 2. 顶部信息栏
    // -------------------------------------------------------------------------
    Item {
        id: topBar
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: theme.scale.h(92)
        opacity: imageViewerPage.hudVisible ? 1.0 : 0.0
        visible: opacity > 0.01
        y: imageViewerPage.hudVisible ? 0 : -theme.scale.h(10)
        z: 10

        Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Behavior on y { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Qt.rgba(0.08, 0.07, 0.06, 0.72) }
                GradientStop { position: 1.0; color: Qt.rgba(0.08, 0.07, 0.06, 0.0) }
            }
        }

        Row {
            anchors.left: parent.left
            anchors.leftMargin: theme.scale.w(36)
            anchors.verticalCenter: parent.verticalCenter
            spacing: theme.scale.w(14)

            Rectangle {
                width: theme.pageControlHeight
                height: width
                radius: width / 2
                color: backHover.hovered ? imageViewerPage.mediaPillHover : imageViewerPage.mediaPillBg
                border.width: 1
                border.color: imageViewerPage.mediaLine
                anchors.verticalCenter: parent.verticalCenter
                HoverHandler { id: backHover }

                LineGlyph {
                    anchors.centerIn: parent
                    width: theme.scale.w(20)
                    height: width
                    kind: "chevron-left"
                    stroke: imageViewerPage.mediaInk
                }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: imageViewerPage.backRequested()
                }
            }

            Column {
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2

                Text {
                    text: imageViewerPage.currentName
                    width: Math.min(implicitWidth, imageViewerPage.width * 0.52)
                    font.family: imageViewerPage.fontMain
                    font.pixelSize: theme.scale.font(20)
                    font.weight: Font.DemiBold
                    color: imageViewerPage.mediaInk
                    elide: Text.ElideRight
                }

                Text {
                    visible: imageViewerPage.imageList.length > 0
                    text: (imageViewerPage.currentIndex + 1) + " / " + imageViewerPage.imageList.length
                    font.family: imageViewerPage.fontMain
                    font.pixelSize: theme.pageMetaSize
                    color: imageViewerPage.mediaInkMuted
                }
            }
        }

        Row {
            anchors.right: parent.right
            anchors.rightMargin: theme.scale.w(36)
            anchors.verticalCenter: parent.verticalCenter
            spacing: theme.scale.w(10)

            Rectangle {
                visible: imageViewerPage.isZoomed || imageViewerPage.rotationAngle !== 0
                height: theme.scale.h(28)
                width: statusPillText.implicitWidth + theme.scale.w(20)
                radius: height / 2
                color: imageViewerPage.panelGlass
                border.width: 1
                border.color: imageViewerPage.mediaLine
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    id: statusPillText
                    anchors.centerIn: parent
                    text: {
                        var parts = []
                        if (imageViewerPage.isZoomed) parts.push(imageViewerPage.effectiveZoomPercent + "%")
                        if (imageViewerPage.rotationAngle !== 0) parts.push(imageViewerPage.rotationAngle + "°")
                        return parts.join(" · ")
                    }
                    font.family: imageViewerPage.fontMain
                    font.pixelSize: theme.pageMetaSize
                    color: imageViewerPage.mediaInk
                }
            }

            Rectangle {
                visible: imageViewerPage.slideshowActive
                height: theme.scale.h(28)
                width: slidePillText.implicitWidth + theme.scale.w(20)
                radius: height / 2
                color: Qt.rgba(imageViewerPage.accent.r, imageViewerPage.accent.g, imageViewerPage.accent.b, 0.34)
                border.width: 1
                border.color: theme.accentWarmSoft
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    id: slidePillText
                    anchors.centerIn: parent
                    text: "幻灯片播放中"
                    font.family: imageViewerPage.fontMain
                    font.pixelSize: theme.pageMetaSize
                    color: imageViewerPage.mediaInk
                }
            }

            Text {
                text: Qt.formatTime(imageViewerPage.currentTime, "hh:mm")
                font.family: imageViewerPage.fontMain
                font.pixelSize: theme.scale.font(16)
                font.weight: Font.Medium
                color: imageViewerPage.mediaInkMuted
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    // -------------------------------------------------------------------------
    // 3. 底部信息与操作栏（静止自动平滑隐藏）
    // -------------------------------------------------------------------------
    Rectangle {
        id: bottomBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: theme.scale.w(36)
        anchors.rightMargin: theme.scale.w(36)
        anchors.bottomMargin: imageViewerPage.bottomActionBarInset + theme.scale.h(18)
        height: theme.scale.h(72)
        radius: theme.pageModalRadius
        color: imageViewerPage.panelGlass
        border.width: 1
        border.color: imageViewerPage.mediaLine
        opacity: imageViewerPage.hudVisible ? 1.0 : 0.0
        visible: opacity > 0.01
        z: 10

        Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Behavior on anchors.bottomMargin { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

        MouseArea { anchors.fill: parent }

        Item {
            anchors.fill: parent
            anchors.leftMargin: theme.scale.w(24)
            anchors.rightMargin: theme.scale.w(20)

            Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(0, parent.width - toolRow.width - theme.scale.w(24))
                text: imageViewerPage.metaSummary.length > 0 ? imageViewerPage.metaSummary : imageViewerPage.currentName
                font.family: imageViewerPage.fontMain
                font.pixelSize: theme.pageRowSubtitleSize
                color: imageViewerPage.mediaInkMuted
                elide: Text.ElideRight
            }

            Row {
                id: toolRow
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.w(8)

                Repeater {
                    model: imageViewerPage.toolItems
                    delegate: Rectangle {
                        required property var modelData
                        required property int index
                        readonly property bool focused: imageViewerPage.toolbarFocused && imageViewerPage.focusedToolIndex === index
                        readonly property bool isActive: (modelData.id === "slideshow" && imageViewerPage.slideshowActive)
                            || (modelData.id === "info" && imageViewerPage.infoOpen)
                            || (modelData.id === "fitToggle" && imageViewerPage.fitMode === "actual")

                        width: modelData.label.length > 0
                            ? Math.max(theme.scale.w(78), toolInner.implicitWidth + theme.scale.w(24))
                            : theme.pageControlHeight
                        height: theme.pageControlHeight
                        radius: height / 2
                        color: focused
                            ? imageViewerPage.mediaInk
                            : (isActive
                                ? Qt.rgba(imageViewerPage.accent.r, imageViewerPage.accent.g, imageViewerPage.accent.b, 0.34)
                                : (toolHover.hovered ? imageViewerPage.mediaPillHover : imageViewerPage.mediaPillBg))
                        border.width: focused ? theme.shellFocusBorderWidth : 1
                        border.color: focused ? imageViewerPage.focusRing : (isActive ? theme.accentWarmSoft : imageViewerPage.mediaLine)

                        Behavior on color { ColorAnimation { duration: theme.animDurationFast } }
                        HoverHandler { id: toolHover }

                        Row {
                            id: toolInner
                            anchors.centerIn: parent
                            spacing: theme.scale.w(6)

                            LineGlyph {
                                width: theme.scale.w(18)
                                height: width
                                anchors.verticalCenter: parent.verticalCenter
                                kind: modelData.glyph
                                stroke: focused ? imageViewerPage.stageBg : imageViewerPage.mediaInk
                            }

                            Text {
                                visible: modelData.label.length > 0
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                font.family: imageViewerPage.fontMain
                                font.pixelSize: theme.pageRowSubtitleSize
                                font.weight: (focused || isActive) ? Font.Medium : Font.Normal
                                color: focused ? imageViewerPage.stageBg : imageViewerPage.mediaInk
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                imageViewerPage.toolbarFocused = true
                                imageViewerPage.focusedToolIndex = index
                                imageViewerPage.activateTool(index)
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 4. 图片信息侧边抽屉（复用 AetherisModalFrame）
    // -------------------------------------------------------------------------
    AetherisModalFrame {
        anchors.fill: parent
        z: 18
        theme: imageViewerPage.theme
        open: imageViewerPage.infoOpen
        mode: "drawer"
        drawerWidth: theme.scale.w(420)
        bottomInset: imageViewerPage.bottomActionBarInset
        title: "图片信息"
        subtitle: imageViewerPage.currentName
        showCloseButton: true
        onCloseRequested: {
            imageViewerPage.infoOpen = false
            imageViewerPage.wakeHud()
        }

        Column {
            anchors.fill: parent
            spacing: theme.scale.h(12)

            Rectangle {
                width: parent.width
                height: infoRows.implicitHeight + theme.scale.h(28)
                radius: theme.pageRowRadius
                color: theme.paperCard
                border.width: 1
                border.color: theme.hairline

                Column {
                    id: infoRows
                    anchors.fill: parent
                    anchors.margins: theme.scale.w(16)
                    spacing: theme.scale.h(10)

                    InfoLine { label: "文件名"; value: imageViewerPage.currentName }
                    InfoLine { label: "位置序号"; value: (imageViewerPage.currentIndex + 1) + " / " + Math.max(1, imageViewerPage.imageList.length) }
                    InfoLine { label: "尺寸"; value: (imageViewerPage.naturalWidth > 0 && imageViewerPage.naturalHeight > 0) ? (imageViewerPage.naturalWidth + " × " + imageViewerPage.naturalHeight) : "--" }
                    InfoLine { label: "格式"; value: String((imageViewerPage.currentInfo && imageViewerPage.currentInfo.format) || "--") }
                    InfoLine { label: "文件大小"; value: String((imageViewerPage.currentInfo && imageViewerPage.currentInfo.sizeString) || "--") }
                    InfoLine { label: "修改时间"; value: String((imageViewerPage.currentInfo && imageViewerPage.currentInfo.modifiedText) || "--") }
                    InfoLine { label: "当前缩放"; value: imageViewerPage.effectiveZoomPercent + "%（" + (imageViewerPage.fitMode === "actual" ? "原始尺寸" : (imageViewerPage.isZoomed ? "手动缩放" : "适应屏幕")) + "）" }
                    InfoLine { label: "旋转角度"; value: imageViewerPage.rotationAngle + "°" }
                    InfoLine { label: "所在目录"; value: String((imageViewerPage.currentInfo && imageViewerPage.currentInfo.dirPath) || "--") }
                }
            }

            PluginExtensionSlot {
                width: parent.width
                theme: imageViewerPage.theme
                systemService: imageViewerPage.systemService
                entrypointKind: "image_viewer_action"
                sectionTitle: "图片扩展"
                displayMode: "rows"
                contextPayload: ({
                    path: imageViewerPage.currentPath,
                    name: imageViewerPage.currentName
                })
                onToastRequested: function(msg) { imageViewerPage.toastRequested(msg) }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 5. 操作反馈胶囊
    // -------------------------------------------------------------------------
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: bottomBar.top
        anchors.bottomMargin: theme.scale.h(14)
        width: noticeTextItem.implicitWidth + theme.scale.w(30)
        height: theme.scale.h(34)
        radius: height / 2
        color: imageViewerPage.panelGlass
        border.width: 1
        border.color: imageViewerPage.mediaLine
        opacity: imageViewerPage.noticeText !== "" ? 1.0 : 0.0
        visible: opacity > 0.01
        z: 20

        Behavior on opacity { NumberAnimation { duration: 150 } }

        Text {
            id: noticeTextItem
            anchors.centerIn: parent
            text: imageViewerPage.noticeText
            font.family: imageViewerPage.fontMain
            font.pixelSize: theme.pageRowSubtitleSize
            font.weight: Font.Medium
            color: imageViewerPage.mediaInk
        }
    }

    component InfoLine: Column {
        property string label: ""
        property string value: ""
        width: parent.width
        spacing: 2

        Text {
            text: label
            font.family: imageViewerPage.fontMain
            font.pixelSize: theme.pageMetaSize
            color: theme.inkMuted
        }
        Text {
            width: parent.width
            text: value
            font.family: imageViewerPage.fontMain
            font.pixelSize: theme.pageRowSubtitleSize
            color: theme.ink
            wrapMode: Text.WrapAnywhere
            maximumLineCount: 2
            elide: Text.ElideRight
        }
    }

    // -------------------------------------------------------------------------
    // 6. 键盘控制
    // -------------------------------------------------------------------------
    Keys.onPressed: function(event) {
        wakeHud()

        if (event.key === Qt.Key_Left) {
            handleDpadLeft()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Right) {
            handleDpadRight()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Up) {
            handleDpadUp()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Down) {
            handleDpadDown()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Select) {
            handleButtonA()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Space) {
            toggleSlideshow()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Plus || event.key === Qt.Key_Equal) {
            zoomIn()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Minus) {
            zoomOut()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_0) {
            zoomTo(1.0)
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_1) {
            toggleFitActual()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_R) {
            rotateBy(90)
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_I) {
            toggleInfo()
            event.accepted = true
            return
        }
    }
}
