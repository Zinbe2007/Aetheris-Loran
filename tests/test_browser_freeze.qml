import QtQuick
import QtWebEngine
import "../qml/theme"

// Phase 2: 验证后台标签真实进入 Qt WebEngine LifecycleState.Frozen，
// 挂起时不销毁 WebEngineView，恢复时回到 Active。
Window {
    id: testWin
    width: 800
    height: 600
    visible: true

    Theme { id: theme }

    Loader {
        id: loader
        anchors.fill: parent
        source: "../qml/web/WebViewPage.qml"
        onLoaded: {
            item.theme = theme
            item.startUrl = "about:blank"
        }
    }

    property int step: 0

    Timer {
        interval: 1200
        repeat: true
        running: true
        onTriggered: {
            if (!loader.item) return
            switch (testWin.step) {
            case 0:
                loader.item.suspended = true
                testWin.step = 1
                break
            case 1:
                console.log("[FREEZE] suspended=" + loader.item.suspended
                            + " recentlyAudible=" + loader.item.recentlyAudible
                            + " lifecycle=" + loader.item.webLifecycleState
                            + " frozenFlag=" + loader.item.backgroundFrozen)
                if (loader.item.recentlyAudible) {
                    // 发声标签不冻结是预期例外；测试环境无法稳定制造音频，跳过冻结断言。
                    console.log("[FREEZE] SKIP: audible background tab is intentionally kept active")
                    Qt.exit(0)
                    return
                }
                if (loader.item.webLifecycleState !== WebEngineView.Frozen) {
                    console.log("[FREEZE] FAIL: background tab is not Frozen")
                    Qt.exit(1)
                    return
                }
                loader.item.suspended = false
                testWin.step = 2
                break
            case 2:
                console.log("[FREEZE] resumed lifecycle=" + loader.item.webLifecycleState)
                if (loader.item.webLifecycleState !== WebEngineView.Active) {
                    console.log("[FREEZE] FAIL: resumed tab is not Active")
                    Qt.exit(1)
                    return
                }
                console.log("[FREEZE] PASS: background Frozen / resume Active")
                Qt.exit(0)
                break
            }
        }
    }
}