#include "web_input_controller.h"

#include <QDateTime>
#include <QKeySequence>
#include <QtMath>

namespace {

bool hasCommandModifier(int modifiers)
{
    return (modifiers & (Qt::ControlModifier | Qt::AltModifier | Qt::MetaModifier)) != 0;
}

// Shell 全局安全快捷键与系统级按键：网页输入层永不消费。
bool isShellReserved(int key, int modifiers)
{
    if (hasCommandModifier(modifiers))
        return true;

    if (key >= Qt::Key_F1 && key <= Qt::Key_F35)
        return true;

    switch (key) {
    case Qt::Key_VolumeUp:
    case Qt::Key_VolumeDown:
    case Qt::Key_VolumeMute:
    case Qt::Key_Tab:
    case Qt::Key_Backtab:
    case Qt::Key_SysReq:
    case Qt::Key_Print:
        return true;
    default:
        return false;
    }
}

QString actionForKey(int key)
{
    switch (key) {
    case Qt::Key_Up: return QStringLiteral("up");
    case Qt::Key_Down: return QStringLiteral("down");
    case Qt::Key_Left: return QStringLiteral("left");
    case Qt::Key_Right: return QStringLiteral("right");
    case Qt::Key_Return:
    case Qt::Key_Enter:
    case Qt::Key_Space:
    case Qt::Key_Select:
        return QStringLiteral("confirm");
    case Qt::Key_Escape:
    case Qt::Key_Back:
        return QStringLiteral("back");
    case Qt::Key_Menu: return QStringLiteral("menu");
    case Qt::Key_PageUp: return QStringLiteral("pageup");
    case Qt::Key_PageDown: return QStringLiteral("pagedown");
    case Qt::Key_MediaPlay:
    case Qt::Key_MediaPause:
    case Qt::Key_MediaTogglePlayPause:
        return QStringLiteral("playpause");
    case Qt::Key_MediaNext: return QStringLiteral("next");
    case Qt::Key_MediaPrevious: return QStringLiteral("prev");
    case Qt::Key_MediaStop: return QStringLiteral("stop");
    default: return QString();
    }
}

} // namespace

WebInputController::WebInputController(QObject *parent)
    : QObject(parent)
{
    m_repeatTimer.setSingleShot(true);
    connect(&m_repeatTimer, &QTimer::timeout, this, &WebInputController::onRepeatTimeout);

    m_stickTimer.setSingleShot(true);
    connect(&m_stickTimer, &QTimer::timeout, this, [this]() {
        if (m_stickAction.isEmpty())
            return;

        const int direction = actionDirection(m_stickAction);
        if (direction < 0)
            return;

        const qreal magnitude = qBound<qreal>(0.0, qAbs(direction == Left || direction == Right
                                                        ? m_stickX : m_stickY), 1.0);
        m_magnitude = magnitude;
        emit navigation(direction, true, magnitude, m_stickClock.elapsed(), Gamepad);

        const int interval = qBound(70, int(200.0 - 120.0 * magnitude), 220);
        m_stickTimer.start(interval);
    });
}

bool WebInputController::isActive() const { return m_active; }

void WebInputController::setActive(bool active)
{
    if (m_active == active)
        return;
    m_active = active;
    if (!active)
        reset();
    emit activeChanged();
}

bool WebInputController::isEditing() const { return m_editing; }

void WebInputController::setEditing(bool editing)
{
    if (m_editing == editing)
        return;
    m_editing = editing;
    if (editing)
        reset();
    emit editingChanged();
}

bool WebInputController::isScrollOnly() const { return m_scrollOnly; }

void WebInputController::setScrollOnly(bool scrollOnly)
{
    if (m_scrollOnly == scrollOnly)
        return;
    m_scrollOnly = scrollOnly;
    emit scrollOnlyChanged();
}

bool WebInputController::isImeOpen() const { return m_imeOpen; }

void WebInputController::setImeOpen(bool open)
{
    if (m_imeOpen == open)
        return;
    m_imeOpen = open;
    if (open)
        reset();
    emit imeOpenChanged();
}

bool WebInputController::isNavigationEnabled() const { return m_navigationEnabled; }

bool WebInputController::nativeConfirm() const { return m_nativeConfirm; }

void WebInputController::setNativeConfirm(bool enabled)
{
    if (m_nativeConfirm == enabled)
        return;
    m_nativeConfirm = enabled;
    emit nativeConfirmChanged();
}

void WebInputController::setNavigationEnabled(bool enabled)
{
    if (m_navigationEnabled == enabled)
        return;
    m_navigationEnabled = enabled;
    if (!enabled)
        reset();
    emit navigationEnabledChanged();
}

bool WebInputController::isPageOwnsBack() const { return m_pageOwnsBack; }

void WebInputController::setPageOwnsBack(bool owns)
{
    if (m_pageOwnsBack == owns)
        return;
    m_pageOwnsBack = owns;
    emit pageOwnsBackChanged();
}

