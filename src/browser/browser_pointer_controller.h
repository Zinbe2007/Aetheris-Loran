#pragma once

#include <QObject>
#include <QPointF>
#include <QPointer>
#include <QEvent>
#include <QQuickWindow>

// =============================================================================
// Aetheris Browser - 大屏指针模式输入注入器 (BrowserPointerController)
// =============================================================================
// 遥控器 / 手柄默认使用空间焦点导航；当用户显式切换到“指针模式”时，由本类
// 把虚拟光标坐标转换为真实的 QMouseEvent 注入 Qt Quick 窗口，从而让网页
// 获得 hover / click 语义。仅用于浏览器指针模式，不修改系统鼠标设置。
// =============================================================================

class BrowserPointerController : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QQuickWindow *window READ window WRITE setWindow NOTIFY windowChanged)
    Q_PROPERTY(qreal x READ x NOTIFY positionChanged)
    Q_PROPERTY(qreal y READ y NOTIFY positionChanged)

public:
    explicit BrowserPointerController(QObject *parent = nullptr);

    QQuickWindow *window() const { return m_window; }
    void setWindow(QQuickWindow *window);

    qreal x() const { return m_position.x(); }
    qreal y() const { return m_position.y(); }
    QPointF position() const { return m_position; }
    bool isSyntheticInputActive() const { return m_injectingSyntheticMouse; }
    qint64 lastSyntheticMouseMs() const { return m_lastSyntheticMouseMs; }
    bool isNearSyntheticPosition(const QPointF &pos, qreal tolerance = 24.0) const;

    Q_INVOKABLE void moveTo(qreal x, qreal y);
    Q_INVOKABLE void moveBy(qreal dx, qreal dy);
    Q_INVOKABLE void click();
    Q_INVOKABLE void rightClick();
    Q_INVOKABLE void scroll(qreal dx, qreal dy);
    Q_INVOKABLE void reset();

signals:
    void windowChanged();
    void positionChanged();

private:
    void sendMouse(QEvent::Type type, Qt::MouseButton button, Qt::MouseButtons buttons);
    QPointF clampToWindow(const QPointF &point) const;

    QPointer<QQuickWindow> m_window;
    QPointF m_position { 0, 0 };
    bool m_injectingSyntheticMouse = false;
    qint64 m_lastSyntheticMouseMs = 0;
};