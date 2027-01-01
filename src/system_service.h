#pragma once

#include <QObject>
#include <QString>
#include <QVariantMap>
#include <QVariantList>
#include <QProcess>
#include <QTimer>
#include <QSettings>
#include <QStorageInfo>
#include <QtDBus/QDBusConnection>
#include <QtDBus/QDBusInterface>
#include <QtDBus/QDBusObjectPath>
#include <QtDBus/QDBusPendingCallWatcher>
#include <QtDBus/QDBusServiceWatcher>
#include <QSet>
#include <QSocketNotifier>

class GamepadManager;

// =============================================================================
// Aetheris 观澜 · Loran - 真实操作系统底层服务管理器 (SystemService)
// =============================================================================
// 职责：
// 1. 真实系统音量与静音管理：异步调度 PipeWire (wpctl) / PulseAudio (pactl)；
// 2. 真实系统网络状态监控与控制：NetworkManager DBus + nmcli Wi-Fi 扫描与连接、
//    本地 IPv4、有线状态、MAC 地址、网关与网络诊断；
// 3. 真实系统电源管理：通过 systemd-logind 异步请求关机、重启与待机休眠；
// 4. 真实硬件与系统规格核验：CPU、内存、主存储容量与占用率、Linux 内核版本、
//    宿主发行版、开机时长、输入设备与 USB 存储设备识别与安全弹出；
// 5. 真实显示与空闲待机管理：物理分辨率、多分辨率模式列表与 xset 空闲休眠；
// 6. 个性化设置持久化：QSettings 持久化配置、时间格式、动效速度、出厂重置；
// 7. 系统更新与维护：诚实更新状态检查与底层服务健康自检。
// =============================================================================

class SystemService : public QObject
{
    Q_OBJECT

    // -------------------------------------------------------------------------
    // 1. 原有音频与基础网络/电源属性 (保持向后兼容)
    // -------------------------------------------------------------------------
    Q_PROPERTY(int volume READ volume NOTIFY volumeChanged)
    Q_PROPERTY(bool isMuted READ isMuted NOTIFY volumeChanged)
    Q_PROPERTY(QString audioBackend READ audioBackend NOTIFY audioBackendChanged)

    Q_PROPERTY(bool networkConnected READ networkConnected NOTIFY networkStatusChanged)
    Q_PROPERTY(QString networkType READ networkType NOTIFY networkStatusChanged)
    Q_PROPERTY(QString networkName READ networkName NOTIFY networkStatusChanged)
    Q_PROPERTY(QString ipAddress READ ipAddress NOTIFY networkStatusChanged)
    Q_PROPERTY(QString primaryType READ primaryType NOTIFY networkStatusChanged)
    Q_PROPERTY(QString primaryState READ primaryState NOTIFY networkStatusChanged)
    Q_PROPERTY(QString wiredState READ wiredState NOTIFY networkStatusChanged)
    Q_PROPERTY(QString wirelessState READ wirelessState NOTIFY networkStatusChanged)
    Q_PROPERTY(QString networkInterface READ networkInterface NOTIFY networkStatusChanged)
    Q_PROPERTY(QString ssid READ ssid NOTIFY networkStatusChanged)
    Q_PROPERTY(int signalStrength READ signalStrength NOTIFY networkStatusChanged)
    Q_PROPERTY(bool hasWired READ hasWired NOTIFY networkStatusChanged)
    Q_PROPERTY(bool hasWireless READ hasWireless NOTIFY networkStatusChanged)
    Q_PROPERTY(bool wirelessEnabled READ wirelessEnabled NOTIFY networkStatusChanged)
    Q_PROPERTY(bool dualConnected READ dualConnected NOTIFY networkStatusChanged)
    Q_PROPERTY(QString networkSource READ networkSource NOTIFY networkStatusChanged)

