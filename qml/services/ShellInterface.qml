import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 系统软件统一接入总线接口 (ShellInterface)
// =============================================================================
// 职责：
// 为所有系统软件（影视、文件、系统设置等）提供统一的系统级服务调用总线：
// 1. 视图栈流转：平滑在 Home 桌面与各系统软件之间切换与回退；
// 2. 状态反馈与广播：提供标准 Toast 通知、OSD 浮动层联动；
// 3. 动态内容看板联动 (TopShelf Dynamic Context)：允许系统软件将正在播放的电影、
//    最近插入的 USB 驱动器、或者当前活跃的环境场景动态同步至主页 TopShelf；
// 4. 原生 D-Bus / C++ 桥接转发：自动对接 NativeSystemAppsBridge，实现跨进程与原生调用。
// =============================================================================

QtObject {
    id: shellInterface

    // -------------------------------------------------------------------------
    // 属性定义
    // -------------------------------------------------------------------------
    property string currentView: "home"
    property var activeSystemAppId: ""
    property var nativeBridge: null

    // -------------------------------------------------------------------------
    // 信号定义 (广播给 Main.qml 调度器与 UI 容器)
    // -------------------------------------------------------------------------
    signal viewRequested(string viewName, var params)
    signal backRequested()
    signal toastRequested(string message)
    signal topShelfUpdateRequested(string appId, string title, var tags, string description, string actionText, string actionCmd)
    signal powerDialogRequested()
    signal volumeChangeRequested(int delta)
    signal muteToggleRequested()
    signal systemAppActionTriggered(string appId, string action, var params)

    // -------------------------------------------------------------------------
    // 公共调用方法 (供系统软件调用)
    // -------------------------------------------------------------------------

    // 导航回主页
    function navigateHome() {
        console.log("[ShellInterface] 系统软件请求返回主页 HomeView")
        shellInterface.backRequested()
    }

    // 切换至指定视图 (如 "home", "media", "music", "files", "drawer", "settings")
    function navigateTo(viewName, params) {
        console.log("[ShellInterface] 系统软件请求跳转视图: " + viewName)
        shellInterface.viewRequested(viewName, params || {})
    }

    // 弹出全局 Toast 提示
    function showToast(message) {
        shellInterface.toastRequested(message)
    }

    // 更新主页动态看板卡片 (TopShelf) 媒体/状态上下文
    function updateShelf(appId, title, tags, description, actionText, actionCmd) {
        shellInterface.topShelfUpdateRequested(appId, title, tags || [], description || "", actionText || "查看详情", actionCmd || "")
        if (nativeBridge) {
            nativeBridge.UpdateShelf(appId, title, description || "")
        }
    }

    // 打开大屏电源控制弹窗
    function openPowerDialog() {
        shellInterface.powerDialogRequested()
    }

    // 调节系统音量
    function adjustVolume(delta) {
        shellInterface.volumeChangeRequested(delta)
    }

    // 切换静音
    function toggleMute() {
        shellInterface.muteToggleRequested()
    }

    // -------------------------------------------------------------------------
    // 高级扩展性架构 (Extensibility Architecture v2.0)
    // -------------------------------------------------------------------------
    // 1. 动态视图注册表：支持动态或插件化注入新视图页面
    property var _viewRegistry: ({})
    signal viewRegistered(string viewName, string componentUrl, var metadata)
    signal uriDispatched(string uri, string scheme, string host, var params)

    // 注册自定义/外部视图扩展 (例如 "game_center", "gallery", "plugin_xxx")
    function registerView(viewName, componentUrl, metadata) {
        if (!viewName || !componentUrl) return false
        var reg = Object.assign({}, _viewRegistry)
        reg[viewName] = {
            url: componentUrl,
            meta: metadata || {},
            timestamp: Date.now()
        }
        _viewRegistry = reg
        console.log("[ShellInterface] 成功动态注册扩展视图: " + viewName + " -> " + componentUrl)
        shellInterface.viewRegistered(viewName, componentUrl, metadata || {})
        return true
    }

    // 查询视图是否已注册 (内置或动态扩展)
    function hasView(viewName) {
        var builtins = ["home", "media", "music", "files", "drawer", "settings", "player"]
        if (builtins.indexOf(viewName) !== -1) return true
        return (_viewRegistry && _viewRegistry.hasOwnProperty(viewName))
    }

    // 2. 统一深度链接协议解析分发 (Unified Deep-Linking: loran://...)
    function dispatchUri(uri) {
        if (!uri || typeof uri !== "string") return false
        console.log("[ShellInterface] 收到深度链接分发请求: " + uri)

        if (uri.indexOf("loran://") === 0) {
            var raw = uri.substring(8)
            var qIndex = raw.indexOf("?")
            var path = (qIndex !== -1) ? raw.substring(0, qIndex) : raw
            var query = (qIndex !== -1) ? raw.substring(qIndex + 1) : ""

            var params = {}
            if (query) {
                var pairs = query.split("&")
                for (var i = 0; i < pairs.length; ++i) {
                    var kv = pairs[i].split("=")
                    if (kv.length === 2) {
                        params[decodeURIComponent(kv[0])] = decodeURIComponent(kv[1])
                    }
                }
            }

            var parts = path.split("/").filter(function(p) { return p.length > 0 })
            var domain = parts[0] || ""

            shellInterface.uriDispatched(uri, "loran", domain, params)

            if (domain === "view") {
                var targetView = parts[1] || ""
                if (targetView) {
                    shellInterface.navigateTo(targetView, params)
                    return true
                }
            } else if (domain === "toast") {
                if (params.message) {
                    shellInterface.showToast(params.message)
                    return true
                }
            } else if (domain === "shelf") {
                shellInterface.updateShelf(params.appId || "ext", params.title || "",
                                           params.tags ? params.tags.split(",") : [],
                                           params.desc || "", params.actionText || "查看", params.actionCmd || "")
                return true
            } else if (domain === "action") {
                var appId = parts[1] || ""
                var action = parts[2] || ""
                shellInterface.systemAppActionTriggered(appId, action, params)
                return true
            }
        } else if (uri.indexOf(":") !== -1) {
            // 兼容原有 media:play 或 music:open 简写格式
            var colonParts = uri.split(":")
            var actApp = colonParts[0]
            var actName = colonParts[1]
            shellInterface.systemAppActionTriggered(actApp, actName, {})
            return true
        }

        return false
    }

    // -------------------------------------------------------------------------
    // 监听底层 C++ NativeSystemAppsBridge D-Bus 远程广播
    // -------------------------------------------------------------------------
    function bindNativeBridge(bridge) {
        if (!bridge) return
        shellInterface.nativeBridge = bridge

        bridge.shellViewRequested.connect(function(viewName) {
            console.log("[ShellInterface] 收到原生 D-Bus 视图切换信号: " + viewName)
            shellInterface.navigateTo(viewName)
        })

        bridge.shellToastRequested.connect(function(message) {
            shellInterface.showToast(message)
        })

        bridge.shellShelfUpdateRequested.connect(function(appId, title, desc) {
            // 只向上广播，不再回调 nativeBridge.UpdateShelf，避免 D-Bus 自激递归。
            shellInterface.topShelfUpdateRequested(appId, title, ["音乐"], desc || "", "播放", "")
        })

        if (bridge.shellActionTriggered) {
            bridge.shellActionTriggered.connect(function(action) {
                console.log("[ShellInterface] 收到原生 D-Bus 动作分发信号: " + action)
                shellInterface.dispatchUri(action)
            })
        }
    }
}

