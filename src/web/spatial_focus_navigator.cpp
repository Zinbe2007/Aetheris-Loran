#include "spatial_focus_navigator.h"

#include <QPointF>
#include <QSizeF>
#include <QVariant>
#include <QtMath>
#include <algorithm>

namespace {

constexpr qreal kEpsilon = 1.0;

// 主轴/次轴几何关系。
// primary : 沿移动方向两矩形之间的间隙（重叠或相邻为 0）
// perp    : 考虑“轨道重叠”后的垂直偏移量（0 表示完全对齐）
// overlap : 垂直于移动方向上的重叠长度（像素）
struct AxisInfo
{
    qreal primary = 0.0;
    qreal perp = 0.0;
    qreal overlap = 0.0;
};

qreal laneOverlap(const QRectF &a, const QRectF &b, Qt::Orientation orientation)
{
    if (orientation == Qt::Horizontal)
        return qMin(a.right(), b.right()) - qMax(a.left(), b.left());
    return qMin(a.bottom(), b.bottom()) - qMax(a.top(), b.top());
}

bool computeAxes(const QRectF &origin, const QRectF &candidate,
                 SpatialFocusNavigator::Direction direction, AxisInfo *info)
{
    const QPointF oc = origin.center();
    const QPointF cc = candidate.center();
    qreal primary = 0.0;
    qreal perpGap = 0.0;
    qreal overlap = 0.0;

    switch (direction) {
    case SpatialFocusNavigator::Right:
        if (cc.x() - oc.x() <= kEpsilon)
            return false;
        primary = qMax<qreal>(0.0, candidate.left() - origin.right());
        overlap = laneOverlap(origin, candidate, Qt::Vertical);
        perpGap = qAbs(cc.y() - oc.y());
        break;
    case SpatialFocusNavigator::Left:
        if (oc.x() - cc.x() <= kEpsilon)
            return false;
        primary = qMax<qreal>(0.0, origin.left() - candidate.right());
        overlap = laneOverlap(origin, candidate, Qt::Vertical);
        perpGap = qAbs(cc.y() - oc.y());
        break;
    case SpatialFocusNavigator::Down:
        if (cc.y() - oc.y() <= kEpsilon)
            return false;
        primary = qMax<qreal>(0.0, candidate.top() - origin.bottom());
        overlap = laneOverlap(origin, candidate, Qt::Horizontal);
        perpGap = qAbs(cc.x() - oc.x());
        break;
    case SpatialFocusNavigator::Up:
        if (oc.y() - cc.y() <= kEpsilon)
            return false;
        primary = qMax<qreal>(0.0, origin.top() - candidate.bottom());
        overlap = laneOverlap(origin, candidate, Qt::Horizontal);
        perpGap = qAbs(cc.x() - oc.x());
        break;
    default:
        return false;
    }

    const qreal lane = qMax<qreal>(0.0, overlap);
    // 轨道重叠越多，视觉上越“正对”，扣除其一半宽度作为有效偏移。
    info->primary = primary;
    info->overlap = lane;
    info->perp = qMax<qreal>(0.0, perpGap - lane * 0.5);
    return true;
}

qreal perpendicularExtent(const QRectF &rect, SpatialFocusNavigator::Direction direction)
{
    return (direction == SpatialFocusNavigator::Up || direction == SpatialFocusNavigator::Down)
            ? rect.width() : rect.height();
}

} // namespace

SpatialFocusNavigator::SpatialFocusNavigator(QObject *parent)
    : QObject(parent)
{
}