    Q_PROPERTY(bool canPowerOff READ canPowerOff NOTIFY powerCapabilitiesChanged)
    Q_PROPERTY(bool canReboot READ canReboot NOTIFY powerCapabilitiesChanged)
    Q_PROPERTY(bool canSuspend READ canSuspend NOTIFY powerCapabilitiesChanged)
    Q_PROPERTY(QString suspendUnavailableReason READ suspendUnavailableReason NOTIFY powerCapabilitiesChanged)
    Q_PROPERTY(bool isTestMockMode READ isTestMockMode WRITE setTestMockMode NOTIFY testMockModeChanged)

    // -------------------------------------------------------------------------
    // 2. 真实硬件与关于本机规格属性
    // -------------------------------------------------------------------------
    Q_PROPERTY(QString cpuModel READ cpuModel NOTIFY hardwareInfoChanged)
    Q_PROPERTY(int cpuCores READ cpuCores NOTIFY hardwareInfoChanged)
    Q_PROPERTY(QString memoryTotal READ memoryTotal NOTIFY hardwareInfoChanged)
    Q_PROPERTY(QString memoryUsed READ memoryUsed NOTIFY hardwareInfoChanged)
    Q_PROPERTY(QString memoryFree READ memoryFree NOTIFY hardwareInfoChanged)
    Q_PROPERTY(int memoryUsagePercent READ memoryUsagePercent NOTIFY hardwareInfoChanged)

    Q_PROPERTY(QString storageTotal READ storageTotal NOTIFY hardwareInfoChanged)
    Q_PROPERTY(QString storageFree READ storageFree NOTIFY hardwareInfoChanged)
    Q_PROPERTY(int storageUsagePercent READ storageUsagePercent NOTIFY hardwareInfoChanged)

    Q_PROPERTY(QString kernelVersion READ kernelVersion CONSTANT)
    Q_PROPERTY(QString osDistribution READ osDistribution CONSTANT)
    Q_PROPERTY(QString gpuRenderer READ gpuRenderer NOTIFY hardwareInfoChanged)
    Q_PROPERTY(QString systemUptime READ systemUptime NOTIFY hardwareInfoChanged)

    // -------------------------------------------------------------------------
    // 3. 真实显示与大屏适配属性
    // -------------------------------------------------------------------------
    Q_PROPERTY(QString currentResolution READ currentResolution NOTIFY displayChanged)
    Q_PROPERTY(QVariantList availableResolutions READ availableResolutions NOTIFY displayChanged)
    Q_PROPERTY(QString displayConnector READ displayConnector NOTIFY displayChanged)
    Q_PROPERTY(int refreshRate READ refreshRate NOTIFY displayChanged)
    Q_PROPERTY(QString displayBackend READ displayBackend NOTIFY displayChanged)
    // 含刷新率的完整模式列表（供分辨率选择器显示 60/50/24Hz 等）。
    Q_PROPERTY(QVariantList availableDisplayModes READ availableDisplayModes NOTIFY displayChanged)
    // 已持久化、将在下次会话启动时自动应用的模式（空 = 未设置）。
    Q_PROPERTY(QString persistedDisplayMode READ persistedDisplayMode NOTIFY displayChanged)
    Q_PROPERTY(QString displayConfigPath READ displayConfigPath CONSTANT)

    // -------------------------------------------------------------------------
    // 4. 音频拓展属性 (输出设备列表、麦克风)
    // -------------------------------------------------------------------------
    Q_PROPERTY(QVariantList audioOutputDevices READ audioOutputDevices NOTIFY audioDevicesChanged)
    Q_PROPERTY(QVariantList audioInputDevices READ audioInputDevices NOTIFY audioDevicesChanged)
    Q_PROPERTY(QString currentOutputDevice READ currentOutputDevice NOTIFY audioDevicesChanged)
    Q_PROPERTY(int micVolume READ micVolume NOTIFY micStatusChanged)
    Q_PROPERTY(bool isMicMuted READ isMicMuted NOTIFY micStatusChanged)

