import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏全局音量提示条 (VolumeOSD)
// =============================================================================
// 职责：
// 1. 响应遥控器、键盘与手柄发起的音量加、音量减、静音切换操作；
// 2. 以大屏 10-foot 高对比度悬浮条呈现当前音量等级与状态；
// 3. 具备防连击消抖与 2 秒无操作后自动平滑淡出收起动效。
// =============================================================================

Item {
    id: volumeOSD
    z: 999
    property bool hostedInLayerShell: false
    anchors.right: hostedInLayerShell ? undefined : (parent ? parent.right : undefined)
    anchors.top: hostedInLayerShell ? undefined : (parent ? parent.top : undefined)
    anchors.rightMargin: hostedInLayerShell ? 0 : theme.safeMarginH
    anchors.topMargin: hostedInLayerShell ? 0 : (theme.safeMarginV + Math.round(62 * theme.uiScale))
    anchors.fill: hostedInLayerShell ? parent : undefined
    width: hostedInLayerShell ? undefined : Math.round(286 * theme.uiScale)
    height: hostedInLayerShell ? undefined : Math.round(54 * theme.uiScale)

    required property Theme theme

    // 系统底层服务依赖 (可选)
    property var systemService: null
    // 启动阶段系统服务会批量回读状态，避免一开机就弹出音量条
    property bool startupSettled: false

    // 音量状态 (优先绑定真实系统服务)
    property int volume: systemService ? systemService.volume : 65
    property bool isMuted: systemService ? systemService.isMuted : false

    Connections {
        target: volumeOSD.systemService
        ignoreUnknownSignals: true
        function onSystemVolumeChanged(vol, muted) {
            if (volumeOSD.startupSettled) volumeOSD.showOSD()
        }
        function onVolumeChanged() {
            if (volumeOSD.startupSettled) volumeOSD.showOSD()
        }
    }

    // 显示控制
    property bool isShowing: false
    visible: isShowing || (opacity > 0.001)
    opacity: isShowing ? 1.0 : 0.0

    Behavior on opacity {
        NumberAnimation {
            duration: volumeOSD.theme.animDurationNormal
            easing.type: Easing.OutCubic
        }
    }

    Behavior on scale {
        NumberAnimation {
            duration: volumeOSD.theme.animDurationNormal
            easing.type: Easing.OutBack
        }
    }

    scale: (isShowing || opacity > 0.0) ? 1.0 : 0.92

    Timer {
        interval: 1600
        running: true
        repeat: false
        onTriggered: volumeOSD.startupSettled = true
    }

    // 自动隐藏定时器
    Timer {
        id: hideTimer
        interval: 2000
        repeat: false
        onTriggered: {
            volumeOSD.isShowing = false
        }
    }

    // 外部调用方法
    function showOSD() {
        volumeOSD.isShowing = true
        hideTimer.restart()
    }

    function hideOSD() {
        volumeOSD.isShowing = false
    }

    function volumeUp(step) {
        var s = (typeof step === "number") ? step : 5
        if (systemService) {
            systemService.adjustVolume(s)
        } else {
            isMuted = false
            volume = Math.min(100, volume + s)
        }
        showOSD()
    }

    function volumeDown(step) {
        var s = (typeof step === "number") ? step : 5
        if (systemService) {
            systemService.adjustVolume(-s)
        } else {
            isMuted = false
            volume = Math.max(0, volume - s)
        }
        showOSD()
    }

    function toggleMute() {
        if (systemService) {
            systemService.toggleMute()
        } else {
            isMuted = !isMuted
        }
        showOSD()
    }

    function setVolumeLevel(val) {
        if (systemService) {
            systemService.setVolume(val)
        } else {
            volume = Math.max(0, Math.min(100, val))
        }
        showOSD()
    }

    // 主体卡片容器
    Rectangle {
        id: osdCard
        anchors.fill: parent
        radius: volumeOSD.theme.radiusPill
        color: volumeOSD.theme.paperElevated
        border.width: 1
        border.color: volumeOSD.theme.hairlineStrong

        Row {
            anchors.centerIn: parent
            spacing: volumeOSD.theme.spacingMd

            // 音量状态图标 (Material Design 矢量图标)
            LineGlyph {
                id: iconGlyph
                anchors.verticalCenter: parent.verticalCenter
                width: Math.round(24 * volumeOSD.theme.uiScale)
                height: Math.round(24 * volumeOSD.theme.uiScale)
                stroke: volumeOSD.isMuted ? volumeOSD.theme.inkFaint : volumeOSD.theme.accentWarm
                kind: {
                    if (volumeOSD.isMuted || volumeOSD.volume === 0) return "volume-off"
                    if (volumeOSD.volume < 35) return "volume_mute"
                    if (volumeOSD.volume < 75) return "volume_down"
                    return "volume"
                }
            }

            // 音量滑动条槽位
            Rectangle {
                id: barTrack
                anchors.verticalCenter: parent.verticalCenter
                width: Math.round(150 * volumeOSD.theme.uiScale)
                height: Math.round(7 * volumeOSD.theme.uiScale)
                radius: Math.round(3.5 * volumeOSD.theme.uiScale)
                color: volumeOSD.theme.paperSunken

                Rectangle {
                    id: barFill
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    radius: parent.radius
                    width: volumeOSD.isMuted ? 0 : Math.round(parent.width * (volumeOSD.volume / 100.0))
                    color: volumeOSD.isMuted ? volumeOSD.theme.inkFaint : volumeOSD.theme.accentWarm

                    Behavior on width {
                        NumberAnimation { duration: 80; easing.type: Easing.OutQuad }
                    }
                }
            }

            // 音量数值百分比
            Text {
                id: valText
                anchors.verticalCenter: parent.verticalCenter
                width: Math.round(44 * volumeOSD.theme.uiScale)
                text: volumeOSD.isMuted ? "静音" : (volumeOSD.volume + "%")
                font.pixelSize: Math.round(14 * volumeOSD.theme.uiScale)
                font.weight: Font.DemiBold
                font.family: volumeOSD.theme.fontFamily
                color: volumeOSD.isMuted ? volumeOSD.theme.inkMuted : volumeOSD.theme.ink
                horizontalAlignment: Text.AlignRight
            }
        }
    }
}

