#include "web_scroll_controller.h"

#include <QtMath>
#include <algorithm>

WebScrollController::WebScrollController(QObject *parent)
    : QObject(parent)
{
}

qreal WebScrollController::speedFactor(Source source, qint64 heldMs, qreal magnitude)
{
    const qint64 clampedHold = qMax<qint64>(0, heldMs);
    const qreal clampedMagnitude = qBound<qreal>(0.0, magnitude, 1.0);

    switch (source) {
    case Gamepad: {
        // 摇杆：立刻体现力度差异，随后缓慢加速；最大 2.2 倍。
        const qreal base = 0.55 + 0.85 * clampedMagnitude;
        const qreal accel = 1.0 + qMin<qreal>(clampedHold / 2400.0, 1.2);
        return qMin<qreal>(base * accel, 2.2);
    }
    case Keyboard: {
        const qreal accel = 1.0 + qMin<qreal>(clampedHold / 900.0, 1.5);
        return qMin<qreal>(accel, 2.5);
    }
    case Remote:
    default: {
        const qreal accel = 1.0 + qMin<qreal>(clampedHold / 1100.0, 1.4);
        return qMin<qreal>(accel, 2.4);
    }
    }
}

qreal WebScrollController::stepFor(Source source, qint64 heldMs, qreal magnitude)
{
    const qreal factor = speedFactor(source, heldMs, magnitude);
    qreal step = 0.0;

    switch (source) {
    case Gamepad:
        // 按力度连续推进；一次调用对应一帧量，由上层按重复节奏调用。
        step = 58.0 * qBound<qreal>(0.0, magnitude, 1.0) * factor;
        break;
    case Keyboard:
        step = 116.0 * factor;
        break;
    case Remote:
    default:
        step = 96.0 * factor;
        break;
    }

    return qBound<qreal>(18.0, step, 280.0);
}

QVector<WebScrollContainer> WebScrollController::chainFromVariantList(const QVariantList &list)
{
    QVector<WebScrollContainer> chain;
    chain.reserve(list.size());

    for (const QVariant &entry : list) {
        const QVariantMap map = entry.toMap();
        if (map.isEmpty())
            continue;

        WebScrollContainer container;
        container.id = map.value(QStringLiteral("id"), QStringLiteral("document")).toString();
        container.up = qMax<qreal>(0.0, map.value(QStringLiteral("up")).toReal());
        container.down = qMax<qreal>(0.0, map.value(QStringLiteral("down")).toReal());
        container.left = qMax<qreal>(0.0, map.value(QStringLiteral("left")).toReal());
        container.right = qMax<qreal>(0.0, map.value(QStringLiteral("right")).toReal());
        container.depth = map.value(QStringLiteral("depth"), chain.size()).toInt();
        chain.append(container);
    }

    // 纵深最小（最内层）优先，防御性排序，避免上层传入顺序错误。
    std::stable_sort(chain.begin(), chain.end(),
                     [](const WebScrollContainer &a, const WebScrollContainer &b) {
                         return a.depth < b.depth;
                     });
    return chain;
}

WebScrollController::Plan WebScrollController::plan(int direction, Source source,
                                                    qreal magnitude, qint64 heldMs,
                                                    const QVector<WebScrollContainer> &chain)
{
    Plan plan;

    qreal available = 0.0;
    for (int i = 0; i < chain.size(); ++i) {
        const WebScrollContainer &container = chain.at(i);
        switch (direction) {
        case 0: available = container.up; break;
        case 1: available = container.down; break;
        case 2: available = container.left; break;
        default: available = container.right; break;
        }

        // 命中第一个“该方向仍有剩余可滚动量”的容器即停止，
        // 保证同一次输入只驱动一个滚动容器。
        if (available > 0.5) {
            plan.handled = true;
            plan.targetId = container.id;
            plan.targetIndex = i;
            break;
        }
    }

    if (!plan.handled) {
        plan.atEdge = true;
        return plan;
    }

    const qreal step = qMin(stepFor(source, heldMs, magnitude), available);
    switch (direction) {
    case 0: plan.dy = -step; break;
    case 1: plan.dy = step; break;
    case 2: plan.dx = -step; break;
    default: plan.dx = step; break;
    }

    return plan;
}

QVariantMap WebScrollController::plan(int direction, int source, qreal magnitude,
                                      qint64 heldMs, const QVariantList &chain) const
{
    const Plan result = plan(direction, static_cast<Source>(source), magnitude, heldMs,
                             chainFromVariantList(chain));

    QVariantMap map;
    map.insert(QStringLiteral("handled"), result.handled);
    map.insert(QStringLiteral("targetIndex"), result.targetIndex);
    map.insert(QStringLiteral("targetId"), result.targetId);
    map.insert(QStringLiteral("dx"), result.dx);
    map.insert(QStringLiteral("dy"), result.dy);
    map.insert(QStringLiteral("atEdge"), result.atEdge);
    return map;
}