    // -------------------------------------------------------------------------
    // 5. 网络拓展属性 (Wi-Fi 扫描、网关、DNS、MAC)
    // -------------------------------------------------------------------------
    Q_PROPERTY(QVariantList wifiNetworks READ wifiNetworks NOTIFY wifiScanFinished)
    Q_PROPERTY(bool isWifiScanning READ isWifiScanning NOTIFY wifiScanningChanged)
    Q_PROPERTY(QVariantMap wiredDetails READ wiredDetails NOTIFY networkStatusChanged)
    Q_PROPERTY(QVariantMap wirelessDetails READ wirelessDetails NOTIFY networkStatusChanged)
    Q_PROPERTY(QString gateway READ gateway NOTIFY networkStatusChanged)
    Q_PROPERTY(QString dnsServer READ dnsServer NOTIFY networkStatusChanged)
    Q_PROPERTY(QString macAddress READ macAddress NOTIFY networkStatusChanged)

    // -------------------------------------------------------------------------
    // 6. 外设、存储与输入设备属性
    // -------------------------------------------------------------------------
    Q_PROPERTY(QVariantList storageDevices READ storageDevices NOTIFY peripheralsChanged)
    Q_PROPERTY(QVariantList connectedInputDevices READ connectedInputDevices NOTIFY peripheralsChanged)
    Q_PROPERTY(bool bluetoothAvailable READ bluetoothAvailable NOTIFY peripheralsChanged)
    Q_PROPERTY(QVariantList bluetoothDevices READ bluetoothDevices NOTIFY peripheralsChanged)

    // -------------------------------------------------------------------------
    // 7. 个性化持久化属性 (QSettings)
    // -------------------------------------------------------------------------
    Q_PROPERTY(bool timeFormat24h READ timeFormat24h WRITE setTimeFormat24h NOTIFY settingsChanged)
    Q_PROPERTY(QString timeZone READ timeZone NOTIFY timeStatusChanged)
    Q_PROPERTY(bool ntpEnabled READ ntpEnabled NOTIFY timeStatusChanged)
    Q_PROPERTY(bool ntpSynchronized READ ntpSynchronized NOTIFY timeStatusChanged)
    Q_PROPERTY(QStringList availableTimeZones READ availableTimeZones CONSTANT)
    Q_PROPERTY(int screensaverTimeoutMinutes READ screensaverTimeoutMinutes WRITE setScreensaverTimeoutMinutes NOTIFY settingsChanged)
    Q_PROPERTY(bool showOverscanGuides READ showOverscanGuides WRITE setShowOverscanGuides NOTIFY settingsChanged)
    Q_PROPERTY(QString themeMode READ themeMode WRITE setThemeMode NOTIFY settingsChanged)
    Q_PROPERTY(QString language READ language WRITE setLanguage NOTIFY settingsChanged)
    Q_PROPERTY(QString motionSpeed READ motionSpeed WRITE setMotionSpeed NOTIFY settingsChanged)
    Q_PROPERTY(bool showTopShelf READ showTopShelf WRITE setShowTopShelf NOTIFY settingsChanged)
    Q_PROPERTY(bool autoLoginEnabled READ autoLoginEnabled WRITE setAutoLoginEnabled NOTIFY settingsChanged)
    Q_PROPERTY(QString wallpaperId READ wallpaperId NOTIFY wallpaperChanged)
    Q_PROPERTY(QString wallpaperDirectory READ wallpaperDirectory CONSTANT)
    Q_PROPERTY(QVariantList wallpaperCatalog READ wallpaperCatalog NOTIFY wallpaperChanged)
    Q_PROPERTY(QVariantMap currentWallpaper READ currentWallpaper NOTIFY wallpaperChanged)
    Q_PROPERTY(QString wallpaperNotice READ wallpaperNotice NOTIFY wallpaperChanged)

    // -------------------------------------------------------------------------
    // 8. 当前本地用户上下文
    // -------------------------------------------------------------------------
    Q_PROPERTY(QVariantMap currentUser READ currentUser NOTIFY currentUserChanged)

