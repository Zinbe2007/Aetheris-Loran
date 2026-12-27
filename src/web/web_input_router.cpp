#include "web_input_router.h"

#include <QKeyEvent>
#include <QQuickItem>
#include <QQuickWindow>
#include <QDebug>
#include <QLoggingCategory>

static bool webInputTraceEnabled()
{
    static const bool enabled = qEnvironmentVariableIsSet("AETHERIS_WEB_INPUT_TRACE");
    return enabled;
}

WebInputRouter::WebInputRouter(QObject *parent)
    : QObject(parent)
{
}

bool WebInputRouter::isActive() const { return m_active; }

void WebInputRouter::setActive(bool active)
{
    if (m_active == active)
        return;
    m_active = active;
    if (webInputTraceEnabled())
        qInfo() << "[WEB-INPUT] router active =" << active;
    if (!active && m_controller)
        m_controller->reset();
    emit activeChanged();
}

WebInputController *WebInputRouter::controller() const { return m_controller; }

void WebInputRouter::setController(WebInputController *controller)
{
    if (m_controller == controller)
        return;
    m_controller = controller;
    emit controllerChanged();
}

QQuickItem *WebInputRouter::focusScopeItem() const { return m_focusItem; }

void WebInputRouter::setFocusScopeItem(QQuickItem *item)
{
    if (m_focusItem == item)
        return;
    m_focusItem = item;
    emit focusScopeItemChanged();
}

void WebInputRouter::attachTo(QObject *window)
{
    auto *quickWindow = qobject_cast<QQuickWindow *>(window);
    if (m_window == quickWindow)
        return;

    detach();
    if (!quickWindow)
        return;

    m_window = quickWindow;
    quickWindow->installEventFilter(this);
    if (webInputTraceEnabled())
        qInfo() << "[WEB-INPUT] router attached to window" << quickWindow;
}

void WebInputRouter::detach()
{
    if (m_window)
        m_window->removeEventFilter(this);
    m_window.clear();
}

bool WebInputRouter::ownsWebFocus() const
{
    if (!m_window || !m_focusItem)
        return false;

    QQuickItem *item = m_window->activeFocusItem();
    while (item) {
        if (item == m_focusItem)
            return true;
        item = item->parentItem();
    }
    return false;
}

void WebInputRouter::setContextMenuEnabled(bool enabled)
{
    if (m_contextMenuEnabled == enabled)
        return;
    m_contextMenuEnabled = enabled;
    emit contextMenuEnabledChanged();
}

bool WebInputRouter::contextMenuEnabled() const { return m_contextMenuEnabled; }

bool WebInputRouter::browserKeyEnabled() const { return m_browserKeyEnabled; }

void WebInputRouter::setBrowserKeyEnabled(bool enabled)
{
    if (m_browserKeyEnabled == enabled)
        return;
    m_browserKeyEnabled = enabled;
    emit browserKeyEnabledChanged();
}

QObject *WebInputRouter::browserKeyTarget() const { return m_browserKeyTarget.data(); }

void WebInputRouter::setBrowserKeyTarget(QObject *target)
{
    if (m_browserKeyTarget == target)
        return;
    m_browserKeyTarget = target;
    emit browserKeyTargetChanged();
}

static bool isBrowserShortcutCandidate(int key, int modifiers, bool webHasFocus)
{
    // 浏览器 UI 聚焦时允许用户把任意键（含裸键）绑定为浏览器动作；
    // handleBrowserKey 返回 false 时事件继续正常下发，不影响文字输入。
    if (!webHasFocus)
        return true;
    if (modifiers & (Qt::ControlModifier | Qt::AltModifier | Qt::MetaModifier))
        return true;
    if (key == Qt::Key_F5 || key == Qt::Key_F6 || key == Qt::Key_F10)
        return true;
    return false;
}

bool WebInputRouter::handleContextMenuEvent()
{
    if (!m_contextMenuEnabled)
        return false;
    emit contextMenuRequested();
    return true;
}

bool WebInputRouter::eventFilter(QObject *watched, QEvent *event)
{
    // 部分电视遥控器把“菜单”键上报为 ContextMenu 而不是 Qt.Key_Menu。
    // 浏览器视图激活时统一转为浏览器控制栏事件；其它 Shell 页面不受影响。
    if (event->type() == QEvent::ContextMenu && m_contextMenuEnabled) {
        emit contextMenuRequested();
        return true;
    }

    const QEvent::Type type = event->type();
    if (type != QEvent::KeyPress && type != QEvent::KeyRelease)
        return QObject::eventFilter(watched, event);

    auto *keyEvent = static_cast<QKeyEvent *>(event);
    const bool webHasFocus = (m_active && m_controller && ownsWebFocus());
    if (webInputTraceEnabled())
        qInfo() << "[WEB-INPUT] key event" << keyEvent->key() << "browserKey="
                << m_browserKeyEnabled << "target=" << m_browserKeyTarget.data();

    // 浏览器窗口级快捷键：不依赖 QML 当前焦点，保证遥控器 Menu / F6 / Ctrl+L
    // 在首页、控制栏、覆盖层和网页中行为一致。网页原生组合键（Ctrl+C 等）
    // 由 QML 的 handleBrowserKey 返回 false 后继续下发给网页。
    if (type == QEvent::KeyPress && m_browserKeyEnabled && m_browserKeyTarget
            && isBrowserShortcutCandidate(keyEvent->key(), int(keyEvent->modifiers()), webHasFocus)) {
        QVariant handledResult;
        const bool invoked = QMetaObject::invokeMethod(
                    m_browserKeyTarget, "handleBrowserKey",
                    Q_RETURN_ARG(QVariant, handledResult),
                    Q_ARG(QVariant, keyEvent->key()),
                    Q_ARG(QVariant, int(keyEvent->modifiers())),
                    Q_ARG(QVariant, keyEvent->isAutoRepeat()));
        const bool handled = invoked && handledResult.toBool();
        if (webInputTraceEnabled())
            qInfo() << "[WEB-INPUT] browserKey invoked=" << invoked << "handled=" << handled;
        if (handled) {
            event->accept();
            return true;
        }
    }

    if (!m_active || !m_controller)
        return QObject::eventFilter(watched, event);

    // 只有 WebView 持有焦点时才介入，Shell 其它页面完全不受影响。
    if (!ownsWebFocus()) {
        if (webInputTraceEnabled())
            qInfo() << "[WEB-INPUT] ignore key (web focus not owned)" << keyEvent->key();
        return QObject::eventFilter(watched, event);
    }

    if (type == QEvent::KeyRelease) {
        if (keyEvent->isAutoRepeat())
            return false;
        const QString action = WebInputController::actionNameForKey(keyEvent->key());
        if (!action.isEmpty() && m_controller->releaseAction(action)) {
            event->accept();
            return true;
        }
        return QObject::eventFilter(watched, event);
    }

    const int route = m_controller->routeKey(keyEvent->key(), keyEvent->modifiers(),
                                             keyEvent->isAutoRepeat());
    if (webInputTraceEnabled())
        qInfo() << "[WEB-INPUT] key" << keyEvent->key() << "route" << route;
    if (route == WebInputController::Consume) {
        event->accept();
        return true;
    }
    if (route == WebInputController::PassThenProbe) {
        // 不消费：事件继续交给网页原生处理（例如关闭 <select> 弹层），
        // 同时通知上层在本轮未消费时准备下一次系统返回。
        emit probeRequested(keyEvent->key());
        return false;
    }

    return QObject::eventFilter(watched, event);
}