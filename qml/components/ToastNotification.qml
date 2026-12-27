import QtQuick
import "../theme"
import "../services"

// 兼容转发桩：全系统统一只保留 NotificationOverlay 一套通知机制，
// 旧版底部居中药丸 Toast 已下线，避免重复弹出。
Item {
    id: toast
    required property Theme theme
    visible: false
    width: 0
    height: 0

    function show(msg) {
        if (msg && String(msg).length > 0)
            NotificationCenter.showInfo(String(msg))
    }
}