    // -------------------------------------------------------------------------
    // 9. 维护与诊断属性
    // -------------------------------------------------------------------------
    Q_PROPERTY(QVariantMap systemHealth READ systemHealth NOTIFY systemHealthChanged)
    Q_PROPERTY(QVariantList diagnosticLogs READ diagnosticLogs NOTIFY diagnosticsChanged)
    Q_PROPERTY(QVariantMap updateInfo READ updateInfo NOTIFY updateInfoChanged)

public:
    explicit SystemService(QObject *parent = nullptr);
    ~SystemService() override;

    // 绑定纯 Rust 输入与音频守护进程转发层（启用串行原子静音/音量队列）
    void setInputDaemon(GamepadManager *inputDaemon);

    // Getters 基础
    int volume() const { return m_volume; }
    bool isMuted() const { return m_isMuted; }
    QString audioBackend() const { return m_audioBackend; }

    bool networkConnected() const { return m_networkConnected; }
    QString networkType() const { return m_networkType; }
    QString networkName() const { return m_networkName; }
    QString ipAddress() const { return m_ipAddress; }
    QString primaryType() const { return m_primaryType; }
    QString primaryState() const { return m_primaryState; }
    QString wiredState() const { return m_wiredState; }
    QString wirelessState() const { return m_wirelessState; }
    QString networkInterface() const { return m_networkInterface; }
    QString ssid() const { return m_ssid; }
    int signalStrength() const { return m_signalStrength; }
    bool hasWired() const { return m_hasWired; }
    bool hasWireless() const { return m_hasWireless; }
    bool wirelessEnabled() const { return m_wirelessEnabled; }
    bool dualConnected() const { return m_dualConnected; }
    QString networkSource() const { return m_networkSource; }

    bool canPowerOff() const { return m_canPowerOff; }
    bool canReboot() const { return m_canReboot; }
    bool canSuspend() const { return m_canSuspend; }
    QString suspendUnavailableReason() const { return m_suspendUnavailableReason; }

    bool isTestMockMode() const { return m_testMockMode; }
    void setTestMockMode(bool enabled);

    // Getters 硬件
    QString cpuModel() const { return m_cpuModel; }
    int cpuCores() const { return m_cpuCores; }
    QString memoryTotal() const { return m_memoryTotal; }
    QString memoryUsed() const { return m_memoryUsed; }
    QString memoryFree() const { return m_memoryFree; }
    int memoryUsagePercent() const { return m_memoryUsagePercent; }
    QString storageTotal() const { return m_storageTotal; }
    QString storageFree() const { return m_storageFree; }
    int storageUsagePercent() const { return m_storageUsagePercent; }
    QString kernelVersion() const { return m_kernelVersion; }
    QString osDistribution() const { return m_osDistribution; }
    QString gpuRenderer() const { return m_gpuRenderer; }
    QString systemUptime() const { return m_systemUptime; }

    // Getters 显示
    QString currentResolution() const { return m_currentResolution; }
    QVariantList availableResolutions() const { return m_availableResolutions; }
    QVariantList availableDisplayModes() const { return m_availableDisplayModes; }
    QString displayConnector() const { return m_displayConnector; }
    int refreshRate() const { return m_refreshRate; }
    QString displayBackend() const { return m_displayBackend; }
    QString persistedDisplayMode() const { return m_persistedDisplayMode; }
    QString displayConfigPath() const;

    // Getters 音频拓展
    QVariantList audioOutputDevices() const { return m_audioOutputDevices; }
    QVariantList audioInputDevices() const { return m_audioInputDevices; }
    QString currentOutputDevice() const { return m_currentOutputDevice; }
    int micVolume() const { return m_micVolume; }
    bool isMicMuted() const { return m_isMicMuted; }

    // Getters 网络拓展
    QVariantList wifiNetworks() const { return m_wifiNetworks; }
    bool isWifiScanning() const { return m_isWifiScanning; }
    QVariantMap wiredDetails() const { return m_wiredDetails; }
    QVariantMap wirelessDetails() const { return m_wirelessDetails; }
    QString gateway() const { return m_gateway; }
    QString dnsServer() const { return m_dnsServer; }
    QString macAddress() const { return m_macAddress; }

