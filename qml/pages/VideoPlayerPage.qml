import QtQuick
import "../theme"
import "../services"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 全屏视频播放器 (VideoPlayerPage)
// =============================================================================
// 基准规范：
// - 严格对齐本地音乐应用 (MusicPage) 与系统 Rice-Paper / 炭墨设计令牌
// - 全局唯一字体 MiSans，全量复用 LineGlyph / AetherisModalFrame /
//   ActionPillButton / AetherisEmptyState / PluginExtensionSlot
// - 播放内核：libmpv OpenGL Render API（优先 Wayland / VA-API 硬解，无硬件时平滑软解回退）
// - 操控：完整支持遥控器、手柄、键盘与鼠标
// - 按键提示：统一通过 actionBarActions 交由底部 ControllerActionBar 渲染
// =============================================================================

FocusScope {
    id: videoPlayerPage

    required property Theme theme
    property var focusManager: null
    required property MediaService mediaService
    property ShellInterface shellInterface: null
    property var systemService: null
    property var currentTime: new Date()
    property real bottomActionBarInset: 0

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
    readonly property color accentSoft: theme.accentWarmSoft
    readonly property color focusRing: theme.focusWarm

    // -------------------------------------------------------------------------
    // 播放状态
    // -------------------------------------------------------------------------
    property bool osdVisible: true
    property bool hasStarted: false
    property bool playbackEnded: false
    property bool renderTimedOut: false
    property bool scrubbing: false
    property real scrubPosition: 0
    property string noticeText: ""

    // 焦点状态：
    //   - controlFocusActive=false：沉浸放映态（左右快退/快进，上调音量，下呼出控制栏）
    //   - controlFocusActive=true ：控制栏聚焦态（controlRow=0 进度条，controlRow=1 按钮行）
    property bool controlFocusActive: false
    property int controlRow: 1 // 0=timeline | 1=buttons
    property int focusedControlIndex: 1 // 默认落在播放/暂停按钮
    property int resultFocusIndex: 0 // 0=重新播放/重试 | 1=返回

    // 右侧统一设置抽屉（音轨 / 字幕 / 倍速 / 解码）
    property bool drawerOpen: false
    property string drawerTab: "audio" // audio | subtitle | speed | decoder
    property int drawerRowIndex: 0
    readonly property var drawerTabs: [
        { id: "audio",    label: "音轨" },
        { id: "subtitle", label: "字幕" },
        { id: "speed",    label: "倍速" },
        { id: "decoder",  label: "解码" }
    ]
    readonly property var speedOptions: [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    readonly property var controlItems: [
        { id: "seekBack", label: "", glyph: "replay-10" },
        { id: "playPause", label: enginePlaying && !enginePaused ? "暂停" : "播放", glyph: enginePlaying && !enginePaused ? "pause" : "play" },
        { id: "seekForward", label: "", glyph: "forward-10" },
        { id: "volume", label: effectiveMuted ? "静音" : (effectiveVolume + "%"), glyph: effectiveMuted || effectiveVolume === 0 ? "volume-off" : "volume" },
        { id: "audio", label: "音轨", glyph: "audiotrack" },
        { id: "subtitle", label: "字幕", glyph: "subtitles" },
        { id: "speed", label: speedText(), glyph: "speed" },
        { id: "decoder", label: "解码", glyph: "tune" }
    ]

    readonly property var player: (mediaService && mediaService.nativeEngine) ? mediaService.nativeEngine : null
    readonly property bool nativeVideoAvailable: typeof NativeVideoSurfaceAvailable !== "undefined" && NativeVideoSurfaceAvailable
    readonly property bool videoFrameReady: videoLoader.item ? videoLoader.item.hasVideoFrame : false
    readonly property bool enginePlaying: !!(player && player.isPlaying)
    readonly property bool enginePaused: !!(player && player.isPaused)
    readonly property int durationSec: (player && player.durationSec > 0) ? player.durationSec : (mediaService ? mediaService.durationSec : 0)
    readonly property int positionSec: player ? player.positionSec : (mediaService ? mediaService.positionSec : 0)
    readonly property real progress: durationSec > 0 ? Math.max(0, Math.min(1.0, positionSec / durationSec)) : 0.0
    readonly property real displayProgress: scrubbing ? scrubPosition : progress
    readonly property int displaySec: scrubbing ? Math.round(scrubPosition * durationSec) : positionSec

    // 统一音量源：优先 Shell 全局 systemService，同步 VolumeOSD
    readonly property int effectiveVolume: systemService ? Math.round(systemService.volume)
        : (player ? Math.round(player.volume) : 100)
    readonly property bool effectiveMuted: systemService ? Boolean(systemService.isMuted) : false

    readonly property var audioTrackList: (player && player.audioTracks) ? player.audioTracks : []
    readonly property var subtitleTrackList: {
        var rows = [{ id: 0, label: "关闭字幕", codec: "", selected: !player || player.currentSubtitleTrackId <= 0, external: false }]
        var nativeRows = (player && player.subtitleTracks) ? player.subtitleTracks : []
        for (var i = 0; i < nativeRows.length; ++i)
            rows.push(nativeRows[i])
        return rows
    }
    readonly property string hwdecStatus: (player && player.hwdecStatus) ? String(player.hwdecStatus) : "software"
    readonly property string activeDecoderText: (player && player.activeDecoder) ? String(player.activeDecoder) : "待起播"
    readonly property bool hwdecFallbackActive: hwdecStatus === "software_fallback"
    readonly property bool hwdecEnabledFlag: player ? Boolean(player.hwdecEnabled) : true
    readonly property bool hwdecIsActiveHardware: activeDecoderText.indexOf("硬解") >= 0
    readonly property bool resultCardVisible: playbackEnded || renderTimedOut

    // 诊断指标缓存（打开解码面板或切换状态时刷新）
    property var diagnosticsMap: ({})

    // 底部控制器按键提示栏（唯一提示来源）
    readonly property var actionBarActions: {
        if (resultCardVisible) {
            return [
                { id: "move", label: "选择", gamepad: "LS", remote: "DPAD", enabled: true },
                { id: "confirm", label: "确认", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "返回", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (drawerOpen) {
            return [
                { id: "move", label: "选择", gamepad: "LS", remote: "DPAD", enabled: true },
                { id: "prevTab", label: "上一面板", gamepad: "LB", remote: "", enabled: true },
                { id: "nextTab", label: "下一面板", gamepad: "RB", remote: "", enabled: true },
                { id: "confirm", label: "应用", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "关闭面板", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        if (controlFocusActive) {
            return [
                { id: "move", label: "选择控制", gamepad: "LS", remote: "DPAD", enabled: true },
                { id: "confirm", label: "确认", gamepad: "A", remote: "OK", enabled: true },
                { id: "menu", label: "音轨与字幕", gamepad: "X", remote: "MENU", enabled: true },
                { id: "back", label: "收起控制栏", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        return [
            { id: "confirm", label: (enginePlaying && !enginePaused) ? "暂停" : "播放", enabled: true },
            { id: "seek", label: "快退/快进 10s", gamepad: "LR", remote: "LR", kbd: "←/→", kbdLabel: "快退/快进", enabled: true },
            { id: "playerVol", label: "调音量", gamepad: "UP/DOWN", remote: "UP/DOWN", kbd: "↑/↓", kbdLabel: "调音量", enabled: true },
            { id: "mute", label: effectiveMuted ? "取消静音" : "静音", enabled: true },
            { id: "menu", label: "音轨/字幕/倍速", enabled: true },
            { id: "back", label: "退出播放", enabled: true }
        ]
    }

    // -------------------------------------------------------------------------
    // 自动隐藏与反馈定时器
    // -------------------------------------------------------------------------
    Timer {
        id: osdTimer
        interval: 3400
        repeat: false
        running: videoPlayerPage.osdVisible
                 && videoPlayerPage.enginePlaying
                 && !videoPlayerPage.enginePaused
                 && !videoPlayerPage.scrubbing
                 && !videoPlayerPage.drawerOpen
                 && !videoPlayerPage.controlFocusActive
                 && !videoPlayerPage.resultCardVisible
        onTriggered: {
            if (!videoPlayerPage.enginePaused
                    && !videoPlayerPage.scrubbing
                    && !videoPlayerPage.drawerOpen
                    && !videoPlayerPage.controlFocusActive) {
                videoPlayerPage.osdVisible = false
            }
        }
    }

    Timer {
        id: noticeTimer
        interval: 1900
        repeat: false
        onTriggered: videoPlayerPage.noticeText = ""
    }

    Timer {
        id: frameTimeoutTimer
        interval: 9000
        repeat: false
        running: videoPlayerPage.hasStarted
                 && !videoPlayerPage.videoFrameReady
                 && !videoPlayerPage.playbackEnded
        onTriggered: {
            if (!videoPlayerPage.videoFrameReady && !videoPlayerPage.playbackEnded)
                videoPlayerPage.renderTimedOut = true
        }
    }

    Timer {
        id: diagRefreshTimer
        interval: 1000
        repeat: true
        running: videoPlayerPage.drawerOpen && videoPlayerPage.drawerTab === "decoder"
        onTriggered: videoPlayerPage.refreshDiagnostics()
    }

    // -------------------------------------------------------------------------
    // 工具函数
    // -------------------------------------------------------------------------
    function timeText(sec) {
        var s = Math.max(0, Math.round(Number(sec) || 0))
        var h = Math.floor(s / 3600)
        var m = Math.floor((s % 3600) / 60)
        var ss = s % 60
        var mm = (m < 10 ? "0" : "") + m
        var sss = (ss < 10 ? "0" : "") + ss
        return h > 0 ? ((h < 10 ? "0" : "") + h + ":" + mm + ":" + sss) : (mm + ":" + sss)
    }

    function speedText() {
        if (!player) return "1.0x"
        var v = Number(player.playbackSpeed)
        return (Math.round(v * 100) / 100).toString().replace(/\.00$/, "") + "x"
    }

    function refreshDiagnostics() {
        if (player && typeof player.codecDiagnostics === "function") {
            diagnosticsMap = player.codecDiagnostics()
        } else {
            diagnosticsMap = {}
        }
    }

    function wakeOsd() {
        osdVisible = true
        if (enginePlaying && !enginePaused && !scrubbing && !drawerOpen && !controlFocusActive)
            osdTimer.restart()
        else
            osdTimer.stop()
    }

    function showNotice(text) {
        noticeText = text
        noticeTimer.restart()
        wakeOsd()
    }

    function drawerRowCount() {
        if (drawerTab === "audio") return audioTrackList.length
        if (drawerTab === "subtitle") return subtitleTrackList.length
        if (drawerTab === "speed") return speedOptions.length
        return 1 // decoder: hwdec toggle row
    }

    function openDrawer(tab) {
        drawerTab = tab || "audio"
        drawerOpen = true
        drawerRowIndex = 0
        osdVisible = true
        osdTimer.stop()
        if (drawerTab === "audio") {
            for (var i = 0; i < audioTrackList.length; ++i) {
                if (audioTrackList[i].selected) { drawerRowIndex = i; break }
            }
        } else if (drawerTab === "subtitle") {
            for (var j = 0; j < subtitleTrackList.length; ++j) {
                if (subtitleTrackList[j].selected) { drawerRowIndex = j; break }
            }
        } else if (drawerTab === "speed" && player) {
            for (var k = 0; k < speedOptions.length; ++k) {
                if (Math.abs(speedOptions[k] - Number(player.playbackSpeed)) < 0.02) {
                    drawerRowIndex = k
                    break
                }
            }
        } else if (drawerTab === "decoder") {
            refreshDiagnostics()
        }
        requestPageFocus(videoPlayerPage)
    }

    function closeDrawer() {
        drawerOpen = false
        wakeOsd()
    }

    function switchDrawerTab(delta) {
        var idx = 0
        for (var i = 0; i < drawerTabs.length; ++i) {
            if (drawerTabs[i].id === drawerTab) { idx = i; break }
        }
        idx = (idx + delta + drawerTabs.length) % drawerTabs.length
        openDrawer(drawerTabs[idx].id)
    }

    function togglePlayPause() {
        if (!enginePlaying) {
            replayCurrent()
            return
        }
        mediaService.togglePlayPause()
        showNotice(enginePaused ? "继续播放" : "已暂停")
    }

    function replayCurrent() {
        playbackEnded = false
        renderTimedOut = false
        hasStarted = true
        resultFocusIndex = 0
        mediaService.replayCurrent()
        wakeOsd()
    }

    function seekTo(targetSec) {
        var clamped = Math.max(0, Math.min(durationSec > 0 ? durationSec - 0.5 : Math.max(0, targetSec), targetSec))
        if (player)
            player.seek(Math.round(clamped))
        if (mediaService)
            mediaService.positionSec = Math.round(clamped)
        wakeOsd()
    }

    function seekBy(deltaSec) {
        if (durationSec <= 0 && deltaSec > 0)
            return
        seekTo(positionSec + deltaSec)
        showNotice((deltaSec > 0 ? "快进 " : "快退 ") + Math.abs(deltaSec) + " 秒")
    }

    function changeVolume(delta) {
        if (systemService && typeof systemService.adjustVolume === "function") {
            systemService.adjustVolume(delta)
        } else if (player) {
            var next = Math.max(0, Math.min(100, Number(player.volume) + delta))
            player.volume = next
            showNotice("音量 " + next + "%")
            return
        }
        wakeOsd()
    }

    function toggleMute() {
        if (systemService && typeof systemService.toggleMute === "function") {
            systemService.toggleMute()
            showNotice(systemService.isMuted ? "已静音" : "已取消静音")
        } else if (player) {
            player.volume = player.volume > 0 ? 0 : 100
            showNotice(player.volume === 0 ? "已静音" : "已恢复音量")
        }
    }

    function cycleAudio() {
        if (!player) return
        player.cycleAudioTrack()
        showNotice("音轨：" + player.currentAudioTrack)
    }

    function cycleSubtitles() {
        if (!player) return
        player.cycleSubtitleTrack()
        showNotice("字幕：" + player.currentSubtitleTrack)
    }

    function cycleSpeed() {
        if (!player) return
        player.cyclePlaybackSpeed()
        showNotice("播放速度 " + speedText())
    }

    function activateDrawerRow() {
        if (drawerTab === "audio") {
            if (drawerRowIndex >= 0 && drawerRowIndex < audioTrackList.length && player) {
                var aTrack = audioTrackList[drawerRowIndex]
                if (typeof player.selectAudioTrack === "function")
                    player.selectAudioTrack(Number(aTrack.id))
                showNotice("音轨：" + (aTrack.label || "已切换"))
            }
        } else if (drawerTab === "subtitle") {
            if (drawerRowIndex >= 0 && drawerRowIndex < subtitleTrackList.length && player) {
                var sTrack = subtitleTrackList[drawerRowIndex]
                if (typeof player.selectSubtitleTrack === "function")
                    player.selectSubtitleTrack(Number(sTrack.id))
                showNotice("字幕：" + (sTrack.label || "已切换"))
            }
        } else if (drawerTab === "speed") {
            if (drawerRowIndex >= 0 && drawerRowIndex < speedOptions.length && player) {
                player.playbackSpeed = speedOptions[drawerRowIndex]
                showNotice("播放速度 " + speedText())
            }
        } else if (drawerTab === "decoder") {
            if (player) {
                player.hwdecEnabled = !player.hwdecEnabled
                refreshDiagnostics()
                showNotice(player.hwdecEnabled ? "已尝试开启 GPU 硬解" : "已切换为软件解码")
            }
        }
    }

    function activateFocusedControl() {
        if (controlRow === 0) {
            togglePlayPause()
            return
        }
        var item = controlItems[focusedControlIndex]
        if (!item) return
        if (item.id === "seekBack") seekBy(-10)
        else if (item.id === "playPause") togglePlayPause()
        else if (item.id === "seekForward") seekBy(10)
        else if (item.id === "volume") toggleMute()
        else if (item.id === "audio") openDrawer("audio")
        else if (item.id === "subtitle") openDrawer("subtitle")
        else if (item.id === "speed") openDrawer("speed")
        else if (item.id === "decoder") openDrawer("decoder")
    }

    function closeWithStop() {
        drawerOpen = false
        controlFocusActive = false
        mediaService.stop()
        backRequested()
    }

    function startPlayback() {
        requestPageFocus(videoPlayerPage)
        hasStarted = true
        playbackEnded = false
        renderTimedOut = false
        drawerOpen = false
        controlFocusActive = false
        osdVisible = true
        refreshDiagnostics()
        wakeOsd()
    }

    function focusDefaultFocus() {
        requestPageFocus(videoPlayerPage)
    }

    function restoreFocusContext(ctx) {
        requestPageFocus(videoPlayerPage)
    }

    // -------------------------------------------------------------------------
    // 统一输入处理器（遥控器 / 手柄 / 键盘）
    // -------------------------------------------------------------------------
    function handleDpadLeft() {
        if (resultCardVisible) {
            resultFocusIndex = 0
            return
        }
        if (drawerOpen) {
            switchDrawerTab(-1)
            return
        }
        if (controlFocusActive) {
            wakeOsd()
            if (controlRow === 0) {
                seekBy(-10)
            } else {
                focusedControlIndex = Math.max(0, focusedControlIndex - 1)
            }
            return
        }
        seekBy(-10)
    }

    function handleDpadRight() {
        if (resultCardVisible) {
            resultFocusIndex = 1
            return
        }
        if (drawerOpen) {
            switchDrawerTab(1)
            return
        }
        if (controlFocusActive) {
            wakeOsd()
            if (controlRow === 0) {
                seekBy(10)
            } else {
                focusedControlIndex = Math.min(controlItems.length - 1, focusedControlIndex + 1)
            }
            return
        }
        seekBy(10)
    }

    function handleDpadUp() {
        if (resultCardVisible) return
        if (drawerOpen) {
            var count = drawerRowCount()
            if (count > 0)
                drawerRowIndex = (drawerRowIndex - 1 + count) % count
            return
        }
        changeVolume(5)
    }

    function handleDpadDown() {
        if (resultCardVisible) return
        if (drawerOpen) {
            var count = drawerRowCount()
            if (count > 0)
                drawerRowIndex = (drawerRowIndex + 1) % count
            return
        }
        changeVolume(-5)
    }

    function handleButtonA() {
        if (resultCardVisible) {
            if (resultFocusIndex === 0) replayCurrent()
            else closeWithStop()
            return true
        }
        if (drawerOpen) {
            activateDrawerRow()
            return true
        }
        if (controlFocusActive) {
            activateFocusedControl()
            return true
        }
        togglePlayPause()
        return true
    }

    function handleButtonX() {
        if (resultCardVisible) return false
        if (drawerOpen) closeDrawer()
        else openDrawer("audio")
        return true
    }

    function handleButtonY() {
        if (resultCardVisible) return false
        if (drawerOpen && drawerTab === "subtitle") closeDrawer()
        else openDrawer("subtitle")
        return true
    }

    function handleButtonL1() {
        if (drawerOpen) { switchDrawerTab(-1); return true }
        seekBy(-30)
        return true
    }

    function handleButtonR1() {
        if (drawerOpen) { switchDrawerTab(1); return true }
        seekBy(30)
        return true
    }

    // 返回 true 表示播放器内部消费了返回键；false 表示可以退出播放器返回上级视图。
    function handleBack() {
        if (scrubbing) {
            scrubbing = false
            wakeOsd()
            return true
        }
        if (drawerOpen) {
            closeDrawer()
            return true
        }
        if (controlFocusActive) {
            controlFocusActive = false
            wakeOsd()
            return true
        }
        return false
    }

    // -------------------------------------------------------------------------
    // 状态同步
    // -------------------------------------------------------------------------
    Connections {
        target: videoPlayerPage.player
        ignoreUnknownSignals: true

        function onDurationChanged() {
            if (player && player.durationSec > 0 && mediaService.durationSec !== player.durationSec)
                mediaService.durationSec = player.durationSec
        }

        function onPositionChanged() {
            if (player && mediaService.positionSec !== player.positionSec)
                mediaService.positionSec = player.positionSec
        }

        function onIsPlayingChanged() {
            if (!player) return
            if (player.isPlaying) {
                playbackEnded = false
                osdTimer.restart()
            } else if (hasStarted) {
                playbackEnded = true
                osdVisible = false
                drawerOpen = false
                controlFocusActive = false
            }
        }

        function onIsPausedChanged() {
            if (player && player.isPaused) {
                osdVisible = true
                osdTimer.stop()
            } else if (player && player.isPlaying) {
                osdTimer.restart()
            }
        }

        function onHwdecStatusChanged() {
            if (drawerOpen && drawerTab === "decoder")
                refreshDiagnostics()
        }
    }

    // -------------------------------------------------------------------------
    // 1. 全屏视频渲染层
    // -------------------------------------------------------------------------
    Rectangle {
        anchors.fill: parent
        color: "#000000"
        z: -2
    }

    Loader {
        id: videoLoader
        anchors.fill: parent
        z: 0
        active: videoPlayerPage.nativeVideoAvailable && (videoPlayerPage.visible || videoPlayerPage.enginePlaying)
        source: Qt.resolvedUrl("MpvVideoSurface.qml")
        onLoaded: {
            if (item) {
                item.playbackActive = Qt.binding(function() {
                    return videoPlayerPage.enginePlaying
                })
            }
        }
    }

    Image {
        id: posterFallback
        anchors.fill: parent
        source: mediaService ? mediaService.currentPoster : ""
        sourceSize: Qt.size(Math.min(1920, Math.max(1, Math.round(width))),
                            Math.min(1080, Math.max(1, Math.round(height))))
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        opacity: videoPlayerPage.videoFrameReady ? 0.0 : 0.48
        visible: opacity > 0.01
        z: 1
        Behavior on opacity { NumberAnimation { duration: 360; easing.type: Easing.OutCubic } }
    }

    // 柔和遮罩保证标题与控制栏可读性
    Rectangle {
        anchors.fill: parent
        z: 2
        opacity: (videoPlayerPage.osdVisible && !videoPlayerPage.resultCardVisible) ? 1.0 : 0.0
        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        gradient: Gradient {
            orientation: Gradient.Vertical
            GradientStop { position: 0.0; color: Qt.rgba(0.08, 0.07, 0.06, 0.78) }
            GradientStop { position: 0.24; color: Qt.rgba(0.08, 0.07, 0.06, 0.0) }
            GradientStop { position: 0.68; color: Qt.rgba(0.08, 0.07, 0.06, 0.0) }
            GradientStop { position: 1.0; color: Qt.rgba(0.08, 0.07, 0.06, 0.86) }
        }
    }

    // 全局点击层：单击显隐 OSD，双击播放/暂停
    MouseArea {
        anchors.fill: parent
        z: 3
        hoverEnabled: true
        cursorShape: (videoPlayerPage.osdVisible || videoPlayerPage.drawerOpen) ? Qt.ArrowCursor : Qt.BlankCursor
        onClicked: {
            if (videoPlayerPage.drawerOpen) {
                videoPlayerPage.closeDrawer()
            } else if (videoPlayerPage.osdVisible) {
                videoPlayerPage.controlFocusActive = false
                videoPlayerPage.osdVisible = false
            } else {
                videoPlayerPage.wakeOsd()
            }
        }
        onDoubleClicked: videoPlayerPage.togglePlayPause()
        onPositionChanged: {
            if (!videoPlayerPage.osdVisible)
                videoPlayerPage.wakeOsd()
        }
    }

    // -------------------------------------------------------------------------
    // 2. 加载指示
    // -------------------------------------------------------------------------
    Rectangle {
        id: loadingCard
        anchors.centerIn: parent
        width: theme.scale.w(210)
        height: theme.scale.h(112)
        radius: theme.pageModalRadius
        color: videoPlayerPage.panelGlass
        border.width: 1
        border.color: videoPlayerPage.mediaLine
        visible: videoPlayerPage.hasStarted
                 && videoPlayerPage.enginePlaying
                 && !videoPlayerPage.videoFrameReady
                 && !videoPlayerPage.renderTimedOut
        z: 5

        Column {
            anchors.centerIn: parent
            spacing: theme.scale.h(12)

            Rectangle {
                id: spinnerDot
                width: theme.scale.w(28)
                height: width
                radius: width / 2
                color: "transparent"
                border.width: 2.5
                border.color: Qt.rgba(videoPlayerPage.mediaInk.r, videoPlayerPage.mediaInk.g, videoPlayerPage.mediaInk.b, 0.25)
                anchors.horizontalCenter: parent.horizontalCenter

                Rectangle {
                    width: theme.scale.w(8)
                    height: width
                    radius: width / 2
                    color: videoPlayerPage.accentSoft
                    anchors.top: parent.top
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.topMargin: -2
                }

                NumberAnimation on rotation {
                    running: loadingCard.visible
                    loops: Animation.Infinite
                    from: 0
                    to: 360
                    duration: 950
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "正在打开视频..."
                font.family: videoPlayerPage.fontMain
                font.pixelSize: theme.pageRowSubtitleSize
                color: videoPlayerPage.mediaInkMuted
            }
        }
    }

    // -------------------------------------------------------------------------
    // 3. 暂停中央按钮（OSD 隐藏时轻提示）
    // -------------------------------------------------------------------------
    Rectangle {
        anchors.centerIn: parent
        width: theme.scale.w(78)
        height: width
        radius: width / 2
        color: videoPlayerPage.panelGlass
        border.width: 1
        border.color: videoPlayerPage.mediaLine
        visible: videoPlayerPage.enginePaused
                 && !videoPlayerPage.osdVisible
                 && !videoPlayerPage.drawerOpen
                 && !videoPlayerPage.resultCardVisible
        z: 6

        LineGlyph {
            anchors.centerIn: parent
            width: theme.scale.w(30)
            height: width
            kind: "play"
            stroke: videoPlayerPage.mediaInk
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                mediaService.togglePlayPause()
                wakeOsd()
            }
        }
    }

    // -------------------------------------------------------------------------
    // 4. 顶部信息栏
    // -------------------------------------------------------------------------
    Item {
        id: topBar
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: theme.scale.h(100)
        opacity: (videoPlayerPage.osdVisible && !videoPlayerPage.resultCardVisible) ? 1.0 : 0.0
        visible: opacity > 0.01
        y: videoPlayerPage.osdVisible ? 0 : -theme.scale.h(10)
        z: 10

        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        Behavior on y { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

        Row {
            anchors.left: parent.left
            anchors.leftMargin: theme.scale.w(36)
            anchors.verticalCenter: parent.verticalCenter
            spacing: theme.scale.w(16)

            Rectangle {
                width: theme.pageControlHeight
                height: width
                radius: width / 2
                color: backHover.hovered ? videoPlayerPage.mediaPillHover : videoPlayerPage.mediaPillBg
                border.width: 1
                border.color: videoPlayerPage.mediaLine
                anchors.verticalCenter: parent.verticalCenter

                HoverHandler { id: backHover }
                Behavior on color { ColorAnimation { duration: theme.animDurationFast } }

                LineGlyph {
                    anchors.centerIn: parent
                    width: theme.scale.w(20)
                    height: width
                    kind: "chevron-left"
                    stroke: videoPlayerPage.mediaInk
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: videoPlayerPage.closeWithStop()
                }
            }

            Column {
                anchors.verticalCenter: parent.verticalCenter
                spacing: theme.scale.h(2)

                Text {
                    text: mediaService.currentTitle || "正在播放"
                    width: Math.min(implicitWidth, videoPlayerPage.width * 0.56)
                    font.family: videoPlayerPage.fontMain
                    font.pixelSize: theme.scale.font(22)
                    font.weight: Font.DemiBold
                    color: videoPlayerPage.mediaInk
                    elide: Text.ElideRight
                }

                Text {
                    readonly property string metaLine: {
                        var parts = []
                        if (mediaService && mediaService.currentResolution)
                            parts.push(mediaService.currentResolution)
                        if (player && player.currentAudioTrack && player.currentAudioTrack !== "无音频")
                            parts.push(player.currentAudioTrack)
                        return parts.join("  ·  ")
                    }
                    visible: metaLine.length > 0
                    text: metaLine
                    font.family: videoPlayerPage.fontMain
                    font.pixelSize: theme.pageMetaSize
                    color: videoPlayerPage.mediaInkMuted
                }
            }
        }

        Row {
            anchors.right: parent.right
            anchors.rightMargin: theme.scale.w(36)
            anchors.verticalCenter: parent.verticalCenter
            spacing: theme.scale.w(12)

            // 解码状态徽章（真实 libmpv 运行态）
            Rectangle {
                height: theme.scale.h(30)
                width: decoderBadgeRow.implicitWidth + theme.scale.w(22)
                radius: height / 2
                color: videoPlayerPage.panelGlass
                border.width: 1
                border.color: videoPlayerPage.hwdecFallbackActive
                    ? Qt.rgba(theme.warningSoft.r, theme.warningSoft.g, theme.warningSoft.b, 0.55)
                    : (videoPlayerPage.hwdecIsActiveHardware
                        ? Qt.rgba(theme.accentWarmSoft.r, theme.accentWarmSoft.g, theme.accentWarmSoft.b, 0.55)
                        : videoPlayerPage.mediaLine)
                anchors.verticalCenter: parent.verticalCenter

                Row {
                    id: decoderBadgeRow
                    anchors.centerIn: parent
                    spacing: theme.scale.w(6)

                    Rectangle {
                        width: theme.scale.w(7)
                        height: width
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: videoPlayerPage.hwdecFallbackActive
                            ? theme.warningSoft
                            : (videoPlayerPage.hwdecIsActiveHardware ? theme.successSoft : videoPlayerPage.mediaInkMuted)
                    }

                    Text {
                        text: videoPlayerPage.activeDecoderText
                        font.family: videoPlayerPage.fontMain
                        font.pixelSize: theme.pageMetaSize
                        font.weight: Font.Medium
                        color: videoPlayerPage.mediaInk
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: videoPlayerPage.openDrawer("decoder")
                }
            }

            Text {
                text: Qt.formatTime(videoPlayerPage.currentTime, "hh:mm")
                font.family: videoPlayerPage.fontMain
                font.pixelSize: theme.scale.font(16)
                font.weight: Font.Medium
                color: videoPlayerPage.mediaInkMuted
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    // -------------------------------------------------------------------------
    // 5. 底部悬浮控制栏（严格复刻 MusicPage 药丸与轨道规范）
    // -------------------------------------------------------------------------
    Rectangle {
        id: bottomDock
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: theme.scale.w(36)
        anchors.rightMargin: theme.scale.w(36)
        anchors.bottomMargin: videoPlayerPage.bottomActionBarInset + theme.scale.h(20)
        height: theme.scale.h(124)
        radius: theme.pageModalRadius
        color: videoPlayerPage.panelGlass
        border.width: 1
        border.color: videoPlayerPage.mediaLine
        opacity: (videoPlayerPage.osdVisible && !videoPlayerPage.resultCardVisible) ? 1.0 : 0.0
        visible: opacity > 0.01
        z: 10

        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        Behavior on anchors.bottomMargin { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

        MouseArea { anchors.fill: parent }

        Column {
            anchors.fill: parent
            anchors.leftMargin: theme.scale.w(28)
            anchors.rightMargin: theme.scale.w(28)
            anchors.topMargin: theme.scale.h(20)
            anchors.bottomMargin: theme.scale.h(16)
            spacing: theme.scale.h(16)

            // 第一行：时间轴进度条（controlRow = 0）
            Row {
                width: parent.width
                height: theme.scale.h(24)
                spacing: theme.scale.w(14)

                Text {
                    text: videoPlayerPage.timeText(videoPlayerPage.displaySec)
                    width: theme.scale.w(68)
                    font.family: videoPlayerPage.fontMain
                    font.pixelSize: theme.pageMetaSize
                    font.weight: Font.Medium
                    color: videoPlayerPage.mediaInk
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item {
                    id: timeline
                    width: Math.max(theme.scale.w(120), parent.width - theme.scale.w(164))
                    height: parent.height
                    anchors.verticalCenter: parent.verticalCenter
                    readonly property bool timelineFocused: videoPlayerPage.controlFocusActive && videoPlayerPage.controlRow === 0

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: timeline.timelineFocused ? theme.scale.h(10) : theme.scale.h(6)
                        radius: height / 2
                        color: Qt.rgba(videoPlayerPage.mediaInk.r, videoPlayerPage.mediaInk.g, videoPlayerPage.mediaInk.b, 0.22)
                        border.width: timeline.timelineFocused ? theme.shellFocusBorderWidth : 0
                        border.color: videoPlayerPage.mediaInk

                        Rectangle {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: parent.width * videoPlayerPage.displayProgress
                            radius: parent.radius
                            color: videoPlayerPage.accent
                        }
                    }

                    Rectangle {
                        x: Math.max(0, Math.min(parent.width - width, parent.width * videoPlayerPage.displayProgress - width / 2))
                        anchors.verticalCenter: parent.verticalCenter
                        width: (videoPlayerPage.scrubbing || timeline.timelineFocused) ? theme.scale.w(16) : theme.scale.w(12)
                        height: width
                        radius: width / 2
                        color: videoPlayerPage.mediaInk
                        Behavior on width { NumberAnimation { duration: 120 } }
                    }

                    Rectangle {
                        visible: videoPlayerPage.scrubbing
                        x: Math.max(0, Math.min(parent.width - width, parent.width * videoPlayerPage.displayProgress - width / 2))
                        y: -theme.scale.h(36)
                        width: scrubLabel.implicitWidth + theme.scale.w(18)
                        height: theme.scale.h(26)
                        radius: height / 2
                        color: theme.paperElevated
                        border.width: 1
                        border.color: theme.hairline

                        Text {
                            id: scrubLabel
                            anchors.centerIn: parent
                            text: videoPlayerPage.timeText(videoPlayerPage.displaySec)
                            font.family: videoPlayerPage.fontMain
                            font.pixelSize: theme.pageMetaSize
                            font.weight: Font.DemiBold
                            color: theme.ink
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        anchors.topMargin: -theme.scale.h(10)
                        anchors.bottomMargin: -theme.scale.h(10)
                        cursorShape: Qt.PointingHandCursor
                        onPressed: function(mouse) {
                            videoPlayerPage.scrubbing = true
                            videoPlayerPage.scrubPosition = Math.max(0, Math.min(1.0, mouse.x / timeline.width))
                            videoPlayerPage.wakeOsd()
                        }
                        onPositionChanged: function(mouse) {
                            if (pressed)
                                videoPlayerPage.scrubPosition = Math.max(0, Math.min(1.0, mouse.x / timeline.width))
                        }
                        onReleased: {
                            if (videoPlayerPage.scrubbing) {
                                var pct = videoPlayerPage.scrubPosition
                                videoPlayerPage.scrubbing = false
                                videoPlayerPage.seekTo(pct * videoPlayerPage.durationSec)
                            }
                        }
                    }
                }

                Text {
                    text: videoPlayerPage.timeText(videoPlayerPage.durationSec)
                    width: theme.scale.w(68)
                    font.family: videoPlayerPage.fontMain
                    font.pixelSize: theme.pageMetaSize
                    color: videoPlayerPage.mediaInkMuted
                    horizontalAlignment: Text.AlignRight
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // 第二行：仅保留纯只读播放状态与音量指示（传输/音轨/字幕/音量全部由按键控制，消除冗余软件按钮）
            Item {
                width: parent.width
                height: theme.scale.h(34)

                Row {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: theme.scale.w(14)

                    LineGlyph {
                        width: theme.scale.w(18)
                        height: width
                        kind: (videoPlayerPage.enginePlaying && !videoPlayerPage.enginePaused) ? "pause" : "play"
                        stroke: videoPlayerPage.mediaInk
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: (videoPlayerPage.enginePlaying && !videoPlayerPage.enginePaused) ? "正在播放" : "已暂停"
                        font.family: videoPlayerPage.fontMain
                        font.pixelSize: theme.pageMetaSize
                        font.weight: Font.Medium
                        color: videoPlayerPage.mediaInk
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        visible: videoPlayerPage.playbackSpeed !== 1.0
                        text: videoPlayerPage.speedText()
                        font.family: videoPlayerPage.fontMain
                        font.pixelSize: theme.pageMetaSize
                        color: videoPlayerPage.mediaInkMuted
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                // 右侧：纯只读音量与静音指示（不进入焦点链，不可点击）
                Row {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: theme.scale.w(10)

                    LineGlyph {
                        width: theme.scale.w(18)
                        height: width
                        kind: (videoPlayerPage.effectiveMuted || videoPlayerPage.effectiveVolume === 0) ? "volume-off" : "volume"
                        stroke: videoPlayerPage.effectiveMuted ? videoPlayerPage.mediaInkMuted : videoPlayerPage.mediaInk
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: videoPlayerPage.effectiveMuted ? "静音" : (videoPlayerPage.effectiveVolume + "%")
                        font.family: videoPlayerPage.fontMain
                        font.pixelSize: theme.pageMetaSize
                        color: videoPlayerPage.mediaInkMuted
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 6. 统一右侧菜单抽屉（复用 AetherisModalFrame，严格对齐 MusicPage 队列抽屉）
    // -------------------------------------------------------------------------
    AetherisModalFrame {
        id: sideDrawer
        anchors.fill: parent
        z: 18
        theme: videoPlayerPage.theme
        open: videoPlayerPage.drawerOpen
        mode: "drawer"
        drawerWidth: theme.scale.w(460)
        bottomInset: videoPlayerPage.bottomActionBarInset
        title: {
            if (videoPlayerPage.drawerTab === "audio") return "音轨"
            if (videoPlayerPage.drawerTab === "subtitle") return "字幕"
            if (videoPlayerPage.drawerTab === "speed") return "播放倍速"
            return "解码与诊断"
        }
        subtitle: mediaService.currentTitle || ""
        showCloseButton: false
        onCloseRequested: videoPlayerPage.closeDrawer()

        Column {
            anchors.fill: parent
            spacing: theme.scale.h(14)

            // 顶部分类页签
            Row {
                width: parent.width
                spacing: theme.scale.w(8)

                Repeater {
                    model: videoPlayerPage.drawerTabs
                    delegate: ActionPillButton {
                        required property var modelData
                        theme: videoPlayerPage.theme
                        label: modelData.label
                        active: videoPlayerPage.drawerTab === modelData.id
                        minWidth: theme.scale.w(78)
                        padH: theme.scale.w(14)
                        onActivated: videoPlayerPage.openDrawer(modelData.id)
                    }
                }
            }

            // 内容区
            Flickable {
                width: parent.width
                height: Math.max(theme.scale.h(120), parent.height - theme.pageControlHeight - theme.scale.h(14))
                contentWidth: width
                contentHeight: drawerColumn.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: drawerColumn
                    width: parent.width
                    spacing: theme.scale.h(8)

                    // ---- 音轨 ----
                    AetherisEmptyState {
                        visible: videoPlayerPage.drawerTab === "audio" && videoPlayerPage.audioTrackList.length === 0
                        width: parent.width
                        theme: videoPlayerPage.theme
                        glyph: "audiotrack"
                        title: "未检测到可选音轨"
                        description: "当前媒体文件可能不包含音频流或尚未加载完成"
                    }

                    Repeater {
                        model: videoPlayerPage.drawerTab === "audio" ? videoPlayerPage.audioTrackList : []
                        delegate: DrawerOptionRow {
                            required property var modelData
                            required property int index
                            width: parent.width
                            title: modelData.label || ("音轨 #" + modelData.id)
                            subtitle: modelData.codec ? (modelData.codec + (modelData.channels ? (" · " + modelData.channels + " 声道") : "")) : ""
                            selected: modelData.selected === true
                            focused: videoPlayerPage.drawerRowIndex === index
                            onActivated: {
                                videoPlayerPage.drawerRowIndex = index
                                videoPlayerPage.activateDrawerRow()
                            }
                        }
                    }

                    // ---- 字幕 ----
                    Repeater {
                        model: videoPlayerPage.drawerTab === "subtitle" ? videoPlayerPage.subtitleTrackList : []
                        delegate: DrawerOptionRow {
                            required property var modelData
                            required property int index
                            width: parent.width
                            title: modelData.label || ("字幕 #" + modelData.id)
                            subtitle: modelData.external ? "外挂字幕" : (modelData.codec || "")
                            selected: modelData.selected === true
                            focused: videoPlayerPage.drawerRowIndex === index
                            onActivated: {
                                videoPlayerPage.drawerRowIndex = index
                                videoPlayerPage.activateDrawerRow()
                            }
                        }
                    }

                    PluginExtensionSlot {
                        visible: videoPlayerPage.drawerTab === "subtitle"
                        width: parent.width
                        theme: videoPlayerPage.theme
                        systemService: videoPlayerPage.systemService
                        entrypointKind: "video_subtitle_provider"
                        sectionTitle: "字幕扩展"
                        displayMode: "rows"
                        contextPayload: ({
                            path: mediaService ? String(mediaService.currentPath || "") : "",
                            title: mediaService ? String(mediaService.currentTitle || "") : ""
                        })
                        onActionResult: function(ok, msg, data) {
                            if (ok && data && data.data && data.data.subtitle_path && player && player.addExternalSubtitle) {
                                player.addExternalSubtitle(String(data.data.subtitle_path))
                            }
                        }
                        onToastRequested: function(msg) { videoPlayerPage.toastRequested(msg) }
                    }

                    // ---- 倍速 ----
                    Repeater {
                        model: videoPlayerPage.drawerTab === "speed" ? videoPlayerPage.speedOptions : []
                        delegate: DrawerOptionRow {
                            required property real modelData
                            required property int index
                            width: parent.width
                            title: (Math.round(modelData * 100) / 100).toString() + "x"
                            subtitle: Math.abs(modelData - 1.0) < 0.01 ? "正常速度" : ""
                            selected: videoPlayerPage.player && Math.abs(Number(videoPlayerPage.player.playbackSpeed) - modelData) < 0.02
                            focused: videoPlayerPage.drawerRowIndex === index
                            onActivated: {
                                videoPlayerPage.drawerRowIndex = index
                                videoPlayerPage.activateDrawerRow()
                            }
                        }
                    }

                    // ---- 解码与扩展 ----
                    Column {
                        visible: videoPlayerPage.drawerTab === "decoder"
                        width: parent.width
                        spacing: theme.scale.h(10)

                        DrawerOptionRow {
                            width: parent.width
                            title: videoPlayerPage.hwdecEnabledFlag ? "优先使用硬件加速解码" : "当前为软件兼容解码"
                            subtitle: videoPlayerPage.hwdecFallbackActive
                                ? (videoPlayerPage.player ? String(videoPlayerPage.player.hwdecFallbackReason || "已自动回退至软件解码") : "已回退")
                                : (videoPlayerPage.hwdecEnabledFlag ? ("策略: " + (videoPlayerPage.player ? videoPlayerPage.player.configuredHwdec : "vaapi,vaapi-copy,auto-safe")) : "使用 CPU 解码")
                            selected: videoPlayerPage.hwdecEnabledFlag && !videoPlayerPage.hwdecFallbackActive
                            focused: videoPlayerPage.drawerRowIndex === 0
                            onActivated: {
                                videoPlayerPage.drawerRowIndex = 0
                                videoPlayerPage.activateDrawerRow()
                            }
                        }

                        Rectangle {
                            width: parent.width
                            height: diagGrid.implicitHeight + theme.scale.h(24)
                            radius: theme.pageRowRadius
                            color: theme.paperCard
                            border.width: 1
                            border.color: theme.hairline

                            Column {
                                id: diagGrid
                                anchors.fill: parent
                                anchors.margins: theme.scale.w(14)
                                spacing: theme.scale.h(8)

                                DiagRow { label: "当前解码器"; value: videoPlayerPage.activeDecoderText }
                                DiagRow { label: "渲染后端"; value: String(videoPlayerPage.diagnosticsMap.glRenderer || "--") }
                                DiagRow { label: "分辨率"; value: String(videoPlayerPage.diagnosticsMap.resolution || "--") }
                                DiagRow { label: "视频编码"; value: String(videoPlayerPage.diagnosticsMap.videoCodec || "--") }
                                DiagRow { label: "音频编码"; value: String(videoPlayerPage.diagnosticsMap.audioCodec || "--") }
                                DiagRow { label: "字幕状态"; value: String(videoPlayerPage.diagnosticsMap.subtitle || "--") }
                                DiagRow { label: "音画同步"; value: String(videoPlayerPage.diagnosticsMap.avSync || "--") }
                                DiagRow { label: "缓存时长"; value: String(videoPlayerPage.diagnosticsMap.cacheBuffer || "--") }
                            }
                        }

                        PluginExtensionSlot {
                            width: parent.width
                            theme: videoPlayerPage.theme
                            systemService: videoPlayerPage.systemService
                            entrypointKind: "video_decoder_provider"
                            sectionTitle: "解码扩展"
                            displayMode: "rows"
                            contextPayload: ({
                                hwdecStatus: videoPlayerPage.hwdecStatus,
                                path: mediaService ? String(mediaService.currentPath || "") : ""
                            })
                            onActionResult: function(ok, msg, data) {
                                if (ok && data && data.data && data.data.playback_options && player && player.applyPluginPlaybackOptions) {
                                    player.applyPluginPlaybackOptions(data.data.playback_options)
                                    videoPlayerPage.refreshDiagnostics()
                                }
                            }
                            onToastRequested: function(msg) { videoPlayerPage.toastRequested(msg) }
                        }

                        PluginExtensionSlot {
                            width: parent.width
                            theme: videoPlayerPage.theme
                            systemService: videoPlayerPage.systemService
                            entrypointKind: "video_action"
                            sectionTitle: "视频动作扩展"
                            displayMode: "rows"
                            contextPayload: ({
                                path: mediaService ? String(mediaService.currentPath || "") : "",
                                title: mediaService ? String(mediaService.currentTitle || "") : ""
                            })
                            onToastRequested: function(msg) { videoPlayerPage.toastRequested(msg) }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 7. 操作反馈胶囊
    // -------------------------------------------------------------------------
    Rectangle {
        id: noticePill
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: bottomDock.top
        anchors.bottomMargin: theme.scale.h(14)
        width: noticeLabel.implicitWidth + theme.scale.w(32)
        height: theme.scale.h(34)
        radius: height / 2
        color: videoPlayerPage.panelGlass
        border.width: 1
        border.color: videoPlayerPage.mediaLine
        opacity: videoPlayerPage.noticeText !== "" ? 1.0 : 0.0
        visible: opacity > 0.01
        z: 20

        Behavior on opacity { NumberAnimation { duration: 160 } }

        Text {
            id: noticeLabel
            anchors.centerIn: parent
            text: videoPlayerPage.noticeText
            font.family: videoPlayerPage.fontMain
            font.pixelSize: theme.pageRowSubtitleSize
            font.weight: Font.Medium
            color: videoPlayerPage.mediaInk
        }
    }

    // -------------------------------------------------------------------------
    // 8. 播放结束 / 无法播放结果卡片（严格遵循 MusicPage 弹窗规范）
    // -------------------------------------------------------------------------
    Rectangle {
        anchors.centerIn: parent
        width: theme.scale.w(440)
        height: resultContent.implicitHeight + theme.scale.h(64)
        radius: theme.pageModalRadius
        color: theme.paperElevated
        border.width: 1
        border.color: theme.hairline
        visible: videoPlayerPage.resultCardVisible
        z: 22

        Column {
            id: resultContent
            anchors.centerIn: parent
            width: parent.width - theme.scale.w(64)
            spacing: theme.scale.h(14)

            LineGlyph {
                anchors.horizontalCenter: parent.horizontalCenter
                width: theme.scale.w(34)
                height: width
                kind: videoPlayerPage.renderTimedOut ? "alert" : "replay-10"
                stroke: videoPlayerPage.renderTimedOut ? theme.dangerSoft : theme.accentWarm
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: videoPlayerPage.renderTimedOut ? "无法播放此视频" : "播放结束"
                font.family: videoPlayerPage.fontMain
                font.pixelSize: theme.pageModalTitleSize
                font.weight: Font.DemiBold
                color: theme.ink
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: videoPlayerPage.renderTimedOut
                    ? "视频渲染未能启动，请检查文件是否存在或解码器是否可用。"
                    : (mediaService.currentTitle || "视频")
                font.family: videoPlayerPage.fontMain
                font.pixelSize: theme.pageRowSubtitleSize
                color: theme.inkSecondary
                wrapMode: Text.Wrap
                elide: Text.ElideRight
                maximumLineCount: 2
            }

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: theme.scale.w(12)

                ActionPillButton {
                    theme: videoPlayerPage.theme
                    variant: "primary"
                    label: videoPlayerPage.renderTimedOut ? "重试播放" : "重新播放"
                    focused: videoPlayerPage.resultCardVisible && videoPlayerPage.resultFocusIndex === 0
                    onActivated: videoPlayerPage.replayCurrent()
                }

                ActionPillButton {
                    theme: videoPlayerPage.theme
                    variant: "secondary"
                    label: "返回"
                    focused: videoPlayerPage.resultCardVisible && videoPlayerPage.resultFocusIndex === 1
                    onActivated: videoPlayerPage.closeWithStop()
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 局部子组件
    // -------------------------------------------------------------------------
    component PlayerPill: Rectangle {
        id: pillRoot
        property string label: ""
        property string glyph: ""
        property bool primary: false
        property bool focused: false
        property bool active: false
        signal clicked()

        implicitWidth: Math.max(label.length > 0 ? theme.scale.w(78) : theme.pageControlHeight,
                                pillRow.implicitWidth + theme.scale.w(label.length > 0 ? 28 : 16))
        height: theme.pageControlHeight
        width: implicitWidth
        radius: height / 2

        color: {
            if (primary) return focused ? videoPlayerPage.accent : videoPlayerPage.mediaInk
            if (focused) return videoPlayerPage.mediaInk
            if (active) return Qt.rgba(videoPlayerPage.accent.r, videoPlayerPage.accent.g, videoPlayerPage.accent.b, 0.34)
            return pillHover.hovered ? videoPlayerPage.mediaPillHover : videoPlayerPage.mediaPillBg
        }
        border.width: focused ? theme.shellFocusBorderWidth : (primary ? 0 : 1)
        border.color: focused ? videoPlayerPage.focusRing : (active ? videoPlayerPage.accentSoft : videoPlayerPage.mediaLine)

        Behavior on color { ColorAnimation { duration: theme.animDurationFast } }
        Behavior on border.color { ColorAnimation { duration: theme.animDurationFast } }

        HoverHandler { id: pillHover }

        Row {
            id: pillRow
            anchors.centerIn: parent
            spacing: theme.scale.w(6)

            LineGlyph {
                visible: pillRoot.glyph.length > 0
                width: theme.scale.w(18)
                height: width
                anchors.verticalCenter: parent.verticalCenter
                kind: pillRoot.glyph
                stroke: (pillRoot.primary || pillRoot.focused) ? videoPlayerPage.stageBg : videoPlayerPage.mediaInk
            }

            Text {
                visible: pillRoot.label.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: pillRoot.label
                font.family: videoPlayerPage.fontMain
                font.pixelSize: theme.pageRowSubtitleSize
                font.weight: (pillRoot.primary || pillRoot.focused || pillRoot.active) ? Font.Medium : Font.Normal
                color: (pillRoot.primary || pillRoot.focused) ? videoPlayerPage.stageBg : videoPlayerPage.mediaInk
            }
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: pillRoot.clicked()
        }
    }

    component DrawerOptionRow: Rectangle {
        id: optRow
        property string title: ""
        property string subtitle: ""
        property bool selected: false
        property bool focused: false
        signal activated()

        height: subtitle.length > 0 ? theme.scale.h(62) : theme.scale.h(48)
        radius: theme.pageRowRadius
        color: focused ? theme.focusSurface : (selected ? theme.paperSunken : theme.paperCard)
        border.width: focused ? theme.shellFocusBorderWidth : 1
        border.color: focused ? theme.focusInk : (selected ? theme.accentWarm : theme.hairline)

        Row {
            anchors.fill: parent
            anchors.leftMargin: theme.scale.w(14)
            anchors.rightMargin: theme.scale.w(14)
            spacing: theme.scale.w(10)

            Column {
                width: parent.width - theme.scale.w(30)
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2

                Text {
                    width: parent.width
                    text: optRow.title
                    font.family: videoPlayerPage.fontMain
                    font.pixelSize: theme.pageNavTitleSize
                    font.weight: (optRow.selected || optRow.focused) ? Font.Medium : Font.Normal
                    color: optRow.selected ? theme.accentWarm : theme.ink
                    elide: Text.ElideRight
                }

                Text {
                    visible: optRow.subtitle.length > 0
                    width: parent.width
                    text: optRow.subtitle
                    font.family: videoPlayerPage.fontMain
                    font.pixelSize: theme.pageMetaSize
                    color: theme.inkMuted
                    elide: Text.ElideRight
                }
            }

            LineGlyph {
                visible: optRow.selected
                width: theme.scale.w(18)
                height: width
                anchors.verticalCenter: parent.verticalCenter
                kind: "check"
                stroke: theme.accentWarm
            }
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: optRow.activated()
        }
    }

    component DiagRow: Row {
        property string label: ""
        property string value: ""
        width: parent.width

        Text {
            width: parent.width * 0.36
            text: label
            font.family: videoPlayerPage.fontMain
            font.pixelSize: theme.pageMetaSize
            color: theme.inkMuted
        }
        Text {
            width: parent.width * 0.64
            text: value
            font.family: videoPlayerPage.fontMain
            font.pixelSize: theme.pageMetaSize
            color: theme.ink
            elide: Text.ElideRight
        }
    }

    // -------------------------------------------------------------------------
    // 9. 键盘输入分发
    // -------------------------------------------------------------------------
    Keys.onPressed: function(event) {
        wakeOsd()

        if (event.key === Qt.Key_Space || event.key === Qt.Key_Return
                || event.key === Qt.Key_Enter || event.key === Qt.Key_Select) {
            handleButtonA()
            event.accepted = true
            return
        }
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
        if (event.key === Qt.Key_M || event.key === Qt.Key_Menu) {
            handleButtonX()
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_A) {
            openDrawer("audio")
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_S) {
            openDrawer("subtitle")
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_T) {
            openDrawer("speed")
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_O) {
            openDrawer("decoder")
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_VolumeUp) {
            changeVolume(5)
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_VolumeDown) {
            changeVolume(-5)
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_VolumeMute) {
            toggleMute()
            event.accepted = true
            return
        }
    }
}
