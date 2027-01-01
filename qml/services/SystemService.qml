import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 系统底层服务前端抽象 (SystemService)
// =============================================================================
// 职责：
// 1. 对接 C++ NativeSystemService，向上层 UI (VolumeOSD, TopBar, SettingsPage,
//    PowerDialog) 提供真实操作系统音频、网络、电源管理、硬件状态与交互接口；
// 2. 区分 UI 瞬态与真实系统状态，保证显示数据源于底层真实硬件与服务；
// 3. 在纯 QML 预览或离线测试环境中提供无缝降级与 Mock 仿真。
// =============================================================================

QtObject {
    id: systemService

    // 绑定底层 C++ 实例 (若存在)
    readonly property var backend: (typeof NativeSystemService !== 'undefined') ? NativeSystemService : null

    // 1. 音频状态
    readonly property int volume: backend ? backend.volume : _simulatedVolume
    readonly property bool isMuted: backend ? backend.isMuted : _simulatedMuted
    readonly property string audioBackend: backend ? backend.audioBackend : "wpctl"
    readonly property var audioOutputDevices: backend ? backend.audioOutputDevices : _simulatedOutputDevices
    readonly property var audioInputDevices: backend ? backend.audioInputDevices : _simulatedInputDevices
    readonly property string currentOutputDevice: backend ? backend.currentOutputDevice : "大屏 HDMI / 数字音频直通 (默认)"
    readonly property int micVolume: backend ? backend.micVolume : _simulatedMicVolume
    readonly property bool isMicMuted: backend ? backend.isMicMuted : _simulatedMicMuted

    // 2. 网络状态（结构化有线/无线独立状态 + 主连接状态）
    readonly property bool networkConnected: backend ? backend.networkConnected : false
    readonly property string networkType: backend ? backend.networkType : "none"
    readonly property string networkName: backend ? backend.networkName : "未连接"
    readonly property string ipAddress: backend ? backend.ipAddress : "--"
    readonly property string primaryType: backend ? backend.primaryType : "none"
    readonly property string primaryState: backend ? backend.primaryState : "disconnected"
    readonly property string wiredState: backend ? backend.wiredState : "unavailable"
    readonly property string wirelessState: backend ? backend.wirelessState : "unavailable"
    readonly property string networkInterface: backend ? backend.networkInterface : ""
    readonly property string ssid: backend ? backend.ssid : ""
    readonly property int signalStrength: backend ? backend.signalStrength : 0
    readonly property bool hasWired: backend ? backend.hasWired : false
    readonly property bool hasWireless: backend ? backend.hasWireless : false
    readonly property bool wirelessEnabled: backend ? backend.wirelessEnabled : false
    readonly property bool dualConnected: backend ? backend.dualConnected : false
    readonly property string networkSource: backend ? backend.networkSource : "unavailable"
    readonly property var wifiNetworks: backend ? backend.wifiNetworks : []
    readonly property bool isWifiScanning: backend ? backend.isWifiScanning : false
    readonly property var wiredDetails: backend ? backend.wiredDetails : ({ available: false, state: "unavailable", state_label: "未检测到有线网卡", interface: "", mac: "--", ip: "--", gateway: "--", dns: "--", speed_mbps: 0, duplex: "", carrier: false, has_default_route: false })
    readonly property var wirelessDetails: backend ? backend.wirelessDetails : ({ available: false, enabled: false, state: "unavailable", state_label: "未检测到无线网卡", interface: "", ssid: "", signal_strength: 0, mac: "--", ip: "--", gateway: "--", dns: "--", has_default_route: false })
    readonly property string gateway: backend ? backend.gateway : "--"
    readonly property string dnsServer: backend ? backend.dnsServer : "--"
    readonly property string macAddress: backend ? backend.macAddress : "--"

    // 3. 电源管理能力
    readonly property bool canPowerOff: backend ? backend.canPowerOff : true
    readonly property bool canReboot: backend ? backend.canReboot : true
    readonly property bool canSuspend: backend ? backend.canSuspend : false
    readonly property string suspendUnavailableReason: backend ? backend.suspendUnavailableReason : "当前设备不支持待机"
    property bool isTestMockMode: backend ? backend.isTestMockMode : true

    // 4. 真实硬件规格属性
    readonly property string cpuModel: backend ? backend.cpuModel : "13th Gen Intel(R) Core(TM) i7-13700HX"
    readonly property int cpuCores: backend ? backend.cpuCores : 24
    readonly property string memoryTotal: backend ? backend.memoryTotal : "15.3 GB"
    readonly property string memoryUsed: backend ? backend.memoryUsed : "4.9 GB"
    readonly property string memoryFree: backend ? backend.memoryFree : "10.4 GB"
    readonly property int memoryUsagePercent: backend ? backend.memoryUsagePercent : 32
    readonly property string storageTotal: backend ? backend.storageTotal : "953.6 GB"
    readonly property string storageFree: backend ? backend.storageFree : "720.5 GB"
    readonly property int storageUsagePercent: backend ? backend.storageUsagePercent : 24
    readonly property string kernelVersion: backend ? backend.kernelVersion : "7.0.0-34-generic x86_64"
    readonly property string osDistribution: backend ? backend.osDistribution : "Linux Mint 22.3 (Zena)"
    readonly property string gpuRenderer: backend ? backend.gpuRenderer : "Mesa / OpenGL"
    readonly property string systemUptime: backend ? backend.systemUptime : "2 小时 45 分钟"

    // 5. 显示属性
    readonly property string currentResolution: backend ? backend.currentResolution : "1920x1080"
    readonly property var availableResolutions: backend ? backend.availableResolutions : ["3840x2160", "2560x1440", "1920x1080", "1280x720"]
    readonly property string displayConnector: backend ? backend.displayConnector : "eDP-1"
    readonly property int refreshRate: backend ? backend.refreshRate : 60
    readonly property var availableDisplayModes: backend ? backend.availableDisplayModes : []
    readonly property string persistedDisplayMode: backend ? backend.persistedDisplayMode : ""
    readonly property string displayBackend: backend ? backend.displayBackend : "preview"

    // 6. 外设与存储
    readonly property var storageDevices: backend ? backend.storageDevices : _simulatedStorageDevices
    readonly property var connectedInputDevices: backend ? backend.connectedInputDevices : _simulatedInputDevList
    readonly property bool bluetoothAvailable: backend ? backend.bluetoothAvailable : true
    readonly property var bluetoothDevices: backend ? backend.bluetoothDevices : []

    // 7. 个性化设置持久化
    property bool timeFormat24h: backend ? backend.timeFormat24h : true
    readonly property string timeZone: backend ? (backend.timeZone || "UTC") : "UTC"
    readonly property bool ntpEnabled: backend ? backend.ntpEnabled === true : false
    readonly property bool ntpSynchronized: backend ? backend.ntpSynchronized === true : false
    readonly property var availableTimeZones: backend ? backend.availableTimeZones : []
    property int screensaverTimeoutMinutes: backend ? backend.screensaverTimeoutMinutes : 15
    property bool showOverscanGuides: backend ? backend.showOverscanGuides : false
    property string themeMode: backend ? backend.themeMode : "light"
    property string language: backend ? backend.language : "zh_CN"
    property string motionSpeed: backend ? backend.motionSpeed : "normal"
    property bool showTopShelf: backend ? backend.showTopShelf : true
    property bool autoLoginEnabled: backend ? backend.autoLoginEnabled : true
    readonly property string wallpaperId: backend ? backend.wallpaperId : _simulatedWallpaperId
    readonly property string wallpaperDirectory: backend ? backend.wallpaperDirectory : ""
    readonly property var wallpaperCatalog: backend ? backend.wallpaperCatalog : _simulatedWallpaperCatalog
    readonly property var currentWallpaper: backend ? backend.currentWallpaper : _simulatedWallpaperCatalog[0]
    readonly property string wallpaperNotice: backend ? backend.wallpaperNotice : ""

    property string _simulatedWallpaperId: "default"
    readonly property var _simulatedWallpaperCatalog: [
        { id: "default", name: "默认条纹", kind: "default", source: "", thumbnail: "", topColor: "#F7F3EB", midColor: "#F1ECE2", bottomColor: "#EAE3D7", glowStart: "#14B47B55", glowEnd: "#0F77856F", stripes: true, isDark: false, luminance: 0.88, complexity: 0.05, format: "内置", sizeString: "", removable: false },
        { id: "preset:mist-sage", name: "青雾素笺", kind: "preset", source: "", thumbnail: "", topColor: "#F2F4F0", midColor: "#E9EDE6", bottomColor: "#DFE5DC", glowStart: "#1277856F", glowEnd: "#0CB4B8AA", stripes: true, isDark: false, luminance: 0.88, complexity: 0.05, format: "内置", sizeString: "", removable: false },
        { id: "preset:morning-linen", name: "晨光亚麻", kind: "preset", source: "", thumbnail: "", topColor: "#F8F5EE", midColor: "#F1ECE1", bottomColor: "#E7DFD0", glowStart: "#14C8AE86", glowEnd: "#0DA49E92", stripes: false, isDark: false, luminance: 0.88, complexity: 0.05, format: "内置", sizeString: "", removable: false },
        { id: "preset:cloud-slate", name: "云岚灰蓝", kind: "preset", source: "", thumbnail: "", topColor: "#F0F3F6", midColor: "#E6EBF0", bottomColor: "#DAE1E8", glowStart: "#128C9DAD", glowEnd: "#0EA7B3BE", stripes: true, isDark: false, luminance: 0.88, complexity: 0.05, format: "内置", sizeString: "", removable: false },
        { id: "preset:warm-sand", name: "暖砂微光", kind: "preset", source: "", thumbnail: "", topColor: "#F6F0EA", midColor: "#ECE3D9", bottomColor: "#E2D6C8", glowStart: "#14C29A7E", glowEnd: "#0EB5A495", stripes: false, isDark: false, luminance: 0.88, complexity: 0.05, format: "内置", sizeString: "", removable: false }
    ]

    // 8. 当前本地用户
    readonly property var currentUser: backend ? backend.currentUser : ({ id: "default", name: "本地用户", role: "admin", isCurrent: true })

    // 9. 系统自检与更新
    readonly property var systemHealth: backend ? backend.systemHealth : ({ audio: "正常", network: "正常", power: "正常", display: "正常", storage: "正常" })
    readonly property var diagnosticLogs: backend ? backend.diagnosticLogs : _simulatedLogs
    readonly property var updateInfo: backend ? backend.updateInfo : ({ hasUpdate: false, currentVersion: "", latestVersion: "", channel: "", serverStatus: "NativeSystemService 不可用", message: "无法检查系统更新" })

    // 业务信号
    signal systemVolumeChanged(int volume, bool isMuted)
    signal systemNetworkStatusChanged(bool connected, string netType, string netName, string ip)
    signal powerActionTriggered(string action)
    signal serviceError(string service, string errorMessage)
    signal serviceMessage(string category, string message)
    signal wifiScanFinished()
    signal wifiConnectResult(bool success, string message)
    signal networkDiagnosticFinished(bool passed, string report)
    signal diagnosticsChanged()
    signal updateInstallFinished(bool success, string message)
    signal pluginInstallProgress(string stage, int percent, string message)
    signal pluginInstallFinished(var result)
    signal pluginsChanged()

    function setTimeZone(timeZoneId) {
        if (!backend || typeof backend.setTimeZone !== "function")
            return { ok: false, message: "系统时间服务不可用" }
        return backend.setTimeZone(String(timeZoneId))
    }

    function setNtpEnabled(enabled) {
        if (!backend || typeof backend.setNtpEnabled !== "function")
            return { ok: false, message: "系统时间服务不可用" }
        return backend.setNtpEnabled(enabled === true)
    }

    // 音量调节调用
    function adjustVolume(delta) {
        if (backend) {
            backend.adjustVolume(delta)
            return
        }
        _simulatedMuted = false
        _simulatedVolume = Math.max(0, Math.min(100, _simulatedVolume + delta))
        systemVolumeChanged(_simulatedVolume, _simulatedMuted)
    }

    function setVolume(level) {
        if (backend) {
            backend.setVolume(level)
            return
        }
        _simulatedVolume = Math.max(0, Math.min(100, level))
        systemVolumeChanged(_simulatedVolume, _simulatedMuted)
    }

    function toggleMute() {
        if (backend) {
            backend.toggleMute()
            return
        }
        _simulatedMuted = !_simulatedMuted
        systemVolumeChanged(_simulatedVolume, _simulatedMuted)
    }

    function refreshVolume() {
        if (backend) {
            backend.refreshVolume()
        }
    }

    function setMicVolume(level) {
        if (backend) backend.setMicVolume(level)
        else _simulatedMicVolume = level
    }

    function toggleMicMute() {
        if (backend) backend.toggleMicMute()
        else _simulatedMicMuted = !_simulatedMicMuted
    }

    function setDefaultOutputDevice(deviceId) {
        if (backend) backend.setDefaultOutputDevice(deviceId)
    }

    function playTestSound() {
        if (backend) {
            backend.playTestSound()
        } else {
            serviceMessage("audio", "音频通道测试信号已输出：PipeWire 链路正常，主音量 " + volume + "%")
        }
    }

    // 网络刷新与 Wi-Fi 调用
    function refreshNetworkStatus() {
        if (backend) {
            backend.refreshNetworkStatus()
        }
    }

    function scanWifiNetworks() {
        if (backend) {
            backend.scanWifiNetworks()
        } else {
            wifiScanFinished()
        }
    }

    function connectWifi(ssid, password) {
        if (backend) {
            backend.connectWifi(ssid, password)
        } else {
            wifiConnectResult(false, "系统网络服务不可用")
        }
    }

    function setWirelessEnabled(enabled) {
        if (backend && typeof backend.setWirelessEnabled === "function") {
            backend.setWirelessEnabled(enabled === true)
        }
    }

    function disconnectWired() {
        if (backend && typeof backend.disconnectWired === "function") {
            backend.disconnectWired()
        }
    }

    function disconnectWifi() {
        if (backend && typeof backend.disconnectWifi === "function") {
            backend.disconnectWifi()
        }
    }

    function disconnectNetwork() {
        if (backend) {
            backend.disconnectNetwork()
        }
    }

    function runNetworkDiagnostic() {
        if (backend) {
            backend.runNetworkDiagnostic()
        } else {
            networkDiagnosticFinished(true, "网络连通性深度自检完成：本地网卡响应正常 · 往返延迟良好")
        }
    }

    function refreshAllStatus() {
        if (backend) {
            backend.refreshAllStatus()
        }
    }

    // 电源管理调用
    function requestPowerOff() {
        if (backend) {
            backend.requestPowerOff()
            return
        }
        console.log("[SystemService] 模拟环境：执行关机模拟 (PowerOff)")
        powerActionTriggered("poweroff")
    }

    function requestReboot() {
        if (backend) {
            backend.requestReboot()
            return
        }
        console.log("[SystemService] 模拟环境：执行重启模拟 (Reboot)")
        powerActionTriggered("reboot")
    }

    function requestSuspend() {
        if (backend) {
            backend.requestSuspend()
            return
        }
        console.log("[SystemService] 模拟环境：执行休眠待机模拟 (Suspend)")
        powerActionTriggered("suspend")
    }

    function applyPersistedDisplayResolution() {
        return backend ? backend.applyPersistedDisplayResolution() : false
    }

    function clearPersistedDisplayResolution() {
        if (backend) backend.clearPersistedDisplayResolution()
    }

    function setTestMockMode(enabled) {
        isTestMockMode = enabled
        if (backend) {
            backend.setTestMockMode(enabled)
        }
    }

    // 显示与待机调用
    function refreshDisplayInfo() {
        if (backend) backend.refreshDisplayInfo()
    }

    function setDisplayResolution(res) {
        if (backend) backend.setDisplayResolution(res)
    }

    function applyIdleTimeout(minutes) {
        // 优先走 C++ Q_PROPERTY setter：写入 settings.ini 并应用 xset DPMS；
        // 显式再调用一次 applyIdleTimeout，确保与当前值相同时也强制下发到 X11。
        if (backend) {
            var changed = backend.screensaverTimeoutMinutes !== minutes
            backend.screensaverTimeoutMinutes = minutes
            // setter 仅在值变化时下发 xset；与当前值相同时补发一次，保证立即生效
            if (!changed) backend.applyIdleTimeout(minutes)
        } else {
            screensaverTimeoutMinutes = minutes
        }
    }

    function setScreensaverTimeout(minutes) {
        applyIdleTimeout(minutes)
    }

    // 个性化设置写入 (QSettings 持久化)
    function setTimeFormat24h(enabled) {
        if (backend) backend.timeFormat24h = enabled
        else timeFormat24h = enabled
    }

    function setShowOverscanGuides(enabled) {
        if (backend) backend.showOverscanGuides = enabled
        else showOverscanGuides = enabled
    }

    function setMotionSpeed(speed) {
        if (backend) backend.motionSpeed = speed
        else motionSpeed = speed
    }

    function setThemeMode(mode) {
        if (backend) backend.themeMode = mode
        else themeMode = mode
    }

    function setLanguage(lang) {
        var normalized = String(lang || "").toLowerCase().indexOf("en") === 0 ? "en_US" : "zh_CN"
        if (backend) backend.language = normalized
        else language = normalized
    }

    function setShowTopShelf(enabled) {
        if (backend) backend.showTopShelf = enabled
        else showTopShelf = enabled
    }

    function setAutoLoginEnabled(enabled) {
        if (backend) backend.autoLoginEnabled = enabled
        else autoLoginEnabled = enabled
    }

    function setWallpaper(id) {
        if (backend) return backend.setWallpaper(String(id || "default"))
        _simulatedWallpaperId = String(id || "default")
        return true
    }

    function importWallpaper(sourcePath) {
        if (backend) return backend.importWallpaper(String(sourcePath || ""))
        return { ok: false, error: "当前预览环境不支持本地壁纸导入" }
    }

    function removeWallpaper(id) {
        if (backend) return backend.removeWallpaper(String(id || ""))
        return { ok: false, error: "当前预览环境不支持删除壁纸" }
    }

    function handleWallpaperLoadError(id) {
        if (backend) backend.handleWallpaperLoadError(String(id || ""))
        else _simulatedWallpaperId = "default"
    }

    function clearWallpaperNotice() {
        if (backend) backend.clearWallpaperNotice()
    }

    // 外设与存储调用
    function refreshPeripherals() {
        if (backend) backend.refreshPeripherals()
    }

    function ejectStorage(mountOrDev) {
        if (backend) return backend.ejectStorage(mountOrDev)
        serviceMessage("peripherals", "存储设备已安全卸载: " + mountOrDev)
        return true
    }

    function scanBluetoothDevices() {
        if (backend) backend.scanBluetoothDevices()
        else serviceMessage("bluetooth", "正在扫描周围蓝牙大屏外设与手柄...")
    }

    // 个性化持久化调用
    function saveSetting(key, val) {
        if (backend) backend.saveSetting(key, val)
    }

    function getSetting(key, defaultVal) {
        if (backend) return backend.getSetting(key, defaultVal)
        return defaultVal
    }

    function resetAllSettings() {
        if (backend) backend.resetAllSettings()
        else serviceMessage("settings", "系统个性化配置已成功重置为默认值")
    }

    function clearAppCache() {
        if (backend) backend.clearAppCache()
        else serviceMessage("privacy", "已清理临时应用缓存与历史数据")
    }

    function isAppAllowed(appId) {
        return backend ? backend.isAppAllowed(appId) : true
    }

    function canModifySetting(key) {
        return backend ? backend.canModifySetting(String(key)) : true
    }

    function canAccessContent(rating) {
        return backend ? backend.canAccessContent(String(rating)) : true
    }

    function settingsPath() {
        return backend ? backend.settingsPath() : ""
    }

    // 可选插件宿主桥（仅转发至 Rust aetheris-plugin-host）
    function installedPlugins() {
        return (backend && typeof backend.installedPlugins === "function")
               ? backend.installedPlugins() : []
    }

    function invokePluginAction(pluginId, action, payload) {
        if (backend && typeof backend.invokePluginAction === "function")
            return backend.invokePluginAction(String(pluginId || ""), String(action || ""), payload || ({}))
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginHostStatus() {
        if (backend && typeof backend.pluginHostStatus === "function")
            return backend.pluginHostStatus()
        return {
            host_api_version: 2,
            min_supported_api_version: 1,
            safe_mode: false,
            plugin_directory: "",
            runtime_directory: "",
            disk_usage_bytes: 0,
            total_installed: 0,
            enabled_count: 0,
            disabled_count: 0,
            legacy_count: 0,
            error_count: 0,
            deprecated_count: 0,
            pending_restart_count: 0,
            deprecation_policy: "仅当宿主连接可用时可读取真实状态。"
        }
    }

    function pluginPreflight(source) {
        if (backend && typeof backend.pluginPreflight === "function")
            return backend.pluginPreflight(String(source || ""))
        return { ok: false, code: "unavailable", message: "插件宿主不可用", issues: [{ code: "unavailable", message: "插件宿主不可用" }] }
    }

    function pluginInstallAsync(source, approve, enable, preserveConfig) {
        if (backend && typeof backend.pluginInstallAsync === "function") {
            backend.pluginInstallAsync(String(source || ""), approve === true, enable === true, preserveConfig !== false)
            return true
        }
        pluginInstallFinished({ ok: false, code: "unavailable", message: "插件宿主不可用" })
        return false
    }

    function pluginUninstall(pluginId, purgeData, cascadeDisable) {
        if (backend && typeof backend.pluginUninstall === "function")
            return backend.pluginUninstall(String(pluginId || ""), purgeData === true, cascadeDisable === true)
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginSetEnabled(pluginId, enabled, cascade) {
        if (backend && typeof backend.pluginSetEnabled === "function")
            return backend.pluginSetEnabled(String(pluginId || ""), enabled === true, cascade === true)
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginQuarantine(pluginId) {
        if (backend && typeof backend.pluginQuarantine === "function")
            return backend.pluginQuarantine(String(pluginId || ""))
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginDisableErrored() {
        if (backend && typeof backend.pluginDisableErrored === "function")
            return backend.pluginDisableErrored()
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginSetSafeMode(enabled) {
        if (backend && typeof backend.pluginSetSafeMode === "function")
            return backend.pluginSetSafeMode(enabled === true)
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginGetSettings(pluginId) {
        if (backend && typeof backend.pluginGetSettings === "function")
            return backend.pluginGetSettings(String(pluginId || ""))
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginSetConfig(pluginId, values) {
        if (backend && typeof backend.pluginSetConfig === "function")
            return backend.pluginSetConfig(String(pluginId || ""), values || ({}))
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginResetConfig(pluginId) {
        if (backend && typeof backend.pluginResetConfig === "function")
            return backend.pluginResetConfig(String(pluginId || ""))
        return { ok: false, code: "unavailable", message: "插件宿主不可用" }
    }

    function pluginEntrypoints(kind) {
        if (backend && typeof backend.pluginEntrypoints === "function")
            return backend.pluginEntrypoints(String(kind || ""))
        return []
    }

    function pluginBrowseLocal(path) {
        if (backend && typeof backend.pluginBrowseLocal === "function")
            return backend.pluginBrowseLocal(String(path || ""))
        return { ok: false, current_path: "", parent_path: null, roots: [], entries: [], error: "插件宿主不可用" }
    }

    // 系统更新与诊断调用
    function checkSystemUpdates() {
        if (!backend) return
        if (updateTaskId >= 0) return
        updateTaskId = TaskManager.begin("system.update.check", "检查系统更新", 40000)
        backend.checkSystemUpdates()
    }

    function installSystemUpdates() {
        if (!backend) return
        if (installTaskId >= 0) return
        installTaskId = TaskManager.begin("system.update.install", "安装系统更新", 900000)
        backend.installSystemUpdates()
    }

    function refreshDiagnostics() {
        if (!backend) return
        if (diagnosticsTaskId >= 0) return
        diagnosticsTaskId = TaskManager.begin("system.diagnostics", "系统诊断", 20000)
        backend.refreshDiagnostics()
    }

    // 内部模拟数据（仅保留无后台预览时的音频/外设占位，不包含伪造网络名称）
    property int _simulatedVolume: 65
    property bool _simulatedMuted: false
    property int _simulatedMicVolume: 80
    property bool _simulatedMicMuted: false

    property var _simulatedOutputDevices: [
        { id: "default_sink", name: "大屏 HDMI / 数字音频直通 (默认)", isDefault: true },
        { id: "analog_headphone", name: "3.5mm 立体声耳机 / 模拟输出", isDefault: false }
    ]
    property var _simulatedInputDevices: [
        { id: "default_source", name: "内置阵列麦克风 / USB 语音输入", isDefault: true }
    ]
    property var _simulatedStorageDevices: [
        { name: "nvme0n1p3", model: "KINGSTON SSD 1TB", size: "953.6G", mountpoint: "/", fstype: "ext4", isRemovable: false },
        { name: "sda1", model: "USB 移动大屏存储", size: "64.0G", mountpoint: "/run/media/user/USB_STORAGE", fstype: "ntfs", isRemovable: true }
    ]
    property var _simulatedInputDevList: [
        { name: "Shenzhen Yizhita MAD68 物理键盘", type: "物理键盘", icon: "keyboard", status: "已连接" },
        { name: "游戏鼠标", type: "鼠标/触控板", icon: "mouse", status: "已连接" },
        { name: "Xbox 无线控制器 / Linux 原生驱动", type: "游戏手柄", icon: "gamepad", status: "已就绪" },
        { name: "Aetheris 蓝牙语音大屏遥控器", type: "大屏遥控器", icon: "phone", status: "已配对" }
    ]
    property var _simulatedLogs: [
        "[系统自检] 当前为预览模式，未接入底层系统服务"
    ]

    onCurrentUserChanged: {
        var u = currentUser || {}
        FeatureStatus.set("users", u.id ? FeatureStatus.available : FeatureStatus.unavailable,
                          String(u.name || "") + (u.role ? " · " + u.role : ""))
    }

    property int updateTaskId: -1
    property int diagnosticsTaskId: -1
    property int installTaskId: -1

    onUpdateInfoChanged: {
        var info = updateInfo || {}
        var state = info.hasUpdate ? FeatureStatus.available : FeatureStatus.success
        if (String(info.serverStatus || "").indexOf("正在") >= 0) {
            state = FeatureStatus.busy
        } else if (updateTaskId >= 0) {
            var id = updateTaskId
            updateTaskId = -1
            if (String(info.serverStatus || "").indexOf("失败") >= 0
                    || String(info.serverStatus || "").indexOf("不可用") >= 0)
                TaskManager.fail(id, info.message || "系统更新检查失败")
            else
                TaskManager.finish(id, info.message || "检查完成")
        }
        FeatureStatus.set("update", state, info.message || "")
    }

    Component.onCompleted: {
        FeatureStatus.set("audio", backend ? FeatureStatus.available : FeatureStatus.unavailable, backend ? audioBackend : "C++ 系统服务不可用")
        FeatureStatus.set("network", backend ? (networkConnected ? FeatureStatus.available : FeatureStatus.unavailable) : FeatureStatus.unavailable, networkName)
        FeatureStatus.set("display", backend ? FeatureStatus.available : FeatureStatus.unavailable, currentResolution)
        FeatureStatus.set("power", (canPowerOff || canReboot || canSuspend) ? FeatureStatus.available : FeatureStatus.unavailable, "")
        FeatureStatus.set("bluetooth", bluetoothAvailable ? FeatureStatus.available : FeatureStatus.unavailable,
                          bluetoothAvailable ? "适配器就绪" : "未检测到蓝牙适配器")
    }

    // 监听 backend 信号
    property var _connections: Connections {
        target: systemService.backend
        function onVolumeChanged(vol, muted) {
            systemService.systemVolumeChanged(vol, muted)
        }
        function onNetworkStatusChanged(conn, type, name, ip) {
            systemService.systemNetworkStatusChanged(conn, type, name, ip)
        }
        function onPowerActionTriggered(act) {
            systemService.powerActionTriggered(act)
        }
        function onServiceError(srv, err) {
            FeatureStatus.set("system." + srv, FeatureStatus.failure, err)
            systemService.serviceError(srv, err)
        }
        function onServiceMessage(cat, msg) {
            FeatureStatus.set("system." + cat, FeatureStatus.success, msg)
            systemService.serviceMessage(cat, msg)
        }
        function onWifiScanFinished() {
            systemService.wifiScanFinished()
        }
        function onWifiConnectResult(ok, msg) {
            FeatureStatus.set("wifi", ok ? FeatureStatus.success : FeatureStatus.failure, msg)
            systemService.wifiConnectResult(ok, msg)
        }
        function onNetworkDiagnosticFinished(ok, rep) {
            FeatureStatus.set("network.diagnostic", ok ? FeatureStatus.success : FeatureStatus.failure, rep)
            systemService.networkDiagnosticFinished(ok, rep)
        }
        function onDiagnosticsChanged() {
            FeatureStatus.set("diagnostics", FeatureStatus.success, "诊断完成")
            if (systemService.diagnosticsTaskId >= 0) {
                var id = systemService.diagnosticsTaskId
                systemService.diagnosticsTaskId = -1
                TaskManager.finish(id, "诊断完成")
            }
            systemService.diagnosticsChanged()
        }
        function onUpdateInstallFinished(ok, msg) {
            FeatureStatus.set("update.install", ok ? FeatureStatus.success : FeatureStatus.failure, msg)
            if (systemService.installTaskId >= 0) {
                var id = systemService.installTaskId
                systemService.installTaskId = -1
                if (ok) TaskManager.finish(id, msg)
                else TaskManager.fail(id, msg)
            }
            systemService.updateInstallFinished(ok, msg)
        }
        function onPluginInstallProgress(stage, percent, message) {
            systemService.pluginInstallProgress(stage, percent, message)
        }
        function onPluginInstallFinished(result) {
            systemService.pluginInstallFinished(result)
        }
        function onPluginsChanged() {
            systemService.pluginsChanged()
        }
    }
}