    // Getters 外设与存储
    QVariantList storageDevices() const { return m_storageDevices; }
    QVariantList connectedInputDevices() const { return m_connectedInputDevices; }
    bool bluetoothAvailable() const { return m_bluetoothAvailable; }
    QVariantList bluetoothDevices() const { return m_bluetoothDevices; }

    // Getters 个性化持久化
    bool timeFormat24h() const { return m_timeFormat24h; }
    QString timeZone() const { return m_timeZone; }
    bool ntpEnabled() const { return m_ntpEnabled; }
    bool ntpSynchronized() const { return m_ntpSynchronized; }
    QStringList availableTimeZones() const;
    void setTimeFormat24h(bool v);
    int screensaverTimeoutMinutes() const { return m_screensaverTimeoutMinutes; }
    void setScreensaverTimeoutMinutes(int v);
    bool showOverscanGuides() const { return m_showOverscanGuides; }
    void setShowOverscanGuides(bool v);
    QString themeMode() const { return m_themeMode; }
    void setThemeMode(const QString &v);
    QString language() const { return m_language; }
    void setLanguage(const QString &v);
    QString motionSpeed() const { return m_motionSpeed; }
    void setMotionSpeed(const QString &v);
    bool showTopShelf() const { return m_showTopShelf; }
    void setShowTopShelf(bool v);
    bool autoLoginEnabled() const { return m_autoLoginEnabled; }
    void setAutoLoginEnabled(bool v);

    // Getters 壁纸
    QString wallpaperId() const { return m_wallpaperId; }
    QString wallpaperDirectory() const { return m_wallpaperDir; }
    QVariantList wallpaperCatalog() const;
    QVariantMap currentWallpaper() const;
    QString wallpaperNotice() const { return m_wallpaperNotice; }

    // Getters 用户管理
    QVariantMap currentUser() const { return m_currentUser; }

    // Getters 维护诊断
    QVariantMap systemHealth() const { return m_systemHealth; }
    QVariantList diagnosticLogs() const { return m_diagnosticLogs; }
    QVariantMap updateInfo() const { return m_updateInfo; }

    // QML 暴露操作接口 (Q_INVOKABLE)
    Q_INVOKABLE void refreshAllStatus();

    // 1. 音频
    Q_INVOKABLE void adjustVolume(int delta);
    Q_INVOKABLE void setVolume(int level);
    Q_INVOKABLE void toggleMute();
    Q_INVOKABLE void refreshVolume();
    Q_INVOKABLE void setMicVolume(int level);
    Q_INVOKABLE void toggleMicMute();
    Q_INVOKABLE void setDefaultOutputDevice(const QString &deviceId);
    Q_INVOKABLE void playTestSound();

    // 2. 网络
    Q_INVOKABLE void refreshNetworkStatus();
    Q_INVOKABLE void scanWifiNetworks();
    Q_INVOKABLE void connectWifi(const QString &ssid, const QString &password);
    Q_INVOKABLE void setWirelessEnabled(bool enabled);
    Q_INVOKABLE void disconnectWired();
    Q_INVOKABLE void disconnectWifi();
    Q_INVOKABLE void disconnectNetwork();
    Q_INVOKABLE void runNetworkDiagnostic();

    // 2.1 日期与时间
    Q_INVOKABLE QVariantMap setTimeZone(const QString &timeZoneId);
    Q_INVOKABLE QVariantMap setNtpEnabled(bool enabled);
    Q_INVOKABLE void refreshTimeStatus();

    // 3. 电源
    Q_INVOKABLE void requestPowerOff();
    Q_INVOKABLE void requestReboot();
    Q_INVOKABLE void requestSuspend();

    // 4. 显示与待机
    Q_INVOKABLE void refreshDisplayInfo();
    // res 支持 "1920x1080" 或完整 "1920x1080@60.000000Hz"。
    Q_INVOKABLE void setDisplayResolution(const QString &res);
    Q_INVOKABLE void applyIdleTimeout(int minutes);
    // 重新应用已持久化的模式（会话脚本不可用时的 Shell 兜底）。
    Q_INVOKABLE bool applyPersistedDisplayResolution();
    // 清除持久化偏好，回到合成器首选模式。
    Q_INVOKABLE void clearPersistedDisplayResolution();

