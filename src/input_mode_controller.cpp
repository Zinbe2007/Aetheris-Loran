#include "input_mode_controller.h"

#include "app_manager.h"
#include "gamepad_manager.h"
#include "wayland/toplevel_watcher.h"

#include <QCursor>
#include <QDebug>
#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QGuiApplication>
#include <QMargins>
#include <QSet>
#include <QSettings>
#include <QStandardPaths>
#include <QWindow>
#include <cmath>

#ifdef AETHERIS_HAVE_LAYERSHELLQT
#include <LayerShellQt/Window>
#endif

InputModeController::InputModeController(AppManager *appManager,
                                         GamepadManager *gamepadManager,
                                         QObject *parent)
    : QObject(parent)
    , m_appManager(appManager)
    , m_gamepadManager(gamepadManager)
    , m_toplevelWatcher(new ToplevelWatcher(this))
{
    connect(m_toplevelWatcher, &ToplevelWatcher::availabilityChanged,
            this, &InputModeController::toplevelWatcherChanged);
    connect(m_toplevelWatcher, &ToplevelWatcher::activeExternalAppChanged,
            this, &InputModeController::onExternalAppActivated);
    connect(m_toplevelWatcher, &ToplevelWatcher::externalAppClosed,
            this, &InputModeController::onExternalAppClosed);
    connect(m_toplevelWatcher, &ToplevelWatcher::externalWindowsChanged,
            this, [this]() { syncExternalWindowsToRust(false); });

    if (m_appManager) {
        connect(m_appManager, &AppManager::appStarted,
                this, &InputModeController::onAppManagerStarted);
        connect(m_appManager, &AppManager::appPidStarted,
                this, &InputModeController::onAppManagerPidStarted);
        connect(m_appManager, &AppManager::appExited,
                this, &InputModeController::onAppManagerExited);
        connect(m_appManager, &AppManager::appPidExited,
                this, &InputModeController::onAppManagerPidExited);
    }

    if (m_gamepadManager) {
        connect(m_gamepadManager, &GamepadManager::inputProfileResolved,
                this, &InputModeController::onInputProfileResolved);
        connect(m_gamepadManager, &GamepadManager::inputProfileUpdated,
                this, &InputModeController::onInputProfileUpdated);
        connect(m_gamepadManager, &GamepadManager::inputProfilesSnapshot,
                this, &InputModeController::onInputProfilesSnapshot);
        connect(m_gamepadManager, &GamepadManager::virtualPointerStatusChanged,
                this, &InputModeController::onVirtualPointerStatusChanged);
        connect(m_gamepadManager, &GamepadManager::managedAppsSnapshot,
                this, &InputModeController::onManagedAppsSnapshot);
        connect(m_gamepadManager, &GamepadManager::managedAppExited,
                this, &InputModeController::onManagedAppExited);

        // Any gamepad/remote takeover while inside Shell (Home / TaskSwitcher / PowerMenu)
        // immediately hides the cursor and resets the idle timer unless explicit joystick
        // cursor fallback mode is enabled.
        auto onCtrlAction = [this]() { handleControllerActivity(QStringLiteral("controller_action")); };
        connect(m_gamepadManager, &GamepadManager::dpadLeft, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::dpadRight, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::dpadUp, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::dpadDown, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::buttonA, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::buttonB, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::buttonX, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::buttonY, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::buttonL1, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::buttonR1, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::buttonHome, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::buttonGuide, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::openMultitask, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::powerPressed, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::menuPressed, this, onCtrlAction);
        connect(m_gamepadManager, &GamepadManager::stickMoved, this, [this](qreal x, qreal y) {
            if (qAbs(x) > 0.25 || qAbs(y) > 0.25)
                handleControllerActivity(QStringLiteral("stick_moved"));
        });
        connect(m_gamepadManager, &GamepadManager::rightStickMoved, this, [this](qreal x, qreal y) {
            if (qAbs(x) > 0.25 || qAbs(y) > 0.25)
                handleControllerActivity(QStringLiteral("right_stick_moved"));
        });
    }

    loadInputDevicePreferences();
    m_cursorIdleTimer.setSingleShot(true);
    m_cursorIdleTimer.setInterval(qMax(1, m_cursorIdleTimeoutMs));
    connect(&m_cursorIdleTimer, &QTimer::timeout,
            this, &InputModeController::onCursorIdleTimeout);
}

InputModeController::~InputModeController()
{
    m_cursorIdleTimer.stop();
    applyBlankCursor(false);
    if (m_gamepadManager)
        m_gamepadManager->requestSetInputMode(QString(), QStringLiteral("pointer"), false, false);
}

bool InputModeController::toplevelWatcherAvailable() const
{
    return m_toplevelWatcher && m_toplevelWatcher->isAvailable();
}

QString InputModeController::normalizeAppId(const QString &raw)
{
    QString s = raw.trimmed().toLower();
    if (s.endsWith(QStringLiteral(".desktop")))
        s.chop(8);
    return s.trimmed();
}

QVariantMap InputModeController::lookupAppMetadata(const QString &appId) const
{
    if (!m_appManager || appId.isEmpty())
        return {};
    const QString norm = normalizeAppId(appId);
    QVariantMap info = m_appManager->getAppInfo(appId);
    if (info.isEmpty())
        info = m_appManager->getAppInfo(norm);
    if (info.isEmpty())
        info = m_appManager->getAppInfo(norm + QStringLiteral(".desktop"));
    return info;
}

void InputModeController::setActionBarHeight(int height)
{
    const int clamped = qMax(0, height);
    if (m_actionBarHeight == clamped)
        return;
    m_actionBarHeight = clamped;
    recomputeAndApply();
}

void InputModeController::setActionBarHasContent(bool hasContent)
{
    if (m_actionBarHasContent == hasContent)
        return;
    m_actionBarHasContent = hasContent;
    emit actionBarContentChanged();
    recomputeAndApply();
}

QString InputModeController::cursorVisibilityState() const
{
    switch (m_cursorState) {
    case CursorState::Hidden:
        return QStringLiteral("hidden");
    case CursorState::VisibleMouse:
        return QStringLiteral("visible_mouse");
    case CursorState::VisibleFallback:
        return QStringLiteral("visible_fallback");
    case CursorState::ExternalApp:
        return QStringLiteral("external_app");
    }
    return QStringLiteral("hidden");
}

bool InputModeController::isShellSurfaceActive() const
{
    return m_activeExternalAppId.isEmpty()
        || m_taskSwitcherOpen
        || m_overlayOpen
        || m_promptVisible;
}

void InputModeController::applyBlankCursor(bool blank)
{
    if (blank) {
        const QCursor *cur = QGuiApplication::overrideCursor();
        if (!cur) {
            QGuiApplication::setOverrideCursor(Qt::BlankCursor);
        } else if (cur->shape() != Qt::BlankCursor) {
            QGuiApplication::changeOverrideCursor(Qt::BlankCursor);
        }
        m_blankCursorApplied = true;
    } else {
        int guard = 0;
        while (QGuiApplication::overrideCursor() && guard++ < 16)
            QGuiApplication::restoreOverrideCursor();
        m_blankCursorApplied = false;
    }
}

