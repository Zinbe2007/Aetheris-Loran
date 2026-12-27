import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · 影片大屏头部信息与操作区 (MovieHeroInfo)
// 职责：片名、轮播进度、必要元信息与两个主操作。去掉长简介，保持大屏干净。
// =============================================================================

Item {
    id: heroInfo
    width: Math.round(720 * uiScale)
    height: contentColumn.height

    property var theme: null
    readonly property real uiScale: theme ? theme.uiScale : 1.0
    property string title: ""
    property string tag: ""
    property string meta: ""
    property string desc: ""
    property color accentColor: "#D2B49A"
    property bool onDarkBackdrop: true

    readonly property color heroText: onDarkBackdrop
                                     ? (theme ? theme.onMedia : "#F8F4EB")
                                     : (theme ? theme.ink : "#2E2A24")
    readonly property color heroMuted: onDarkBackdrop
                                      ? (theme ? theme.onMediaMuted : "#D6CBBB")
                                      : (theme ? theme.inkSecondary : "#625B51")
    readonly property color heroNormalBg: onDarkBackdrop
                                        ? (theme ? theme.mediaGlass : "#B31E1A16")
                                        : (theme ? theme.paperCard : "#FCFAF5")
    readonly property color heroNormalText: onDarkBackdrop
                                          ? (theme ? theme.onMedia : "#F8F4EB")
                                          : (theme ? theme.ink : "#2E2A24")
    readonly property color heroFocusBg: onDarkBackdrop
                                       ? "#FAF7F0"
                                       : (theme ? theme.focusInk : "#3A332B")
    readonly property color heroFocusText: onDarkBackdrop
                                         ? "#201C18"
                                         : (theme && theme.isDarkMode ? "#171614" : "#F8F4EB")
    readonly property color heroLine: onDarkBackdrop
                                    ? Qt.rgba(0.97, 0.95, 0.91, 0.22)
                                    : (theme ? theme.hairline : "#DCD3C4")

    property int carouselCount: 5
    property int carouselIndex: 0
    property real carouselProgress: 0.0

    property int focusedButtonIndex: 0
    readonly property bool isHeroFocused: playButton.activeFocus || bookmarkButton.activeFocus
                                          || indicatorBar.activeFocus
    readonly property bool isCarouselFocused: indicatorBar.activeFocus
    readonly property alias playButton: playButton
    readonly property alias bookmarkButton: bookmarkButton

    signal playRequested()
    signal bookmarkRequested()
    signal carouselItemClicked(int index)
    signal carouselMoveRequested(int delta)
    signal navigateDown()
    signal navigateUp()

    function forcePlayFocus() {
        focusedButtonIndex = 0
        playButton.forceActiveFocus()
    }

    function forceBookmarkFocus() {
        focusedButtonIndex = 1
        bookmarkButton.forceActiveFocus()
    }

    function forceCarouselFocus() {
        if (carouselCount <= 0)
            return false
        indicatorBar.forceActiveFocus()
        return true
    }

    function moveFocus(delta) {
        if (indicatorBar.activeFocus) {
            heroInfo.carouselMoveRequested(delta)
            return
        }
        if (delta < 0) forcePlayFocus()
        else forceBookmarkFocus()
    }

    Column {
        id: contentColumn
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Math.round(16 * heroInfo.uiScale)

        // 片名
        Text {
            id: mainTitleText
            text: heroInfo.title
            font.pixelSize: Math.round(42 * heroInfo.uiScale)
            font.weight: Font.Bold
            font.family: heroInfo.theme ? heroInfo.theme.fontFamily : "MiSans"
            color: heroInfo.heroText
            width: parent.width
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight

            Behavior on text {
                SequentialAnimation {
                    NumberAnimation { target: mainTitleText; property: "opacity"; to: 0.3; duration: 80 }
                    NumberAnimation { target: mainTitleText; property: "opacity"; to: 1.0; duration: 140 }
                }
            }
        }

        // 轮播进度
        MovieCarouselBar {
            id: indicatorBar
            count: heroInfo.carouselCount
            currentIndex: heroInfo.carouselIndex
            currentProgress: heroInfo.carouselProgress
            activeColor: heroInfo.onDarkBackdrop
                         ? (heroInfo.theme ? heroInfo.theme.accentWarmSoft : "#D2B49A")
                         : (heroInfo.theme ? heroInfo.theme.accentWarm : "#A9714F")
            inactiveColor: heroInfo.onDarkBackdrop
                           ? Qt.rgba(0.97, 0.95, 0.91, 0.22)
                           : (heroInfo.theme ? heroInfo.theme.paperSunken : "#E9E2D5")
            completedColor: heroInfo.onDarkBackdrop
                            ? Qt.rgba(0.97, 0.95, 0.91, 0.52)
                            : (heroInfo.theme ? heroInfo.theme.hairlineStrong : "#C7BCAC")
            focusColor: heroInfo.onDarkBackdrop
                        ? (heroInfo.theme ? heroInfo.theme.onMedia : "#F8F4EB")
                        : (heroInfo.theme ? heroInfo.theme.focusInk : "#3A332B")
            uiScale: heroInfo.uiScale
            onItemClicked: function(idx) {
                heroInfo.carouselItemClicked(idx)
            }
            onMoveRequested: function(delta) {
                heroInfo.carouselMoveRequested(delta)
            }
            onActivated: heroInfo.forcePlayFocus()
            onNavigateUp: heroInfo.navigateUp()
            onNavigateDown: heroInfo.forcePlayFocus()
        }

        // 类型与元信息：只保留一行
        Row {
            spacing: Math.round(10 * heroInfo.uiScale)
            anchors.left: parent.left

            Rectangle {
                id: tagCapsule
                visible: heroInfo.tag !== ""
                height: Math.round(25 * heroInfo.uiScale)
                width: tagLabel.width + Math.round(18 * heroInfo.uiScale)
                radius: height / 2
                color: heroInfo.heroNormalBg
                border.color: heroInfo.heroLine
                border.width: 1
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    id: tagLabel
                    anchors.centerIn: parent
                    text: heroInfo.tag
                    font.pixelSize: Math.round(12 * heroInfo.uiScale)
                    font.weight: Font.Medium
                    font.family: heroInfo.theme ? heroInfo.theme.fontFamily : "MiSans"
                    color: heroInfo.heroNormalText
                }
            }

            Text {
                text: heroInfo.meta
                font.pixelSize: Math.round(12 * heroInfo.uiScale)
                font.family: heroInfo.theme ? heroInfo.theme.fontFamily : "MiSans"
                color: heroInfo.heroMuted
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        Item { height: Math.round(6 * heroInfo.uiScale) }

        Row {
            id: buttonRow
            spacing: Math.round(12 * heroInfo.uiScale)

            // 播放
            Rectangle {
                id: playButton
                width: Math.round(142 * heroInfo.uiScale)
                height: Math.round(46 * heroInfo.uiScale)
                radius: height / 2

                readonly property bool isCurrentFocused: activeFocus

                color: isCurrentFocused ? heroInfo.heroFocusBg : heroInfo.heroNormalBg
                border.color: isCurrentFocused
                              ? (heroInfo.theme ? heroInfo.theme.accentWarm : "#B47B55")
                              : heroInfo.heroLine
                border.width: isCurrentFocused
                              ? (heroInfo.theme ? heroInfo.theme.shellFocusBorderWidth : 2) : 1

                Behavior on color { ColorAnimation { duration: 120 } }
                Behavior on border.color { ColorAnimation { duration: 120 } }

                Keys.onRightPressed: {
                    heroInfo.focusedButtonIndex = 1
                    bookmarkButton.forceActiveFocus()
                }
                Keys.onDownPressed: heroInfo.navigateDown()
                Keys.onUpPressed: {
                    if (!heroInfo.forceCarouselFocus())
                        heroInfo.navigateUp()
                }
                Keys.onReturnPressed: heroInfo.playRequested()
                Keys.onEnterPressed: heroInfo.playRequested()
                Keys.onSpacePressed: heroInfo.playRequested()
                Keys.onSelectPressed: heroInfo.playRequested()

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    hoverEnabled: true
                    onEntered: {
                        heroInfo.focusedButtonIndex = 0
                        playButton.forceActiveFocus()
                    }
                    onClicked: heroInfo.playRequested()
                }

                Row {
                    anchors.centerIn: parent
                    spacing: Math.round(8 * heroInfo.uiScale)

                    LineGlyph {
                        kind: "play"
                        width: Math.round(18 * heroInfo.uiScale)
                        height: Math.round(18 * heroInfo.uiScale)
                        stroke: playButton.isCurrentFocused
                                ? heroInfo.heroFocusText : heroInfo.heroNormalText
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: "播放"
                        font.pixelSize: Math.round(15 * heroInfo.uiScale)
                        font.weight: Font.DemiBold
                        font.family: heroInfo.theme ? heroInfo.theme.fontFamily : "MiSans"
                        color: playButton.isCurrentFocused
                               ? heroInfo.heroFocusText : heroInfo.heroNormalText
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }

            // 加入清单
            Rectangle {
                id: bookmarkButton
                width: Math.round(142 * heroInfo.uiScale)
                height: Math.round(46 * heroInfo.uiScale)
                radius: height / 2

                readonly property bool isCurrentFocused: activeFocus

                color: isCurrentFocused ? heroInfo.heroFocusBg : heroInfo.heroNormalBg
                border.color: isCurrentFocused
                              ? (heroInfo.theme ? heroInfo.theme.accentWarm : "#B47B55")
                              : heroInfo.heroLine
                border.width: isCurrentFocused
                              ? (heroInfo.theme ? heroInfo.theme.shellFocusBorderWidth : 2) : 1

                Behavior on color { ColorAnimation { duration: 120 } }
                Behavior on border.color { ColorAnimation { duration: 120 } }

                Keys.onLeftPressed: {
                    heroInfo.focusedButtonIndex = 0
                    playButton.forceActiveFocus()
                }
                Keys.onDownPressed: heroInfo.navigateDown()
                Keys.onUpPressed: {
                    if (!heroInfo.forceCarouselFocus())
                        heroInfo.navigateUp()
                }
                Keys.onReturnPressed: heroInfo.bookmarkRequested()
                Keys.onEnterPressed: heroInfo.bookmarkRequested()
                Keys.onSpacePressed: heroInfo.bookmarkRequested()
                Keys.onSelectPressed: heroInfo.bookmarkRequested()

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    hoverEnabled: true
                    onEntered: {
                        heroInfo.focusedButtonIndex = 1
                        bookmarkButton.forceActiveFocus()
                    }
                    onClicked: heroInfo.bookmarkRequested()
                }

                Row {
                    anchors.centerIn: parent
                    spacing: Math.round(8 * heroInfo.uiScale)

                    LineGlyph {
                        kind: "plus"
                        width: Math.round(17 * heroInfo.uiScale)
                        height: Math.round(17 * heroInfo.uiScale)
                        stroke: bookmarkButton.isCurrentFocused
                                ? heroInfo.heroFocusText : heroInfo.heroNormalText
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: "收藏"
                        font.pixelSize: Math.round(15 * heroInfo.uiScale)
                        font.weight: Font.DemiBold
                        font.family: heroInfo.theme ? heroInfo.theme.fontFamily : "MiSans"
                        color: bookmarkButton.isCurrentFocused
                               ? heroInfo.heroFocusText : heroInfo.heroNormalText
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }
        }
    }
}
