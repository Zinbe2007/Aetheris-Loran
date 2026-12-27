import QtQuick
import "../qml/services"

// Phase 1 全局通知中心与功能状态模型单元测试（QML 运行时，无 C++ 服务）
Window {
    id: test
    visible: false
    width: 1
    height: 1

    Component.onCompleted: Qt.callLater(test.run)

    function run() {
        NotificationCenter.clear()

        var e = NotificationCenter.showError("错误消息")
        var w = NotificationCenter.showWarning("警告消息")
        var s = NotificationCenter.showSuccess("成功消息")
        var i = NotificationCenter.showInfo("普通消息")
        var queued = NotificationCenter.showInfo("排队消息")

        console.log("[TEST] visible=" + NotificationCenter.model.count
                    + " queued=" + NotificationCenter.pending.length
                    + " errorId=" + e + " warningId=" + w
                    + " successId=" + s + " infoId=" + i + " queuedId=" + queued)

        if (NotificationCenter.model.count !== 4 || NotificationCenter.pending.length !== 1) {
            console.log("[TEST] FAIL: 队列上限/排队逻辑错误")
            Qt.exit(1)
            return
        }

        NotificationCenter.dismiss(e)
        if (NotificationCenter.model.count !== 4 || NotificationCenter.pending.length !== 0) {
            console.log("[TEST] FAIL: 排空队列逻辑错误")
            Qt.exit(1)
            return
        }

        var last = NotificationCenter.model.get(NotificationCenter.model.count - 1)
        if (last.message !== "排队消息") {
            console.log("[TEST] FAIL: 队列消息未按 FIFO 展示")
            Qt.exit(1)
            return
        }

        FeatureStatus.set("phase1.test", FeatureStatus.failure, "模拟失败")
        var item = FeatureStatus.get("phase1.test")
        if (!item || item.state !== FeatureStatus.failure
                || FeatureStatus.label(item.state) !== "执行失败") {
            console.log("[TEST] FAIL: FeatureStatus 状态模型错误")
            Qt.exit(1)
            return
        }

        FeatureStatus.set("phase1.test", FeatureStatus.available, "可用")
        if (!FeatureStatus.isAvailable("phase1.test")) {
            console.log("[TEST] FAIL: FeatureStatus 可用状态错误")
            Qt.exit(1)
            return
        }

        var tid = TaskManager.begin("phase1.test", "测试任务", 2000)
        TaskManager.update(tid, 0.5, "半程")
        if (TaskManager.activeCount < 1) {
            console.log("[TEST] FAIL: TaskManager 未登记运行任务")
            Qt.exit(1)
            return
        }
        TaskManager.finish(tid, "完成")
        var task = TaskManager.task(tid)
        if (!task || task.state !== TaskManager.succeeded) {
            console.log("[TEST] FAIL: TaskManager 成功状态错误")
            Qt.exit(1)
            return
        }
        var cid = TaskManager.begin("phase1.test", "取消任务", 2000)
        var cancelled = false
        TaskManager.registerCancel(cid, function() { cancelled = true })
        TaskManager.cancel(cid)
        if (!cancelled || TaskManager.task(cid).state !== TaskManager.cancelled) {
            console.log("[TEST] FAIL: TaskManager 取消回调/状态错误")
            Qt.exit(1)
            return
        }
        var fid = TaskManager.begin("phase1.test", "失败任务", 2000)
        TaskManager.fail(fid, "测试失败")
        if (TaskManager.task(fid).state !== TaskManager.failed) {
            console.log("[TEST] FAIL: TaskManager 失败状态错误")
            Qt.exit(1)
            return
        }

        console.log("[TEST] PASS: 全局通知/队列/功能状态/TaskManager 生命周期验证通过")
        Qt.exit(0)
    }
}