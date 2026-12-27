#include "web_back_controller.h"

#include <QDateTime>

WebBackController::WebBackController(QObject *parent)
    : QObject(parent)
{
}

int WebBackController::exitWindowMs() const
{
    return m_exitWindowMs;
}

void WebBackController::setExitWindowMs(int ms)
{
    const int clamped = qBound(600, ms, 10000);
    if (clamped == m_exitWindowMs)
        return;
    m_exitWindowMs = clamped;
    emit exitWindowMsChanged();
}

bool WebBackController::exitArmed() const
{
    return m_armedAtMs >= 0;
}

WebBackController::Decision WebBackController::evaluate(bool imeOpen, bool transientActive,
                                                        bool canGoBack, bool pageBackAvailable,
                                                        qint64 nowMs)
{
    const auto disarm = [this]() {
        if (m_armedAtMs >= 0) {
            m_armedAtMs = -1;
            emit exitArmedChanged();
        }
    };

    if (imeOpen) {
        disarm();
        return CloseIme;
    }
    if (transientActive) {
        disarm();
        return DismissTransient;
    }
    if (canGoBack) {
        disarm();
        return GoBack;
    }
    // 网页内部返回只执行一次：紧接着的再次返回必须升级为系统退出，
    // 否则用户会被困在“网页内部返回”里无法离开网页。
    const bool pageBackRecently = m_lastPageBackMs >= 0
            && (nowMs - m_lastPageBackMs) <= 1600;
    if (pageBackAvailable && !pageBackRecently) {
        disarm();
        m_lastPageBackMs = nowMs;
        return PageBack;
    }

    const bool armedRecently = m_armedAtMs >= 0
            && (nowMs - m_armedAtMs) <= m_exitWindowMs;
    if (armedRecently) {
        m_armedAtMs = -1;
        emit exitArmedChanged();
        return Exit;
    }

    m_armedAtMs = nowMs;
    emit exitArmedChanged();
    return ArmExit;
}

int WebBackController::decide(bool imeOpen, bool transientActive, bool canGoBack,
                              bool pageBackAvailable)
{
    return static_cast<int>(evaluate(imeOpen, transientActive, canGoBack,
                                     pageBackAvailable,
                                     QDateTime::currentMSecsSinceEpoch()));
}

void WebBackController::arm()
{
    m_armedAtMs = QDateTime::currentMSecsSinceEpoch();
    emit exitArmedChanged();
}

void WebBackController::reset()
{
    m_lastPageBackMs = -1;
    if (m_armedAtMs < 0)
        return;
    m_armedAtMs = -1;
    emit exitArmedChanged();
}

QString WebBackController::decisionName(int decision) const
{
    return decisionLabel(static_cast<Decision>(decision));
}

QString WebBackController::decisionLabel(Decision decision)
{
    switch (decision) {
    case CloseIme: return QStringLiteral("closeIme");
    case DismissTransient: return QStringLiteral("dismissTransient");
    case GoBack: return QStringLiteral("goBack");
    case PageBack: return QStringLiteral("pageBack");
    case ArmExit: return QStringLiteral("armExit");
    case Exit: return QStringLiteral("exit");
    }
    return QStringLiteral("unknown");
}