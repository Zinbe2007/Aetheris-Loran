#pragma once

#include <QObject>
#include <QProcess>
#include <QString>
#include <QVariantList>
#include <QtGlobal>

// =============================================================================
// Aetheris 观澜 · Loran - 输入与音频命令转发层 (GamepadManager)
// =============================================================================
// 所有 evdev 设备发现/热插拔、分类、死区、连发、按键单源去重以及
// 音频静音/音量串行队列均已迁入纯 Rust 守护进程 `aetheris-input-daemon`
// （零 Qt/QML 依赖）。本类仅作为极薄的 JSON Lines 转发层。
// =============================================================================

class GamepadManager : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool isConnected READ isConnected NOTIFY connectionChanged)
    Q_PROPERTY(QString deviceName READ deviceName NOTIFY activeDeviceChanged)
    // gamepad | remote | keyboard_mouse | unknown
    Q_PROPERTY(QString activeDeviceType READ activeDeviceType NOTIFY activeDeviceChanged)
    Q_PROPERTY(QString activeDeviceName READ activeDeviceName NOTIFY activeDeviceChanged)
    Q_PROPERTY(QString activeDevicePath READ activeDevicePath NOTIFY activeDeviceChanged)
    Q_PROPERTY(bool gamepadConnected READ gamepadConnected NOTIFY devicesChanged)
    Q_PROPERTY(bool remoteConnected READ remoteConnected NOTIFY devicesChanged)
    Q_PROPERTY(bool evdevHandlesMediaKeys READ evdevHandlesMediaKeys NOTIFY devicesChanged)
    Q_PROPERTY(QVariantList devices READ devices NOTIFY devicesChanged)
    Q_PROPERTY(QVariantList hardwareDevices READ hardwareDevices NOTIFY hardwareDevicesChanged)
    Q_PROPERTY(QString hotplugSource READ hotplugSource NOTIFY hardwareDevicesChanged)
    Q_PROPERTY(bool swapAb READ swapAb NOTIFY controlConfigChanged)
    Q_PROPERTY(bool reserveGuideForSteam READ reserveGuideForSteam NOTIFY controlConfigChanged)
    Q_PROPERTY(QString controlConfigPath READ controlConfigPath NOTIFY controlConfigChanged)
    Q_PROPERTY(QVariantMap effectiveBindings READ effectiveBindings NOTIFY controlConfigChanged)
    Q_PROPERTY(QVariantMap keyCaptureState READ keyCaptureState NOTIFY keyCaptureStateChanged)

public:
    explicit GamepadManager(QObject *parent = nullptr);
    ~GamepadManager() override;

    bool isConnected() const { return !m_devices.isEmpty(); }
    QString deviceName() const { return m_activeDeviceName; }
    QString activeDeviceType() const { return m_activeDeviceType; }
    QString activeDeviceName() const { return m_activeDeviceName; }
    QString activeDevicePath() const { return m_activeDevicePath; }
    bool gamepadConnected() const { return m_gamepadConnected; }
    bool remoteConnected() const { return m_remoteConnected; }
    bool evdevHandlesMediaKeys() const { return m_evdevHandlesMediaKeys; }
    QVariantList devices() const { return m_devices; }
    QVariantList hardwareDevices() const { return m_hardwareDevices; }
    QString hotplugSource() const { return m_hotplugSource; }
    bool swapAb() const { return m_swapAb; }
    bool reserveGuideForSteam() const { return m_reserveGuideForSteam; }
    QString controlConfigPath() const { return m_controlConfigPath; }
    QVariantMap effectiveBindings() const { return m_effectiveBindings; }
    QVariantMap keyCaptureState() const { return m_keyCaptureState; }
    bool isDaemonRunning() const;

    Q_INVOKABLE void simulateButton(const QString &btn);
    Q_INVOKABLE void simulateRemoteButton(const QString &btn);
    Q_INVOKABLE void simulateStick(qreal x, qreal y);
    Q_INVOKABLE void simulateRightStick(qreal x, qreal y);
    Q_INVOKABLE void rescanDevices();
    // 轻量接口分离：仅查询硬件与在线设备清单，不触碰按键映射配置。
    Q_INVOKABLE void refreshHardwareDevices();
    Q_INVOKABLE void reportHumanInput(bool isMouseMove = false);
    Q_INVOKABLE qint64 lastEvdevActionMs() const { return m_lastEvdevActionMs; }

    // 统一输入控制配置（swap_ab / 音量策略 / Steam Guide 保留 / 三端自定义按键 / 防跨设备录键）
    Q_INVOKABLE void refreshControlConfig();
    Q_INVOKABLE void setControlOption(const QString &key, bool value);
    Q_INVOKABLE void setKeyBinding(const QString &deviceType,
                                   const QString &action,
                                   const QString &key,
                                   bool overwrite = false);
    Q_INVOKABLE void resetDeviceBindings(const QString &deviceType);
    Q_INVOKABLE void startKeyCapture(const QString &deviceType, const QString &action);
    Q_INVOKABLE void cancelKeyCapture();
    Q_INVOKABLE void submitExternalCaptureKey(const QString &deviceType, const QString &key);
    Q_INVOKABLE QString bindingFor(const QString &deviceType, const QString &action) const;
    Q_INVOKABLE bool hasBinding(const QString &deviceType, const QString &action) const;

    // 转发给纯 Rust 串行音频命令队列（无竞态、写前实时读取、写后核实）
    bool requestToggleMute();
    bool requestAdjustVolume(int delta);
    bool requestSetVolume(int level);
    bool requestRefreshAudio();

    // 转发给纯 Rust 输入模式持久化与虚拟指针后端
    bool requestResolveInputProfile(const QString &appId,
                                    const QString &desktopFile = QString(),
                                    const QString &categories = QString(),
                                    const QString &execCmd = QString());
    bool requestSetInputProfile(const QString &appId, const QString &mode);
    bool requestGetInputProfiles();
    bool requestSetInputMode(const QString &appId,
                             const QString &mode,
                             bool pointerActive,
                             bool overlayActive);
    bool requestInjectPointerMove(int dx, int dy);

    // 转发给纯 Rust 后台进程生命周期管理器（SIGTERM -> 超时 SIGKILL）
    bool requestRegisterManagedApp(qint64 pid,
                                   const QString &appId,
                                   const QString &displayName,
                                   const QString &icon = QString(),
                                   const QString &desktopFile = QString());
    bool requestUnregisterManagedApp(qint64 pid, const QString &appId);
    bool requestMarkAppForeground(const QString &appId);
    bool requestTerminateManagedApp(qint64 pid,
                                    const QString &appId,
                                    int graceMs = 1500);
    bool requestSyncExternalWindows(const QVariantList &windows);
    bool requestListManagedApps();