int WebInputController::repeatDelay() const { return m_repeatDelay; }

void WebInputController::setRepeatDelay(int ms)
{
    const int clamped = qBound(120, ms, 2000);
    if (clamped == m_repeatDelay)
        return;
    m_repeatDelay = clamped;
    emit repeatDelayChanged();
}

int WebInputController::repeatInterval() const { return m_repeatInterval; }

void WebInputController::setRepeatInterval(int ms)
{
    const int clamped = qBound(40, ms, 1000);
    if (clamped == m_repeatInterval)
        return;
    m_repeatInterval = clamped;
    emit repeatIntervalChanged();
}

qreal WebInputController::stickDeadzone() const { return m_deadzone; }

void WebInputController::setStickDeadzone(qreal deadzone)
{
    const qreal clamped = qBound<qreal>(0.05, deadzone, 0.8);
    if (qFuzzyCompare(clamped, m_deadzone))
        return;
    m_deadzone = clamped;
    emit stickDeadzoneChanged();
}

qint64 WebInputController::heldMs() const
{
    return m_pressClock.isValid() ? m_pressClock.elapsed() : 0;
}

bool WebInputController::isReservedShortcut(int key, int modifiers) const
{
    return isShellReserved(key, modifiers);
}

int WebInputController::actionDirection(const QString &action) const
{
    if (action == QLatin1String("up")) return Up;
    if (action == QLatin1String("down")) return Down;
    if (action == QLatin1String("left")) return Left;
    if (action == QLatin1String("right")) return Right;
    return -1;
}

int WebInputController::routeKey(int key, int modifiers, bool autoRepeat)
{
    if (!m_active)
        return Pass;

    // 1. Shell 安全快捷键 / 系统音量键必须穿透，网页不得抢占。
    if (isReservedShortcut(key, modifiers))
        return Pass;

    // 2. 系统输入法面板打开时，按键归属输入法（面板自身持有焦点，此处仅兜底）。
    if (m_imeOpen)
        return Consume;

    // 3. 网页自身拥有返回语义：先交还网页处理一次（不吞掉 Escape）。
    if (m_pageOwnsBack && (key == Qt::Key_Escape || key == Qt::Key_Back))
        return PassThenProbe;

    // 4. 网页处于文本编辑态：完全放行原生编辑行为，只保留返回键给系统返回链。
    if (m_editing) {
        if (key == Qt::Key_Escape || key == Qt::Key_Back) {
            if (autoRepeat)
                return Consume;
            emit backRequested(Keyboard);
            return Consume;
        }
        return Pass;
    }

    const QString action = actionForKey(key);
    if (action.isEmpty())
        return Pass;

    // 站点规则关闭受控导航：方向键与确认键交回网页原生（Chromium 空间导航）。
    if (!m_navigationEnabled
            && (action == QLatin1String("up") || action == QLatin1String("down")
                || action == QLatin1String("left") || action == QLatin1String("right")
                || action == QLatin1String("confirm"))) {
        return Pass;
    }

    // 5. 浏览器模式：确认键保留真实键盘手势，交给 Chromium 原生激活
    //    （链接 / 按钮 / 表单 / 网页全屏等 API 需要 user gesture）。
    if (m_nativeConfirm && action == QLatin1String("confirm"))
        return Pass;

    // 6. 重复触发统一由本控制器节拍驱动，忽略 Qt 自身的自动重复。
    if (autoRepeat)
        return Consume;

    if (!pressAction(action, Keyboard))
        return Pass;

    return Consume;
}

bool WebInputController::pressAction(const QString &action, int source)
{
    if (!m_active || action.isEmpty())
        return false;
    if (action != QLatin1String("up") && action != QLatin1String("down")
            && action != QLatin1String("left") && action != QLatin1String("right")
            && action != QLatin1String("confirm") && action != QLatin1String("back")
            && action != QLatin1String("menu") && action != QLatin1String("pageup")
            && action != QLatin1String("pagedown") && action != QLatin1String("playpause")
            && action != QLatin1String("next") && action != QLatin1String("prev")
            && action != QLatin1String("stop")) {
        return false;
    }

    beginAction(action, source, 1.0);
    return true;
}

void WebInputController::beginAction(const QString &action, int source, qreal magnitude)
{
    // 单键状态机：新动作按下时，先安全释放旧动作，避免长按状态泄漏。
    if (!m_action.isEmpty() && m_action != action)
        endAction(m_action, m_source);

    m_action = action;
    m_source = source;
    m_magnitude = magnitude;
    m_repeating = false;
    m_pressClock.restart();

    emit actionStateChanged(action, true, source);
    emitAction(action, false, magnitude, source);
    emit heldChanged();

    if (isRepeatable(action)) {
        m_repeatTimer.setInterval(m_repeatDelay);
        m_repeatTimer.start();
    }
}

