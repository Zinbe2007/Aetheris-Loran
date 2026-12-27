#pragma once

#include <QObject>
#include <QRectF>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>

// =============================================================================
// Aetheris 观澜 · Loran - 网页滚动策略 (WebScrollController)
// =============================================================================
// 与空间焦点导航严格分工：
//   1. 只要当前方向存在合理的焦点目标，就不滚动（由导航层优先处理）；
//   2. 只有调用方明确“无法移动焦点”时才进入本模块，决定滚动哪个容器；
//   3. 从内层滚动容器开始选择，命中即停止，避免页面与内部容器同时滚动；
//   4. 遥控器方向键为离散步进，摇杆为按力度连续滚动，长按逐渐加速并封顶。
// =============================================================================

struct WebScrollContainer
{
    QString id;          // "document" 表示顶层文档滚动
    qreal up = 0.0;      // 向上/左还能滚动的像素
    qreal down = 0.0;
    qreal left = 0.0;
    qreal right = 0.0;
    int depth = 0;       // 0 = 最内层
};

class WebScrollController : public QObject
{
    Q_OBJECT

public:
    enum Source {
        Remote = 0,      // 遥控器 / D-Pad
        Keyboard = 1,
        Gamepad = 2      // 模拟摇杆
    };
    Q_ENUM(Source)

    struct Plan
    {
        bool handled = false;
        int targetIndex = -1;
        QString targetId;
        qreal dx = 0.0;
        qreal dy = 0.0;
        bool atEdge = false;
    };

    explicit WebScrollController(QObject *parent = nullptr);

    static qreal speedFactor(Source source, qint64 heldMs, qreal magnitude);
    static qreal stepFor(Source source, qint64 heldMs, qreal magnitude);
    static Plan plan(int direction, Source source, qreal magnitude, qint64 heldMs,
                     const QVector<WebScrollContainer> &chain);

    static QVector<WebScrollContainer> chainFromVariantList(const QVariantList &list);

    // direction: 0=up 1=down 2=left 3=right
    // chain: [{id, up, down, left, right, depth}]，按由内到外排列
    Q_INVOKABLE QVariantMap plan(int direction, int source, qreal magnitude,
                                 qint64 heldMs, const QVariantList &chain) const;
};