void InputModeController::setCursorState(CursorState next, const QString &reason)
{
    const bool changed = (m_cursorState != next);
    m_cursorState = next;
    switch (next) {
    case CursorState::Hidden:
        m_cursorIdleTimer.stop();
        applyBlankCursor(true);
        break;
    case CursorState::VisibleMouse:
        applyBlankCursor(false);
        if (m_cursorIdleTimeoutMs > 0)
            m_cursorIdleTimer.start(m_cursorIdleTimeoutMs);
        else
            m_cursorIdleTimer.stop();
        break;
    case CursorState::VisibleFallback:
    case CursorState::ExternalApp:
        m_cursorIdleTimer.stop();
        applyBlankCursor(false);
        break;
    }
    if (changed) {
        qInfo() << "[CursorSM] state ->" << cursorVisibilityState()
                << "reason=" << reason
                << "shellActive=" << isShellSurfaceActive();
        emit cursorStateChanged();
    }
}

void InputModeController::armSyntheticSuppression(qint64 nowMs, qint64 durationMs)
{
    m_lastTransitionMs = nowMs;
    m_suppressPointerUntilMs = qMax(m_suppressPointerUntilMs, nowMs + durationMs);
    if (QGuiApplication::instance() && !QGuiApplication::platformName().isEmpty()) {
        m_transitionAnchorPos = QCursor::pos();
        m_hasTransitionAnchor = true;
        m_lastGlobalMousePos = m_transitionAnchorPos;
        m_hasLastGlobalMousePos = true;
    } else {
        m_hasTransitionAnchor = false;
    }
}

void InputModeController::wakeCursor()
{
    // 清理可能残留的 Qt override cursor（例如全屏播放器/图片浏览或 Shell 隐藏态曾设置为 BlankCursor），
    // 确保切入第三方应用或收到真实输入事件时立即恢复可见光标。
    if (!isShellSurfaceActive()) {
        enterExternalAppCursorState(QStringLiteral("wake_cursor_external"));
        return;
    }
    if (m_joystickCursorFallback) {
        setCursorState(CursorState::VisibleFallback, QStringLiteral("wake_cursor_fallback"));
    } else {
        setCursorState(CursorState::VisibleMouse, QStringLiteral("wake_cursor_shell"));
    }
}

void InputModeController::enterExternalAppCursorState(const QString &reason)
{
    m_hasTransitionAnchor = false;
    setCursorState(CursorState::ExternalApp, reason);
}

void InputModeController::hideCursorForShellTransition(const QString &reason)
{
    const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
    armSyntheticSuppression(nowMs, kTransitionSuppressMs);
    if (m_joystickCursorFallback) {
        setCursorState(CursorState::VisibleFallback,
                       reason.isEmpty() ? QStringLiteral("fallback_kept") : reason);
        return;
    }
    setCursorState(CursorState::Hidden,
                   reason.isEmpty() ? QStringLiteral("shell_transition") : reason);
}

void InputModeController::ensureCursorHiddenIfNeeded()
{
    if (m_cursorState == CursorState::Hidden) {
        applyBlankCursor(true);
    }
}

void InputModeController::loadInputDevicePreferences()
{
    const QString path = QStandardPaths::writableLocation(QStandardPaths::ConfigLocation)
        + QStringLiteral("/aetheris/settings.ini");
    if (!QFileInfo::exists(path))
        return;
    QSettings settings(path, QSettings::IniFormat);
    settings.beginGroup(QStringLiteral("input"));
    m_joystickCursorFallback = settings.value(QStringLiteral("joystickCursorFallback"), false).toBool();
    const int storedTimeout = settings.value(QStringLiteral("cursorIdleTimeoutMs"), kCursorIdleTimeoutMs).toInt();
    m_cursorIdleTimeoutMs = storedTimeout <= 0 ? 0 : qBound(1000, storedTimeout, 120000);
    settings.endGroup();
}

void InputModeController::saveInputDevicePreferences() const
{
    const QString path = QStandardPaths::writableLocation(QStandardPaths::ConfigLocation)
        + QStringLiteral("/aetheris/settings.ini");
    QDir().mkpath(QFileInfo(path).absolutePath());
    QSettings settings(path, QSettings::IniFormat);
    settings.beginGroup(QStringLiteral("input"));
    settings.setValue(QStringLiteral("joystickCursorFallback"), m_joystickCursorFallback);
    settings.setValue(QStringLiteral("cursorIdleTimeoutMs"), m_cursorIdleTimeoutMs);
    settings.endGroup();
    settings.sync();
}

void InputModeController::setJoystickCursorFallback(bool enabled)
{
    if (m_joystickCursorFallback == enabled)
        return;
    m_joystickCursorFallback = enabled;
    saveInputDevicePreferences();
    if (!isShellSurfaceActive()) {
        emit cursorStateChanged();
        return;
    }
    if (enabled) {
        setCursorState(CursorState::VisibleFallback, QStringLiteral("joystick_fallback_enabled"));
    } else {
        setCursorState(CursorState::Hidden, QStringLiteral("joystick_fallback_disabled"));
    }
    emit cursorStateChanged();
}

void InputModeController::setCursorIdleTimeoutMs(int timeoutMs)
{
    const int normalized = timeoutMs <= 0 ? 0 : qBound(1000, timeoutMs, 120000);
    if (m_cursorIdleTimeoutMs == normalized)
        return;
    m_cursorIdleTimeoutMs = normalized;
    saveInputDevicePreferences();
    if (m_cursorState == CursorState::VisibleMouse) {
        if (m_cursorIdleTimeoutMs > 0)
            m_cursorIdleTimer.start(m_cursorIdleTimeoutMs);
        else
            m_cursorIdleTimer.stop();
    }
    emit cursorStateChanged();
}

void InputModeController::notePointerEnter(qreal globalX, qreal globalY)
{
    const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
    m_lastEnterMs = nowMs;
    m_transitionAnchorPos = QPointF(globalX, globalY);
    m_hasTransitionAnchor = true;
    m_lastGlobalMousePos = QPointF(globalX, globalY);
    m_hasLastGlobalMousePos = true;
    if (m_cursorState == CursorState::Hidden) {
        // Re-assert BlankCursor so Wayland commits wl_pointer.set_cursor(serial, NULL, 0, 0)
        // on surface enter, immediately clearing any lingering third-party cursor image.
        applyBlankCursor(true);
        m_suppressPointerUntilMs = qMax(m_suppressPointerUntilMs, nowMs + kTransitionSuppressMs);
    }
}

bool InputModeController::shouldSuppressSyntheticMouseMove(qreal globalX, qreal globalY, qint64 nowMs) const
{
    if (!isShellSurfaceActive())
        return false;

    const QPointF pos(globalX, globalY);
    if (nowMs < m_suppressPointerUntilMs)
        return true;

    if (m_lastVirtualPointerStopMs > 0
        && (nowMs - m_lastVirtualPointerStopMs) < kVirtualPointerTailSuppressMs) {
        return true;
    }

    if (m_cursorState == CursorState::Hidden) {
        const qreal distFromAnchor = m_hasTransitionAnchor
            ? (std::abs(pos.x() - m_transitionAnchorPos.x()) + std::abs(pos.y() - m_transitionAnchorPos.y()))
            : 9999.0;
        const bool inJitterWindow = (m_lastTransitionMs > 0 && (nowMs - m_lastTransitionMs) < kTransitionJitterSuppressMs)
            || (m_lastEnterMs > 0 && (nowMs - m_lastEnterMs) < kTransitionJitterSuppressMs);
        if (inJitterWindow && distFromAnchor < kTransitionWakeDistancePx)
            return true;

        if (m_hasLastGlobalMousePos) {
            const qreal delta = std::abs(pos.x() - m_lastGlobalMousePos.x())
                + std::abs(pos.y() - m_lastGlobalMousePos.y());
            if (delta < kMinWakeDistancePx)
                return true;
        }
    }

    return false;
}

