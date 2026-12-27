import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · 影片切片轮播指示条 (MovieCarouselBar)
// 职责：显示一排细进度条，当前条随预览时长平滑填充，已播放的条填满，未播放的置灰。
// =============================================================================

Item {
    id: carouselBar

    property int count: 5
    property int currentIndex: 0
    property real currentProgress: 0.0 // 0.0 ~ 1.0
    property color activeColor: "#ffffff"
    property color inactiveColor: "#33ffffff"
    property color completedColor: "#99ffffff"
    property color focusColor: "#ffffff"

    property real barWidth: Math.round(46 * uiScale)
    property real barHeight: Math.max(2, Math.round(4 * uiScale))
    property real barSpacing: Math.round(8 * uiScale)
    property real uiScale: 1.0

    readonly property real focusBandHeight: Math.max(barHeight, Math.round(22 * uiScale))

    width: count * barWidth + Math.max(0, count - 1) * barSpacing
    height: focusBandHeight

    signal itemClicked(int index)
    signal moveRequested(int delta)
    signal activated()
    signal navigateUp()
    signal navigateDown()

    Keys.onLeftPressed: carouselBar.moveRequested(-1)
    Keys.onRightPressed: carouselBar.moveRequested(1)
    Keys.onReturnPressed: carouselBar.activated()
    Keys.onEnterPressed: carouselBar.activated()
    Keys.onSpacePressed: carouselBar.activated()
    Keys.onSelectPressed: carouselBar.activated()
    Keys.onUpPressed: carouselBar.navigateUp()
    Keys.onDownPressed: carouselBar.navigateDown()

    // 焦点背景带：把原本 4px 的细进度条扩展到遥控器可感知的 22px 高区域，
    // 视觉主体仍是进度条，不引入新的卡片层级。
    Rectangle {
        anchors.fill: parent
        anchors.topMargin: Math.round(3 * carouselBar.uiScale)
        anchors.bottomMargin: Math.round(3 * carouselBar.uiScale)
        radius: height / 2
        color: carouselBar.activeFocus ? Qt.rgba(0.97, 0.95, 0.91, 0.12) : "transparent"
        border.width: carouselBar.activeFocus ? Math.max(1.5, Math.round(2 * carouselBar.uiScale)) : 0
        border.color: carouselBar.focusColor
        opacity: carouselBar.activeFocus ? 0.95 : 0.0

        Behavior on opacity { NumberAnimation { duration: 120 } }
    }

    Row {
        anchors.fill: parent
        anchors.topMargin: Math.round((carouselBar.height - carouselBar.barHeight) / 2)
        anchors.bottomMargin: Math.round((carouselBar.height - carouselBar.barHeight) / 2)
        spacing: carouselBar.barSpacing

        Repeater {
            model: carouselBar.count

            Item {
                id: barItem
                required property int index
                width: carouselBar.barWidth
                height: carouselBar.barHeight

                // 槽位底色
                Rectangle {
                    anchors.fill: parent
                    radius: carouselBar.barHeight / 2
                    color: carouselBar.inactiveColor
                }

                // 进度填充层
                Rectangle {
                    id: fillRect
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    radius: carouselBar.barHeight / 2

                    width: {
                        if (barItem.index < carouselBar.currentIndex) {
                            return parent.width
                        } else if (barItem.index === carouselBar.currentIndex) {
                            return Math.min(parent.width, Math.max(0, parent.width * carouselBar.currentProgress))
                        } else {
                            return 0
                        }
                    }

                    color: (barItem.index === carouselBar.currentIndex)
                           ? carouselBar.activeColor
                           : carouselBar.completedColor
                }

                MouseArea {
                    anchors.fill: parent
                    // 加宽点击/悬停热区，避免鼠标用户瞄准 4px 细条
                    anchors.topMargin: -Math.round(8 * carouselBar.uiScale)
                    anchors.bottomMargin: -Math.round(8 * carouselBar.uiScale)
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        carouselBar.forceActiveFocus()
                        carouselBar.itemClicked(barItem.index)
                    }
                }
            }
        }
    }
}

