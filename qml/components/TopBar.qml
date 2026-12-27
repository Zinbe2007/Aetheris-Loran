import QtQuick
import "../theme"
import "../services"

// =============================================================================
// Aetheris 观澜 · Loran - 顶部状态栏组件 (TopBar)
// =============================================================================
// 米白壳层状态栏：品牌、正在播放、天气、时间与日期。保持单行、低噪声。
// =============================================================================

Item {
    id: topBar
    height: Math.round(70 * theme.uiScale)

    required property Theme theme
    property var mediaService: null
    property var systemService: null
    property var currentTime: new Date()
    property bool use24Hour: true
    property bool showClockOnLeft: false
    property bool onMediaBackdrop: false
    readonly property string weatherDisplay: WeatherService.displayText
    property string brandTitle: "Aetheris"
    // 单用户 0.9 的观看身份展示名；空字符串表示不显示。
    property string profileName: ""

    signal openPlayerRequested()
    signal navigateDown()
    signal settingsRequested()

    readonly property bool mediaPillVisible: mediaService
                                              && mediaService.playbackState !== "stopped"
    readonly property bool mediaPaused: mediaService
                                        && mediaService.playbackState === "paused"
    readonly property bool isPillFocused: mediaPillButton.activeFocus
    readonly property bool isSystemFocused: systemEntry.activeFocus
    readonly property bool systemLabelVisible: systemLabel.visible

    function focusMediaPill() {
        if (!mediaPillButton.visible)
            return false
        mediaPillButton.forceActiveFocus()
        return true
    }

    function focusSystemEntry() {
        if (!systemEntry.visible)
            return false
        systemEntry.forceActiveFocus()
        return systemEntry.activeFocus
    }

    function focusTopBar() {
        if (focusMediaPill())
            return true
        return focusSystemEntry()
    }

    // -------------------------------------------------------------------------
    // 左侧：观看影像时显示时间；其他场景显示品牌
    // -------------------------------------------------------------------------
    Row {
        id: leftClockRow
        visible: topBar.showClockOnLeft
        anchors.left: parent.left
        anchors.leftMargin: topBar.theme.safeMarginH
        anchors.verticalCenter: parent.verticalCenter
        spacing: Math.round(12 * topBar.theme.uiScale)

        Text {
            text: Qt.formatTime(topBar.currentTime, topBar.use24Hour ? "hh:mm" : "hh:mm AP")
            font.pixelSize: Math.round(24 * topBar.theme.uiScale)
            font.weight: Font.DemiBold
            font.family: topBar.theme.fontFamily
            color: topBar.onMediaBackdrop ? topBar.theme.onMedia : topBar.theme.ink
            anchors.verticalCenter: parent.verticalCenter
        }

        Rectangle {
            width: 1
            height: Math.round(15 * topBar.theme.uiScale)
            color: topBar.onMediaBackdrop ? Qt.rgba(0.97, 0.95, 0.91, 0.28) : topBar.theme.hairline
            anchors.verticalCenter: parent.verticalCenter
        }

        Text {
            text: "Aetheris"
            font.pixelSize: Math.round(13 * topBar.theme.uiScale)
            font.weight: Font.Medium
            font.family: topBar.theme.fontFamilyDisplay
            color: topBar.onMediaBackdrop ? topBar.theme.onMediaMuted : topBar.theme.inkMuted
            anchors.verticalCenter: parent.verticalCenter
        }

        Text {
            visible: topBar.profileName.length > 0 && topBar.profileName !== "本地用户"
            text: "· " + topBar.profileName
            width: Math.min(implicitWidth, Math.round(180 * topBar.theme.uiScale))
            elide: Text.ElideRight
            maximumLineCount: 1
            font.pixelSize: Math.round(12 * topBar.theme.uiScale)
            font.family: topBar.theme.fontFamily
            color: topBar.onMediaBackdrop ? topBar.theme.textOnDarkSecondary
                                          : topBar.theme.textOnLightSecondary
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    Text {
        id: leftBrandTitle
        visible: !topBar.showClockOnLeft
        anchors.left: parent.left
        anchors.leftMargin: topBar.theme.safeMarginH
        anchors.verticalCenter: parent.verticalCenter
        text: topBar.brandTitle
        font.pixelSize: Math.round(22 * topBar.theme.uiScale)
        font.weight: Font.Normal
        font.family: topBar.theme.fontFamilyDisplay
        color: topBar.onMediaBackdrop ? topBar.theme.textOnDark : topBar.theme.ink
    }

    // -------------------------------------------------------------------------
    // 中间：后台播放指示胶囊（仅在播放时出现）
    // -------------------------------------------------------------------------
    Rectangle {
        id: mediaPillButton
        visible: topBar.mediaPillVisible
        anchors.centerIn: parent
        height: Math.round(30 * topBar.theme.uiScale)
        width: pillContent.implicitWidth + Math.round(22 * topBar.theme.uiScale)
        radius: height / 2
        color: topBar.onMediaBackdrop
               ? (activeFocus ? topBar.theme.focusSurface : topBar.theme.mediaGlass)
               : (activeFocus ? topBar.theme.focusSurface : topBar.theme.paperCard)
        border.color: activeFocus
                      ? topBar.theme.accentWarm
                      : (topBar.onMediaBackdrop ? Qt.rgba(0.97, 0.95, 0.91, 0.16) : topBar.theme.hairline)
        border.width: activeFocus
                      ? topBar.theme.shellFocusBorderWidth
                      : 1
        scale: activeFocus ? 1.04 : 1.0

        Behavior on color { ColorAnimation { duration: topBar.theme.animDurationFast } }
        Behavior on border.color { ColorAnimation { duration: topBar.theme.animDurationFast } }
        Behavior on scale { NumberAnimation { duration: topBar.theme.animDurationFast } }

        Keys.onDownPressed: topBar.navigateDown()
        Keys.onUpPressed: function(event) { event.accepted = true }
        Keys.onLeftPressed: function(event) { event.accepted = true }
        Keys.onRightPressed: function(event) {
            topBar.focusSystemEntry()
            event.accepted = true
        }
        Keys.onReturnPressed: topBar.openPlayerRequested()
        Keys.onEnterPressed: topBar.openPlayerRequested()
        Keys.onSpacePressed: topBar.openPlayerRequested()
        Keys.onSelectPressed: topBar.openPlayerRequested()

        onVisibleChanged: {
            if (!visible && activeFocus)
                topBar.navigateDown()
        }

        Row {
            id: pillContent
            anchors.centerIn: parent
            spacing: Math.round(7 * topBar.theme.uiScale)

            Rectangle {
                width: 5; height: 5; radius: 2.5
                color: topBar.theme.accentWarm
                anchors.verticalCenter: parent.verticalCenter
            }

            LineGlyph {
                kind: topBar.mediaPaused ? "pause" : "play"
                width: Math.round(13 * topBar.theme.uiScale)
                height: Math.round(13 * topBar.theme.uiScale)
                stroke: mediaPillButton.activeFocus
                        ? topBar.theme.inkSecondary
                        : (topBar.onMediaBackdrop ? topBar.theme.onMedia : topBar.theme.inkSecondary)
                anchors.verticalCenter: parent.verticalCenter
            }

            Text {
                text: (topBar.mediaService ? topBar.mediaService.currentTitle : "")
                font.pixelSize: Math.round(12 * topBar.theme.uiScale)
                font.weight: Font.Medium
                font.family: topBar.theme.fontFamily
                color: mediaPillButton.activeFocus
                       ? topBar.theme.ink
                       : (topBar.onMediaBackdrop ? topBar.theme.onMedia : topBar.theme.inkSecondary)
                elide: Text.ElideRight
                width: Math.min(implicitWidth, Math.round(300 * topBar.theme.uiScale))
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                mediaPillButton.forceActiveFocus()
                topBar.openPlayerRequested()
            }
        }
    }

    // -------------------------------------------------------------------------
    // 右侧：天气、时间与日期（只在非影像场景显示；影像场景已把时间移到左侧）
    // -------------------------------------------------------------------------
    Row {
        anchors.right: parent.right
        anchors.rightMargin: topBar.theme.safeMarginH
        anchors.verticalCenter: parent.verticalCenter
        spacing: Math.round(14 * topBar.theme.uiScale)

        // -----------------------------------------------------------------
        // 网络状态图标：直接跟随主连接类型实时切换（RJ45 有线 / 扇形 Wi-Fi / 受限感叹 / 断开斜线）
        // 双连接时主连接全对比度显示，次连接以克制的轻量小图标置于右侧。
        // -----------------------------------------------------------------
        Row {
            id: networkStatusIndicator
            visible: topBar.systemService !== null
            spacing: Math.round(4 * topBar.theme.uiScale)
            anchors.verticalCenter: parent.verticalCenter

            readonly property string pType: topBar.systemService ? String(topBar.systemService.primaryType || "none") : "none"
            readonly property string pState: topBar.systemService ? String(topBar.systemService.primaryState || "disconnected") : "disconnected"
            readonly property int sigStrength: topBar.systemService ? Number(topBar.systemService.signalStrength || 0) : 0
            readonly property bool hasWifi: topBar.systemService ? topBar.systemService.hasWireless === true : false
            readonly property bool dualConn: topBar.systemService ? topBar.systemService.dualConnected === true : false
            readonly property color netStroke: topBar.onMediaBackdrop ? topBar.theme.onMedia : topBar.theme.iconInk
            readonly property color netCutout: topBar.onMediaBackdrop ? topBar.theme.heroInk : topBar.theme.paper

            NetworkIcon {
                width: Math.round(18 * topBar.theme.uiScale)
                height: width
                mode: networkStatusIndicator.pType
                connectionState: networkStatusIndicator.pType === "none"
                       ? ((topBar.systemService && topBar.systemService.wiredState === "unplugged" && !networkStatusIndicator.hasWifi)
                          ? "unplugged"
                          : ((topBar.systemService && networkStatusIndicator.hasWifi && topBar.systemService.wirelessState === "off")
                             ? "off"
                             : "disconnected"))
                       : networkStatusIndicator.pState
                signalStrength: networkStatusIndicator.sigStrength
                hasWireless: networkStatusIndicator.hasWifi
                stroke: networkStatusIndicator.netStroke
                badgeCutout: networkStatusIndicator.netCutout
                anchors.verticalCenter: parent.verticalCenter
            }

            NetworkIcon {
                visible: networkStatusIndicator.dualConn
                width: Math.round(13 * topBar.theme.uiScale)
                height: width
                opacity: 0.56
                mode: networkStatusIndicator.pType === "wired" ? "wireless" : "wired"
                connectionState: networkStatusIndicator.pType === "wired"
                       ? (topBar.systemService ? String(topBar.systemService.wirelessState || "connected") : "connected")
                       : (topBar.systemService ? String(topBar.systemService.wiredState || "connected") : "connected")
                signalStrength: networkStatusIndicator.sigStrength
                hasWireless: networkStatusIndicator.hasWifi
                stroke: networkStatusIndicator.netStroke
                badgeCutout: networkStatusIndicator.netCutout
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        Rectangle {
            visible: topBar.systemService !== null
            width: 1
            height: Math.round(14 * topBar.theme.uiScale)
            color: topBar.onMediaBackdrop ? Qt.rgba(0.97, 0.95, 0.91, 0.28)
                                          : topBar.theme.hairline
            anchors.verticalCenter: parent.verticalCenter
        }

        Text {
            visible: topBar.weatherDisplay.length > 0
            text: topBar.weatherDisplay
            font.pixelSize: Math.round(12 * topBar.theme.uiScale)
            font.family: topBar.theme.fontFamily
            color: topBar.onMediaBackdrop ? topBar.theme.textOnDarkMuted
                                          : topBar.theme.textOnLightSecondary
            anchors.verticalCenter: parent.verticalCenter
        }

        Rectangle {
            visible: topBar.weatherDisplay.length > 0
            width: 1
            height: Math.round(14 * topBar.theme.uiScale)
            color: topBar.onMediaBackdrop ? Qt.rgba(0.97, 0.95, 0.91, 0.28)
                                          : topBar.theme.hairline
            anchors.verticalCenter: parent.verticalCenter
        }

        Text {
            visible: !topBar.showClockOnLeft
            text: Qt.formatTime(topBar.currentTime, topBar.use24Hour ? "hh:mm" : "hh:mm AP")
            font.pixelSize: Math.round(20 * topBar.theme.uiScale)
            font.weight: Font.DemiBold
            font.family: topBar.theme.fontFamily
            color: topBar.onMediaBackdrop ? topBar.theme.textOnDark
                                          : topBar.theme.textOnLight
            anchors.verticalCenter: parent.verticalCenter
        }

        Text {
            visible: Qt.formatDate(topBar.currentTime, "dd") !== ""
            text: Qt.formatDate(topBar.currentTime, "M月d日")
            font.pixelSize: Math.round(12 * topBar.theme.uiScale)
            font.family: topBar.theme.fontFamily
            color: topBar.onMediaBackdrop ? topBar.theme.textOnDarkMuted
                                          : topBar.theme.textOnLightSecondary
            anchors.verticalCenter: parent.verticalCenter
        }

        // -----------------------------------------------------------------
        // 系统菜单入口：默认仅图标；聚焦时展开“系统菜单”标签。
        // 放在最右侧，避免改变时间/日期/天气的阅读顺序。
        // -----------------------------------------------------------------
        FocusScope {
            id: systemEntry
            width: activeFocus ? focusedWidth : idleWidth
            height: Math.round(34 * topBar.theme.uiScale)
            anchors.verticalCenter: parent.verticalCenter
            clip: true

            readonly property real horizontalPadding: Math.round(8 * topBar.theme.uiScale)
            readonly property real iconSize: Math.round(18 * topBar.theme.uiScale)
            readonly property real focusedWidth: systemRow.implicitWidth + horizontalPadding * 2
            readonly property real idleWidth: iconSize + horizontalPadding * 2

            Behavior on width {
                NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
            }

            Rectangle {
                anchors.fill: parent
                radius: height / 2
                color: systemEntry.activeFocus ? topBar.theme.focusSurface : "transparent"
                border.width: systemEntry.activeFocus
                              ? Math.max(2, Math.round(2 * topBar.theme.uiScale))
                              : 0
                border.color: topBar.theme.accentWarm

                Behavior on color { ColorAnimation { duration: 120 } }
                Behavior on border.width { NumberAnimation { duration: 120 } }
            }

            TextMetrics {
                id: systemLabelMetrics
                font.family: topBar.theme.fontFamily
                font.pixelSize: Math.round(12.5 * topBar.theme.uiScale)
                font.weight: Font.Medium
                text: "设置"
            }

            Row {
                id: systemRow
                anchors.right: parent.right
                anchors.rightMargin: systemEntry.horizontalPadding
                anchors.verticalCenter: parent.verticalCenter
                spacing: systemEntry.activeFocus ? Math.round(7 * topBar.theme.uiScale) : 0

                Text {
                    id: systemLabel
                    visible: systemEntry.activeFocus
                    width: systemEntry.activeFocus ? Math.ceil(systemLabelMetrics.width) : 0
                    text: "设置"
                    font.pixelSize: Math.round(12.5 * topBar.theme.uiScale)
                    font.weight: Font.Medium
                    font.family: topBar.theme.fontFamily
                    color: topBar.theme.ink
                    clip: true
                    anchors.verticalCenter: parent.verticalCenter
                }

                LineGlyph {
                    width: systemEntry.iconSize
                    height: systemEntry.iconSize
                    kind: "settings"
                    stroke: systemEntry.activeFocus
                            ? topBar.theme.ink
                            : (topBar.onMediaBackdrop ? topBar.theme.onMedia : topBar.theme.iconInk)
                    anchors.verticalCenter: parent.verticalCenter

                    Behavior on stroke { ColorAnimation { duration: 120 } }
                }
            }

            Keys.onUpPressed: function(event) { event.accepted = true }
            Keys.onDownPressed: function(event) {
                topBar.navigateDown()
                event.accepted = true
            }
            Keys.onLeftPressed: function(event) {
                topBar.focusMediaPill()
                event.accepted = true
            }
            Keys.onRightPressed: function(event) {
                event.accepted = true
            }
            Keys.onReturnPressed: topBar.settingsRequested()
            Keys.onEnterPressed: topBar.settingsRequested()
            Keys.onSpacePressed: topBar.settingsRequested()
            Keys.onSelectPressed: topBar.settingsRequested()

            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    systemEntry.forceActiveFocus()
                    topBar.settingsRequested()
                }
            }
        }
    }
}