    // 5. 外设与存储
    Q_INVOKABLE void refreshPeripherals();
    Q_INVOKABLE bool ejectStorage(const QString &mountPointOrDev);
    Q_INVOKABLE void scanBluetoothDevices();

    // 6. 个性化设置保存与恢复默认
    Q_INVOKABLE void saveSetting(const QString &key, const QVariant &value);
    Q_INVOKABLE QVariant getSetting(const QString &key, const QVariant &defaultValue = QVariant()) const;
    Q_INVOKABLE void resetAllSettings();
    Q_INVOKABLE void clearAppCache();

    // 6.1 壁纸管理（支持默认条纹、浅色预设与本地 JPG/JPEG/PNG/WebP 导入删除）
    Q_INVOKABLE bool setWallpaper(const QString &wallpaperId);
    Q_INVOKABLE QVariantMap importWallpaper(const QString &sourcePath);
    Q_INVOKABLE QVariantMap removeWallpaper(const QString &wallpaperId);
    Q_INVOKABLE void handleWallpaperLoadError(const QString &wallpaperId);
    Q_INVOKABLE void clearWallpaperNotice();

    // 7. 基础系统权限与配置路径（单用户本地模式）
    Q_INVOKABLE bool isAppAllowed(const QString &appId) const;
    Q_INVOKABLE QVariantMap systemCapabilities() const;
    Q_INVOKABLE bool canModifySetting(const QString &key) const;
    Q_INVOKABLE bool canAccessContent(const QString &rating) const;
    Q_INVOKABLE QString settingsPath() const;

    // 7.5 可选插件宿主边界（仅转发到 Rust aetheris-plugin-host，不含插件业务逻辑）
    Q_INVOKABLE QVariantList installedPlugins() const;
    Q_INVOKABLE QVariantMap invokePluginAction(const QString &pluginId,
                                               const QString &action,
                                               const QVariantMap &payload = {}) const;
    Q_INVOKABLE QVariantMap pluginHostStatus() const;
    Q_INVOKABLE QVariantMap pluginPreflight(const QString &source) const;
    Q_INVOKABLE void pluginInstallAsync(const QString &source,
                                        bool approve,
                                        bool enable,
                                        bool preserveConfig);
    Q_INVOKABLE QVariantMap pluginUninstall(const QString &pluginId,
                                            bool purgeData,
                                            bool cascadeDisable) const;
    Q_INVOKABLE QVariantMap pluginSetEnabled(const QString &pluginId,
                                             bool enabled,
                                             bool cascade = false) const;
    Q_INVOKABLE QVariantMap pluginQuarantine(const QString &pluginId) const;
    Q_INVOKABLE QVariantMap pluginDisableErrored() const;
    Q_INVOKABLE QVariantMap pluginSetSafeMode(bool enabled) const;
    Q_INVOKABLE QVariantMap pluginGetSettings(const QString &pluginId) const;
    Q_INVOKABLE QVariantMap pluginSetConfig(const QString &pluginId,
                                            const QVariantMap &values) const;
    Q_INVOKABLE QVariantMap pluginResetConfig(const QString &pluginId) const;
    Q_INVOKABLE QVariantList pluginEntrypoints(const QString &kind = QString()) const;
    Q_INVOKABLE QVariantMap pluginBrowseLocal(const QString &path = QString()) const;

    // 8. 系统自检与更新
    Q_INVOKABLE void checkSystemUpdates();
    Q_INVOKABLE void installSystemUpdates();
    Q_INVOKABLE void refreshDiagnostics();

signals:
    void volumeChanged(int volume, bool isMuted);
    void audioBackendChanged(const QString &backend);
    void networkStatusChanged(bool connected, const QString &type, const QString &name, const QString &ip);
    void powerCapabilitiesChanged();
    void powerActionTriggered(const QString &action);
    void serviceError(const QString &service, const QString &errorMessage);
    void serviceMessage(const QString &category, const QString &message);
    void testMockModeChanged(bool enabled);

