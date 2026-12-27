import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏壁纸管理面板 (WallpaperPanel)
// =============================================================================
// 遵循现有设置页视觉规范（MiSans 字体、暖米白/暖炭墨令牌与统一焦点框）：
// 1. 内置“默认条纹”及 4 套低饱和浅色静态预设；
// 2. 支持通过应用内遥控器友好选择器导入本地 JPG/JPEG/PNG/WebP 图片；
// 3. 支持删除自定义壁纸（删除当前壁纸时自动回退默认条纹）；
// 4. 预览图全部异步加载并限制 sourceSize，退出即通过 Loader 销毁释放缓存。
// =============================================================================

FocusScope {
    id: panel

    required property Theme theme
    property var systemService: null
    property bool active: true

    property int gridIndex: 0
    property int actionIndex: 0 // 0: 导入, 1: 删除选中(仅自定义), 2: 恢复默认, 3: 返回
    property string focusZone: "grid" // "grid" | "actions" | "confirmDelete"
    property int confirmIndex: 0 // 0: 取消, 1: 确认删除
    property string pendingDeleteId: ""
    property string pendingDeleteName: ""
    property bool pickerOpen: false

    readonly property int columns: 3
    readonly property var catalog: (systemService && systemService.wallpaperCatalog)
                                   ? systemService.wallpaperCatalog : []
    readonly property string activeWallpaperId: systemService ? String(systemService.wallpaperId || "default") : "default"
    readonly property var focusedItem: (gridIndex >= 0 && gridIndex < catalog.length) ? catalog[gridIndex] : null
    readonly property bool focusedIsRemovable: focusedItem !== null && focusedItem.removable === true

    readonly property var actionButtons: {
        var list = [{ id: "import", label: "导入本地图片", primary: true }]
        if (focusedIsRemovable)
            list.push({ id: "delete", label: "删除所选壁纸", danger: true })
        list.push({ id: "reset", label: "恢复默认" })
        list.push({ id: "close", label: "返回" })
        return list
    }
    onActionButtonsChanged: {
        if (actionIndex >= actionButtons.length)
            actionIndex = Math.max(0, actionButtons.length - 1)
    }

    readonly property var actionBarActions: {
        if (pickerOpen && pickerLoader.item)
            return pickerLoader.item.actionBarActions
        if (focusZone === "confirmDelete") {
            return [
                { id: "confirm", label: "确认", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "取消", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        var hints = [
            { id: "move", label: "选择", gamepad: "LS", remote: "DPAD", enabled: true },
            { id: "confirm", label: focusZone === "grid" ? "应用壁纸" : "执行", enabled: true }
        ]
        if (focusZone === "grid" && focusedIsRemovable)
            hints.push({ id: "close", label: "删除", gamepad: "X", remote: "MENU", kbd: "Del", kbdLabel: "删除", enabled: true })
        hints.push({ id: "back", label: "返回", enabled: true })
        return hints
    }

    signal closed()
    signal toastRequested(string message)

    visible: active
    focus: active
    enabled: active

    function syncSelectionToActive() {
        for (var i = 0; i < catalog.length; ++i) {
            if (String(catalog[i].id) === activeWallpaperId) {
                gridIndex = i
                ensureGridVisible()
                return
            }
        }
        if (gridIndex >= catalog.length)
            gridIndex = Math.max(0, catalog.length - 1)
    }

    function ensureGridVisible() {
        if (!gridView || catalog.length === 0) return
        gridView.positionViewAtIndex(gridIndex, GridView.Contain)
    }

    function applyFocusedWallpaper() {
        if (!focusedItem || !systemService) return
        var ok = systemService.setWallpaper(String(focusedItem.id))
        if (ok)
            toastRequested("已切换壁纸：" + String(focusedItem.name || ""))
        else
            toastRequested("所选壁纸不可用，已自动回退到默认条纹")
    }

    function requestDeleteFocused() {
        if (!focusedItem || focusedItem.removable !== true) return
        pendingDeleteId = String(focusedItem.id)
        pendingDeleteName = String(focusedItem.name || "自定义壁纸")
        confirmIndex = 0
        focusZone = "confirmDelete"
    }

    function confirmDelete() {
        if (!systemService || pendingDeleteId.length === 0) {
            focusZone = "grid"
            return
        }
        var res = systemService.removeWallpaper(pendingDeleteId)
        pendingDeleteId = ""
        pendingDeleteName = ""
        focusZone = "grid"
        if (res && res.ok === true) {
            if (gridIndex >= catalog.length)
                gridIndex = Math.max(0, catalog.length - 1)
            actionIndex = Math.min(actionIndex, Math.max(0, actionButtons.length - 1))
            toastRequested(res.revertedToDefault
                           ? "已删除当前壁纸并自动回退到默认条纹"
                           : "已删除自定义壁纸")
        } else {
            toastRequested((res && res.error) ? String(res.error) : "删除壁纸失败")
        }
    }

    function openImportPicker() {
        pickerOpen = true
    }

    function closeImportPicker() {
        pickerOpen = false
        Qt.callLater(function() { panel.forceActiveFocus() })
    }

    function activateAction(actId) {
        if (actId === "import") {
            openImportPicker()
        } else if (actId === "delete") {
            requestDeleteFocused()
        } else if (actId === "reset") {
            if (systemService) {
                systemService.setWallpaper("default")
                syncSelectionToActive()
                toastRequested("已恢复默认条纹壁纸")
            }
        } else if (actId === "close") {
            panel.closed()
        }
    }

    function handleGamepadAction(action) {
        if (!active) return false
        if (pickerOpen && pickerLoader.item) {
            return pickerLoader.item.handleGamepadAction(action)
        }
        if (focusZone === "confirmDelete") {
            if (action === "left" || action === "right")
                confirmIndex = confirmIndex === 0 ? 1 : 0
            else if (action === "confirm") {
                if (confirmIndex === 1) confirmDelete()
                else focusZone = "grid"
            } else if (action === "back") {
                focusZone = "grid"
            }
            return true
        }
        if (action === "back") {
            panel.closed()
            return true
        }
        if (action === "delete" || action === "close" || action === "menu" || action === "x") {
            if (focusZone === "grid" && focusedIsRemovable)
                requestDeleteFocused()
            return true
        }
        if (action === "confirm") {
            if (focusZone === "grid") {
                applyFocusedWallpaper()
            } else if (focusZone === "actions") {
                var btn = actionButtons[Math.max(0, Math.min(actionIndex, actionButtons.length - 1))]
                if (btn) activateAction(btn.id)
            }
            return true
        }
        if (focusZone === "grid") {
            var count = catalog.length
            if (count === 0) {
                focusZone = "actions"
                return true
            }
            if (action === "left") {
                gridIndex = (gridIndex - 1 + count) % count
                ensureGridVisible()
            } else if (action === "right") {
                gridIndex = (gridIndex + 1) % count
                ensureGridVisible()
            } else if (action === "up") {
                if (gridIndex >= columns) {
                    gridIndex -= columns
                    ensureGridVisible()
                } else {
                    focusZone = "actions"
                    actionIndex = Math.min(actionIndex, Math.max(0, actionButtons.length - 1))
                }
            } else if (action === "down") {
                if (gridIndex + columns < count) {
                    gridIndex += columns
                    ensureGridVisible()
                } else {
                    focusZone = "actions"
                    actionIndex = Math.min(actionIndex, Math.max(0, actionButtons.length - 1))
                }
            }
        } else if (focusZone === "actions") {
            var btnCount = actionButtons.length
            if (action === "left")
                actionIndex = (actionIndex - 1 + btnCount) % btnCount
            else if (action === "right")
                actionIndex = (actionIndex + 1) % btnCount
            else if (action === "up") {
                focusZone = "grid"
                ensureGridVisible()
            } else if (action === "down") {
                focusZone = "grid"
                ensureGridVisible()
            }
        }
        return true
    }

    Keys.onPressed: function(event) {
        if (pickerOpen) return
        var handled = true
        if (event.key === Qt.Key_Up) handleGamepadAction("up")
        else if (event.key === Qt.Key_Down) handleGamepadAction("down")
        else if (event.key === Qt.Key_Left) handleGamepadAction("left")
        else if (event.key === Qt.Key_Right) handleGamepadAction("right")
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space || event.key === Qt.Key_Select)
            handleGamepadAction("confirm")
        else if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back)
            handleGamepadAction("back")
        else if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace)
            handleGamepadAction("delete")
        else
            handled = false
        event.accepted = handled
    }

    Component.onCompleted: {
        syncSelectionToActive()
        Qt.callLater(function() { panel.forceActiveFocus() })
    }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(panel.theme.scrim.r, panel.theme.scrim.g, panel.theme.scrim.b, 0.56)
        MouseArea { anchors.fill: parent; onClicked: {} }
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(Math.round(1120 * theme.uiScale), parent.width - Math.round(72 * theme.uiScale))
        height: Math.min(Math.round(720 * theme.uiScale), parent.height - Math.round(72 * theme.uiScale))
        radius: theme.radiusLg
        color: theme.paperElevated
        border.width: 1
        border.color: theme.hairlineStrong

        Column {
            anchors.fill: parent
            anchors.margins: Math.round(28 * theme.uiScale)
            spacing: Math.round(18 * theme.uiScale)

            // 头部标题
            Row {
                width: parent.width
                spacing: Math.round(12 * theme.uiScale)

                LineGlyph {
                    width: Math.round(24 * theme.uiScale)
                    height: Math.round(24 * theme.uiScale)
                    kind: "image"
                    stroke: theme.accentWarm
                    anchors.verticalCenter: parent.verticalCenter
                }

                Column {
                    spacing: Math.round(3 * theme.uiScale)
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        text: "Home 页壁纸"
                        font.pixelSize: Math.round(24 * theme.uiScale)
                        font.weight: Font.Bold
                        font.family: theme.fontFamily
                        color: theme.ink
                    }

                    Text {
                        text: "默认保留米白竖条纹；可选择浅色内置预设，或导入本地 JPG / PNG / WebP 图片"
                        font.pixelSize: Math.round(13 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: theme.inkSecondary
                    }
                }
            }

            // 壁纸卡片网格
            GridView {
                id: gridView
                width: parent.width
                height: parent.height - Math.round(146 * theme.uiScale)
                clip: true
                cellWidth: Math.floor(width / panel.columns)
                cellHeight: Math.round(cellWidth * 0.62)
                model: panel.catalog

                delegate: Item {
                    id: cardWrap
                    width: gridView.cellWidth
                    height: gridView.cellHeight
                    required property var modelData
                    required property int index

                    readonly property bool isFocused: panel.focusZone === "grid" && panel.gridIndex === index
                    readonly property bool isActiveWp: String(modelData.id) === panel.activeWallpaperId

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: Math.round(8 * theme.uiScale)
                        radius: theme.radiusMd
                        color: cardWrap.isFocused ? theme.focusSurface : theme.paperCard
                        border.width: cardWrap.isFocused ? theme.shellFocusBorderWidth : (cardWrap.isActiveWp ? 1.5 : 1)
                        border.color: cardWrap.isFocused
                                      ? theme.focusWarm
                                      : (cardWrap.isActiveWp ? theme.accentWarm : theme.hairline)
                        scale: cardWrap.isFocused ? 1.02 : 1.0

                        Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                        Behavior on border.color { ColorAnimation { duration: 120 } }

                        Column {
                            anchors.fill: parent
                            anchors.margins: Math.round(10 * theme.uiScale)
                            spacing: Math.round(8 * theme.uiScale)

                            // 缩略图区域
                            Item {
                                width: parent.width
                                height: parent.height - Math.round(32 * theme.uiScale)

                                Rectangle {
                                    id: thumbFrame
                                    anchors.fill: parent
                                    radius: theme.radiusSm
                                    color: theme.paperSunken
                                    clip: true

                                    // 内置默认/预设样式实时渲染（极低内存开销）
                                    PaperBackground {
                                        anchors.fill: parent
                                        visible: modelData.kind !== "custom"
                                        theme: panel.theme
                                        wallpaper: modelData
                                    }

                                    // 自定义图片缩略图（异步 + 限制 decoded sourceSize）
                                    Image {
                                        anchors.fill: parent
                                        visible: modelData.kind === "custom"
                                        source: modelData.kind === "custom"
                                                ? String(modelData.thumbnail || modelData.source || "")
                                                : ""
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                        cache: false
                                        sourceSize: Qt.size(Math.max(1, Math.round(width * 1.5)),
                                                            Math.max(1, Math.round(height * 1.5)))
                                    }

                                    // 当前使用角标
                                    Rectangle {
                                        visible: cardWrap.isActiveWp
                                        anchors.top: parent.top
                                        anchors.right: parent.right
                                        anchors.margins: Math.round(8 * theme.uiScale)
                                        height: Math.round(24 * theme.uiScale)
                                        width: activeBadgeText.implicitWidth + Math.round(16 * theme.uiScale)
                                        radius: height / 2
                                        color: theme.focusInk

                                        Text {
                                            id: activeBadgeText
                                            anchors.centerIn: parent
                                            text: "当前使用"
                                            font.pixelSize: Math.round(12 * theme.uiScale)
                                            font.weight: Font.DemiBold
                                            font.family: theme.fontFamily
                                            color: theme.focusInkText
                                        }
                                    }
                                }
                            }

                            // 名称与来源标签
                            Row {
                                width: parent.width
                                spacing: Math.round(6 * theme.uiScale)

                                Text {
                                    width: parent.width - typeTag.implicitWidth - Math.round(8 * theme.uiScale)
                                    text: String(modelData.name || "")
                                    elide: Text.ElideRight
                                    font.pixelSize: Math.round(14 * theme.uiScale)
                                    font.weight: (cardWrap.isFocused || cardWrap.isActiveWp) ? Font.DemiBold : Font.Normal
                                    font.family: theme.fontFamily
                                    color: theme.ink
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    id: typeTag
                                    text: modelData.kind === "custom"
                                          ? "自定义"
                                          : (modelData.kind === "default" ? "默认" : "内置")
                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                    font.family: theme.fontFamily
                                    color: modelData.kind === "custom" ? theme.accentWarm : theme.inkMuted
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: {
                                panel.focusZone = "grid"
                                panel.gridIndex = cardWrap.index
                            }
                            onClicked: {
                                panel.focusZone = "grid"
                                panel.gridIndex = cardWrap.index
                                panel.applyFocusedWallpaper()
                            }
                        }
                    }
                }
            }

            // 底部操作按钮行
            Row {
                anchors.right: parent.right
                spacing: Math.round(10 * theme.uiScale)

                Repeater {
                    model: panel.actionButtons
                    delegate: Rectangle {
                        required property var modelData
                        required property int index
                        readonly property bool focusedBtn: panel.focusZone === "actions" && panel.actionIndex === index
                        height: Math.round(42 * theme.uiScale)
                        width: btnLbl.implicitWidth + Math.round(34 * theme.uiScale)
                        radius: theme.radiusPill
                        color: focusedBtn
                               ? (modelData.danger ? theme.dangerSoft : theme.focusInk)
                               : (modelData.primary ? theme.paperHover : theme.paperCard)
                        border.width: focusedBtn ? theme.shellFocusBorderWidth : 1
                        border.color: focusedBtn
                                      ? theme.focusWarm
                                      : (modelData.danger ? theme.dangerSoft : theme.hairlineStrong)

                        Text {
                            id: btnLbl
                            anchors.centerIn: parent
                            text: String(modelData.label || "")
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            font.weight: (focusedBtn || modelData.primary) ? Font.DemiBold : Font.Normal
                            font.family: theme.fontFamily
                            color: focusedBtn
                                   ? (modelData.danger ? theme.onMedia : theme.focusInkText)
                                   : (modelData.danger ? theme.dangerSoft : theme.ink)
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: {
                                panel.focusZone = "actions"
                                panel.actionIndex = index
                            }
                            onClicked: {
                                panel.focusZone = "actions"
                                panel.actionIndex = index
                                panel.activateAction(modelData.id)
                            }
                        }
                    }
                }
            }
        }
    }

    // 删除确认弹窗
    Rectangle {
        visible: panel.focusZone === "confirmDelete"
        anchors.fill: parent
        color: Qt.rgba(panel.theme.scrim.r, panel.theme.scrim.g, panel.theme.scrim.b, 0.52)
        MouseArea { anchors.fill: parent; onClicked: {} }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(Math.round(520 * theme.uiScale), parent.width - Math.round(64 * theme.uiScale))
            height: confirmCol.implicitHeight + Math.round(48 * theme.uiScale)
            radius: theme.radiusLg
            color: theme.paperElevated
            border.width: 1
            border.color: theme.hairlineStrong

            Column {
                id: confirmCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Math.round(24 * theme.uiScale)
                spacing: Math.round(14 * theme.uiScale)

                Text {
                    text: "删除自定义壁纸"
                    font.pixelSize: Math.round(20 * theme.uiScale)
                    font.weight: Font.Bold
                    font.family: theme.fontFamily
                    color: theme.ink
                }

                Text {
                    width: parent.width
                    text: "确定删除壁纸「" + panel.pendingDeleteName + "」？"
                          + (panel.pendingDeleteId === panel.activeWallpaperId
                             ? "\n删除后将自动回退到默认条纹壁纸。"
                             : "")
                    wrapMode: Text.WordWrap
                    font.pixelSize: Math.round(14 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: theme.inkSecondary
                }

                Row {
                    anchors.right: parent.right
                    spacing: Math.round(10 * theme.uiScale)

                    Rectangle {
                        height: Math.round(40 * theme.uiScale)
                        width: Math.round(110 * theme.uiScale)
                        radius: theme.radiusPill
                        readonly property bool focusedBtn: panel.confirmIndex === 0
                        color: focusedBtn ? theme.focusSurface : theme.paperCard
                        border.width: focusedBtn ? theme.shellFocusBorderWidth : 1
                        border.color: focusedBtn ? theme.focusWarm : theme.hairline

                        Text {
                            anchors.centerIn: parent
                            text: "取消"
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            font.family: theme.fontFamily
                            color: theme.ink
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: panel.focusZone = "grid"
                        }
                    }

                    Rectangle {
                        height: Math.round(40 * theme.uiScale)
                        width: Math.round(126 * theme.uiScale)
                        radius: theme.radiusPill
                        readonly property bool focusedBtn: panel.confirmIndex === 1
                        color: focusedBtn ? theme.dangerSoft : theme.paperCard
                        border.width: focusedBtn ? theme.shellFocusBorderWidth : 1
                        border.color: focusedBtn ? theme.focusWarm : theme.dangerSoft

                        Text {
                            anchors.centerIn: parent
                            text: "确认删除"
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            font.weight: Font.DemiBold
                            font.family: theme.fontFamily
                            color: parent.focusedBtn ? theme.onMedia : theme.dangerSoft
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: panel.confirmDelete()
                        }
                    }
                }
            }
        }
    }

    // 懒加载应用内本地图片选择器
    Loader {
        id: pickerLoader
        anchors.fill: parent
        active: panel.pickerOpen
        sourceComponent: LocalImagePicker {
            theme: panel.theme
            onSelected: function(filePath) {
                panel.closeImportPicker()
                if (!panel.systemService) {
                    panel.toastRequested("壁纸服务不可用")
                    return
                }
                var res = panel.systemService.importWallpaper(filePath)
                if (res && res.ok === true) {
                    panel.syncSelectionToActive()
                    panel.focusZone = "grid"
                    panel.toastRequested("已导入并应用壁纸：" + String(res.name || ""))
                } else {
                    panel.toastRequested((res && res.error) ? String(res.error) : "导入壁纸失败")
                }
            }
            onCancelled: {
                panel.closeImportPicker()
            }
        }
    }
}
