import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 文件核心服务与接口 (FileService)
// =============================================================================
// 职责：
// 1. 存储驱动器挂载池管理：本地主盘、USB 移动硬盘、NAS 资源树维护；
// 2. 目录递归遍历与文件分类过滤 (视频 / 音频 / 图片 / 文档 / 安装包)；
// 3. 文件安全打开与跨模块调度 (如选中山河大片直接唤醒 MediaService 播放)；
// 4. 外接设备插拔感知与安全卸载指令下发；
// 5. 驱动 ShellInterface 广播存储热插拔事件与容量通知。
// =============================================================================

QtObject {
    id: fileService

    property var nativeBridge: null
    property var shellInterface: null
    property var mediaService: null
    property var musicService: null

    signal imageViewerRequested(string filePath, var siblingImages)

    // 当前工作路径：真实值由 NativeSystemAppsBridge::homePath()（QDir::homePath）
    // 注入；纯 QML 预览环境没有桥接时回退到根目录，绝不写死某个用户名。
    property string homePath: ""
    property string currentPath: ""
    property bool currentPathReadable: true
    property string activeCategory: "all" // "all" | "video" | "audio" | "image" | "document" | "package"

    // 存储设备池：只显示 QStorageInfo 报告的真实挂载卷。
    // 空数组表示尚未发现/无法读取，不再用虚构的 SSD/USB/NAS 冒充成功。
    property var storageDevices: []

    // 常用快捷入口书签 (仅展示真实存在的目录)
    readonly property var quickBookmarks: [
        { name: "个人主目录", path: homePath, glyph: "home" },
        { name: "影视与视频", path: homePath + "/Videos", glyph: "film" },
        { name: "下载内容", path: homePath + "/Downloads", glyph: "download" },
        { name: "照片与相册", path: homePath + "/Pictures", glyph: "image" },
        { name: "音乐与音频", path: homePath + "/Music", glyph: "music" }
    ]

    property var bookmarks: []
    property var currentFileList: []

    // 当前路径所属的存储设备
    readonly property var currentDevice: {
        var best = null
        var bestLength = -1
        var path = currentPath !== "" ? currentPath : "/"

        for (var i = 0; i < storageDevices.length; ++i) {
            var dev = storageDevices[i]
            if (!dev) continue
            var root = String(dev.rootPath || "")
            if (root === "") continue

            var matches = (path === root) ||
                          (root === "/" ? path.indexOf("/") === 0 : path.indexOf(root + "/") === 0)
            if (matches && root.length > bestLength) {
                best = dev
                bestLength = root.length
            }
        }

        if (!best && storageDevices.length > 0) best = storageDevices[0]
        return best
    }

    // -------------------------------------------------------------------------
    // 业务方法与接口调用
    // -------------------------------------------------------------------------

    function normalizePath(path) {
        var target = String(path || "")
        if (target === "") return homePath
        if (target.length > 1) target = target.replace(/\/+$/, "")
        return target
    }

    function pathExists(path) {
        if (!nativeBridge) return true
        if (typeof nativeBridge.directoryExists === "function") {
            return nativeBridge.directoryExists(path)
        }
        return true
    }

    // 刷新快捷访问书签，优先使用 XDG 标准目录，并自动过滤不存在的目录
    function refreshBookmarks() {
        var source = quickBookmarks
        if (nativeBridge && typeof nativeBridge.getQuickAccessBookmarks === "function") {
            var nativeBookmarks = nativeBridge.getQuickAccessBookmarks()
            if (nativeBookmarks && nativeBookmarks.length > 0) {
                source = nativeBookmarks
            }
        }

        var result = []
        for (var i = 0; i < source.length; ++i) {
            var bookmark = source[i]
            if (!bookmark || !bookmark.path) continue
            if (!nativeBridge || pathExists(bookmark.path)) {
                result.push(bookmark)
            }
        }

        // 极端情况下至少保留主目录入口，避免侧边栏为空
        if (result.length === 0) {
            result.push({ name: "个人主目录", path: homePath, glyph: "home" })
        }
        bookmarks = result
    }

    // 刷新已挂载的存储设备
    function refreshDevices() {
        if (nativeBridge) {
            var devs = nativeBridge.getStorageDevices()
            storageDevices = (devs && devs.length > 0) ? devs : []
        } else {
            storageDevices = []
        }
        refreshBookmarks()
        console.log("[FileService] 刷新存储设备列表，当前发现设备数: " + storageDevices.length)
    }

    // 浏览指定路径
    function browsePath(path) {
        var target = normalizePath(path)
        currentPath = target

        var readable = true
        if (nativeBridge) {
            if (typeof nativeBridge.directoryReadable === "function") {
                readable = nativeBridge.directoryReadable(target)
            } else if (typeof nativeBridge.directoryExists === "function") {
                readable = nativeBridge.directoryExists(target)
            }
        }
        currentPathReadable = readable

        if (!readable) {
            currentFileList = []
            console.log("[FileService] 目录不可访问: " + target)
            return
        }

        if (nativeBridge && typeof nativeBridge.scanDirectory === "function") {
            var scanned = nativeBridge.scanDirectory(target, activeCategory)
            currentFileList = (scanned === undefined || scanned === null) ? [] : scanned
            console.log("[FileService] 原生扫描目录完成: " + target + " 文件数=" + currentFileList.length)
            return
        }

        // 没有原生桥接时不伪造文件列表；空状态优于假数据。
        currentFileList = []
        console.log("[FileService] 无原生桥接，目录保持空状态: " + target)
    }

    // 返回上一级父目录
    function navigateUp() {
        if (currentPath === "" || currentPath === "/") return
        var parts = currentPath.split("/").filter(function(p) { return p.length > 0 })
        if (parts.length <= 1) {
            browsePath("/")
        } else {
            parts.pop()
            browsePath("/" + parts.join("/"))
        }
    }

    function goHome() {
        browsePath(homePath)
    }

    // 刷新当前目录
    function refresh() {
        refreshDevices()
        browsePath(currentPath)
    }

    // 设置分类筛选 (all, video, audio, image, document, package)
    function setCategoryFilter(category) {
        activeCategory = category || "all"
        browsePath(currentPath)
    }

    // 打开文件：智能根据类型派发至媒体中心或外部工具
    // 轻量文本预览：由 C++ 只读、限长，不启动终端/办公套件。
    function readTextFile(path) {
        if (!nativeBridge || typeof nativeBridge.readTextFile !== "function") {
            return { ok: false, isText: false, error: "文本预览服务不可用。" }
        }
        return nativeBridge.readTextFile(path)
    }

    function openFile(fileItem) {
        if (!fileItem) return false

        var filePath = fileItem.filePath !== undefined ? fileItem.filePath : fileItem.path
        if (!filePath) return false

        if (fileItem.isDir) {
            browsePath(filePath)
            return true
        }

        console.log("[FileService] 打开文件: " + fileItem.name + " (" + fileItem.category + ")")

        // 若为视频文件且媒体服务已就绪，直接唤醒影视全屏沉浸播放
        if (fileItem.category === "video" && mediaService) {
            var started = mediaService.playMedia({
                id: "file_" + Date.now(),
                title: fileItem.name,
                filePath: filePath,
                resolution: "本地视频",
                audio: "本地音轨",
                description: "存储路径: " + filePath,
                poster: Qt.resolvedUrl("../../assets/wallpapers/default_wallpaper.jpg"),
                durationSec: 0,
                watchedSec: 0
            })
            // 只有播放器真实起播才提示成功；MediaService 已经负责错误提示。
            if (started && shellInterface) {
                shellInterface.showToast("正在播放: " + fileItem.name)
            }
            return started === true
        }

        // 若为音频文件，统一路由到本地音乐播放器（复用同一内核与 UI 组件）
        if (fileItem.category === "audio" && musicService) {
            var audioSiblings = []
            for (var a = 0; a < currentFileList.length; ++a) {
                var aEntry = currentFileList[a]
                if (aEntry && !aEntry.isDir && aEntry.category === "audio") {
                    audioSiblings.push(aEntry)
                }
            }
            var audioOk = musicService.playLocalFile(filePath, audioSiblings, true)
            if (audioOk && shellInterface) {
                shellInterface.showToast("正在本地音乐中播放: " + fileItem.name)
            }
            return audioOk === true
        }

        // 若为图片文件，路由到内置大屏图片浏览器
        if (fileItem.category === "image") {
            var imageSiblings = []
            if (nativeBridge && typeof nativeBridge.listSiblingImages === "function") {
                imageSiblings = nativeBridge.listSiblingImages(filePath) || []
            }
            if (imageSiblings.length === 0) {
                for (var p = 0; p < currentFileList.length; ++p) {
                    var pEntry = currentFileList[p]
                    if (pEntry && !pEntry.isDir && pEntry.category === "image") {
                        imageSiblings.push(pEntry)
                    }
                }
            }
            imageViewerRequested(filePath, imageSiblings)
            return true
        }

        // 调用 Linux 原生 xdg-open
        var opened = false
        if (nativeBridge) {
            opened = nativeBridge.openPath(filePath)
        }
        if (shellInterface) {
            shellInterface.showToast(opened
                ? "正在打开文件: " + fileItem.name
                : "无法打开文件: " + fileItem.name)
        }
        return opened
    }

    // 弹出外接设备
    function ejectDevice(devicePath) {
        if (!devicePath) return false
        console.log("[FileService] 请求安全卸载外接存储: " + devicePath)

        var result = false
        if (nativeBridge) {
            result = nativeBridge.unmountDevice(devicePath)
        }

        // 如果当前目录位于待卸载设备上，先回到主目录避免悬空路径
        if (currentPath === devicePath || currentPath.indexOf(devicePath + "/") === 0) {
            browsePath(homePath)
        }

        if (shellInterface) {
            shellInterface.showToast(result
                ? "已请求安全弹出存储设备: " + devicePath
                : "无法弹出存储设备: " + devicePath)
        }
        refreshDevices()
        return result
    }

    // 纯 QML 预览环境不再生成虚构文件/目录；真实文件能力全部来自
    // NativeSystemAppsBridge（QStorageInfo + QDir），避免测试把假数据当成功。
    Component.onCompleted: {
        if (nativeBridge && typeof nativeBridge.homePath === "function") {
            var nativeHome = nativeBridge.homePath()
            if (nativeHome) homePath = nativeHome
        }
        if (homePath === "") homePath = "/"
        if (currentPath === "") currentPath = homePath
        refreshDevices()
        browsePath(currentPath)
    }
}