void InputModeController::handleRealPointerMotion(qreal globalX, qreal globalY)
{
    const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
    if (shouldSuppressSyntheticMouseMove(globalX, globalY, nowMs))
        return;

    m_lastGlobalMousePos = QPointF(globalX, globalY);
    m_hasLastGlobalMousePos = true;

    if (!isShellSurfaceActive())
        return;

    if (m_cursorState == CursorState::VisibleFallback)
        return;

    if (m_cursorState == CursorState::VisibleMouse) {
        if (m_cursorIdleTimeoutMs > 0)
            m_cursorIdleTimer.start(m_cursorIdleTimeoutMs);
        else
            m_cursorIdleTimer.stop();
        return;
    }
    setCursorState(CursorState::VisibleMouse, QStringLiteral("real_mouse_move"));
}

void InputModeController::handleShellPointerActivity()
{
    if (!isShellSurfaceActive())
        return;
    if (m_cursorState == CursorState::VisibleMouse) {
        if (m_cursorIdleTimeoutMs > 0)
            m_cursorIdleTimer.start(m_cursorIdleTimeoutMs);
        else
            m_cursorIdleTimer.stop();
    }
}

void InputModeController::handleShellKeyboardActivity()
{
    if (!isShellSurfaceActive())
        return;
    if (m_cursorState == CursorState::VisibleMouse) {
        if (m_cursorIdleTimeoutMs > 0)
            m_cursorIdleTimer.start(m_cursorIdleTimeoutMs);
        else
            m_cursorIdleTimer.stop();
    }
}

void InputModeController::handleControllerActivity(const QString &reason)
{
    if (!isShellSurfaceActive())
        return;
    if (m_joystickCursorFallback)
        return;
    if (m_cursorState == CursorState::VisibleMouse) {
        setCursorState(CursorState::Hidden,
                       reason.isEmpty() ? QStringLiteral("controller_takeover") : reason);
    } else if (m_cursorState == CursorState::Hidden) {
        m_cursorIdleTimer.stop();
        applyBlankCursor(true);
    }
}

void InputModeController::onCursorIdleTimeout()
{
    if (!isShellSurfaceActive())
        return;
    if (m_joystickCursorFallback)
        return;
    if (m_cursorIdleTimeoutMs <= 0)
        return;
    if (m_cursorState == CursorState::VisibleMouse) {
        setCursorState(CursorState::Hidden, QStringLiteral("idle_10s_timeout"));
    }
}

void InputModeController::attachActionBarWindow(QWindow *window)
{
    if (m_actionBarWindow == window)
        return;
    m_actionBarWindow = window;
    if (!m_actionBarWindow) {
        if (m_layerShellActive) {
            m_layerShellActive = false;
            emit layerShellActiveChanged();
        }
        return;
    }

#ifdef AETHERIS_HAVE_LAYERSHELLQT
    const bool isWayland = QGuiApplication::platformName().contains(QStringLiteral("wayland"),
                                                                    Qt::CaseInsensitive)
        && !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    if (isWayland && qEnvironmentVariable("AETHERIS_DISABLE_LAYER_SHELL") != QStringLiteral("1")) {
        auto *lsWin = LayerShellQt::Window::get(m_actionBarWindow);
        if (lsWin) {
            lsWin->setScope(QStringLiteral("aetheris-action-bar"));
            // Use LayerOverlay so the hint bar stays above fullscreen Shell (--fullscreen)
            // and above maximized/fullscreen third-party apps in pointer mode; it is hidden
            // with exclusiveZone=0 whenever passthrough, browser, or empty content applies.
            lsWin->setLayer(LayerShellQt::Window::LayerOverlay);
            lsWin->setAnchors(LayerShellQt::Window::Anchors(
                LayerShellQt::Window::AnchorBottom
                | LayerShellQt::Window::AnchorLeft
                | LayerShellQt::Window::AnchorRight));
            lsWin->setExclusiveEdge(LayerShellQt::Window::AnchorBottom);
            lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
            lsWin->setActivateOnShow(false);
            lsWin->setWantsToBeOnActiveScreen(true);
            lsWin->setExclusiveZone(m_actionBarVisible ? m_actionBarHeight : 0);
            m_lastAppliedExclusiveZone = m_actionBarVisible ? m_actionBarHeight : 0;
            m_lastAppliedVisible = m_actionBarVisible;
            m_lastAppliedOverlayLayer = true;
            m_layerShellActive = true;
            emit layerShellActiveChanged();
            qInfo() << "[InputModeController] layer-shell Action Hint Bar enabled (height="
                    << m_actionBarHeight << ")";
            applyLayerShellProperties();
            return;
        }
    }
#endif
    qInfo() << "[InputModeController] layer-shell unavailable; using in-window Action Hint Bar fallback";
    m_layerShellActive = false;
    emit layerShellActiveChanged();
}

void InputModeController::attachPowerMenuWindow(QWindow *window)
{
    if (m_powerMenuWindow == window)
        return;
    m_powerMenuWindow = window;
    if (!m_powerMenuWindow) {
        if (m_powerMenuLayerShellActive) {
            m_powerMenuLayerShellActive = false;
            emit powerMenuLayerShellActiveChanged();
        }
        return;
    }

#ifdef AETHERIS_HAVE_LAYERSHELLQT
    const bool isWayland = QGuiApplication::platformName().contains(QStringLiteral("wayland"),
                                                                    Qt::CaseInsensitive)
        && !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    if (isWayland && qEnvironmentVariable("AETHERIS_DISABLE_LAYER_SHELL") != QStringLiteral("1")) {
        auto *lsWin = LayerShellQt::Window::get(m_powerMenuWindow);
        if (lsWin) {
            lsWin->setScope(QStringLiteral("aetheris-power-menu"));
            // Explicitly pin the global Power/System Menu to LayerOverlay (highest layer)
            // so it always renders above any fullscreen third-party application.
            lsWin->setLayer(LayerShellQt::Window::LayerOverlay);
            lsWin->setAnchors(LayerShellQt::Window::Anchors(
                LayerShellQt::Window::AnchorTop
                | LayerShellQt::Window::AnchorBottom
                | LayerShellQt::Window::AnchorLeft
                | LayerShellQt::Window::AnchorRight));
            // Ignore exclusive zones of other layer-shell surfaces (e.g. bottom hint bar)
            // so the scrim covers 100% of the output without resizing underlying windows.
            lsWin->setExclusiveZone(-1);
            lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
            lsWin->setActivateOnShow(true);
            lsWin->setWantsToBeOnActiveScreen(true);
            m_lastPowerMenuVisible = false;
            m_powerMenuLayerShellActive = true;
            emit powerMenuLayerShellActiveChanged();
            qInfo() << "[InputModeController] layer-shell Power Menu enabled (LayerOverlay)";
            applyPowerMenuLayerShell();
            return;
        }
    }
#endif
    qInfo() << "[InputModeController] power menu layer-shell unavailable; using in-window overlay fallback";
    m_powerMenuLayerShellActive = false;
    emit powerMenuLayerShellActiveChanged();
}

