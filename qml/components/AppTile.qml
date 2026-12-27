import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 单个应用入口卡片 (AppTile)
// =============================================================================
// 职责：
// 1. 垂直圆角方形底座 + 底部单行居中文字网格风格；
// 2. 116×116px (radius: 26) 深色底座，内嵌 60×60px 图标；
// 3. 选中态底座平滑执行 scale: 1.12 放大动画，背景从 #161920 提亮至 #252C3A，2px 纯白边框；
// 4. 底部文字放宽至 (cellWidth - 24) 单行居中显示（elide: Text.ElideRight）。
// =============================================================================

Item {
    id: appTile
    width: theme.cardTileWidth
    height: theme.cardTileHeight

    required property Theme theme
    property var appData: null
    property var modelData: appData
    property bool isSelected: false
    property bool isDockFocused: false
    property bool isRunning: false
    // Home 米白船坞磁贴；应用库使用独立的 drawerMode 玻璃卡
    property bool lightMode: false
    property bool drawerMode: false
    // 磁贴文字落在动态影像/深色背景上时，由背景拥有者显式声明。
    property bool onDarkBackdrop: false

    // 自适应可定制尺寸 (大屏抽屉默认 116×116, radius 26, icon 60×60)
    property real iconBoxSize: Math.round(116 * theme.uiScale)
    property real iconBoxRadius: Math.round(26 * theme.uiScale)
    property real iconSize: Math.round(60 * theme.uiScale)
    property real textWidth: appTile.width - Math.round(24 * theme.uiScale)
    property real focusScale: 1.12

    readonly property bool isItemFocused: (appTile.isSelected && appTile.isDockFocused)

    signal activated()
    signal hovered()

    // 选中时获得客厅大屏高光悬浮缩放与层级抬升
    z: appTile.isItemFocused ? 10 : 1

    MouseArea {
        id: tileMouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: {
            appTile.hovered()
        }
        onClicked: {
            appTile.activated()
        }
    }

    Column {
        anchors.centerIn: parent
        z: 2
        spacing: Math.round(14 * appTile.theme.uiScale)

        // 核心应用遮罩底座 (圆角方形底座)
        Rectangle {
            id: iconBox
            width: appTile.iconBoxSize
            height: appTile.iconBoxSize
            radius: appTile.iconBoxRadius
            anchors.horizontalCenter: parent.horizontalCenter
            antialiasing: true
            smooth: true

            // 选中时平滑放大动画
            scale: appTile.isItemFocused
                   ? (appTile.lightMode ? appTile.theme.shellFocusScale : appTile.focusScale)
                   : (tileMouseArea.containsMouse ? 1.03 : 1.0)
            z: appTile.isItemFocused ? 10 : 1

            Behavior on scale {
                NumberAnimation {
                    duration: 140
                    easing.type: Easing.OutQuad
                }
            }

            color: appTile.isItemFocused
                   ? appTile.theme.focusSurface
                   : (appTile.isSelected || tileMouseArea.containsMouse ? appTile.theme.paperHover : appTile.theme.paperCard)

            border.color: appTile.isItemFocused
                          ? appTile.theme.accentWarm
                          : (appTile.isSelected ? appTile.theme.hairlineStrong : appTile.theme.hairline)

            border.width: appTile.isItemFocused
                          ? Math.max(2, Math.round(2.5 * appTile.theme.uiScale))
                          : 1

            Behavior on color {
                ColorAnimation { duration: 140 }
            }
            Behavior on border.color {
                ColorAnimation { duration: 140 }
            }

            // 焦点外圈柔光
            Rectangle {
                anchors.fill: parent
                anchors.margins: Math.round(-4 * appTile.theme.uiScale)
                radius: parent.radius + Math.round(4 * appTile.theme.uiScale)
                color: "transparent"
                border.width: 1.5
                border.color: appTile.theme.drawerGlow
                visible: appTile.isItemFocused
            }

            readonly property string rawIcon: (appTile.appData && appTile.appData.icon) ? String(appTile.appData.icon) : ""
            readonly property bool iconIsUrl: rawIcon.indexOf("/") >= 0
                                              || rawIcon.indexOf(":") >= 0
                                              || /\.(svg|png|jpg|jpeg|webp)$/i.test(rawIcon)

            Image {
                id: tileIconImage
                anchors.centerIn: parent
                visible: parent.iconIsUrl || parent.rawIcon === ""
                source: parent.iconIsUrl
                        ? parent.rawIcon
                        : Qt.resolvedUrl("../../assets/icons/shell/apps.svg")
                width: appTile.iconSize
                height: appTile.iconSize
                sourceSize: Qt.size(Math.round(appTile.iconSize * 2), Math.round(appTile.iconSize * 2))
                asynchronous: true
                cache: true
                fillMode: Image.PreserveAspectFit
                antialiasing: true
                smooth: true
                mipmap: true
                opacity: appTile.drawerMode
                         ? 1.0
                         : (appTile.lightMode
                            ? (appTile.isItemFocused ? 1.0 : 0.92)
                            : ((appTile.isSelected || appTile.isItemFocused) ? 1.0 : 0.65))

                Behavior on opacity {
                    NumberAnimation { duration: 140 }
                }
            }

            LineGlyph {
                anchors.centerIn: parent
                visible: (!parent.iconIsUrl && parent.rawIcon !== "") || tileIconImage.status === Image.Error
                width: Math.round(appTile.iconSize * 0.72)
                height: Math.round(appTile.iconSize * 0.72)
                kind: (!parent.iconIsUrl && parent.rawIcon !== "") ? parent.rawIcon : "apps"
                stroke: appTile.isItemFocused ? appTile.theme.accentWarm : appTile.theme.iconInk
            }

            // 运行状态指示微光点
            Rectangle {
                visible: appTile.isRunning
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.margins: Math.round(6 * appTile.theme.uiScale)
                width: Math.round(9 * appTile.theme.uiScale)
                height: Math.round(9 * appTile.theme.uiScale)
                radius: width / 2
                color: appTile.drawerMode
                       ? appTile.theme.successSoft
                       : (appTile.lightMode ? appTile.theme.successSoft : "#22c55e")
                border.color: appTile.drawerMode
                              ? appTile.theme.paperCard
                              : (appTile.lightMode ? appTile.theme.paperCard : "#15803d")
                border.width: 1.5
            }
        }

        // 底部应用名称标签 (放宽宽度至 cellWidth - 24，单行居中显示)
        Text {
            text: appTile.appData ? (appTile.appData.title ? appTile.appData.title : appTile.appData.name) : ""
            font.pixelSize: appTile.drawerMode
                            ? Math.round(14 * appTile.theme.uiScale)
                            : (appTile.lightMode
                               ? Math.round(14 * appTile.theme.uiScale)
                               : Math.round(15 * appTile.theme.uiScale))
            font.weight: appTile.drawerMode
                         ? (appTile.isItemFocused ? Font.DemiBold : Font.Normal)
                         : (appTile.lightMode ? Font.DemiBold
                            : (appTile.isItemFocused ? Font.DemiBold : Font.Normal))
            font.letterSpacing: appTile.drawerMode ? 0.2 : 0
            font.family: appTile.theme.fontFamily
            color: appTile.drawerMode
                   ? (appTile.isItemFocused ? appTile.theme.ink
                      : (appTile.isSelected ? appTile.theme.ink : appTile.theme.inkSecondary))
                   : (appTile.lightMode
                      ? (appTile.onDarkBackdrop ? appTile.theme.textOnDark : appTile.theme.ink)
                      : (appTile.isItemFocused ? "#ffffff" : (appTile.isSelected ? appTile.theme.textOnDark : appTile.theme.textOnDarkSecondary)))
            style: (appTile.lightMode && appTile.onDarkBackdrop) ? Text.Outline : Text.Normal
            styleColor: Qt.rgba(0, 0, 0, 0.55)
            anchors.horizontalCenter: parent.horizontalCenter
            width: appTile.textWidth
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            maximumLineCount: 1
        }
    }
}