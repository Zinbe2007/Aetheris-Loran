import QtQuick
import "../theme"
import "../components"
import "../services"

// =============================================================================
// Aetheris 观澜 · Loran - 全屏大屏应用库视图 (AppDrawerPage)
// =============================================================================
// 职责：
// 1. 采用经典“垂直圆角方形底座 + 底部居中文字”网格布局；
// 2. 6 列 × 3.5 行网格空间分配（cellWidth: gridWidth / 6，cellHeight: 220px）；
// 3. 116×116px (radius: 26) 深色底座，内嵌 60×60px 图标；
// 4. 选中态底座平滑执行 scale: 1.12 放大动画，底座从 #161920 提亮至 #252C3A，2px 纯白边框；
// 5. 底部文字放宽至 (cellWidth - 24) 单行居中显示（elide: Text.ElideRight）；
// 6. 保留快捷键 (Tab / Shift+Tab / [ / ]) 与手柄肩键 (LB / RB) 一键切换分类。
// =============================================================================

FocusScope {
    id: appDrawerPage

    required property Theme theme
    // 由 Main.qml 注入：页面内异步回调请求焦点时必须先通过统一仲裁，
    // 不能在系统菜单/身份门/输入面板打开时把焦点抢回来。
    property var focusManager: null

    function requestPageFocus(item) {
        if (!item) return false
        if (focusManager) return focusManager.requestPageFocus(item)
        item.forceActiveFocus()
        return true
    }

    required property AppService appService
    property var currentTime: new Date()

    signal backRequested()
    signal appLaunched(string appId, string title)
    signal openTerminalRequested()

    // 底部控制器提示栏：应用库真实支持的操作。
    readonly property var actionBarActions: [
        { id: "move", label: "移动", gamepad: "LS", remote: "DPAD", enabled: true },
        { id: "confirm", label: "启动", gamepad: "A", remote: "OK", enabled: true },
        { id: "prevTab", label: "上一分类", gamepad: "LB", remote: "", enabled: true },
        { id: "nextTab", label: "下一分类", gamepad: "RB", remote: "", enabled: true },
        { id: "back", label: "返回", gamepad: "B", remote: "BACK", enabled: true }
    ]


    // -------------------------------------------------------------------------
    // 1. 分类定义与数据过滤引擎
    // -------------------------------------------------------------------------
    readonly property var categoryList: [
        { id: "all", name: "全部应用" },
        { id: "media", name: "影音娱乐" },
        { id: "network", name: "网络与设备" },
        { id: "creative", name: "创作与游戏" },
        { id: "utility", name: "实用工具" }
    ]

    property int activeCategoryIndex: 0
    property var filteredApps: []
    readonly property int columnsCount: 6

    // 终端统一收口至右上角全局系统菜单 (PowerDialog)，应用库中不再重复显示。
    function isHiddenSystemApp(app) {
        if (!app) return false
        var appId = String(app.appId || "").toLowerCase()
        var desktopFile = String(app.desktopFile || "").toLowerCase()
        return appId === "cinnamon-settings" ||
               appId === "cinnamon-settings.desktop" ||
               desktopFile === "cinnamon-settings.desktop" ||
               appId === "aetheris-terminal" ||
               appId === "xterm" || appId === "konsole" || appId === "gnome-terminal" ||
               appId === "xfce4-terminal" || appId === "kitty" || appId === "alacritty" ||
               appId === "foot" || appId === "wezterm" ||
               desktopFile === "aetheris-terminal.desktop"
    }

    readonly property var builtinDrawerApps: []

    function updateFilteredApps() {
        var catId = categoryList[activeCategoryIndex].id
        var result = []
        var all = appDrawerPage.appService.installedApps

        if (all && all.length > 0) {
            for (var i = 0; i < all.length; i++) {
                var app = all[i]
                if (isHiddenSystemApp(app)) continue
                if (appDrawerPage.appService.systemService
                    && !appDrawerPage.appService.systemService.isAppAllowed(String(app.appId || ""))) continue

                var cats = (app.categories || "")
                var matched = (catId === "all")

                if (catId === "media") {
                    matched = /Audio|Video|Player|TV/i.test(cats)
                } else if (catId === "network") {
                    matched = /Network|WebBrowser|Email|FileTransfer/i.test(cats)
                } else if (catId === "creative") {
                    matched = /Office|Graphics|Photography|Education|Game/i.test(cats)
                } else if (catId === "utility") {
                    matched = /Utility|Accessories|Calculator|Archiving|Compression/i.test(cats)
                }

                if (matched) {
                    result.push(app)
                }
            }
        }

        for (var b = 0; b < builtinDrawerApps.length; b++) {
            var bApp = builtinDrawerApps[b]
            if (catId === "all" || catId === "utility")
                result.push(bApp)
        }

        filteredApps = result
        normalizeGridFocus()
    }

    // 数据动态变化后的焦点收敛：
    // 1. 索引越界时 clamp 到最后一个磁贴；
    // 2. 列表为空时绝不把焦点留在没有 delegate 的 GridView 上。
    function normalizeGridFocus() {
        if (typeof appGrid === "undefined" || !appGrid)
            return
        if (filteredApps.length === 0) {
            appGrid.currentIndex = -1
            if (appGrid.activeFocus && typeof categoryTabBar !== "undefined" && categoryTabBar)
                requestPageFocus(categoryTabBar)
            return
        }
        if (appGrid.currentIndex < 0)
            appGrid.currentIndex = 0
        else if (appGrid.currentIndex >= filteredApps.length)
            appGrid.currentIndex = filteredApps.length - 1
    }

    function nextCategory() {
        if (activeCategoryIndex < categoryList.length - 1) {
            activeCategoryIndex++
        } else {
            activeCategoryIndex = 0
        }
    }

    function previousCategory() {
        if (activeCategoryIndex > 0) {
            activeCategoryIndex--
        } else {
            activeCategoryIndex = categoryList.length - 1
        }
    }

    onActiveCategoryIndexChanged: {
        updateFilteredApps()
        if (filteredApps.length > 0) {
            appGrid.currentIndex = 0
            appGrid.positionViewAtBeginning()
        }
        normalizeGridFocus()
    }

    Connections {
        target: appDrawerPage.appService
        function onInstalledAppsChanged() {
            appDrawerPage.updateFilteredApps()
        }
    }

    Component.onCompleted: {
        updateFilteredApps()
    }

    // -------------------------------------------------------------------------
    // 2. 快捷键监听 (Tab / Shift+Tab / [ / ])
    // -------------------------------------------------------------------------
    // Shortcut 默认是窗口级：必须显式限定在应用库持有焦点时，
    // 否则在 Home / 影视 / 音乐 / 设置中按 Tab 会静默修改抽屉分类。
    readonly property bool pageFocused: visible && activeFocus

    Shortcut {
        sequence: "Tab"
        enabled: appDrawerPage.pageFocused
        onActivated: appDrawerPage.nextCategory()
    }

    Shortcut {
        sequence: "Backtab"
        enabled: appDrawerPage.pageFocused
        onActivated: appDrawerPage.previousCategory()
    }

    Shortcut {
        sequence: "]"
        enabled: appDrawerPage.pageFocused
        onActivated: appDrawerPage.nextCategory()
    }

    Shortcut {
        sequence: "["
        enabled: appDrawerPage.pageFocused
        onActivated: appDrawerPage.previousCategory()
    }

    // -------------------------------------------------------------------------
    // 3. 背景层：米白色纸感背景
    // -------------------------------------------------------------------------
    Rectangle {
        id: bgMask
        anchors.fill: parent
        color: appDrawerPage.theme.paper
    }

    // -------------------------------------------------------------------------
    // 4. 顶部导航与分类筛选栏 (TopHeader & Category Tabs)
    // -------------------------------------------------------------------------
    Item {
        id: headerBar
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: appDrawerPage.theme.safeMarginH
        anchors.rightMargin: appDrawerPage.theme.safeMarginH
        height: Math.round(74 * appDrawerPage.theme.uiScale)

        // 左侧：干净标题（打开软件后名称旁不放图标）
        Column {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Math.round(2 * appDrawerPage.theme.uiScale)

            Text {
                text: "应用"
                font.pixelSize: appDrawerPage.theme.pageHeaderTitleSize
                font.weight: Font.DemiBold
                font.family: appDrawerPage.theme.fontFamily
                color: appDrawerPage.theme.ink
            }
        }

        // 右侧：应用库专属分类胶囊
        FocusScope {
            id: categoryTabBar
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            width: tabRowWrapper.width
            height: tabRowWrapper.height

            property bool isTabFocused: categoryTabBar.activeFocus

            Keys.onLeftPressed: {
                appDrawerPage.previousCategory()
            }

            Keys.onRightPressed: {
                appDrawerPage.nextCategory()
            }

            Keys.onDownPressed: {
                if (appDrawerPage.filteredApps.length > 0)
                    requestPageFocus(appGrid)
            }

            Keys.onReturnPressed: appDrawerPage.activateCurrent()
            Keys.onEnterPressed: appDrawerPage.activateCurrent()
            Keys.onSpacePressed: appDrawerPage.activateCurrent()
            Keys.onSelectPressed: appDrawerPage.activateCurrent()

            Row {
                id: tabRowWrapper
                spacing: Math.round(8 * appDrawerPage.theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter

                // 核心分类胶囊列表
                Row {
                    id: tabRow
                    spacing: Math.round(6 * appDrawerPage.theme.uiScale)
                    anchors.verticalCenter: parent.verticalCenter

                    Repeater {
                        model: appDrawerPage.categoryList

                        Rectangle {
                            id: tabPill
                            required property var modelData
                            required property int index

                            readonly property bool isSelected: (index === appDrawerPage.activeCategoryIndex)
                            readonly property bool isFocused: (categoryTabBar.activeFocus && isSelected)

                            width: tabText.width + Math.round(26 * appDrawerPage.theme.uiScale)
                            height: Math.round(32 * appDrawerPage.theme.uiScale)
                            radius: height / 2

                            color: isFocused
                                   ? appDrawerPage.theme.focusInk
                                   : (isSelected ? appDrawerPage.theme.ink : appDrawerPage.theme.paperElevated)

                            border.color: isFocused
                                          ? appDrawerPage.theme.accentWarm
                                          : (isSelected ? appDrawerPage.theme.ink : appDrawerPage.theme.hairline)
                            border.width: isFocused ? 2 : 1

                            scale: isFocused ? 1.04 : (tabMouseArea.containsMouse ? 1.02 : 1.0)
                            Behavior on scale { NumberAnimation { duration: 130 } }
                            Behavior on color { ColorAnimation { duration: 130 } }
                            Behavior on border.color { ColorAnimation { duration: 130 } }

                            Text {
                                id: tabText
                                anchors.centerIn: parent
                                text: tabPill.modelData.name
                                font.pixelSize: Math.round(13 * appDrawerPage.theme.uiScale)
                                font.weight: tabPill.isSelected ? Font.DemiBold : Font.Normal
                                font.family: appDrawerPage.theme.fontFamily
                                color: (tabPill.isFocused || tabPill.isSelected)
                                       ? appDrawerPage.theme.focusInkText
                                       : appDrawerPage.theme.inkSecondary
                            }

                            MouseArea {
                                id: tabMouseArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    appDrawerPage.activeCategoryIndex = index
                                    requestPageFocus(categoryTabBar)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 5. 核心 6 列 × 3.5 行垂直方形网格 (GridView)
    // -------------------------------------------------------------------------
    Item {
        id: gridContainer
        anchors.top: headerBar.bottom
        anchors.bottom: bottomBar.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: appDrawerPage.theme.safeMarginH
        anchors.rightMargin: appDrawerPage.theme.safeMarginH
        anchors.bottomMargin: appDrawerPage.theme.spacingSm

        GridView {
            id: appGrid
            anchors.fill: parent
            clip: true
            cacheBuffer: Math.round(appDrawerPage.theme.scale.h(440))

            // 启用焦点跟踪与自动平滑滚动
            highlight: Item {}
            highlightFollowsCurrentItem: true

            onCurrentIndexChanged: {
                if (currentIndex >= 0) {
                    positionViewAtIndex(currentIndex, GridView.Contain)
                }
            }

            Behavior on contentY {
                NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
            }

            // 6 列网格，每行宽 gridWidth / 6，行高 200px
            cellWidth: Math.floor(gridContainer.width / 6)
            cellHeight: Math.round(200 * appDrawerPage.theme.uiScale)

            model: appDrawerPage.filteredApps

            readonly property int columnsCount: 6

            // 遥控器与键盘焦点流转
            Keys.onUpPressed: function(event) {
                if (appGrid.currentIndex < appGrid.columnsCount) {
                    requestPageFocus(categoryTabBar)
                    event.accepted = true
                } else {
                    appGrid.moveCurrentIndexUp()
                    event.accepted = true
                }
            }

            Keys.onDownPressed: function(event) {
                if (appGrid.currentIndex + appGrid.columnsCount < appDrawerPage.filteredApps.length) {
                    appGrid.moveCurrentIndexDown()
                } else if (appGrid.currentIndex < appDrawerPage.filteredApps.length - 1) {
                    // 防止最后一列不完全行导致按 Down 焦点死锁无法进入最后一行
                    appGrid.currentIndex = appDrawerPage.filteredApps.length - 1
                }
                event.accepted = true
            }

            Keys.onLeftPressed: function(event) {
                appGrid.moveCurrentIndexLeft()
                event.accepted = true
            }

            Keys.onRightPressed: function(event) {
                appGrid.moveCurrentIndexRight()
                event.accepted = true
            }

            Keys.onReturnPressed: activateCurrent()
            Keys.onEnterPressed: activateCurrent()
            Keys.onSpacePressed: activateCurrent()
            Keys.onSelectPressed: activateCurrent()

            function activateCurrent() {
                if (appGrid.currentIndex >= 0 && appGrid.currentIndex < appDrawerPage.filteredApps.length) {
                    var target = appDrawerPage.filteredApps[appGrid.currentIndex]
                    appDrawerPage.launchAppItem(target)
                }
            }

            delegate: Item {
                id: tileWrapper
                width: appGrid.cellWidth
                height: appGrid.cellHeight

                required property var modelData
                required property int index

                AppTile {
                    id: tileComponent
                    anchors.centerIn: parent
                    width: appGrid.cellWidth
                    height: appGrid.cellHeight
                    theme: appDrawerPage.theme
                    appData: tileWrapper.modelData

                    drawerMode: true
                    iconBoxSize: Math.round(116 * appDrawerPage.theme.uiScale)
                    iconBoxRadius: Math.round(26 * appDrawerPage.theme.uiScale)
                    iconSize: Math.round(72 * appDrawerPage.theme.uiScale)
                    textWidth: appGrid.cellWidth - Math.round(20 * appDrawerPage.theme.uiScale)

                    isSelected: (tileWrapper.index === appGrid.currentIndex)
                    isDockFocused: appGrid.activeFocus
                    isRunning: (tileWrapper.modelData && appDrawerPage.appService.runningAppId !== "" &&
                               (appDrawerPage.appService.runningAppId === tileWrapper.modelData.appId ||
                                appDrawerPage.appService.runningAppId === tileWrapper.modelData.desktopFile))

                    onActivated: {
                        appGrid.currentIndex = tileWrapper.index
                        requestPageFocus(appGrid)
                        appDrawerPage.launchAppItem(tileWrapper.modelData)
                    }
                }
            }

            // 空状态：区分“整个应用库为空”和“当前分类为空”，并解释隐藏规则。
            Item {
                anchors.centerIn: parent
                visible: appDrawerPage.filteredApps.length === 0
                width: Math.min(gridContainer.width * 0.82,
                                Math.round(560 * appDrawerPage.theme.uiScale))
                height: emptyColumn.height

                Column {
                    id: emptyColumn
                    anchors.centerIn: parent
                    width: parent.width
                    spacing: appDrawerPage.theme.spacingMd

                    Text {
                        width: parent.width
                        text: (appDrawerPage.activeCategoryIndex === 0
                               && appDrawerPage.appService.hiddenAppsCount > 0)
                              ? "应用库暂无可用入口"
                              : "该分类下暂无应用"
                        font.pixelSize: appDrawerPage.theme.fontHeading
                        font.weight: Font.DemiBold
                        font.family: appDrawerPage.theme.fontFamily
                        color: appDrawerPage.theme.ink
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                    }

                    Text {
                        width: parent.width
                        visible: appDrawerPage.activeCategoryIndex === 0
                        text: appDrawerPage.appService.hiddenAppsCount > 0
                              ? ""
                              : "连接 USB 或安装应用后会自动显示"
                        font.pixelSize: appDrawerPage.theme.fontCaption
                        font.family: appDrawerPage.theme.fontFamily
                        color: appDrawerPage.theme.textOnLightSecondary
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                    }

                    Rectangle {
                        visible: appDrawerPage.activeCategoryIndex !== 0
                        width: Math.round(156 * appDrawerPage.theme.uiScale)
                        height: Math.round(38 * appDrawerPage.theme.uiScale)
                        radius: appDrawerPage.theme.radiusPill
                        color: appDrawerPage.theme.paperCard
                        border.color: appDrawerPage.theme.accentWarm
                        border.width: 1.2
                        anchors.horizontalCenter: parent.horizontalCenter

                        Text {
                            anchors.centerIn: parent
                            text: "返回全部应用"
                            font.pixelSize: appDrawerPage.theme.fontCaption
                            font.family: appDrawerPage.theme.fontFamily
                            font.weight: Font.Medium
                            color: appDrawerPage.theme.accentWarm
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                appDrawerPage.activeCategoryIndex = 0
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 6. 底部按键指引栏 (BottomBar)
    // -------------------------------------------------------------------------
    Item {
        id: bottomBar
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: appDrawerPage.theme.safeMarginH
        anchors.rightMargin: appDrawerPage.theme.safeMarginH
        height: 0
        visible: false
    }

    // -------------------------------------------------------------------------
    // 7. 瞬态交互气泡 (ToastNotification)
    // -------------------------------------------------------------------------
    ToastNotification {
        id: drawerToast
        theme: appDrawerPage.theme
        anchors.bottom: bottomBar.top
        anchors.bottomMargin: appDrawerPage.theme.spacingSm
        anchors.horizontalCenter: parent.horizontalCenter
    }

    function showToast(msg) {
        drawerToast.show(msg)
    }

    property string defaultBrowserUrl: ""
    property bool preferBuiltinBrowser: true

    signal browseRequested(string url)

    function launchAppItem(item) {
        if (!item) return
        if (item.appId === "aetheris-terminal") {
            appDrawerPage.openTerminalRequested()
            return
        }
        var title = item.title ? item.title : item.name
        if (item.appId === "browser" && appDrawerPage.preferBuiltinBrowser) {
            showToast("正在打开浏览器…")
            appDrawerPage.browseRequested(appDrawerPage.defaultBrowserUrl)
            return
        }
        showToast("正在启动 " + title + "...")
        var success = appDrawerPage.appService.launch(item.appId, item.desktopFile, item.exec, title)
        if (success) {
            appDrawerPage.appLaunched(item.appId, title)
        }
    }

    // -------------------------------------------------------------------------
    // 8. 焦点自愈与状态保持接口
    // -------------------------------------------------------------------------
    readonly property bool isGridFocused: appGrid.activeFocus
    readonly property bool isTabFocused: categoryTabBar.activeFocus
    readonly property alias categoryTabBar: categoryTabBar
    readonly property int currentGridIndex: appGrid.currentIndex

    function focusFirstApp() {
        if (filteredApps.length > 0) {
            appGrid.currentIndex = Math.max(0, Math.min(appGrid.currentIndex, filteredApps.length - 1))
            requestPageFocus(appGrid)
        } else {
            requestPageFocus(categoryTabBar)
        }
    }

    function focusDefaultFocus() {
        focusFirstApp()
    }

    function captureFocusContext() {
        return {
            section: categoryTabBar.activeFocus ? "categories" : "grid",
            activeCategoryIndex: activeCategoryIndex,
            gridIndex: appGrid.currentIndex
        }
    }

    function restoreFocusContext(ctx) {
        if (!ctx) {
            focusFirstApp()
            return
        }

        if (typeof ctx.activeCategoryIndex === "number" &&
                ctx.activeCategoryIndex >= 0 && ctx.activeCategoryIndex < categoryList.length) {
            if (activeCategoryIndex !== ctx.activeCategoryIndex)
                activeCategoryIndex = ctx.activeCategoryIndex
        }
        // 分类切换会同步重建 filteredApps，再做范围校验
        updateFilteredApps()

        if (ctx.section === "categories") {
            requestPageFocus(categoryTabBar)
            return
        }

        if (filteredApps.length === 0) {
            requestPageFocus(categoryTabBar)
            return
        }

        var index = 0
        if (typeof ctx.gridIndex === "number" && ctx.gridIndex >= 0)
            index = Math.min(ctx.gridIndex, filteredApps.length - 1)
        appGrid.currentIndex = index
        requestPageFocus(appGrid)
    }

    function navigateLeft() {
        if (categoryTabBar.activeFocus) {
            previousCategory()
        } else {
            if (!appGrid.activeFocus) requestPageFocus(appGrid)
            appGrid.moveCurrentIndexLeft()
        }
    }

    function navigateRight() {
        if (categoryTabBar.activeFocus) {
            nextCategory()
        } else {
            if (!appGrid.activeFocus) requestPageFocus(appGrid)
            appGrid.moveCurrentIndexRight()
        }
    }

    function navigateUp() {
        if (categoryTabBar.activeFocus) {
            // 最顶层
        } else {
            if (!appGrid.activeFocus) {
                requestPageFocus(appGrid)
                return
            }
            if (appGrid.currentIndex < appGrid.columnsCount) {
                requestPageFocus(categoryTabBar)
            } else {
                appGrid.moveCurrentIndexUp()
            }
        }
    }

    function navigateDown() {
        if (categoryTabBar.activeFocus) {
            if (filteredApps.length > 0) requestPageFocus(appGrid)
        } else {
            if (!appGrid.activeFocus) requestPageFocus(appGrid)
            if (filteredApps.length === 0) {
                requestPageFocus(categoryTabBar)
                return
            }
            if (appGrid.currentIndex + appGrid.columnsCount < filteredApps.length) {
                appGrid.moveCurrentIndexDown()
            } else if (appGrid.currentIndex < filteredApps.length - 1) {
                appGrid.currentIndex = filteredApps.length - 1
            }
        }
    }

    function activateCurrent() {
        if (categoryTabBar.activeFocus) {
            if (filteredApps.length > 0) {
                requestPageFocus(appGrid)
                return
            }
            // 空分类：确认键执行「返回全部应用」，与页面内鼠标入口保持一致
            if (activeCategoryIndex !== 0) {
                activeCategoryIndex = 0
                requestPageFocus(categoryTabBar)
                showToast("当前分类暂无应用，已返回全部应用")
            } else {
                var hiddenCount = appDrawerPage.appService.hiddenAppsCount
                showToast(hiddenCount > 0
                          ? "应用库暂无可用入口"
                          : "尚未安装可展示的应用")
            }
        } else {
            appGrid.activateCurrent()
        }
    }
}