signals:
    void dpadLeft();
    void dpadRight();
    void dpadUp();
    void dpadDown();
    void buttonA();
    void buttonB();
    void buttonX();
    void buttonY();
    void buttonL1();
    void buttonR1();
    void buttonGuide();
    void buttonHome();
    void openMultitask();
    void powerPressed();
    void doubleGuide();
    void menuPressed();
    void volumeUp();
    void volumeDown();
    void mutePressed();
    void playPausePressed();
    void controlConfigChanged();
    void keyBindingResult(bool ok,
                          const QString &deviceType,
                          const QString &action,
                          const QString &key,
                          const QString &errorCode,
                          const QString &message,
                          const QString &conflictAction);
    void keyCaptureStateChanged();
    void connectionChanged();
    void devicesChanged();
    void hardwareDevicesChanged();
    void hardwareChanged(const QString &subsystem, const QString &action,
                         const QString &devpath, const QString &devnode);
    void audioDevicesHotplugged();
    void storageHotplugged();
    void displayHotplugged();
    void activeDeviceChanged();
    void keyStateChanged(const QString &action, bool pressed);
    void stickMoved(qreal x, qreal y);
    void rightStickMoved(qreal x, qreal y);
    void audioStateUpdated(const QString &backend, int volume, bool muted, quint64 seq);
    void audioErrorOccurred(const QString &message);
    void inputProfileResolved(const QString &appId,
                              const QString &mode,
                              bool promptRequired,
                              bool isSaved,
                              bool isNativeGamepad,
                              const QString &reason,
                              const QString &backStrategy = QString());
    void inputProfileUpdated(const QString &appId,
                             const QString &mode,
                             bool isSaved);
    void inputProfilesSnapshot(const QString &path,
                               const QVariantMap &profiles,
                               const QStringList &customWhitelist);
    void virtualPointerStatusChanged(bool enabled,
                                     bool active,
                                     const QString &mode,
                                     const QString &appId,
                                     bool uinputReady,
                                     bool grabbed,
                                     const QString &error,
                                     const QString &backStrategy = QString(),
                                     bool keyboardReady = false);
    void managedAppsSnapshot(const QVariantList &apps, const QVariantList &tasks);
    void managedAppExited(qint64 pid, const QString &appId, const QString &signalUsed);

private:
    QString locateDaemonBinary() const;
    void startDaemon();
    void sendCommand(const QJsonObject &cmd);
    void onDaemonReadyRead();
    void onDaemonFinished(int exitCode, QProcess::ExitStatus status);
    void handleDaemonMessage(const QJsonObject &obj);
    void emitAction(const QString &action);

    QProcess *m_daemon = nullptr;
    QByteArray m_readBuffer;
    bool m_stopping = false;
    bool m_restartScheduled = false;

    QVariantList m_devices;
    QVariantList m_hardwareDevices;
    QString m_hotplugSource = QStringLiteral("unknown");
    QString m_activeDeviceType = QStringLiteral("unknown");
    QString m_activeDeviceName;
    QString m_activeDevicePath;
    bool m_gamepadConnected = false;
    bool m_remoteConnected = false;
    bool m_evdevHandlesMediaKeys = false;

    qreal m_stickX = 0.0;
    qreal m_stickY = 0.0;
    qreal m_rstickX = 0.0;
    qreal m_rstickY = 0.0;
    qint64 m_lastHumanReportMs = 0;
    qint64 m_lastEvdevActionMs = 0;

    bool m_swapAb = false;
    bool m_reserveGuideForSteam = false;
    QString m_controlConfigPath;
    QVariantMap m_effectiveBindings;
    QVariantMap m_keyCaptureState;
    void seedDefaultBindings();
};
