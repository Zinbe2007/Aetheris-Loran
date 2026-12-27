import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏候选词条 (InputCandidateStrip)
// =============================================================================
// 职责：
// 1. 横向展示 Fcitx 5 返回的真实候选词；
// 2. 维护独立候选光标，遥控器左右移动时不立即上屏；
// 3. 始终把当前候选滚动到可视区域，并突出显示焦点候选。
// =============================================================================

Item {
    id: strip

    required property Theme theme
    property bool dark: false
    property var candidates: []
    property int cursor: 0
    property bool hasPrevPage: false
    property bool hasNextPage: false
    property bool focusActive: false
    property string emptyText: ""

    readonly property int count: candidates ? candidates.length : 0
    readonly property real stripHeight: Math.round(54 * theme.uiScale)
    readonly property color cardColor: theme.paperCard
    readonly property color selectedColor: theme.paperSunken
    readonly property color focusColor: theme.focusSurface
    readonly property color focusTextColor: theme.ink
    readonly property color textColor: theme.ink
    readonly property color labelColor: theme.inkMuted
    readonly property color lineColor: theme.hairline
    readonly property color accentColor: theme.accentWarm

    signal candidateActivated(int index)
    signal previousPageRequested()
    signal nextPageRequested()

    implicitHeight: stripHeight
    height: implicitHeight

    function ensureVisible() {
        if (!candidateList || count === 0) return
        candidateList.positionViewAtIndex(Math.max(0, Math.min(cursor, count - 1)),
                                          ListView.Contain)
    }

    onCursorChanged: ensureVisible()
    onCountChanged: {
        if (count > 0) ensureVisible()
    }
    onCandidatesChanged: ensureVisible()

    Rectangle {
        anchors.fill: parent
        radius: theme.pageRowRadius
        color: theme.paperSunken
        border.width: 1
        border.color: lineColor
        opacity: strip.count > 0 ? 1.0 : 0.72
    }

    Row {
        anchors.fill: parent
        anchors.leftMargin: Math.round(theme.spacingSm * 0.7)
        anchors.rightMargin: Math.round(theme.spacingSm * 0.7)
        spacing: Math.round(theme.spacingXs)

        Item {
            id: prevButton
            width: Math.round(30 * theme.uiScale)
            height: parent.height
            visible: strip.hasPrevPage
            opacity: visible ? 1.0 : 0.0

            Text {
                anchors.centerIn: parent
                text: "‹"
                font.pixelSize: theme.scale.font(24)
                font.family: theme.fontFamily
                color: prevMouse.containsMouse ? strip.accentColor : strip.labelColor
            }
            MouseArea {
                id: prevMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: strip.previousPageRequested()
            }
        }

        ListView {
            id: candidateList
            width: parent.width - prevButton.width - nextButton.width
            height: parent.height
            orientation: ListView.Horizontal
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            spacing: Math.round(theme.spacingSm * 0.65)
            model: strip.candidates
            visible: strip.count > 0

            delegate: Rectangle {
                id: candidateCard
                required property var modelData
                required property int index

                readonly property bool selected: strip.cursor === index
                readonly property bool focused: strip.focusActive && selected

                width: candidateRow.implicitWidth + Math.round(theme.spacingMd * 1.5)
                height: Math.round(42 * theme.uiScale)
                y: (ListView.view ? (ListView.view.height - height) / 2 : 0)
                radius: theme.pageNavRadius
                color: focused
                    ? strip.focusColor
                    : (selected ? strip.selectedColor : strip.cardColor)
                border.width: focused ? theme.shellFocusBorderWidth : 1
                border.color: focused
                    ? theme.focusInk
                    : (selected ? strip.accentColor : strip.lineColor)

                Row {
                    id: candidateRow
                    anchors.centerIn: parent
                    spacing: Math.round(theme.spacingSm * 0.55)

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.label
                        font.pixelSize: theme.scale.font(12)
                        font.family: theme.fontFamily
                        font.weight: Font.DemiBold
                        color: candidateCard.focused
                            ? Qt.rgba(strip.focusTextColor.r, strip.focusTextColor.g, strip.focusTextColor.b, 0.7)
                            : strip.labelColor
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.text
                        font.pixelSize: theme.scale.font(16)
                        font.weight: candidateCard.selected ? Font.DemiBold : Font.Normal
                        font.family: theme.fontFamily
                        color: candidateCard.focused ? strip.focusTextColor : strip.textColor
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: strip.candidateActivated(index)
                }
            }
        }

        Text {
            visible: strip.count === 0
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - prevButton.width - nextButton.width
            text: strip.emptyText
            elide: Text.ElideRight
            font.pixelSize: theme.scale.font(10.5)
            font.family: theme.fontFamily
            color: strip.labelColor
        }

        Item {
            id: nextButton
            width: Math.round(30 * theme.uiScale)
            height: parent.height
            visible: strip.hasNextPage

            Text {
                anchors.centerIn: parent
                text: "›"
                font.pixelSize: theme.scale.font(24)
                font.family: theme.fontFamily
                color: nextMouse.containsMouse ? strip.accentColor : strip.labelColor
            }
            MouseArea {
                id: nextMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: strip.nextPageRequested()
            }
        }
    }
}