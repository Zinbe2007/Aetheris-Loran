import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 统一焦点管理器 (FocusManager)
// =============================================================================
// 职责：
// 1. 维护唯一“当前焦点归属”：activeView + 页面焦点上下文 + 全局弹窗；
// 2. 保存页面切换历史、外部应用启动前快照、全局弹窗打开前快照；
// 3. 恢复时按“精确上下文 → 页面默认焦点 → Home 兜底”顺序执行；
// 4. 监听 Window.activeFocusItem，阻止隐藏页面 / 已销毁控件抢焦点，并自愈；
// 5. 页面只暴露 captureFocusContext / restoreFocusContext / focusDefaultFocus，
//    不在页面内部维护跨页焦点状态。
// =============================================================================

QtObject {
    id: focusManager

    // 由 Main.qml 注入
    property var window: null
    property var overlayItem: null      // PowerDialog (具备 isOpen 属性)
    property var overlayWindow: null    // 可选：托管 overlayItem 的独立 layer-shell 窗口
    property var secondaryOverlayItem: null   // TaskSwitcherOverlay (具备 isOpen 属性)
    property var secondaryOverlayWindow: null // 可选：托管 secondaryOverlayItem 的独立 layer-shell 窗口
    property var inputPanel: null       // AetherisInputPanel (具备 active 属性)
    property var identityGate: null     // 可选插件扩展槽（默认 null）

    // 视图名 -> 页面根对象。使用副本赋值保证注册顺序无关。
    property var pages: ({})
    property string activeView: "home"

    // 焦点历史
    property var viewStack: []          // [{ view, ctx, resumeMedia }]
    property var contexts: ({})         // view -> 最后一次有效焦点快照

    // 页面内嵌面板层（WebDAV / 驱动 / 软件源 / 通知）：
    // 它们高于页面、低于全局弹窗；窗口重新激活时焦点必须回到最上层。
    property var layers: []

    // 弹窗快照
    property var overlayContext: null
    property string overlayView: ""

    // 外部应用快照
    property var externalContext: null
    property bool externalPending: false
    property bool suspended: false

    // 内部状态
    property bool restoring: false
    property bool repairScheduled: false
    property var pendingRestore: null
    property double suppressRepairUntil: 0
    property bool traceEnabled: (typeof FocusTraceEnabled !== "undefined" && FocusTraceEnabled)

    signal focusRestored(string view)
    signal focusRepaired(string view)
    signal externalAppSuspended(string view)
    signal externalAppResumed(string view)

    // -------------------------------------------------------------------------
    // 注册与基础查询
    // -------------------------------------------------------------------------
    function registerPage(viewName, page) {
        if (!viewName || !page) return false
        var next = Object.assign({}, pages)
        next[viewName] = page
        pages = next
        log("registerPage(" + viewName + ")")
        return true
    }

    function pageFor(viewName) {
        return (viewName && pages[viewName]) ? pages[viewName] : null
    }

    function unregisterPage(viewName, keepContext) {
        if (!viewName || !pages[viewName]) return false
        var next = Object.assign({}, pages)
        delete next[viewName]
        pages = next
        if (keepContext !== true) {
            var ctxs = Object.assign({}, contexts)
            delete ctxs[viewName]
            contexts = ctxs
        }
        log("unregisterPage(" + viewName + ", keepContext=" + (keepContext === true) + ")")
        return true
    }

    function isOverlayOpen() {
        return !!(overlayItem && overlayItem.isOpen === true)
                || !!(secondaryOverlayItem && secondaryOverlayItem.isOpen === true)
    }

    function activeOverlayItem() {
        if (overlayItem && overlayItem.isOpen === true) return overlayItem
        if (secondaryOverlayItem && secondaryOverlayItem.isOpen === true) return secondaryOverlayItem
        return null
    }

    function activeOverlayWindow() {
        if (overlayItem && overlayItem.isOpen === true) return overlayWindow
        if (secondaryOverlayItem && secondaryOverlayItem.isOpen === true) return secondaryOverlayWindow
        return null
    }

    function isInputPanelOpen() {
        return !!(inputPanel && inputPanel.active === true)
    }

    function isIdentityGateOpen() {
        return !!(identityGate && identityGate.gateActive === true)
    }

    function currentPage() {
        return pageFor(activeView)
    }

    function topLayer() {
        return (layers && layers.length > 0) ? layers[layers.length - 1] : null
    }

    function isLayerOpen() {
        var layer = topLayer()
        if (!layer) return false
        // 面板统一以 active 表示打开；兼容仅用 visible 的组件。
        if (layer.active !== undefined) return layer.active === true
        return layer.visible === true
    }

    function pushLayer(item) {
        if (!item) return false
        var next = layers.slice()
        var idx = next.indexOf(item)
        if (idx >= 0) next.splice(idx, 1)
        next.push(item)
        layers = next
        log("pushLayer(" + focusName(item) + ") depth=" + layers.length)
        return true
    }

    function popLayer(item) {
        if (!item) return false
        var next = layers.slice()
        var idx = next.indexOf(item)
        if (idx < 0) return false
        next.splice(idx, 1)
        layers = next
        log("popLayer(" + focusName(item) + ") depth=" + layers.length)
        return true
    }

    // 当前允许持有焦点的根对象（输入面板优先，其次弹窗，再次页面内嵌面板，最后页面）
    function focusOwnerItem() {
        if (isIdentityGateOpen()) return identityGate
        if (isInputPanelOpen()) return inputPanel
        if (isOverlayOpen()) return activeOverlayItem()
        if (isLayerOpen()) return topLayer()
        return currentPage()
    }

    // 页面在异步回调/数据刷新里请求焦点前必须先问这里：全局弹窗、
    // 输入面板或页面内嵌面板打开时，页面不得把焦点抢回去。
    function canPageTakeFocus() {
        // 不要求 window.active：Qt 允许窗口非激活时设置 activeFocus，
        // 这里只负责阻止页面越过更高层的弹窗/面板抢焦点。
        return !!window && !isIdentityGateOpen()
                && !isInputPanelOpen() && !isOverlayOpen() && !isLayerOpen()
    }

    function requestPageFocus(item) {
        if (!item) return false
        if (!canPageTakeFocus()) return false
        item.forceActiveFocus()
        return true
    }

    // activeFocusItem 是否属于指定根对象
    function ownsFocus(root) {
        if (!window || !root) return false
        var targetWin = window
        if (root === overlayItem && overlayWindow) targetWin = overlayWindow
        else if (root === secondaryOverlayItem && secondaryOverlayWindow) targetWin = secondaryOverlayWindow
        var item = targetWin.activeFocusItem
        while (item) {
            if (item === root) return true
            item = item.parent
        }
        return false
    }

    function focusName(item) {
        if (!item) return "null"
        if (item.objectName && item.objectName !== "") return item.objectName
        var text = String(item)
        var idx = text.indexOf("(")
        return idx > 0 ? text.substring(0, idx) : text
    }

    // -------------------------------------------------------------------------
    // 上下文捕获
    // -------------------------------------------------------------------------
    function captureContext(viewName) {
        var view = viewName || activeView
        var page = pageFor(view)
        var sub = null
        if (page) {
            try {
                if (typeof page.captureFocusContext === "function")
                    sub = page.captureFocusContext()
            } catch (e) {
                console.warn("[Aetheris FocusManager] captureFocusContext 失败 (" + view + "): " + e)
            }
        }
        return { view: view, sub: sub, stamp: Date.now() }
    }

    function rememberContext(viewName) {
        var view = viewName || activeView
        var ctx = captureContext(view)
        var next = Object.assign({}, contexts)
        next[view] = ctx
        contexts = next
        return ctx
    }

    // Main.qml 在 currentView 变化时调用
    function noteViewChange(newView) {
        if (!newView || newView === activeView) return
        if (!restoring && !suspended && activeView && pageFor(activeView))
            rememberContext(activeView)
        activeView = newView
        // 页面切换期间不因 activeFocusItem 中间态触发自愈
        suppressRepairUntil = Date.now() + 220
        settleTimer.restart()
        log("viewChanged -> " + newView)
    }

    // -------------------------------------------------------------------------
    // 页面级焦点历史
    // -------------------------------------------------------------------------
    function pushCurrentView(extra) {
        if (!activeView) return null
        var entry = {
            view: activeView,
            ctx: captureContext(activeView)
        }
        if (extra) entry = Object.assign(entry, extra)

        var stack = viewStack.slice()
        if (stack.length > 0 && stack[stack.length - 1].view === entry.view)
            stack[stack.length - 1] = entry
        else
            stack.push(entry)
        if (stack.length > 20) stack = stack.slice(stack.length - 20)
        viewStack = stack

        // 同时更新每页最后一次焦点，供 Home 返回、守卫自愈使用
        var nextCtx = Object.assign({}, contexts)
        nextCtx[entry.view] = entry.ctx
        contexts = nextCtx
        log("pushView(" + entry.view + ") stack=" + viewStack.length)
        return entry
    }

    function previousEntry() {
        return viewStack.length > 0 ? viewStack[viewStack.length - 1] : null
    }

    function consumePrevious() {
        if (viewStack.length === 0) return null
        var stack = viewStack.slice()
        var entry = stack.pop()
        viewStack = stack
        log("popView(" + entry.view + ") stack=" + viewStack.length)
        return entry
    }

    function clearHistory() {
        viewStack = []
    }

    // -------------------------------------------------------------------------
    // 恢复
    // -------------------------------------------------------------------------
    function focusDefault(viewName) {
        var view = viewName || activeView
        var page = pageFor(view)
        if (!page) return false
        try {
            if (typeof page.focusDefaultFocus === "function")
                page.focusDefaultFocus()
            else if (typeof page.focusFirstItem === "function")
                page.focusFirstItem()
            else if (typeof page.focusDock === "function")
                page.focusDock()
            else
                page.forceActiveFocus()
        } catch (e) {
            console.warn("[Aetheris FocusManager] focusDefaultFocus 失败 (" + view + "): " + e)
            return false
        }
        return ownsFocus(page)
    }

    // 最终兜底：回到 Home 并聚焦 Dock
    function fallbackHome() {
        if (!window) return false
        var prev = restoring
        restoring = true
        window.currentView = "home"
        restoring = prev
        var ok = focusDefault("home")
        log("fallbackHome ok=" + ok)
        return ok
    }

    function applyContext(view, ctx) {
        var page = pageFor(view)
        if (!page) return false
        try {
            if (ctx && typeof page.restoreFocusContext === "function")
                page.restoreFocusContext(ctx)
            else
                focusDefault(view)
        } catch (e) {
            console.warn("[Aetheris FocusManager] restoreFocusContext 失败 (" + view + "): " + e)
        }
        if (ownsFocus(page)) return true
        // 上下文已失效 / 控件被销毁 / 索引越界：使用页面默认焦点
        return focusDefault(view)
    }

    // 恢复指定上下文。ctx = { view, sub, ... }
    // options.forceDefault: 忽略 sub，直接页面默认焦点
    function restoreContext(ctx, options) {
        if (!ctx || !ctx.view) return false
        options = options || {}

        var view = ctx.view
        var previousRestoring = restoring
        var switched = false
        if (!pageFor(view) && window && view !== activeView) {
            // 按需 Loader 页面尚未挂载：先切到目标视图触发同步实例化与注册
            restoring = true
            window.currentView = view
            switched = true
            restoring = previousRestoring
        }
        if (!pageFor(view)) {
            // 目标页面确实不存在（动态扩展被卸载 / 页面销毁）：回退当前页默认焦点
            view = activeView
            if (!pageFor(view)) return false
            var fallbackOk = focusDefault(view)
            if (fallbackOk) focusRestored(view)
            log("restore targetPageMissing -> fallback " + view + " ok=" + fallbackOk)
            return fallbackOk
        }

        restoring = true
        if (window && view !== activeView) {
            window.currentView = view
            switched = true
        }

        var ok = false
        if (options.forceDefault) {
            ok = focusDefault(view)
        } else {
            ok = applyContext(view, ctx.sub)
        }

        restoring = previousRestoring

        if (ok) {
            rememberContext(view)
            focusRestored(view)
            log("restore(" + view + ") sub=" + JSON.stringify(ctx.sub))
        } else if (switched) {
            // 页面刚切回时可能仍在淡入，activeFocus 尚未生效；下一帧重试一次
            pendingRestore = ctx
            Qt.callLater(retryPendingRestore)
        }
        return ok || switched
    }

    function retryPendingRestore() {
        if (!pendingRestore) return
        var ctx = pendingRestore
        pendingRestore = null
        if (!window || !window.active) return
        if (isIdentityGateOpen()) return
        if (isOverlayOpen()) return
        if (isInputPanelOpen()) return
        if (applyContext(ctx.view, ctx.sub)) {
            rememberContext(ctx.view)
            focusRestored(ctx.view)
            log("restoreRetry(" + ctx.view + ") ok")
        } else {
            log("restoreRetry(" + ctx.view + ") failed")
        }
    }

    // -------------------------------------------------------------------------
    // 全局弹窗
    // -------------------------------------------------------------------------
    function pushOverlay() {
        overlayView = activeView
        overlayContext = captureContext(activeView)
        log("pushOverlay(" + overlayView + ")")
    }

    function popOverlay() {
        var ctx = overlayContext
        overlayContext = null
        overlayView = ""
        if (!ctx) return false
        var ok = restoreContext(ctx)
        if (!ok) ok = focusDefault(activeView)
        if (!ok) ok = fallbackHome()
        log("popOverlay restore=" + ok)
        return ok
    }

    // -------------------------------------------------------------------------
    // 外部应用
    // -------------------------------------------------------------------------
    function captureForExternalApp() {
        if (suspended) return externalContext
        externalContext = captureContext(activeView)
        var next = Object.assign({}, contexts)
        next[activeView] = externalContext
        contexts = next
        suspended = true
        externalPending = false
        pendingRestore = null
        externalAppSuspended(activeView)
        log("suspendForExternalApp(" + activeView + ") sub=" + JSON.stringify(externalContext.sub))
        return externalContext
    }

    function markExternalPending() {
        if (suspended) externalPending = true
    }

    function resumeFromExternalApp() {
        suspended = false
        externalPending = true
        externalAppResumed(activeView)
        log("resumeFromExternalApp(" + activeView + ")")
        if (window && window.active)
            Qt.callLater(function() { restoreExternalNow(false) })
    }

    // force=true 用于兼容既有测试的同步调用；正常路径要求窗口已激活
    function restoreExternalNow(force) {
        if (!externalPending) return false
        if (!force && (!window || !window.active)) return false
        externalPending = false
        var ctx = externalContext
        externalContext = null
        if (!ctx) return focusDefault(activeView)
        var ok = restoreContext(ctx)
        if (!ok) ok = focusDefault(activeView)
        if (!ok) ok = fallbackHome()
        log("restoreExternal(" + (ctx ? ctx.view : "null") + ") ok=" + ok)
        return ok
    }

    // -------------------------------------------------------------------------
    // 守卫与自愈
    // -------------------------------------------------------------------------
    function ensureFocus() {
        if (!window) return false
        if (suspended || externalPending) return false
        var owner = focusOwnerItem()
        if (!owner) return false
        if (ownsFocus(owner)) return true
        return repairFocus()
    }

    function repairFocus() {
        if (repairScheduled) return false
        repairScheduled = true
        Qt.callLater(function() {
            focusManager.repairScheduled = false
            if (!focusManager.window || !focusManager.window.active) return
            if (focusManager.suspended || focusManager.externalPending) return

            if (focusManager.isIdentityGateOpen()) {
                if (!focusManager.ownsFocus(focusManager.identityGate)) {
                    if (typeof focusManager.identityGate.focusDefault === "function")
                        focusManager.identityGate.focusDefault()
                    else
                        focusManager.identityGate.forceActiveFocus()
                    focusManager.focusRepaired("identity")
                }
                return
            }

            if (focusManager.isInputPanelOpen()) {
                if (!focusManager.ownsFocus(focusManager.inputPanel)) {
                    focusManager.inputPanel.forceActiveFocus()
                    focusManager.focusRepaired("input")
                }
                return
            }

            if (focusManager.isOverlayOpen()) {
                var activeOv = focusManager.activeOverlayItem()
                if (activeOv && !focusManager.ownsFocus(activeOv)) {
                    activeOv.forceActiveFocus()
                    focusManager.focusRepaired("overlay")
                }
                return
            }

            if (focusManager.isLayerOpen()) {
                var layer = focusManager.topLayer()
                if (!focusManager.ownsFocus(layer)) {
                    layer.forceActiveFocus()
                    focusManager.focusRepaired("layer")
                }
                return
            }

            var owner = focusManager.currentPage()
            if (!owner) return
            if (focusManager.ownsFocus(owner)) return

            var ctx = focusManager.contexts[focusManager.activeView]
            var ok = ctx ? focusManager.restoreContext(ctx) : false
            if (!ok) ok = focusManager.focusDefault(focusManager.activeView)
            if (!ok) ok = focusManager.fallbackHome()
            if (ok) {
                focusManager.focusRepaired(focusManager.activeView)
                log("repairFocus(" + focusManager.activeView + ") ok")
            }
        })
        return true
    }

    function handleWindowActiveChanged() {
        if (!window) return
        if (window.active) {
            if (externalPending) {
                Qt.callLater(function() { restoreExternalNow(false) })
                return
            }
            Qt.callLater(function() {
                if (!focusManager.isOverlayOpen() && focusManager.window.active)
                    focusManager.ensureFocus()
            })
        }
    }

    function handleActiveFocusItemChanged() {
        if (!window || !window.active || suspended || restoring) return
        if (activeOverlayWindow() && isOverlayOpen()) return
        if (Date.now() < suppressRepairUntil) return
        var owner = focusOwnerItem()
        if (!owner) return
        if (ownsFocus(owner)) return
        log("focusEscape detected: active=" + focusName(window.activeFocusItem) +
            " owner=" + focusName(owner) + " view=" + activeView)
        repairFocus()
    }

    function snapshotTick() {
        if (!window || !window.active || suspended || isIdentityGateOpen()
                || isOverlayOpen() || isInputPanelOpen()) return
        var owner = currentPage()
        if (owner && ownsFocus(owner)) rememberContext(activeView)
    }

    function traceTick() {
        if (!window || !traceEnabled) return
        var item = window.activeFocusItem
        console.log("[FOCUS-TRACE] view=" + activeView +
                    " overlay=" + isOverlayOpen() +
                    " active=" + window.active +
                    " focus=" + focusName(item) +
                    " ctx=" + JSON.stringify(captureContext(activeView)))
    }

    function log(msg) {
        if (!traceEnabled) return
        console.log("[AETHERIS-FOCUS] " + msg)
    }

    // -------------------------------------------------------------------------
    // 内部连接与定时器
    // -------------------------------------------------------------------------
    property var _windowConnections: Connections {
        target: focusManager.window
        ignoreUnknownSignals: true
        function onActiveChanged() { focusManager.handleWindowActiveChanged() }
        function onActiveFocusItemChanged() { focusManager.handleActiveFocusItemChanged() }
    }

    // 页面切换 220ms 后确认焦点（覆盖 200ms 淡入淡出）
    property var settleTimer: Timer {
        interval: 220
        repeat: false
        onTriggered: {
            focusManager.pendingRestore = null
            if (!focusManager.window || !focusManager.window.active) return
            focusManager.ensureFocus()
        }
    }

    // 周期性记录当前焦点，焦点逃逸后恢复到最近位置（仅 Shell 窗口活跃时运行）
    property var snapshotTimer: Timer {
        interval: 1500
        repeat: true
        running: focusManager.window !== null && focusManager.window.active
        onTriggered: focusManager.snapshotTick()
    }

    // 真实环境焦点轨迹（AETHERIS_FOCUS_TRACE=1 时启用）
    property var traceTimer: Timer {
        interval: 250
        repeat: true
        running: focusManager.traceEnabled
        onTriggered: focusManager.traceTick()
    }
}