void InputModeController::applyPowerMenuLayerShell()
{
    if (!m_powerMenuWindow || !m_powerMenuLayerShellActive)
        return;

#ifdef AETHERIS_HAVE_LAYERSHELLQT
    auto *lsWin = LayerShellQt::Window::get(m_powerMenuWindow);
    if (!lsWin)
        return;
    if (m_overlayOpen) {
        lsWin->setLayer(LayerShellQt::Window::LayerOverlay);
        lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityExclusive);
        if (!m_lastPowerMenuVisible || !m_powerMenuWindow->isVisible()) {
            m_powerMenuWindow->show();
            m_powerMenuWindow->requestActivate();
            m_lastPowerMenuVisible = true;
        }
    } else {
        lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
        if (m_lastPowerMenuVisible || m_powerMenuWindow->isVisible()) {
            m_powerMenuWindow->hide();
            m_lastPowerMenuVisible = false;
        }
    }
#endif
}

void InputModeController::attachTaskSwitcherWindow(QWindow *window)
{
    if (m_taskSwitcherWindow == window)
        return;
    m_taskSwitcherWindow = window;
    if (!m_taskSwitcherWindow) {
        if (m_taskSwitcherLayerShellActive) {
            m_taskSwitcherLayerShellActive = false;
            emit taskSwitcherLayerShellActiveChanged();
        }
        return;
    }

#ifdef AETHERIS_HAVE_LAYERSHELLQT
    const bool isWayland = QGuiApplication::platformName().contains(QStringLiteral("wayland"),
                                                                    Qt::CaseInsensitive)
        && !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    if (isWayland && qEnvironmentVariable("AETHERIS_DISABLE_LAYER_SHELL") != QStringLiteral("1")) {
        auto *lsWin = LayerShellQt::Window::get(m_taskSwitcherWindow);
        if (lsWin) {
            lsWin->setScope(QStringLiteral("aetheris-task-switcher"));
            lsWin->setLayer(LayerShellQt::Window::LayerOverlay);
            lsWin->setAnchors(LayerShellQt::Window::Anchors(
                LayerShellQt::Window::AnchorTop
                | LayerShellQt::Window::AnchorBottom
                | LayerShellQt::Window::AnchorLeft
                | LayerShellQt::Window::AnchorRight));
            lsWin->setExclusiveZone(-1);
            lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
            lsWin->setActivateOnShow(true);
            lsWin->setWantsToBeOnActiveScreen(true);
            m_lastTaskSwitcherVisible = false;
            m_taskSwitcherLayerShellActive = true;
            emit taskSwitcherLayerShellActiveChanged();
            qInfo() << "[InputModeController] layer-shell Task Switcher enabled (LayerOverlay)";
            applyTaskSwitcherLayerShell();
            return;
        }
    }
#endif
    qInfo() << "[InputModeController] task switcher layer-shell unavailable; using in-window overlay fallback";
    m_taskSwitcherLayerShellActive = false;
    emit taskSwitcherLayerShellActiveChanged();
}

void InputModeController::applyTaskSwitcherLayerShell()
{
    if (!m_taskSwitcherWindow || !m_taskSwitcherLayerShellActive)
        return;

#ifdef AETHERIS_HAVE_LAYERSHELLQT
    auto *lsWin = LayerShellQt::Window::get(m_taskSwitcherWindow);
    if (!lsWin)
        return;
    if (m_taskSwitcherOpen) {
        lsWin->setLayer(LayerShellQt::Window::LayerOverlay);
        lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityExclusive);
        if (!m_lastTaskSwitcherVisible || !m_taskSwitcherWindow->isVisible()) {
            m_taskSwitcherWindow->show();
            m_taskSwitcherWindow->requestActivate();
            m_lastTaskSwitcherVisible = true;
        }
    } else {
        lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
        if (m_lastTaskSwitcherVisible || m_taskSwitcherWindow->isVisible()) {
            m_taskSwitcherWindow->hide();
            m_lastTaskSwitcherVisible = false;
        }
    }
#endif
}

void InputModeController::attachVolumeOSDWindow(QWindow *window)
{
    if (m_volumeOsdWindow == window)
        return;
    m_volumeOsdWindow = window;
    if (!m_volumeOsdWindow) {
        if (m_volumeOsdLayerShellActive) {
            m_volumeOsdLayerShellActive = false;
            emit volumeOsdLayerShellActiveChanged();
        }
        return;
    }

#ifdef AETHERIS_HAVE_LAYERSHELLQT
    const bool isWayland = QGuiApplication::platformName().contains(QStringLiteral("wayland"),
                                                                    Qt::CaseInsensitive)
        && !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    if (isWayland && qEnvironmentVariable("AETHERIS_DISABLE_LAYER_SHELL") != QStringLiteral("1")) {
        auto *lsWin = LayerShellQt::Window::get(m_volumeOsdWindow);
        if (lsWin) {
            lsWin->setScope(QStringLiteral("aetheris-volume-osd"));
            // Global Volume OSD floats strictly above Home, third-party fullscreen apps,
            // and the multitasking overlay, while never taking focus or intercepting input.
            lsWin->setLayer(LayerShellQt::Window::LayerOverlay);
            lsWin->setAnchors(LayerShellQt::Window::Anchors(
                LayerShellQt::Window::AnchorTop
                | LayerShellQt::Window::AnchorRight));
            lsWin->setMargins(QMargins(0, m_volumeOsdTopMargin, m_volumeOsdRightMargin, 0));
            lsWin->setExclusiveZone(-1);
            lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
            lsWin->setActivateOnShow(false);
            lsWin->setWantsToBeOnActiveScreen(true);
            m_lastVolumeOsdVisible = false;
            m_volumeOsdLayerShellActive = true;
            emit volumeOsdLayerShellActiveChanged();
            qInfo() << "[InputModeController] layer-shell Volume OSD enabled (LayerOverlay, non-focusable)";
            applyVolumeOsdLayerShell();
            return;
        }
    }
#endif
    qInfo() << "[InputModeController] volume OSD layer-shell unavailable; using in-window overlay fallback";
    m_volumeOsdLayerShellActive = false;
    emit volumeOsdLayerShellActiveChanged();
}

void InputModeController::setVolumeOsdVisible(bool visible)
{
    if (m_volumeOsdVisible == visible)
        return;
    m_volumeOsdVisible = visible;
    applyVolumeOsdLayerShell();
}

void InputModeController::setVolumeOsdMargins(int topMargin, int rightMargin)
{
    const int top = qMax(0, topMargin);
    const int right = qMax(0, rightMargin);
    if (m_volumeOsdTopMargin == top && m_volumeOsdRightMargin == right)
        return;
    m_volumeOsdTopMargin = top;
    m_volumeOsdRightMargin = right;
#ifdef AETHERIS_HAVE_LAYERSHELLQT
    if (m_volumeOsdWindow && m_volumeOsdLayerShellActive) {
        if (auto *lsWin = LayerShellQt::Window::get(m_volumeOsdWindow)) {
            lsWin->setMargins(QMargins(0, m_volumeOsdTopMargin, m_volumeOsdRightMargin, 0));
        }
    }
#endif
}

