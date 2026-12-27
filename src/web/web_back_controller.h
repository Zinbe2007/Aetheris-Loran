#pragma once

#include <QObject>
#include <QtGlobal>

// =============================================================================
// Aetheris 观澜 · Loran - 网页返回键优先级状态机 (WebBackController)
// =============================================================================
// 统一返回优先级（与产品交互规则一致）：
//   1. 系统输入法打开            → 关闭输入法
//   2. 网页临时界面（弹窗/下拉） → 关闭临时界面
//   3. 可回退的导航历史          → 返回上一页
//   4. 网页内部明确的返回操作    → 执行一次网页返回
//   5. 已无可返回内容            → 第一次进入“待退出”状态，第二次确认退出
// =============================================================================

class WebBackController : public QObject
{
    Q_OBJECT
    Q_PROPERTY(int exitWindowMs READ exitWindowMs WRITE setExitWindowMs NOTIFY exitWindowMsChanged)
    Q_PROPERTY(bool exitArmed READ exitArmed NOTIFY exitArmedChanged)

public:
    enum Decision {
        CloseIme = 0,
        DismissTransient = 1,
        GoBack = 2,
        PageBack = 3,
        ArmExit = 4,
        Exit = 5
    };
    Q_ENUM(Decision)

    explicit WebBackController(QObject *parent = nullptr);

    int exitWindowMs() const;
    void setExitWindowMs(int ms);

    bool exitArmed() const;

    // 纯状态机，nowMs 用于测试注入。
    Decision evaluate(bool imeOpen, bool transientActive, bool canGoBack,
                      bool pageBackAvailable, qint64 nowMs);

    Q_INVOKABLE int decide(bool imeOpen, bool transientActive, bool canGoBack,
                           bool pageBackAvailable);
    // 显式进入“待退出”状态（供浏览器模式/回退失败后使用），不做二次决策。
    Q_INVOKABLE void arm();
    Q_INVOKABLE void reset();

    static QString decisionLabel(Decision decision);
    Q_INVOKABLE QString decisionName(int decision) const;

signals:
    void exitWindowMsChanged();
    void exitArmedChanged();

private:
    int m_exitWindowMs = 2600;
    qint64 m_armedAtMs = -1;
    qint64 m_lastPageBackMs = -1;
};