void WebInputController::endAction(const QString &action, int source)
{
    if (m_action.isEmpty() || m_action != action)
        return;

    m_repeatTimer.stop();
    m_repeating = false;
    m_action.clear();
    m_pressClock.invalidate();
    emit actionStateChanged(action, false, source);
    emit heldChanged();
}

bool WebInputController::releaseAction(const QString &action)
{
    if (m_action.isEmpty() || m_action != action)
        return false;
    endAction(action, m_source);
    return true;
}

QString WebInputController::actionNameForKey(int key)
{
    return actionForKey(key);
}

void WebInputController::onRepeatTimeout()
{
    if (m_action.isEmpty())
        return;

    m_repeating = true;
    emitAction(m_action, true, m_magnitude, m_source);

    m_repeatTimer.setInterval(m_repeatInterval);
    m_repeatTimer.start();
}

void WebInputController::emitAction(const QString &action, bool repeat, qreal magnitude, int source)
{
    const qint64 held = heldMs();

    if (action == QLatin1String("confirm")) {
        emit confirmed(repeat, source);
        return;
    }
    if (action == QLatin1String("back")) {
        if (!repeat)
            emit backRequested(source);
        return;
    }
    if (action == QLatin1String("menu")) {
        if (!repeat)
            emit menuRequested(source);
        return;
    }
    if (action == QLatin1String("pageup")) {
        emit scrollRequested(Up, repeat, magnitude, held, source);
        return;
    }
    if (action == QLatin1String("pagedown")) {
        emit scrollRequested(Down, repeat, magnitude, held, source);
        return;
    }
    if (action == QLatin1String("playpause") || action == QLatin1String("next")
            || action == QLatin1String("prev") || action == QLatin1String("stop")) {
        emit mediaRequested(action, source);
        return;
    }

    const int direction = actionDirection(action);
    if (direction >= 0)
        emit navigation(direction, repeat, magnitude, held, source);
}

bool WebInputController::isRepeatable(const QString &action) const
{
    return action == QLatin1String("up") || action == QLatin1String("down")
            || action == QLatin1String("left") || action == QLatin1String("right")
            || action == QLatin1String("pageup") || action == QLatin1String("pagedown")
            || action == QLatin1String("playpause");
}

void WebInputController::setStickAxis(qreal x, qreal y)
{
    m_stickX = qBound<qreal>(-1.0, x, 1.0);
    m_stickY = qBound<qreal>(-1.0, y, 1.0);

    if (!m_active) {
        m_stickAction.clear();
        m_stickTimer.stop();
        return;
    }

    updateStickDirection();
}

void WebInputController::updateStickDirection()
{
    const qreal absX = qAbs(m_stickX);
    const qreal absY = qAbs(m_stickY);
    const bool horizontalDominant = absX >= absY;
    const qreal dominantMagnitude = horizontalDominant ? absX : absY;

    QString nextAction;
    if (dominantMagnitude >= m_deadzone) {
        if (horizontalDominant)
            nextAction = m_stickX < 0 ? QStringLiteral("left") : QStringLiteral("right");
        else
            nextAction = m_stickY < 0 ? QStringLiteral("up") : QStringLiteral("down");
    }

    if (!m_stickAction.isEmpty()) {
        // 迟滞：必须明确回中或明确换向，才解除当前方向，避免抖动连发。
        const qreal currentMagnitude = (m_stickAction == QLatin1String("left")
                                        || m_stickAction == QLatin1String("right")) ? absX : absY;
        const bool sameDirection = (nextAction == m_stickAction);
        if (currentMagnitude < m_deadzone * m_releaseRatio || !sameDirection) {
            const QString released = m_stickAction;
            m_stickAction.clear();
            m_stickTimer.stop();
            emit actionStateChanged(released, false, Gamepad);
        }
    }

    if (m_stickAction.isEmpty() && !nextAction.isEmpty()) {
        m_stickAction = nextAction;
        m_magnitude = qMax<qreal>(m_deadzone, dominantMagnitude);
        m_stickClock.restart();

        emit actionStateChanged(m_stickAction, true, Gamepad);
        emit navigation(actionDirection(m_stickAction), false, m_magnitude, 0, Gamepad);

        const int interval = qBound(70, int(200.0 - 120.0 * m_magnitude), 220);
        m_stickTimer.start(interval);
    }
}

void WebInputController::reset()
{
    m_repeatTimer.stop();
    m_stickTimer.stop();
    m_repeating = false;

    if (!m_action.isEmpty()) {
        const QString action = m_action;
        m_action.clear();
        emit actionStateChanged(action, false, m_source);
    }
    if (!m_stickAction.isEmpty()) {
        const QString action = m_stickAction;
        m_stickAction.clear();
        emit actionStateChanged(action, false, Gamepad);
    }

    m_stickX = 0.0;
    m_stickY = 0.0;
    m_pressClock.invalidate();
    emit heldChanged();
}