void InputModeController::applyVolumeOsdLayerShell()
{
    if (!m_volumeOsdWindow || !m_volumeOsdLayerShellActive)
        return;

#ifdef AETHERIS_HAVE_LAYERSHELLQT
    auto *lsWin = LayerShellQt::Window::get(m_volumeOsdWindow);
    if (!lsWin)
        return;
    lsWin->setLayer(LayerShellQt::Window::LayerOverlay);
    lsWin->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
    if (m_volumeOsdVisible) {
        lsWin->setMargins(QMargins(0, m_volumeOsdTopMargin, m_volumeOsdRightMargin, 0));
        if (!m_lastVolumeOsdVisible || !m_volumeOsdWindow->isVisible()) {
            m_volumeOsdWindow->show();
            m_lastVolumeOsdVisible = true;
        }
    } else {
        if (m_lastVolumeOsdVisible || m_volumeOsdWindow->isVisible()) {
            m_volumeOsdWindow->hide();
            m_lastVolumeOsdVisible = false;
        }
    }
#endif
}

void InputModeController::setTaskSwitcherOpen(bool open)
{
    if (m_taskSwitcherOpen == open)
        return;
    m_taskSwitcherOpen = open;
    if (open) {
        // Hide cursor BEFORE mapping the LayerOverlay surface so QtWayland handles
        // wl_pointer.enter with wl_pointer.set_cursor(serial, NULL, 0, 0), atomically
        // clearing any lingering cursor image from the previous third-party app.
        hideCursorForShellTransition(QStringLiteral("task_switcher_open"));
        refreshRunningTasks();
    }
    emit taskSwitcherStateChanged();
    applyTaskSwitcherLayerShell();
    recomputeAndApply();

    if (!open && !m_overlayOpen && !m_promptVisible) {
        if (!m_activeExternalAppId.isEmpty()) {
            enterExternalAppCursorState(QStringLiteral("task_switcher_return_to_app"));
            if (!m_taskSwitcherLayerShellActive)
                emit lowerShellRequested();
            activateCurrentExternalApp();
        } else {
            hideCursorForShellTransition(QStringLiteral("task_switcher_close_to_home"));
        }
    }
}

void InputModeController::refreshRunningTasks()
{
    syncExternalWindowsToRust(false);
    if (m_gamepadManager)
        m_gamepadManager->requestListManagedApps();
}

bool InputModeController::activateTask(const QString &appId)
{
    const QString norm = normalizeAppId(appId);
    if (norm.isEmpty())
        return false;

    QString targetWindowId = appId;
    QString title;
    for (const QVariant &v : std::as_const(m_runningTasks)) {
        const QVariantMap m = v.toMap();
        if (normalizeAppId(m.value(QStringLiteral("appId")).toString()) == norm) {
            targetWindowId = m.value(QStringLiteral("appId")).toString();
            title = m.value(QStringLiteral("name")).toString();
            break;
        }
    }

    m_lastActiveExternalAppId = norm;
    if (m_gamepadManager)
        m_gamepadManager->requestMarkAppForeground(norm);

    m_activeExternalAppId = norm;
    if (!title.isEmpty())
        m_activeExternalAppName = title;
    emit stateChanged();

    bool activated = false;
    if (m_toplevelWatcher)
        activated = m_toplevelWatcher->activateApp(targetWindowId)
            || m_toplevelWatcher->activateApp(norm);

    if (m_taskSwitcherOpen) {
        m_taskSwitcherOpen = false;
        emit taskSwitcherStateChanged();
        applyTaskSwitcherLayerShell();
    }
    enterExternalAppCursorState(QStringLiteral("activate_task"));
    if (!m_taskSwitcherLayerShellActive)
        emit lowerShellRequested();
    refreshRunningTasks();
    recomputeAndApply();
    return activated;
}

bool InputModeController::closeTask(qint64 pid, const QString &appId)
{
    const QString norm = normalizeAppId(appId);
    bool acted = false;

    if (pid > 1 && m_gamepadManager && m_gamepadManager->isDaemonRunning()) {
        acted = m_gamepadManager->requestTerminateManagedApp(pid, norm, 1500) || acted;
    }
    if (m_toplevelWatcher && !appId.isEmpty()) {
        acted = m_toplevelWatcher->closeApp(appId) || m_toplevelWatcher->closeApp(norm) || acted;
    }
    if (m_appManager && (pid > 1 || !norm.isEmpty())) {
        acted = m_appManager->terminateApp(pid, appId) || acted;
    }

    if (!norm.isEmpty()) {
        if (m_activeExternalAppId == norm) {
            m_activeExternalAppId.clear();
            m_activeExternalAppName.clear();
            emit stateChanged();
        }
        if (m_lastActiveExternalAppId == norm)
            m_lastActiveExternalAppId.clear();
        refreshRunningTasks();
    }
    return acted;
}

void InputModeController::startMonitoring()
{
    if (m_toplevelWatcher)
        m_toplevelWatcher->start();
    if (m_gamepadManager) {
        m_gamepadManager->requestGetInputProfiles();
    }
    refreshRunningTasks();
    recomputeAndApply();
    if (isShellSurfaceActive()) {
        hideCursorForShellTransition(QStringLiteral("startup_shell"));
    } else {
        enterExternalAppCursorState(QStringLiteral("startup_external_app"));
    }
}

void InputModeController::setOverlayOpen(bool open)
{
    if (m_overlayOpen == open)
        return;
    m_overlayOpen = open;
    if (open) {
        hideCursorForShellTransition(QStringLiteral("overlay_open"));
    }
    emit stateChanged();
    applyPowerMenuLayerShell();
    recomputeAndApply();

    // Closing the system menu / overlay over an active external app hands focus right back.
    if (!open && !m_taskSwitcherOpen && !m_promptVisible) {
        if (!m_activeExternalAppId.isEmpty()) {
            enterExternalAppCursorState(QStringLiteral("overlay_return_to_app"));
            if (!m_powerMenuLayerShellActive)
                emit lowerShellRequested();
            activateCurrentExternalApp();
        } else {
            hideCursorForShellTransition(QStringLiteral("overlay_close_to_home"));
        }
    }
}

void InputModeController::setShellAutoHidden(bool hidden)
{
    if (m_shellAutoHidden == hidden)
        return;
    m_shellAutoHidden = hidden;
    emit stateChanged();
    recomputeAndApply();
}

void InputModeController::resolveForApp(const QString &appId, const QString &title)
{
    const QString norm = normalizeAppId(appId);
    if (norm.isEmpty())
        return;

    const QVariantMap meta = lookupAppMetadata(appId);
    const QString displayName = !title.isEmpty()
        ? title
        : (!meta.value(QStringLiteral("name")).toString().isEmpty()
               ? meta.value(QStringLiteral("name")).toString()
               : appId);

    const bool changed = (m_activeExternalAppId != norm || m_activeExternalAppName != displayName);
    m_activeExternalAppId = norm;
    m_activeExternalAppName = displayName;
    if (changed)
        emit stateChanged();

    if (m_pendingResolveAppId == norm)
        return;
    m_pendingResolveAppId = norm;

    const QString desktopFile = meta.value(QStringLiteral("desktopFile")).toString();
    const QString categories = meta.value(QStringLiteral("categories")).toString();
    const QString execCmd = meta.value(QStringLiteral("exec")).toString();

    if (m_gamepadManager && m_gamepadManager->isDaemonRunning()) {
        m_gamepadManager->requestResolveInputProfile(norm, desktopFile, categories, execCmd);
    } else {
        // Fallback when input daemon is disabled (e.g., headless preview/tests).
        const bool isGame = categories.contains(QStringLiteral("Game"), Qt::CaseInsensitive);
        onInputProfileResolved(norm,
                               isGame ? QStringLiteral("passthrough") : QStringLiteral("pointer"),
                               isGame,
                               false,
                               isGame,
                               isGame ? QStringLiteral("desktop_category_game")
                                      : QStringLiteral("default_pointer"),
                               QStringLiteral("escape"));
    }
}