SpatialFocusNavigator::Selection SpatialFocusNavigator::choose(
        const QVector<WebFocusCandidate> &candidates,
        const QRectF &origin,
        const QRectF &viewport,
        Direction direction,
        bool allowOffscreen)
{
    Selection result;
    if (direction == None || viewport.isEmpty())
        return result;

    const QRectF effectiveOrigin = origin.isNull() || origin.isEmpty() ? viewport : origin;
    const qreal extent = perpendicularExtent(effectiveOrigin, direction);
    const qreal originArea = qMax<qreal>(1.0, effectiveOrigin.width() * effectiveOrigin.height());

    for (int i = 0; i < candidates.size(); ++i) {
        const WebFocusCandidate &candidate = candidates.at(i);
        if (!candidate.visible || !candidate.enabled)
            continue;
        if (candidate.rect.width() < 2.0 || candidate.rect.height() < 2.0)
            continue;

        // 不把“包裹住当前焦点的容器”当作下一目标，否则会退回到外层大容器。
        if (candidate.rect.contains(effectiveOrigin)
                || candidate.rect.width() * candidate.rect.height() > originArea * 6.0)
            continue;

        AxisInfo axes;
        if (!computeAxes(effectiveOrigin, candidate.rect, direction, &axes))
            continue;

        // 方向锥：拒绝与移动方向明显无关的远处元素（例如按“下”却跳到侧边栏）。
        // 主轴越远，允许的横向偏移上限越大（1.8 倍 + 60px 基准）；
        // 同时不超过当前元素横向尺寸的 75%，保证“下”不会变成“右下”。
        const qreal coneAllowance = axes.primary * 1.8 + 60.0;
        if (axes.perp > coneAllowance && axes.perp > qMax<qreal>(48.0, extent * 0.75))
            continue;

        const bool candidateInViewport = candidate.inViewport && candidate.rect.intersects(viewport);
        const qreal diagonal = qSqrt(viewport.width() * viewport.width()
                                     + viewport.height() * viewport.height());
        if (!candidateInViewport) {
            if (!allowOffscreen)
                continue;
            // 超出“一屏半”的候选需要滚动太久，视为无关目标。
            if (axes.primary > diagonal * 1.5)
                continue;
        }

        qreal score = axes.primary + axes.perp * 1.9;
        if (axes.overlap > 0.0)
            score *= 0.85;
        score += qMin<qreal>(axes.perp, 600.0) * 0.12
                 * qBound<qreal>(0.0, axes.perp / qMax<qreal>(axes.primary, 1.0), 1.0);
        if (!candidateInViewport)
            score += 260.0;
        if (candidate.container)
            score += 40.0;

        const Qt::Orientation laneOrientation =
                (direction == Up || direction == Down) ? Qt::Horizontal : Qt::Vertical;
        bool better = false;
        if (result.index < 0) {
            better = true;
        } else if (score < result.score - 0.5) {
            better = true;
        } else if (qAbs(score - result.score) <= 0.5) {
            // 同分裁决：优先轨道重叠更多者，其次 DOM 顺序更靠前者，保证结果稳定。
            const qreal previousOverlap = laneOverlap(effectiveOrigin,
                                                      candidates.at(result.index).rect,
                                                      laneOrientation);
            if (axes.overlap > previousOverlap + 0.5)
                better = true;
            else if (qAbs(axes.overlap - previousOverlap) <= 0.5
                     && candidate.order < candidates.at(result.index).order)
                better = true;
        }

        if (better) {
            result.index = i;
            result.score = score;
            result.offscreen = !candidateInViewport;
            const qreal total = axes.primary + axes.perp + 1.0;
            result.confidence = qBound<qreal>(0.0, 1.0 - axes.perp / total, 1.0);
            if (!candidateInViewport)
                result.confidence *= 0.6;
        }
    }

    return result;
}

SpatialFocusNavigator::Selection SpatialFocusNavigator::chooseInitial(
        const QVector<WebFocusCandidate> &candidates, const QRectF &viewport)
{
    Selection result;
    if (viewport.isEmpty())
        return result;

    const QPointF center = viewport.center();
    const qreal viewportArea = qMax<qreal>(1.0, viewport.width() * viewport.height());

    for (int i = 0; i < candidates.size(); ++i) {
        const WebFocusCandidate &candidate = candidates.at(i);
        if (!candidate.visible || !candidate.enabled || !candidate.inViewport)
            continue;
        if (candidate.rect.width() < 2.0 || candidate.rect.height() < 2.0)
            continue;
        if (candidate.rect.width() * candidate.rect.height() > viewportArea * 0.85)
            continue;

        const QPointF cc = candidate.rect.center();
        qreal score = qAbs(cc.x() - center.x()) * 0.55 + qAbs(cc.y() - center.y());
        if (candidate.container)
            score += 30.0;

        if (result.index < 0 || score < result.score - 0.5) {
            result.index = i;
            result.score = score;
            result.offscreen = false;
            result.confidence = 0.5;
        }
    }

    return result;
}

