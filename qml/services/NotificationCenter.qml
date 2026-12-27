pragma Singleton
import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 全局通知中心 (NotificationCenter)
// =============================================================================
// 独立于任何页面生命周期；所有页面、服务与后台错误统一投递到这里。
// 级别：info / success / warning / error。
// =============================================================================

QtObject {
    id: center

    readonly property int info: 0
    readonly property int success: 1
    readonly property int warning: 2
    readonly property int error: 3

    // 最多同时展示 4 条，其余排队；避免遮挡遥控器主操作区。
    property int maxVisible: 4
    property int nextId: 1
    property ListModel model: ListModel {}
    property var pending: []
    // 短窗口去重：避免同一事件短时间内重复信号弹出两条相同通知
    property int dedupeWindowMs: 1200
    property var _recentShownMs: ({})

    signal notificationShown(int id, string message, int level)

    function levelName(level) {
        if (level === center.success) return "success"
        if (level === center.warning) return "warning"
        if (level === center.error) return "error"
        return "info"
    }

    function defaultTimeout(level) {
        if (level === center.error) return 8000
        if (level === center.warning) return 5000
        return 3200
    }

    function show(message, level, timeout) {
        var text = String(message === undefined || message === null ? "" : message).trim()
        if (text.length === 0)
            return -1
        for (var vi = 0; vi < center.model.count; ++vi) {
            if (center.model.get(vi).message === text)
                return center.model.get(vi).notificationId
        }
        for (var pi = 0; pi < center.pending.length; ++pi) {
            if (center.pending[pi].message === text)
                return -1
        }
        var now = Date.now()
        var lastShown = center._recentShownMs[text]
        if (lastShown !== undefined && (now - lastShown) < center.dedupeWindowMs)
            return -1
        center._recentShownMs[text] = now
        var lvl = (level === undefined || level === null) ? center.info : Number(level)
        var ms = (timeout === undefined || timeout === null) ? center.defaultTimeout(lvl) : Number(timeout)
        var item = { message: text, level: lvl, timeout: ms }
        if (center.model.count >= center.maxVisible) {
            center.pending.push(item)
            return -1
        }
        return center.append(item)
    }

    function append(item) {
        var id = center.nextId++
        center.model.append({
            notificationId: id,
            message: item.message,
            level: item.level,
            timeoutMs: item.timeout
        })
        center.notificationShown(id, item.message, item.level)
        return id
    }

    function dismiss(id) {
        for (var i = 0; i < center.model.count; ++i) {
            if (center.model.get(i).notificationId === id) {
                center.model.remove(i)
                break
            }
        }
        while (center.pending.length > 0 && center.model.count < center.maxVisible) {
            center.append(center.pending.shift())
        }
    }

    function clear() {
        center.model.clear()
        center.pending = []
        center._recentShownMs = ({})
    }

    // 兼容历史页面：它们只发 string，没有 level。根据明确关键词映射级别，
    // 新代码应直接调用 showError/showWarning/showSuccess。
    function showFromPage(message, timeout) {
        var text = String(message || "")
        if (text.indexOf("失败") >= 0 || text.indexOf("错误") >= 0
                || text.indexOf("无法") >= 0 || text.indexOf("超时") >= 0
                || text.indexOf("不可用") >= 0 || text.indexOf("拒绝") >= 0)
            return show(text, center.error, timeout)
        if (text.indexOf("警告") >= 0 || text.indexOf("请先") >= 0
                || text.indexOf("注意") >= 0 || text.indexOf("未找到") >= 0)
            return show(text, center.warning, timeout)
        if (text.indexOf("成功") >= 0 || text.indexOf("完成") >= 0
                || text.indexOf("已") >= 0)
            return show(text, center.success, timeout)
        return show(text, center.info, timeout)
    }

    function showInfo(message, timeout) { return show(message, center.info, timeout) }
    function showSuccess(message, timeout) { return show(message, center.success, timeout) }
    function showWarning(message, timeout) { return show(message, center.warning, timeout) }
    function showError(message, timeout) { return show(message, center.error, timeout) }
}