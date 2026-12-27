import QtQuick

Item {
    id: output

    property var fillMode: 2 // 2: PreserveAspectCrop
    property var player: null

    // QtMultimedia.VideoOutput 兼容枚举
    readonly property int stretch: 0
    readonly property int preserveAspectFit: 1
    readonly property int preserveAspectCrop: 2

    // 预留与 MediaPlayer 的双向绑定
    onPlayerChanged: {
        if (player) {
            player.videoOutput = output
        }
    }
}