QVector<WebFocusCandidate> SpatialFocusNavigator::fromVariantList(const QVariantList &list)
{
    QVector<WebFocusCandidate> candidates;
    candidates.reserve(list.size());

    int fallbackOrder = 0;
    for (const QVariant &entry : list) {
        const QVariantMap map = entry.toMap();
        if (map.isEmpty())
            continue;

        WebFocusCandidate candidate;
        candidate.id = map.value(QStringLiteral("id")).toString();
        candidate.rect = QRectF(map.value(QStringLiteral("x")).toReal(),
                                map.value(QStringLiteral("y")).toReal(),
                                map.value(QStringLiteral("w")).toReal(),
                                map.value(QStringLiteral("h")).toReal());
        candidate.visible = map.value(QStringLiteral("visible"), true).toBool();
        candidate.enabled = map.value(QStringLiteral("enabled"), true).toBool();
        candidate.inViewport = map.value(QStringLiteral("inViewport"), true).toBool();
        candidate.container = map.value(QStringLiteral("container"), false).toBool();
        candidate.order = map.value(QStringLiteral("order"), fallbackOrder).toInt();
        ++fallbackOrder;

        if (candidate.id.isEmpty())
            candidate.id = QStringLiteral("c%1").arg(candidate.order);

        candidates.append(candidate);
    }

    return candidates;
}

QVariantMap SpatialFocusNavigator::toVariantMap(const Selection &selection)
{
    QVariantMap map;
    map.insert(QStringLiteral("index"), selection.index);
    map.insert(QStringLiteral("score"), selection.score);
    map.insert(QStringLiteral("confidence"), selection.confidence);
    map.insert(QStringLiteral("offscreen"), selection.offscreen);
    return map;
}

QVariantMap SpatialFocusNavigator::select(const QVariantList &candidates,
                                          qreal ox, qreal oy, qreal ow, qreal oh,
                                          qreal vx, qreal vy, qreal vw, qreal vh,
                                          int direction, bool allowOffscreen) const
{
    const QVector<WebFocusCandidate> parsed = fromVariantList(candidates);
    const Selection selection = choose(parsed, QRectF(ox, oy, ow, oh),
                                       QRectF(vx, vy, vw, vh),
                                       static_cast<Direction>(direction), allowOffscreen);

    QVariantMap map = toVariantMap(selection);
    if (selection.index >= 0 && selection.index < parsed.size()) {
        map.insert(QStringLiteral("id"), parsed.at(selection.index).id);
        map.insert(QStringLiteral("rect"), QVariant::fromValue(parsed.at(selection.index).rect));
    } else {
        map.insert(QStringLiteral("id"), QString());
    }
    return map;
}

QVariantMap SpatialFocusNavigator::selectInitial(const QVariantList &candidates,
                                                 qreal vx, qreal vy, qreal vw, qreal vh) const
{
    const QVector<WebFocusCandidate> parsed = fromVariantList(candidates);
    const Selection selection = chooseInitial(parsed, QRectF(vx, vy, vw, vh));

    QVariantMap map = toVariantMap(selection);
    if (selection.index >= 0 && selection.index < parsed.size()) {
        map.insert(QStringLiteral("id"), parsed.at(selection.index).id);
        map.insert(QStringLiteral("rect"), QVariant::fromValue(parsed.at(selection.index).rect));
    } else {
        map.insert(QStringLiteral("id"), QString());
    }
    return map;
}

QString SpatialFocusNavigator::directionName(Direction direction)
{
    switch (direction) {
    case Up: return QStringLiteral("up");
    case Down: return QStringLiteral("down");
    case Left: return QStringLiteral("left");
    case Right: return QStringLiteral("right");
    default: return QStringLiteral("none");
    }
}