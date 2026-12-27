pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Window
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - Apple TV 式大屏后台多任务覆盖层 (TaskSwitcherOverlay)
// =============================================================================
// 设计与架构约束：
//   - 背景：直接复用全局 PaperBackground（暖米白纸感 + 轻微垂直纹理）
//   - 顶栏：对齐全局 TopBar 布局与排版（时间 / 日期 / 无边框状态图标紧凑单行）
//   - 主按钮：直接复用全局 ActionPillButton (variant: "primary")
//   - 底栏：严禁自绘底栏或圆标，强制复用全局唯一 ActionHintBar 组件
//   - 后端：应用列表聚合、PID 存活校验、SIGTERM->SIGKILL 全部由纯 Rust 后端承担
// =============================================================================

FocusScope {
    id: switcher
    z: 990
    anchors.fill: parent

    required property Theme theme

    property bool isOpen: false
    property bool hostedInLayerShell: false
    property bool cursorVisible: true
    property var tasks: []
    property int currentIndex: 0
    property var currentTime: new Date()
    property bool use24Hour: true
    property string activeDeviceType: "unknown"
    property bool swapAb: false
    property var effectiveBindings: ({})
    // 快捷/状态区真实数据（由 Main.qml 注入）
    property bool hasExternalApp: false
    property string externalAppName: ""
    property string externalInputMode: "pointer" // pointer | app_mapped | passthrough
    property bool networkConnected: true
    property string networkLabel: "已连接"
    property string networkPrimaryType: "none"
    property string networkPrimaryState: "disconnected"
    property int networkSignalStrength: 0
    property bool networkHasWireless: false
    property bool bluetoothAvailable: false
    property int bluetoothDeviceCount: 0
    property bool suspendAvailable: true
    property bool restartAvailable: true
    property bool powerOffAvailable: true

    // 统一遵循全系统页面契约：动态交给全局唯一 ActionHintBar 渲染
    // 重要性能约束：不依赖 currentIndex，避免每次左右切卡都重建底栏提示数组、
    // 销毁/重建 QtQuick.Shapes 矢量路径与触发底栏居中重排。
    // 多任务页面严格不负责音量调节，仅保留切卡 / 确认 / 结束应用 / 返回。
    readonly property bool hasAppCards: cardModel.count > 1
    readonly property var actionBarActions: {
        const list = [
            { id: "switch", label: "切应用", gamepad: "LR", remote: "LR", kbd: "←/→", kbdLabel: "切应用", enabled: true },
            { id: "confirm", label: hasAppCards ? "切换" : "返回首页", enabled: true }
        ]
        if (hasAppCards) {
            list.push({ id: "close", label: "结束应用", enabled: true })
        }
        list.push({ id: "back", label: "返回", enabled: true })
        return list
    }

    // 内部展示列表模型：固定保留「返回首页」卡片 + 全部运行中的应用卡片
    property ListModel cardModel: ListModel {}
    property int closingIndex: -1
    property string closingAppId: ""
    property var _dismissedAppIds: ({})
    property bool _closingAllEmpty: false
    property bool _tasksDirty: false
    property double _lastStickMoveMs: 0

    signal activateTaskRequested(string appId)
    signal returnHomeRequested()
    signal closeTaskRequested(real pid, string appId, string appName)
    signal allTasksClosed()
    signal openSystemMenuRequested()
    signal openAppLibraryRequested()
    // 仅在多任务独立 layer-shell 窗口持有独占键盘焦点时透传至全局独立 VolumeOSD，
    // 不改变多任务状态、卡片焦点或打开/关闭行为。
    signal globalVolumeRequested(int delta)
    signal globalMuteRequested()
    signal inputModeCycleRequested()
    signal powerActionRequested(string actionId) // "suspend" | "restart" | "poweroff"
    signal overlayClosed()

    readonly property real uiScale: theme ? theme.uiScale : 1.0
    readonly property bool isDark: theme ? theme.isDarkMode : false
    readonly property color inkPrimary: theme ? theme.ink : "#2E2A24"
    readonly property color inkSecondary: theme ? theme.inkSecondary : "#625B51"
    readonly property color inkMuted: theme ? theme.inkMuted : "#8E8577"
    readonly property color cardSurface: theme ? theme.paperCard : "#FCFAF5"
    readonly property color cardTintBase: theme ? theme.paperSunken : "#E9E2D5"
    readonly property color accent: theme ? theme.accentWarm : "#A9714F"
    readonly property color focusStroke: theme ? theme.focusInk : "#3A332B"
    readonly property color focusGlow: isDark ? Qt.rgba(0.92, 0.90, 0.86, 0.22)
                                              : Qt.rgba(0.23, 0.20, 0.17, 0.14)
    readonly property color hairline: theme ? theme.hairline : "#DCD3C4"
    readonly property color hairlineStrong: theme ? theme.hairlineStrong : "#C7BCAC"

    // 16:9 比例大圆角卡片尺寸（以 1920x1080 基准自适应）
    readonly property real cardWidth: Math.min(Math.round(520 * uiScale), Math.round(width * 0.44))
    readonly property real cardHeight: Math.round(cardWidth * 9 / 16)
    readonly property real cardSpacing: Math.round(32 * uiScale)
    readonly property real cardRadius: Math.round(32 * uiScale)

    visible: hostedInLayerShell ? isOpen : (opacity > 0.001)
    opacity: isOpen ? 1.0 : 0.0
    Behavior on opacity {
        NumberAnimation {
            duration: 150
            easing.type: Easing.OutQuad
        }
    }

    onTasksChanged: {
        if (isOpen)
            syncCardModel()
        else
            _tasksDirty = true
    }

    onHasExternalAppChanged: {
        if (cardModel.count > 0 && cardModel.get(0).isHomeCard === true) {
            const homeFg = !switcher.hasExternalApp
            if (cardModel.get(0).isForeground !== homeFg)
                cardModel.setProperty(0, "isForeground", homeFg)
        }
    }

    function _updateRowIfChanged(idx, entry) {
        const cur = cardModel.get(idx)
        const fields = [
            "pid", "appId", "normId", "name", "icon", "desktopFile",
            "windowTitle", "categories", "startedAt", "isForeground",
            "appState", "hasWindow", "source", "isHomeCard"
        ]
        for (let i = 0; i < fields.length; ++i) {
            const f = fields[i]
            if (cur[f] !== entry[f])
                cardModel.setProperty(idx, f, entry[f])
        }
    }

    function syncCardModel() {
        if (closingIndex >= 0)
            return
        _tasksDirty = false
        const src = tasks || []
        const now = Date.now()
        const nextDismissed = {}
        for (const k in _dismissedAppIds) {
            if (_dismissedAppIds[k] > now)
                nextDismissed[k] = _dismissedAppIds[k]
        }
        _dismissedAppIds = nextDismissed

        // 构建目标列表：固定保留「返回首页」卡片（始终可达，不可关闭）+ 运行中的应用
        const desired = [{
            pid: 0,
            appId: "__home__",
            normId: "__home__",
            name: "返回首页",
            icon: "",
            desktopFile: "",
            windowTitle: "",
            categories: "",
            startedAt: 0,
            isForeground: !switcher.hasExternalApp,
            appState: "home",
            hasWindow: true,
            source: "shell",
            isHomeCard: true
        }]
        for (let i = 0; i < src.length; ++i) {
            const t = src[i]
            if (!t) continue
            const normKey = String(t.normId || t.appId || "").toLowerCase()
            if (_dismissedAppIds[normKey] && _dismissedAppIds[normKey] > now)
                continue
            desired.push({
                pid: Number(t.pid || 0),
                appId: String(t.appId || ""),
                normId: normKey,
                name: String(t.name || t.appId || "应用"),
                icon: String(t.icon || ""),
                desktopFile: String(t.desktopFile || ""),
                windowTitle: String(t.windowTitle || ""),
                categories: String(t.categories || ""),
                startedAt: Number(t.startedAt || 0),
                isForeground: t.isForeground === true,
                appState: String(t.state || "background"),
                hasWindow: t.hasWindow !== false,
                source: String(t.source || ""),
                isHomeCard: false
            })
        }

        // 增量就地更新：绝不全量 clear() 重建 delegate 与图标纹理
        const minLen = Math.min(cardModel.count, desired.length)
        let structureChanged = (cardModel.count !== desired.length)
        for (let i = 0; i < minLen; ++i) {
            if (cardModel.get(i).normId !== desired[i].normId)
                structureChanged = true
            _updateRowIfChanged(i, desired[i])
        }
        if (desired.length > cardModel.count) {
            for (let i = cardModel.count; i < desired.length; ++i)
                cardModel.append(desired[i])
        } else if (cardModel.count > desired.length) {
            cardModel.remove(desired.length, cardModel.count - desired.length)
        }

        if (cardModel.count === 0) {
            currentIndex = 0
        } else if (currentIndex >= cardModel.count) {
            currentIndex = cardModel.count - 1
        } else if (currentIndex < 0) {
            currentIndex = 0
        }
        if (structureChanged && cardList && cardModel.count > 0) {
            cardList.currentIndex = currentIndex
            cardList.positionViewAtIndex(currentIndex, ListView.Center)
        }
    }

    function openOverlay() {
        closingIndex = -1
        closingAppId = ""
        _dismissedAppIds = ({})
        _closingAllEmpty = false
        currentTime = new Date()
        syncCardModel()
        currentIndex = 0
        isOpen = true
        if (cardList && cardModel.count > 0) {
            cardList.currentIndex = 0
            cardList.positionViewAtIndex(0, ListView.Center)
        }
        forceActiveFocus()
    }

    function closeOverlay() {
        if (!isOpen)
            return
        isOpen = false
        closingIndex = -1
        closingAppId = ""
        overlayClosed()
    }

    function selectPrevious() {
        if (closingIndex >= 0 || cardModel.count === 0)
            return
        currentIndex = (currentIndex > 0) ? (currentIndex - 1) : (cardModel.count - 1)
    }

    function selectNext() {
        if (closingIndex >= 0 || cardModel.count === 0)
            return
        currentIndex = (currentIndex < cardModel.count - 1) ? (currentIndex + 1) : 0
    }

    function activateCurrentCard() {
        if (closingIndex >= 0 || cardModel.count === 0)
            return
        var item = cardModel.get(currentIndex)
        if (!item) return
        if (item.isHomeCard === true) {
            isOpen = false
            closingIndex = -1
            closingAppId = ""
            returnHomeRequested()
            return
        }
        var appId = String(item.appId)
        isOpen = false
        activateTaskRequested(appId)
    }

    function closeCurrentCard() {
        if (closingIndex >= 0 || cardModel.count === 0)
            return
        var idx = currentIndex
        var item = cardModel.get(idx)
        if (!item || item.isHomeCard === true) return
        closingIndex = idx
        closingAppId = String(item.appId)
        closeCommitTimer.pid = Number(item.pid || 0)
        closeCommitTimer.appId = String(item.appId || "")
        closeCommitTimer.appName = String(item.name || item.appId || "应用")
        closeCommitTimer.targetIndex = idx
        closeCommitTimer.restart()
    }

    function handleStick(x, y) {
        if (!isOpen) return
        var now = Date.now()
        if (now - _lastStickMoveMs < 200)
            return
        if (x < -0.55) {
            _lastStickMoveMs = now
            selectPrevious()
        } else if (x > 0.55) {
            _lastStickMoveMs = now
            selectNext()
        }
    }

    function formatRunningDuration(startedAtSec) {
        var s = Number(startedAtSec || 0)
        if (s <= 0) return ""
        var elapsed = Math.max(0, Math.floor(currentTime.getTime() / 1000) - Math.floor(s))
        if (elapsed < 60) return "刚刚运行 · " + elapsed + "秒"
        var mins = Math.floor(elapsed / 60)
        if (mins < 60) return "运行 " + mins + " 分钟"
        var hrs = Math.floor(mins / 60)
        return "运行 " + hrs + " 小时 " + (mins % 60) + " 分"
    }

    function cardTint(appId, isDarkMode) {
        var paletteLight = [
            "#EFE8DC", "#E6EAE3", "#E9E6DF", "#F0E6DC",
            "#EAE5DF", "#E4EAE9", "#EEE9DC", "#ECE4DE"
        ]
        var paletteDark = [
            "#2B2620", "#222923", "#262420", "#2D241E",
            "#262220", "#212828", "#2B271F", "#2A2320"
        ]
        const str = String(appId || "aetheris")
        let h = 0
        for (let i = 0; i < str.length; ++i)
            h = (h * 31 + str.charCodeAt(i)) & 0x7fffffff
        const list = isDarkMode ? paletteDark : paletteLight
        return list[h % list.length]
    }

    function iconKindForApp(appId, categories) {
        var id = String(appId || "").toLowerCase()
        var cat = String(categories || "").toLowerCase()
        if (id.indexOf("browser") >= 0 || id.indexOf("chrom") >= 0 || id.indexOf("firefox") >= 0 || cat.indexOf("webbrowser") >= 0)
            return "globe"
        if (id.indexOf("music") >= 0 || id.indexOf("spotify") >= 0 || cat.indexOf("music") >= 0)
            return "music"
        if (id.indexOf("mpv") >= 0 || id.indexOf("vlc") >= 0 || id.indexOf("kodi") >= 0 || cat.indexOf("video") >= 0)
            return "film"
        if (id.indexOf("term") >= 0 || id.indexOf("foot") >= 0 || id.indexOf("kitty") >= 0)
            return "terminal"
        if (cat.indexOf("game") >= 0 || id.indexOf("steam") >= 0 || id.indexOf("retro") >= 0)
            return "gamepad"
        if (id.indexOf("file") >= 0 || id.indexOf("nautilus") >= 0 || id.indexOf("dolphin") >= 0)
            return "folder"
        return "apps"
    }

    Timer {
        id: clockTimer
        interval: 15000
        repeat: true
        running: switcher.isOpen
        onTriggered: switcher.currentTime = new Date()
    }

    Timer {
        id: closeCommitTimer
        interval: 220
        repeat: false
        property real pid: 0
        property string appId: ""
        property string appName: ""
        property int targetIndex: -1
        onTriggered: {
            const removeIdx = targetIndex
            const p = pid
            const aid = appId
            const aname = appName
            switcher.closingIndex = -1
            switcher.closingAppId = ""

            if (removeIdx >= 0 && removeIdx < switcher.cardModel.count) {
                const removedNorm = String(switcher.cardModel.get(removeIdx).normId || aid).toLowerCase()
                const nextMap = Object.assign({}, switcher._dismissedAppIds)
                nextMap[removedNorm] = Date.now() + 2500
                switcher._dismissedAppIds = nextMap
                switcher.cardModel.remove(removeIdx)
            }
            if (switcher.currentIndex >= switcher.cardModel.count) {
                switcher.currentIndex = Math.max(0, switcher.cardModel.count - 1)
            }

            switcher.closeTaskRequested(p, aid, aname)

            if (cardList) {
                cardList.currentIndex = switcher.currentIndex
            }
        }
    }

    // -------------------------------------------------------------------------
    // 键盘全量按键映射：
    //   - 左右 / Tab 严格只切换卡片
    //   - 上下方向键静默消费，不再调节音量也不穿透到底层
    //   - 硬件音量键 / 静音键转发至独立全局 VolumeOSD 并标记 accepted=true，
    //     不关闭多任务、不移动卡片焦点、不触发页面内控件
    // -------------------------------------------------------------------------
    Keys.onLeftPressed: function(event) { selectPrevious(); event.accepted = true }
    Keys.onRightPressed: function(event) { selectNext(); event.accepted = true }
    Keys.onUpPressed: function(event) { event.accepted = true }
    Keys.onDownPressed: function(event) { event.accepted = true }
    Keys.onReturnPressed: function(event) { activateCurrentCard(); event.accepted = true }
    Keys.onEnterPressed: function(event) { activateCurrentCard(); event.accepted = true }
    Keys.onSelectPressed: function(event) { activateCurrentCard(); event.accepted = true }
    Keys.onSpacePressed: function(event) { activateCurrentCard(); event.accepted = true }
    Keys.onEscapePressed: function(event) { closeOverlay(); event.accepted = true }
    Keys.onBackPressed: function(event) { closeOverlay(); event.accepted = true }
    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_X || event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) {
            closeCurrentCard()
            event.accepted = true
        } else if (event.key === Qt.Key_M || event.key === Qt.Key_VolumeMute) {
            globalMuteRequested()
            event.accepted = true
        } else if (event.key === Qt.Key_VolumeUp || event.key === Qt.Key_Plus || event.key === Qt.Key_Equal) {
            globalVolumeRequested(5)
            event.accepted = true
        } else if (event.key === Qt.Key_VolumeDown || event.key === Qt.Key_Minus) {
            globalVolumeRequested(-5)
            event.accepted = true
        } else if (event.key === Qt.Key_F2 || (event.key === Qt.Key_Tab && ((event.modifiers & Qt.AltModifier) || (event.modifiers & Qt.MetaModifier)))) {
            closeOverlay()
            event.accepted = true
        } else if (event.key === Qt.Key_Tab) {
            if (event.modifiers & Qt.ShiftModifier) selectPrevious()
            else selectNext()
            event.accepted = true
        }
    }

    // -------------------------------------------------------------------------
    // 1. 背景：直接复用全局统一 PaperBackground（米白暖色系 + 轻微垂直纹理）
    // -------------------------------------------------------------------------
    PaperBackground {
        anchors.fill: parent
        theme: switcher.theme

        MouseArea {
            anchors.fill: parent
            onClicked: switcher.closeOverlay()
            onWheel: function(wheel) {
                if (wheel.angleDelta.y > 0 || wheel.angleDelta.x > 0) switcher.selectPrevious()
                else if (wheel.angleDelta.y < 0 || wheel.angleDelta.x < 0) switcher.selectNext()
            }
        }
    }

    // -------------------------------------------------------------------------
    // 2. 顶栏：严格对齐全局 TopBar 布局（紧凑单行，无独立白色胶囊边框）
    // -------------------------------------------------------------------------
    Item {
        id: headerBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Math.round(70 * switcher.uiScale)
        z: 20

        // 左上角：标题 + 副标题 + 运行计数（纯文字单行节奏，对齐 TopBar）
        Row {
            anchors.left: parent.left
            anchors.leftMargin: switcher.theme.safeMarginH
            anchors.verticalCenter: parent.verticalCenter
            spacing: Math.round(12 * switcher.uiScale)

            Text {
                text: "多任务"
                font.family: switcher.theme.fontFamilyDisplay
                font.pixelSize: Math.round(22 * switcher.uiScale)
                font.weight: Font.DemiBold
                color: switcher.inkPrimary
                anchors.verticalCenter: parent.verticalCenter
            }

            Text {
                readonly property int appCount: Math.max(0, switcher.cardModel.count - 1)
                visible: appCount > 0
                text: appCount + " 个应用"
                font.family: switcher.theme.fontFamily
                font.pixelSize: Math.round(13 * switcher.uiScale)
                color: switcher.inkMuted
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        // 右上角：紧凑单行状态图标（无胶囊边框）+ 时间 + 日期（严格对齐 TopBar）
        Row {
            anchors.right: parent.right
            anchors.rightMargin: switcher.theme.safeMarginH
            anchors.verticalCenter: parent.verticalCenter
            spacing: Math.round(14 * switcher.uiScale)

            LineGlyph {
                width: Math.round(16 * switcher.uiScale)
                height: Math.round(16 * switcher.uiScale)
                kind: "wifi"
                stroke: switcher.inkSecondary
                anchors.verticalCenter: parent.verticalCenter
            }

            LineGlyph {
                width: Math.round(16 * switcher.uiScale)
                height: Math.round(16 * switcher.uiScale)
                kind: switcher.activeDeviceType === "gamepad"
                      ? "gamepad"
                      : (switcher.activeDeviceType === "remote" ? "tv" : "keyboard")
                stroke: switcher.inkSecondary
                anchors.verticalCenter: parent.verticalCenter
            }

            Rectangle {
                width: 1
                height: Math.round(14 * switcher.uiScale)
                color: switcher.hairline
                anchors.verticalCenter: parent.verticalCenter
            }

            Text {
                text: Qt.formatTime(switcher.currentTime, switcher.use24Hour ? "hh:mm" : "hh:mm AP")
                font.family: switcher.theme.fontFamily
                font.pixelSize: Math.round(20 * switcher.uiScale)
                font.weight: Font.DemiBold
                color: switcher.inkPrimary
                anchors.verticalCenter: parent.verticalCenter
            }

            Text {
                text: Qt.formatDate(switcher.currentTime, "M月d日")
                font.family: switcher.theme.fontFamily
                font.pixelSize: Math.round(12 * switcher.uiScale)
                color: switcher.inkSecondary
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    // -------------------------------------------------------------------------
    // 3. 中央卡片流：Apple TV 式横向 16:9 大圆角卡片流
    // -------------------------------------------------------------------------
    Item {
        id: stageArea
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: headerBar.bottom
        anchors.bottom: quickStatusBar.top
        z: 10

        ListView {
            id: cardList
            visible: switcher.cardModel.count > 0
            anchors.fill: parent
            orientation: ListView.Horizontal
            model: switcher.cardModel
            spacing: switcher.cardSpacing
            cacheBuffer: Math.max(0, Math.round(switcher.cardWidth * 2.5))
            reuseItems: true
            clip: false
            focus: false
            interactive: true
            boundsBehavior: Flickable.DragAndOvershootBounds

            preferredHighlightBegin: (width - switcher.cardWidth) / 2
            preferredHighlightEnd: (width + switcher.cardWidth) / 2
            highlightRangeMode: ListView.StrictlyEnforceRange
            highlightMoveDuration: 150
            highlightMoveVelocity: -1

            onCurrentIndexChanged: {
                if ((moving || dragging) && switcher.currentIndex !== currentIndex && currentIndex >= 0 && currentIndex < count)
                    switcher.currentIndex = currentIndex
            }

            Connections {
                target: switcher
                function onCurrentIndexChanged() {
                    if (cardList.currentIndex !== switcher.currentIndex && switcher.currentIndex >= 0 && switcher.currentIndex < cardList.count)
                        cardList.currentIndex = switcher.currentIndex
                }
            }

            delegate: Item {
                id: cardSlot
                required property int index
                required property real pid
                required property string appId
                required property string normId
                required property string name
                required property string icon
                required property string windowTitle
                required property string categories
                required property real startedAt
                required property bool isForeground
                required property string appState
                required property bool hasWindow
                required property bool isHomeCard

                readonly property bool isCurrent: index === switcher.currentIndex
                readonly property bool isClosing: index === switcher.closingIndex
                readonly property color tintColor: isHomeCard ? switcher.cardTintBase : switcher.cardTint(appId, switcher.isDark)

                width: switcher.cardWidth
                height: cardList.height
                z: isClosing ? 50 : (isCurrent ? 30 : 10)

                // 卡片本体包装器（仅动画 GPU 友好的 scale / opacity / Translate.y）
                Item {
                    id: cardWrapper
                    anchors.centerIn: parent
                    width: switcher.cardWidth
                    height: switcher.cardHeight

                    scale: cardSlot.isClosing ? 0.86 : (cardSlot.isCurrent ? 1.05 : 0.90)
                    opacity: cardSlot.isClosing ? 0.0 : (cardSlot.isCurrent ? 1.0 : 0.78)
                    transform: Translate {
                        y: cardSlot.isClosing
                           ? -Math.round(switcher.cardHeight * 0.90)
                           : (cardSlot.isCurrent ? -Math.round(4 * switcher.uiScale) : Math.round(6 * switcher.uiScale))
                        Behavior on y {
                            NumberAnimation {
                                duration: cardSlot.isClosing ? 210 : 150
                                easing.type: Easing.OutQuad
                            }
                        }
                    }

                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutQuad } }
                    Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutQuad } }

                    // 轻柔焦点光环 + 深炭棕描边层（仅动画 opacity，避免修改 border.width / border.color 重建圆角几何网格）
                    Item {
                        anchors.fill: parent
                        z: 2
                        opacity: cardSlot.isCurrent ? 1.0 : 0.0
                        Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutQuad } }

                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: -Math.round(5 * switcher.uiScale)
                            radius: switcher.cardRadius + Math.round(5 * switcher.uiScale)
                            color: "transparent"
                            border.width: Math.round(3 * switcher.uiScale)
                            border.color: switcher.focusGlow
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: switcher.cardRadius
                            color: "transparent"
                            border.width: Math.max(2, Math.round(2 * switcher.uiScale))
                            border.color: switcher.focusStroke
                        }
                    }

                    // 主卡片表面（静态边框 + 无 clip: true，杜绝切卡期间逐帧裁剪与网格重建）
                    Rectangle {
                        id: cardSurfaceRect
                        anchors.fill: parent
                        radius: switcher.cardRadius
                        color: Qt.rgba(switcher.cardSurface.r, switcher.cardSurface.g,
                                       switcher.cardSurface.b, switcher.isDark ? 0.94 : 0.92)
                        border.width: 1
                        border.color: switcher.hairline

                        // 上半部 16:9 缩略预览区
                        Rectangle {
                            id: previewArea
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.bottom: footerStrip.top
                            anchors.margins: Math.round(10 * switcher.uiScale)
                            anchors.bottomMargin: 0
                            radius: Math.round(24 * switcher.uiScale)
                            color: cardSlot.tintColor
                            border.width: 1
                            border.color: Qt.rgba(switcher.hairline.r, switcher.hairline.g,
                                                  switcher.hairline.b, 0.65)

                            // 极简全屏视觉装饰条
                            Row {
                                anchors.top: parent.top
                                anchors.left: parent.left
                                anchors.margins: Math.round(18 * switcher.uiScale)
                                spacing: Math.round(8 * switcher.uiScale)
                                opacity: 0.30

                                Rectangle {
                                    width: Math.round(40 * switcher.uiScale)
                                    height: Math.round(5 * switcher.uiScale)
                                    radius: height / 2
                                    color: switcher.inkPrimary
                                }
                                Rectangle {
                                    width: Math.round(16 * switcher.uiScale)
                                    height: Math.round(5 * switcher.uiScale)
                                    radius: height / 2
                                    color: switcher.inkSecondary
                                }
                            }

                            // 状态徽章（右上角）
                            Rectangle {
                                visible: !cardSlot.isHomeCard
                                anchors.top: parent.top
                                anchors.right: parent.right
                                anchors.margins: Math.round(16 * switcher.uiScale)
                                height: Math.round(26 * switcher.uiScale)
                                width: stateBadgeText.implicitWidth + Math.round(18 * switcher.uiScale)
                                radius: height / 2
                                color: cardSlot.isForeground
                                       ? switcher.focusStroke
                                       : Qt.rgba(switcher.cardSurface.r, switcher.cardSurface.g,
                                                 switcher.cardSurface.b, 0.86)
                                border.width: cardSlot.isForeground ? 0 : 1
                                border.color: switcher.hairline

                                Text {
                                    id: stateBadgeText
                                    anchors.centerIn: parent
                                    text: cardSlot.appState === "stopping"
                                          ? "关闭中"
                                          : (cardSlot.isForeground ? "当前" : "后台")
                                    font.family: switcher.theme.fontFamily
                                    font.pixelSize: Math.round(12 * switcher.uiScale)
                                    font.weight: Font.Medium
                                    color: cardSlot.isForeground
                                           ? switcher.theme.focusInkText
                                           : switcher.inkSecondary
                                }
                            }

                            // 中央高清应用图标底座
                            Rectangle {
                                anchors.centerIn: parent
                                width: Math.round(98 * switcher.uiScale)
                                height: Math.round(98 * switcher.uiScale)
                                radius: Math.round(26 * switcher.uiScale)
                                color: Qt.rgba(switcher.cardSurface.r, switcher.cardSurface.g,
                                               switcher.cardSurface.b, switcher.isDark ? 0.25 : 0.82)
                                border.width: 1
                                border.color: switcher.hairline

                                Image {
                                    id: cardIconImg
                                    readonly property bool isGenericWhiteFallback:
                                        cardSlot.icon && cardSlot.icon.indexOf("assets/icons/apps.svg") >= 0
                                    readonly property int decodedSize: Math.min(128, Math.max(32, Math.round(58 * switcher.uiScale * (Screen.devicePixelRatio || 1))))
                                    anchors.centerIn: parent
                                    width: Math.round(58 * switcher.uiScale)
                                    height: Math.round(58 * switcher.uiScale)
                                    source: (cardSlot.icon && cardSlot.icon.length > 0 && !isGenericWhiteFallback)
                                            ? cardSlot.icon : ""
                                    sourceSize.width: decodedSize
                                    sourceSize.height: decodedSize
                                    asynchronous: true
                                    cache: true
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                    visible: !isGenericWhiteFallback && cardSlot.icon && cardSlot.icon.length > 0 && status === Image.Ready
                                }

                                LineGlyph {
                                    anchors.centerIn: parent
                                    width: Math.round(44 * switcher.uiScale)
                                    height: Math.round(44 * switcher.uiScale)
                                    kind: cardSlot.isHomeCard ? "home" : switcher.iconKindForApp(cardSlot.appId, cardSlot.categories)
                                    stroke: switcher.accent
                                    visible: cardIconImg.isGenericWhiteFallback
                                             || !cardSlot.icon
                                             || cardSlot.icon.length === 0
                                             || cardIconImg.status !== Image.Ready
                                }
                            }
                        }

                        // 下半部信息栏
                        Item {
                            id: footerStrip
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: Math.round(74 * switcher.uiScale)

                            Row {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: Math.round(22 * switcher.uiScale)
                                anchors.rightMargin: Math.round(22 * switcher.uiScale)
                                spacing: Math.round(12 * switcher.uiScale)

                                Column {
                                    width: parent.width - metaCol.width - Math.round(12 * switcher.uiScale)
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        width: parent.width
                                        text: cardSlot.name
                                        elide: Text.ElideRight
                                        font.family: switcher.theme.fontFamilyDisplay
                                        font.pixelSize: Math.round(19 * switcher.uiScale)
                                        font.weight: Font.DemiBold
                                        color: switcher.inkPrimary
                                    }

                                    Text {
                                        width: parent.width
                                        visible: text.length > 0
                                        text: cardSlot.windowTitle.length > 0 && cardSlot.windowTitle !== cardSlot.name
                                              ? cardSlot.windowTitle
                                              : ""
                                        elide: Text.ElideRight
                                        font.family: switcher.theme.fontFamily
                                        font.pixelSize: Math.round(12 * switcher.uiScale)
                                        color: switcher.inkMuted
                                    }
                                }

                                Column {
                                    id: metaCol
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        anchors.right: parent.right
                                        visible: text.length > 0
                                        text: switcher.formatRunningDuration(cardSlot.startedAt)
                                        font.family: switcher.theme.fontFamily
                                        font.pixelSize: Math.round(12 * switcher.uiScale)
                                        color: switcher.inkSecondary
                                    }
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: {
                                // Ignore synthetic hover/enter events emitted when the overlay maps
                                // over a stationary hidden cursor so focus stays on card 0 ("返回首页").
                                if (switcher.cursorVisible && switcher.closingIndex < 0)
                                    switcher.currentIndex = cardSlot.index
                            }
                            onPositionChanged: {
                                if (switcher.cursorVisible && switcher.closingIndex < 0
                                        && switcher.currentIndex !== cardSlot.index)
                                    switcher.currentIndex = cardSlot.index
                            }
                            onClicked: {
                                if (switcher.currentIndex === cardSlot.index)
                                    switcher.activateCurrentCard()
                                else
                                    switcher.currentIndex = cardSlot.index
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 3.5 快捷与状态区：网络/蓝牙摘要、当前应用输入模式切换（原生直通 / 按 app_id 映射 / 摇杆光标）、
    //     以及壳层内唯一的系统级电源入口（休眠 / 重启 / 关机）。
    //     音量调节已完全解耦为全局独立悬浮 VolumeOSD，此处不再放置任何音量控件。
    // -------------------------------------------------------------------------
    Item {
        id: quickStatusBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: globalHintBar.top
        height: Math.round(92 * switcher.uiScale)
        z: 20

        Row {
            anchors.centerIn: parent
            spacing: Math.round(16 * switcher.uiScale)

            // (A) 只读网络 / 蓝牙状态摘要
            Rectangle {
                height: Math.round(52 * switcher.uiScale)
                width: statusRow.implicitWidth + Math.round(28 * switcher.uiScale)
                radius: Math.round(16 * switcher.uiScale)
                color: Qt.rgba(switcher.cardSurface.r, switcher.cardSurface.g, switcher.cardSurface.b, switcher.isDark ? 0.84 : 0.90)
                border.width: 1
                border.color: switcher.hairline

                Row {
                    id: statusRow
                    anchors.centerIn: parent
                    spacing: Math.round(14 * switcher.uiScale)

                    Row {
                        spacing: Math.round(6 * switcher.uiScale)
                        NetworkIcon {
                            width: Math.round(16 * switcher.uiScale)
                            height: width
                            mode: switcher.networkPrimaryType
                            connectionState: switcher.networkPrimaryType === "none"
                                   ? (switcher.networkHasWireless ? "disconnected" : "unplugged")
                                   : switcher.networkPrimaryState
                            signalStrength: switcher.networkSignalStrength
                            hasWireless: switcher.networkHasWireless
                            stroke: switcher.networkConnected ? switcher.inkPrimary : switcher.inkMuted
                            badgeCutout: switcher.cardSurface
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                            text: switcher.networkLabel
                            font.family: switcher.theme.fontFamily
                            font.pixelSize: Math.round(12.5 * switcher.uiScale)
                            color: switcher.inkSecondary
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    Rectangle {
                        width: 1
                        height: Math.round(14 * switcher.uiScale)
                        color: switcher.hairline
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: switcher.bluetoothAvailable
                              ? ("蓝牙 · " + switcher.bluetoothDeviceCount)
                              : "蓝牙未就绪"
                        font.family: switcher.theme.fontFamily
                        font.pixelSize: Math.round(12.5 * switcher.uiScale)
                        color: switcher.inkSecondary
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }

            // (C) 当前应用输入模式切换（仅外部应用运行中显示）
            Rectangle {
                visible: switcher.hasExternalApp
                height: Math.round(52 * switcher.uiScale)
                width: modeRow.implicitWidth + Math.round(28 * switcher.uiScale)
                radius: Math.round(16 * switcher.uiScale)
                color: Qt.rgba(switcher.cardSurface.r, switcher.cardSurface.g, switcher.cardSurface.b, switcher.isDark ? 0.84 : 0.90)
                border.width: 1
                border.color: switcher.hairline

                Row {
                    id: modeRow
                    anchors.centerIn: parent
                    spacing: Math.round(8 * switcher.uiScale)

                    LineGlyph {
                        width: Math.round(16 * switcher.uiScale)
                        height: width
                        kind: "gamepad"
                        stroke: switcher.accent
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: {
                            if (switcher.externalInputMode === "passthrough") return "原生直通"
                            if (switcher.externalInputMode === "app_mapped") return "应用映射"
                            return "摇杆光标"
                        }
                        font.family: switcher.theme.fontFamily
                        font.pixelSize: Math.round(12.5 * switcher.uiScale)
                        font.weight: Font.Medium
                        color: switcher.inkPrimary
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: switcher.inputModeCycleRequested()
                }
            }

            // (D) 壳层内唯一的系统级电源入口（休眠 / 重启 / 关机）
            Rectangle {
                height: Math.round(52 * switcher.uiScale)
                width: powerRow.implicitWidth + Math.round(20 * switcher.uiScale)
                radius: Math.round(16 * switcher.uiScale)
                color: Qt.rgba(switcher.cardSurface.r, switcher.cardSurface.g, switcher.cardSurface.b, switcher.isDark ? 0.84 : 0.90)
                border.width: 1
                border.color: switcher.hairline

                Row {
                    id: powerRow
                    anchors.centerIn: parent
                    spacing: Math.round(8 * switcher.uiScale)

                    ActionPillButton {
                        theme: switcher.theme
                        label: "休眠"
                        glyph: "moon"
                        enabled: switcher.suspendAvailable
                        minWidth: Math.round(74 * switcher.uiScale)
                        padH: Math.round(12 * switcher.uiScale)
                        onActivated: switcher.powerActionRequested("suspend")
                    }
                    ActionPillButton {
                        theme: switcher.theme
                        label: "重启"
                        glyph: "restart"
                        enabled: switcher.restartAvailable
                        minWidth: Math.round(74 * switcher.uiScale)
                        padH: Math.round(12 * switcher.uiScale)
                        onActivated: switcher.powerActionRequested("restart")
                    }
                    ActionPillButton {
                        theme: switcher.theme
                        label: "关机"
                        glyph: "power"
                        enabled: switcher.powerOffAvailable
                        minWidth: Math.round(74 * switcher.uiScale)
                        padH: Math.round(12 * switcher.uiScale)
                        onActivated: switcher.powerActionRequested("poweroff")
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 4. 底部操作提示条：强制复用全局唯一 ActionHintBar（零手写底栏/圆标）
    // -------------------------------------------------------------------------
    ActionHintBar {
        id: globalHintBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        z: 30
        theme: switcher.theme
        deviceType: switcher.activeDeviceType
        fallbackDeviceType: "keyboard_mouse"
        swapAb: switcher.swapAb
        effectiveBindings: switcher.effectiveBindings
        hints: switcher.actionBarActions
        alwaysVisible: true
        autoHidden: false
    }
}
