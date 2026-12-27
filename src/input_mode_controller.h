#pragma once

#include <QObject>
#include <QPointF>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantMap>

class QWindow;
class AppManager;
class GamepadManager;
class ToplevelWatcher;

// =============================================================================
// InputModeController
// =============================================================================
// Coordinates:
//   1. Wayland foreign-toplevel watcher (active external app_id lifecycle)
//   2. Rust aetheris-input-daemon (input_profiles.json + uinput virtual pointer)
//   3. Wayland layer-shell bottom Action Hint Bar (dynamic exclusiveZone + visibility)
//   4. First-launch native-gamepad prompt dialog and System Menu mode toggle
// =============================================================================

class InputModeController : public QObject
{
    Q_OBJECT

    Q_PROPERTY(QString activeExternalAppId READ activeExternalAppId NOTIFY stateChanged)
    Q_PROPERTY(QString activeExternalAppName READ activeExternalAppName NOTIFY stateChanged)
    Q_PROPERTY(bool hasExternalApp READ hasExternalApp NOTIFY stateChanged)
    // "pointer" | "app_mapped" | "passthrough"
    Q_PROPERTY(QString inputMode READ inputMode NOTIFY stateChanged)
    // "alt_left" | "xf86_back" | "escape"
    Q_PROPERTY(QString activeBackStrategy READ activeBackStrategy NOTIFY stateChanged)
    Q_PROPERTY(bool virtualPointerEnabled READ virtualPointerEnabled NOTIFY stateChanged)
    Q_PROPERTY(bool virtualPointerActive READ virtualPointerActive NOTIFY stateChanged)
    Q_PROPERTY(bool virtualPointerReady READ virtualPointerReady NOTIFY stateChanged)
    Q_PROPERTY(bool virtualKeyboardReady READ virtualKeyboardReady NOTIFY stateChanged)
    Q_PROPERTY(bool gamepadGrabbed READ gamepadGrabbed NOTIFY stateChanged)
    Q_PROPERTY(QString virtualPointerError READ virtualPointerError NOTIFY stateChanged)
    Q_PROPERTY(bool overlayOpen READ overlayOpen NOTIFY stateChanged)
    Q_PROPERTY(bool shellAutoHidden READ shellAutoHidden NOTIFY stateChanged)
    Q_PROPERTY(bool promptVisible READ promptVisible NOTIFY promptChanged)
    Q_PROPERTY(QString promptAppId READ promptAppId NOTIFY promptChanged)
    Q_PROPERTY(QString promptAppName READ promptAppName NOTIFY promptChanged)
    Q_PROPERTY(QString promptReason READ promptReason NOTIFY promptChanged)
    // "system" | "pointer" | "passthrough"
    Q_PROPERTY(QString actionBarMode READ actionBarMode NOTIFY actionBarModeChanged)
    Q_PROPERTY(bool actionBarVisible READ actionBarVisible NOTIFY actionBarStateChanged)
    Q_PROPERTY(int actionBarExclusiveZone READ actionBarExclusiveZone NOTIFY actionBarStateChanged)
    Q_PROPERTY(int actionBarHeight READ actionBarHeight WRITE setActionBarHeight NOTIFY actionBarStateChanged)
    Q_PROPERTY(bool actionBarHasContent READ actionBarHasContent WRITE setActionBarHasContent NOTIFY actionBarContentChanged)
    Q_PROPERTY(bool layerShellActive READ layerShellActive NOTIFY layerShellActiveChanged)
    Q_PROPERTY(bool powerMenuLayerShellActive READ powerMenuLayerShellActive NOTIFY powerMenuLayerShellActiveChanged)
    Q_PROPERTY(bool taskSwitcherLayerShellActive READ taskSwitcherLayerShellActive NOTIFY taskSwitcherLayerShellActiveChanged)
    Q_PROPERTY(bool volumeOsdLayerShellActive READ volumeOsdLayerShellActive NOTIFY volumeOsdLayerShellActiveChanged)
    Q_PROPERTY(bool taskSwitcherOpen READ taskSwitcherOpen NOTIFY taskSwitcherStateChanged)
    Q_PROPERTY(QVariantList runningTasks READ runningTasks NOTIFY runningTasksChanged)
    Q_PROPERTY(int runningTaskCount READ runningTaskCount NOTIFY runningTasksChanged)
    Q_PROPERTY(bool toplevelWatcherAvailable READ toplevelWatcherAvailable NOTIFY toplevelWatcherChanged)
    Q_PROPERTY(QString profileStorePath READ profileStorePath NOTIFY profilesChanged)
    Q_PROPERTY(QVariantMap savedProfiles READ savedProfiles NOTIFY profilesChanged)
    // Unified cursor visibility state machine:
    //   "hidden" | "visible_mouse" | "visible_fallback" | "external_app"
    Q_PROPERTY(bool cursorVisible READ cursorVisible NOTIFY cursorStateChanged)
    Q_PROPERTY(QString cursorVisibilityState READ cursorVisibilityState NOTIFY cursorStateChanged)
    Q_PROPERTY(bool joystickCursorFallback READ joystickCursorFallback WRITE setJoystickCursorFallback NOTIFY cursorStateChanged)
    Q_PROPERTY(int cursorIdleTimeoutMs READ cursorIdleTimeoutMs WRITE setCursorIdleTimeoutMs NOTIFY cursorStateChanged)

public:
    enum class CursorState {
        Hidden,
        VisibleMouse,
        VisibleFallback,
        ExternalApp,
    };
    Q_ENUM(CursorState)

