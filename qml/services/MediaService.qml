import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 影视核心服务与接口 (MediaService)
// =============================================================================
// 职责：
// 1. 深度对接 NativeMediaEngine：全盘媒体扫描、TMDB/豆瓣元数据刮削、分集切片；
// 2. 维护大屏影视多媒体状态机 (Stopped / Playing / Paused)；
// 3. 封装播控接口：原生 mpv / Celluloid 硬解调起、断点续播、进度跳转；
// 4. 对接 Linux FreeDesktop MPRIS2 D-Bus 接口，与系统播放器双向同态；
// 5. 自动向 Shell 看板供给带剧目名字与进度条的动态切片预览流 (previewClips)。
// =============================================================================

QtObject {
    id: mediaService

    property var nativeEngine: (typeof NativeMediaEngine !== "undefined") ? NativeMediaEngine : null
    property var nativeBridge: null
    property var shellInterface: null
    property var orchestrator: null
    property var musicService: null

    // 播控状态: "stopped" | "playing" | "paused"
    property string playbackState: (nativeEngine && nativeEngine.isPlaying) ? "playing" : "stopped"
    property bool isPlaying: (playbackState === "playing")

    // 当前影视媒体元数据
    property string currentTitle: ""
    property string currentSubtitle: ""
    property string currentPoster: ""
    property string currentPath: ""
    property string currentResolution: ""
    property string currentAudioTrack: ""
    property string currentSubtitleTrack: "关闭字幕"

    // 播放时间与进度 (秒)
    property int durationSec: 0
    property int positionSec: 0
    readonly property real progress: (durationSec > 0) ? (positionSec * 1.0 / durationSec) : 0.0

    readonly property string formattedPosition: formatTime(positionSec)
    readonly property string formattedDuration: formatTime(durationSec)

    // -------------------------------------------------------------------------
    // 媒体库片单 (优先绑定 C++ NativeMediaEngine 扫描刮削结果，离线优雅回退)
    // -------------------------------------------------------------------------
    readonly property var mediaLibrary: (nativeEngine && nativeEngine.mediaList)
                                         ? nativeEngine.mediaList : []

    // -------------------------------------------------------------------------
    // Shell 联动：用于主页媒体中心悬停预览的切片流
    // -------------------------------------------------------------------------
    readonly property var previewClips: (nativeEngine && nativeEngine.previewClips)
                                        ? nativeEngine.previewClips : []

    readonly property bool isScanning: nativeEngine ? nativeEngine.isScanning : false
    readonly property string detectedPlayer: nativeEngine ? nativeEngine.detectedPlayer : "不可用"
    readonly property var scanSources: nativeEngine ? nativeEngine.scanSources : []

    // -------------------------------------------------------------------------
    // 内置安全回退片单与切片 (确保无原生引擎或纯 QML 测试环境零崩溃)
    // -------------------------------------------------------------------------
    // -------------------------------------------------------------------------
    // 播控动作与公共方法
    // -------------------------------------------------------------------------

    property int scanTaskId: -1

    function scanAll() {
        if (nativeEngine) {
            if (nativeEngine.isScanning) {
                NotificationCenter.showInfo("媒体扫描正在进行中")
                return
            }
            scanTaskId = TaskManager.begin("media.scan", "媒体扫描", 180000)
            TaskManager.registerCancel(scanTaskId, function() { nativeEngine.cancelScan() })
            FeatureStatus.set("media.library", FeatureStatus.busy, "正在扫描媒体库...")
            nativeEngine.scanAll()
        } else {
            FeatureStatus.set("media.library", FeatureStatus.unavailable, "原生媒体引擎不可用")
            NotificationCenter.showWarning("原生媒体引擎不可用，无法扫描媒体库")
        }
    }

    function updateLibraryStatus() {
        if (!nativeEngine) {
            FeatureStatus.set("media.library", FeatureStatus.unavailable, "原生媒体引擎不可用")
            return
        }
        if (nativeEngine.isScanning) {
            FeatureStatus.set("media.library", FeatureStatus.busy, "正在扫描媒体库...")
        } else if (mediaService.mediaLibrary.length > 0) {
            FeatureStatus.set("media.library", FeatureStatus.available,
                              "已索引 " + mediaService.mediaLibrary.length + " 个条目")
        } else {
            FeatureStatus.set("media.library", FeatureStatus.unavailable,
                              "媒体库为空（请添加媒体目录并扫描）")
        }
    }

    Component.onCompleted: updateLibraryStatus()

    function cancelScan() {
        if (nativeEngine) nativeEngine.cancelScan()
        if (scanTaskId >= 0) {
            var id = scanTaskId
            scanTaskId = -1
            TaskManager.cancel(id)
        }
    }

    function addScanSource(path, name) {
        if (nativeEngine) {
            nativeEngine.addScanSource(path, name)
        }
    }

    signal playerViewRequested()

    function playMedia(item) {
        if (!item) return false
        var itemPath = item.filePath || ""
        // 若影视入口传入的是纯音频文件，统一路由至本地音乐播放器
        if (musicService && typeof musicService.isAudioPath === "function" && musicService.isAudioPath(itemPath)) {
            return musicService.playLocalFile(itemPath, [], true)
        }
        currentTitle = item.title || ""
        currentSubtitle = item.description || ""
        currentPoster = item.poster || currentPoster
        currentPath = itemPath
        currentResolution = item.resolution || ""
        currentAudioTrack = item.audio || ""
        durationSec = item.durationSec || 0
        positionSec = item.watchedSec || 0

        if (orchestrator)
            orchestrator.notifyUserPlaybackIntent("video.library")

        // 只有真实内置播放器确认起播后才进入 playing，不拉起外部播放器窗口。
        var started = false
        if (nativeEngine && currentPath) {
            started = nativeEngine.playMedia(currentPath, currentTitle, true)
        }
        if (!started) {
            playbackState = "stopped"
            if (orchestrator) orchestrator.releaseFocus("video.library")
            NotificationCenter.showError("无法播放《" + (item.title || "未知影片") + "》：文件不存在或播放器不可用")
            return false
        }

        playbackState = "playing"
        syncWithShell()
        playTimer.restart()
        playerViewRequested()
        console.log("[MediaService] 启动内置视频播放器: " + item.title)
        return true
    }

    function playEpisode(showItem, episodeItem) {
        if (!showItem || !episodeItem) return
        var targetPath = episodeItem.filePath || showItem.filePath
        var combinedTitle = showItem.title + " · " + episodeItem.title
        currentTitle = combinedTitle
        currentPath = targetPath

        if (orchestrator)
            orchestrator.notifyUserPlaybackIntent("video.library")

        var started = false
        if (nativeEngine && targetPath) {
            started = nativeEngine.playMedia(targetPath, combinedTitle, true)
        }
        if (!started) {
            playbackState = "stopped"
            if (orchestrator) orchestrator.releaseFocus("video.library")
            NotificationCenter.showError("无法播放分集：" + combinedTitle)
            return
        }

        playbackState = "playing"
        syncWithShell()
        playTimer.restart()
        playerViewRequested()
        console.log("[MediaService] 启动内置播放器分集切片: " + combinedTitle)
    }

    function replayCurrent() {
        if (!currentPath) {
            NotificationCenter.showWarning("当前没有可重播的影片")
            return
        }
        positionSec = 0
        if (orchestrator)
            orchestrator.notifyUserPlaybackIntent("video.library")
        var started = false
        if (nativeEngine) {
            started = nativeEngine.playMedia(currentPath, currentTitle, false)
        }
        if (!started) {
            playbackState = "stopped"
            if (orchestrator) orchestrator.releaseFocus("video.library")
            NotificationCenter.showError("重播失败：视频文件不可用")
            return
        }
        playbackState = "playing"
        playTimer.restart()
        syncWithShell()
        playerViewRequested()
    }

    function togglePlayPause() {
        if (playbackState === "playing") {
            pause()
        } else {
            resume()
        }
    }

    function pause() {
        playbackState = "paused"
        playTimer.stop()
        if (orchestrator) {
            orchestrator.pause("video.library")
        } else if (nativeEngine) {
            nativeEngine.pausePlayback()
        }
        syncWithShell()
        console.log("[MediaService] 影视播放已暂停")
    }

    function resume() {
        playbackState = "playing"
        playTimer.start()
        if (orchestrator) {
            orchestrator.play("video.library")
        } else if (nativeEngine) {
            nativeEngine.resumePlayback()
        }
        syncWithShell()
        console.log("[MediaService] 影视恢复播放")
    }

    function stop() {
        playbackState = "stopped"
        playTimer.stop()
        positionSec = 0
        if (orchestrator) {
            orchestrator.stop("video.library")
        } else if (nativeEngine) {
            nativeEngine.stopPlayback()
        }
        syncWithShell()
        console.log("[MediaService] 影视播放已停止")
    }

    function seek(targetProgress) {
        var clamped = Math.max(0.0, Math.min(1.0, targetProgress))
        positionSec = Math.round(clamped * durationSec)
        if (nativeEngine) {
            nativeEngine.seek(positionSec)
        }
        syncWithShell()
    }

    function forward(seconds) {
        var sec = seconds || 15
        positionSec = Math.min(durationSec, positionSec + sec)
        if (nativeEngine) {
            nativeEngine.seekRelative(sec)
        }
    }

    function rewind(seconds) {
        var sec = seconds || 15
        positionSec = Math.max(0, positionSec - sec)
        if (nativeEngine) {
            nativeEngine.seekRelative(-sec)
        }
    }

    function cycleAudioTrack() {
        if (nativeEngine) {
            nativeEngine.cycleAudioTrack()
            currentAudioTrack = nativeEngine.currentAudioTrack
        }
    }

    function cycleSubtitleTrack() {
        if (nativeEngine) {
            nativeEngine.cycleSubtitleTrack()
            currentSubtitleTrack = nativeEngine.currentSubtitleTrack
        }
    }

    function launchExternalPlayer(path) {
        var target = path || currentPath
        if (nativeEngine) {
            return nativeEngine.playMedia(target, currentTitle, true)
        }
        return false
    }

    function syncWithShell() {
        if (shellInterface) {
            var tags = []
            if (currentResolution) tags.push(currentResolution)
            if (currentAudioTrack) tags.push(currentAudioTrack)
            if (progress > 0) tags.push("已观看 " + Math.round(progress * 100) + "%")
            if (playbackState === "playing") {
                tags.unshift("正在播放")
            } else if (playbackState === "paused") {
                tags.unshift("已暂停")
            }
            shellInterface.updateShelf(
                "media",
                currentTitle,
                tags,
                currentSubtitle,
                (playbackState === "playing") ? "继续观看 (" + formattedPosition + ")" : "启动播放 (" + detectedPlayer + ")",
                "media:play"
            )
        }
    }

    function formatTime(seconds) {
        if (isNaN(seconds) || seconds < 0) return "00:00"
        var h = Math.floor(seconds / 3600)
        var m = Math.floor((seconds % 3600) / 60)
        var s = Math.floor(seconds % 60)
        var mStr = (m < 10 ? "0" : "") + m
        var sStr = (s < 10 ? "0" : "") + s
        if (h > 0) {
            var hStr = (h < 10 ? "0" : "") + h
            return hStr + ":" + mStr + ":" + sStr
        }
        return mStr + ":" + sStr
    }

    property var playTimer: Timer {
        id: playTimer
        interval: 1000
        repeat: true
        running: false
        onTriggered: {
            if (mediaService.playbackState === "playing") {
                // 时长未知时（文件管理器直接打开视频的初始阶段）不能按 0 时长停播，
                // 等 mpv 回报真实 duration 后再按进度自动结束。
                if (mediaService.durationSec <= 0) {
                    mediaService.positionSec += 1
                } else if (mediaService.positionSec < mediaService.durationSec) {
                    mediaService.positionSec += 1
                } else {
                    mediaService.stop()
                }
            }
        }
    }

    property var engineConnections: Connections {
        target: nativeEngine
        ignoreUnknownSignals: true

        function onMessageToast(msg) {
            if (!shellInterface)
                return
            // 隔离后台媒体扫描提示：非影视视图不弹空扫描 Toast，避免遮挡其他系统应用。
            if (shellInterface.currentView !== "media" && String(msg).indexOf("扫描") >= 0)
                return
            shellInterface.showToast(msg)
        }

        function onPlaybackError(message) {
            FeatureStatus.set("media.playback", FeatureStatus.failure, message)
            NotificationCenter.showError(message)
        }

        function onMediaListChanged() { mediaService.updateLibraryStatus() }
        function onIsScanningChanged() {
            mediaService.updateLibraryStatus()
            if (nativeEngine.isScanning && mediaService.scanTaskId < 0) {
                // 启动自动扫描或外部触发扫描：统一登记到 TaskManager。
                mediaService.scanTaskId = TaskManager.begin("media.scan", "媒体扫描", 180000)
                TaskManager.registerCancel(mediaService.scanTaskId,
                                           function() { nativeEngine.cancelScan() })
            }
            if (!nativeEngine.isScanning && mediaService.scanTaskId >= 0) {
                var id = mediaService.scanTaskId
                mediaService.scanTaskId = -1
                TaskManager.finish(id, "已索引 " + mediaService.mediaLibrary.length + " 个条目")
            }
        }
        function onScanCancelled() {
            if (mediaService.scanTaskId >= 0) {
                var id = mediaService.scanTaskId
                mediaService.scanTaskId = -1
                TaskManager.cancel(id)
            }
            FeatureStatus.set("media.library", FeatureStatus.unavailable, "扫描已取消")
        }

        function onIsPlayingChanged() {
            if (!nativeEngine)
                return
            if (nativeEngine.isPlaying) {
                mediaService.playbackState = nativeEngine.isPaused ? "paused" : "playing"
                mediaService.positionSec = nativeEngine.positionSec
                if (!nativeEngine.isPaused)
                    playTimer.start()
            } else {
                mediaService.playbackState = "stopped"
                playTimer.stop()
            }
        }

        function onIsPausedChanged() {
            if (!nativeEngine || !nativeEngine.isPlaying)
                return
            mediaService.playbackState = nativeEngine.isPaused ? "paused" : "playing"
            if (nativeEngine.isPaused)
                playTimer.stop()
            else
                playTimer.start()
        }
    }
}
