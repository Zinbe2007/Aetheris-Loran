import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 主页主标题展示区 (TopShelf)
// =============================================================================
// 仅保留当前选中应用的大标题；不持有焦点，底部 Dock 负责直接激活对应功能。
// =============================================================================

Item {
    id: topShelf

    required property Theme theme
    property var currentApp: null
    property bool onDarkBackdrop: false

    Item {
        id: heroLeftSection
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(topShelf.width, Math.round(900 * topShelf.theme.uiScale))
        height: heroMainTitle.height

        Text {
            id: heroMainTitle
            text: topShelf.currentApp ? (topShelf.currentApp.heroTitle || "") : ""
            font.pixelSize: Math.round(34 * topShelf.theme.uiScale)
            font.weight: Font.Bold
            font.family: topShelf.theme.fontFamily
            color: topShelf.onDarkBackdrop ? topShelf.theme.textOnDark : topShelf.theme.textOnLight
            width: parent.width
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight

            Behavior on text {
                SequentialAnimation {
                    NumberAnimation { target: heroMainTitle; property: "opacity"; to: 0.35; duration: 60 }
                    NumberAnimation { target: heroMainTitle; property: "opacity"; to: 1.0; duration: 120 }
                }
            }
        }
    }
}