    static constexpr int kCursorIdleTimeoutMs = 10000;
    static constexpr qint64 kTransitionSuppressMs = 260;
    static constexpr qint64 kTransitionJitterSuppressMs = 500;
    static constexpr qint64 kVirtualPointerTailSuppressMs = 450;
    static constexpr qreal kMinWakeDistancePx = 2.0;
    static constexpr qreal kTransitionWakeDistancePx = 8.0;
    InputModeController(AppManager *appManager,
                        GamepadManager *gamepadManager,
                        QObject *parent = nullptr);
    ~InputModeController() override;

    QString activeExternalAppId() const { return m_activeExternalAppId; }
    QString activeExternalAppName() const { return m_activeExternalAppName; }
    bool hasExternalApp() const { return !m_activeExternalAppId.isEmpty(); }
    QString inputMode() const { return m_inputMode; }
    QString activeBackStrategy() const { return m_activeBackStrategy; }
    bool virtualPointerEnabled() const { return m_vpEnabled; }
    bool virtualPointerActive() const { return m_vpActive; }
    bool virtualPointerReady() const { return m_vpReady; }
    bool virtualKeyboardReady() const { return m_vpKeyboardReady; }
    bool gamepadGrabbed() const { return m_gamepadGrabbed; }
    QString virtualPointerError() const { return m_vpError; }
    bool overlayOpen() const { return m_overlayOpen; }
    bool shellAutoHidden() const { return m_shellAutoHidden; }
    bool promptVisible() const { return m_promptVisible; }
    QString promptAppId() const { return m_promptAppId; }
    QString promptAppName() const { return m_promptAppName; }
    QString promptReason() const { return m_promptReason; }
    QString actionBarMode() const { return m_actionBarMode; }
    bool actionBarVisible() const { return m_actionBarVisible; }
    int actionBarExclusiveZone() const { return m_actionBarExclusiveZone; }
    int actionBarHeight() const { return m_actionBarHeight; }
    bool actionBarHasContent() const { return m_actionBarHasContent; }
    bool layerShellActive() const { return m_layerShellActive; }
    bool powerMenuLayerShellActive() const { return m_powerMenuLayerShellActive; }
    bool taskSwitcherLayerShellActive() const { return m_taskSwitcherLayerShellActive; }
    bool volumeOsdLayerShellActive() const { return m_volumeOsdLayerShellActive; }
    bool taskSwitcherOpen() const { return m_taskSwitcherOpen; }
    QVariantList runningTasks() const { return m_runningTasks; }
    int runningTaskCount() const { return m_runningTasks.size(); }
    bool toplevelWatcherAvailable() const;
    QString profileStorePath() const { return m_profileStorePath; }
    QVariantMap savedProfiles() const { return m_savedProfiles; }
    bool cursorVisible() const { return m_cursorState != CursorState::Hidden; }
    QString cursorVisibilityState() const;
    bool joystickCursorFallback() const { return m_joystickCursorFallback; }
    int cursorIdleTimeoutMs() const { return m_cursorIdleTimeoutMs; }
    bool isShellSurfaceActive() const;
    bool shouldSuppressSyntheticMouseMove(qreal globalX, qreal globalY, qint64 nowMs) const;

