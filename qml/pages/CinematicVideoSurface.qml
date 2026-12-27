import QtQuick
import QtMultimedia

// =============================================================================
// Aetheris 观澜 · 原生全屏视频预览表面包装 (CinematicVideoSurface)
// 职责：
// 1. 封装单一 MediaPlayer + VideoOutput (fillMode: PreserveAspectCrop)；
// 2. 独立成文件供 HomeView / VideoSurfaceLoader 动态挂载，确保纯无多媒体环境优雅解耦；
// 3. 静音、循环播放并提供平滑淡入淡出。
// =============================================================================

Item {
    id: videoSurface
    anchors.fill: parent

    property alias player: previewPlayer
    property alias output: previewVideoOutput
    // Do not alias Item.opacity: it is FINAL in Qt 6 and overriding it makes
    // the whole component fail to load. Expose the video layer's own opacity.
    property alias videoOpacity: previewVideoOutput.opacity

    // 页面可见性 / 窗口激活 / 空闲状态由 HomeView 统一决定。
    // false 时必须暂停解码与渲染，但保留最后一帧，避免黑屏和重复加载。
    property bool playbackActive: true

    onPlaybackActiveChanged: {
        if (playbackActive) {
            if (previewPlayer.source != "" && previewPlayer.playbackState !== MediaPlayer.PlayingState)
                previewPlayer.play()
        } else {
            previewPlayer.pause()
        }
    }

    MediaPlayer {
        id: previewPlayer
        videoOutput: previewVideoOutput
        audioOutput: AudioOutput {
            muted: true
            volume: 0.0
        }
        loops: MediaPlayer.Infinite

        onMediaStatusChanged: {
            if (mediaStatus === MediaPlayer.BufferedMedia || mediaStatus === MediaPlayer.LoadedMedia) {
                fadeVideoInAnim.restart()
            } else if (mediaStatus === MediaPlayer.InvalidMedia || mediaStatus === MediaPlayer.NoMedia) {
                // 资源缺失/解码失败时退回静态渐变背景，不阻塞首页交互。
                previewVideoOutput.opacity = 0.0
            }
        }

        onErrorOccurred: function(error, errorString) {
            console.warn("[CinematicVideoSurface] 视频加载失败:", error, errorString)
            previewVideoOutput.opacity = 0.0
        }
    }

    VideoOutput {
        id: previewVideoOutput
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectCrop
        opacity: 0.0

        Behavior on opacity {
            NumberAnimation { duration: 250; easing.type: Easing.InOutQuad }
        }
    }

    NumberAnimation {
        id: fadeVideoInAnim
        target: previewVideoOutput
        property: "opacity"
        to: 1.0
        duration: 250
    }

    function playSource(url) {
        var target = String(url || "")
        if (target.length === 0) {
            stopPlayback()
            return
        }
        previewPlayer.stop()
        previewVideoOutput.opacity = 0.0
        previewPlayer.source = target
        // 不可见/空闲时不启动解码；HomeView 恢复 active 后由
        // onPlaybackActiveChanged 继续播放当前源。
        if (playbackActive)
            previewPlayer.play()
    }

    function stopPlayback() {
        previewPlayer.stop()
        previewVideoOutput.opacity = 0.0
    }
}

