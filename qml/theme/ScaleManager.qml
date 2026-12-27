import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - UI 缩放与自适应尺寸管理器 (ScaleManager)
// =============================================================================
// 职责：
// 1. 以 1920×1080 作为基准设计参考坐标，但不作为固定限制；
// 2. 根据当前窗口/屏幕的实际可用逻辑尺寸，自动计算连续、平滑变化的 UI scale factor；
// 3. 采用符合客厅 3 米远距人体工学的连续幂律阻尼曲线：
//    f(x) = clamp(min, max, x^0.82) * livingRoomScale
// 4. 客厅远视模式默认 150% 显示缩放：1080p 下实际字号约为基准设计的 1.5 倍，
//    主标题约 66px、正文约 24px，满足 65~75 英寸电视 3 米左右观看距离；
// 5. 严格基于 Qt 逻辑像素计算，不重复乘以 devicePixelRatio。
// =============================================================================

QtObject {
    id: scaleManager

    // -------------------------------------------------------------------------
    // 基准参考坐标与动态视口输入尺寸 (Qt 逻辑像素)
    // -------------------------------------------------------------------------
    readonly property real refWidth: 1920.0
    readonly property real refHeight: 1080.0

    property real windowWidth: 1920.0
    property real windowHeight: 1080.0

    // -------------------------------------------------------------------------
    // 客厅远视模式：整体显示缩放倍率
    // 1.0 = 原 1920×1080 桌面级密度；1.5 = 客厅沙发观看密度
    // -------------------------------------------------------------------------
    property real livingRoomScale: 1.5

    // -------------------------------------------------------------------------
    // 连续 UI 缩放系数 (Continuous Scale Factor)
    // -------------------------------------------------------------------------
    readonly property real rawScaleW: windowWidth / refWidth
    readonly property real rawScaleH: windowHeight / refHeight
    readonly property real rawScale: Math.min(rawScaleW, rawScaleH)

    // 人体工学连续平滑缩放曲线 (单调递增，无断点突变) + 客厅远视倍率
    readonly property real uiScale: Math.max(0.60, Math.min(2.40,
        Math.pow(Math.max(0.2, rawScale), 0.82) * livingRoomScale))

    // -------------------------------------------------------------------------
    // 屏幕形态与视口可用性判定 (仅控制布局层级折叠，不影响连续缩放)
    // -------------------------------------------------------------------------
    readonly property bool showRightShowcase: (windowWidth >= 1380 && windowHeight >= 740)
    readonly property bool isUltrawide: (windowWidth / Math.max(1, windowHeight)) > 1.95

    // -------------------------------------------------------------------------
    // 电视安全边距与内容最大宽度约束
    // -------------------------------------------------------------------------
    readonly property real safeMarginH: Math.round(Math.max(28, Math.min(100, 56 * (windowWidth / refWidth))))
    readonly property real safeMarginV: Math.round(Math.max(20, Math.min(72, 40 * (windowHeight / refHeight))))

    // 核心内容区最大宽度约束 (在 21:9 超宽屏上居中，防止两翼信息分散)
    readonly property real contentMaxWidth: Math.min(
        windowWidth - safeMarginH * 2,
        Math.round(1760 * Math.max(1.0, Math.pow(windowWidth / refWidth, 0.65)))
    )

    // -------------------------------------------------------------------------
    // 便捷尺度与字体等比换算函数 (供各子组件调用)
    // -------------------------------------------------------------------------
    function w(val) { return Math.round(val * uiScale); }
    function h(val) { return Math.round(val * uiScale); }
    function font(val) { return Math.round(val * uiScale); }
}