    void setActionBarHeight(int height);
    void setActionBarHasContent(bool hasContent);
    void setJoystickCursorFallback(bool enabled);
    void setCursorIdleTimeoutMs(int timeoutMs);

    Q_INVOKABLE void attachActionBarWindow(QWindow *window);
    Q_INVOKABLE void attachPowerMenuWindow(QWindow *window);
    Q_INVOKABLE void attachTaskSwitcherWindow(QWindow *window);
    Q_INVOKABLE void attachVolumeOSDWindow(QWindow *window);
    Q_INVOKABLE void setVolumeOsdVisible(bool visible);
    Q_INVOKABLE void setVolumeOsdMargins(int topMargin, int rightMargin);
    Q_INVOKABLE void setTaskSwitcherOpen(bool open);
    Q_INVOKABLE void refreshRunningTasks();
    Q_INVOKABLE bool activateTask(const QString &appId);
    Q_INVOKABLE bool closeTask(qint64 pid, const QString &appId);
    Q_INVOKABLE void wakeCursor();
    Q_INVOKABLE void hideCursorForShellTransition(const QString &reason = QString());
    Q_INVOKABLE void ensureCursorHiddenIfNeeded();
    Q_INVOKABLE void notePointerEnter(qreal globalX, qreal globalY);
    Q_INVOKABLE void handleRealPointerMotion(qreal globalX, qreal globalY);
    Q_INVOKABLE void handleShellPointerActivity();
    Q_INVOKABLE void handleShellKeyboardActivity();
    Q_INVOKABLE void handleControllerActivity(const QString &reason = QString());
    Q_INVOKABLE void startMonitoring();
    Q_INVOKABLE void setOverlayOpen(bool open);
    Q_INVOKABLE void setShellAutoHidden(bool hidden);
    Q_INVOKABLE void choosePromptMode(const QString &mode);
    Q_INVOKABLE void dismissPrompt();
    Q_INVOKABLE void toggleCurrentAppInputMode();
    Q_INVOKABLE void cycleCurrentAppInputMode();
    Q_INVOKABLE void setCurrentAppInputMode(const QString &mode, bool remember = true);
    Q_INVOKABLE void setAppInputMode(const QString &appId, const QString &mode, bool remember = true);
    Q_INVOKABLE void returnToShell();
    Q_INVOKABLE void activateCurrentExternalApp();
    Q_INVOKABLE void closeCurrentExternalApp();
    Q_INVOKABLE void refreshProfiles();
    Q_INVOKABLE bool injectTestPointerMove(int dx, int dy);
    Q_INVOKABLE void simulateExternalApp(const QString &appId, const QString &title = QString());

signals:
    void stateChanged();
    void promptChanged();
    void actionBarModeChanged();
    void actionBarContentChanged();
    void actionBarStateChanged();
    void layerShellActiveChanged();
    void powerMenuLayerShellActiveChanged();
    void taskSwitcherLayerShellActiveChanged();
    void volumeOsdLayerShellActiveChanged();
    void taskSwitcherStateChanged();
    void runningTasksChanged();
    void toplevelWatcherChanged();
    void profilesChanged();
    void raiseShellRequested();
    void lowerShellRequested();
    void shellOverlaysDismissed();
    void cursorStateChanged();
    void modeSwitchedToast(const QString &message);

private slots:
    void onExternalAppActivated(const QString &appId, const QString &title);
    void onExternalAppClosed(const QString &appId);
    void onAppManagerStarted(const QString &appId, const QString &appName);
    void onAppManagerPidStarted(qint64 pid, const QString &appId, const QString &appName,
                                const QString &icon, const QString &desktopFile);
    void onAppManagerExited(const QString &appId, int exitCode);
    void onAppManagerPidExited(qint64 pid, const QString &appId, int exitCode);
    void onManagedAppsSnapshot(const QVariantList &apps, const QVariantList &tasks);
    void onManagedAppExited(qint64 pid, const QString &appId, const QString &signalUsed);
    void onInputProfileResolved(const QString &appId,
                                const QString &mode,
                                bool promptRequired,
                                bool isSaved,
                                bool isNativeGamepad,
                                const QString &reason,
                                const QString &backStrategy);
    void onInputProfileUpdated(const QString &appId,
                               const QString &mode,
                               bool isSaved);
    void onInputProfilesSnapshot(const QString &path,
                                 const QVariantMap &profiles,
                                 const QStringList &customWhitelist);
    void onVirtualPointerStatusChanged(bool enabled,
                                       bool active,
                                       const QString &mode,
                                       const QString &appId,
                                       bool uinputReady,
                                       bool grabbed,
                                       const QString &error,
                                       const QString &backStrategy,
                                       bool keyboardReady);

private:
    static QString normalizeAppId(const QString &raw);
    QVariantMap lookupAppMetadata(const QString &appId) const;
    void resolveForApp(const QString &appId, const QString &title);
    void recomputeAndApply();
    void applyLayerShellProperties();
    void applyPowerMenuLayerShell();
    void applyTaskSwitcherLayerShell();
    void applyVolumeOsdLayerShell();
    void syncExternalWindowsToRust(bool force = false);
    void applyTaskList(const QVariantList &rustTasks);
    void resetToShellState();
    void setCursorState(CursorState next, const QString &reason);
    void applyBlankCursor(bool blank);
    void armSyntheticSuppression(qint64 nowMs, qint64 durationMs = kTransitionSuppressMs);
    void enterExternalAppCursorState(const QString &reason);
    void onCursorIdleTimeout();
    void loadInputDevicePreferences();
    void saveInputDevicePreferences() const;

