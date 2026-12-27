import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 应用启动船坞 (AppDock)
// =============================================================================
// 职责：负责常用应用入口的自适应轨道滑动、居中约束及遥控器左右导航逻辑。
// =============================================================================

Item {
    id: appDock
    height: theme.shellDockHeight

    required property Theme theme
    property var model: []
    property int selectedIndex: 0
    property string runningAppId: ""
    property bool onDarkBackdrop: false

    signal itemSelected(int index)
    signal itemActivated(int index)
    signal navigateUp()

    // 遥控器与键盘方向键导航
    Keys.onLeftPressed: {
        var newIdx = (appDock.selectedIndex > 0) ? (appDock.selectedIndex - 1) : (appDock.model.length - 1)
        // 只发信号，由父级单一数据源更新 selectedIndex，避免写入破坏绑定。
        appDock.itemSelected(newIdx)
    }

    Keys.onRightPressed: {
        var newIdx = (appDock.selectedIndex < appDock.model.length - 1) ? (appDock.selectedIndex + 1) : 0
        appDock.itemSelected(newIdx)
    }

    Keys.onUpPressed: {
        appDock.navigateUp()
    }

    Keys.onDownPressed: function(event) {
        // Dock 已位于主页底部，拦截向下事件，防止焦点溢出丢失
        event.accepted = true
    }

    Keys.onReturnPressed: activateCurrent()
    Keys.onEnterPressed: activateCurrent()
    Keys.onSpacePressed: activateCurrent()
    Keys.onSelectPressed: activateCurrent()

    function activateCurrent() {
        appDock.itemActivated(appDock.selectedIndex)
    }

    // -------------------------------------------------------------------------
    // 自适应视口轨道 (当内容超出视口时，平滑将当前选中项居中展示)
    // -------------------------------------------------------------------------
    Item {
        id: dockViewport
        anchors.fill: parent
        clip: true

        Item {
            id: dockTrack
            height: parent.height
            width: dockRow.width

            readonly property real totalWidth: dockRow.width
            readonly property real availableWidth: dockViewport.width
            readonly property real selectedItemCenterX: (appDock.selectedIndex + 0.5) * (appDock.theme.shellTileWidth + appDock.theme.shellDockSpacing) - (appDock.theme.shellDockSpacing / 2)

            readonly property real targetX: {
                if (totalWidth <= availableWidth) {
                    return (availableWidth - totalWidth) / 2
                } else {
                    var desired = (availableWidth / 2) - selectedItemCenterX
                    return Math.max(availableWidth - totalWidth, Math.min(0, desired))
                }
            }

            x: targetX
            Behavior on x {
                NumberAnimation { duration: appDock.theme.animDurationNormal; easing.type: Easing.OutCubic }
            }

            Row {
                id: dockRow
                spacing: appDock.theme.shellDockSpacing
                anchors.verticalCenter: parent.verticalCenter

                Repeater {
                    model: appDock.model

                    delegate: Item {
                        id: dockTileWrapper
                        width: appDock.theme.shellTileWidth
                        height: appDock.theme.shellTileHeight
                        required property var modelData
                        required property int index

                        AppTile {
                            anchors.centerIn: parent
                            theme: appDock.theme
                            appData: dockTileWrapper.modelData
                            iconBoxSize: appDock.theme.shellIconBoxSize
                            iconBoxRadius: appDock.theme.shellIconBoxRadius
                            iconSize: appDock.theme.shellIconSize
                            textWidth: appDock.theme.shellTileWidth - Math.round(8 * appDock.theme.uiScale)
                            lightMode: true
                            onDarkBackdrop: appDock.onDarkBackdrop
                            isSelected: (dockTileWrapper.index === appDock.selectedIndex)
                            isDockFocused: appDock.activeFocus
                            isRunning: (dockTileWrapper.modelData && appDock.runningAppId !== "" && appDock.runningAppId === dockTileWrapper.modelData.appId)

                            onHovered: {
                                appDock.itemSelected(dockTileWrapper.index)
                            }

                            onActivated: {
                                appDock.itemSelected(dockTileWrapper.index)
                                appDock.forceActiveFocus()
                                appDock.itemActivated(dockTileWrapper.index)
                            }
                        }
                    }
                }
            }
        }
    }
}
