#pragma once

#include <QObject>
#include <QRectF>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>

// =============================================================================
// Aetheris 观澜 · Loran - 网页空间焦点选择器 (SpatialFocusNavigator)
// =============================================================================
// 纯几何决策模块，不依赖 QtWebEngine，也不修改网页状态：
//   * 输入：当前焦点矩形、视口矩形、方向、候选元素矩形集合；
//   * 输出：唯一的下一个焦点候选（索引 + 置信度）或“无合适目标”。
//
// 设计要点：
// 1. 仅接受位于目标方向半平面内的候选，避免“反向跳转”；
// 2. 同时考虑主轴距离、垂直偏移、重叠程度与视觉夹角；
// 3. 通过方向锥（cone）拒绝与移动方向无关的远处元素；
// 4. 视口外元素优先级下调，但仍可作为滚动目标（由上层滚动策略配合）；
// 5. 结果稳定：同分时按重叠度 → DOM 顺序决定，避免焦点抖动。
// =============================================================================

struct WebFocusCandidate
{
    QString id;
    QRectF rect;                    // 视口坐标系（CSS px）
    bool visible = true;
    bool enabled = true;
    bool inViewport = true;
    bool container = false;         // iframe / 内嵌容器（跨域降级目标）
    int order = 0;                  // DOM 顺序，仅用于稳定同分裁决
};

class SpatialFocusNavigator : public QObject
{
    Q_OBJECT

public:
    enum Direction {
        None = -1,
        Up = 0,
        Down = 1,
        Left = 2,
        Right = 3
    };
    Q_ENUM(Direction)

    struct Selection
    {
        int index = -1;
        qreal score = 0.0;
        qreal confidence = 0.0;     // 0..1，越高表示几何关系越明确
        bool offscreen = false;
    };

    explicit SpatialFocusNavigator(QObject *parent = nullptr);

    // 纯函数实现，供单元测试与 QML 共同使用。
    static Selection choose(const QVector<WebFocusCandidate> &candidates,
                            const QRectF &origin,
                            const QRectF &viewport,
                            Direction direction,
                            bool allowOffscreen = true);

    // 无当前焦点时的初始落点：取最靠近视口中心（并轻微偏向阅读起点）的元素。
    static Selection chooseInitial(const QVector<WebFocusCandidate> &candidates,
                                   const QRectF &viewport);

    // ---- QML 入口 -----------------------------------------------------------
    // candidates: [{id, x, y, w, h, visible, enabled, inViewport, container, order}]
    Q_INVOKABLE QVariantMap select(const QVariantList &candidates,
                                   qreal ox, qreal oy, qreal ow, qreal oh,
                                   qreal vx, qreal vy, qreal vw, qreal vh,
                                   int direction,
                                   bool allowOffscreen = true) const;

    Q_INVOKABLE QVariantMap selectInitial(const QVariantList &candidates,
                                          qreal vx, qreal vy, qreal vw, qreal vh) const;

    static QVector<WebFocusCandidate> fromVariantList(const QVariantList &list);
    static QVariantMap toVariantMap(const Selection &selection);

private:
    static QString directionName(Direction direction);
};