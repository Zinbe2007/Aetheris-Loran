#pragma once

#include <QObject>
#include <QPointer>

#include "web_input_controller.h"

class QQuickItem;
class QQuickWindow;

// =============================================================================
// Aetheris 观澜 · Loran - 网页按键路由 (WebInputRouter)
// =============================================================================
// 作为 QQuickWindow 的事件过滤器，在事件到达 WebEngineView 之前统一裁决：
//   * 仅在“WebView 自身持有焦点”时介入，绝不劫持 Shell 其他页面的按键；
//   * Shell 全局安全快捷键（Ctrl/Alt/Meta 组合、F 键、音量键）永不拦截；
//   * 返回 Consume 时事件被吞掉，网页与 Shell 都不会重复处理；
//   * 返回 PassThenProbe 时先让网页原生处理，再由上层探测是否需要补充。
// =============================================================================

class WebInputRouter : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool active READ isActive WRITE setActive NOTIFY activeChanged)
    Q_PROPERTY(WebInputController *controller READ controller WRITE setController NOTIFY controllerChanged)
    Q_PROPERTY(QQuickItem *focusScopeItem READ focusScopeItem WRITE setFocusScopeItem NOTIFY focusScopeItemChanged)
    Q_PROPERTY(bool contextMenuEnabled READ contextMenuEnabled WRITE setContextMenuEnabled
               NOTIFY contextMenuEnabledChanged)
    Q_PROPERTY(bool browserKeyEnabled READ browserKeyEnabled WRITE setBrowserKeyEnabled
               NOTIFY browserKeyEnabledChanged)
    Q_PROPERTY(QObject *browserKeyTarget READ browserKeyTarget WRITE setBrowserKeyTarget
               NOTIFY browserKeyTargetChanged)

public:
    explicit WebInputRouter(QObject *parent = nullptr);

    bool isActive() const;
    void setActive(bool active);

    WebInputController *controller() const;
    void setController(WebInputController *controller);

    QQuickItem *focusScopeItem() const;
    void setFocusScopeItem(QQuickItem *item);

    bool contextMenuEnabled() const;
    void setContextMenuEnabled(bool enabled);

    bool browserKeyEnabled() const;
    void setBrowserKeyEnabled(bool enabled);

    QObject *browserKeyTarget() const;
    void setBrowserKeyTarget(QObject *target);

    // 返回 true 表示该事件已由浏览器处理（不中断其他页面）。
    Q_INVOKABLE bool handleContextMenuEvent();

    Q_INVOKABLE void attachTo(QObject *window);
    Q_INVOKABLE void detach();
    Q_INVOKABLE bool ownsWebFocus() const;

    bool eventFilter(QObject *watched, QEvent *event) override;

signals:
    void activeChanged();
    void controllerChanged();
    void focusScopeItemChanged();
    void probeRequested(int key);
    void contextMenuEnabledChanged();
    void contextMenuRequested();
    void browserKeyEnabledChanged();
    void browserKeyTargetChanged();

private:
    bool m_active = false;
    bool m_contextMenuEnabled = false;
    bool m_browserKeyEnabled = false;
    QPointer<QObject> m_browserKeyTarget;
    QPointer<WebInputController> m_controller;
    QPointer<QQuickItem> m_focusItem;
    QPointer<QQuickWindow> m_window;
};