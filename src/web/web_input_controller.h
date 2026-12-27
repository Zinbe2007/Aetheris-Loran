#pragma once

#include <QElapsedTimer>
#include <QObject>
#include <QPointF>
#include <QString>
#include <QTimer>
#include <QtGlobal>

// =============================================================================
// Aetheris 观澜 · Loran - 统一网页输入控制器 (WebInputController)
// =============================================================================
// 职责：把遥控器 / 键盘 / 游戏手柄的原始输入翻译为语义动作，并统一管理：
//   1. 按键长按、重复触发与释放（唯一节拍来源，避免 Qt 自动重复与自研重复叠加）；
//   2. 摇杆死区 + 迟滞 + 回中再触发，杜绝轻微偏移导致焦点连续移动；
//   3. 输入归属仲裁：Shell 全局安全快捷键永远优先，网页文本编辑态直接放行；
//   4. 同一动作只产生一次语义信号，Shell / WebView / 网页脚本不会重复处理。
// =============================================================================

class WebInputController : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool active READ isActive WRITE setActive NOTIFY activeChanged)
    Q_PROPERTY(bool editing READ isEditing WRITE setEditing NOTIFY editingChanged)
    Q_PROPERTY(bool scrollOnly READ isScrollOnly WRITE setScrollOnly NOTIFY scrollOnlyChanged)
    Q_PROPERTY(bool imeOpen READ isImeOpen WRITE setImeOpen NOTIFY imeOpenChanged)
    Q_PROPERTY(bool navigationEnabled READ isNavigationEnabled WRITE setNavigationEnabled
               NOTIFY navigationEnabledChanged)
    Q_PROPERTY(bool nativeConfirm READ nativeConfirm WRITE setNativeConfirm
               NOTIFY nativeConfirmChanged)
    Q_PROPERTY(bool pageOwnsBack READ isPageOwnsBack WRITE setPageOwnsBack
               NOTIFY pageOwnsBackChanged)
    Q_PROPERTY(int repeatDelay READ repeatDelay WRITE setRepeatDelay NOTIFY repeatDelayChanged)
    Q_PROPERTY(int repeatInterval READ repeatInterval WRITE setRepeatInterval NOTIFY repeatIntervalChanged)
    Q_PROPERTY(qreal stickDeadzone READ stickDeadzone WRITE setStickDeadzone NOTIFY stickDeadzoneChanged)
    Q_PROPERTY(qint64 heldMs READ heldMs NOTIFY heldChanged)

public:
    enum Direction { Up = 0, Down = 1, Left = 2, Right = 3 };
    Q_ENUM(Direction)

    enum Source { Remote = 0, Keyboard = 1, Gamepad = 2 };
    Q_ENUM(Source)

    enum Route {
        Pass = 0,          // 不消费，交给网页 / Shell
        Consume = 1,       // 已由大屏输入层处理
        PassThenProbe = 2  // 先交给网页原生存处理，再由上层探测结果
    };
    Q_ENUM(Route)

    explicit WebInputController(QObject *parent = nullptr);

    bool isActive() const;
    void setActive(bool active);

    bool isEditing() const;
    void setEditing(bool editing);

    bool isScrollOnly() const;
    void setScrollOnly(bool scrollOnly);

    bool isImeOpen() const;
    void setImeOpen(bool open);

    // 站点规则为 native/off 时关闭受控导航：方向键与确认键交回网页原生处理，
    // 但返回 / 菜单 / 媒体键仍由 Shell 统一管理，保证始终可以回到桌面。
    bool isNavigationEnabled() const;
    void setNavigationEnabled(bool enabled);

    // 浏览器模式：确认键交还 Chromium 原生处理，保留 user gesture
    // （网页全屏 / 媒体播放 / 剪贴板等 API 需要真实用户手势）。
    bool nativeConfirm() const;
    void setNativeConfirm(bool enabled);

    // 网页自身拥有返回语义时（例如原生 <select> 弹层、聚焦中的富文本编辑器），
    // 返回键先交还网页处理一次，只有连续再次返回才进入系统返回链。
    bool isPageOwnsBack() const;
    void setPageOwnsBack(bool owns);

    int repeatDelay() const;
    void setRepeatDelay(int ms);

    int repeatInterval() const;
    void setRepeatInterval(int ms);

    qreal stickDeadzone() const;
    void setStickDeadzone(qreal deadzone);

    qint64 heldMs() const;

    Q_INVOKABLE int routeKey(int key, int modifiers, bool autoRepeat);
    Q_INVOKABLE bool pressAction(const QString &action, int source = Remote);
    Q_INVOKABLE bool releaseAction(const QString &action);
    Q_INVOKABLE void setStickAxis(qreal x, qreal y);
    Q_INVOKABLE void reset();
    Q_INVOKABLE bool isReservedShortcut(int key, int modifiers) const;
    Q_INVOKABLE int actionDirection(const QString &action) const;
    static QString actionNameForKey(int key);

signals:
    void activeChanged();
    void editingChanged();
    void scrollOnlyChanged();
    void imeOpenChanged();
    void navigationEnabledChanged();
    void nativeConfirmChanged();
    void pageOwnsBackChanged();
    void repeatDelayChanged();
    void repeatIntervalChanged();
    void stickDeadzoneChanged();
    void heldChanged();

    void navigation(int direction, bool repeat, qreal magnitude, qint64 heldMs, int source);
    void confirmed(bool repeat, int source);
    void backRequested(int source);
    void menuRequested(int source);
    void mediaRequested(const QString &action, int source);
    void scrollRequested(int direction, bool repeat, qreal magnitude, qint64 heldMs, int source);
    void actionStateChanged(const QString &action, bool pressed, int source);

private slots:
    void onRepeatTimeout();

private:
    void beginAction(const QString &action, int source, qreal magnitude);
    void endAction(const QString &action, int source);
    void emitAction(const QString &action, bool repeat, qreal magnitude, int source);
    bool isRepeatable(const QString &action) const;
    void updateStickDirection();

    bool m_active = false;
    bool m_editing = false;
    bool m_scrollOnly = false;
    bool m_imeOpen = false;
    bool m_navigationEnabled = true;
    bool m_nativeConfirm = false;
    bool m_pageOwnsBack = false;

    int m_repeatDelay = 400;
    int m_repeatInterval = 110;
    qreal m_deadzone = 0.30;
    qreal m_releaseRatio = 0.62;   // 迟滞：回落到 deadzone * ratio 以下才解除

    QString m_action;
    int m_source = Remote;
    qreal m_magnitude = 1.0;
    QElapsedTimer m_pressClock;

    QTimer m_repeatTimer;
    bool m_repeating = false;

    // 摇杆状态
    qreal m_stickX = 0.0;
    qreal m_stickY = 0.0;
    QString m_stickAction;
    QTimer m_stickTimer;
    qint64 m_stickStartedMs = 0;
    QElapsedTimer m_stickClock;
};