    AppManager *m_appManager = nullptr;
    GamepadManager *m_gamepadManager = nullptr;
    ToplevelWatcher *m_toplevelWatcher = nullptr;
    QWindow *m_actionBarWindow = nullptr;
    QWindow *m_powerMenuWindow = nullptr;
    QWindow *m_taskSwitcherWindow = nullptr;
    QWindow *m_volumeOsdWindow = nullptr;

    QString m_activeExternalAppId;
    QString m_activeExternalAppName;
    QString m_pendingResolveAppId;
    QString m_lastResolvedAppId;
    QString m_inputMode = QStringLiteral("pointer");
    QString m_activeBackStrategy = QStringLiteral("escape");
    bool m_vpEnabled = false;
    bool m_vpActive = false;
    bool m_vpReady = false;
    bool m_vpKeyboardReady = false;
    bool m_gamepadGrabbed = false;
    QString m_vpError;

    bool m_overlayOpen = false;
    bool m_taskSwitcherOpen = false;
    bool m_shellAutoHidden = false;
    bool m_promptVisible = false;
    QString m_promptAppId;
    QString m_promptAppName;
    QString m_promptReason;

    QString m_actionBarMode = QStringLiteral("system");
    bool m_actionBarVisible = false;
    bool m_actionBarHasContent = false;
    int m_actionBarHeight = 48;
    int m_actionBarExclusiveZone = 0;
    bool m_layerShellActive = false;
    bool m_powerMenuLayerShellActive = false;
    bool m_taskSwitcherLayerShellActive = false;
    bool m_volumeOsdLayerShellActive = false;
    bool m_volumeOsdVisible = false;
    int m_volumeOsdTopMargin = 98;
    int m_volumeOsdRightMargin = 56;
    int m_lastAppliedExclusiveZone = -1;
    bool m_lastAppliedVisible = false;
    bool m_lastAppliedOverlayLayer = false;
    bool m_lastPowerMenuVisible = false;
    bool m_lastTaskSwitcherVisible = false;
    bool m_lastVolumeOsdVisible = false;

    QVariantList m_runningTasks;
    QVariantList m_lastSyncedExternalWindows;
    bool m_hasSyncedExternalWindows = false;
    QString m_lastActiveExternalAppId;

    QString m_profileStorePath;
    QVariantMap m_savedProfiles;
    QStringList m_customWhitelist;

    CursorState m_cursorState = CursorState::Hidden;
    bool m_joystickCursorFallback = false;
    int m_cursorIdleTimeoutMs = kCursorIdleTimeoutMs;
    bool m_blankCursorApplied = false;
    QTimer m_cursorIdleTimer;
    qint64 m_suppressPointerUntilMs = 0;
    qint64 m_lastTransitionMs = 0;
    qint64 m_lastEnterMs = 0;
    qint64 m_lastVirtualPointerStopMs = 0;
    QPointF m_transitionAnchorPos;
    bool m_hasTransitionAnchor = false;
    QPointF m_lastGlobalMousePos;
    bool m_hasLastGlobalMousePos = false;
    bool m_prevVirtualPointerActive = false;
};