void InputModeController::onExternalAppActivated(const QString &appId, const QString &title)
{
    if (appId.isEmpty()) {
        // Keep m_activeExternalAppId while system menu, task switcher, or prompt dialog is raised on top,
        // or while another external window is still open in the background.
        if (m_overlayOpen || m_taskSwitcherOpen || m_promptVisible)
            return;
        if (m_toplevelWatcher && !m_toplevelWatcher->externalAppIds().isEmpty()) {
            // Shell itself was raised explicitly; keep action bar visible (system mode)
            // without losing track of the background app only if we didn't return home.
            hideCursorForShellTransition(QStringLiteral("shell_focus_handoff"));
            m_actionBarMode = QStringLiteral("system");
            m_actionBarVisible = !m_shellAutoHidden;
            m_actionBarExclusiveZone = m_actionBarVisible ? m_actionBarHeight : 0;
            applyLayerShellProperties();
            if (m_gamepadManager)
                m_gamepadManager->requestSetInputMode(QString(), m_inputMode, false, m_overlayOpen);
            emit actionBarStateChanged();
            return;
        }
        resetToShellState();
        return;
    }

    const QString norm = normalizeAppId(appId);
    m_lastActiveExternalAppId = norm;
    if (m_gamepadManager)
        m_gamepadManager->requestMarkAppForeground(norm);
    if (!m_overlayOpen && !m_taskSwitcherOpen && !m_promptVisible)
        enterExternalAppCursorState(QStringLiteral("external_app_activated"));
    if (norm == m_activeExternalAppId && norm == m_lastResolvedAppId) {
        // Same app regained focus (e.g. after closing menu/dialog).
        if (!title.isEmpty() && title != m_activeExternalAppName) {
            m_activeExternalAppName = title;
            emit stateChanged();
        }
        recomputeAndApply();
        return;
    }
    resolveForApp(appId, title);
}

void InputModeController::onExternalAppClosed(const QString &appId)
{
    const QString norm = normalizeAppId(appId);
    if (norm.isEmpty())
        return;

    const QStringList remaining = m_toplevelWatcher ? m_toplevelWatcher->externalAppIds() : QStringList();
    bool stillExists = false;
    for (const QString &id : remaining) {
        if (normalizeAppId(id) == norm) {
            stillExists = true;
            break;
        }
    }
    if (!stillExists && norm == m_activeExternalAppId) {
        qInfo() << "[InputModeController] external app closed/exited:" << norm << "-> resetting to shell state";
        resetToShellState();
    }
    syncExternalWindowsToRust(false);
}

void InputModeController::onAppManagerStarted(const QString &appId, const QString &appName)
{
    m_lastActiveExternalAppId = normalizeAppId(appId);
    resolveForApp(appId, appName);
}

void InputModeController::onAppManagerPidStarted(qint64 pid,
                                                 const QString &appId,
                                                 const QString &appName,
                                                 const QString &icon,
                                                 const QString &desktopFile)
{
    if (m_gamepadManager && pid > 1) {
        m_gamepadManager->requestRegisterManagedApp(pid, appId, appName, icon, desktopFile);
    }
}

void InputModeController::onAppManagerExited(const QString &appId, int /*exitCode*/)
{
    const QString norm = normalizeAppId(appId);
    if (m_activeExternalAppId.isEmpty() || norm == m_activeExternalAppId) {
        if (!m_appManager || !m_appManager->isAppRunning()) {
            resetToShellState();
        }
    }
}

void InputModeController::onAppManagerPidExited(qint64 pid, const QString &appId, int /*exitCode*/)
{
    if (m_gamepadManager)
        m_gamepadManager->requestUnregisterManagedApp(pid, appId);
}

void InputModeController::onManagedAppsSnapshot(const QVariantList & /*apps*/,
                                                const QVariantList &tasks)
{
    applyTaskList(tasks);
}

void InputModeController::onManagedAppExited(qint64 pid,
                                             const QString &appId,
                                             const QString &signalUsed)
{
    qInfo() << "[InputModeController] managed app exited:" << appId
            << "pid=" << pid << "signal=" << signalUsed;
}

void InputModeController::syncExternalWindowsToRust(bool force)
{
    if (!m_gamepadManager || !m_gamepadManager->isDaemonRunning())
        return;
    const QVariantList wlWindows = m_toplevelWatcher
        ? m_toplevelWatcher->externalWindows()
        : QVariantList();
    if (!force && m_hasSyncedExternalWindows && wlWindows == m_lastSyncedExternalWindows)
        return;
    m_lastSyncedExternalWindows = wlWindows;
    m_hasSyncedExternalWindows = true;
    m_gamepadManager->requestSyncExternalWindows(wlWindows);
}

void InputModeController::applyTaskList(const QVariantList &rustTasks)
{
    QVariantList out;
    out.reserve(rustTasks.size());
    for (const QVariant &v : rustTasks) {
        const QVariantMap rm = v.toMap();
        const QString rawId = rm.value(QStringLiteral("app_id")).toString();
        const QVariantMap meta = lookupAppMetadata(rawId);

        QVariantMap entry;
        entry.insert(QStringLiteral("pid"), rm.value(QStringLiteral("pid")).toLongLong());
        entry.insert(QStringLiteral("appId"), rawId);
        entry.insert(QStringLiteral("normId"), rm.value(QStringLiteral("norm_id")).toString());
        const QString disp = rm.value(QStringLiteral("display_name")).toString();
        entry.insert(QStringLiteral("name"),
                     disp.isEmpty() ? meta.value(QStringLiteral("name")).toString() : disp);
        entry.insert(QStringLiteral("windowTitle"), rm.value(QStringLiteral("window_title")).toString());
        const QString icon = rm.value(QStringLiteral("icon")).toString();
        entry.insert(QStringLiteral("icon"),
                     icon.isEmpty() ? meta.value(QStringLiteral("icon")).toString() : icon);
        entry.insert(QStringLiteral("desktopFile"),
                     rm.value(QStringLiteral("desktop_file")).toString().isEmpty()
                         ? meta.value(QStringLiteral("desktopFile")).toString()
                         : rm.value(QStringLiteral("desktop_file")).toString());
        entry.insert(QStringLiteral("categories"), meta.value(QStringLiteral("categories")).toString());
        entry.insert(QStringLiteral("startedAt"), rm.value(QStringLiteral("started_at_unix")).toLongLong());
        entry.insert(QStringLiteral("isForeground"), rm.value(QStringLiteral("is_foreground")).toBool());
        entry.insert(QStringLiteral("state"), rm.value(QStringLiteral("state")).toString());
        entry.insert(QStringLiteral("hasWindow"), rm.value(QStringLiteral("has_window")).toBool());
        entry.insert(QStringLiteral("source"), rm.value(QStringLiteral("source")).toString());
        out.append(entry);
    }

    if (out != m_runningTasks) {
        m_runningTasks = out;
        emit runningTasksChanged();
    }
}

