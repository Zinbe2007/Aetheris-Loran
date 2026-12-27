import QtQuick
import QtQuick.Window
import QtMultimedia
import "../theme"
import "../models"
import "../components"
import "../services"

// =============================================================================
// Aetheris 观澜 · 影院级大屏预览主页 (CinematicPreviewHome)
// =============================================================================
// 核心架构特性：
// 1. 全局唯一定制单一 MediaPlayer 实例（电视芯片级性能守护，零内存泄露）；
// 2. 沉浸式 VideoOutput 全屏裁切预览 (fillMode: PreserveAspectCrop)；
// 3. 动态渐变背景底层托底，视频切源淡出淡入平滑无缝，坚决杜绝黑屏闪烁；
// 4. 8 秒无缝轮播状态机与细进度条联动；
// 5. 空间双向防死锁焦点体系：预览按钮区 (Up) ↔ 底部 Dock (Down)。
// =============================================================================

FocusScope {
    id: cinematicHome

    required property Theme theme
    property AppModel appModel: null
    property AppService appService: null
    property var mediaService: null
    property var currentTime: new Date()

    // 默认载入 5 部电影切片模型
    property MoviePreviewModel movieModel: MoviePreviewModel {}
    readonly property int movieCount: movieModel.count
    property int currentMovieIndex: 0
    property real previewProgress: 0.0
    property bool windowActive: Window.window ? Window.window.active : true

    // 当前聚焦区域: "preview" (头部播放/加入清单按钮) | "dock" (底部应用船坞)
    property string activeFocusArea: "preview"

    signal playMovieRequested(var movieItem)
    signal bookmarkMovieRequested(var movieItem)
    signal appLaunched(string appId, string title)
    signal openDrawerRequested()
    signal openSettingsRequested()
    signal openMediaRequested()
    signal openFilesRequested()

    readonly property var currentMovie: (movieCount > currentMovieIndex && currentMovieIndex >= 0)
                                        ? movieModel.get(currentMovieIndex)
                                        : null
    readonly property bool videoVisible: previewVideoOutput.opacity > 0.01

    // -------------------------------------------------------------------------
    // 1. 全局单例 MediaPlayer + VideoOutput 全屏背景与平滑渐变托底
    // -------------------------------------------------------------------------
    Item {
        id: videoBackgroundContainer
        anchors.fill: parent

        // 渐变占位背景：在视频未加载或切源淡出时展示，彻底杜绝黑屏闪烁
        Rectangle {
            id: placeholderGradient
            anchors.fill: parent

            gradient: Gradient {
                GradientStop {
                    position: 0.0
                    color: "#F7F3EB"
                    Behavior on color { ColorAnimation { duration: 400 } }
                }
                GradientStop {
                    position: 1.0
                    color: "#EAE3D7"
                    Behavior on color { ColorAnimation { duration: 400 } }
                }
            }
        }

        // 唯一定制的单一 MediaPlayer 实例
        MediaPlayer {
            id: singleMediaPlayer
            videoOutput: previewVideoOutput
            audioOutput: AudioOutput {
                muted: true
                volume: 0.0
            }
            loops: MediaPlayer.Infinite

            onMediaStatusChanged: {
                if (mediaStatus === 6 /* BufferedMedia */ || mediaStatus === 2 /* LoadedMedia */) {
                    fadeVideoInAnim.restart()
                }
            }
        }

        // 全屏等比填充裁切视频表面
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

        // 双层环境防眩光渐变遮罩 (底部深黑保护文字与 Dock，顶部略深衬托时间)
        Rectangle {
            id: ambientGradientMask
            anchors.fill: parent
            visible: cinematicHome.videoVisible

            gradient: Gradient {
                GradientStop { position: 0.00; color: "#b3040608" } // 顶部暗角 (70%)
                GradientStop { position: 0.20; color: "#40080a0f" } // 上部通透 (25%)
                GradientStop { position: 0.50; color: "#80080a0f" } // 中部过渡 (50%)
                GradientStop { position: 0.75; color: "#e605070a" } // 下部加深 (90%)
                GradientStop { position: 1.00; color: "#f8030406" } // 底部 Dock 保护区 (97%)
            }
        }
    }

    // -------------------------------------------------------------------------
    // 2. 顶部状态栏：左侧显示时间
    // -------------------------------------------------------------------------
    Item {
        id: topBar
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 64

        Row {
            anchors.left: parent.left
            anchors.leftMargin: cinematicHome.theme ? cinematicHome.theme.safeMarginH : 48
            anchors.verticalCenter: parent.verticalCenter
            spacing: 12

            Text {
                id: clockText
                text: Qt.formatTime(cinematicHome.currentTime, "hh:mm")
                font.pixelSize: 22
                font.weight: Font.DemiBold
                font.family: cinematicHome.theme ? cinematicHome.theme.fontFamily : "MiSans"
                color: cinematicHome.videoVisible ? cinematicHome.theme.onMedia : cinematicHome.theme.ink
                anchors.verticalCenter: parent.verticalCenter
            }

            Rectangle {
                width: 1
                height: 16
                color: cinematicHome.theme.hairline
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    // -------------------------------------------------------------------------
    // 3. 核心大标题与信息操作区 (MovieHeroInfo)
    // -------------------------------------------------------------------------
    MovieHeroInfo {
        id: movieHeroInfo
        theme: cinematicHome.theme
        anchors.left: parent.left
        anchors.leftMargin: cinematicHome.theme ? cinematicHome.theme.safeMarginH : 48
        anchors.bottom: appDock.top
        anchors.bottomMargin: 32

        title: cinematicHome.currentMovie ? cinematicHome.currentMovie.title : ""
        tag: cinematicHome.currentMovie ? cinematicHome.currentMovie.tag : ""
        meta: cinematicHome.currentMovie ? cinematicHome.currentMovie.meta : ""
        desc: cinematicHome.currentMovie ? cinematicHome.currentMovie.desc : ""
        accentColor: cinematicHome.currentMovie ? cinematicHome.currentMovie.accentColor : "#C79A7B"
        onDarkBackdrop: cinematicHome.videoVisible

        carouselCount: cinematicHome.movieCount
        carouselIndex: cinematicHome.currentMovieIndex
        carouselProgress: cinematicHome.previewProgress

        focus: (cinematicHome.activeFocusArea === "preview")

        onPlayRequested: {
            cinematicHome.triggerPlayCurrentMovie()
        }

        onBookmarkRequested: {
            cinematicHome.triggerBookmarkCurrentMovie()
        }

        onCarouselItemClicked: function(idx) {
            cinematicHome.switchToMovie(idx)
        }

        onNavigateDown: {
            cinematicHome.activeFocusArea = "dock"
            appDock.forceActiveFocus()
        }

        onNavigateUp: {
            // 顶层边界拦截
        }
    }

    // -------------------------------------------------------------------------
    // 4. 底部应用启动船坞 (AppDock)
    // -------------------------------------------------------------------------
    AppDock {
        id: appDock
        theme: cinematicHome.theme
        model: cinematicHome.appModel ? cinematicHome.appModel.entries : []
        selectedIndex: 0
        runningAppId: cinematicHome.appService ? cinematicHome.appService.runningAppId : ""
        anchors.bottom: parent.bottom
        anchors.bottomMargin: cinematicHome.theme ? cinematicHome.theme.spacingSm : 16
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: cinematicHome.theme ? cinematicHome.theme.safeMarginH : 48
        anchors.rightMargin: cinematicHome.theme ? cinematicHome.theme.safeMarginH : 48
        focus: (cinematicHome.activeFocusArea === "dock")

        onNavigateUp: {
            cinematicHome.activeFocusArea = "preview"
            movieHeroInfo.forcePlayFocus()
        }

        onItemActivated: function(index) {
            cinematicHome.launchAppByIndex(index)
        }
    }

    // -------------------------------------------------------------------------
    // 5. 8 秒自动轮播与进度填充引擎
    // -------------------------------------------------------------------------
    property real movieDurationMs: 8000
    property real movieElapsedTime: 0

    Timer {
        id: progressTickTimer
        // 进度条 5 Hz 足够；Home 不可见或前台被第三方应用覆盖时完全停止。
        interval: 200
        repeat: true
        running: cinematicHome.visible && cinematicHome.windowActive
        onTriggered: {
            cinematicHome.movieElapsedTime += 200
            if (cinematicHome.movieElapsedTime >= cinematicHome.movieDurationMs) {
                cinematicHome.nextMovie()
            } else {
                cinematicHome.previewProgress = cinematicHome.movieElapsedTime / cinematicHome.movieDurationMs
            }
        }
    }

    onWindowActiveChanged: {
        if (!windowActive || !visible)
            singleMediaPlayer.pause()
        else if (singleMediaPlayer.source.toString() !== "")
            singleMediaPlayer.play()
    }

    function resetTimer() {
        cinematicHome.movieElapsedTime = 0
        cinematicHome.previewProgress = 0.0
        progressTickTimer.restart()
    }

    function switchToMovie(index) {
        if (index < 0 || index >= cinematicHome.movieCount) return
        if (index === cinematicHome.currentMovieIndex && singleMediaPlayer.source.toString() !== "") {
            resetTimer()
            return
        }

        // 1. 先将上一部切片视频平滑淡出
        previewVideoOutput.opacity = 0.0

        // 2. 切换当前片目数据索引并重置计时器
        cinematicHome.currentMovieIndex = index
        resetTimer()

        // 3. 在轻微延迟后安全更换视频源，渐变背景在此期间承托画面，无缝过渡
        sourceChangeTimer.restart()
    }

    Timer {
        id: sourceChangeTimer
        interval: 120
        repeat: false
        onTriggered: {
            var target = cinematicHome.currentMovie
            if (target && target.videoUrl) {
                singleMediaPlayer.stop()
                singleMediaPlayer.source = target.videoUrl
                singleMediaPlayer.play()
            }
        }
    }

    function nextMovie() {
        var nextIdx = (cinematicHome.currentMovieIndex + 1) % cinematicHome.movieCount
        switchToMovie(nextIdx)
    }

    function previousMovie() {
        var prevIdx = (cinematicHome.currentMovieIndex - 1 + cinematicHome.movieCount) % cinematicHome.movieCount
        switchToMovie(prevIdx)
    }

    // -------------------------------------------------------------------------
    // 6. 业务交互调度逻辑
    // -------------------------------------------------------------------------
    function triggerPlayCurrentMovie() {
        if (cinematicHome.currentMovie) {
            console.log("[CinematicPreviewHome] 用户点击播放: " + cinematicHome.currentMovie.title)
            cinematicHome.playMovieRequested(cinematicHome.currentMovie)
            toastNotification.show("正在拉起大屏播放: " + cinematicHome.currentMovie.title)
        }
    }

    function triggerBookmarkCurrentMovie() {
        if (cinematicHome.currentMovie) {
            console.log("[CinematicPreviewHome] 用户加入清单: " + cinematicHome.currentMovie.title)
            cinematicHome.bookmarkMovieRequested(cinematicHome.currentMovie)
            toastNotification.show("已将《" + cinematicHome.currentMovie.title + "》加入看单")
        }
    }

    function launchAppByIndex(index) {
        if (!cinematicHome.appModel || !cinematicHome.appModel.entries) return
        var app = cinematicHome.appModel.entries[index]
        if (!app) return

        if (app.appId === "apps") {
            cinematicHome.openDrawerRequested()
        } else if (app.appId === "settings") {
            cinematicHome.openSettingsRequested()
        } else if (app.appId === "media") {
            cinematicHome.openMediaRequested()
        } else if (app.appId === "files") {
            cinematicHome.openFilesRequested()
        } else if (app.isRealApp && app.desktopFile) {
            toastNotification.show("正在启动 " + app.title + "...")
            if (cinematicHome.appService) {
                cinematicHome.appService.launch(app.appId, app.desktopFile, app.execCmd, app.title)
            }
        } else {
            toastNotification.show("【模块就绪】" + app.title)
            cinematicHome.appLaunched(app.appId, app.title)
        }
    }

    // 交互气泡提示组件
    ToastNotification {
        id: toastNotification
        theme: cinematicHome.theme
        anchors.bottom: appDock.top
        anchors.bottomMargin: cinematicHome.theme ? cinematicHome.theme.spacingSm : 12
        anchors.horizontalCenter: parent.horizontalCenter
    }

    // -------------------------------------------------------------------------
    // 7. 键盘与手柄左右切片轮播快捷调度
    // -------------------------------------------------------------------------
    Keys.onLeftPressed: function(event) {
        if (cinematicHome.activeFocusArea === "preview") {
            // 在预览区可快速切上一部片
            cinematicHome.previousMovie()
            event.accepted = true
        }
    }

    Keys.onRightPressed: function(event) {
        if (cinematicHome.activeFocusArea === "preview") {
            // 在预览区可快速切下一部片
            cinematicHome.nextMovie()
            event.accepted = true
        }
    }

    Component.onCompleted: {
        switchToMovie(0)
        movieHeroInfo.forcePlayFocus()
    }
}

