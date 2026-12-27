import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 通用页面骨架 (AppShellScaffold)
// =============================================================================
// 以本地音乐应用 (MusicPage) 为唯一视觉与交互基准：
// - 暖米白/低饱和炭墨平面底色 (theme.paper)，无多余环境渐变或壁纸
// - 左侧 248px 导航栏 (theme.paperElevated) + 1px 右侧分割线
// - 品牌标题纯文字呈现（打开软件后名称旁严禁放置图标）
// - 右侧 PageHeader + 内容区 + 可选底部控制条
// =============================================================================

Item {
    id: scaffold

    required property Theme theme
    property bool showSidebar: true
    property string brandTitle: ""
    property string brandSubtitle: ""
    property string headerTitle: ""
    property string headerSubtitle: ""
    property bool showHeaderDivider: true
    property bool showHeader: true
    property real contentPadH: theme.pageContentPadH
    property real bottomBarHeight: 0
    property bool showBottomBar: false

    default property alias content: contentSlot.data
    property alias sidebarContent: sidebarBody.data
    property alias sidebarFooter: sidebarFooterSlot.data
    property alias headerActions: pageHeader.trailing
    property alias bottomBarContent: bottomBarSlot.data

    readonly property alias headerItem: pageHeader
    readonly property alias sidebarItem: sidebarRect
    readonly property alias contentContainer: contentSlot
    readonly property real contentWidth: contentSlot.width
    readonly property real contentHeight: contentSlot.height

    // 主背景（纯平面纸感）
    Rectangle {
        anchors.fill: parent
        color: scaffold.theme.paper
    }

    // 可选底部控制条（位于侧栏与内容区下方，与 MusicPage playerBar 一致）
    Rectangle {
        id: bottomBarRect
        visible: scaffold.showBottomBar && scaffold.bottomBarHeight > 0
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: visible ? scaffold.bottomBarHeight : 0
        color: scaffold.theme.paperElevated

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 1
            color: scaffold.theme.hairline
        }

        Item {
            id: bottomBarSlot
            anchors.fill: parent
        }
    }

    // 左侧导航栏（宽度与内边距严格对齐 MusicPage）
    Rectangle {
        id: sidebarRect
        visible: scaffold.showSidebar
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: bottomBarRect.top
        width: visible ? scaffold.theme.pageSidebarWidth : 0
        color: scaffold.theme.paperElevated

        Rectangle {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 1
            color: scaffold.theme.hairline
        }

        Item {
            anchors.fill: parent
            anchors.margins: scaffold.theme.pageSidebarPad

            // 品牌标题区（纯文字，名称旁不放任何图标）
            Item {
                id: brandArea
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: scaffold.theme.scale.h(56)

                Column {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    Text {
                        width: parent.width
                        text: scaffold.brandTitle
                        font.family: scaffold.theme.fontFamily
                        font.pixelSize: scaffold.theme.pageBrandTitleSize
                        font.weight: Font.DemiBold
                        color: scaffold.theme.ink
                        elide: Text.ElideRight
                    }

                    Text {
                        width: parent.width
                        visible: scaffold.brandSubtitle.length > 0
                        text: scaffold.brandSubtitle
                        font.family: scaffold.theme.fontFamily
                        font.pixelSize: scaffold.theme.scale.font(12)
                        color: scaffold.theme.inkMuted
                        elide: Text.ElideRight
                    }
                }
            }

            Rectangle {
                id: brandDivider
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: brandArea.bottom
                anchors.topMargin: scaffold.theme.scale.h(6)
                height: 1
                color: scaffold.theme.hairline
            }

            // 导航主体插槽
            Item {
                id: sidebarBody
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: brandDivider.bottom
                anchors.topMargin: scaffold.theme.scale.h(12)
                anchors.bottom: sidebarFooterSlot.top
                anchors.bottomMargin: sidebarFooterSlot.height > 0 ? scaffold.theme.scale.h(12) : 0
            }

            // 侧栏底部状态/插件扩展插槽
            Item {
                id: sidebarFooterSlot
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: childrenRect.height
            }
        }
    }

    // 右侧主画布
    Item {
        id: mainArea
        anchors.left: sidebarRect.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: bottomBarRect.top

        PageHeader {
            id: pageHeader
            visible: scaffold.showHeader
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: scaffold.contentPadH
            anchors.rightMargin: scaffold.contentPadH
            height: visible ? scaffold.theme.pageHeaderHeight : 0
            theme: scaffold.theme
            title: scaffold.headerTitle
            subtitle: scaffold.headerSubtitle
            showDivider: scaffold.showHeaderDivider
        }

        Item {
            id: contentSlot
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: pageHeader.bottom
            anchors.bottom: parent.bottom
        }
    }
}