void InputModeController::onInputProfileResolved(const QString &appId,
                                                 const QString &mode,
                                                 bool promptRequired,
                                                 bool isSaved,
                                                 bool isNativeGamepad,
                                                 const QString &reason,
                                                 const QString &backStrategy)
{
    Q_UNUSED(isSaved)
    Q_UNUSED(isNativeGamepad)
    const QString norm = normalizeAppId(appId);
    m_pendingResolveAppId.clear();
    m_lastResolvedAppId = norm;

    if (norm != m_activeExternalAppId)
        return;

    if (mode == QStringLiteral("passthrough"))
        m_inputMode = QStringLiteral("passthrough");
    else if (mode == QStringLiteral("app_mapped"))
        m_inputMode = QStringLiteral("app_mapped");
    else
        m_inputMode = QStringLiteral("pointer");
    if (!backStrategy.isEmpty())
        m_activeBackStrategy = backStrategy;

    qInfo() << "[InputModeController] resolved app=" << norm
            << "mode=" << m_inputMode
            << "back=" << m_activeBackStrategy
            << "prompt=" << promptRequired
            << "reason=" << reason;

    if (promptRequired) {
        m_promptAppId = norm;
        m_promptAppName = m_activeExternalAppName;
        m_promptReason = reason;
        m_promptVisible = true;
        hideCursorForShellTransition(QStringLiteral("input_prompt_open"));
        emit promptChanged();
        emit stateChanged();
        recomputeAndApply();
        emit raiseShellRequested();
        return;
    }

    if (m_promptVisible) {
        m_promptVisible = false;
        emit promptChanged();
    }
    emit stateChanged();
    recomputeAndApply();
}

void InputModeController::onInputProfileUpdated(const QString &appId,
                                                const QString &mode,
                                                bool /*isSaved*/)
{
    const QString norm = normalizeAppId(appId);
    QVariantMap entry;
    entry.insert(QStringLiteral("mode"), mode);
    m_savedProfiles.insert(norm, entry);
    emit profilesChanged();

    if (norm == m_activeExternalAppId) {
        m_inputMode = mode;
        emit stateChanged();
        recomputeAndApply();
    }
}

void InputModeController::onInputProfilesSnapshot(const QString &path,
                                                  const QVariantMap &profiles,
                                                  const QStringList &customWhitelist)
{
    m_profileStorePath = path;
    m_savedProfiles = profiles;
    m_customWhitelist = customWhitelist;
    emit profilesChanged();
}

void InputModeController::onVirtualPointerStatusChanged(bool enabled,
                                                        bool active,
                                                        const QString & /*mode*/,
                                                        const QString & /*appId*/,
                                                        bool uinputReady,
                                                        bool grabbed,
                                                        const QString &error,
                                                        const QString &backStrategy,
                                                        bool keyboardReady)
{
    if (m_prevVirtualPointerActive && !active) {
        // Guard against buffered uinput EV_REL tail events arriving right after exiting
        // virtual pointer mode into TaskSwitcher or Home.
        m_lastVirtualPointerStopMs = QDateTime::currentMSecsSinceEpoch();
    }
    m_prevVirtualPointerActive = active;
    m_vpEnabled = enabled;
    m_vpActive = active;
    m_vpReady = uinputReady;
    m_vpKeyboardReady = keyboardReady;
    m_gamepadGrabbed = grabbed;
    m_vpError = error;
    if (!backStrategy.isEmpty())
        m_activeBackStrategy = backStrategy;
    emit stateChanged();
}

void InputModeController::choosePromptMode(const QString &mode)
{
    const QString normalizedMode = (mode == QStringLiteral("passthrough"))
        ? QStringLiteral("passthrough")
        : QStringLiteral("pointer");
    const QString targetApp = m_promptAppId.isEmpty() ? m_activeExternalAppId : m_promptAppId;

    m_promptVisible = false;
    m_promptAppId.clear();
    m_promptAppName.clear();
    m_promptReason.clear();
    emit promptChanged();

    if (!targetApp.isEmpty()) {
        setAppInputMode(targetApp, normalizedMode, true);
        emit modeSwitchedToast(normalizedMode == QStringLiteral("passthrough")
            ? QStringLiteral("已保持原生手柄直通模式（可按 F1 / 菜单键随时切换）")
            : QStringLiteral("已开启虚拟指针模式（左摇杆移动，A 左键，B 返回，X 右键）"));
        if (!m_overlayOpen) {
            emit lowerShellRequested();
            activateCurrentExternalApp();
        }
    }
    recomputeAndApply();
}

void InputModeController::dismissPrompt()
{
    if (!m_promptVisible)
        return;
    // Dismissing without choosing defaults to native passthrough safely without locking the app.
    choosePromptMode(QStringLiteral("passthrough"));
}

void InputModeController::toggleCurrentAppInputMode()
{
    cycleCurrentAppInputMode();
}

void InputModeController::cycleCurrentAppInputMode()
{
    if (m_activeExternalAppId.isEmpty())
        return;
    QString next;
    if (m_inputMode == QStringLiteral("passthrough"))
        next = QStringLiteral("app_mapped");
    else if (m_inputMode == QStringLiteral("app_mapped"))
        next = QStringLiteral("pointer");
    else
        next = QStringLiteral("passthrough");
    setCurrentAppInputMode(next, true);
}

void InputModeController::setCurrentAppInputMode(const QString &mode, bool remember)
{
    if (m_activeExternalAppId.isEmpty())
        return;
    setAppInputMode(m_activeExternalAppId, mode, remember);
    QString label;
    if (mode == QStringLiteral("passthrough"))
        label = QStringLiteral("已切换为：原生直通（跳过键位互换与扳机拦截）");
    else if (mode == QStringLiteral("app_mapped"))
        label = QStringLiteral("已切换为：按 app_id 映射");
    else
        label = QStringLiteral("已切换为：摇杆光标");
    emit modeSwitchedToast(label);
}

void InputModeController::setAppInputMode(const QString &appId, const QString &mode, bool remember)
{
    const QString norm = normalizeAppId(appId);
    QString normalizedMode = QStringLiteral("pointer");
    if (mode == QStringLiteral("passthrough"))
        normalizedMode = QStringLiteral("passthrough");
    else if (mode == QStringLiteral("app_mapped"))
        normalizedMode = QStringLiteral("app_mapped");
    if (norm.isEmpty())
        return;

    if (remember && m_gamepadManager)
        m_gamepadManager->requestSetInputProfile(norm, normalizedMode);

    if (remember) {
        QVariantMap entry;
        entry.insert(QStringLiteral("mode"), normalizedMode);
        m_savedProfiles.insert(norm, entry);
        emit profilesChanged();
    }

    if (norm == m_activeExternalAppId) {
        m_inputMode = normalizedMode;
        m_lastResolvedAppId = norm;
        const bool closedPrompt = (m_promptVisible && normalizeAppId(m_promptAppId) == norm);
        if (closedPrompt) {
            m_promptVisible = false;
            m_promptAppId.clear();
            m_promptAppName.clear();
            m_promptReason.clear();
            emit promptChanged();
        }
        emit stateChanged();
        recomputeAndApply();
        if (closedPrompt && !m_overlayOpen) {
            emit lowerShellRequested();
            activateCurrentExternalApp();
        }
    }
}

