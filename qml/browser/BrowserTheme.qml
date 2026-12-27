import QtQuick
import "../theme"

// =============================================================================
// Aetheris Browser - 系统设计令牌投影 (BrowserTheme)
// =============================================================================
// 浏览器不是独立设计语言。本文件只把 Aetheris 全局 Theme 映射为浏览器组件
// 使用的语义别名：
//   * 颜色、字体、圆角、间距、焦点宽度全部来自 base（Theme）；
//   * ui 仅作为 1920×1080 布局稿的密度系数，不参与视觉身份定义；
//   * 网页内容区域仍由站点自身决定配色，浏览器外壳不使用第二套深色主题。
// =============================================================================

QtObject {
    id: palette

    property Theme base: null

    // 布局密度：Shell 的 uiScale 内含 1.5 倍客厅远视系数；浏览器的几何稿按
    // 1920×1080 设计，因此此处归一化。颜色/字体/圆角仍直接取系统 Token。
    readonly property real ui: base ? Math.max(0.60, base.uiScale / 1.5) : 1.0
    readonly property real safeH: base ? base.safeMarginH : Math.round(56 * ui)
    readonly property real safeV: Math.round(44 * ui)

    // ---- 布局密度 -----------------------------------------------------------
    // 横向跟随系统 uiScale；纵向额外受视口高度约束，避免 720p 下固定间距
    // 按 uiScale 放大后把底部区域挤出屏幕。vScale 在 1920×1080 为 1.0，
    // 在 1280×720 约 0.67，在 4K 约 1.6（不追求按屏幕像素等比例放大）。
    readonly property real vScale: {
        if (!base || !base.scale)
            return ui
        const h = Math.max(1, base.scale.windowHeight)
        return Math.min(ui, h / 1080.0)
    }
    readonly property real vFactor: ui > 0.001 ? Math.min(1.0, vScale / ui) : 1.0

    function vs(value) { return Math.round(value * vFactor) }

    readonly property real contentWidth: base
                                          ? base.contentMaxWidth
                                          : Math.round(1760 * ui)
    readonly property real sectionGap: base ? vs(base.layoutSectionGap)
                                            : Math.round(28 * vScale)
    readonly property real sectionGapTight: base ? vs(base.layoutSectionGapTight)
                                                 : Math.round(20 * vScale)
    readonly property real blockGap: base ? vs(base.layoutBlockGap)
                                          : Math.round(24 * vScale)
    readonly property real titleGap: base ? vs(base.layoutTitleGap)
                                          : Math.round(4 * vScale)
    readonly property real headerGap: base ? vs(base.layoutHeaderGap)
                                           : Math.round(12 * vScale)
    readonly property real cardGap: base ? vs(base.layoutCardGap)
                                         : Math.round(16 * vScale)
    readonly property real cardGapTight: base ? vs(base.layoutCardGapTight)
                                              : Math.round(10 * vScale)
    readonly property real cardPadding: base ? vs(base.layoutCardPadding)
                                             : Math.round(16 * vScale)
    readonly property real cardPaddingTight: base ? vs(base.layoutCardPaddingTight)
                                                  : Math.round(10 * vScale)
    readonly property real iconGap: base ? vs(base.layoutIconGap)
                                         : Math.round(10 * vScale)
    readonly property real controlHeight: base ? vs(base.layoutControlHeight)
                                               : Math.round(48 * vScale)
    readonly property real minHitSize: base ? vs(base.layoutMinHitSize)
                                            : Math.round(48 * vScale)
    readonly property real headerHeight: base ? vs(base.layoutHeaderHeight)
                                              : Math.round(56 * vScale)
    readonly property real footerHeight: base ? vs(base.layoutFooterHeight)
                                              : Math.round(44 * vScale)
    readonly property real footerGap: base ? vs(base.layoutFooterGap)
                                           : Math.round(16 * vScale)
    readonly property real searchHeight: base ? vs(base.layoutSearchHeight)
                                              : Math.round(80 * vScale)
    readonly property real tileHeight: base ? vs(base.layoutTileHeight)
                                            : Math.round(76 * vScale)
    readonly property real cardHeight: base ? vs(base.layoutCardHeight)
                                            : Math.round(132 * vScale)
    readonly property real cardHeightLarge: base ? vs(base.layoutCardHeightLarge)
                                                 : Math.round(160 * vScale)
    readonly property real emptyHeight: base ? vs(base.layoutEmptyHeight)
                                             : Math.round(104 * vScale)
    readonly property real emptyHeightTight: base ? vs(base.layoutEmptyHeightTight)
                                                  : Math.round(64 * vScale)

    // ---- 表面：完全使用 Aetheris 暖米白体系 ---------------------------------
    readonly property color bg: base ? base.paper : "#F3EFE6"
    readonly property color bgDeep: base ? base.paperSunken : "#E9E2D5"
    readonly property color surface: base ? base.paperCard : "#FCFAF5"
    readonly property color surfaceRaised: base ? base.paperElevated : "#FAF7F0"
    readonly property color surfaceHover: base ? base.paperHover : "#F1EBE0"
    readonly property color surfaceSunken: base ? base.paperSunken : "#E9E2D5"
    readonly property color focusSurface: base ? base.focusSurface : "#FFFDF8"
    readonly property color glass: base
                                   ? Qt.rgba(base.paperElevated.r, base.paperElevated.g,
                                             base.paperElevated.b, 0.96)
                                   : Qt.rgba(0.98, 0.97, 0.94, 0.96)
    readonly property color glassSoft: base
                                       ? Qt.rgba(base.paperCard.r, base.paperCard.g,
                                                 base.paperCard.b, 0.88)
                                       : Qt.rgba(0.99, 0.98, 0.96, 0.88)
    readonly property color scrim: base
                                   ? Qt.rgba(base.paper.r, base.paper.g, base.paper.b, 0.985)
                                   : Qt.rgba(0.95, 0.94, 0.90, 0.985)
    readonly property color scrimSoft: base
                                       ? Qt.rgba(base.paper.r, base.paper.g, base.paper.b, 0.80)
                                       : Qt.rgba(0.95, 0.94, 0.90, 0.80)

    // ---- 文本 ---------------------------------------------------------------
    readonly property color ink: base ? base.ink : "#2E2A24"
    readonly property color inkSecondary: base ? base.inkSecondary : "#625B51"
    readonly property color inkMuted: base ? base.inkMuted : "#8E8577"
    readonly property color inkFaint: base ? base.inkFaint : "#B5AB9C"
    readonly property color accentInk: base ? base.onMedia : "#F8F4EB"

    // ---- 线、强调、状态 -----------------------------------------------------
    readonly property color line: base ? base.hairline : "#DCD3C4"
    readonly property color lineStrong: base ? base.hairlineStrong : "#C7BCAC"
    readonly property color accent: base ? base.accentWarm : "#A9714F"
    readonly property color accentSoft: base ? base.accentWarmSoft : "#D2B49A"
    readonly property color accentDeep: base ? base.accentWarm : "#8F5A38"
    readonly property color accentSage: base ? base.accentSage : "#77856F"
    readonly property color accentGold: base ? base.accentGold : "#9C7C3F"
    readonly property color accentGlow: base ? base.drawerGlow : Qt.rgba(0.66, 0.44, 0.31, 0.16)
    readonly property color focusBorder: base ? base.focusInk : "#3A332B"
    readonly property color success: base ? base.successSoft : "#6F8A68"
    readonly property color danger: base ? base.dangerSoft : "#A6564D"
    readonly property color warning: base ? base.warningSoft : "#A47B3F"

    // ---- 圆角 / 间距：系统 Token --------------------------------------------
    readonly property real radiusXs: base ? base.radiusXs : Math.round(4 * ui)
    readonly property real radiusSm: base ? base.radiusSm : Math.round(8 * ui)
    readonly property real radiusMd: base ? base.radiusMd : Math.round(14 * ui)
    readonly property real radiusLg: base ? base.radiusLg : Math.round(20 * ui)
    readonly property real radiusPill: base ? base.radiusPill : Math.round(24 * ui)

    readonly property real gapXs: base ? base.spacingXs : Math.round(4 * ui)
    readonly property real gapSm: base ? base.spacingSm : Math.round(10 * ui)
    readonly property real gapMd: base ? base.spacingMd : Math.round(16 * ui)
    readonly property real gapLg: base ? base.spacingLg : Math.round(22 * ui)
    readonly property real gapXl: base ? base.spacingXl : Math.round(30 * ui)

    // ---- 排版：系统 Token ---------------------------------------------------
    readonly property int fontHero: base ? base.fontHeroTitle : Math.round(44 * ui)
    readonly property int fontTitle: base ? base.fontHeading : Math.round(28 * ui)
    readonly property int fontHeading: base ? base.fontHeading : Math.round(28 * ui)
    readonly property int fontBrand: base ? base.fontActionLabel : Math.round(18 * ui)
    readonly property int fontSection: base ? base.fontActionLabel : Math.round(18 * ui)
    readonly property int fontClock: base ? base.fontActionLabel : Math.round(18 * ui)
    readonly property int fontBody: base ? base.fontBody : Math.round(18 * ui)
    readonly property int fontMeta: base ? base.fontMeta : Math.round(16 * ui)
    readonly property int fontSmall: base ? base.fontCaption : Math.round(14 * ui)
    readonly property int fontMicro: base ? base.fontFooter : Math.round(13 * ui)

    readonly property string fontFamily: base ? base.fontFamily : "MiSans"
    readonly property string fontDisplay: base ? base.fontFamilyDisplay : "MiSans"
    readonly property string iconFont: base ? base.iconFontFamily : "Material Icons Round"

    readonly property int animFast: base ? base.animDurationFast : 140
    readonly property int animNormal: base ? base.animDurationNormal : 220

    // ---- 焦点：系统唯一视觉语言 ---------------------------------------------
    readonly property real focusWidth: base ? base.shellFocusBorderWidth : Math.round(2 * ui)
    readonly property real focusScale: base ? base.shellFocusScale : 1.035
    readonly property real chromeHeight: base ? base.scale.h(72) : Math.round(72 * ui)
    readonly property real tabCardWidth: Math.round(420 * ui)
    readonly property real tabCardHeight: Math.round(236 * ui)
}