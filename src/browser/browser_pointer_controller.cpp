#include "browser_pointer_controller.h"

#include <QCoreApplication>
#include <QCursor>
#include <QDateTime>
#include <QMouseEvent>
#include <QPointingDevice>
#include <QQuickWindow>
#include <QWheelEvent>
#include <QtMath>

namespace {
class SyntheticMouseGuard {
public:
    SyntheticMouseGuard(bool &active, qint64 &lastMs)
        : m_active(active), m_prev(active)
    {
        m_active = true;
        lastMs = QDateTime::currentMSecsSinceEpoch();
    }
    ~SyntheticMouseGuard()
    {
        m_active = m_prev;
    }

private:
    bool &m_active;
    bool m_prev;
};
} // namespace

BrowserPointerController::BrowserPointerController(QObject *parent)
    : QObject(parent)
{
}

void BrowserPointerController::setWindow(QQuickWindow *window)
{
    if (m_window == window)
        return;
    m_window = window;
    if (m_window) {
        m_position = QPointF(m_window->width() / 2.0, m_window->height() / 2.0);
        emit positionChanged();
    }
    emit windowChanged();
}

bool BrowserPointerController::isNearSyntheticPosition(const QPointF &pos, qreal tolerance) const
{
    const qreal dx = pos.x() - m_position.x();
    const qreal dy = pos.y() - m_position.y();
    return (dx * dx + dy * dy) <= (tolerance * tolerance);
}

QPointF BrowserPointerController::clampToWindow(const QPointF &point) const
{
    if (!m_window)
        return point;
    return QPointF(qBound(0.0, point.x(), qreal(m_window->width() - 1)),
                   qBound(0.0, point.y(), qreal(m_window->height() - 1)));
}

void BrowserPointerController::moveTo(qreal x, qreal y)
{
    const QPointF next = clampToWindow(QPointF(x, y));
    if (qFuzzyCompare(next.x(), m_position.x()) && qFuzzyCompare(next.y(), m_position.y()))
        return;
    m_position = next;
    emit positionChanged();

    if (!m_window)
        return;
    SyntheticMouseGuard guard(m_injectingSyntheticMouse, m_lastSyntheticMouseMs);
    QCursor::setPos(m_window->mapToGlobal(m_position.toPoint()));
    sendMouse(QEvent::MouseMove, Qt::NoButton, Qt::NoButton);
}

void BrowserPointerController::moveBy(qreal dx, qreal dy)
{
    moveTo(m_position.x() + dx, m_position.y() + dy);
}

void BrowserPointerController::sendMouse(QEvent::Type type, Qt::MouseButton button,
                                         Qt::MouseButtons buttons)
{
    if (!m_window)
        return;
    SyntheticMouseGuard guard(m_injectingSyntheticMouse, m_lastSyntheticMouseMs);
    const QPointF local = m_position;
    const QPointF global = m_window->mapToGlobal(local.toPoint());
    QMouseEvent event(type, local, local, global, button, buttons,
                      Qt::NoModifier, QPointingDevice::primaryPointingDevice());
    QCoreApplication::sendEvent(m_window, &event);
}

void BrowserPointerController::click()
{
    if (!m_window)
        return;
    SyntheticMouseGuard guard(m_injectingSyntheticMouse, m_lastSyntheticMouseMs);
    // 先发一次 move，确保 Chromium 已经更新 hover 目标。
    sendMouse(QEvent::MouseMove, Qt::NoButton, Qt::NoButton);
    sendMouse(QEvent::MouseButtonPress, Qt::LeftButton, Qt::LeftButton);
    sendMouse(QEvent::MouseButtonRelease, Qt::LeftButton, Qt::NoButton);
    qInfo() << "[BROWSER-POINTER] click at" << m_position;
}

void BrowserPointerController::rightClick()
{
    if (!m_window)
        return;
    SyntheticMouseGuard guard(m_injectingSyntheticMouse, m_lastSyntheticMouseMs);
    sendMouse(QEvent::MouseMove, Qt::NoButton, Qt::NoButton);
    sendMouse(QEvent::MouseButtonPress, Qt::RightButton, Qt::RightButton);
    sendMouse(QEvent::MouseButtonRelease, Qt::RightButton, Qt::NoButton);
}

void BrowserPointerController::scroll(qreal dx, qreal dy)
{
    if (!m_window)
        return;
    SyntheticMouseGuard guard(m_injectingSyntheticMouse, m_lastSyntheticMouseMs);
    const QPoint angleDelta(qRound(dx * 120.0), qRound(dy * 120.0));
    QWheelEvent event(m_position, m_window->mapToGlobal(m_position.toPoint()),
                      QPoint(), angleDelta, Qt::NoButton, Qt::NoModifier,
                      Qt::NoScrollPhase, false);
    QCoreApplication::sendEvent(m_window, &event);
}

void BrowserPointerController::reset()
{
    if (!m_window)
        return;
    m_position = QPointF(m_window->width() / 2.0, m_window->height() / 2.0);
    emit positionChanged();
}