void InputModeController::returnToShell()
{
    bool closedAnyOverlay = false;
    if (m_taskSwitcherOpen) {
        m_taskSwitcherOpen = false;
        emit taskSwitcherStateChanged();
        applyTaskSwitcherLayerShell();
        closedAnyOverlay = true;
    }
    if (m_overlayOpen) {
        m_overlayOpen = false;
        applyPowerMenuLayerShell();
        closedAnyOverlay = true;
    }
    resetToShellState();
    if (closedAnyOverlay)
        emit shellOverlaysDismissed();
    emit raiseShellRequested();
}

void InputModeController::activateCurrentExternalApp()
{
    if (m_toplevelWatcher && !m_activeExternalAppId.isEmpty())
        m_toplevelWatcher->activateApp(m_activeExternalAppId);
}

void InputModeController::closeCurrentExternalApp()
{
    if (m_toplevelWatcher && !m_activeExternalAppId.isEmpty())
        m_toplevelWatcher->closeApp(m_activeExternalAppId);
    else if (m_appManager)
        m_appManager->terminateCurrentApp();
}

void InputModeController::refreshProfiles()
{
    if (m_gamepadManager)
        m_gamepadManager->requestGetInputProfiles();
}

bool InputModeController::injectTestPointerMove(int dx, int dy)
{
    return m_gamepadManager ? m_gamepadManager->requestInjectPointerMove(dx, dy) : false;
}

void InputModeController::simulateExternalApp(const QString &appId, const QString &title)
{
    if (appId.trimmed().isEmpty()) {
        resetToShellState();
        return;
    }
    resolveForApp(appId, title);
}

void InputModeController::resetToShellState()
{
    if (m_vpEnabled || m_vpActive || m_prevVirtualPointerActive) {
        m_lastVirtualPointerStopMs = QDateTime::currentMSecsSinceEpoch();
    }
    m_prevVirtualPointerActive = false;

    const bool hadAny = !m_activeExternalAppId.isEmpty() || m_promptVisible || m_vpEnabled;
    m_activeExternalAppId.clear();
    m_activeExternalAppName.clear();
    m_pendingResolveAppId.clear();
    m_lastResolvedAppId.clear();
    m_inputMode = QStringLiteral("pointer");
    m_activeBackStrategy = QStringLiteral("escape");
    m_vpEnabled = false;
    m_vpActive = false;
    m_gamepadGrabbed = false;

    if (m_promptVisible) {
        m_promptVisible = false;
        m_promptAppId.clear();
        m_promptAppName.clear();
        m_promptReason.clear();
        emit promptChanged();
    }

    hideCursorForShellTransition(QStringLiteral("reset_to_shell"));

    if (hadAny)
        emit stateChanged();

    recomputeAndApply();
}

void InputModeController::recomputeAndApply()
{
    QString nextMode;
    bool nextVisible = true;
    int nextZone = m_actionBarHeight;
    bool pointerRequested = false;

    if (m_taskSwitcherOpen) {
        // Multitasking overlay owns its integrated bottom action hint bar;
        // hide global layer-shell bar completely so zero overlap occurs.
        nextMode = QStringLiteral("system");
        nextVisible = false;
        nextZone = 0;
        pointerRequested = false;
    } else if (m_overlayOpen || m_promptVisible) {
        // System menu / prompt overlay: restore bar (if it has hints) and suspend virtual pointer.
        nextMode = QStringLiteral("system");
        nextVisible = m_actionBarHasContent;
        nextZone = nextVisible ? m_actionBarHeight : 0;
        pointerRequested = false;
    } else if (m_activeExternalAppId.isEmpty()) {
        // Aetheris system layer (Home / Library / Settings / etc.): hide & release zone if empty.
        nextMode = QStringLiteral("system");
        nextVisible = !m_shellAutoHidden && m_actionBarHasContent;
        nextZone = nextVisible ? m_actionBarHeight : 0;
        pointerRequested = false;
    } else if (m_inputMode == QStringLiteral("passthrough")) {
        // Third-party app in native gamepad passthrough mode: hide bar, release exclusiveZone.
        nextMode = QStringLiteral("passthrough");
        nextVisible = false;
        nextZone = 0;
        pointerRequested = false;
    } else if (m_inputMode == QStringLiteral("app_mapped")) {
        // Per-app mapped mode: keep semantic mapping & swap_ab active without virtual cursor.
        nextMode = QStringLiteral("app_mapped");
        nextVisible = m_actionBarHasContent;
        nextZone = nextVisible ? m_actionBarHeight : 0;
        pointerRequested = false;
    } else {
        // Third-party app in virtual pointer mode: keep bar only when it has hints + enable pointer.
        nextMode = QStringLiteral("pointer");
        nextVisible = m_actionBarHasContent;
        nextZone = nextVisible ? m_actionBarHeight : 0;
        pointerRequested = true;
    }

    if (pointerRequested) {
        enterExternalAppCursorState(QStringLiteral("pointer_mode_active"));
    } else if (!isShellSurfaceActive()) {
        // Switching back to a third-party app in passthrough or app_mapped mode must also
        // keep the cursor available to that app (never permanently trapped in BlankCursor).
        enterExternalAppCursorState(QStringLiteral("external_app_active"));
    }

    const bool modeChanged = (m_actionBarMode != nextMode);
    const bool barChanged = (modeChanged
                             || m_actionBarVisible != nextVisible
                             || m_actionBarExclusiveZone != nextZone);
    m_actionBarMode = nextMode;
    m_actionBarVisible = nextVisible;
    m_actionBarExclusiveZone = nextZone;

    applyLayerShellProperties();

    if (m_gamepadManager) {
        m_gamepadManager->requestSetInputMode(
            m_activeExternalAppId,
            m_inputMode,
            pointerRequested,
            m_overlayOpen || m_taskSwitcherOpen || m_promptVisible);
    }

    if (modeChanged)
        emit actionBarModeChanged();
    if (barChanged) {
        qInfo() << "[InputModeController] actionBar mode=" << m_actionBarMode
                << "visible=" << m_actionBarVisible
                << "exclusiveZone=" << m_actionBarExclusiveZone
                << "hasContent=" << m_actionBarHasContent
                << "pointerRequested=" << pointerRequested
                << "app=" << m_activeExternalAppId;
        emit actionBarStateChanged();
    }
}

void InputModeController::applyLayerShellProperties()
{
    if (!m_actionBarWindow || !m_layerShellActive)
        return;

#ifdef AETHERIS_HAVE_LAYERSHELLQT
    auto *lsWin = LayerShellQt::Window::get(m_actionBarWindow);
    if (lsWin) {
        const int zone = m_actionBarVisible ? m_actionBarHeight : 0;
        if (!m_lastAppliedOverlayLayer) {
            lsWin->setLayer(LayerShellQt::Window::LayerOverlay);
            m_lastAppliedOverlayLayer = true;
        }
        if (m_lastAppliedExclusiveZone != zone) {
            lsWin->setExclusiveZone(zone);
            m_lastAppliedExclusiveZone = zone;
        }
        if (m_actionBarVisible) {
            if (m_actionBarWindow->height() != m_actionBarHeight)
                m_actionBarWindow->setHeight(m_actionBarHeight);
            if (!m_lastAppliedVisible || !m_actionBarWindow->isVisible()) {
                m_actionBarWindow->show();
                m_lastAppliedVisible = true;
            }
        } else {
            if (m_lastAppliedVisible || m_actionBarWindow->isVisible()) {
                m_actionBarWindow->hide();
                m_lastAppliedVisible = false;
            }
        }
    }
#endif
}