    void hardwareInfoChanged();
    void displayChanged();
    void audioDevicesChanged();
    void micStatusChanged();
    void wifiScanFinished();
    void wifiScanningChanged(bool scanning);
    void wifiConnectResult(bool success, const QString &message);
    void networkDiagnosticFinished(bool passed, const QString &report);
    void peripheralsChanged();
    void settingsChanged();
    void timeStatusChanged();
    void currentUserChanged();
    void systemHealthChanged();
    void diagnosticsChanged();
    void updateInfoChanged();
    void updateInstallFinished(bool success, const QString &message);
    void pluginInstallProgress(const QString &stage, int percent, const QString &message);
    void pluginInstallFinished(const QVariantMap &result);
    void pluginsChanged();
    void wallpaperChanged();

private slots:
    void onStorageChanged();
    void onNMPropertiesChanged(const QString &interface, const QVariantMap &changedProperties, const QStringList &invalidatedProperties);
    void onNMStateChanged(uint newState);
    void onNMDeviceAdded(const QDBusObjectPath &devicePath);
    void onNMDeviceRemoved(const QDBusObjectPath &devicePath);
    void onNMDeviceStateChanged(uint newState, uint oldState, uint reason);
    void onNetlinkEvent();

private:
    void initAudio();
    void initNetworkManager();
    void initNetlinkMonitor();
    void scheduleNetworkRefresh(int delayMs = 180);
    void subscribeNMDeviceSignals(const QString &devicePath);
    void unsubscribeNMDeviceSignals(const QString &devicePath);
    void refreshNMDeviceSubscriptions();
    void applyNetworkSnapshot(const QJsonObject &snapshot);
    void disconnectInterfaceConnection(const QString &ifaceName, const QString &label);
    void queryNetworkFallbackSysfs();
    void initPowerManager();
    void initHardwareInfo();
    void initSettings();
    void initWallpapers();
    bool saveCustomWallpapersIndex() const;
    void loadCustomWallpapersIndex();
    void rebuildWallpaperCatalog();
    void initStorageMonitor();

    void queryAudioStatusAsync();
    void parseWpctlOutput(const QString &output);
    void parsePactlVolumeOutput(const QString &output);
    void parsePactlMuteOutput(const QString &output);
    void queryAudioDevicesAsync();

    void queryNetworkDetailsAsync();
    void updateLocalIpAddress();
    void queryNetworkRouteDetails();

    void queryHardwareDetails();
    void queryPeripheralsDetails();
    void queryDisplayDetails();
    void queryDisplayDetailsFromDrm(const QString &backend = QStringLiteral("drm-sysfs"));
    void queryDisplayDetailsFromWlr();
    void updateSystemHealth();

    // 状态缓存 - 音频
    GamepadManager *m_inputDaemon = nullptr;
    quint64 m_lastAudioSeq = 0;
    int m_volume = 50;
    bool m_isMuted = false;
    QString m_audioBackend = "unknown";
    QVariantList m_audioOutputDevices;
    QVariantList m_audioInputDevices;
    QString m_currentOutputDevice = "内置扬声器 / 数字输出";
    int m_micVolume = 80;
    bool m_isMicMuted = false;

