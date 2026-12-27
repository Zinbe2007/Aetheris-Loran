import QtQuick
import "../theme"
import "../components"
import "../services"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏系统设置中枢 (SettingsPage)
// =============================================================================
// 设计目标：
// 1. 面向 10-foot 客厅大屏的远距阅读与遥控器操作，采用大字号、宽行距、
//    明确焦点环与「分类 → 子菜单 → 设置项」三级导航结构，避免长列表堆叠；
// 2. 覆盖显示、音频、网络、外设存储、媒体应用、个性化与插件、系统维护七个维度；
// 3. 全部可交互项均与 NativeSystemService / NativeMediaEngine 联动，
//    设置结果写入 QSettings 或真实系统服务，避免“装饰性开关”；
// 4. 支持遥控器 / 手柄 / 键盘 / 鼠标四种输入方式，包含全屏选择器、确认框、
//    信息面板与大屏虚拟键盘；
// 5. 保留对外焦点上下文接口，确保从其他系统软件返回时可精准恢复操作位置。
// =============================================================================

FocusScope {
    id: settingsPage
    anchors.fill: parent

    required property Theme theme
    // 由 Main.qml 注入：页面内异步回调请求焦点时必须先通过统一仲裁，
    // 不能在系统菜单/身份门/输入面板打开时把焦点抢回来。
    property var focusManager: null

    function requestPageFocus(item) {
        if (!item) return false
        if (focusManager) return focusManager.requestPageFocus(item)
        item.forceActiveFocus()
        return true
    }

    property var currentTime: new Date()
    property var systemService: null
    property var appService: null
    property var mediaService: null
    property var inputService: null
    property var gamepadService: null
    property var inputModeController: null
    // 身份门打开前/自动化路径下 currentUser 可能尚未就绪，用它作为 WebDAV 隔离 profile 的兜底。
    property string profileIdHint: ""

    // -------------------------------------------------------------------------
    // 焦点与导航状态
    // -------------------------------------------------------------------------
    property int currentCategoryIndex: 0
    property int currentSubCategoryIndex: 0
    // 三级导航：分类 (categories) → 子菜单 (subcategories) → 设置项 (settings)
    property string activePane: "categories"
    readonly property bool isRightPanelFocused: activePane !== "categories"
    property int rightItemIndex: 0
    property bool _mockOverscan: false
    property int _mockScreensaver: 15
    property bool _mockHwdec: false
    property bool _mockResume: true

    readonly property bool isPageActive: visible &&
        (settingsPage.activeFocus || categoryColumn.activeFocus ||
         subCategoryColumn.activeFocus || rightContentPanel.activeFocus ||
         modalFocus.activeFocus || keyCaptureModalFocus.activeFocus)

    readonly property bool keyCaptureModalOpen: Boolean(inputControlLoader.item && inputControlLoader.item.captureModalOpen)
    property int keyCaptureConflictIndex: 0

    // 供 InputDevicesPanel / InputControlPanel 调用的最小宿主契约
    readonly property string currentCategoryId: (categories[currentCategoryIndex] && categories[currentCategoryIndex].id)
                                                ? String(categories[currentCategoryIndex].id) : ""
    readonly property var sidebarCategoryIndices: {
        var out = []
        for (var i = 0; i < categories.length; ++i) {
            if (categories[i].id !== "update")
                out.push(i)
        }
        return out
    }

    // 全局信号 (保持原有 Main.qml 接口契约)
    signal backRequested()
    signal powerDialogRequested()
    signal toastRequested(string msg)

    // 底部控制器提示栏：设置页与内部面板的真实操作。
    readonly property var actionBarActions: {
        if (localUpdatePickerLoader.active && localUpdatePickerLoader.item)
            return localUpdatePickerLoader.item.actionBarActions
        if (wallpaperPanelLoader.active && wallpaperPanelLoader.item)
            return wallpaperPanelLoader.item.actionBarActions
        if (webDavPanel.active)
            return webDavPanel.actionBarActions
        if (modalMode !== "" && modalMode !== undefined) {
            return [
                { id: "confirm", label: "确认", gamepad: "A", remote: "OK", enabled: true },
                { id: "back", label: "取消", gamepad: "B", remote: "BACK", enabled: true }
            ]
        }
        return [
        { id: "confirm", label: "选择 / 进入", enabled: true },
        { id: "back", label: "返回", enabled: true },
        { id: "prevTab", label: "上一分类", enabled: true },
        { id: "nextTab", label: "下一分类", enabled: true },
        { id: "multitask", label: "多任务", enabled: true }
        ]
    }

    property bool updateCheckPending: false
    property bool diagnosticsPending: false

    // 驱动/软件源管理后端：只读采集在 Shell，写操作在系统管理服务内授权执行。
    readonly property var systemAdmin: (typeof NativeSystemAdmin !== "undefined") ? NativeSystemAdmin : null
    // 本地更新后端：校验/快照/就地事务全部在纯 Rust 服务 aetheris-update 内执行。
    readonly property var updateService: (typeof NativeUpdateService !== "undefined") ? NativeUpdateService : null
    readonly property var updatePreflight: (updateService && updateService.preflight) ? updateService.preflight : ({})
    readonly property bool hasUpdatePreflight: Boolean(updatePreflight && (updatePreflight.package_path || updatePreflight.error_message))
    readonly property bool systemPanelActive: driverManagerPanel.active || repositoryManagerPanel.active || webDavPanel.active || noticesPanel.active || pluginManagerLoader.active || wallpaperPanelLoader.active || localUpdatePickerLoader.active
    readonly property bool isOwnerRole: true
    readonly property bool isManagerRole: true
    readonly property bool restrictedUser: false

    // 单用户模式：全部设置分类默认可用。
    readonly property var allowedCategoryIds: ["display","audio","network","peripherals","controls","apps","personalize","system","update"]

    function categoryAllowed(index) {
        var data = categories[index]
        if (!data) return false
        return allowedCategoryIds.indexOf(String(data.id)) >= 0
    }

    function firstAllowedCategory() {
        return 0
    }

    function stepAllowedCategory(direction) {
        var total = categories.length
        return (currentCategoryIndex + direction + total) % total
    }

    function requireAdult(actionLabel) {
        return true
    }

    // -------------------------------------------------------------------------
    // 可选插件宿主槽（业务逻辑全部在 Rust 插件宿主与独立插件内）
    // -------------------------------------------------------------------------
    property var installedPluginsList: []
    property var pluginHostStatus: ({ host_api_version: 2, min_supported_api_version: 1, safe_mode: false, total_installed: 0, enabled_count: 0, legacy_count: 0, error_count: 0, deprecated_count: 0 })
    property var pluginSettingsEntries: []

    function pluginSummaryLabel() {
        var total = Number(pluginHostStatus.total_installed || installedPluginsList.length || 0)
        var enabled = Number(pluginHostStatus.enabled_count || 0)
        var errs = Number(pluginHostStatus.error_count || 0) + Number(pluginHostStatus.deprecated_count || 0)
        if (pluginHostStatus.safe_mode === true)
            return "安全模式已开启 · " + total + " 个已安装"
        if (total === 0)
            return "尚未安装可选插件 · 兼容层 API v" + String(pluginHostStatus.host_api_version || 2)
        return "已安装 " + total + " 个 · 已启用 " + enabled + (errs > 0 ? (" · 异常 " + errs) : "")
    }

    function openWallpaperPanel() {
        wallpaperPanelLoader.active = true
        if (focusManager && wallpaperPanelLoader.item)
            focusManager.pushLayer(wallpaperPanelLoader.item)
    }

    function openPluginManager(openImportNow) {
        pluginManagerLoader.openImportImmediately = openImportNow === true
        pluginManagerLoader.active = true
        if (focusManager && pluginManagerLoader.item)
            focusManager.pushLayer(pluginManagerLoader.item)
    }

    function togglePluginSafeMode() {
        if (!systemService || typeof systemService.pluginSetSafeMode !== "function") return
        var next = !(pluginHostStatus.safe_mode === true)
        var res = systemService.pluginSetSafeMode(next)
        refreshOptionalPlugins()
        toastRequested(next ? "已开启插件安全模式（仅核心启动）" : "已关闭插件安全模式")
    }

    function disableAllErroredPlugins() {
        if (!systemService || typeof systemService.pluginDisableErrored !== "function") return
        var res = systemService.pluginDisableErrored()
        refreshOptionalPlugins()
        var cnt = (res && res.disabled) ? res.disabled.length : 0
        toastRequested(cnt > 0 ? ("已一键禁用并隔离 " + cnt + " 个异常插件") : "当前没有出错插件")
    }

    function activatePluginSettingsEntry(entry) {
        if (!entry || !entry.entrypoint || !systemService) return
        var resp = systemService.invokePluginAction(String(entry.plugin_id), String(entry.entrypoint.action || "describe"), {})
        if (resp && resp.ok === true) {
            toastRequested(String(entry.entrypoint.label || entry.plugin_name) + "：已执行")
        } else {
            openPluginManager(false)
        }
    }

    function refreshOptionalPlugins() {
        if (!systemService || typeof systemService.installedPlugins !== "function") {
            installedPluginsList = []
            pluginSettingsEntries = []
            return
        }
        if (typeof systemService.pluginHostStatus === "function")
            pluginHostStatus = systemService.pluginHostStatus() || pluginHostStatus
        if (typeof systemService.pluginEntrypoints === "function") {
            pluginSettingsEntries = systemService.pluginEntrypoints("settings_entry") || []
        }
        installedPluginsList = systemService.installedPlugins() || []
    }

    // -------------------------------------------------------------------------
    // 系统管理中心：驱动管理器 / 软件源管理器
    // -------------------------------------------------------------------------
    function canUseSystemAdmin() {
        if (!isManagerRole) {
            toastRequested("当前账户无权执行系统级驱动/软件源操作")
            return false
        }
        return true
    }

    function openDriverPanel() {
        if (!canUseSystemAdmin()) return
        driverManagerPanel.open()
        if (focusManager) focusManager.pushLayer(driverManagerPanel)
    }

    function openRepositoryPanel() {
        if (!canUseSystemAdmin()) return
        repositoryManagerPanel.open()
        if (focusManager) focusManager.pushLayer(repositoryManagerPanel)
    }

    // -------------------------------------------------------------------------
    // 网络存储 (WebDAV)：面板自身负责目录/传输/表单焦点，这里只做入口与路由。
    // -------------------------------------------------------------------------
    function openWebDavPanel() {
        if (!webDavPanel) {
            console.log("[WebDav] panel object missing")
            return
        }
        console.log("[WebDav] panel open requested, backend=" + (typeof NativeWebDav))
        webDavPanel.open()
        if (focusManager) focusManager.pushLayer(webDavPanel)
    }

    function openNoticesPanel(componentId) {
        if (!noticesPanel) return
        noticesPanel.open(String(componentId || ""))
        if (focusManager) focusManager.pushLayer(noticesPanel)
    }

    function openLocalUpdatePicker() {
        localUpdatePickerLoader.active = true
        if (focusManager && localUpdatePickerLoader.item)
            focusManager.pushLayer(localUpdatePickerLoader.item)
    }

    function updateCurrentVersion() {
        if (updateService && updateService.currentVersion && String(updateService.currentVersion).length > 0)
            return String(updateService.currentVersion)
        return (typeof AetherisVersion !== "undefined") ? String(AetherisVersion) : "1.0.0"
    }

    function formatUpdateBytes(bytes) {
        var n = Number(bytes || 0)
        if (n <= 0) return "—"
        if (n >= 1024 * 1024 * 1024) return (n / (1024 * 1024 * 1024)).toFixed(2) + " GiB"
        if (n >= 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + " MiB"
        if (n >= 1024) return (n / 1024).toFixed(1) + " KiB"
        return n + " B"
    }

    function updateJobStateLabel() {
        var st = updateService ? String(updateService.jobState || "idle") : "idle"
        if (st === "authorizing") return "等待管理员授权"
        if (st === "preflighting") return "正在复核更新包"
        if (st === "snapshotting") return "正在保存配置快照"
        if (st === "installing") return "正在就地升级"
        if (st === "succeeded") return (updateService && updateService.isNoopUpToDate) ? "已是当前版本" : "更新完成"
        if (st === "failed") return "更新失败"
        return "就绪"
    }

    function confirmStartLocalUpdate() {
        if (!updateService || !updatePreflight || !updatePreflight.ok) return
        var pkgPath = String(updatePreflight.package_path || "")
        if (pkgPath.length === 0) return
        var pkgName = String(updatePreflight.pkgname || "aetheris-loran")
        var curVer = String(updatePreflight.current_version || updateCurrentVersion())
        var nextVer = String(updatePreflight.candidate_version || "")
        var isDowngrade = updatePreflight.requires_downgrade_confirm === true
        var checksumNote = (updatePreflight.checksum && updatePreflight.checksum.status === "verified")
            ? "SHA-256 校验已通过。"
            : "该包未附带 .sha256 校验文件，请确认来源可信。"

        if (isDowngrade) {
            openConfirm(
                "确认降级安装",
                "检测到版本降级：" + pkgName + " " + curVer + " → " + nextVer + "。\n\n"
                + "降级可能导致部分新配置或数据格式不兼容。系统会保留全部用户资料、设置与插件，"
                + "但仍建议确认后再继续。\n" + checksumNote,
                "仍要降级",
                true,
                function() {
                    updateService.startLocalUpdate(pkgPath, true)
                }
            )
        } else {
            openConfirm(
                "确认本地更新",
                "即将就地更新 " + pkgName + "（" + curVer + " → " + nextVer + "）。\n"
                + "更新将保留全部个人资料、设置与插件。\n" + checksumNote,
                "开始更新",
                false,
                function() {
                    updateService.startLocalUpdate(pkgPath, false)
                }
            )
        }
    }

    function routeSystemPanel(action) {
        if (localUpdatePickerLoader.active && localUpdatePickerLoader.item) {
            localUpdatePickerLoader.item.handleGamepadAction(action)
            return true
        }
        if (wallpaperPanelLoader.active && wallpaperPanelLoader.item) {
            wallpaperPanelLoader.item.handleGamepadAction(action)
            return true
        }
        if (pluginManagerLoader.active && pluginManagerLoader.item) {
            pluginManagerLoader.item.handleGamepadAction(action)
            return true
        }
        if (noticesPanel.active) {
            noticesPanel.handleGamepadAction(action)
            return true
        }
        if (webDavPanel.active) {
            webDavPanel.handleGamepadAction(action)
            return true
        }
        if (driverManagerPanel.active) {
            driverManagerPanel.handleGamepadAction(action)
            return true
        }
        if (repositoryManagerPanel.active) {
            repositoryManagerPanel.handleGamepadAction(action)
            return true
        }
        return false
    }

    function closeSystemPanels() {
        // 关闭面板时必须同步弹出 FocusManager 层，否则 layers 残留会让
        // 窗口重新激活时把焦点交给一个已经不可见的面板。
        if (localUpdatePickerLoader.active && localUpdatePickerLoader.item && focusManager)
            focusManager.popLayer(localUpdatePickerLoader.item)
        localUpdatePickerLoader.active = false
        if (wallpaperPanelLoader.active && wallpaperPanelLoader.item && focusManager)
            focusManager.popLayer(wallpaperPanelLoader.item)
        wallpaperPanelLoader.active = false
        if (pluginManagerLoader.active && pluginManagerLoader.item && focusManager)
            focusManager.popLayer(pluginManagerLoader.item)
        pluginManagerLoader.active = false
        if (noticesPanel) noticesPanel.active = false
        if (webDavPanel) webDavPanel.active = false
        if (driverManagerPanel) driverManagerPanel.active = false
        if (repositoryManagerPanel) repositoryManagerPanel.active = false
        if (focusManager) {
            focusManager.popLayer(noticesPanel)
            focusManager.popLayer(webDavPanel)
            focusManager.popLayer(driverManagerPanel)
            focusManager.popLayer(repositoryManagerPanel)
        }
    }

    function handleSystemPanelBack() {
        if (localUpdatePickerLoader.active && localUpdatePickerLoader.item) {
            localUpdatePickerLoader.item.handleGamepadAction("back")
            return true
        }
        if (wallpaperPanelLoader.active && wallpaperPanelLoader.item) {
            wallpaperPanelLoader.item.handleGamepadAction("back")
            return true
        }
        if (pluginManagerLoader.active && pluginManagerLoader.item) {
            pluginManagerLoader.item.handleGamepadAction("back")
            return true
        }
        if (noticesPanel.active) {
            noticesPanel.handleBack()
            return true
        }
        if (webDavPanel.active) {
            webDavPanel.handleBack()
            return true
        }
        if (driverManagerPanel.active) {
            driverManagerPanel.handleGamepadAction("back")
            return true
        }
        if (repositoryManagerPanel.active) {
            repositoryManagerPanel.handleGamepadAction("back")
            return true
        }
        return false
    }

    function driverRecommendationCount() {
        if (!systemAdmin || !systemAdmin.devices) return 0
        var count = 0
        for (var i = 0; i < systemAdmin.devices.length; ++i) {
            var options = systemAdmin.devices[i].options || []
            for (var j = 0; j < options.length; ++j) {
                if (options[j] && options[j].recommended && !options[j].installed)
                    ++count
            }
        }
        return count
    }

    function currentMirrorHost() {
        if (!systemAdmin || !systemAdmin.mirrors) return "未检测"
        for (var i = 0; i < systemAdmin.mirrors.length; ++i) {
            if (systemAdmin.mirrors[i].active)
                return String(systemAdmin.mirrors[i].host || "未检测")
        }
        return systemAdmin.mirrors.length > 0
                ? String(systemAdmin.mirrors[0].host || "未检测") : "未检测"
    }

    function syncDatabaseNow() {
        if (!canUseSystemAdmin()) return
        if (!systemAdmin) {
            openInfo("软件源管理不可用", "系统管理服务未加载。", false)
            return
        }
        openConfirm("同步软件包数据库",
                    "将执行 pacman -Sy。若 pacman 正在运行或数据库被锁定，操作会被安全拒绝。",
                    "同步", false, function() {
                        systemAdmin.syncDatabases()
                        toastRequested("已提交数据库同步请求")
                    })
    }

    function beginAddRepository() {
        if (!canUseSystemAdmin()) return
        if (!systemAdmin) {
            openInfo("软件源管理不可用", "系统管理服务未加载。", false)
            return
        }
        openInput("第三方仓库名称", "只允许字母、数字、点、下划线与短横线", "", false, false,
                  function(name) {
            if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(name)) {
                openInfo("仓库名称无效", "名称必须以字母或数字开头，仅允许点、下划线、短横线。", false)
                return
            }
            openInput("第三方仓库地址", "例如 https://repo.example.com/$arch", "https://", false, false,
                      function(url) {
                if (!/^https?:\/\/[A-Za-z0-9._~%+\-]+(:[0-9]{1,5})?(\/[A-Za-z0-9._~%+\-\/$]*)?$/.test(url)) {
                    openInfo("仓库地址无效", "只接受 http(s) URL，不能包含空格或命令字符。", false)
                    return
                }
                openConfirm("信任第三方仓库",
                            "添加后 pacman 会信任该仓库的签名数据库。Aetheris 不会自动导入未知密钥；"
                            + "若仓库需要新密钥，请由管理员在系统终端手动确认指纹后再导入。",
                            "添加并信任", true, function() {
                    systemAdmin.addRepository(name, url, "Required DatabaseRequired", true)
                    toastRequested("已提交添加仓库请求")
                })
            })
        })
    }

    function restorePanelFocus() {
        Qt.callLater(function() {
            if (!settingsPage.visible) return
            if (localUpdatePickerLoader.active && localUpdatePickerLoader.item) localUpdatePickerLoader.item.forceActiveFocus()
            else if (wallpaperPanelLoader.active && wallpaperPanelLoader.item) wallpaperPanelLoader.item.forceActiveFocus()
            else if (noticesPanel.active) noticesPanel.forceActiveFocus()
            else if (webDavPanel.active) webDavPanel.forceActiveFocus()
            else if (driverManagerPanel.active) driverManagerPanel.forceActiveFocus()
            else if (repositoryManagerPanel.active) repositoryManagerPanel.forceActiveFocus()
            else if (activePane === "settings") requestPageFocus(rightContentPanel)
            else if (activePane === "subcategories") requestPageFocus(subCategoryColumn)
            else requestPageFocus(categoryColumn)
        })
    }
    signal textInputModeChanged(bool active)

    // -------------------------------------------------------------------------
    // 分类导航数据
    // -------------------------------------------------------------------------
    readonly property var categories: [
        {
            id: "display", title: "显示与画面", shortTitle: "显示与画面", icon: "display",
            desc: "分辨率、缩放与安全边界",
            heroDesc: "为大屏校准输出分辨率、界面缩放与安全边界，确保三米观看距离下画面完整、文字清晰",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
        {
            id: "audio", title: "声音与音频", shortTitle: "声音与音频", icon: "audio",
            desc: "扬声器、麦克风与音频链路",
            heroDesc: "管理 HDMI / 模拟输出、主音量、麦克风与音频测试链路，适配影音与语音遥控场景。",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
        {
            id: "network", title: "网络与连接", shortTitle: "网络与连接", icon: "ethernet",
            desc: "有线以太网、Wi-Fi 与连通诊断",
            heroDesc: "分别管理有线以太网与无线 Wi-Fi 连接，实时查看主连接状态与信号强度，或运行连通性诊断。",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
        {
            id: "peripherals", title: "外设与存储", shortTitle: "外设与存储", icon: "gamepad",
            desc: "输入设备、蓝牙与磁盘",
            heroDesc: "管理已连接的硬件输入设备、蓝牙外设与本地 / USB 存储。",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
        {
            id: "controls", title: "控制与按键", shortTitle: "控制与按键", icon: "sliders",
            desc: "语义动作、键位映射与策略",
            heroDesc: "统一管理手柄、遥控器与键鼠的语义动作映射、A/B 互换及应用级输入策略。",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
        {
            id: "apps", title: "应用与媒体", shortTitle: "应用与媒体", icon: "film",
            desc: "影视刮削、硬解与应用缓存",
            heroDesc: "配置媒体中心元数据源、播放器硬件加速与断点续播，并维护应用缓存与大屏性能。",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
        {
            id: "personalize", title: "个性化与插件", shortTitle: "个性化与插件", icon: "users",
            desc: "可选插件、时间格式与使用偏好",
            heroDesc: "管理按需安装的可选插件，并调整时间格式、语言与大屏使用习惯。",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
        {
            id: "system", title: "系统管理", shortTitle: "系统管理", icon: "settings",
            desc: "驱动、软件源、更新与电源",
            heroDesc: "查看真实硬件与系统状态，运行健康自检、检查更新、恢复默认设置或安全关闭终端。",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
        {
            id: "update", title: "更新", shortTitle: "更新", icon: "download",
            desc: "本地更新包就地升级",
            heroDesc: "选择本地构建包执行就地升级，保留全部个人资料、设置与插件。",
            accent: theme.accentWarm, accent2: theme.accentWarmSoft
        },
    ]

    // -------------------------------------------------------------------------
    // 二级菜单：每个分类下的设置分组
    // -------------------------------------------------------------------------
    readonly property var subCategories: [
        [
            { title: "画面输出", caption: "分辨率、显示接口与自适应缩放" },
            { title: "大屏适配", caption: "过扫描校准与 OLED 防烧屏" },
            { title: "渲染信息", caption: "图形管线与会话管理" }
        ],
        [
            { title: "扬声器输出", caption: "主音量、静音与输出设备" },
            { title: "麦克风与语音", caption: "拾音灵敏度与隐私保护" },
            { title: "音频链路", caption: "音频后端与采样参数" }
        ],
        [
            { title: "网络概览", caption: "有线与无线独立状态" },
            { title: "有线网络", caption: "以太网接口、速率与详情" },
            { title: "无线网络", caption: "Wi-Fi 开关与可用网络" }
        ],
        [
            { title: "输入设备", caption: "设备状态、活跃接管与光标策略" },
            { title: "蓝牙与遥控器", caption: "扫描、配对与设备状态" },
            { title: "存储设备", caption: "本地磁盘与 USB 移动存储" },
            { title: "席位与权限", caption: "udev 即插即用授权" }
        ],
        [
            { title: "手柄", caption: "手柄键位映射与 A/B 互换" },
            { title: "遥控器", caption: "遥控器语义动作映射" },
            { title: "键鼠", caption: "键盘与鼠标语义映射" },
            { title: "应用策略", caption: "按 app_id 直通与映射" }
        ],
        [
            { title: "媒体中心", caption: "刮削源、硬解与播放缓存" },
            { title: "应用管理", caption: "已安装应用与临时缓存" }
        ],
        [
            { title: "可选插件", caption: "按需安装的扩展能力与凭据" },
            { title: "时间与语言", caption: "时钟格式与界面语言" },
            { title: "使用习惯", caption: "操控方式与大屏偏好" }
        ],
        [
            { title: "系统概览", caption: "硬件信息与资源占用" },
            { title: "驱动管理", caption: "真实硬件、内核模块与受控安装" },
            { title: "软件源", caption: "仓库、镜像测速与签名状态" },
            { title: "更新与维护", caption: "版本检查、缓存与恢复" },
            { title: "系统健康", caption: "服务自检与诊断日志" },
            { title: "电源管理", caption: "重启、待机与安全关机" },
            { title: "关于", caption: "版本信息与构建技术栈" }
        ],
        [
            { title: "本地更新", caption: "选择本地构建包就地升级" }
        ],
    ]

    readonly property var currentSubCategories: subCategories[currentCategoryIndex] ? subCategories[currentCategoryIndex] : []
    readonly property int subCategoryCount: currentSubCategories.length
    readonly property string currentSubCategoryTitle: currentSubCategories[currentSubCategoryIndex]
        ? currentSubCategories[currentSubCategoryIndex].title : ""

    function subCategoryAllowed(index) {
        var cat = categories[currentCategoryIndex]
        if (!cat) return false
        if (cat.id === "audio") return index === 0 || isManagerRole
        return true
    }

    function firstAllowedSubCategory() {
        for (var i = 0; i < subCategoryCount; ++i) {
            if (subCategoryAllowed(i)) return i
        }
        return 0
    }

    function stepAllowedSubCategory(direction) {
        if (subCategoryCount === 0) return 0
        var idx = currentSubCategoryIndex
        for (var step = 0; step < subCategoryCount; ++step) {
            idx = (idx + direction + subCategoryCount) % subCategoryCount
            if (subCategoryAllowed(idx)) return idx
        }
        return currentSubCategoryIndex
    }

    readonly property color currentAccent: categories[currentCategoryIndex] ? categories[currentCategoryIndex].accent : theme.accentWarm
    readonly property color currentAccent2: categories[currentCategoryIndex] ? categories[currentCategoryIndex].accent2 : theme.accentWarmSoft

    // -------------------------------------------------------------------------
    // 媒体中心同源调色板 (Cinematic Palette)
    // -------------------------------------------------------------------------
    readonly property color bgBase: theme.paper             // 暖米白主背景
    readonly property color bgElevated: theme.paperElevated  // 抬升面板
    readonly property color surface: theme.paperCard         // 卡片表面
    readonly property color surfaceHover: theme.paperHover   // 卡片悬停
    readonly property color lineSubtle: theme.hairline       // 柔和分隔线
    readonly property color textPrimary: theme.ink           // 主文字
    readonly property color textSecondary: theme.inkSecondary
    readonly property color textMuted: theme.inkMuted
    readonly property color accent: theme.accentWarm         // 低饱和陶土强调
    readonly property color gold: theme.accentGold
    readonly property color progressBlue: theme.accentSage
    readonly property color focusWhite: theme.focusInk       // 焦点描边：暖墨
    readonly property color paperCard: theme.paperCard
    readonly property color paperElevated: theme.paperElevated
    readonly property color paperSunken: theme.paperSunken
    readonly property color focusSurface: theme.focusSurface
    readonly property color focusInk: theme.focusInk
    readonly property color accentWarm: theme.accentWarm
    readonly property color onMedia: theme.onMedia
    readonly property color inkFaint: theme.inkFaint
    readonly property color dangerSoft: theme.dangerSoft

    // 兼容 SystemService 下发的 Emoji 头像与外设图标，统一映射为线性图标
    readonly property var glyphAliases: ({
        "🖥️": "display", "🖥": "display", "▣": "display",
        "🔊": "audio", "🔉": "volume", "🔈": "volume", "🔇": "volume-off",
        "🌐": "globe", "🌍": "globe", "🌏": "globe",
        "📡": "wifi", "📶": "signal", "🔵": "bluetooth",
        "🔄": "refresh", "↻": "refresh", "↺": "restore",
        "🕕": "clock", "⏱": "timer", "📅": "calendar",
        "⏻": "power", "☾": "moon", "🚀": "rocket",
        "🗑": "trash", "🧹": "broom", "🧩": "apps",
        "⭐": "star", "▶": "play", "⏯": "play", "⏏": "eject",
        "🎮": "gamepad", "🎬": "film", "🎨": "palette",
        "🎚": "sliders", "🎛": "sliders", "🎙": "mic", "🎤": "mic",
        "🔔": "bell", "⚡": "bolt", "🛡": "shield", "📐": "overscan",
        "⇅": "resize-vertical", "⤢": "resize",
        "🐧": "terminal", "🩺": "health", "📜": "file", "📄": "file",
        "🧱": "layers", "🌌": "sparkle", "➕": "plus",
        "👤": "user", "👑": "crown", "🧸": "child",
        "👨‍👩‍👧‍👦": "users", "🏠": "home", "🏡": "home",
        "💾": "drive", "💽": "drive", "🗄": "drive",
        "⌨️": "keyboard", "🖱️": "mouse", "📱": "phone",
        "⚙": "settings", "⚙️": "settings", "•": "dot"
    })

    function resolveGlyph(value) {
        if (value === undefined || value === null || value === "") return "dot"
        var key = String(value)
        return glyphAliases[key] !== undefined ? glyphAliases[key] : key
    }

    // -------------------------------------------------------------------------
    // 大数据属性绑定 (全部来自 SystemService 真实系统状态)
    // -------------------------------------------------------------------------
    readonly property var currentUser: systemService ? systemService.currentUser : ({ name: "本地用户", role: "admin", avatar: "user" })
    readonly property var wifiNetworks: systemService ? systemService.wifiNetworks : []
    readonly property var inputDevices: systemService ? systemService.connectedInputDevices : []
    readonly property var displayInputDevices: {
        var result = []
        for (var i = 0; i < inputDevices.length; ++i) {
            var dev = inputDevices[i]
            var name = String(dev.name || "")
            var type = String(dev.type || "")
            if (type === "外设") continue
            if (name.indexOf("Power Button") >= 0 || name.indexOf("Lid Switch") >= 0 ||
                name.indexOf("Sleep Button") >= 0 || name.indexOf("Video Bus") >= 0) continue
            result.push(dev)
        }
        return result
    }
    readonly property var storageDevices: systemService ? systemService.storageDevices : []
    readonly property var bluetoothDevices: systemService ? systemService.bluetoothDevices : []
    readonly property bool bluetoothAvailable: systemService ? systemService.bluetoothAvailable : false
    readonly property var audioOutputs: systemService ? systemService.audioOutputDevices : []
    readonly property var systemHealth: systemService ? systemService.systemHealth : ({ audio: "正常", network: "正常", power: "正常", display: "正常", storage: "正常" })

    readonly property int currentVolume: systemService ? systemService.volume : 65
    readonly property bool isMuted: systemService ? systemService.isMuted : false
    readonly property int currentMicVolume: systemService ? systemService.micVolume : 80
    readonly property bool isMicMuted: systemService ? systemService.isMicMuted : false
    readonly property bool networkConnected: systemService ? systemService.networkConnected : false
    readonly property string networkName: systemService ? systemService.networkName : "未连接"
    readonly property string networkType: systemService ? systemService.networkType : "none"
    readonly property string primaryType: systemService ? String(systemService.primaryType || "none") : "none"
    readonly property string primaryState: systemService ? String(systemService.primaryState || "disconnected") : "disconnected"
    readonly property string wiredState: systemService ? String(systemService.wiredState || "unavailable") : "unavailable"
    readonly property string wirelessState: systemService ? String(systemService.wirelessState || "unavailable") : "unavailable"
    readonly property bool hasWired: systemService ? systemService.hasWired === true : false
    readonly property bool hasWireless: systemService ? systemService.hasWireless === true : false
    readonly property bool wirelessEnabled: systemService ? systemService.wirelessEnabled === true : false
    readonly property bool dualConnected: systemService ? systemService.dualConnected === true : false
    readonly property string networkSsid: systemService ? String(systemService.ssid || "") : ""
    readonly property int networkSignalStrength: systemService ? Number(systemService.signalStrength || 0) : 0
    readonly property var wiredInfo: systemService && systemService.wiredDetails ? systemService.wiredDetails : ({})
    readonly property var wirelessInfo: systemService && systemService.wirelessDetails ? systemService.wirelessDetails : ({})
    readonly property string ipAddress: systemService ? systemService.ipAddress : "--"
    readonly property bool isWifiScanning: systemService ? systemService.isWifiScanning : false

    onWifiNetworksChanged: {
        if (currentCategoryId === "network") Qt.callLater(clampRightIndex)
    }
    onHasWirelessChanged: {
        if (currentCategoryId === "network") Qt.callLater(clampRightIndex)
    }
    onWirelessEnabledChanged: {
        if (currentCategoryId === "network") Qt.callLater(clampRightIndex)
    }
    onWiredStateChanged: {
        if (currentCategoryId === "network") Qt.callLater(clampRightIndex)
    }
    onWirelessStateChanged: {
        if (currentCategoryId === "network") Qt.callLater(clampRightIndex)
    }

    readonly property bool showOverscanGuides: systemService ? systemService.showOverscanGuides : _mockOverscan
    readonly property int screensaverMinutes: systemService ? systemService.screensaverTimeoutMinutes : _mockScreensaver
    readonly property bool timeFormat24h: systemService ? systemService.timeFormat24h : true
    readonly property bool hwdecEnabled: (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine)
        ? NativeMediaEngine.hwdecEnabled : _mockHwdec
    readonly property bool resumeEnabled: (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine)
        ? NativeMediaEngine.resumeEnabled : _mockResume

    // -------------------------------------------------------------------------
    // 全屏模态层状态
    // -------------------------------------------------------------------------
    property string modalMode: ""                 // "" | "choice" | "confirm" | "input" | "info"
    property string modalTitle: ""
    property string modalSubtitle: ""

    property var choiceOptions: []
    property int choiceIndex: 0
    property var choiceApply: null

    property string confirmMessage: ""
    property string confirmLabel: "确认"
    property bool confirmDanger: false
    property int confirmIndex: 0
    property var confirmApply: null

    property string inputTitle: ""
    property string inputHint: ""
    property string inputValue: ""
    property bool inputMasked: false
    property bool inputAllowEmpty: true
    property var inputApply: null
    property bool inputPanelClosing: false

    property string infoTitle: ""
    property string infoMessage: ""
    property bool infoMonospace: false

    // 分类切换时复位到该分类的第一个子菜单
    onCurrentCategoryIndexChanged: {
        currentSubCategoryIndex = firstAllowedSubCategory()
        rightItemIndex = 0
        if (rightFlickable) {
            rightFlickable.contentY = 0
        }
        if (currentCategoryId === "network" && hasWireless && wirelessEnabled && wifiNetworks.length === 0 && systemService && !isWifiScanning) {
            systemService.scanWifiNetworks()
        }
        if (currentCategoryId === "peripherals" && systemService) {
            systemService.refreshPeripherals()
        }
        if (currentCategoryId === "controls" && gamepadService && typeof gamepadService.refreshControlConfig === "function") {
            gamepadService.refreshControlConfig()
        }
        Qt.callLater(ensureCategoryVisible)
        Qt.callLater(ensureSubCategoryVisible)
    }

    // 子菜单切换时复位设置项焦点与滚动
    onCurrentSubCategoryIndexChanged: {
        if (currentCategoryId === "system" && (currentSubCategoryIndex === 1 || currentSubCategoryIndex === 2)
                && systemAdmin)
            systemAdmin.refresh()
        rightItemIndex = 0
        if (rightFlickable) {
            rightFlickable.contentY = 0
        }
        Qt.callLater(ensureSubCategoryVisible)
    }

    function ensureSubCategoryVisible() {
        if (!subCategoryFlickable || !subCategoryColumnContent) return
        var target = null
        var kids = subCategoryColumnContent.children
        for (var i = 0; i < kids.length; ++i) {
            if (kids[i].subCategoryIndex === currentSubCategoryIndex) {
                target = kids[i]
                break
            }
        }
        if (!target) return

        var viewTop = subCategoryFlickable.contentY
        var viewBottom = viewTop + subCategoryFlickable.height
        var pad = Math.round(8 * theme.uiScale)
        if (target.y < viewTop + pad) {
            subCategoryFlickable.contentY = Math.max(0, target.y - pad)
        } else if (target.y + target.height > viewBottom - pad) {
            var maxScroll = Math.max(0, subCategoryFlickable.contentHeight - subCategoryFlickable.height)
            subCategoryFlickable.contentY = Math.min(maxScroll, target.y + target.height - subCategoryFlickable.height + pad)
        }
    }

    function ensureCategoryVisible() {
        if (!categoryFlickable || !categoryColumnContent) return
        var target = null
        var kids = categoryColumnContent.children
        for (var i = 0; i < kids.length; ++i) {
            if (kids[i].categoryIndex === currentCategoryIndex) {
                target = kids[i]
                break
            }
        }
        if (!target) return

        var viewTop = categoryFlickable.contentY
        var viewBottom = viewTop + categoryFlickable.height
        var pad = Math.round(8 * theme.uiScale)
        if (target.y < viewTop + pad) {
            categoryFlickable.contentY = Math.max(0, target.y - pad)
        } else if (target.y + target.height > viewBottom - pad) {
            var maxScroll = Math.max(0, categoryFlickable.contentHeight - categoryFlickable.height)
            categoryFlickable.contentY = Math.min(maxScroll, target.y + target.height - categoryFlickable.height + pad)
        }
    }

    onModalModeChanged: {
        settingsPage.textInputModeChanged(modalMode === "input")
        if (modalMode !== "") {
            Qt.callLater(function() { modalFocus.forceActiveFocus() })
        }
    }

    // 从设置页被全局 Home / Y / Guide 键切走时，确保模态层与输入法状态被清理
    onKeyCaptureModalOpenChanged: {
        if (keyCaptureModalOpen) {
            keyCaptureConflictIndex = 0
            Qt.callLater(function() { keyCaptureModalFocus.forceActiveFocus() })
        }
    }

    onVisibleChanged: {
        if (visible) {
            refreshOptionalPlugins()
        }
        if (!visible && modalMode !== "") {
            closeModal()
        }
        if (!visible && inputControlLoader.item && inputControlLoader.item.captureModalOpen) {
            inputControlLoader.item.cancelCapture()
        }
        if (!visible) {
            if (driverManagerPanel) driverManagerPanel.active = false
            if (repositoryManagerPanel) repositoryManagerPanel.active = false
            if (wallpaperPanelLoader) wallpaperPanelLoader.active = false
            if (pluginManagerLoader) pluginManagerLoader.active = false
            if (localUpdatePickerLoader) localUpdatePickerLoader.active = false
        }
        if (visible && !categoryAllowed(currentCategoryIndex))
            selectCategory(firstAllowedCategory())
        if (visible && updateService && typeof updateService.refreshVersion === "function")
            updateService.refreshVersion()
    }

    // =========================================================================
    // 焦点上下文捕获 / 恢复 (供 Main.qml 外部应用返回时精准还原)
    // =========================================================================
    function captureFocusContext() {
        return {
            categoryIndex: currentCategoryIndex,
            subCategoryIndex: currentSubCategoryIndex,
            pane: activePane,
            isRightFocused: isRightPanelFocused,
            itemIndex: rightItemIndex,
            modalMode: modalMode
        }
    }

    function restoreFocusContext(ctx) {
        // 页面内嵌面板仍是视觉/输入最上层时，窗口重新激活必须回到面板，
        // 而不是设置页右栏（否则面板可见但键盘/遥控器失效）。
        if (localUpdatePickerLoader.active && localUpdatePickerLoader.item) { localUpdatePickerLoader.item.forceActiveFocus(); return }
        if (wallpaperPanelLoader.active && wallpaperPanelLoader.item) { wallpaperPanelLoader.item.forceActiveFocus(); return }
        if (pluginManagerLoader.active && pluginManagerLoader.item) { pluginManagerLoader.item.forceActiveFocus(); return }
        if (webDavPanel.active) { webDavPanel.forceActiveFocus(); return }
        if (noticesPanel.active) { noticesPanel.forceActiveFocus(); return }
        if (driverManagerPanel.active) { driverManagerPanel.forceActiveFocus(); return }
        if (repositoryManagerPanel.active) { repositoryManagerPanel.forceActiveFocus(); return }
        if (!ctx) {
            focusCategoryList()
            return
        }
        // 若页面 Modal 仍处于打开状态（例如外部应用回调期间），优先恢复 Modal 焦点
        if (modalMode !== "" && ctx.modalMode === modalMode) {
            modalFocus.forceActiveFocus()
            if (modalMode === "input" && inputField)
                Qt.callLater(function() { inputField.forceActiveFocus() })
            return
        }
        if (typeof ctx.categoryIndex === "number" && ctx.categoryIndex >= 0 && ctx.categoryIndex < categories.length) {
            selectCategory(ctx.categoryIndex)
        }
        if (typeof ctx.subCategoryIndex === "number") {
            selectSubCategory(ctx.subCategoryIndex)
        }
        if (typeof ctx.itemIndex === "number") {
            rightItemIndex = Math.max(0, ctx.itemIndex)
        }
        var rowCount = clampRightIndex()

        var pane = ctx.pane
        if (pane !== "categories" && pane !== "subcategories" && pane !== "settings")
            pane = ctx.isRightFocused ? "settings" : "categories"
        if (pane === "settings" && rowCount === 0)
            pane = subCategoryCount > 0 ? "subcategories" : "categories"
        if (pane === "subcategories" && subCategoryCount === 0)
            pane = "categories"

        if (pane === "settings") {
            focusSettings()
        } else if (pane === "subcategories") {
            focusSubCategories()
        } else {
            focusCategoryList()
        }
    }

    function focusDefaultFocus() {
        // 只恢复焦点，不重置当前分类/子分类/右栏位置。
        if (activePane === "settings") focusSettings()
        else if (activePane === "subcategories") focusSubCategories()
        else focusCategoryList()
    }

    // =========================================================================
    // 设置项枚举与焦点调度
    // =========================================================================
    function activePanelItem() {
        if (currentCategoryId === "display") return displayPanel
        if (currentCategoryId === "audio") return audioPanel
        if (currentCategoryId === "network") return networkPanel
        if (currentCategoryId === "peripherals") return peripheralsPanel
        if (currentCategoryId === "controls") return controlsPanel
        if (currentCategoryId === "apps") return appsPanel
        if (currentCategoryId === "personalize") return personalizePanel
        if (currentCategoryId === "system") return systemPanel
        if (currentCategoryId === "update") return updatePanel
        return null
    }

    function collectNavRows() {
        var panel = activePanelItem()
        if (!panel) return []

        var rows = []
        function visit(item) {
            if (!item || !item.children) return
            var kids = item.children
            for (var i = 0; i < kids.length; ++i) {
                var child = kids[i]
                if (!child) continue
                // 隐藏的二级菜单分组不参与焦点枚举
                if (!child.visible) continue
                if (child.isSettingRow === true) {
                    if (child.enabled && child.navEnabled) {
                        rows.push(child)
                    }
                } else if (child.children && child.children.length > 0) {
                    visit(child)
                }
            }
        }
        visit(panel)

        // 同一 Column 中可能因响应式布局产生多层嵌套，统一按屏幕纵坐标排序
        rows.sort(function(a, b) {
            return a.mapToItem(panel, 0, 0).y - b.mapToItem(panel, 0, 0).y
        })
        return rows
    }

    function clampRightIndex() {
        var count = collectNavRows().length
        if (count === 0) {
            rightItemIndex = 0
            return 0
        }
        if (rightItemIndex < 0) rightItemIndex = 0
        if (rightItemIndex >= count) rightItemIndex = count - 1
        return count
    }

    function getMaxRightItems() {
        return collectNavRows().length
    }

    function rowIsFocused(row) {
        if (modalMode !== "" || activePane !== "settings") return false
        var rows = collectNavRows()
        if (rows.length === 0) return false
        var idx = Math.max(0, Math.min(rightItemIndex, rows.length - 1))
        return rows[idx] === row
    }

    function focusCategoryList() {
        activePane = "categories"
        requestPageFocus(categoryColumn)
        Qt.callLater(ensureCategoryVisible)
    }

    function focusSubCategories() {
        if (modalMode !== "") return
        if (subCategoryCount === 0) {
            focusCategoryList()
            return
        }
        activePane = "subcategories"
        requestPageFocus(subCategoryColumn)
        Qt.callLater(ensureSubCategoryVisible)
    }

    function focusSettings() {
        if (modalMode !== "") return
        var count = clampRightIndex()
        if (count === 0) {
            // 当前分组没有可交互设置项：焦点停在子菜单/分类，避免落入空面板
            if (subCategoryCount > 0) focusSubCategories()
            else focusCategoryList()
            return
        }
        activePane = "settings"
        requestPageFocus(rightContentPanel)
        Qt.callLater(ensureRightItemVisible)
    }

    // 保持 Main.qml 外部调用的原有接口：优先恢复到当前二级菜单，
    // 若当前仍在分类栏则先进入子菜单。
    function focusRightPanel() {
        if (activePane === "categories") focusSubCategories()
        else if (activePane === "subcategories") focusSubCategories()
        else focusSettings()
    }

    function focusRow(row) {
        activePane = "settings"
        var rows = collectNavRows()
        var idx = rows.indexOf(row)
        if (idx >= 0) rightItemIndex = idx
        requestPageFocus(rightContentPanel)
        if (idx >= 0) {
            Qt.callLater(ensureRightItemVisible)
        }
    }

    function activateRow(row) {
        focusRow(row)
        row.triggerActivate()
    }

    function selectCategory(idx) {
        if (idx < 0 || idx >= categories.length) return
        if (!categoryAllowed(idx)) return
        currentCategoryIndex = idx
        currentSubCategoryIndex = 0
        rightItemIndex = 0
        if (rightFlickable) rightFlickable.contentY = 0
    }

    function selectCategoryById(catId) {
        for (var i = 0; i < categories.length; ++i) {
            if (categories[i].id === catId) {
                selectCategory(i)
                return true
            }
        }
        return false
    }

    function selectSubCategory(idx) {
        if (idx < 0 || idx >= subCategoryCount) return
        if (!subCategoryAllowed(idx)) return
        currentSubCategoryIndex = idx
        rightItemIndex = 0
        if (rightFlickable) rightFlickable.contentY = 0
    }

    function previousCategory() {
        if (modalMode !== "") return
        selectCategory(stepAllowedCategory(-1))
    }

    function nextCategory() {
        if (modalMode !== "") return
        selectCategory(stepAllowedCategory(1))
    }

    function navigateCategoryUp() { previousCategory() }
    function navigateCategoryDown() { nextCategory() }

    function navigateSubCategoryUp() {
        if (subCategoryCount === 0) return
        selectSubCategory(stepAllowedSubCategory(-1))
    }

    function navigateSubCategoryDown() {
        if (subCategoryCount === 0) return
        selectSubCategory(stepAllowedSubCategory(1))
    }

    function navigateRightUp() {
        var count = clampRightIndex()
        if (count === 0) return
        rightItemIndex = (rightItemIndex - 1 + count) % count
        ensureRightItemVisible()
    }

    function navigateRightDown() {
        var count = clampRightIndex()
        if (count === 0) return
        rightItemIndex = (rightItemIndex + 1) % count
        ensureRightItemVisible()
    }

    function ensureRightItemVisible() {
        var rows = collectNavRows()
        if (rows.length === 0 || !rightFlickable) return
        var idx = Math.max(0, Math.min(rightItemIndex, rows.length - 1))
        var row = rows[idx]
        var pos = row.mapToItem(currentCategoryContainer, 0, 0)
        var top = pos.y
        var bottom = top + row.height
        var viewTop = rightFlickable.contentY
        var viewHeight = rightFlickable.height
        var pad = Math.round(18 * theme.uiScale)

        if (top < viewTop + pad) {
            rightFlickable.contentY = Math.max(0, top - pad)
        } else if (bottom > viewTop + viewHeight - pad) {
            var maxScroll = Math.max(0, rightFlickable.contentHeight - viewHeight)
            rightFlickable.contentY = Math.min(maxScroll, bottom - viewHeight + pad)
        }
    }

    function activateRightItem() {
        var rows = collectNavRows()
        if (rows.length === 0) return
        var idx = Math.max(0, Math.min(rightItemIndex, rows.length - 1))
        rows[idx].triggerActivate()
    }

    // =========================================================================
    // 遥控器 / 手柄 / 键盘输入分发
    // =========================================================================
    function handleDpadUp() {
        if (keyCaptureModalOpen) return
        if (modalMode !== "") { modalUp(); return }
        if (activePane === "settings") navigateRightUp()
        else if (activePane === "subcategories") navigateSubCategoryUp()
        else navigateCategoryUp()
    }

    function handleDpadDown() {
        if (keyCaptureModalOpen) return
        if (modalMode !== "") { modalDown(); return }
        if (activePane === "settings") navigateRightDown()
        else if (activePane === "subcategories") navigateSubCategoryDown()
        else navigateCategoryDown()
    }

    function handleDpadLeft() {
        if (keyCaptureModalOpen) {
            if (inputControlLoader.item && inputControlLoader.item.conflictKey !== "")
                keyCaptureConflictIndex = (keyCaptureConflictIndex + 1) % 2
            return
        }
        if (modalMode !== "") { modalLeft(); return }
        if (activePane === "settings") {
            var rows = collectNavRows()
            if (rows.length > 0) {
                var idx = Math.max(0, Math.min(rightItemIndex, rows.length - 1))
                if (rows[idx].triggerLeft()) return
            }
            focusSubCategories()
        } else if (activePane === "subcategories") {
            focusCategoryList()
        }
    }

    function handleDpadRight() {
        if (keyCaptureModalOpen) {
            if (inputControlLoader.item && inputControlLoader.item.conflictKey !== "")
                keyCaptureConflictIndex = (keyCaptureConflictIndex + 1) % 2
            return
        }
        if (modalMode !== "") { modalRight(); return }
        if (activePane === "categories") {
            focusSubCategories()
            return
        }
        if (activePane === "subcategories") {
            focusSettings()
            return
        }
        var rows = collectNavRows()
        if (rows.length > 0) {
            var idx = Math.max(0, Math.min(rightItemIndex, rows.length - 1))
            rows[idx].triggerRight()
        }
    }

    function handleButtonA() {
        if (keyCaptureModalOpen && inputControlLoader.item) {
            if (inputControlLoader.item.conflictKey !== "") {
                if (keyCaptureConflictIndex === 0) inputControlLoader.item.confirmOverwriteConflict()
                else inputControlLoader.item.dismissConflict()
            } else {
                inputControlLoader.item.cancelCapture()
            }
            return
        }
        if (modalMode !== "") { modalActivate(); return }
        if (activePane === "categories") {
            focusSubCategories()
        } else if (activePane === "subcategories") {
            focusSettings()
        } else {
            activateRightItem()
        }
    }

    // 手柄 / 遥控器 B 键的统一返回层级：录制弹窗 → 模态层 → 设置项 → 子菜单 → 分类 → 来源视图
    function handleBack() {
        if (keyCaptureModalOpen && inputControlLoader.item) {
            if (inputControlLoader.item.conflictKey !== "") inputControlLoader.item.dismissConflict()
            else inputControlLoader.item.cancelCapture()
            return
        }
        if (modalMode !== "") {
            closeModal()
        } else if (activePane === "settings") {
            focusSubCategories()
        } else if (activePane === "subcategories") {
            focusCategoryList()
        } else {
            backRequested()
        }
    }

    // 全局返回统一由 Main.handleGlobalBack → settingsPage.handleBack 路由

    // =========================================================================
    // 模态层：选择器 / 确认框 / 输入面板 / 信息面板
    // =========================================================================
    function normalizeOptions(options) {
        var result = []
        for (var i = 0; i < options.length; ++i) {
            var opt = options[i]
            if (typeof opt === "string" || typeof opt === "number") {
                result.push({ label: String(opt), description: "", value: opt, icon: "" })
            } else {
                result.push({
                    label: opt.label !== undefined ? opt.label : String(opt.value),
                    description: opt.description !== undefined ? opt.description : "",
                    value: opt.value !== undefined ? opt.value : opt.label,
                    icon: opt.icon !== undefined ? opt.icon : ""
                })
            }
        }
        return result
    }

    function openChoice(title, subtitle, options, selectedIndex, applyCallback) {
        modalMode = ""
        modalTitle = title
        modalSubtitle = subtitle || ""
        choiceOptions = normalizeOptions(options || [])
        choiceIndex = Math.max(0, Math.min(selectedIndex || 0, choiceOptions.length - 1))
        choiceApply = applyCallback || null
        modalMode = "choice"
        Qt.callLater(positionChoiceList)
    }

    function positionChoiceList() {
        if (choiceList) {
            choiceList.positionViewAtIndex(choiceIndex, ListView.Contain)
        }
    }

    function openConfirm(title, message, label, danger, applyCallback) {
        modalMode = ""
        modalTitle = title
        confirmMessage = message
        confirmLabel = label || "确认"
        confirmDanger = danger === true
        confirmIndex = 0
        confirmApply = applyCallback || null
        modalMode = "confirm"
    }

    function openInput(title, hint, initialValue, masked, allowEmpty, applyCallback) {
        modalMode = ""
        inputTitle = title
        inputHint = hint || ""
        inputValue = initialValue || ""
        inputMasked = masked === true
        inputAllowEmpty = allowEmpty === true
        inputApply = applyCallback || null
        modalMode = "input"
        Qt.callLater(function() {
            if (settingsPage.modalMode !== "input") return
            inputField.text = settingsPage.inputValue
            inputField.cursorPosition = inputField.text.length
            modalFocus.forceActiveFocus()
            settingsPage.openInputPanel(true)
        })
    }

    // 统一调用 Aetheris 大屏输入面板；showKeyboard=false 时只显示候选与组合文本。
    function openInputPanel(showKeyboard, key, text, modifiers, autoRepeat) {
        if (!inputService || !inputField) {
            if (inputField) inputField.forceActiveFocus()
            return false
        }
        if (inputService.isOpen())
            return true

        settingsPage.textInputModeChanged(true)
        var opened = inputService.requestInput(inputField, {
            title: settingsPage.inputTitle,
            hint: settingsPage.inputHint,
            tone: "paper",
            masked: settingsPage.inputMasked,
            allowEmpty: settingsPage.inputAllowEmpty,
            showKeyboard: showKeyboard !== false,
            accepted: function() { settingsPage.confirmInputValue() },
            canceled: function() { settingsPage.closeModal() }
        })
        if (opened && key !== undefined)
            inputService.forwardKey(key, text, modifiers, autoRepeat)
        return opened
    }

    function openInfo(title, message, monospace) {
        modalMode = ""
        modalTitle = title
        infoMessage = message || ""
        infoMonospace = monospace === true
        modalMode = "info"
    }

    function closeModal() {
        if (modalMode === "input") {
            settingsPage.textInputModeChanged(false)
            if (inputService && inputService.isOpen() && !inputPanelClosing) {
                inputPanelClosing = true
                inputService.close(false)
                inputPanelClosing = false
                return
            }
        }
        modalMode = ""
        choiceApply = null
        confirmApply = null
        inputApply = null
        Qt.callLater(function() {
            if (!settingsPage.visible || settingsPage.modalMode !== "") return
            if (activePane === "settings") requestPageFocus(rightContentPanel)
            else if (activePane === "subcategories") requestPageFocus(subCategoryColumn)
            else requestPageFocus(categoryColumn)
        })
    }

    function modalUp() {
        if (modalMode === "choice") {
            if (choiceOptions.length === 0) return
            choiceIndex = (choiceIndex - 1 + choiceOptions.length) % choiceOptions.length
            positionChoiceList()
        } else if (modalMode === "confirm") {
            confirmIndex = 0
        } else if (modalMode === "input") {
            settingsPage.openInputPanel(true)
        } else if (modalMode === "info") {
            infoFlick.contentY = Math.max(0, infoFlick.contentY - Math.round(70 * theme.uiScale))
        }
    }

    function modalDown() {
        if (modalMode === "choice") {
            if (choiceOptions.length === 0) return
            choiceIndex = (choiceIndex + 1) % choiceOptions.length
            positionChoiceList()
        } else if (modalMode === "confirm") {
            confirmIndex = 1
        } else if (modalMode === "input") {
            settingsPage.openInputPanel(true)
        } else if (modalMode === "info") {
            var maxY = Math.max(0, infoFlick.contentHeight - infoFlick.height)
            infoFlick.contentY = Math.min(maxY, infoFlick.contentY + Math.round(70 * theme.uiScale))
        }
    }

    function modalLeft() {
        if (modalMode === "confirm") {
            confirmIndex = 0
        } else if (modalMode === "input") {
            settingsPage.openInputPanel(true)
        } else if (modalMode === "info") {
            infoFlick.contentY = Math.max(0, infoFlick.contentY - Math.round(70 * theme.uiScale))
        }
    }

    function modalRight() {
        if (modalMode === "confirm") {
            confirmIndex = 1
        } else if (modalMode === "input") {
            settingsPage.openInputPanel(true)
        } else if (modalMode === "info") {
            var maxY = Math.max(0, infoFlick.contentHeight - infoFlick.height)
            infoFlick.contentY = Math.min(maxY, infoFlick.contentY + Math.round(70 * theme.uiScale))
        }
    }

    function modalActivate() {
        if (modalMode === "choice") {
            if (choiceOptions.length === 0) { closeModal(); return }
            var opt = choiceOptions[choiceIndex]
            var apply = choiceApply
            closeModal()
            if (apply) apply(opt, choiceIndex)
        } else if (modalMode === "confirm") {
            var action = confirmApply
            if (confirmIndex === 0) {
                closeModal()
            } else {
                closeModal()
                if (action) action()
            }
        } else if (modalMode === "input") {
            settingsPage.openInputPanel(true)
        } else if (modalMode === "info") {
            closeModal()
        }
    }


    function confirmInputValue() {
        if (!inputAllowEmpty && inputValue.trim().length === 0) {
            toastRequested("请先输入内容后再继续")
            return
        }
        var apply = inputApply
        var value = inputValue
        closeModal()
        if (apply) apply(value)
    }



    // =========================================================================
    // 显示与大屏
    // =========================================================================
    readonly property var screensaverOptions: [
        { label: "5 分钟", value: 5, description: "适合频繁使用的大屏终端" },
        { label: "15 分钟", value: 15, description: "推荐 · 平衡功耗与观看体验" },
        { label: "30 分钟", value: 30, description: "适合长时间观看与背景播放" },
        { label: "1 小时", value: 60, description: "降低自动关屏频率" },
        { label: "2 小时", value: 120, description: "接近常亮模式" },
        { label: "从不待机", value: 0, description: "禁用 DPMS 自动关屏" }
    ]

    function screensaverIndexValue() {
        for (var i = 0; i < screensaverOptions.length; ++i) {
            if (screensaverOptions[i].value === screensaverMinutes) return i
        }
        return 1
    }

    function screensaverLabel() {
        var idx = screensaverIndexValue()
        if (screensaverOptions[idx].value !== screensaverMinutes) {
            return screensaverMinutes > 0 ? (screensaverMinutes + " 分钟") : "从不待机"
        }
        return screensaverOptions[idx].label
    }

    function applyScreensaver(minutes) {
        if (systemService) systemService.setScreensaverTimeout(minutes)
        else _mockScreensaver = minutes
        toastRequested((minutes === 0 ? "已设置从不待机" : "已保存 " + minutes + " 分钟偏好")
                       + (systemService && systemService.displayBackend === "wayland-compositor"
                          ? "；实际关屏由 Wayland 合成器管理" : ""))
    }

    function cycleScreensaver(delta) {
        var idx = screensaverIndexValue()
        idx = (idx + delta + screensaverOptions.length) % screensaverOptions.length
        applyScreensaver(screensaverOptions[idx].value)
    }

    function openScreensaverPicker() {
        var idx = screensaverIndexValue()
        openChoice("自动待机与防烧屏", "无操作达到设定时长后关闭屏幕输出，降低 OLED 烧屏风险", screensaverOptions, idx, function(opt) {
            applyScreensaver(opt.value)
        })
    }

    function toggleOverscanGuides() {
        var next = !showOverscanGuides
        if (systemService) systemService.setShowOverscanGuides(next)
        else _mockOverscan = next
        toastRequested(next ? "已开启 5% 过扫描安全标线" : "已关闭过扫描安全标线")
    }

    function resolutionOptions() {
        // 优先使用合成器报告的真实模式（含刷新率）；绝不展示 EDID 未声明的模式。
        var detailed = systemService ? systemService.availableDisplayModes : []
        var result = []
        var seen = {}
        if (detailed && detailed.length > 0) {
            for (var i = 0; i < detailed.length; ++i) {
                var mode = detailed[i]
                var id = String(mode.id || "")
                if (id.length === 0 || seen[id]) continue
                seen[id] = true
                var isCurrent = systemService
                        && String(mode.size) === String(systemService.currentResolution)
                        && Math.abs(Number(mode.refresh) - Number(systemService.refreshRate)) < 0.6
                result.push({
                    label: String(mode.label || id),
                    value: id,
                    description: isCurrent ? "当前输出模式（已保存）" : "显示器实际支持的模式"
                })
            }
            return result
        }

        var source = systemService ? systemService.availableResolutions : []
        for (var j = 0; j < source.length; ++j) {
            var value = String(source[j])
            if (value.length === 0 || seen[value]) continue
            seen[value] = true
            result.push({
                label: value,
                value: value,
                description: (systemService && value === systemService.currentResolution) ? "当前输出模式" : "显示模式（刷新率未知）"
            })
        }
        return result
    }

    function currentResolutionIndex() {
        var list = resolutionOptions()
        var current = systemService ? systemService.currentResolution : ""
        var currentHz = systemService ? Number(systemService.refreshRate) : 0
        for (var i = 0; i < list.length; ++i) {
            if (list[i].value === current) return i
            if (list[i].value.indexOf(current + "@") === 0
                    && Math.abs(Number(String(list[i].value).split("@")[1].replace("Hz", "")) - currentHz) < 0.6)
                return i
        }
        return 0
    }

    function openResolutionPicker() {
        if (!requireAdult("修改显示分辨率")) return
        var list = resolutionOptions()
        if (list.length === 0) {
            toastRequested("未检测到可切换的显示模式；请确认会话运行在 labwc/wlroots 合成器下并安装 wlr-randr")
            return
        }
        var desc = "只列出显示器实际报告的模式；切换成功后会原子保存，下次会话启动自动恢复。"
        if (systemService && systemService.displayBackend !== "wlr-randr")
            desc = "当前显示后端为 " + systemService.displayBackend + "，不支持运行时切换。"
        openChoice("显示分辨率", desc, list, currentResolutionIndex(), function(opt) {
            if (systemService) systemService.setDisplayResolution(opt.value)
            toastRequested("正在切换并验证显示模式: " + opt.value)
        })
    }

    function refreshDisplay() {
        if (systemService) systemService.refreshDisplayInfo()
        toastRequested("已重新检测显示设备与分辨率模式")
    }

    // =========================================================================
    // 声音与音频
    // =========================================================================
    function adjustVolume(delta) {
        if (!systemService) return
        if (systemService.isMuted && delta > 0) systemService.toggleMute()
        systemService.adjustVolume(delta)
        toastRequested("系统主音量已调节至: " + Math.max(0, Math.min(100, systemService.volume + delta)) + "%")
    }

    function setVolume(level) {
        if (!systemService) return
        if (systemService.isMuted && level > 0) systemService.toggleMute()
        systemService.setVolume(Math.round(level))
        toastRequested("系统主音量已设定为: " + Math.round(level) + "%")
    }

    function toggleMute() {
        if (systemService) systemService.toggleMute()
        toastRequested(isMuted ? "系统已恢复发声" : "系统已进入静音模式")
    }

    function adjustMicVolume(delta) {
        if (!systemService) return
        systemService.setMicVolume(Math.max(0, Math.min(100, currentMicVolume + delta)))
        toastRequested("正在调整麦克风输入音量...")
    }

    function setMicVolume(level) {
        if (!systemService) return
        systemService.setMicVolume(Math.round(level))
        toastRequested("正在设定麦克风输入音量...")
    }

    function toggleMicMute() {
        if (systemService) systemService.toggleMicMute()
        toastRequested("正在切换麦克风静音状态...")
    }

    function playTestSound() {
        if (systemService) systemService.playTestSound()
        toastRequested("正在输出音频测试信号，请确认左右声道均衡")
    }

    function outputDeviceOptions() {
        var source = systemService ? systemService.audioOutputDevices : []
        var result = []
        for (var i = 0; i < source.length; ++i) {
            var item = source[i]
            result.push({
                label: item.name || item.id || "音频输出设备",
                value: item.id || item.name,
                description: item.isDefault ? "系统默认输出通道" : "备用输出通道",
                icon: "volume"
            })
        }
        if (result.length === 0) {
            result.push({ label: "大屏 HDMI / 数字音频直通", value: "default_sink", description: "系统默认输出通道", icon: "volume" })
        }
        return result
    }

    function currentOutputIndex() {
        var list = outputDeviceOptions()
        var current = systemService ? systemService.currentOutputDevice : ""
        for (var i = 0; i < list.length; ++i) {
            if (list[i].value === current || list[i].label === current) return i
        }
        return 0
    }

    function outputDeviceLabel() {
        var list = outputDeviceOptions()
        return list[currentOutputIndex()].label
    }

    function selectOutputDevice(index) {
        var list = outputDeviceOptions()
        if (index < 0 || index >= list.length) return
        var opt = list[index]
        if (systemService) systemService.setDefaultOutputDevice(opt.value)
        toastRequested("正在切换默认音频输出: " + opt.label)
    }

    function openOutputDevicePicker() {
        openChoice("音频输出设备", "选择 HDMI 数字直通或模拟音频输出通道", outputDeviceOptions(), currentOutputIndex(), function(opt) {
            if (systemService) systemService.setDefaultOutputDevice(opt.value)
            toastRequested("正在切换默认音频输出: " + opt.label)
        })
    }

    function audioBackendLabel() {
        var backend = systemService ? systemService.audioBackend : "wpctl"
        if (backend === "wpctl") return "PipeWire (WirePlumber)"
        if (backend === "pactl") return "PulseAudio"
        return "未检测到音频服务"
    }

    function refreshAudioDevices() {
        if (systemService) systemService.refreshVolume()
        toastRequested("已重新检测音频服务器与输出设备")
    }

    // =========================================================================
    // 网络与连接
    // =========================================================================
    function networkTypeLabel() {
        if (primaryType === "wireless" || networkType === "wifi") return "无线 Wi-Fi"
        if (primaryType === "wired" || networkType === "ethernet") return "有线以太网"
        return "未连接"
    }

    function wiredStateText() {
        if (wiredState === "connected") return "已连接"
        if (wiredState === "limited") return "连接受限（无 IP 或无外网）"
        if (wiredState === "unplugged") return "未插网线"
        return "未检测到有线网卡"
    }

    function wirelessStateText() {
        if (wirelessState === "connected") return "已连接"
        if (wirelessState === "limited") return "连接受限（无 IP 或无外网）"
        if (wirelessState === "disconnected") return "已开启，未连接"
        if (wirelessState === "off") return "已关闭"
        return "未检测到无线网卡"
    }

    function wiredSpeedDuplexText() {
        var sp = Number(wiredInfo.speed_mbps || 0)
        var dp = String(wiredInfo.duplex || "").toLowerCase()
        var parts = []
        if (sp >= 1000) parts.push((sp / 1000 === Math.floor(sp / 1000) ? (sp / 1000) : (sp / 1000).toFixed(1)) + " Gbps")
        else if (sp > 0) parts.push(sp + " Mbps")
        if (dp === "full") parts.push("全双工")
        else if (dp === "half") parts.push("半双工")
        return parts.length > 0 ? parts.join(" · ") : "--"
    }

    function setWirelessEnabled(enabled) {
        if (!requireAdult("切换 Wi-Fi 开关")) return
        if (systemService && typeof systemService.setWirelessEnabled === "function") {
            systemService.setWirelessEnabled(enabled)
        }
    }

    function disconnectWired() {
        if (!requireAdult("断开有线网络")) return
        openConfirm("断开有线网络", "断开后有线连接将暂时停用；若 Wi-Fi 已连接，系统将自动切换至无线网络。", "断开有线", true, function() {
            if (systemService && typeof systemService.disconnectWired === "function")
                systemService.disconnectWired()
            toastRequested("已请求断开有线网络")
        })
    }

    function disconnectWifi() {
        if (!requireAdult("断开 Wi-Fi")) return
        openConfirm("断开 Wi-Fi", "确定要断开当前无线连接吗？若已插网线，系统将自动保持有线连接。", "断开 Wi-Fi", true, function() {
            if (systemService && typeof systemService.disconnectWifi === "function")
                systemService.disconnectWifi()
            toastRequested("已请求断开 Wi-Fi")
        })
    }

    function refreshNetwork() {
        if (systemService) systemService.refreshNetworkStatus()
        toastRequested("网络状态已重新同步")
    }

    function runNetworkDiagnostic() {
        if (systemService) systemService.runNetworkDiagnostic()
        else openInfo("网络诊断", "当前为离线预览模式，未接入 NetworkManager。", false)
        toastRequested("正在检测网关可达性与外部 DNS 响应...")
    }

    function disconnectNetwork() {
        if (!requireAdult("断开网络")) return
        openConfirm("断开网络连接", "断开后媒体中心、NAS 与在线刮削将暂时不可用，确定继续吗？", "断开连接", true, function() {
            if (systemService) systemService.disconnectNetwork()
            toastRequested("已请求断开当前网络连接")
        })
    }

    function scanWifi() {
        if (!hasWireless) {
            toastRequested("未检测到无线网卡")
            return
        }
        if (!wirelessEnabled) {
            toastRequested("请先开启无线网络")
            return
        }
        if (systemService) systemService.scanWifiNetworks()
        toastRequested("正在扫描附近的 Wi-Fi 网络...")
    }

    function handleWifiNetwork(net) {
        if (!net) return
        if (net.connected) {
            disconnectWifi()
            return
        }
        var security = net.security || ""
        var openNetwork = (security.indexOf("开放") >= 0 || security === "--" || security.length === 0)
        if (openNetwork) {
            connectWifi(net.ssid, "")
        } else {
            openInput("连接到 " + net.ssid, "请输入 Wi-Fi 密码；实体键盘可直接输入，遥控器使用屏幕键盘，完成后选择「完成」。", "", true, false, function(password) {
                connectWifi(net.ssid, password)
            })
        }
    }

    function connectWifi(ssid, password) {
        if (!requireAdult("接入 Wi-Fi")) return
        if (systemService) systemService.connectWifi(ssid, password)
        toastRequested("正在尝试接入 Wi-Fi: " + ssid)
    }

    // =========================================================================
    // 外设与存储
    // =========================================================================
    function refreshPeripherals() {
        if (systemService) systemService.refreshPeripherals()
        toastRequested("已重新检测输入设备、蓝牙与存储卷")
    }

    function scanBluetooth() {
        if (systemService) systemService.scanBluetoothDevices()
        toastRequested("正在扫描附近蓝牙外设与手柄...")
    }

    function bluetoothPairGuide() {
        toastRequested("配对提示: 同时长按遥控器 [主页] + [返回] 3 秒，或将手柄置于蓝牙配对模式")
    }

    function ejectStorageDevice(dev) {
        if (!dev) return
        var label = dev.model && dev.model.length > 0 ? dev.model : (dev.name || "存储设备")
        openConfirm("安全弹出存储设备", "确认安全卸载「" + label + "」吗？请确保没有文件正在读写。", "安全弹出", true, function() {
            var devicePath = dev.name ? (String(dev.name).indexOf("/") === 0 ? dev.name : "/dev/" + dev.name) : dev.mountpoint
            if (systemService) systemService.ejectStorage(devicePath)
            toastRequested("正在安全卸载: " + label)
        })
    }

    function storageDescription(dev) {
        var parts = []
        if (dev.fstype) parts.push(dev.fstype)
        if (dev.mountpoint) parts.push(dev.mountpoint)
        if (dev.size) parts.push(dev.size)
        return parts.join(" · ")
    }

    // =========================================================================
    // 应用与媒体
    // =========================================================================
    readonly property var scraperSources: [
        { label: "本地 NFO / 文件名", value: "nfo", description: "读取视频同级 movie.nfo、poster/fanart 与文件名；不伪造评分", icon: "file" }
    ]

    function scraperIndexValue() {
        var engineSource = (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine) ? NativeMediaEngine.scraperSource : "nfo"
        for (var i = 0; i < scraperSources.length; ++i) {
            if (scraperSources[i].value === engineSource) return i
        }
        return 0
    }

    function scraperLabel() { return scraperSources[scraperIndexValue()].label }

    function applyScraperSource(source) {
        if (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine) {
            NativeMediaEngine.scraperSource = source
        }
        toastRequested("影视元数据抓取源已设为: " + scraperLabel())
    }

    function openScraperPicker() {
        openChoice("影视元数据抓取源", "选择电影海报、评分与剧情简介的优先来源", scraperSources, scraperIndexValue(), function(opt) {
            applyScraperSource(opt.value)
        })
    }

    function cycleScraperSource(delta) {
        var idx = (scraperIndexValue() + delta + scraperSources.length) % scraperSources.length
        applyScraperSource(scraperSources[idx].value)
    }

    function scanMediaLibrary() {
        if (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine) {
            NativeMediaEngine.scanAll()
        }
        toastRequested("已触发真实媒体库扫描（本地元数据）")
    }

    function toggleHwdec() {
        if (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine) {
            NativeMediaEngine.hwdecEnabled = !NativeMediaEngine.hwdecEnabled
        } else {
            _mockHwdec = !_mockHwdec
        }
        toastRequested(hwdecEnabled ? "已开启硬件加速解码" : "已切换为软件解码")
    }

    function toggleResume() {
        if (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine) {
            NativeMediaEngine.resumeEnabled = !NativeMediaEngine.resumeEnabled
        } else {
            _mockResume = !_mockResume
        }
        toastRequested(resumeEnabled ? "已启用断点续播" : "已关闭断点续播")
    }

    function clearClipCache() {
        openConfirm("清空视频切片缓存", "将删除已生成的缩略图、分集剧照与视频切片缓存，下次浏览媒体库时会重新生成。", "清空缓存", true, function() {
            if (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine) {
                NativeMediaEngine.clearThumbnailCache()
            }
            toastRequested("已清空视频切片与分集剧照缓存")
        })
    }

    function clearAppCache() {
        if (!requireAdult("清理应用缓存")) return
        if (systemService) systemService.clearAppCache()
        toastRequested("已清理临时应用缓存与历史数据")
    }

    function runningAppLabel() {
        if (!appService) return "无外部应用"
        return appService.isAppRunning ? appService.runningAppName : "无外部应用"
    }

    function installedAppCount() {
        return appService ? appService.totalAppsCount : 0
    }

    // =========================================================================
    // 个性化与插件
    // =========================================================================
    // 时区列表保持为“真实 IANA 名称”的子集。
    readonly property var commonTimeZones: [
        "Asia/Shanghai", "Asia/Hong_Kong", "Asia/Taipei", "Asia/Tokyo",
        "Asia/Seoul", "Asia/Singapore", "Europe/London", "Europe/Paris",
        "Europe/Berlin", "America/New_York", "America/Chicago",
        "America/Denver", "America/Los_Angeles", "Australia/Sydney", "UTC"
    ]

    function timeZoneLabel() {
        return systemService ? (systemService.timeZone || "读取中…") : "系统服务不可用"
    }

    function ntpLabel() {
        if (!systemService) return "系统服务不可用"
        if (!systemService.ntpEnabled) return "已关闭"
        return systemService.ntpSynchronized ? "已开启 · 已同步" : "已开启 · 等待同步"
    }

    function openTimeZonePicker() {
        if (!systemService) return
        var options = []
        var selected = 0
        for (var i = 0; i < commonTimeZones.length; ++i) {
            var zone = commonTimeZones[i]
            options.push({ label: zone, value: zone, description: zone === "UTC" ? "协调世界时" : "IANA 时区", icon: "globe" })
            if (zone === String(systemService.timeZone))
                selected = i
        }
        openChoice("时区", "当前：" + timeZoneLabel(), options, selected,
                   function(opt) {
            var result = systemService.setTimeZone(String(opt.value))
            toastRequested(String(result.message || "时区设置完成"))
        })
    }

    function toggleNtp() {
        if (!systemService) return
        if (restrictedUser && !isManagerRole) {
            toastRequested("当前账户无权修改自动时间同步")
            return
        }
        var result = systemService.setNtpEnabled(!systemService.ntpEnabled)
        toastRequested(String(result.message || "NTP 设置完成"))
    }

    function formatClock(date) {
        if (!date) return "--:--"
        return Qt.formatTime(date, timeFormat24h ? "hh:mm" : "hh:mm AP")
    }

    function formatDate(date) {
        if (!date) return ""
        return Qt.formatDate(date, "M月d日 ddd")
    }

    function timeFormatLabel() {
        return timeFormat24h ? "24 小时制 · " + formatClock(currentTime) : "12 小时制 · " + formatClock(currentTime)
    }

    function applyTimeFormat(use24) {
        if (systemService) systemService.setTimeFormat24h(use24)
        toastRequested(use24 ? "时间格式已切换为 24 小时制" : "时间格式已切换为 12 小时制")
    }

    function cycleTimeFormat() {
        applyTimeFormat(!timeFormat24h)
    }

    function openTimeFormatPicker() {
        openChoice("时间格式", "同步影响主页顶部状态栏与本设置中心的时钟显示", [
            { label: "24 小时制", value: true, description: "例如 18:30", icon: "clock" },
            { label: "12 小时制", value: false, description: "例如 06:30 PM", icon: "clock" }
        ], timeFormat24h ? 0 : 1, function(opt) {
            applyTimeFormat(opt.value === true)
        })
    }

    function userRoleLabel(role) {
        if (role === "admin") return "管理员"
        return role || "本地用户"
    }

    // =========================================================================
    // 系统与关于
    // =========================================================================
    readonly property var healthKeys: [
        { key: "audio", label: "音频", icon: "audio" },
        { key: "network", label: "网络", icon: "wifi" },
        { key: "power", label: "电源", icon: "power" },
        { key: "display", label: "显示", icon: "display" },
        { key: "storage", label: "存储", icon: "drive" }
    ]

    function healthValue(key) {
        return (systemHealth && systemHealth[key]) ? systemHealth[key] : "未检测"
    }

    function healthColor(value) {
        var text = String(value)
        if (text.indexOf("不可用") >= 0 || text.indexOf("未连接") >= 0
                || text.indexOf("未检测") >= 0 || text.indexOf("警告") >= 0
                || text.indexOf("失败") >= 0) return "#A6564D"
        if (text.indexOf("可用") >= 0 || text.indexOf("已连接") >= 0
                || text.indexOf("正常") >= 0 || text.indexOf("允许") >= 0) return "#6F8A68"
        return "#A47B3F"
    }

    function diagnosticsBody() {
        var logs = systemService ? systemService.diagnosticLogs : []
        var body = "系统核心服务健康状态\n\n"
        body += "音频服务: " + healthValue("audio") + "\n"
        body += "网络服务: " + healthValue("network") + "\n"
        body += "电源服务: " + healthValue("power") + "\n"
        body += "显示服务: " + healthValue("display") + "\n"
        body += "存储服务: " + healthValue("storage") + "\n"
        body += "蓝牙服务: " + healthValue("bluetooth") + "\n\n"
        body += "诊断日志\n\n"
        for (var i = 0; i < logs.length; ++i) body += logs[i] + "\n\n"
        if (logs.length === 0) body += "暂无诊断日志。\n"
        return body
    }

    function runDiagnostics() {
        if (!systemService) {
            openInfo("系统健康诊断", "NativeSystemService 不可用，无法读取真实服务状态。", false)
            return
        }
        if (diagnosticsPending) {
            toastRequested("系统诊断正在进行中")
            return
        }
        diagnosticsPending = true
        systemService.refreshDiagnostics()
        toastRequested("正在读取真实系统服务状态...")
    }

    function viewDiagnosticLogs() {
        if (!systemService) {
            openInfo("诊断日志", "当前为离线预览模式，暂无系统诊断日志。", false)
            return
        }
        var logs = systemService.diagnosticLogs
        var body = ""
        for (var i = 0; i < logs.length; ++i) body += logs[i] + "\n\n"
        if (body.length === 0) body = "暂无诊断日志，请先运行系统自检。"
        openInfo("系统诊断日志", body, false)
    }

    function showTaskStatus() {
        var body = "后台任务管理器（统一任务 ID / 状态 / 进度 / 超时）\n\n"
        body += "运行中: " + TaskManager.activeCount + " / 总计: " + TaskManager.tasks.count + "\n\n"
        for (var i = 0; i < TaskManager.tasks.count; ++i) {
            var t = TaskManager.tasks.get(i)
            body += "[" + TaskManager.stateName(t.state) + "] " + t.label
                    + " · " + Math.round((Number(t.progress) || 0) * 100) + "%"
            if (t.detail && t.detail.length > 0) body += " · " + t.detail
            body += "\n"
        }
        if (TaskManager.tasks.count === 0) body += "暂无后台任务。\n"
        openInfo("后台任务", body, false)
    }

    function showFeatureStatus() {
        var keys = [
            { id: "media.library", label: "媒体库" },
            { id: "audio", label: "音频" },
            { id: "network", label: "网络" },
            { id: "display", label: "显示" },
            { id: "bluetooth", label: "蓝牙" },
            { id: "weather", label: "天气" },
            { id: "update", label: "系统更新" },
            { id: "diagnostics", label: "系统诊断" }
        ]
        var body = "统一功能状态模型（来自真实业务状态）\n\n"
        for (var i = 0; i < keys.length; ++i) {
            var item = FeatureStatus.get(keys[i].id)
            var state = item ? item.state : FeatureStatus.uninitialized
            body += keys[i].label + ": " + FeatureStatus.label(state)
            if (item && item.detail.length > 0) body += " · " + item.detail
            body += "\n"
        }
        openInfo("功能状态总览", body, false)
    }

    function checkUpdates() {
        if (!requireAdult("检查/安装系统更新")) return
        if (!systemService) {
            openInfo("检查系统更新", "NativeSystemService 不可用，无法检查系统更新。", false)
            return
        }
        if (updateCheckPending) {
            toastRequested("正在检查系统更新...")
            return
        }
        updateCheckPending = true
        systemService.checkSystemUpdates()
        toastRequested("正在检查系统软件包更新...")
    }

    function updateInfoBody(info) {
        var body = ""
        body += (info.currentVersion || "Aetheris 观澜 · Loran") + "\n"
        body += "可更新: " + (info.latestVersion || "未知") + "\n"
        body += "更新通道: " + (info.channel || "系统软件源") + "\n"
        body += "服务状态: " + (info.serverStatus || "未知") + "\n\n"
        body += (info.message || "未获取到更新说明。")
        return body
    }

    function resetAllSettings() {
        if (!requireAdult("恢复默认设置")) return
        openConfirm("恢复默认设置", "将恢复时间格式、自动待机、过扫描标线与个性化偏好。媒体库与已安装应用不会受影响。", "恢复默认", true, function() {
            if (systemService) systemService.resetAllSettings()
            toastRequested("系统个性化设置已恢复默认值")
        })
    }

    function powerAction(kind) {
        if (kind === "reboot") {
            openConfirm("重启系统", "系统将安全关闭所有服务并重新启动，未保存的播放进度会自动记忆。", "立即重启", true, function() {
                if (systemService) systemService.requestReboot()
                toastRequested("正在重新启动操作系统...")
            })
        } else if (kind === "poweroff") {
            openConfirm("关闭系统", "系统将安全关闭所有服务并切断电源，确定要关闭 Aetheris 终端吗？", "确认关机", true, function() {
                if (systemService) systemService.requestPowerOff()
                toastRequested("正在安全关闭 Aetheris 终端...")
            })
        } else if (kind === "suspend") {
            openConfirm("进入待机", "系统将向 systemd-logind 请求进入待机；是否支持、以及唤醒方式取决于当前硬件与系统电源策略。", "进入待机", false, function() {
                if (systemService) systemService.requestSuspend()
                toastRequested("已发送待机请求，等待系统响应…")
            })
        }
    }

    function formatUptime() {
        return systemService ? systemService.systemUptime : "--"
    }

    // =========================================================================
    // Hero 状态胶囊内容
    // =========================================================================
    readonly property var heroChips: {
        var chips = []
        if (currentCategoryId === "display") {
            chips.push({ label: systemService ? systemService.currentResolution : "1920x1080", dot: "#A9714F" })
            chips.push({ label: (systemService ? systemService.refreshRate : 60) + " Hz", dot: "#A9714F" })
            chips.push({ label: "缩放 " + theme.uiScale.toFixed(2) + "x", dot: "#6F8A68" })
        } else if (currentCategoryId === "audio") {
            chips.push({ label: isMuted ? "已静音" : (currentVolume + "% 音量"), dot: isMuted ? "#A6564D" : "#6F8A68" })
            chips.push({ label: audioBackendLabel(), dot: "#6F8A68" })
        } else if (currentCategoryId === "network") {
            chips.push({ label: networkTypeLabel(), dot: primaryState === "connected" ? "#6F8A68" : (primaryState === "limited" ? "#A47B3F" : "#A6564D") })
            if (primaryState === "connected" || primaryState === "limited") {
                chips.push({ label: networkName, dot: primaryState === "connected" ? "#77856F" : "#A47B3F" })
                chips.push({ label: ipAddress, dot: "#686873" })
            }
            if (dualConnected) {
                chips.push({ label: "双连接在线", dot: "#6F8A68" })
            }
        } else if (currentCategoryId === "peripherals") {
            chips.push({ label: displayInputDevices.length + " 个输入设备", dot: "#A9714F" })
            chips.push({ label: storageDevices.length + " 个存储卷", dot: "#A9714F" })
            chips.push({ label: bluetoothAvailable ? "蓝牙就绪" : "未检测到蓝牙", dot: bluetoothAvailable ? "#6F8A68" : "#686873" })
        } else if (currentCategoryId === "controls") {
            var swapOn = gamepadService && gamepadService.swapAb === true
            chips.push({ label: swapOn ? "B 确认 · A 返回" : "A 确认 · B 返回", dot: "#A9714F" })
        } else if (currentCategoryId === "apps") {
            chips.push({ label: scraperLabel(), dot: "#A9714F" })
            chips.push({ label: hwdecEnabled ? "GPU 硬解" : "CPU 软解", dot: hwdecEnabled ? "#6F8A68" : "#9C7C3F" })
            chips.push({ label: installedAppCount() + " 个应用", dot: "#A9714F" })
        } else if (currentCategoryId === "personalize") {
            chips.push({ label: timeFormat24h ? "24 小时制" : "12 小时制", dot: "#6F8A68" })
        } else if (currentCategoryId === "system") {
            chips.push({ label: systemService ? systemService.osDistribution : "Aetheris Linux", dot: "#A9714F" })
            chips.push({ label: "内核 " + (systemService ? systemService.kernelVersion : "--"), dot: "#A9714F" })
            chips.push({ label: "运行 " + formatUptime(), dot: "#6F8A68" })
        } else if (currentCategoryId === "update") {
            chips.push({ label: "v" + updateCurrentVersion(), dot: "#A9714F" })
            var st = updateService ? String(updateService.jobState || "idle") : "idle"
            chips.push({
                label: updateJobStateLabel(),
                dot: st === "succeeded" ? "#6F8A68" : (st === "failed" ? "#A6564D" : "#A9714F")
            })
        }
        return chips
    }

    // =========================================================================
    // 内联线性图标 (复用 components/LineGlyph，与媒体中心 / 文件管理共用)
    // =========================================================================
    component Glyph: LineGlyph {}

    // =========================================================================
    // 内联 UI 组件
    // =========================================================================
    component StatusChip: Rectangle {
        id: chip
        property Theme theme
        property string label: ""
        property string dotColor: ""
        property string accent: "#A9714F"
        width: chipRow.implicitWidth + Math.round(22 * theme.uiScale)
        height: Math.round(28 * theme.uiScale)
        radius: height / 2
        color: settingsPage.paperCard
        border.width: 1
        border.color: settingsPage.lineSubtle

        Row {
            id: chipRow
            anchors.centerIn: parent
            spacing: Math.round(7 * theme.uiScale)

            Rectangle {
                visible: chip.dotColor !== ""
                width: Math.round(6 * theme.uiScale)
                height: width
                radius: width / 2
                color: chip.dotColor
                anchors.verticalCenter: parent.verticalCenter
            }

            Text {
                text: chip.label
                font.pixelSize: Math.round(12 * theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    component SectionTitle: Item {
        id: section
        property Theme theme
        property string title: ""
        property string caption: ""
        property string accent: "#A9714F"
        width: parent ? parent.width : 0
        height: Math.round(26 * theme.uiScale)

        Text {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: section.title
            font.pixelSize: Math.round(18 * theme.uiScale)
            font.weight: Font.Bold
            font.family: theme.fontFamily
            color: settingsPage.textPrimary
        }

        Text {
            visible: false
            text: section.caption
        }
    }

    component CategoryHero: Rectangle {
        id: hero
        property Theme theme
        property string icon: "settings"
        property string title: ""
        property string description: ""
        property var chips: []
        property color accent: "#A9714F"
        property color accent2: "#D2B49A"
        width: parent ? parent.width : 0
        height: Math.round(132 * theme.uiScale)
        radius: Math.round(22 * theme.uiScale)
        color: settingsPage.bgElevated
        border.width: 1
        border.color: settingsPage.lineSubtle
        clip: true

        // 右侧暖色氛围光，与媒体中心看板保持同一层次
        Rectangle {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.rightMargin: Math.round(-80 * theme.uiScale)
            width: Math.round(380 * theme.uiScale)
            height: width
            radius: width / 2
            color: hero.accent
            opacity: 0.055
        }

        Rectangle {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.rightMargin: Math.round(-34 * theme.uiScale)
            width: Math.round(250 * theme.uiScale)
            height: width
            radius: width / 2
            color: "transparent"
            border.width: 1
            border.color: settingsPage.lineSubtle
        }

        // 分类线性图标展台
        Rectangle {
            id: heroArt
            anchors.right: parent.right
            anchors.rightMargin: Math.round(40 * theme.uiScale)
            anchors.verticalCenter: parent.verticalCenter
            width: Math.round(86 * theme.uiScale)
            height: width
            radius: Math.round(22 * theme.uiScale)
            color: Qt.rgba(hero.accent.r, hero.accent.g, hero.accent.b, 0.07)
            border.width: 1
            border.color: Qt.rgba(hero.accent.r, hero.accent.g, hero.accent.b, 0.22)

            Glyph {
                anchors.centerIn: parent
                width: Math.round(38 * theme.uiScale)
                height: width
                kind: hero.icon
                stroke: hero.accent
                strokeThickness: 1.4
            }
        }

        Column {
            anchors.left: parent.left
            anchors.leftMargin: Math.round(40 * theme.uiScale)
            anchors.right: heroArt.left
            anchors.rightMargin: Math.round(32 * theme.uiScale)
            anchors.top: parent.top
            anchors.topMargin: Math.round(26 * theme.uiScale)
            spacing: Math.round(8 * theme.uiScale)

            Text {
                text: hero.title
                width: parent.width
                font.pixelSize: Math.round(30 * theme.uiScale)
                font.weight: Font.Bold
                font.family: theme.fontFamily
                color: settingsPage.textPrimary
                elide: Text.ElideRight
            }

            Text {
                text: hero.chips.length > 0
                      ? (hero.chips[0].label + (hero.chips.length > 1 ? "  ·  " + hero.chips[1].label : ""))
                      : ""
                visible: text !== ""
                width: parent.width
                font.pixelSize: Math.round(12 * theme.uiScale)
                font.family: theme.fontFamily
                color: settingsPage.textSecondary
                elide: Text.ElideRight
                maximumLineCount: 1
            }
        }
    }

    // -------------------------------------------------------------------------
    // 核心设置行：大屏尺寸、遥控器焦点、四种控件形态
    // -------------------------------------------------------------------------
    component SettingRow: Rectangle {
        id: row
        property Theme theme
        property bool isSettingRow: true
        property bool navEnabled: true
        property string icon: "dot"
        property string title: ""
        property string description: ""
        property color accent: "#A9714F"
        property string controlType: "action"      // toggle | choice | action | static | slider
        property bool checked: false
        property string valueText: ""
        property string actionLabel: "打开"
        property real sliderValue: 0
        property var activateAction: null
        property var leftAction: null
        property var rightAction: null
        property var sliderSetAction: null
        property bool hovered: false

        signal activationRequested()

        readonly property bool isFocused: settingsPage.rowIsFocused(row)
        readonly property real scaleFactor: theme ? theme.uiScale : 1
        readonly property bool semanticAccent: accent !== settingsPage.accent
        readonly property int rowHeight: controlType === "slider"
            ? Math.round(96 * scaleFactor)
            : (theme ? theme.pageRowHeight : Math.round(64 * scaleFactor))

        width: parent ? parent.width : 0
        height: rowHeight
        implicitHeight: rowHeight
        radius: theme ? theme.pageRowRadius : Math.round(12 * scaleFactor)
        opacity: enabled ? 1.0 : 0.45
        color: isFocused ? settingsPage.focusSurface : (hovered ? settingsPage.surfaceHover : settingsPage.surface)
        border.width: isFocused ? (theme ? theme.shellFocusBorderWidth : 2) : 1
        border.color: isFocused ? settingsPage.focusWhite : settingsPage.lineSubtle
        scale: 1.0

        Behavior on color { ColorAnimation { duration: 140 } }
        Behavior on border.color { ColorAnimation { duration: 140 } }
        Behavior on scale { NumberAnimation { duration: 140; easing.type: Easing.OutQuad } }

        Rectangle {
            id: iconBox
            anchors.left: parent.left
            anchors.leftMargin: Math.round(20 * scaleFactor)
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: row.controlType === "slider" ? Math.round(-10 * scaleFactor) : 0
            width: Math.round(42 * scaleFactor)
            height: width
            radius: Math.round(12 * scaleFactor)
            color: row.isFocused
                ? Qt.rgba(row.accent.r, row.accent.g, row.accent.b, 0.14)
                : Qt.rgba(0.18, 0.16, 0.14, 0.045)
            border.width: 1
            border.color: row.isFocused
                ? Qt.rgba(row.accent.r, row.accent.g, row.accent.b, 0.42)
                : Qt.rgba(0.18, 0.16, 0.14, 0.10)

            Glyph {
                anchors.centerIn: parent
                width: Math.round(20 * scaleFactor)
                height: width
                kind: settingsPage.resolveGlyph(row.icon)
                stroke: row.semanticAccent
                    ? row.accent
                    : (row.isFocused ? settingsPage.textPrimary : settingsPage.textSecondary)
                strokeThickness: 1.6
            }
        }

        Item {
            id: controlArea
            anchors.right: parent.right
            anchors.rightMargin: Math.round(20 * scaleFactor)
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: row.controlType === "slider" ? Math.round(-10 * scaleFactor) : 0
            width: {
                if (row.controlType === "toggle") return Math.round(56 * scaleFactor)
                if (row.controlType === "choice") return Math.round(210 * scaleFactor)
                if (row.controlType === "action") return Math.round(138 * scaleFactor)
                if (row.controlType === "static") return Math.round(330 * scaleFactor)
                if (row.controlType === "slider") return Math.round(100 * scaleFactor)
                return 0
            }
            height: Math.round(42 * scaleFactor)

            // 滑动开关
            Rectangle {
                visible: row.controlType === "toggle"
                width: Math.round(52 * scaleFactor)
                height: Math.round(28 * scaleFactor)
                radius: height / 2
                anchors.centerIn: parent
                color: row.checked
                    ? Qt.rgba(row.accent.r, row.accent.g, row.accent.b, 0.92)
                    : settingsPage.paperSunken
                border.width: 1
                border.color: row.checked ? row.accent : settingsPage.lineSubtle
                Behavior on color { ColorAnimation { duration: 150 } }
                Behavior on border.color { ColorAnimation { duration: 150 } }

                Rectangle {
                    width: Math.round(22 * scaleFactor)
                    height: width
                    radius: width / 2
                    color: settingsPage.surface
                    anchors.verticalCenter: parent.verticalCenter
                    x: row.checked ? (parent.width - width - Math.round(3 * scaleFactor)) : Math.round(3 * scaleFactor)
                    Behavior on x { NumberAnimation { duration: 150; easing.type: Easing.OutQuad } }
                }
            }

            // 多选值胶囊
            Rectangle {
                visible: row.controlType === "choice"
                anchors.fill: parent
                radius: Math.round(10 * scaleFactor)
                color: row.isFocused ? settingsPage.focusSurface : settingsPage.paperElevated
                border.width: 1
                border.color: row.isFocused ? settingsPage.focusWhite : settingsPage.lineSubtle

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: Math.round(12 * scaleFactor)
                    anchors.verticalCenter: parent.verticalCenter
                    text: "‹"
                    font.pixelSize: Math.round(18 * scaleFactor)
                    font.weight: Font.DemiBold
                    color: row.isFocused ? settingsPage.textPrimary : settingsPage.textMuted
                    visible: row.leftAction !== null
                }

                Text {
                    anchors.centerIn: parent
                    width: parent.width - Math.round(32 * scaleFactor)
                    text: row.valueText
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    font.pixelSize: Math.round(13 * scaleFactor)
                    font.weight: Font.DemiBold
                    font.family: row.theme.fontFamily
                    color: row.isFocused ? settingsPage.textPrimary : settingsPage.textSecondary
                }

                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: Math.round(12 * scaleFactor)
                    anchors.verticalCenter: parent.verticalCenter
                    text: "›"
                    font.pixelSize: Math.round(18 * scaleFactor)
                    font.weight: Font.DemiBold
                    color: row.isFocused ? settingsPage.textPrimary : settingsPage.textMuted
                    visible: row.rightAction !== null
                }
            }

            // 动作按钮（聚焦时保持柔和强调底与深色文字，避免与外层焦点框争抢视觉中心）
            Rectangle {
                visible: row.controlType === "action"
                anchors.fill: parent
                radius: Math.round(10 * scaleFactor)
                color: row.isFocused
                    ? Qt.rgba(row.accent.r, row.accent.g, row.accent.b, 0.14)
                    : (row.semanticAccent ? Qt.rgba(row.accent.r, row.accent.g, row.accent.b, 0.08) : settingsPage.paperElevated)
                border.width: 1
                border.color: row.isFocused
                    ? row.accent
                    : (row.semanticAccent ? Qt.rgba(row.accent.r, row.accent.g, row.accent.b, 0.30) : settingsPage.lineSubtle)

                Text {
                    anchors.centerIn: parent
                    width: parent.width - Math.round(16 * scaleFactor)
                    text: row.actionLabel
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    font.pixelSize: Math.round(13 * scaleFactor)
                    font.weight: Font.DemiBold
                    font.family: row.theme.fontFamily
                    color: row.semanticAccent ? row.accent : settingsPage.textPrimary
                }
            }

            // 只读值
            Text {
                visible: row.controlType === "static"
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width
                text: row.valueText
                horizontalAlignment: Text.AlignRight
                elide: Text.ElideRight
                font.pixelSize: Math.round(13 * scaleFactor)
                font.family: row.theme.fontFamily
                color: settingsPage.textSecondary
            }

            // 滑块实时数值
            Text {
                visible: row.controlType === "slider"
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: row.valueText
                font.pixelSize: Math.round(22 * scaleFactor)
                font.weight: Font.Bold
                font.family: row.theme.fontFamily
                color: settingsPage.textPrimary
            }
        }

        Column {
            id: textColumn
            anchors.left: iconBox.right
            anchors.leftMargin: Math.round(16 * scaleFactor)
            anchors.right: controlArea.left
            anchors.rightMargin: Math.round(18 * scaleFactor)
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: row.controlType === "slider" ? Math.round(-10 * scaleFactor) : 0
            spacing: Math.round(4 * scaleFactor)

            Text {
                text: row.title
                width: parent.width
                elide: Text.ElideRight
                font.pixelSize: Math.round(17 * scaleFactor)
                font.weight: Font.DemiBold
                font.family: row.theme.fontFamily
                color: settingsPage.textPrimary
            }

            Text {
                visible: false
                text: row.description
                width: parent.width
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                maximumLineCount: 2
                elide: Text.ElideRight
                font.pixelSize: Math.round(13 * scaleFactor)
                font.family: row.theme.fontFamily
                color: settingsPage.textMuted
                lineHeight: 1.25
            }
        }

        // 音量 / 麦克风滑轨
        Rectangle {
            id: sliderTrack
            visible: row.controlType === "slider"
            anchors.left: textColumn.left
            anchors.right: parent.right
            anchors.rightMargin: Math.round(20 * scaleFactor)
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Math.round(18 * scaleFactor)
            height: Math.round(6 * scaleFactor)
            radius: height / 2
            color: settingsPage.paperSunken

            Rectangle {
                width: Math.max(0, Math.min(parent.width, parent.width * row.sliderValue))
                height: parent.height
                radius: parent.radius
                color: settingsPage.accent
            }

            Rectangle {
                x: Math.max(0, Math.min(parent.width - width, parent.width * row.sliderValue - width / 2))
                anchors.verticalCenter: parent.verticalCenter
                width: Math.round(16 * scaleFactor)
                height: width
                radius: width / 2
                color: settingsPage.surface
                border.width: Math.round(3 * scaleFactor)
                border.color: row.accent
                visible: row.isFocused
            }
        }

        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton
            onEntered: row.hovered = true
            onExited: row.hovered = false
            onClicked: function(mouse) {
                settingsPage.focusRow(row)
                if (row.controlType === "slider" && row.sliderSetAction) {
                    var local = mapToItem(sliderTrack, mouse.x, mouse.y)
                    var nearTrack = local.y >= -Math.round(10 * scaleFactor) && local.y <= sliderTrack.height + Math.round(10 * scaleFactor)
                    if (nearTrack && local.x >= 0 && local.x <= sliderTrack.width) {
                        var ratio = Math.max(0, Math.min(1, local.x / Math.max(1, sliderTrack.width)))
                        row.sliderSetAction(Math.round(ratio * 100))
                    }
                } else {
                    row.triggerActivate()
                }
            }
        }

        function triggerActivate() {
            if (!enabled) return false
            if (activateAction) {
                activateAction()
                return true
            }
            activationRequested()
            return false
        }

        function triggerLeft() {
            if (!enabled) return false
            if (leftAction) {
                leftAction()
                return true
            }
            return false
        }

        function triggerRight() {
            if (!enabled) return false
            if (rightAction) {
                rightAction()
                return true
            }
            return false
        }
    }

    component CategoryButton: SidebarNavItem {
        id: catButton
        property int categoryIndex: 0
        readonly property var categoryData: settingsPage.categories[categoryIndex]
        readonly property bool current: settingsPage.currentCategoryIndex === categoryIndex
        readonly property bool isFocusedItem: current && !settingsPage.isRightPanelFocused &&
            settingsPage.isPageActive && settingsPage.modalMode === ""

        visible: settingsPage.categoryAllowed(categoryIndex)
        height: visible ? theme.pageNavItemHeight : 0
        title: categoryData ? categoryData.title : ""
        glyph: settingsPage.resolveGlyph(categoryData ? categoryData.icon : "dot")
        selected: current
        focused: isFocusedItem
        onActivated: {
            settingsPage.selectCategory(catButton.categoryIndex)
            settingsPage.focusSubCategories()
        }
    }

    // =========================================================================
    // 0. 纯平面纸感背景（严格对齐 MusicPage，移除环境渐变）
    // =========================================================================
    Rectangle {
        anchors.fill: parent
        color: settingsPage.bgBase
    }

    // =========================================================================
    // 1. 主布局：极简左侧导航 (248px) + 设置内容画布（严格对齐 MusicPage）
    // =========================================================================
    Row {
        id: bodyContainer
        anchors.fill: parent

        // ---------------------------------------------------------------------
        // 1.1 左侧主导航
        // ---------------------------------------------------------------------
        Rectangle {
            id: sidebarPanel
            width: settingsPage.theme.pageSidebarWidth
            height: parent.height
            color: settingsPage.paperElevated

            Rectangle {
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 1
                color: settingsPage.lineSubtle
            }

            // 品牌标识（纯文字，打开后名称旁不放任何图标）
            Item {
                id: brandBlock
                anchors.top: parent.top
                anchors.topMargin: settingsPage.theme.pageSidebarPad
                anchors.left: parent.left
                anchors.leftMargin: settingsPage.theme.pageSidebarPad
                anchors.right: parent.right
                anchors.rightMargin: settingsPage.theme.pageSidebarPad
                height: settingsPage.theme.scale.h(56)

                Column {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    Text {
                        text: "设置"
                        font.pixelSize: settingsPage.theme.pageBrandTitleSize
                        font.weight: Font.DemiBold
                        font.family: settingsPage.theme.fontFamily
                        color: settingsPage.textPrimary
                    }
                }
            }

            Rectangle {
                id: brandSep
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: settingsPage.theme.pageSidebarPad
                anchors.rightMargin: settingsPage.theme.pageSidebarPad
                anchors.top: brandBlock.bottom
                anchors.topMargin: settingsPage.theme.scale.h(6)
                height: 1
                color: settingsPage.lineSubtle
            }

            // 分类导航
            FocusScope {
                id: categoryColumn
                anchors.top: brandSep.bottom
                anchors.topMargin: settingsPage.theme.scale.h(12)
                anchors.left: parent.left
                anchors.leftMargin: settingsPage.theme.pageSidebarPad
                anchors.right: parent.right
                anchors.rightMargin: settingsPage.theme.pageSidebarPad
                anchors.bottom: parent.bottom
                anchors.bottomMargin: settingsPage.theme.pageSidebarPad
                focus: !settingsPage.isRightPanelFocused

                Keys.onUpPressed: settingsPage.navigateCategoryUp()
                Keys.onDownPressed: settingsPage.navigateCategoryDown()
                Keys.onRightPressed: settingsPage.focusSubCategories()
                Keys.onReturnPressed: settingsPage.focusSubCategories()
                Keys.onEnterPressed: settingsPage.focusSubCategories()
                Keys.onSpacePressed: settingsPage.focusSubCategories()
                Keys.onSelectPressed: settingsPage.focusSubCategories()

                Flickable {
                    id: categoryFlickable
                    anchors.fill: parent
                    contentWidth: width
                    contentHeight: categoryColumnContent.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    WheelHandler {
                        onWheel: function(event) {
                            var maxY = Math.max(0, categoryFlickable.contentHeight - categoryFlickable.height)
                            categoryFlickable.contentY = Math.max(0, Math.min(maxY, categoryFlickable.contentY - event.angleDelta.y * 0.5))
                        }
                    }

                    Column {
                        id: categoryColumnContent
                        width: parent.width
                        spacing: settingsPage.theme.scale.h(6)

                        Repeater {
                            model: settingsPage.sidebarCategoryIndices
                            delegate: CategoryButton {
                                required property int modelData
                                theme: settingsPage.theme
                                categoryIndex: modelData
                            }
                        }

                        Item { width: 1; height: settingsPage.theme.scale.h(8) }

                        PluginExtensionSlot {
                            width: parent.width
                            theme: settingsPage.theme
                            systemService: settingsPage.systemService
                            entrypointKind: "settings_category"
                            displayMode: "sidebar"
                            sectionTitle: "扩展分类"
                            onToastRequested: function(msg) { settingsPage.toastRequested(msg) }
                        }
                    }
                }
            }
        }

        // ---------------------------------------------------------------------
        // 1.2 右侧设置主画布
        // ---------------------------------------------------------------------
        Item {
            id: mainStage
            width: parent.width - sidebarPanel.width
            height: parent.height

            // A. 统一页面头部（复用 PageHeader，移除旧返回圆按钮与多余时钟）
            PageHeader {
                id: topStatusBar
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: settingsPage.theme.pageContentPadH
                anchors.rightMargin: settingsPage.theme.pageContentPadH
                theme: settingsPage.theme
                title: settingsPage.categories[settingsPage.currentCategoryIndex].title
                subtitle: ""
            }

            // B. 二级子菜单栏
            Item {
                id: subCategoryPanel
                anchors.top: topStatusBar.bottom
                anchors.left: parent.left
                anchors.leftMargin: settingsPage.theme.scale.w(40)
                anchors.bottom: parent.bottom
                anchors.bottomMargin: settingsPage.theme.scale.h(24)
                width: settingsPage.theme.scale.w(208)

                FocusScope {
                    id: subCategoryColumn
                    anchors.fill: parent
                    focus: settingsPage.activePane === "subcategories"

                    Keys.onUpPressed: settingsPage.navigateSubCategoryUp()
                    Keys.onDownPressed: settingsPage.navigateSubCategoryDown()
                    Keys.onLeftPressed: settingsPage.focusCategoryList()
                    Keys.onRightPressed: settingsPage.focusSettings()
                    Keys.onReturnPressed: settingsPage.focusSettings()
                    Keys.onEnterPressed: settingsPage.focusSettings()
                    Keys.onSpacePressed: settingsPage.focusSettings()
                    Keys.onSelectPressed: settingsPage.focusSettings()

                    Flickable {
                        id: subCategoryFlickable
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.bottom: subCategoryBackHint.top
                        anchors.bottomMargin: settingsPage.theme.scale.h(8)
                        contentWidth: width
                        contentHeight: subCategoryColumnContent.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds

                        WheelHandler {
                            onWheel: function(event) {
                                var maxY = Math.max(0, subCategoryFlickable.contentHeight - subCategoryFlickable.height)
                                subCategoryFlickable.contentY = Math.max(0, Math.min(maxY, subCategoryFlickable.contentY - event.angleDelta.y * 0.5))
                            }
                        }

                        Column {
                            id: subCategoryColumnContent
                            width: parent.width
                            spacing: Math.round(4 * theme.uiScale)

                            Repeater {
                                model: settingsPage.currentSubCategories

                                delegate: SidebarNavItem {
                                    id: subCategoryItem
                                    required property var modelData
                                    required property int index

                                    property int subCategoryIndex: index
                                    readonly property bool isSelectedItem: settingsPage.currentSubCategoryIndex === index
                                    readonly property bool isFocusedItem: isSelectedItem &&
                                        settingsPage.activePane === "subcategories" &&
                                        settingsPage.isPageActive && settingsPage.modalMode === ""

                                    theme: settingsPage.theme
                                    visible: settingsPage.subCategoryAllowed(index)
                                    height: visible ? settingsPage.theme.pageNavItemHeight : 0
                                    title: modelData.title
                                    selected: isSelectedItem
                                    focused: isFocusedItem
                                    onActivated: {
                                        settingsPage.selectSubCategory(subCategoryItem.index)
                                        settingsPage.focusSettings()
                                    }
                                }
                            }

                        }
                    }

                    Item {
                        id: subCategoryBackHint
                        visible: false
                        anchors.left: parent.left
                        anchors.leftMargin: settingsPage.theme.scale.w(8)
                        anchors.bottom: parent.bottom
                        width: settingsPage.theme.scale.w(30)
                        height: settingsPage.theme.scale.h(30)

                        LineGlyph {
                            anchors.centerIn: parent
                            width: settingsPage.theme.scale.w(15)
                            height: width
                            kind: "chevron-left"
                            stroke: subCategoryBackHover.containsMouse
                                    ? settingsPage.textSecondary : settingsPage.inkFaint
                            strokeThickness: 1.7
                        }

                        MouseArea {
                            id: subCategoryBackHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: settingsPage.focusCategoryList()
                        }
                    }
                }
            }

            // 子菜单与内容区之间的柔和分隔线
            Rectangle {
                anchors.left: subCategoryPanel.right
                anchors.leftMargin: settingsPage.theme.scale.w(13)
                anchors.top: topStatusBar.bottom
                anchors.bottom: parent.bottom
                anchors.bottomMargin: settingsPage.theme.scale.h(24)
                width: 1
                color: settingsPage.lineSubtle
            }

            // C. 设置内容清单
            FocusScope {
                id: rightContentPanel
                anchors.top: topStatusBar.bottom
                anchors.left: subCategoryPanel.right
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.leftMargin: settingsPage.theme.scale.w(30)
                anchors.rightMargin: settingsPage.theme.scale.w(40)
                anchors.bottomMargin: settingsPage.theme.scale.h(24)
                focus: settingsPage.activePane === "settings"

                Keys.onLeftPressed: settingsPage.handleDpadLeft()
                Keys.onRightPressed: settingsPage.handleDpadRight()
                Keys.onUpPressed: settingsPage.navigateRightUp()
                Keys.onDownPressed: settingsPage.navigateRightDown()
                Keys.onReturnPressed: settingsPage.activateRightItem()
                Keys.onEnterPressed: settingsPage.activateRightItem()
                Keys.onSpacePressed: settingsPage.activateRightItem()
                Keys.onSelectPressed: settingsPage.activateRightItem()

                Flickable {
                    id: rightFlickable
                    anchors.fill: parent
                    contentWidth: width
                    contentHeight: currentCategoryContainer.implicitHeight + Math.round(26 * theme.uiScale)
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Behavior on contentY {
                        NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
                    }

                    WheelHandler {
                        onWheel: function(event) {
                            var maxY = Math.max(0, rightFlickable.contentHeight - rightFlickable.height)
                            rightFlickable.contentY = Math.max(0, Math.min(maxY, rightFlickable.contentY - event.angleDelta.y * 0.6))
                        }
                    }

                    Item {
                        id: currentCategoryContainer
                        width: rightFlickable.width
                        implicitHeight: settingsPage.activePanelItem() ? settingsPage.activePanelItem().implicitHeight : 0

                    // ---------------------------------------------------------
                    // 显示与画面
                    // ---------------------------------------------------------
                    Column {
                        id: displayPanel
                        width: parent.width
                        visible: settingsPage.currentCategoryId === "display"
                        spacing: Math.round(18 * theme.uiScale)

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            theme: settingsPage.theme
                            title: "画面输出"
                            caption: "真实显示接口与 DRM 模式"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "display"
                                title: "显示分辨率"
                                description: "调整大屏输出模式，适配 4K / 1080p 显示面板"
                                accent: settingsPage.currentAccent
                                controlType: "choice"
                                valueText: settingsPage.systemService ? settingsPage.systemService.currentResolution : "1920x1080"
                                activateAction: function() { settingsPage.openResolutionPicker() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "resize-vertical"
                                title: "显示接口与刷新率"
                                description: "DRM 物理连接、DPR 与垂直同步状态"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: (settingsPage.systemService ? settingsPage.systemService.displayConnector : "Default") + " · " + (settingsPage.systemService ? settingsPage.systemService.refreshRate : 60) + " Hz · DPR " + Screen.devicePixelRatio.toFixed(2)
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "resize"
                                title: "自适应界面缩放"
                                description: "客厅远视模式：1080p 下按 150% 放大，三米观看距离清晰可读"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.theme.uiScale.toFixed(2) + "x · 客厅远视"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "shield"
                                title: "安全边距"
                                description: "防止过扫描切边，保护界面边缘内容"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: "水平 " + Math.round(settingsPage.theme.safeMarginH) + " · 垂直 " + Math.round(settingsPage.theme.safeMarginV) + " px"
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            theme: settingsPage.theme
                            title: "大屏适配"
                            caption: "过扫描校准与 OLED 防烧屏"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "palette"
                                title: "外观模式"
                                description: "在浅色米白与低饱和深色外观间切换"
                                accent: settingsPage.currentAccent
                                controlType: "choice"
                                valueText: (settingsPage.systemService && settingsPage.systemService.themeMode === "dark") ? "深色" : "浅色"
                                leftAction: function() {
                                    if (settingsPage.systemService)
                                        settingsPage.systemService.setThemeMode(settingsPage.systemService.themeMode === "dark" ? "light" : "dark")
                                }
                                rightAction: function() {
                                    if (settingsPage.systemService)
                                        settingsPage.systemService.setThemeMode(settingsPage.systemService.themeMode === "dark" ? "light" : "dark")
                                }
                                activateAction: function() {
                                    if (settingsPage.systemService)
                                        settingsPage.systemService.setThemeMode(settingsPage.systemService.themeMode === "dark" ? "light" : "dark")
                                }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "image"
                                title: "壁纸"
                                description: "保留默认条纹，或切换低饱和浅色预设、导入本地 JPG / PNG / WebP 图片"
                                accent: settingsPage.currentAccent
                                controlType: "choice"
                                valueText: (settingsPage.systemService && settingsPage.systemService.currentWallpaper)
                                           ? String(settingsPage.systemService.currentWallpaper.name || "默认条纹")
                                           : "默认条纹"
                                activateAction: function() { settingsPage.openWallpaperPanel() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "overscan"
                                title: "过扫描安全标线"
                                description: "在屏幕四周呈现 5% 安全区边界，用于校正 HDMI 过扫描与切边"
                                accent: settingsPage.currentAccent
                                controlType: "toggle"
                                checked: settingsPage.showOverscanGuides
                                activateAction: function() { settingsPage.toggleOverscanGuides() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "timer"
                                title: "自动待机与防烧屏"
                                description: "Wayland 下由合成器执行；此处保存本机偏好"
                                accent: settingsPage.currentAccent
                                controlType: "choice"
                                valueText: settingsPage.screensaverLabel()
                                           + (settingsPage.systemService
                                              && settingsPage.systemService.displayBackend === "wayland-compositor"
                                              ? " · 合成器" : "")
                                leftAction: function() { settingsPage.cycleScreensaver(-1) }
                                rightAction: function() { settingsPage.cycleScreensaver(1) }
                                activateAction: function() { settingsPage.openScreensaverPicker() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "重新检测显示设备"
                                description: "刷新 DRM 分辨率列表、显示接口与刷新率信息"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "重新检测"
                                activateAction: function() { settingsPage.refreshDisplay() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            theme: settingsPage.theme
                            title: "渲染信息"
                            caption: "Aetheris 独立大屏会话"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "palette"
                                title: "图形渲染管线"
                                description: "Qt Quick 硬件加速合成 · OpenGL RHI · 垂直同步"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: "Qt Quick · OpenGL"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "display"
                                title: "会话与窗口管理"
                                description: "Wayland 会话与合成器守护"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: "Wayland · labwc"
                            }
                        }
                    }

                    // ---------------------------------------------------------
                    // 声音与音频
                    // ---------------------------------------------------------
                    Column {
                        id: audioPanel
                        width: parent.width
                        visible: settingsPage.currentCategoryId === "audio"
                        spacing: Math.round(18 * theme.uiScale)

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            theme: settingsPage.theme
                            title: "扬声器输出"
                            caption: "HDMI 数字直通 · 系统主音量"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: settingsPage.isMuted ? "volume-off" : "volume"
                                title: "系统主音量"
                                description: "调节输出音量（步进 5%）或快速静音"
                                accent: settingsPage.currentAccent
                                controlType: "slider"
                                valueText: settingsPage.isMuted ? "静音" : (settingsPage.currentVolume + "%")
                                sliderValue: settingsPage.isMuted ? 0 : settingsPage.currentVolume / 100.0
                                leftAction: function() { settingsPage.adjustVolume(-5) }
                                rightAction: function() { settingsPage.adjustVolume(5) }
                                activateAction: function() { settingsPage.toggleMute() }
                                sliderSetAction: function(level) { settingsPage.setVolume(level) }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "volume-off"
                                title: "静音"
                                description: "临时关闭全部系统提示音与媒体声音"
                                accent: settingsPage.currentAccent
                                controlType: "toggle"
                                checked: settingsPage.isMuted
                                activateAction: function() { settingsPage.toggleMute() }
                            }

                            SettingRow {
                                visible: settingsPage.isManagerRole
                                theme: settingsPage.theme
                                icon: "volume"
                                title: "音频输出设备"
                                description: "选择 HDMI 数字直通、内置扬声器或模拟输出通道"
                                accent: settingsPage.currentAccent
                                controlType: "choice"
                                valueText: settingsPage.outputDeviceLabel()
                                activateAction: function() { settingsPage.openOutputDevicePicker() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "bell"
                                title: "测试扬声器"
                                description: "输出系统测试音，检查左右声道平衡与静音状态"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "播放测试音"
                                activateAction: function() { settingsPage.playTestSound() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            theme: settingsPage.theme
                            title: "麦克风与语音"
                            caption: "语音遥控与麦克风"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                visible: settingsPage.isManagerRole
                                theme: settingsPage.theme
                                icon: "mic"
                                title: "麦克风输入音量"
                                description: "调节语音遥控与视频通话的拾音灵敏度"
                                accent: settingsPage.currentAccent
                                controlType: "slider"
                                valueText: settingsPage.isMicMuted ? "静音" : (settingsPage.currentMicVolume + "%")
                                sliderValue: settingsPage.isMicMuted ? 0 : settingsPage.currentMicVolume / 100.0
                                leftAction: function() { settingsPage.adjustMicVolume(-5) }
                                rightAction: function() { settingsPage.adjustMicVolume(5) }
                                activateAction: function() { settingsPage.toggleMicMute() }
                                sliderSetAction: function(level) { settingsPage.setMicVolume(level) }
                            }

                            SettingRow {
                                visible: settingsPage.isManagerRole
                                theme: settingsPage.theme
                                icon: "mic"
                                title: "麦克风静音"
                                description: "在不使用语音功能时关闭拾音，保护隐私"
                                accent: settingsPage.currentAccent
                                controlType: "toggle"
                                checked: settingsPage.isMicMuted
                                activateAction: function() { settingsPage.toggleMicMute() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            theme: settingsPage.theme
                            title: "音频链路"
                            caption: "底层服务状态"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "sliders"
                                title: "音频服务器"
                                description: "Aetheris 自动选择可用低延迟音频后端"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.audioBackendLabel()
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "bolt"
                                title: "采样与声道"
                                description: "HDMI 数字直通 · ALSA / PulseAudio 兼容层"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: "48 kHz / 24-bit"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "重新检测音频设备"
                                description: "刷新音频服务器、默认输出与可用设备列表"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "重新检测"
                                activateAction: function() { settingsPage.refreshAudioDevices() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "sliders"
                                title: "全局音量悬浮条"
                                description: "遥控器与键盘音量键在任意界面均可呼出 OSD"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.activeRole === "child" ? "当前生效" : "策略已配置"
                            }
                        }
                    }

                    // ---------------------------------------------------------
                    // 网络与连接（独立拆分：有线以太网 vs 无线 Wi-Fi）
                    // ---------------------------------------------------------
                    Column {
                        id: networkPanel
                        width: parent.width
                        visible: settingsPage.currentCategoryId === "network"
                        spacing: Math.round(18 * theme.uiScale)

                        // =====================================================
                        // 子页 0：网络概览（同时清晰分出「有线网络」与「无线网络」两个独立区块）
                        // =====================================================
                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            width: parent.width
                            spacing: Math.round(18 * theme.uiScale)

                            // ---- 区块 A：有线网络（以太网） ----
                            Column {
                                width: parent.width
                                spacing: Math.round(10 * theme.uiScale)

                                Row {
                                    width: parent.width
                                    spacing: Math.round(10 * theme.uiScale)

                                    NetworkIcon {
                                        width: Math.round(20 * theme.uiScale)
                                        height: width
                                        mode: "wired"
                                        connectionState: settingsPage.wiredState
                                        stroke: settingsPage.textPrimary
                                        badgeCutout: settingsPage.theme.paper
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        text: "有线网络（以太网）"
                                        font.pixelSize: Math.round(16 * theme.uiScale)
                                        font.weight: Font.DemiBold
                                        font.family: theme.fontFamily
                                        color: settingsPage.textPrimary
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        visible: settingsPage.primaryType === "wired" && settingsPage.dualConnected
                                        text: "· 当前主连接"
                                        font.pixelSize: Math.round(12.5 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: settingsPage.textMuted
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                Rectangle {
                                    width: parent.width
                                    height: Math.round(92 * theme.uiScale)
                                    radius: Math.round(14 * theme.uiScale)
                                    color: settingsPage.surface
                                    border.width: 1
                                    border.color: settingsPage.lineSubtle

                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: Math.round(20 * theme.uiScale)
                                        anchors.rightMargin: Math.round(20 * theme.uiScale)
                                        spacing: Math.round(12 * theme.uiScale)

                                        Repeater {
                                            model: [
                                                { label: "连接状态", value: settingsPage.wiredStateText() },
                                                { label: "网卡", value: settingsPage.wiredInfo.interface || "--" },
                                                { label: "IP 地址", value: settingsPage.wiredInfo.ip || "--" },
                                                { label: "速率 / 双工", value: settingsPage.wiredSpeedDuplexText() }
                                            ]
                                            delegate: Item {
                                                width: (parent.width - Math.round(36 * theme.uiScale)) / 4
                                                height: parent.height
                                                Column {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    width: parent.width
                                                    spacing: Math.round(5 * theme.uiScale)
                                                    Text {
                                                        text: modelData.label
                                                        font.pixelSize: Math.round(12 * theme.uiScale)
                                                        font.family: theme.fontFamily
                                                        color: settingsPage.textMuted
                                                    }
                                                    Text {
                                                        text: modelData.value
                                                        width: parent.width
                                                        elide: Text.ElideRight
                                                        font.pixelSize: Math.round(14 * theme.uiScale)
                                                        font.weight: Font.DemiBold
                                                        font.family: theme.fontFamily
                                                        color: settingsPage.textPrimary
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                SettingRow {
                                    visible: settingsPage.wiredState === "connected" || settingsPage.wiredState === "limited"
                                    theme: settingsPage.theme
                                    icon: "eject"
                                    title: "断开有线连接"
                                    description: settingsPage.dualConnected ? "断开后将保持当前 Wi-Fi 连接" : "停用当前以太网接口"
                                    accent: "#A6564D"
                                    controlType: "action"
                                    actionLabel: "断开有线"
                                    activateAction: function() { settingsPage.disconnectWired() }
                                }
                            }

                            // ---- 区块 B：无线网络（Wi-Fi） ----
                            Column {
                                width: parent.width
                                spacing: Math.round(10 * theme.uiScale)

                                Row {
                                    width: parent.width
                                    spacing: Math.round(10 * theme.uiScale)

                                    NetworkIcon {
                                        width: Math.round(20 * theme.uiScale)
                                        height: width
                                        mode: "wireless"
                                        connectionState: settingsPage.wirelessState
                                        signalStrength: Number(settingsPage.wirelessInfo.signal_strength || settingsPage.networkSignalStrength || 0)
                                        hasWireless: settingsPage.hasWireless
                                        stroke: settingsPage.textPrimary
                                        badgeCutout: settingsPage.theme.paper
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        text: "无线网络（Wi-Fi）"
                                        font.pixelSize: Math.round(16 * theme.uiScale)
                                        font.weight: Font.DemiBold
                                        font.family: theme.fontFamily
                                        color: settingsPage.textPrimary
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        visible: settingsPage.primaryType === "wireless" && settingsPage.dualConnected
                                        text: "· 当前主连接"
                                        font.pixelSize: Math.round(12.5 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: settingsPage.textMuted
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                // 无无线网卡环境（如默认 VirtualBox 虚拟机）
                                Rectangle {
                                    visible: !settingsPage.hasWireless
                                    width: parent.width
                                    height: Math.round(64 * theme.uiScale)
                                    radius: Math.round(14 * theme.uiScale)
                                    color: settingsPage.surface
                                    border.width: 1
                                    border.color: settingsPage.lineSubtle

                                    Row {
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.left: parent.left
                                        anchors.leftMargin: Math.round(20 * theme.uiScale)
                                        spacing: Math.round(10 * theme.uiScale)

                                        Text {
                                            text: "未检测到无线网卡"
                                            font.pixelSize: Math.round(14 * theme.uiScale)
                                            font.weight: Font.Medium
                                            font.family: theme.fontFamily
                                            color: settingsPage.textMuted
                                        }
                                    }
                                }

                                // 有无线网卡时显示开关与当前连接摘要
                                SettingRow {
                                    visible: settingsPage.hasWireless
                                    theme: settingsPage.theme
                                    icon: settingsPage.wirelessEnabled ? "wifi" : "wifi-off"
                                    title: "无线网络开关"
                                    description: settingsPage.wirelessStateText()
                                    accent: settingsPage.currentAccent
                                    controlType: "toggle"
                                    checked: settingsPage.wirelessEnabled
                                    activateAction: function() { settingsPage.setWirelessEnabled(!settingsPage.wirelessEnabled) }
                                }

                                Rectangle {
                                    visible: settingsPage.hasWireless && settingsPage.wirelessEnabled
                                    width: parent.width
                                    height: Math.round(88 * theme.uiScale)
                                    radius: Math.round(14 * theme.uiScale)
                                    color: settingsPage.surface
                                    border.width: 1
                                    border.color: settingsPage.lineSubtle

                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: Math.round(20 * theme.uiScale)
                                        anchors.rightMargin: Math.round(20 * theme.uiScale)
                                        spacing: Math.round(12 * theme.uiScale)

                                        Repeater {
                                            model: [
                                                { label: "当前网络", value: settingsPage.wirelessInfo.ssid || (settingsPage.wirelessState === "disconnected" ? "未连接" : "--") },
                                                { label: "信号强度", value: (settingsPage.wirelessState === "connected" || settingsPage.wirelessState === "limited") ? (Number(settingsPage.wirelessInfo.signal_strength || 0) + "%") : "--" },
                                                { label: "IP 地址", value: settingsPage.wirelessInfo.ip || "--" }
                                            ]
                                            delegate: Item {
                                                width: (parent.width - Math.round(24 * theme.uiScale)) / 3
                                                height: parent.height
                                                Column {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    width: parent.width
                                                    spacing: Math.round(5 * theme.uiScale)
                                                    Text {
                                                        text: modelData.label
                                                        font.pixelSize: Math.round(12 * theme.uiScale)
                                                        font.family: theme.fontFamily
                                                        color: settingsPage.textMuted
                                                    }
                                                    Text {
                                                        text: modelData.value
                                                        width: parent.width
                                                        elide: Text.ElideRight
                                                        font.pixelSize: Math.round(14 * theme.uiScale)
                                                        font.weight: Font.DemiBold
                                                        font.family: theme.fontFamily
                                                        color: settingsPage.textPrimary
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                SettingRow {
                                    visible: settingsPage.hasWireless && (settingsPage.wirelessState === "connected" || settingsPage.wirelessState === "limited")
                                    theme: settingsPage.theme
                                    icon: "eject"
                                    title: "断开 Wi-Fi"
                                    description: settingsPage.dualConnected ? "断开后将保持当前有线连接" : "断开当前无线网络"
                                    accent: "#A6564D"
                                    controlType: "action"
                                    actionLabel: "断开无线"
                                    activateAction: function() { settingsPage.disconnectWifi() }
                                }

                                SettingRow {
                                    visible: settingsPage.hasWireless && settingsPage.wirelessEnabled
                                    theme: settingsPage.theme
                                    icon: "wifi"
                                    title: "管理周边 Wi-Fi 网络"
                                    description: settingsPage.isWifiScanning ? "正在扫描附近网络..." : ("已发现 " + settingsPage.wifiNetworks.length + " 个可用网络")
                                    accent: settingsPage.currentAccent
                                    controlType: "action"
                                    actionLabel: "查看列表"
                                    activateAction: function() {
                                        settingsPage.currentSubCategoryIndex = 2
                                        if (settingsPage.wifiNetworks.length === 0 && !settingsPage.isWifiScanning)
                                            settingsPage.scanWifi()
                                    }
                                }
                            }

                            // ---- 区块 C：常用操作 ----
                            Column {
                                width: parent.width
                                spacing: Math.round(10 * theme.uiScale)

                                SettingRow {
                                    theme: settingsPage.theme
                                    icon: "refresh"
                                    title: "刷新网络状态"
                                    description: "重新读取有线与无线接口、IP 与路由信息"
                                    accent: settingsPage.currentAccent
                                    controlType: "action"
                                    actionLabel: "刷新"
                                    activateAction: function() { settingsPage.refreshNetwork() }
                                }

                                SettingRow {
                                    theme: settingsPage.theme
                                    icon: "network-check"
                                    title: "网络连通性诊断"
                                    description: "检测默认网关与外网可达性"
                                    accent: settingsPage.currentAccent
                                    controlType: "action"
                                    actionLabel: "开始诊断"
                                    activateAction: function() { settingsPage.runNetworkDiagnostic() }
                                }
                            }
                        }

                        // =====================================================
                        // 子页 1：有线网络（以太网）详情
                        // =====================================================
                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            width: parent.width
                            spacing: Math.round(14 * theme.uiScale)

                            Row {
                                spacing: Math.round(10 * theme.uiScale)
                                NetworkIcon {
                                    width: Math.round(20 * theme.uiScale)
                                    height: width
                                    mode: "wired"
                                    connectionState: settingsPage.wiredState
                                    stroke: settingsPage.textPrimary
                                    badgeCutout: settingsPage.theme.paper
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Text {
                                    text: "有线网络（以太网）"
                                    font.pixelSize: Math.round(16 * theme.uiScale)
                                    font.weight: Font.DemiBold
                                    font.family: theme.fontFamily
                                    color: settingsPage.textPrimary
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            Rectangle {
                                width: parent.width
                                height: Math.round(156 * theme.uiScale)
                                radius: Math.round(14 * theme.uiScale)
                                color: settingsPage.surface
                                border.width: 1
                                border.color: settingsPage.lineSubtle

                                Grid {
                                    anchors.fill: parent
                                    anchors.margins: Math.round(20 * theme.uiScale)
                                    columns: 3
                                    columnSpacing: Math.round(16 * theme.uiScale)
                                    rowSpacing: Math.round(18 * theme.uiScale)

                                    Repeater {
                                        model: [
                                            { label: "连接状态", value: settingsPage.wiredStateText() },
                                            { label: "网卡名称", value: settingsPage.wiredInfo.interface || "--" },
                                            { label: "速率 / 双工", value: settingsPage.wiredSpeedDuplexText() },
                                            { label: "IP 地址", value: settingsPage.wiredInfo.ip || "--" },
                                            { label: "默认网关", value: settingsPage.wiredInfo.gateway || "--" },
                                            { label: "DNS 服务器", value: settingsPage.wiredInfo.dns || "--" }
                                        ]
                                        delegate: Item {
                                            width: (parent.width - Math.round(32 * theme.uiScale)) / 3
                                            height: Math.round(48 * theme.uiScale)
                                            Column {
                                                width: parent.width
                                                spacing: Math.round(4 * theme.uiScale)
                                                Text {
                                                    text: modelData.label
                                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                                    font.family: theme.fontFamily
                                                    color: settingsPage.textMuted
                                                }
                                                Text {
                                                    text: modelData.value
                                                    width: parent.width
                                                    elide: Text.ElideRight
                                                    font.pixelSize: Math.round(14 * theme.uiScale)
                                                    font.weight: Font.DemiBold
                                                    font.family: theme.fontFamily
                                                    color: settingsPage.textPrimary
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "刷新有线状态"
                                description: "重新读取以太网链路与 IP 配置"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "刷新"
                                activateAction: function() { settingsPage.refreshNetwork() }
                            }

                            SettingRow {
                                visible: settingsPage.wiredState === "connected" || settingsPage.wiredState === "limited"
                                theme: settingsPage.theme
                                icon: "eject"
                                title: "断开有线连接"
                                description: settingsPage.dualConnected ? "断开后将保持当前 Wi-Fi 连接" : "停用当前以太网接口"
                                accent: "#A6564D"
                                controlType: "action"
                                actionLabel: "断开有线"
                                activateAction: function() { settingsPage.disconnectWired() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "network-check"
                                title: "网络连通性诊断"
                                description: "检测默认网关与外网可达性"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "开始诊断"
                                activateAction: function() { settingsPage.runNetworkDiagnostic() }
                            }
                        }

                        // =====================================================
                        // 子页 2：无线网络（Wi-Fi）开关与周边列表
                        // =====================================================
                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            width: parent.width
                            spacing: Math.round(12 * theme.uiScale)

                            Row {
                                spacing: Math.round(10 * theme.uiScale)
                                NetworkIcon {
                                    width: Math.round(20 * theme.uiScale)
                                    height: width
                                    mode: "wireless"
                                    connectionState: settingsPage.wirelessState
                                    signalStrength: Number(settingsPage.wirelessInfo.signal_strength || settingsPage.networkSignalStrength || 0)
                                    hasWireless: settingsPage.hasWireless
                                    stroke: settingsPage.textPrimary
                                    badgeCutout: settingsPage.theme.paper
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Text {
                                    text: "无线网络（Wi-Fi）"
                                    font.pixelSize: Math.round(16 * theme.uiScale)
                                    font.weight: Font.DemiBold
                                    font.family: theme.fontFamily
                                    color: settingsPage.textPrimary
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            // 无无线网卡环境：明确提示并收起扫描列表，提供可聚焦的“刷新状态”防止焦点链卡死
                            Rectangle {
                                visible: !settingsPage.hasWireless
                                width: parent.width
                                height: Math.round(76 * theme.uiScale)
                                radius: Math.round(14 * theme.uiScale)
                                color: settingsPage.surface
                                border.width: 1
                                border.color: settingsPage.lineSubtle

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.left: parent.left
                                    anchors.leftMargin: Math.round(20 * theme.uiScale)
                                    spacing: Math.round(4 * theme.uiScale)

                                    Text {
                                        text: "未检测到无线网卡"
                                        font.pixelSize: Math.round(15 * theme.uiScale)
                                        font.weight: Font.DemiBold
                                        font.family: theme.fontFamily
                                        color: settingsPage.textPrimary
                                    }
                                    Text {
                                        text: "插入 USB 无线网卡后将自动识别。"
                                        font.pixelSize: Math.round(12.5 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: settingsPage.textMuted
                                    }
                                }
                            }

                            SettingRow {
                                visible: !settingsPage.hasWireless
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "重新检测网卡"
                                description: "刷新系统网络设备状态"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "刷新"
                                activateAction: function() { settingsPage.refreshNetwork() }
                            }

                            SettingRow {
                                visible: settingsPage.hasWireless
                                theme: settingsPage.theme
                                icon: settingsPage.wirelessEnabled ? "wifi" : "wifi-off"
                                title: "无线网络开关"
                                description: settingsPage.wirelessStateText()
                                accent: settingsPage.currentAccent
                                controlType: "toggle"
                                checked: settingsPage.wirelessEnabled
                                activateAction: function() { settingsPage.setWirelessEnabled(!settingsPage.wirelessEnabled) }
                            }

                            SettingRow {
                                visible: settingsPage.hasWireless && (settingsPage.wirelessState === "connected" || settingsPage.wirelessState === "limited")
                                theme: settingsPage.theme
                                icon: "eject"
                                title: "断开 " + (settingsPage.wirelessInfo.ssid || "Wi-Fi")
                                description: "IP " + (settingsPage.wirelessInfo.ip || "--") + " · 信号 " + Number(settingsPage.wirelessInfo.signal_strength || 0) + "%"
                                accent: "#A6564D"
                                controlType: "action"
                                actionLabel: "断开"
                                activateAction: function() { settingsPage.disconnectWifi() }
                            }

                            SettingRow {
                                visible: settingsPage.hasWireless && settingsPage.wirelessEnabled
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "扫描附近 Wi-Fi"
                                description: settingsPage.isWifiScanning ? "正在扫描..." : "按信号强度列出可用接入点"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: settingsPage.isWifiScanning ? "扫描中..." : "扫描"
                                enabled: !settingsPage.isWifiScanning
                                activateAction: function() { settingsPage.scanWifi() }
                            }

                            Repeater {
                                model: (settingsPage.hasWireless && settingsPage.wirelessEnabled) ? settingsPage.wifiNetworks : []
                                delegate: SettingRow {
                                    width: parent.width
                                    theme: settingsPage.theme
                                    icon: "wifi"
                                    title: modelData.ssid || "隐藏网络"
                                    description: "信号 " + (modelData.signal !== undefined ? modelData.signal : 0) + "% · " + (modelData.security || "未知") + (modelData.connected ? " · 已连接" : "")
                                    accent: settingsPage.currentAccent
                                    controlType: "action"
                                    actionLabel: modelData.connected ? "断开" : "连接"
                                    activateAction: function() { settingsPage.handleWifiNetwork(modelData) }
                                }
                            }

                            Text {
                                visible: settingsPage.hasWireless && settingsPage.wirelessEnabled && settingsPage.wifiNetworks.length === 0
                                width: parent.width
                                text: settingsPage.isWifiScanning ? "正在扫描周边无线网络..." : "暂无可用 Wi-Fi 列表，请选择「扫描附近 Wi-Fi」。"
                                wrapMode: Text.WordWrap
                                font.pixelSize: Math.round(13 * settingsPage.theme.uiScale)
                                font.family: settingsPage.theme.fontFamily
                                color: settingsPage.theme.textMuted
                                leftPadding: Math.round(6 * settingsPage.theme.uiScale)
                            }
                        }
                    }

                    // ---------------------------------------------------------
                    // 外设与存储（输入设备子页仅保留硬件与光标策略，按需 Loader 懒加载）
                    // ---------------------------------------------------------
                    Column {
                        id: peripheralsPanel
                        width: parent.width
                        visible: settingsPage.currentCategoryId === "peripherals"
                        spacing: Math.round(18 * theme.uiScale)

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            theme: settingsPage.theme
                            title: "输入设备"
                            caption: "在线状态 · 活跃接管 · 光标策略"
                            accent: settingsPage.currentAccent
                        }

                        Loader {
                            id: inputDevicesLoader
                            width: parent.width
                            active: settingsPage.visible
                                    && settingsPage.currentCategoryId === "peripherals"
                                    && settingsPage.currentSubCategoryIndex === 0
                            visible: active
                            sourceComponent: InputDevicesPanel {
                                width: inputDevicesLoader.width
                                theme: settingsPage.theme
                                systemService: settingsPage.systemService
                                gamepadService: settingsPage.gamepadService
                                inputModeController: settingsPage.inputModeController
                                settingsHost: settingsPage
                                onToastRequested: function(msg) { settingsPage.toastRequested(msg) }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            theme: settingsPage.theme
                            title: "蓝牙与遥控器"
                            caption: settingsPage.bluetoothAvailable ? "蓝牙适配器已就绪" : "未检测到蓝牙适配器"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "wifi"
                                title: "扫描蓝牙外设"
                                description: "搜索附近的蓝牙遥控器、手柄与音频设备"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "开始扫描"
                                enabled: settingsPage.bluetoothAvailable
                                activateAction: function() { settingsPage.scanBluetooth() }
                            }

                            Repeater {
                                model: settingsPage.bluetoothDevices
                                delegate: SettingRow {
                                    width: parent.width
                                    theme: settingsPage.theme
                                    icon: "bluetooth"
                                    title: modelData.name || modelData.address || "蓝牙设备"
                                    description: modelData.address || modelData.type || "已发现的蓝牙外设"
                                    accent: settingsPage.currentAccent
                                    controlType: "static"
                                    navEnabled: false
                                    valueText: modelData.connected ? "已连接" : "可用"
                                }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "gamepad"
                                title: "遥控器与手柄配对引导"
                                description: "长按遥控器 [主页] + [返回] 3 秒，或将手柄置于蓝牙配对模式"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "查看配对提示"
                                activateAction: function() { settingsPage.bluetoothPairGuide() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            theme: settingsPage.theme
                            title: "存储设备"
                            caption: "本地磁盘 · USB 移动存储"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            Repeater {
                                model: settingsPage.storageDevices
                                delegate: SettingRow {
                                    width: parent.width
                                    theme: settingsPage.theme
                                    icon: "drive"
                                    title: modelData.model || modelData.name || "存储设备"
                                    description: settingsPage.storageDescription(modelData)
                                    accent: modelData.isRemovable ? "#A47B3F" : settingsPage.currentAccent
                                    controlType: modelData.isRemovable ? "action" : "static"
                                    actionLabel: "安全弹出"
                                    valueText: "系统盘 · 不可弹出"
                                    navEnabled: modelData.isRemovable === true
                                    activateAction: function() { settingsPage.ejectStorageDevice(modelData) }
                                }
                            }

                            Text {
                                visible: settingsPage.storageDevices.length === 0
                                width: parent.width
                                text: "未检测到可用的存储卷。请连接 USB 移动硬盘或检查 NAS 挂载。"
                                wrapMode: Text.WordWrap
                                font.pixelSize: Math.round(13 * settingsPage.theme.uiScale)
                                font.family: settingsPage.theme.fontFamily
                                color: settingsPage.theme.textMuted
                                leftPadding: Math.round(6 * settingsPage.theme.uiScale)
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "drive"
                                title: "内置存储可用空间"
                                description: "系统盘剩余容量与占用率"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: (settingsPage.systemService ? settingsPage.systemService.storageFree : "--") + " / " + (settingsPage.systemService ? settingsPage.systemService.storageTotal : "--")
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "cloud"
                                title: "网络存储 (WebDAV)"
                                description: "添加 NAS / WebDAV 服务器，浏览、上传、下载与删除文件"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "打开"
                                activateAction: function() { settingsPage.openWebDavPanel() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 3
                            theme: settingsPage.theme
                            title: "席位与权限"
                            caption: "即插即用大屏外设"
                            accent: settingsPage.currentAccent
                        }

                        SettingRow {
                            visible: settingsPage.currentSubCategoryIndex === 3
                            width: parent.width
                            theme: settingsPage.theme
                            icon: "bolt"
                            title: "输入设备权限"
                            description: ""
                            accent: settingsPage.currentAccent
                            controlType: "static"
                            navEnabled: false
                            valueText: "已授权"
                        }
                    }

                    // ---------------------------------------------------------
                    // 控制与按键（独立一级分类，按需 Loader 懒加载）
                    // ---------------------------------------------------------
                    Column {
                        id: controlsPanel
                        width: parent.width
                        visible: settingsPage.currentCategoryId === "controls"
                        spacing: Math.round(18 * theme.uiScale)

                        SectionTitle {
                            theme: settingsPage.theme
                            title: {
                                if (settingsPage.currentSubCategoryIndex === 0) return "手柄按键"
                                if (settingsPage.currentSubCategoryIndex === 1) return "遥控器按键"
                                if (settingsPage.currentSubCategoryIndex === 2) return "键鼠按键"
                                return "应用输入策略"
                            }
                            caption: settingsPage.currentSubCategoryIndex === 3
                                     ? "按 app_id 直通 / 映射"
                                     : "按活跃设备隔离录制 · 实时同步底栏"
                            accent: settingsPage.currentAccent
                        }

                        Loader {
                            id: inputControlLoader
                            width: parent.width
                            active: settingsPage.visible
                                    && settingsPage.currentCategoryId === "controls"
                            visible: active
                            sourceComponent: InputControlPanel {
                                width: inputControlLoader.width
                                theme: settingsPage.theme
                                gamepadService: settingsPage.gamepadService
                                inputModeController: settingsPage.inputModeController
                                settingsHost: settingsPage
                                sectionMode: {
                                    if (settingsPage.currentSubCategoryIndex === 0) return "gamepad"
                                    if (settingsPage.currentSubCategoryIndex === 1) return "remote"
                                    if (settingsPage.currentSubCategoryIndex === 2) return "keyboard_mouse"
                                    return "app_policies"
                                }
                                onToastRequested: function(msg) { settingsPage.toastRequested(msg) }
                            }
                        }
                    }

                    // ---------------------------------------------------------
                    // 应用与媒体
                    // ---------------------------------------------------------
                    Column {
                        id: appsPanel
                        width: parent.width
                        visible: settingsPage.currentCategoryId === "apps"
                        spacing: Math.round(18 * theme.uiScale)

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            theme: settingsPage.theme
                            title: "媒体中心"
                            caption: "本地元数据 · mpv 播放引擎"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "star"
                                title: "影视元数据抓取源"
                                description: "优先获取海报、评分、演职员与剧情简介"
                                accent: settingsPage.currentAccent
                                controlType: "choice"
                                valueText: settingsPage.scraperLabel()
                                leftAction: function() { settingsPage.cycleScraperSource(-1) }
                                rightAction: function() { settingsPage.cycleScraperSource(1) }
                                activateAction: function() { settingsPage.openScraperPicker() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "扫描并刮削媒体库"
                                description: "递归扫描本地视频、USB 与 NAS，并重新抓取元数据"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "立即扫描"
                                activateAction: function() { settingsPage.scanMediaLibrary() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "rocket"
                                title: "GPU 硬件解码"
                                description: "启用 mpv --hwdec=auto，使用 GPU 解码 4K / HEVC 视频"
                                accent: settingsPage.currentAccent
                                controlType: "toggle"
                                checked: settingsPage.hwdecEnabled
                                activateAction: function() { settingsPage.toggleHwdec() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "play"
                                title: "断点续播"
                                description: "自动记忆上次播放位置，下次从断点继续"
                                accent: settingsPage.currentAccent
                                controlType: "toggle"
                                checked: settingsPage.resumeEnabled
                                activateAction: function() { settingsPage.toggleResume() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "broom"
                                title: "清空视频切片缓存"
                                description: "删除缩略图、分集剧照与视频切片，下次浏览时重新生成"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "清空缓存"
                                activateAction: function() { settingsPage.clearClipCache() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            theme: settingsPage.theme
                            title: "应用管理"
                            caption: "系统 .desktop 应用与内置模块"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "apps"
                                title: "已安装应用"
                                description: "来自系统应用清单与 Aetheris 内置系统软件"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.installedAppCount() + " 个"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "play"
                                title: "正在运行"
                                description: "当前由 Aetheris 拉起的原生外部应用"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.runningAppLabel()
                            }

                            SettingRow {
                                visible: false
                                theme: settingsPage.theme
                                icon: "trash"
                                title: "清理应用临时缓存"
                                description: "清理缩略图、历史记录与临时文件，不影响个人设置"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "立即清理"
                                activateAction: function() { settingsPage.clearAppCache() }
                            }
                        }
                    }

                    // ---------------------------------------------------------
                    // 个性化与可选插件
                    // ---------------------------------------------------------
                    Column {
                        id: personalizePanel
                        width: parent.width
                        visible: settingsPage.currentCategoryId === "personalize"
                        spacing: Math.round(18 * theme.uiScale)

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            theme: settingsPage.theme
                            title: "可选插件与凭据"
                            caption: "扩展功能按需通过插件宿主加载"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "layers"
                                title: "插件管理中心"
                                description: settingsPage.pluginSummaryLabel()
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                valueText: "API v" + String(settingsPage.pluginHostStatus.host_api_version || 2)
                                           + "（最低 v" + String(settingsPage.pluginHostStatus.min_supported_api_version || 1) + "）"
                                actionLabel: "打开管理"
                                activateAction: function() { settingsPage.openPluginManager(false) }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "package"
                                title: "导入本地插件 (.aethplug / 清单目录)"
                                description: "通过遥控器浏览本地目录，先进行只读兼容性与依赖预检，确认后再原子安装"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "选择包"
                                activateAction: function() { settingsPage.openPluginManager(true) }
                            }

                            SettingRow {
                                visible: false
                                theme: settingsPage.theme
                                icon: "shield"
                                title: "插件安全模式（仅核心启动）"
                                description: "开启后挂起全部非核心插件，便于排查插件异常或恢复稳定"
                                accent: settingsPage.pluginHostStatus.safe_mode ? settingsPage.theme.warningSoft : settingsPage.currentAccent
                                controlType: "toggle"
                                checked: settingsPage.pluginHostStatus.safe_mode === true
                                valueText: settingsPage.pluginHostStatus.safe_mode ? "已开启" : "已关闭"
                                activateAction: function() { settingsPage.togglePluginSafeMode() }
                            }

                            SettingRow {
                                visible: false
                                theme: settingsPage.theme
                                icon: "alert"
                                title: "一键禁用全部出错插件"
                                description: "检测到异常或接口已停止支持的插件，点击可立即隔离禁用"
                                accent: settingsPage.theme.dangerSoft
                                controlType: "action"
                                actionLabel: "立即禁用"
                                activateAction: function() { settingsPage.disableAllErroredPlugins() }
                            }

                            Repeater {
                                model: settingsPage.pluginSettingsEntries
                                delegate: SettingRow {
                                    width: parent.width
                                    theme: settingsPage.theme
                                    icon: String((modelData.entrypoint && modelData.entrypoint.icon) || "apps")
                                    title: String((modelData.entrypoint && modelData.entrypoint.label) || modelData.plugin_name)
                                    description: String((modelData.entrypoint && modelData.entrypoint.description)
                                                 || ("来自插件 " + String(modelData.plugin_name || modelData.plugin_id)))
                                    accent: settingsPage.currentAccent
                                    controlType: "action"
                                    valueText: "v" + String(modelData.plugin_version || "")
                                    actionLabel: "打开"
                                    activateAction: function() { settingsPage.activatePluginSettingsEntry(modelData) }
                                }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "key"
                                title: "凭据管理"
                                description: "WebDAV 密码以 libsodium 密文保存；查看/修改服务器配置"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "打开"
                                activateAction: function() { settingsPage.openWebDavPanel() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            theme: settingsPage.theme
                            title: "时间与语言"
                            caption: "主页状态栏与本设置中心同步"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "clock"
                                title: "时间格式"
                                description: "选择 24 小时制或 12 小时制，主页顶部时钟立即同步"
                                accent: settingsPage.currentAccent
                                controlType: "choice"
                                valueText: settingsPage.timeFormatLabel()
                                leftAction: function() { settingsPage.cycleTimeFormat() }
                                rightAction: function() { settingsPage.cycleTimeFormat() }
                                activateAction: function() { settingsPage.openTimeFormatPicker() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "calendar"
                                title: "当前时间"
                                description: settingsPage.formatDate(settingsPage.currentTime) + " · 系统时钟每秒同步"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.formatClock(settingsPage.currentTime)
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "globe"
                                title: "时区"
                                description: "写入系统时区需要管理员权限"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "选择"
                                valueText: settingsPage.timeZoneLabel()
                                activateAction: function() { settingsPage.openTimeZonePicker() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "timer"
                                title: "自动同步时间"
                                description: "systemd-timesyncd / NTP；状态来自 timedatectl"
                                accent: settingsPage.currentAccent
                                controlType: "toggle"
                                checked: settingsPage.systemService ? settingsPage.systemService.ntpEnabled : false
                                valueText: settingsPage.ntpLabel()
                                activateAction: function() { settingsPage.toggleNtp() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "globe"
                                title: "界面语言"
                                description: "由系统会话语言环境自动匹配"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: "简体中文"
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            theme: settingsPage.theme
                            title: "使用习惯"
                            caption: "遥控器与操控偏好"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "sliders"
                                title: "支持的操控方式"
                                description: "大屏遥控器、无线手柄、物理键盘与鼠标"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: "方向键 + A / B"
                            }
                        }
                    }

                    // ---------------------------------------------------------
                    // 系统与关于
                    // ---------------------------------------------------------
                    Column {
                        id: systemPanel
                        width: parent.width
                        visible: settingsPage.currentCategoryId === "system"
                        spacing: Math.round(18 * theme.uiScale)

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            theme: settingsPage.theme
                            title: "系统概览"
                            caption: "真实硬件与运行状态"
                            accent: settingsPage.currentAccent
                        }

                        // 资源占用卡片
                        Rectangle {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            width: parent.width
                            height: Math.round(168 * theme.uiScale)
                            radius: Math.round(16 * theme.uiScale)
                            color: settingsPage.surface
                            border.width: 1
                            border.color: settingsPage.lineSubtle

                            Column {
                                anchors.fill: parent
                                anchors.margins: Math.round(20 * theme.uiScale)
                                spacing: Math.round(12 * theme.uiScale)

                                Row {
                                    width: parent.width
                                    spacing: Math.round(10 * theme.uiScale)

                                    Text {
                                        text: "设备资源"
                                        font.pixelSize: Math.round(14 * theme.uiScale)
                                        font.weight: Font.DemiBold
                                        font.family: theme.fontFamily
                                        color: settingsPage.textSecondary
                                    }
                                }

                                Repeater {
                                    model: [
                                        { label: "内存", value: (settingsPage.systemService ? settingsPage.systemService.memoryUsed + " / " + settingsPage.systemService.memoryTotal : "--"), percent: (settingsPage.systemService ? settingsPage.systemService.memoryUsagePercent : 0) },
                                        { label: "存储", value: (settingsPage.systemService ? settingsPage.systemService.storageFree + " 可用 / " + settingsPage.systemService.storageTotal : "--"), percent: (settingsPage.systemService ? settingsPage.systemService.storageUsagePercent : 0) }
                                    ]
                                    delegate: Column {
                                        width: parent.width
                                        spacing: Math.round(5 * theme.uiScale)

                                        Item {
                                            width: parent.width
                                            height: Math.round(18 * theme.uiScale)

                                            Text {
                                                anchors.left: parent.left
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: modelData.label
                                                font.pixelSize: Math.round(13 * theme.uiScale)
                                                font.family: theme.fontFamily
                                                color: settingsPage.textMuted
                                            }

                                            Text {
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: modelData.value + "  ·  " + modelData.percent + "%"
                                                font.pixelSize: Math.round(13 * theme.uiScale)
                                                font.weight: Font.DemiBold
                                                font.family: theme.fontFamily
                                                color: settingsPage.textSecondary
                                            }
                                        }

                                        Rectangle {
                                            width: parent.width
                                            height: Math.round(7 * theme.uiScale)
                                            radius: height / 2
                                            color: settingsPage.paperSunken

                                            Rectangle {
                                                width: parent.width * Math.max(0.02, modelData.percent / 100.0)
                                                height: parent.height
                                                radius: parent.radius
                                                color: modelData.percent >= 90 ? "#A6564D" : (modelData.percent >= 70 ? "#A47B3F" : "#6F8A68")
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 0
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "terminal"
                                title: "操作系统"
                                description: "宿主发行版与 Linux 内核版本"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: (settingsPage.systemService ? settingsPage.systemService.osDistribution + " · " + settingsPage.systemService.kernelVersion : "--")
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "settings"
                                title: "处理器"
                                description: "物理核心线程与当前计算平台"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: (settingsPage.systemService ? settingsPage.systemService.cpuModel : "--") + (settingsPage.systemService ? " · " + settingsPage.systemService.cpuCores + " 核" : "")
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "palette"
                                title: "图形与显示"
                                description: "OpenGL 渲染器与当前大屏输出"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.systemService ? settingsPage.systemService.gpuRenderer : "--"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "timer"
                                title: "系统运行时间"
                                description: "自本次大屏会话启动以来的持续运行时长"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.formatUptime()
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            theme: settingsPage.theme
                            title: "驱动管理"
                            caption: "真实硬件 · 内核模块 · 受控安装"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 1
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "display"
                                title: "硬件与驱动"
                                description: "检测显示、网络、音频、存储、USB 与虚拟硬件"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "打开"
                                activateAction: function() { settingsPage.openDriverPanel() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "memory"
                                title: "检测到的硬件"
                                description: "CPU、显卡、网卡、声卡、蓝牙与 USB"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.systemAdmin
                                           ? (settingsPage.systemAdmin.devices.length + " 个设备")
                                           : "系统管理服务未加载"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "alert"
                                title: "待安装驱动建议"
                                description: "只根据实际硬件与已安装软件包给出建议"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.systemAdmin
                                           ? (settingsPage.driverRecommendationCount() + " 项")
                                           : "—"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "shield"
                                title: "平台与安全启动"
                                description: "虚拟化平台、内核版本与 Secure Boot 状态"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.systemAdmin
                                           ? (settingsPage.systemAdmin.platform + " · "
                                              + (settingsPage.systemAdmin.secureBoot === "enabled" ? "Secure Boot 开启"
                                                 : (settingsPage.systemAdmin.secureBoot === "disabled" ? "Secure Boot 关闭"
                                                    : "Secure Boot 未知")))
                                           : "—"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "重新检测硬件"
                                description: "重新读取 sysfs / lspci / modinfo；不会修改系统"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "重新检测"
                                activateAction: function() {
                                    if (settingsPage.systemAdmin) settingsPage.systemAdmin.refresh()
                                }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            theme: settingsPage.theme
                            title: "软件源管理"
                            caption: "pacman 仓库 · 镜像 · 签名"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 2
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "server"
                                title: "仓库与镜像"
                                description: "查看已启用/已禁用仓库、镜像速度与数据库状态"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "打开"
                                activateAction: function() { settingsPage.openRepositoryPanel() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "globe"
                                title: "当前镜像"
                                description: "来自真实 mirrorlist / pacman.conf"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.systemAdmin
                                           ? settingsPage.currentMirrorHost() : "系统管理服务未加载"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "check"
                                title: "包数据库"
                                description: "同步时间、数据库数量与 pacman 锁状态"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: settingsPage.systemAdmin
                                           ? ((settingsPage.systemAdmin.repositoryStatus.lockHeld ? "数据库被锁定 · " : "")
                                              + (settingsPage.systemAdmin.repositoryStatus.databaseCount || 0)
                                              + " 个数据库")
                                           : "—"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "同步数据库"
                                description: "执行受控的 pacman -Sy；保留签名验证"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "同步"
                                activateAction: function() { settingsPage.syncDatabaseNow() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "plus"
                                title: "添加第三方仓库"
                                description: "必须显式信任；不会自动导入未知签名密钥"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "添加"
                                activateAction: function() { settingsPage.beginAddRepository() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 4
                            theme: settingsPage.theme
                            title: "系统健康"
                            caption: "原生服务自检"
                            accent: settingsPage.currentAccent
                        }

                        // 健康状态胶囊卡片
                        Rectangle {
                            visible: settingsPage.currentSubCategoryIndex === 4
                            width: parent.width
                            height: Math.round(96 * theme.uiScale)
                            radius: Math.round(16 * theme.uiScale)
                            color: settingsPage.surface
                            border.width: 1
                            border.color: settingsPage.lineSubtle

                            Row {
                                anchors.fill: parent
                                anchors.margins: Math.round(16 * theme.uiScale)
                                spacing: Math.round(8 * theme.uiScale)

                                Repeater {
                                    model: settingsPage.healthKeys
                                    delegate: Item {
                                        width: (parent.width - Math.round(32 * theme.uiScale)) / 5
                                        height: parent.height

                                        Column {
                                            anchors.centerIn: parent
                                            spacing: Math.round(4 * theme.uiScale)

                                            Row {
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                spacing: Math.round(6 * theme.uiScale)

                                                Rectangle {
                                                    width: Math.round(7 * theme.uiScale)
                                                    height: width
                                                    radius: width / 2
                                                    color: settingsPage.healthColor(settingsPage.healthValue(modelData.key))
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }

                                                Text {
                                                    text: modelData.label
                                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                                    font.family: theme.fontFamily
                                                    color: settingsPage.textMuted
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }

                                            Text {
                                                text: settingsPage.healthValue(modelData.key)
                                                width: Math.round(150 * theme.uiScale)
                                                horizontalAlignment: Text.AlignHCenter
                                                elide: Text.ElideRight
                                                font.pixelSize: Math.round(12 * theme.uiScale)
                                                font.family: theme.fontFamily
                                                color: settingsPage.healthColor(settingsPage.healthValue(modelData.key))
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 4
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "health"
                                title: "运行系统健康自检"
                                description: "检查音频、网络、电源、显示与存储服务并生成诊断日志"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "开始自检"
                                activateAction: function() { settingsPage.runDiagnostics() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "file"
                                title: "查看诊断日志"
                                description: "查看最近一次系统服务自检的详细记录"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "查看日志"
                                activateAction: function() { settingsPage.viewDiagnosticLogs() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 3
                            theme: settingsPage.theme
                            title: "更新与维护"
                            caption: "版本与本地数据"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 3
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "download"
                                title: "本地更新"
                                description: "选择本地 .pkg.tar.zst 构建包执行就地升级，保留全部数据"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "打开更新页"
                                activateAction: function() {
                                    settingsPage.selectCategoryById("update")
                                    settingsPage.focusSettings()
                                }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "rocket"
                                title: "检查系统更新"
                                description: "通过系统软件包数据库检查更新；安装需要管理员权限"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "检查更新"
                                activateAction: function() { settingsPage.checkUpdates() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "timer"
                                title: "后台任务"
                                description: "查看统一任务管理器中的扫描/更新/天气/诊断任务状态与进度"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: TaskManager.activeCount > 0 ? (TaskManager.activeCount + " 个运行中") : "查看"
                                activateAction: function() { settingsPage.showTaskStatus() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "info"
                                title: "功能状态总览"
                                description: "查看媒体、音频、网络、显示、蓝牙、天气、更新、用户等功能的真实状态"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "查看"
                                activateAction: function() { settingsPage.showFeatureStatus() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "trash"
                                title: "清理应用缓存"
                                description: "清理临时应用缓存与历史数据，不影响媒体库"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "立即清理"
                                activateAction: function() { settingsPage.clearAppCache() }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "restore"
                                title: "恢复默认设置"
                                description: "重置个性化偏好，媒体库不会被删除"
                                accent: "#A6564D"
                                controlType: "action"
                                actionLabel: "恢复默认"
                                activateAction: function() { settingsPage.resetAllSettings() }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 5
                            theme: settingsPage.theme
                            title: "电源管理"
                            caption: "systemd-logind 安全关机"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 5
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "refresh"
                                title: "立即重启"
                                description: "安全关闭会话并重新启动操作系统"
                                accent: "#A47B3F"
                                controlType: "action"
                                actionLabel: "重启系统"
                                enabled: settingsPage.systemService ? settingsPage.systemService.canReboot : true
                                activateAction: function() { settingsPage.powerAction("reboot") }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "moon"
                                title: "进入待机"
                                description: "向 systemd-logind 请求待机；唤醒方式由硬件与系统电源策略决定"
                                accent: "#77856F"
                                controlType: "action"
                                actionLabel: "立即待机"
                                enabled: settingsPage.systemService ? settingsPage.systemService.canSuspend : true
                                activateAction: function() { settingsPage.powerAction("suspend") }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "power"
                                title: "关闭系统"
                                description: "安全关闭 Aetheris 终端并切断电源"
                                accent: "#A6564D"
                                controlType: "action"
                                actionLabel: "确认关机"
                                enabled: settingsPage.systemService ? settingsPage.systemService.canPowerOff : true
                                activateAction: function() { settingsPage.powerAction("poweroff") }
                            }
                        }

                        SectionTitle {
                            visible: settingsPage.currentSubCategoryIndex === 6
                            theme: settingsPage.theme
                            title: "关于"
                            caption: "Aetheris 观澜 · Loran"
                            accent: settingsPage.currentAccent
                        }

                        Column {
                            visible: settingsPage.currentSubCategoryIndex === 6
                            width: parent.width
                            spacing: Math.round(10 * theme.uiScale)

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "sparkle"
                                title: "Aetheris 观澜 · Loran"
                                description: "10-Foot 大屏智能终端 Shell"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: (typeof AetherisVersion !== "undefined"
                                            ? "v" + AetherisVersion : "0.9.0alpha1")
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "layers"
                                title: "构建技术栈"
                                description: "Qt 6 · C++17 · QML · Wayland"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: "Qt Quick"
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "terminal"
                                title: "构建提交"
                                description: "当前安装包的 Git 提交与构建时间"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: (typeof AetherisGitCommit !== "undefined"
                                            ? String(AetherisGitCommit).substring(0, 12) : "unknown")
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "memory"
                                title: "设备信息"
                                description: "CPU、内核与运行平台"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: (settingsPage.systemService
                                            ? settingsPage.systemService.cpuModel + " · "
                                              + settingsPage.systemService.kernelVersion : "—")
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "shield"
                                title: "开源软件声明"
                                description: "第三方组件、版本、许可证正文与项目主页"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "查看"
                                activateAction: function() { settingsPage.openNoticesPanel("") }
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "palette"
                                title: "字体授权"
                                description: "MiSans 非开源字体的使用与再分发限制"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "查看"
                                activateAction: function() { settingsPage.openNoticesPanel("misans") }
                            }
                        }
                        }

                        // =====================================================
                        // 分类 7：更新（本期仅实现本地更新）
                        // =====================================================
                        Column {
                            id: updatePanel
                            visible: settingsPage.currentCategoryId === "update"
                            width: parent.width
                            spacing: Math.round(12 * theme.uiScale)

                            SectionTitle {
                                theme: settingsPage.theme
                                title: "本地更新"
                                caption: "就地升级 · 保留全部数据"
                                accent: settingsPage.currentAccent
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "info"
                                title: "当前已安装版本"
                                description: "aetheris-loran"
                                accent: settingsPage.currentAccent
                                controlType: "static"
                                navEnabled: false
                                valueText: "v" + settingsPage.updateCurrentVersion()
                            }

                            SettingRow {
                                theme: settingsPage.theme
                                icon: "package"
                                title: "选择本地更新包"
                                description: "支持 .pkg.tar.zst 单包或含校验文件的目录"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: (settingsPage.updateService && settingsPage.updateService.preflighting)
                                             ? "校验中…" : "浏览"
                                enabled: !(settingsPage.updateService && settingsPage.updateService.busy)
                                activateAction: function() { settingsPage.openLocalUpdatePicker() }
                            }

                            // 预检结果摘要卡片
                            Rectangle {
                                visible: settingsPage.hasUpdatePreflight
                                width: parent.width
                                height: preflightCardCol.implicitHeight + Math.round(28 * theme.uiScale)
                                radius: theme.radiusMd
                                color: theme.paperCard
                                border.width: 1
                                border.color: settingsPage.updatePreflight.ok
                                              ? (settingsPage.updatePreflight.requires_downgrade_confirm
                                                 ? theme.warningSoft : theme.hairlineStrong)
                                              : theme.dangerSoft

                                Column {
                                    id: preflightCardCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: Math.round(14 * theme.uiScale)
                                    spacing: Math.round(8 * theme.uiScale)

                                    Row {
                                        width: parent.width
                                        spacing: Math.round(10 * theme.uiScale)

                                        Text {
                                            text: settingsPage.updatePreflight.pkgname
                                                  ? String(settingsPage.updatePreflight.pkgname)
                                                  : "未通过校验的更新包"
                                            font.pixelSize: Math.round(16 * theme.uiScale)
                                            font.weight: Font.Bold
                                            font.family: theme.fontFamily
                                            color: theme.ink
                                        }

                                        Rectangle {
                                            visible: Boolean(settingsPage.updatePreflight.version_relation_label)
                                            radius: height / 2
                                            width: relLbl.implicitWidth + Math.round(16 * theme.uiScale)
                                            height: Math.round(24 * theme.uiScale)
                                            color: settingsPage.updatePreflight.requires_downgrade_confirm
                                                   ? Qt.rgba(theme.warningSoft.r, theme.warningSoft.g, theme.warningSoft.b, 0.16)
                                                   : (settingsPage.updatePreflight.ok
                                                      ? Qt.rgba(theme.successSoft.r, theme.successSoft.g, theme.successSoft.b, 0.16)
                                                      : Qt.rgba(theme.dangerSoft.r, theme.dangerSoft.g, theme.dangerSoft.b, 0.16))
                                            anchors.verticalCenter: parent.verticalCenter

                                            Text {
                                                id: relLbl
                                                anchors.centerIn: parent
                                                text: String(settingsPage.updatePreflight.version_relation_label || "")
                                                font.pixelSize: Math.round(12 * theme.uiScale)
                                                font.weight: Font.DemiBold
                                                font.family: theme.fontFamily
                                                color: settingsPage.updatePreflight.requires_downgrade_confirm
                                                       ? theme.warningSoft
                                                       : (settingsPage.updatePreflight.ok ? theme.successSoft : theme.dangerSoft)
                                            }
                                        }
                                    }

                                    Text {
                                        visible: Boolean(settingsPage.updatePreflight.candidate_version)
                                        width: parent.width
                                        text: "新版本：v" + String(settingsPage.updatePreflight.candidate_version || "")
                                              + "   ·   大小：" + settingsPage.formatUpdateBytes(settingsPage.updatePreflight.package_file_size_bytes)
                                              + (settingsPage.updatePreflight.arch ? ("   ·   架构：" + String(settingsPage.updatePreflight.arch)) : "")
                                        font.pixelSize: Math.round(14 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: theme.inkSecondary
                                        wrapMode: Text.WordWrap
                                    }

                                    Text {
                                        visible: Boolean(settingsPage.updatePreflight.checksum)
                                        width: parent.width
                                        text: "校验：" + (settingsPage.updatePreflight.checksum
                                                         ? String(settingsPage.updatePreflight.checksum.message || "") : "")
                                        font.pixelSize: Math.round(13 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: (settingsPage.updatePreflight.checksum
                                                && settingsPage.updatePreflight.checksum.status === "verified")
                                               ? theme.successSoft
                                               : ((settingsPage.updatePreflight.checksum
                                                   && settingsPage.updatePreflight.checksum.status === "failed")
                                                  ? theme.dangerSoft : theme.inkMuted)
                                        wrapMode: Text.WordWrap
                                    }

                                    Text {
                                        visible: settingsPage.updatePreflight.ok !== true
                                                 && Boolean(settingsPage.updatePreflight.error_message)
                                        width: parent.width
                                        text: "已中止：" + String(settingsPage.updatePreflight.error_message || "")
                                        font.pixelSize: Math.round(14 * theme.uiScale)
                                        font.weight: Font.DemiBold
                                        font.family: theme.fontFamily
                                        color: theme.dangerSoft
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }

                            // 清晰的一句确认说明
                            Text {
                                width: parent.width
                                text: "更新将保留全部个人资料、设置与插件。"
                                font.pixelSize: Math.round(14 * theme.uiScale)
                                font.family: theme.fontFamily
                                color: theme.inkSecondary
                                leftPadding: Math.round(4 * theme.uiScale)
                            }

                            SettingRow {
                                visible: settingsPage.updatePreflight.ok === true
                                         && !(settingsPage.updateService && settingsPage.updateService.jobState === "succeeded")
                                theme: settingsPage.theme
                                icon: settingsPage.updatePreflight.requires_downgrade_confirm ? "alert" : "download"
                                title: settingsPage.updatePreflight.requires_downgrade_confirm ? "降级安装更新包" : "开始更新"
                                description: settingsPage.updatePreflight.requires_downgrade_confirm
                                             ? "检测到降级，需二次确认后才能执行"
                                             : "执行受控就地升级事务（需管理员授权）"
                                accent: settingsPage.updatePreflight.requires_downgrade_confirm
                                        ? settingsPage.dangerSoft : settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: (settingsPage.updateService && settingsPage.updateService.busy)
                                             ? "更新中…"
                                             : (settingsPage.updatePreflight.requires_downgrade_confirm ? "确认降级" : "开始更新")
                                enabled: !(settingsPage.updateService && settingsPage.updateService.busy)
                                activateAction: function() { settingsPage.confirmStartLocalUpdate() }
                            }

                            // 实时进度 / 结果状态卡片
                            Rectangle {
                                visible: Boolean(settingsPage.updateService && settingsPage.updateService.jobState !== "idle")
                                width: parent.width
                                height: jobStatusCol.implicitHeight + Math.round(28 * theme.uiScale)
                                radius: theme.radiusMd
                                color: theme.paperCard
                                border.width: 1
                                border.color: {
                                    var st = settingsPage.updateService ? String(settingsPage.updateService.jobState) : "idle"
                                    if (st === "succeeded") return theme.successSoft
                                    if (st === "failed") return theme.dangerSoft
                                    return theme.hairlineStrong
                                }

                                Column {
                                    id: jobStatusCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: Math.round(14 * theme.uiScale)
                                    spacing: Math.round(10 * theme.uiScale)

                                    Row {
                                        width: parent.width
                                        spacing: Math.round(10 * theme.uiScale)

                                        Text {
                                            text: settingsPage.updateJobStateLabel()
                                            font.pixelSize: Math.round(16 * theme.uiScale)
                                            font.weight: Font.Bold
                                            font.family: theme.fontFamily
                                            color: {
                                                var st = settingsPage.updateService ? String(settingsPage.updateService.jobState) : "idle"
                                                if (st === "succeeded") return theme.successSoft
                                                if (st === "failed") return theme.dangerSoft
                                                return theme.ink
                                            }
                                        }

                                        Text {
                                            visible: settingsPage.updateService && settingsPage.updateService.busy
                                            text: (settingsPage.updateService ? settingsPage.updateService.jobProgress : 0) + "%"
                                            font.pixelSize: Math.round(14 * theme.uiScale)
                                            font.weight: Font.DemiBold
                                            font.family: theme.fontFamily
                                            color: theme.accentWarm
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }

                                    Rectangle {
                                        visible: settingsPage.updateService && settingsPage.updateService.busy
                                        width: parent.width
                                        height: Math.round(8 * theme.uiScale)
                                        radius: height / 2
                                        color: theme.paperSunken

                                        Rectangle {
                                            height: parent.height
                                            radius: height / 2
                                            color: theme.accentWarm
                                            width: parent.width * Math.max(0.05, Math.min(1.0,
                                                (settingsPage.updateService ? settingsPage.updateService.jobProgress : 0) / 100.0))
                                            Behavior on width { NumberAnimation { duration: 220 } }
                                        }
                                    }

                                    Text {
                                        width: parent.width
                                        text: settingsPage.updateService
                                              ? (String(settingsPage.updateService.jobState) === "failed"
                                                 ? String(settingsPage.updateService.jobError || settingsPage.updateService.jobMessage || "更新失败")
                                                 : String(settingsPage.updateService.jobMessage || ""))
                                              : ""
                                        font.pixelSize: Math.round(14 * theme.uiScale)
                                        font.family: theme.fontFamily
                                        color: (settingsPage.updateService
                                                && String(settingsPage.updateService.jobState) === "failed")
                                               ? theme.dangerSoft : theme.inkSecondary
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }

                            SettingRow {
                                visible: Boolean(settingsPage.updateService
                                                 && settingsPage.updateService.jobLogTail
                                                 && settingsPage.updateService.jobLogTail.length > 0)
                                theme: settingsPage.theme
                                icon: "file"
                                title: "查看事务日志"
                                description: "查看本次本地更新的 pacman 执行记录"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "查看"
                                activateAction: function() {
                                    var text = settingsPage.updateService.jobLogTail.join("\n")
                                    settingsPage.openInfo("本地更新日志", text, true)
                                }
                            }

                            SettingRow {
                                visible: Boolean(settingsPage.updateService
                                                 && String(settingsPage.updateService.jobState) === "succeeded"
                                                 && settingsPage.updateService.restartRecommended)
                                theme: settingsPage.theme
                                icon: "restart"
                                title: "重启 Aetheris 会话"
                                description: "立即重新加载新版本界面与服务"
                                accent: settingsPage.currentAccent
                                controlType: "action"
                                actionLabel: "重启会话"
                                activateAction: function() {
                                    settingsPage.openConfirm(
                                        "重启 Aetheris 会话",
                                        "将安全退出当前会话并由登录管理器重新拉起新版本 Aetheris。",
                                        "重启会话",
                                        false,
                                        function() { settingsPage.updateService.restartSession() }
                                    )
                                }
                            }

                            SettingRow {
                                visible: Boolean(settingsPage.updateService
                                                 && String(settingsPage.updateService.jobState) === "succeeded"
                                                 && settingsPage.updateService.restartRecommended)
                                theme: settingsPage.theme
                                icon: "power"
                                title: "重启设备"
                                description: "安全重启整个系统以加载全部新组件"
                                accent: "#A47B3F"
                                controlType: "action"
                                actionLabel: "重启设备"
                                activateAction: function() { settingsPage.powerAction("reboot") }
                            }
                        }

                    }
                }

                // 自定义滚动条
                Item {
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Math.round(8 * theme.uiScale)
                    visible: rightFlickable.contentHeight > rightFlickable.height

                    Rectangle {
                        width: Math.round(4 * theme.uiScale)
                        anchors.horizontalCenter: parent.horizontalCenter
                        radius: width / 2
                        color: settingsPage.lineSubtle
                        height: Math.max(Math.round(36 * theme.uiScale), rightFlickable.height * (rightFlickable.height / Math.max(1, rightFlickable.contentHeight)))
                        y: Math.max(0, (rightFlickable.height - height) * (rightFlickable.contentY / Math.max(1, rightFlickable.contentHeight - rightFlickable.height)))
                    }
                }

                // 底部渐隐，提示可继续滚动
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: Math.round(40 * theme.uiScale)
                    visible: rightFlickable.contentHeight > rightFlickable.height &&
                             rightFlickable.contentY < rightFlickable.contentHeight - rightFlickable.height - 8
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: Qt.rgba(0.953, 0.937, 0.902, 0.0) }
                        GradientStop { position: 1.0; color: Qt.rgba(0.953, 0.937, 0.902, 0.98) }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 4. 通知统一由 Main.qml 接收 toastRequested 后投递至全局 NotificationCenter
    //    （不再在此处重复挂载 ToastNotification 转发，避免单次事件弹出两条通知）
    // =========================================================================

    // =========================================================================
    // 5. 过扫描安全标线覆盖层
    // =========================================================================
    Rectangle {
        id: overscanGuideOverlay
        anchors.fill: parent
        anchors.leftMargin: theme.safeMarginH
        anchors.rightMargin: theme.safeMarginH
        anchors.topMargin: theme.safeMarginV
        anchors.bottomMargin: theme.safeMarginV
        color: "transparent"
        border.width: 2
        border.color: settingsPage.progressBlue
        visible: settingsPage.showOverscanGuides
        z: 300

        // 四角括号增强可读性
        Repeater {
            model: [
                { h: true, x: 0, y: 0, rot: 0 },
                { h: true, x: 1, y: 0, rot: 0 },
                { h: true, x: 0, y: 1, rot: 0 },
                { h: true, x: 1, y: 1, rot: 0 }
            ]
            delegate: Item {
                width: Math.round(42 * settingsPage.theme.uiScale)
                height: width
                x: modelData.x === 0 ? parent.width - parent.width : parent.width + (modelData.x === 0 ? 0 : -width)
                y: modelData.y === 0 ? parent.height - parent.height : parent.height + (modelData.y === 0 ? 0 : -height)

                Rectangle {
                    width: Math.round(28 * settingsPage.theme.uiScale)
                    height: 2
                    color: settingsPage.progressBlue
                    anchors.left: modelData.x === 0 ? parent.left : undefined
                    anchors.right: modelData.x === 1 ? parent.right : undefined
                    anchors.top: modelData.y === 0 ? parent.top : undefined
                    anchors.bottom: modelData.y === 1 ? parent.bottom : undefined
                }
                Rectangle {
                    width: 2
                    height: Math.round(28 * settingsPage.theme.uiScale)
                    color: settingsPage.progressBlue
                    anchors.left: modelData.x === 0 ? parent.left : undefined
                    anchors.right: modelData.x === 1 ? parent.right : undefined
                    anchors.top: modelData.y === 0 ? parent.top : undefined
                    anchors.bottom: modelData.y === 1 ? parent.bottom : undefined
                }
            }
        }

        Column {
            anchors.centerIn: parent
            spacing: Math.round(6 * settingsPage.theme.uiScale)

            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                width: overscanLabel.implicitWidth + Math.round(28 * settingsPage.theme.uiScale)
                height: Math.round(34 * settingsPage.theme.uiScale)
                radius: height / 2
                color: Qt.rgba(0.03, 0.06, 0.11, 0.90)
                border.width: 1
                border.color: settingsPage.progressBlue

                Text {
                    id: overscanLabel
                    anchors.centerIn: parent
                    text: "5% 过扫描安全边界"
                    font.pixelSize: Math.round(12 * settingsPage.theme.uiScale)
                    font.family: settingsPage.theme.fontFamily
                    color: "#9FC2FF"
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "屏幕四边应完整显示中性色标线"
                font.pixelSize: Math.round(12 * settingsPage.theme.uiScale)
                font.family: settingsPage.theme.fontFamily
                color: Qt.rgba(0.62, 0.76, 1.0, 0.72)
            }
        }
    }

    // =========================================================================
    // 6. 模态层：遮罩与焦点容器
    // =========================================================================
    Rectangle {
        id: modalScrim
        anchors.fill: parent
        color: Qt.rgba(0.165, 0.141, 0.118, 0.55)
        visible: settingsPage.modalMode !== ""
        z: 500

        MouseArea {
            anchors.fill: parent
            onClicked: settingsPage.closeModal()
        }
    }

    FocusScope {
        id: modalFocus
        anchors.fill: parent
        visible: settingsPage.modalMode !== ""
        focus: visible
        z: 501

        // 返回键由全局 handleGlobalBack → settingsPage.handleBack 统一处理
        Keys.onUpPressed: settingsPage.modalUp()
        Keys.onDownPressed: settingsPage.modalDown()
        Keys.onLeftPressed: settingsPage.modalLeft()
        Keys.onRightPressed: settingsPage.modalRight()
        Keys.onReturnPressed: settingsPage.modalActivate()
        Keys.onEnterPressed: settingsPage.modalActivate()
        Keys.onSpacePressed: settingsPage.modalActivate()
        Keys.onSelectPressed: settingsPage.modalActivate()
        Keys.onPressed: function(event) {
            if (settingsPage.modalMode !== "input") return
            if (settingsPage.inputService && !settingsPage.inputService.isOpen()
                    && (event.text.length > 0 || event.key === Qt.Key_Backspace)) {
                settingsPage.openInputPanel(false, event.key, event.text,
                                            event.modifiers, event.isAutoRepeat)
                event.accepted = true
            }
        }


        // ---------------------------------------------------------------------
        // 6.1 选择器
        // ---------------------------------------------------------------------
        Rectangle {
            id: choicePanel
            visible: settingsPage.modalMode === "choice"
            anchors.centerIn: parent
            width: Math.min(Math.round(760 * theme.uiScale), settingsPage.width - Math.round(100 * theme.uiScale))
            height: Math.min(settingsPage.height - Math.round(100 * theme.uiScale), Math.round(154 * theme.uiScale) + Math.max(1, Math.min(settingsPage.choiceOptions.length, 7)) * Math.round(64 * theme.uiScale))
            radius: Math.round(22 * theme.uiScale)
            color: settingsPage.bgElevated
            border.width: 1
            border.color: settingsPage.lineSubtle

            Column {
                anchors.fill: parent
                anchors.margins: Math.round(24 * theme.uiScale)
                spacing: Math.round(12 * theme.uiScale)

                Text {
                    text: settingsPage.modalTitle
                    font.pixelSize: Math.round(25 * theme.uiScale)
                    font.weight: Font.Bold
                    font.family: theme.fontFamily
                    color: settingsPage.textPrimary
                }

                Text {
                    visible: settingsPage.modalSubtitle !== ""
                    width: parent.width
                    text: settingsPage.modalSubtitle
                    wrapMode: Text.WordWrap
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: settingsPage.textMuted
                }

                ListView {
                    id: choiceList
                    width: parent.width
                    height: parent.height - Math.round(104 * theme.uiScale)
                    model: settingsPage.choiceOptions
                    clip: true
                    spacing: Math.round(6 * theme.uiScale)
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: Rectangle {
                        id: choiceItem
                        width: ListView.view.width
                        height: Math.round(58 * theme.uiScale)
                        radius: Math.round(12 * theme.uiScale)
                        color: index === settingsPage.choiceIndex
                            ? settingsPage.focusSurface
                            : settingsPage.paperElevated
                        border.width: index === settingsPage.choiceIndex ? 2 : 1
                        border.color: index === settingsPage.choiceIndex ? settingsPage.focusWhite : settingsPage.lineSubtle

                        Row {
                            anchors.fill: parent
                            anchors.leftMargin: Math.round(14 * theme.uiScale)
                            anchors.rightMargin: Math.round(14 * theme.uiScale)
                            spacing: Math.round(12 * theme.uiScale)

                            Glyph {
                                visible: modelData.icon !== ""
                                width: Math.round(19 * theme.uiScale)
                                height: width
                                anchors.verticalCenter: parent.verticalCenter
                                kind: settingsPage.resolveGlyph(modelData.icon)
                                stroke: index === settingsPage.choiceIndex ? settingsPage.textPrimary : settingsPage.textMuted
                                strokeThickness: 1.6
                            }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - Math.round(90 * theme.uiScale)
                                spacing: Math.round(2 * theme.uiScale)

                                Text {
                                    text: modelData.label
                                    width: parent.width
                                    elide: Text.ElideRight
                                    font.pixelSize: Math.round(16 * theme.uiScale)
                                    font.weight: Font.DemiBold
                                    font.family: theme.fontFamily
                                    color: settingsPage.textPrimary
                                }

                                Text {
                                    visible: false
                                    text: modelData.description
                                    width: parent.width
                                    elide: Text.ElideRight
                                    font.pixelSize: Math.round(12 * theme.uiScale)
                                    font.family: theme.fontFamily
                                    color: settingsPage.textMuted
                                }
                            }

                            LineGlyph {
                                visible: index === settingsPage.choiceIndex
                                kind: "check"
                                width: Math.round(20 * theme.uiScale)
                                height: Math.round(20 * theme.uiScale)
                                stroke: settingsPage.currentAccent
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                settingsPage.choiceIndex = index
                                settingsPage.modalActivate()
                            }
                        }
                    }
                }
            }
        }

        // ---------------------------------------------------------------------
        // 6.2 确认框
        // ---------------------------------------------------------------------
        Rectangle {
            id: confirmPanel
            visible: settingsPage.modalMode === "confirm"
            anchors.centerIn: parent
            width: Math.min(Math.round(620 * theme.uiScale), settingsPage.width - Math.round(100 * theme.uiScale))
            height: Math.round(302 * theme.uiScale)
            radius: Math.round(22 * theme.uiScale)
            color: settingsPage.bgElevated
            border.width: 1
            border.color: settingsPage.confirmDanger
                ? Qt.rgba(0.65, 0.34, 0.30, 0.34)
                : settingsPage.lineSubtle

            Column {
                anchors.fill: parent
                anchors.margins: Math.round(26 * theme.uiScale)
                spacing: Math.round(14 * theme.uiScale)

                Row {
                    spacing: Math.round(12 * theme.uiScale)

                    Rectangle {
                        width: Math.round(44 * theme.uiScale)
                        height: width
                        radius: Math.round(12 * theme.uiScale)
                        color: settingsPage.confirmDanger
                               ? Qt.rgba(0.65, 0.34, 0.30, 0.10)
                               : settingsPage.paperSunken
                        border.width: 1
                        border.color: settingsPage.confirmDanger
                                      ? Qt.rgba(0.65, 0.34, 0.30, 0.34)
                                      : settingsPage.lineSubtle

                        Glyph {
                            anchors.centerIn: parent
                            width: Math.round(21 * theme.uiScale)
                            height: width
                            kind: settingsPage.confirmDanger ? "alert" : "info"
                            stroke: settingsPage.confirmDanger ? "#A6564D" : settingsPage.textSecondary
                            strokeThickness: 1.6
                        }
                    }

                    Text {
                        text: settingsPage.modalTitle
                        font.pixelSize: Math.round(23 * theme.uiScale)
                        font.weight: Font.Bold
                        font.family: theme.fontFamily
                        color: settingsPage.textPrimary
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                Text {
                    width: parent.width
                    text: settingsPage.confirmMessage
                    wrapMode: Text.WordWrap
                    font.pixelSize: Math.round(14 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: settingsPage.textSecondary
                    lineHeight: 1.35
                }

                Item { width: 1; height: Math.round(2 * theme.uiScale) }

                Row {
                    anchors.right: parent.right
                    spacing: Math.round(10 * theme.uiScale)

                    Rectangle {
                        width: Math.round(132 * theme.uiScale)
                        height: Math.round(44 * theme.uiScale)
                        radius: height / 2
                        color: settingsPage.confirmIndex === 0 ? settingsPage.focusSurface : "transparent"
                        border.width: settingsPage.confirmIndex === 0 ? 1.8 : 1
                        border.color: settingsPage.confirmIndex === 0 ? settingsPage.focusWhite : settingsPage.lineSubtle

                        Text {
                            anchors.centerIn: parent
                            text: "取消"
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            font.weight: Font.DemiBold
                            font.family: theme.fontFamily
                            color: settingsPage.textSecondary
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                settingsPage.confirmIndex = 0
                                settingsPage.modalActivate()
                            }
                        }
                    }

                    Rectangle {
                        width: Math.round(168 * theme.uiScale)
                        height: Math.round(44 * theme.uiScale)
                        radius: height / 2
                        color: settingsPage.confirmIndex === 1
                            ? (settingsPage.confirmDanger ? settingsPage.dangerSoft : settingsPage.focusInk)
                            : (settingsPage.confirmDanger ? Qt.rgba(0.65, 0.34, 0.30, 0.14) : settingsPage.paperSunken)
                        border.width: settingsPage.confirmIndex === 1 ? 1.8 : 1
                        border.color: settingsPage.confirmIndex === 1
                            ? settingsPage.accentWarm
                            : (settingsPage.confirmDanger ? Qt.rgba(0.65, 0.34, 0.30, 0.34) : settingsPage.lineSubtle)

                        Text {
                            anchors.centerIn: parent
                            text: settingsPage.confirmLabel
                            font.pixelSize: Math.round(14 * theme.uiScale)
                            font.weight: Font.Bold
                            font.family: theme.fontFamily
                            color: settingsPage.confirmIndex === 1
                                ? (settingsPage.confirmDanger ? "#FFFFFF" : theme.focusInkText)
                                : (settingsPage.confirmDanger ? settingsPage.dangerSoft : settingsPage.textSecondary)
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                settingsPage.confirmIndex = 1
                                settingsPage.modalActivate()
                            }
                        }
                    }
                }
            }
        }

        // ---------------------------------------------------------------------
        // 6.3 信息面板 (诊断日志 / 更新结果)
        // ---------------------------------------------------------------------
        Rectangle {
            id: infoPanel
            visible: settingsPage.modalMode === "info"
            anchors.centerIn: parent
            width: Math.min(Math.round(880 * theme.uiScale), settingsPage.width - Math.round(100 * theme.uiScale))
            height: Math.min(settingsPage.height - Math.round(100 * theme.uiScale), Math.round(580 * theme.uiScale))
            radius: Math.round(22 * theme.uiScale)
            color: settingsPage.bgElevated
            border.width: 1
            border.color: settingsPage.lineSubtle

            Column {
                anchors.fill: parent
                anchors.margins: Math.round(26 * theme.uiScale)
                spacing: Math.round(14 * theme.uiScale)

                Row {
                    width: parent.width
                    spacing: Math.round(12 * theme.uiScale)

                    Text {
                        text: settingsPage.modalTitle
                        font.pixelSize: Math.round(23 * theme.uiScale)
                        font.weight: Font.Bold
                        font.family: theme.fontFamily
                        color: settingsPage.textPrimary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Item { width: 1; height: 1 }
                }

                Rectangle {
                    width: parent.width
                    height: 1
                    color: settingsPage.lineSubtle
                }

                Flickable {
                    id: infoFlick
                    width: parent.width
                    height: parent.height - Math.round(96 * theme.uiScale)
                    contentWidth: width
                    contentHeight: infoText.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Text {
                        id: infoText
                        width: parent.width
                        text: settingsPage.infoMessage
                        textFormat: Text.PlainText
                        wrapMode: Text.WordWrap
                        font.pixelSize: Math.round(14 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: settingsPage.textSecondary
                        lineHeight: 1.45
                    }
                }
            }
        }

        // ---------------------------------------------------------------------
        // 6.4 输入面板（文本编辑由全局 AetherisInputPanel 承载）
        // ---------------------------------------------------------------------
        Rectangle {
            id: inputPanel
            visible: settingsPage.modalMode === "input"
            anchors.centerIn: parent
            width: Math.min(Math.round(760 * theme.uiScale), settingsPage.width - Math.round(80 * theme.uiScale))
            height: Math.min(settingsPage.height - Math.round(80 * theme.uiScale), inputPanelCol.implicitHeight + Math.round(48 * theme.uiScale))
            radius: Math.round(22 * theme.uiScale)
            color: settingsPage.bgElevated
            border.width: 1
            border.color: settingsPage.lineSubtle

            Column {
                id: inputPanelCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: Math.round(24 * theme.uiScale)
                spacing: Math.round(14 * theme.uiScale)

                Row {
                    width: parent.width
                    spacing: Math.round(12 * theme.uiScale)

                    Text {
                        text: settingsPage.inputTitle
                        font.pixelSize: Math.round(23 * theme.uiScale)
                        font.weight: Font.Bold
                        font.family: theme.fontFamily
                        color: settingsPage.textPrimary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Item { width: 1; height: 1 }
                }

                Text {
                    visible: settingsPage.inputHint.length > 0
                    width: parent.width
                    text: settingsPage.inputHint
                    wrapMode: Text.WordWrap
                    font.pixelSize: Math.round(13 * theme.uiScale)
                    font.family: theme.fontFamily
                    color: settingsPage.textMuted
                }

                Rectangle {
                    width: parent.width
                    height: Math.round(64 * theme.uiScale)
                    radius: Math.round(12 * theme.uiScale)
                    color: settingsPage.paperElevated
                    border.width: 2
                    border.color: (settingsPage.inputService && settingsPage.inputService.isOpen())
                                  ? settingsPage.accentWarm
                                  : Qt.rgba(settingsPage.currentAccent.r, settingsPage.currentAccent.g, settingsPage.currentAccent.b, 0.55)

                    TextInput {
                        id: inputField
                        objectName: "settingsInputField"
                        anchors.fill: parent
                        anchors.leftMargin: Math.round(16 * theme.uiScale)
                        anchors.rightMargin: Math.round(16 * theme.uiScale)
                        verticalAlignment: TextInput.AlignVCenter
                        font.pixelSize: Math.round(18 * theme.uiScale)
                        font.family: theme.fontFamily
                        color: settingsPage.textPrimary
                        selectionColor: settingsPage.currentAccent
                        selectedTextColor: settingsPage.onMedia
                        echoMode: settingsPage.inputMasked ? TextInput.Password : TextInput.Normal
                        passwordCharacter: "●"
                        readOnly: settingsPage.inputService !== null
                        selectByMouse: settingsPage.inputService === null
                        clip: true
                        inputMethodHints: settingsPage.inputMasked
                            ? (Qt.ImhHiddenText | Qt.ImhNoPredictiveText | Qt.ImhSensitiveData)
                            : Qt.ImhNoPredictiveText
                        onTextChanged: settingsPage.inputValue = text
                        Keys.onPressed: function(event) {
                            if (settingsPage.modalMode !== "input") return
                            if (settingsPage.inputService && !settingsPage.inputService.isOpen()
                                    && (event.text.length > 0 || event.key === Qt.Key_Backspace)) {
                                settingsPage.openInputPanel(false, event.key, event.text,
                                                            event.modifiers, event.isAutoRepeat)
                                event.accepted = true
                            }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.IBeamCursor
                        onClicked: settingsPage.openInputPanel(true)
                    }
                }
            }
        }
    }

    // =========================================================================
    // 7. 系统服务信号联动
    // =========================================================================
    Connections {
        target: settingsPage.systemService

        function onWifiScanFinished() {
            if (settingsPage.currentCategoryId === "network") {
                settingsPage.toastRequested("Wi-Fi 扫描完成，已刷新可用网络列表")
            }
        }

        function onWifiConnectResult(success, message) {
            settingsPage.toastRequested(message)
        }

        function onNetworkDiagnosticFinished(passed, report) {
            settingsPage.openInfo(passed ? "网络诊断 · 连接正常" : "网络诊断 · 需要关注", report, false)
        }

        function onServiceError(service, message) {
            settingsPage.toastRequested("系统服务异常 (" + service + "): " + message)
        }

        function onServiceMessage(category, message) {
            settingsPage.toastRequested(message)
        }

        function onUpdateInfoChanged() {
            if (!settingsPage.updateCheckPending) return
            var info = settingsPage.systemService.updateInfo || {}
            // 忽略“正在查询”的中间状态，等待软件包数据库最终结果。
            if (String(info.serverStatus || "").indexOf("正在") >= 0)
                return
            settingsPage.updateCheckPending = false
            if (info.hasUpdate) {
                settingsPage.openConfirm("发现系统更新",
                    settingsPage.updateInfoBody(info) + "\n\n是否立即安装？安装需要管理员授权。",
                    "安装更新", false, function() {
                        settingsPage.systemService.installSystemUpdates()
                        settingsPage.toastRequested("已请求管理员授权安装系统更新")
                    })
            } else {
                settingsPage.openInfo("检查系统更新", settingsPage.updateInfoBody(info), false)
            }
        }

        function onDiagnosticsChanged() {
            if (!settingsPage.diagnosticsPending) return
            settingsPage.diagnosticsPending = false
            settingsPage.openInfo("系统健康诊断", settingsPage.diagnosticsBody(), false)
            settingsPage.toastRequested("系统诊断完成")
        }

        function onUpdateInstallFinished(success, message) {
            settingsPage.toastRequested(message)
            settingsPage.checkUpdates()
        }
    }

    // -------------------------------------------------------------------------
    // 系统管理中心面板（覆盖设置页；写操作由系统管理服务再次校验权限）
    // -------------------------------------------------------------------------
    DriverManagerPanel {
        id: driverManagerPanel
        anchors.fill: parent
        theme: settingsPage.theme
        backend: settingsPage.systemAdmin
        onClosed: {
            if (settingsPage.focusManager) settingsPage.focusManager.popLayer(driverManagerPanel)
            settingsPage.restorePanelFocus()
        }
        onToastRequested: function(message) { settingsPage.toastRequested(message) }
    }

    RepositoryManagerPanel {
        id: repositoryManagerPanel
        anchors.fill: parent
        theme: settingsPage.theme
        backend: settingsPage.systemAdmin
        onClosed: {
            if (settingsPage.focusManager) settingsPage.focusManager.popLayer(repositoryManagerPanel)
            settingsPage.restorePanelFocus()
        }
        onToastRequested: function(message) { settingsPage.toastRequested(message) }
        onAddRepositoryRequested: settingsPage.beginAddRepository()
    }

    // 网络存储 (WebDAV)：服务器配置 / 目录浏览 / 上传下载 / 传输队列。
    WebDavPanel {
        id: webDavPanel
        anchors.fill: parent
        theme: settingsPage.theme
        backend: (typeof NativeWebDav !== "undefined") ? NativeWebDav : null
        inputService: settingsPage.inputService
        systemService: settingsPage.systemService
        profileHint: settingsPage.profileIdHint
        onClosed: {
            if (settingsPage.focusManager) settingsPage.focusManager.popLayer(webDavPanel)
            settingsPage.restorePanelFocus()
        }
    }

    // 开源软件声明 / 第三方许可证
    OpenSourceNoticesPanel {
        id: noticesPanel
        anchors.fill: parent
        theme: settingsPage.theme
        backend: (typeof NativeLicenses !== "undefined") ? NativeLicenses : null
        onClosed: {
            if (settingsPage.focusManager) settingsPage.focusManager.popLayer(noticesPanel)
            settingsPage.restorePanelFocus()
        }
    }

    // 插件管理中心：按需 Loader 懒加载，关闭即销毁释放内存与 CPU
    Loader {
        id: pluginManagerLoader
        anchors.fill: parent
        active: false
        property bool openImportImmediately: false

        onLoaded: {
            if (settingsPage.focusManager && item)
                settingsPage.focusManager.pushLayer(item)
        }

        sourceComponent: PluginManagerPanel {
            theme: settingsPage.theme
            systemService: settingsPage.systemService
            inputService: settingsPage.inputService
            openImportImmediately: pluginManagerLoader.openImportImmediately
            onClosed: {
                if (settingsPage.focusManager)
                    settingsPage.focusManager.popLayer(pluginManagerLoader.item)
                pluginManagerLoader.active = false
                settingsPage.refreshOptionalPlugins()
                settingsPage.restorePanelFocus()
            }
            onToastRequested: function(message) { settingsPage.toastRequested(message) }
        }
    }

    // Home 页壁纸管理面板：按需 Loader 懒加载，关闭即销毁释放预览图缓存
    Loader {
        id: wallpaperPanelLoader
        anchors.fill: parent
        active: false

        onLoaded: {
            if (settingsPage.focusManager && item)
                settingsPage.focusManager.pushLayer(item)
        }

        sourceComponent: WallpaperPanel {
            theme: settingsPage.theme
            systemService: settingsPage.systemService
            onClosed: {
                if (settingsPage.focusManager && wallpaperPanelLoader.item)
                    settingsPage.focusManager.popLayer(wallpaperPanelLoader.item)
                wallpaperPanelLoader.active = false
                settingsPage.restorePanelFocus()
            }
            onToastRequested: function(message) { settingsPage.toastRequested(message) }
        }
    }

    // 本地更新包选择器：适配遥控器/手柄/方向键，按需懒加载
    Loader {
        id: localUpdatePickerLoader
        anchors.fill: parent
        active: false

        onLoaded: {
            if (settingsPage.focusManager && item)
                settingsPage.focusManager.pushLayer(item)
        }

        sourceComponent: LocalUpdatePicker {
            theme: settingsPage.theme
            onSelected: function(path) {
                if (settingsPage.focusManager && localUpdatePickerLoader.item)
                    settingsPage.focusManager.popLayer(localUpdatePickerLoader.item)
                localUpdatePickerLoader.active = false
                if (settingsPage.updateService)
                    settingsPage.updateService.inspectLocalPackage(path)
                settingsPage.toastRequested("正在校验本地更新包…")
                settingsPage.restorePanelFocus()
            }
            onCancelled: {
                if (settingsPage.focusManager && localUpdatePickerLoader.item)
                    settingsPage.focusManager.popLayer(localUpdatePickerLoader.item)
                localUpdatePickerLoader.active = false
                settingsPage.restorePanelFocus()
            }
        }
    }

    Connections {
        target: settingsPage.updateService
        enabled: settingsPage.updateService !== null
        function onUpdateFinished(ok, message) {
            settingsPage.toastRequested(message)
        }
    }

    // 按键录制 / 冲突确认居中弹窗（避免在 Flickable 内滚动丢失）
    FocusScope {
        id: keyCaptureModalFocus
        anchors.fill: parent
        visible: settingsPage.keyCaptureModalOpen
        focus: settingsPage.keyCaptureModalOpen
        z: 95

        Keys.onPressed: function(event) {
            var ctrl = inputControlLoader.item
            if (!ctrl) return
            if (ctrl.capturingAction !== "" && ctrl.sectionMode === "keyboard_mouse") {
                if (ctrl.submitKeyboardCaptureEvent(event)) {
                    event.accepted = true
                    return
                }
            }
            if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) {
                settingsPage.handleBack()
                event.accepted = true
            } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
                settingsPage.handleDpadLeft()
                event.accepted = true
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                settingsPage.handleButtonA()
                event.accepted = true
            }
        }

        Rectangle {
            anchors.fill: parent
            color: Qt.rgba(0.10, 0.09, 0.08, 0.42)
        }

        Rectangle {
            anchors.centerIn: parent
            width: Math.round(520 * settingsPage.theme.uiScale)
            implicitHeight: capModalCol.implicitHeight + Math.round(48 * settingsPage.theme.uiScale)
            radius: Math.round(18 * settingsPage.theme.uiScale)
            color: settingsPage.theme.paperElevated
            border.width: 1
            border.color: settingsPage.theme.hairline

            Column {
                id: capModalCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: Math.round(28 * settingsPage.theme.uiScale)
                spacing: Math.round(16 * settingsPage.theme.uiScale)

                readonly property var ctrl: inputControlLoader.item
                readonly property bool isConflict: Boolean(ctrl && ctrl.conflictKey !== "")

                Text {
                    width: parent.width
                    text: capModalCol.isConflict
                          ? "按键冲突确认"
                          : ("录制「" + (capModalCol.ctrl ? capModalCol.ctrl.deviceLabel(capModalCol.ctrl.sectionMode) : "") + "」按键")
                    font.family: settingsPage.theme.fontFamily
                    font.pixelSize: Math.round(20 * settingsPage.theme.uiScale)
                    font.weight: Font.DemiBold
                    color: settingsPage.theme.ink
                }

                Text {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: {
                        var c = capModalCol.ctrl
                        if (!c) return ""
                        if (capModalCol.isConflict)
                            return "按键 " + c.conflictKey + " 已被「" + c.actionLabel(c.conflictAction) + "」占用，是否覆盖？"
                        return "请按下「" + c.deviceLabel(c.sectionMode) + "」上的按键以绑定「" + c.actionLabel(c.capturingAction) + "」（10 秒超时自动取消）"
                    }
                    font.family: settingsPage.theme.fontFamily
                    font.pixelSize: Math.round(14.5 * settingsPage.theme.uiScale)
                    color: settingsPage.theme.inkSecondary
                }

                Row {
                    anchors.right: parent.right
                    spacing: Math.round(12 * settingsPage.theme.uiScale)

                    ActionPillButton {
                        visible: capModalCol.isConflict
                        theme: settingsPage.theme
                        label: "覆盖"
                        variant: "primary"
                        focused: settingsPage.keyCaptureConflictIndex === 0
                        minWidth: Math.round(96 * settingsPage.theme.uiScale)
                        onActivated: {
                            if (capModalCol.ctrl) capModalCol.ctrl.confirmOverwriteConflict()
                        }
                    }

                    ActionPillButton {
                        theme: settingsPage.theme
                        label: "取消"
                        focused: !capModalCol.isConflict || settingsPage.keyCaptureConflictIndex === 1
                        minWidth: Math.round(96 * settingsPage.theme.uiScale)
                        onActivated: {
                            if (!capModalCol.ctrl) return
                            if (capModalCol.isConflict) capModalCol.ctrl.dismissConflict()
                            else capModalCol.ctrl.cancelCapture()
                        }
                    }
                }
            }
        }
    }

    Component.onCompleted: {
        // 与媒体引擎当前设置保持同步
        if (typeof NativeMediaEngine !== "undefined" && NativeMediaEngine) {
            _mockHwdec = NativeMediaEngine.hwdecEnabled
            _mockResume = NativeMediaEngine.resumeEnabled
        }
        Qt.callLater(function() {
            if (typeof settingsPage === "undefined" || !settingsPage
                    || typeof settingsPage.categoryAllowed !== "function")
                return
            if (!settingsPage.categoryAllowed(settingsPage.currentCategoryIndex))
                settingsPage.selectCategory(settingsPage.firstAllowedCategory())
        })
    }
}
