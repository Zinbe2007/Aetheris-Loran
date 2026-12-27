pragma Singleton
import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 统一后台任务管理器 (TaskManager)
// =============================================================================
// 任务状态：running / succeeded / failed / cancelled / timedOut
// 所有长任务（扫描、更新、天气、缩略图等）统一登记，提供：
//   - 任务 ID / 类型 / 状态 / 进度 / 开始时间 / 超时
//   - 取消回调
//   - 与 NotificationCenter / FeatureStatus 的状态同步
// =============================================================================

QtObject {
    id: manager

    readonly property int running: 0
    readonly property int succeeded: 1
    readonly property int failed: 2
    readonly property int cancelled: 3
    readonly property int timedOut: 4

    property ListModel tasks: ListModel {}
    property var cancelHandlers: ({})
    property int nextId: 1
    property int revision: 0
    property int activeCount: 0
    property string lastError: ""

    signal taskStarted(int id, string type, string label)
    signal taskProgress(int id, real progress, string detail)
    signal taskFinished(int id, int state, string detail)
    signal taskCancelled(int id)

    property var _watchdog: Timer {
        interval: 1000
        repeat: true
        running: manager.activeCount > 0
        onTriggered: manager.checkTimeouts()
    }

    function stateName(state) {
        if (state === manager.succeeded) return "succeeded"
        if (state === manager.failed) return "failed"
        if (state === manager.cancelled) return "cancelled"
        if (state === manager.timedOut) return "timedOut"
        return "running"
    }

    function findIndex(id) {
        for (var i = 0; i < manager.tasks.count; ++i) {
            if (manager.tasks.get(i).taskId === id)
                return i
        }
        return -1
    }

    function task(id) {
        var idx = manager.findIndex(id)
        return idx >= 0 ? manager.tasks.get(idx) : null
    }

    function begin(type, label, timeoutMs) {
        var id = manager.nextId++
        var ms = (timeoutMs === undefined || timeoutMs === null) ? 0 : Number(timeoutMs)
        manager.tasks.append({
            taskId: id,
            taskType: String(type || "generic"),
            label: String(label || type || "任务"),
            state: manager.running,
            progress: 0,
            startedAt: Date.now(),
            timeoutMs: ms,
            deadline: ms > 0 ? Date.now() + ms : 0,
            detail: ""
        })
        manager.revision++
        manager.refreshActiveCount()
        FeatureStatus.set("task." + String(type || "generic"), FeatureStatus.busy, String(label || ""))
        manager.taskStarted(id, String(type || "generic"), String(label || ""))
        return id
    }

    function update(id, progress, detail) {
        var idx = manager.findIndex(id)
        if (idx < 0) return
        var item = manager.tasks.get(idx)
        if (item.state !== manager.running) return
        manager.tasks.setProperty(idx, "progress", Math.max(0, Math.min(1, Number(progress) || 0)))
        if (detail !== undefined)
            manager.tasks.setProperty(idx, "detail", String(detail))
        manager.revision++
        manager.taskProgress(id, Number(progress) || 0, String(detail || ""))
    }

    function finish(id, detail) {
        var idx = manager.findIndex(id)
        if (idx < 0) return
        var item = manager.tasks.get(idx)
        if (item.state !== manager.running) return
        manager.tasks.setProperty(idx, "state", manager.succeeded)
        manager.tasks.setProperty(idx, "progress", 1)
        manager.tasks.setProperty(idx, "detail", String(detail || ""))
        delete manager.cancelHandlers[id]
        manager.revision++
        manager.refreshActiveCount()
        FeatureStatus.set("task." + item.taskType, FeatureStatus.success, String(detail || ""))
        manager.trimFinished()
        manager.taskFinished(id, manager.succeeded, String(detail || ""))
    }

    function fail(id, detail) {
        var idx = manager.findIndex(id)
        if (idx < 0) return
        var item = manager.tasks.get(idx)
        if (item.state !== manager.running) return
        var message = String(detail || "任务失败")
        manager.tasks.setProperty(idx, "state", manager.failed)
        manager.tasks.setProperty(idx, "detail", message)
        delete manager.cancelHandlers[id]
        manager.lastError = message
        manager.revision++
        manager.refreshActiveCount()
        FeatureStatus.set("task." + item.taskType, FeatureStatus.failure, message)
        NotificationCenter.showError(message)
        manager.trimFinished()
        manager.taskFinished(id, manager.failed, message)
    }

    function cancel(id) {
        var idx = manager.findIndex(id)
        if (idx < 0) return false
        var item = manager.tasks.get(idx)
        if (item.state !== manager.running) return false
        var handler = manager.cancelHandlers[id]
        if (typeof handler === "function") {
            try { handler() } catch (e) { console.warn("[TaskManager] cancel handler failed:", e) }
        }
        delete manager.cancelHandlers[id]
        manager.tasks.setProperty(idx, "state", manager.cancelled)
        manager.tasks.setProperty(idx, "detail", "用户取消")
        manager.revision++
        manager.refreshActiveCount()
        FeatureStatus.set("task." + item.taskType, FeatureStatus.unavailable, "已取消")
        manager.taskCancelled(id)
        manager.trimFinished()
        manager.taskFinished(id, manager.cancelled, "用户取消")
        return true
    }

    function registerCancel(id, handler) {
        if (manager.findIndex(id) >= 0)
            manager.cancelHandlers[id] = handler
    }

    function cancelAll() {
        var ids = []
        for (var i = 0; i < manager.tasks.count; ++i) {
            if (manager.tasks.get(i).state === manager.running)
                ids.push(manager.tasks.get(i).taskId)
        }
        for (var j = 0; j < ids.length; ++j)
            manager.cancel(ids[j])
    }

    function checkTimeouts() {
        var now = Date.now()
        var expired = []
        for (var i = 0; i < manager.tasks.count; ++i) {
            var item = manager.tasks.get(i)
            if (item.state === manager.running && item.deadline > 0 && now >= item.deadline)
                expired.push(item.taskId)
        }
        for (var j = 0; j < expired.length; ++j) {
            var id = expired[j]
            var idx = manager.findIndex(id)
            if (idx < 0) continue
            var item = manager.tasks.get(idx)
            var handler = manager.cancelHandlers[id]
            if (typeof handler === "function") {
                try { handler() } catch (e) {}
            }
            delete manager.cancelHandlers[id]
            manager.tasks.setProperty(idx, "state", manager.timedOut)
            manager.tasks.setProperty(idx, "detail", "超时")
            manager.lastError = item.label + " 超时"
            manager.refreshActiveCount()
            FeatureStatus.set("task." + item.taskType, FeatureStatus.failure, "超时")
            NotificationCenter.showWarning(item.label + " 超时")
            manager.trimFinished()
            manager.taskFinished(id, manager.timedOut, "超时")
        }
    }

    function trimFinished() {
        // 保留最近 50 条；防止长时间运行后任务模型无限增长。
        while (manager.tasks.count > 50) {
            var removed = false
            for (var i = 0; i < manager.tasks.count; ++i) {
                if (manager.tasks.get(i).state !== manager.running) {
                    manager.tasks.remove(i)
                    removed = true
                    break
                }
            }
            if (!removed) break
        }
    }

    function refreshActiveCount() {
        var count = 0
        for (var i = 0; i < manager.tasks.count; ++i) {
            if (manager.tasks.get(i).state === manager.running)
                ++count
        }
        manager.activeCount = count
    }

    function clearFinished() {
        for (var i = manager.tasks.count - 1; i >= 0; --i) {
            if (manager.tasks.get(i).state !== manager.running)
                manager.tasks.remove(i)
        }
        manager.revision++
    }
}