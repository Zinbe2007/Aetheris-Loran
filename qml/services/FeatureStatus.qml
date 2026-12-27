pragma Singleton
import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 统一功能状态模型 (FeatureStatus)
// =============================================================================
// 所有面向用户的功能必须使用同一套状态语义；UI 不得自行把失败显示为成功。
// 状态值使用整数常量（Qt 6.4 QML 不支持 QtObject enum）。
// =============================================================================

QtObject {
    id: status

    readonly property int uninitialized: 0
    readonly property int initializing: 1
    readonly property int available: 2
    readonly property int unavailable: 3
    readonly property int busy: 4
    readonly property int success: 5
    readonly property int failure: 6
    readonly property int permissionRequired: 7

    // feature -> { state, detail, updatedAt }
    property var registry: ({})
    property int revision: 0

    signal changed(string feature, int state, string detail)

    function set(feature, state, detail) {
        var key = String(feature || "")
        if (key.length === 0) return
        var copy = {}
        for (var k in status.registry) copy[k] = status.registry[k]
        copy[key] = {
            state: Number(state),
            detail: String(detail === undefined || detail === null ? "" : detail),
            updatedAt: Date.now()
        }
        status.registry = copy
        status.revision++
        status.changed(key, copy[key].state, copy[key].detail)
    }

    function get(feature) {
        return status.registry[String(feature || "")] || null
    }

    function stateOf(feature) {
        var item = status.get(feature)
        return item ? item.state : status.uninitialized
    }

    function detailOf(feature) {
        var item = status.get(feature)
        return item ? item.detail : ""
    }

    function isAvailable(feature) {
        return stateOf(feature) === status.available || stateOf(feature) === status.success
    }

    function label(value) {
        switch (Number(value)) {
        case status.uninitialized: return "未初始化"
        case status.initializing: return "初始化中"
        case status.available: return "可用"
        case status.unavailable: return "不可用"
        case status.busy: return "正在执行"
        case status.success: return "执行成功"
        case status.failure: return "执行失败"
        case status.permissionRequired: return "需要授权"
        default: return "未知"
        }
    }
}