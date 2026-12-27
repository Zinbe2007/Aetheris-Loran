import QtQuick

Item {
    id: player

    property url source: ""
    property int loops: 1
    property var videoOutput: null
    property var audioOutput: null
    property int playbackState: 0 // 0: StoppedState, 1: PlayingState, 2: PausedState
    property int mediaStatus: 0   // 0: NoMedia, 1: Loading, 2: Loaded, 5: Buffered, 6: EndOfMedia, 7: InvalidMedia
    property real duration: 8000
    property real position: 0
    property bool hasVideo: true
    property bool hasAudio: true

    readonly property int playingState: 1
    readonly property int stoppedState: 0
    readonly property int pausedState: 2

    // Qt 6 MediaStatus constants
    readonly property int noMedia: 0
    readonly property int loadingMedia: 1
    readonly property int loadedMedia: 2
    readonly property int stalledMedia: 3
    readonly property int bufferingMedia: 4
    readonly property int bufferedMedia: 5
    readonly property int endOfMedia: 6
    readonly property int invalidMedia: 7

    // Qt 6 Constants
    readonly property int infinite: -1

    signal errorOccurred(int error, string errorString)

    function play() {
        playbackState = 1
        mediaStatus = bufferedMedia
        playbackTimer.start()
    }

    function pause() {
        playbackState = 2
        playbackTimer.stop()
    }

    function stop() {
        playbackState = 0
        position = 0
        playbackTimer.stop()
    }

    onSourceChanged: {
        position = 0
        if (source.toString() !== "") {
            mediaStatus = 1
            loadTimer.restart()
        } else {
            mediaStatus = 0
            stop()
        }
    }

    Timer {
        id: loadTimer
        interval: 80
        repeat: false
        onTriggered: {
            player.mediaStatus = player.bufferedMedia
            if (player.playbackState === 1) {
                playbackTimer.start()
            }
        }
    }

    Timer {
        id: playbackTimer
        interval: 100
        repeat: true
        running: player.playbackState === 1
        onTriggered: {
            player.position += 100
            if (player.position >= player.duration) {
                if (player.loops === -1 || player.loops > 1) {
                    player.position = 0
                } else {
                    player.position = player.duration
                    player.mediaStatus = player.endOfMedia
                    player.stop()
                }
            }
        }
    }
}