    // 状态缓存 - 网络
    bool m_networkConnected = false;
    QString m_networkType = QStringLiteral("none");
    QString m_networkName = QStringLiteral("未连接");
    QString m_ipAddress = QStringLiteral("--");
    QString m_primaryType = QStringLiteral("none");
    QString m_primaryState = QStringLiteral("disconnected");
    QString m_wiredState = QStringLiteral("unavailable");
    QString m_wirelessState = QStringLiteral("unavailable");
    QString m_networkInterface;
    QString m_ssid;
    int m_signalStrength = 0;
    bool m_hasWired = false;
    bool m_hasWireless = false;
    bool m_wirelessEnabled = false;
    bool m_dualConnected = false;
    QString m_networkSource = QStringLiteral("sysfs");
    QVariantList m_wifiNetworks;
    bool m_isWifiScanning = false;
    QVariantMap m_wiredDetails;
    QVariantMap m_wirelessDetails;
    QString m_gateway = QStringLiteral("--");
    QString m_dnsServer = QStringLiteral("--");
    QString m_macAddress = QStringLiteral("--");
    QTimer *m_networkRefreshTimer = nullptr;
    QDBusServiceWatcher *m_nmServiceWatcher = nullptr;
    QSet<QString> m_subscribedNMDevices;
    int m_netlinkFd = -1;
    QSocketNotifier *m_netlinkNotifier = nullptr;
    bool m_networkQueryInFlight = false;
    bool m_networkQueryPending = false;

    // 状态缓存 - 电源
    bool m_canPowerOff = false;
    bool m_canReboot = false;
    bool m_canSuspend = false;
    QString m_suspendUnavailableReason = QStringLiteral("当前设备不支持待机");

    // 状态缓存 - 硬件
    QString m_cpuModel = "--";
    int m_cpuCores = 1;
    QString m_memoryTotal = "--";
    QString m_memoryUsed = "--";
    QString m_memoryFree = "--";
    int m_memoryUsagePercent = 0;
    QString m_storageTotal = "--";
    QString m_storageFree = "--";
    int m_storageUsagePercent = 0;
    QString m_kernelVersion;
    QString m_osDistribution;
    QString m_gpuRenderer = "Mesa / Linux DRM Driver";
    QString m_systemUptime = "--";

    // 状态缓存 - 显示
    QString m_currentResolution = "1920x1080";
    QVariantList m_availableResolutions;
    QVariantList m_availableDisplayModes;
    QString m_displayConnector = "Default Screen";
    int m_refreshRate = 60;
    QString m_displayBackend = QStringLiteral("none");
    QString m_persistedDisplayMode;
    QString m_persistedDisplayOutput;
    // 分辨率持久化：只保存经过合成器确认的真实模式，原子写入 0600 文件。
    bool persistDisplayMode(const QString &output, const QString &modeId);
    void loadPersistedDisplayMode();

    // 状态缓存 - 外设
    QVariantList m_storageDevices;
    QTimer *m_storageDebounceTimer = nullptr;
    QTimer *m_audioHotplugTimer = nullptr;
    QTimer *m_displayHotplugTimer = nullptr;
    QTimer *m_audioRetryTimer = nullptr;
    int m_audioRetryAttempts = 0;
    QVariantList m_connectedInputDevices;
    bool m_bluetoothAvailable = false;
    QVariantList m_bluetoothDevices;

    // 状态缓存 - 设置持久化
    bool m_timeFormat24h = true;
    QString m_timeZone;
    bool m_ntpEnabled = false;
    bool m_ntpSynchronized = false;
    int m_screensaverTimeoutMinutes = 15;
    bool m_showOverscanGuides = false;
    QString m_themeMode = "light";
    QString m_language = QStringLiteral("zh_CN");
    QString m_motionSpeed = "normal";
    bool m_showTopShelf = true;
    bool m_autoLoginEnabled = true;
    QSettings *m_settings = nullptr;
    QString m_settingsPath;

    // 状态缓存 - 壁纸
    QString m_wallpaperId = QStringLiteral("default");
    QString m_wallpaperDir;
    QString m_wallpaperNotice;
    QVariantList m_customWallpapers;
    QVariantList m_wallpaperCatalog;

    // 状态缓存 - 当前本地用户
    QVariantMap m_currentUser;

    // 状态缓存 - 维护诊断
    QVariantMap m_systemHealth;
    QVariantList m_diagnosticLogs;
    QVariantMap m_updateInfo;

    // 运行模式标志
    bool m_testMockMode = false;
    // 只有离线测试环境才允许开启模拟电源；QML 不能在生产会话中翻转。
    bool m_testMockModeAllowed = false;
};
