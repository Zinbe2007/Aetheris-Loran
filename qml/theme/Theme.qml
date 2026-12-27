import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 全局视觉主题与设计令牌 (Theme)
// =============================================================================
// 职责：集中管理颜色、排版体系、圆角、间距和组件尺寸规范，供全工程组件复用。
// =============================================================================

QtObject {
    id: theme

    // 嵌入缩放管理器
    property ScaleManager scale: ScaleManager {}

    // 方便直接访问常用缩放属性
    readonly property real uiScale: scale.uiScale
    readonly property real safeMarginH: scale.safeMarginH
    readonly property real safeMarginV: scale.safeMarginV
    readonly property real contentMaxWidth: scale.contentMaxWidth
    readonly property bool showRightShowcase: scale.showRightShowcase

    // -------------------------------------------------------------------------
    // 1. 颜色与调色板 (Color Palette)
    // -------------------------------------------------------------------------
    readonly property color bgDark: "#08090c"

    // -------------------------------------------------------------------------
    // 1.1 Shell 米白视觉体系 (Rice-paper Palette)
    // -------------------------------------------------------------------------
    property string mode: "light" // "light" (暖米白) | "dark" (低饱和炭墨)
    readonly property bool isDarkMode: mode === "dark"

    // 主页、设置、影音、音乐、文件与所有系统浮层统一使用这套低饱和令牌。
    readonly property color paper: isDarkMode ? "#171614" : "#F3EFE6"          // 主背景
    readonly property color paperElevated: isDarkMode ? "#201E1B" : "#FAF7F0"  // 抬升面板
    readonly property color paperCard: isDarkMode ? "#262420" : "#FCFAF5"      // 卡片表面
    readonly property color paperHover: isDarkMode ? "#2E2B26" : "#F1EBE0"     // 卡片悬停
    readonly property color paperSunken: isDarkMode ? "#11100E" : "#E9E2D5"    // 下沉区域 / 轨道
    readonly property color ink: isDarkMode ? "#ECE7DD" : "#2E2A24"            // 主文字
    readonly property color inkSecondary: isDarkMode ? "#B9B0A2" : "#625B51"   // 次级文字
    readonly property color inkMuted: isDarkMode ? "#8D8477" : "#8E8577"       // 弱化文字
    readonly property color inkFaint: isDarkMode ? "#665F55" : "#B5AB9C"       // 极弱文字
    readonly property color hairline: isDarkMode ? "#35312C" : "#DCD3C4"       // 柔和分隔线
    readonly property color hairlineStrong: isDarkMode ? "#4A443C" : "#C7BCAC"
    readonly property color accentWarm: "#A9714F"     // 低饱和陶土色
    readonly property color accentWarmSoft: "#D2B49A"
    readonly property color accentSage: "#77856F"     // 低饱和鼠尾草
    readonly property color accentGold: "#9C7C3F"
    readonly property color focusInk: isDarkMode ? "#ECE7DD" : "#3A332B"       // 焦点主描边
    readonly property color focusInkText: isDarkMode ? "#1A1916" : "#F8F4EB"     // focusInk 填充按钮上的高对比文字
    readonly property color focusInkTextMuted: isDarkMode ? "#4A443C" : "#D6CBBB"
    readonly property color focusWarm: "#B47B55"      // 焦点暖色内圈
    readonly property color focusSurface: isDarkMode ? "#2F2B25" : "#FFFDF8"   // 焦点卡片表面
    readonly property color iconInk: isDarkMode ? "#CFC6B8" : "#554C41"        // 线性图标颜色
    readonly property color successSoft: "#6F8A68"
    readonly property color dangerSoft: "#A6564D"
    readonly property color warningSoft: "#A47B3F"
    readonly property color scrim: "#2A241E"          // 模态遮罩基色
    readonly property color heroInk: "#201C18"        // 影像承载深色底
    readonly property color onMedia: "#F8F4EB"        // 影像上的主文字
    readonly property color onMediaMuted: "#D6CBBB"   // 影像上的次级文字
    readonly property color mediaGlass: "#B31E1A16"   // 影像上的玻璃胶囊
    readonly property real shellFocusBorderWidth: Math.max(1.5, Math.round(2 * uiScale))
    readonly property real shellFocusScale: 1.035

    readonly property color textPrimary: ink
    readonly property color textSecondary: inkSecondary
    readonly property color textMuted: inkMuted
    readonly property color textFooter: inkFaint
    readonly property color accentBlue: "#60a5fa"
    readonly property color accentSoftBlue: "#93c5fd"

    // -------------------------------------------------------------------------
    // 1.1.1 前景语义与对比度策略 (Foreground Semantics)
    // -------------------------------------------------------------------------
    // 页面不得各自判断“深色背景用白字”。背景拥有者只声明明暗语义，
    // 文字统一从以下两组令牌取值；动态/半透明背景必须叠加局部遮罩后再取色。
    readonly property color textOnLight: ink
    readonly property color textOnLightSecondary: inkSecondary
    readonly property color textOnLightMuted: inkMuted
    readonly property color textOnDark: onMedia
    readonly property color textOnDarkSecondary: onMediaMuted
    readonly property color textOnDarkMuted: Qt.rgba(0.97, 0.95, 0.91, 0.74)

    // WCAG 相对亮度；仅用于判断不透明背景，不改变品牌色本身。
    function _linearChannel(c) {
        return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
    }

    function relativeLuminance(color) {
        if (!color)
            return 0.0
        return 0.2126 * _linearChannel(color.r)
                + 0.7152 * _linearChannel(color.g)
                + 0.0722 * _linearChannel(color.b)
    }

    function isDarkSurface(color) {
        return relativeLuminance(color) < 0.4
    }

    // level: "primary" | "secondary" | "muted"
    function foregroundFor(background, level) {
        var dark = isDarkSurface(background)
        if (level === "secondary")
            return dark ? textOnDarkSecondary : textOnLightSecondary
        if (level === "muted")
            return dark ? textOnDarkMuted : textOnLightMuted
        return dark ? textOnDark : textOnLight
    }

    // 半透明/渐变背景亮度不可靠时，调用方必须先铺遮罩；此函数只用于文档化断言。
    function hasReliableSurface(color) {
        return color && color.a >= 0.85
    }

    // 卡片与交互状态色
    readonly property color cardBgNormal: "#141720"
    readonly property color cardBgSelected: "#1e232e"
    readonly property color cardBgFocused: "#252b38"
    readonly property color focusBorderWhite: "#ffffff"
    readonly property color focusBorderInactive: "#64748b"
    readonly property color borderSubtle: "#272f3d"
    readonly property color heroButtonBgNormal: "#1e2430"
    readonly property color heroButtonBgFocused: "#ffffff"
    readonly property color heroButtonTextNormal: "#f1f5f9"
    readonly property color heroButtonTextFocused: "#0f172a"

    // -------------------------------------------------------------------------
    // 1.2 应用库视觉设计体系 (App Library Palette - 契合观澜暖米白体系)
    // -------------------------------------------------------------------------
    readonly property color drawerBg: paper                   // 主背景：暖米白
    readonly property color drawerBgDeep: paperSunken         // 下沉托底
    readonly property color drawerSurface: paperElevated      // 抬升陈列托底
    readonly property color drawerSurfaceHover: paperHover    // 悬停表面
    readonly property color drawerCard: paperCard             // 应用卡片底色
    readonly property color drawerCardFocus: focusSurface     // 聚焦卡片表面
    readonly property color drawerLine: hairline              // 细边线
    readonly property color drawerLineStrong: hairlineStrong  // 强边线 / 选中边线
    readonly property color drawerText: ink                   // 主文本：暖墨色
    readonly property color drawerTextMuted: inkSecondary     // 次级文本
    readonly property color drawerTextFaint: inkMuted         // 弱化指示文字
    readonly property color drawerAccent: accentWarm          // 强调色：低饱和陶土暖橙
    readonly property color drawerAccentSoft: accentWarmSoft  // 次强调色
    readonly property color drawerFocus: focusWarm            // 焦点强调色
    readonly property color drawerFocusText: ink              // 焦点文字色
    readonly property color drawerGlow: "#26A9714F"           // 焦点暖色柔光

    // -------------------------------------------------------------------------
    // 2. 统一排版系统 (Typography - 全部基于 uiScale 连续计算)
    // -------------------------------------------------------------------------
    // 全系统唯一字体：MiSans（由 C++ 在启动时注册全部字重）。
    // 覆盖简体中文、拉丁、数字与常用符号；不再保留第二套正文字体，
    // 避免页面各自回退到不同系统字体。
    readonly property string fontFamily: "MiSans"
    readonly property string fontFamilyDisplay: "MiSans"
    readonly property string iconFontFamily: "Material Icons Round"

    readonly property int fontHeroTitle: Math.round(44 * uiScale)
    readonly property int fontHeading: Math.round(28 * uiScale)
    readonly property int fontBody: Math.round(18 * uiScale)
    readonly property int fontMeta: Math.round(16 * uiScale)
    readonly property int fontActionLabel: Math.round(18 * uiScale)
    readonly property int fontAppTitle: Math.round(17 * uiScale)
    readonly property int fontCaption: Math.round(14 * uiScale)
    readonly property int fontFooter: Math.round(13 * uiScale)

    // -------------------------------------------------------------------------
    // 3. 统一间距系统 (Spacing Tokens)
    // -------------------------------------------------------------------------
    readonly property real spacingXs: Math.round(4 * uiScale)
    readonly property real spacingSm: Math.round(10 * uiScale)
    readonly property real spacingMd: Math.round(16 * uiScale)
    readonly property real spacingLg: Math.round(22 * uiScale)
    readonly property real spacingXl: Math.round(30 * uiScale)
    readonly property real spacingXxl: Math.round(44 * uiScale)

    // -------------------------------------------------------------------------
    // 3.1 布局节奏令牌 (Layout Rhythm Tokens)
    // -------------------------------------------------------------------------
    // 以 1920×1080 为设计基准：layoutScale 将系统 uiScale 归一化到该基准
    // （1920×1080 下为 1.0）。页面边距仍使用 safeMarginH / safeMarginV；
    // 区域间距、标题层级间距、卡片内距和卡片高度统一从这里取值，
    // 避免各 QML 文件散落独立数字。
    readonly property real layoutScale: uiScale / 1.5
    readonly property real layoutSectionGap: Math.round(28 * layoutScale)
    readonly property real layoutSectionGapTight: Math.round(20 * layoutScale)
    readonly property real layoutBlockGap: Math.round(24 * layoutScale)
    readonly property real layoutTitleGap: Math.round(4 * layoutScale)
    readonly property real layoutHeaderGap: Math.round(12 * layoutScale)
    readonly property real layoutCardGap: Math.round(16 * layoutScale)
    readonly property real layoutCardGapTight: Math.round(10 * layoutScale)
    readonly property real layoutCardPadding: Math.round(16 * layoutScale)
    readonly property real layoutCardPaddingTight: Math.round(10 * layoutScale)
    readonly property real layoutIconGap: Math.round(10 * layoutScale)
    readonly property real layoutControlHeight: Math.round(48 * layoutScale)
    readonly property real layoutMinHitSize: Math.round(48 * layoutScale)
    readonly property real layoutHeaderHeight: Math.round(56 * layoutScale)
    readonly property real layoutFooterHeight: Math.round(44 * layoutScale)
    readonly property real layoutFooterGap: Math.round(16 * layoutScale)
    readonly property real layoutSearchHeight: Math.round(80 * layoutScale)
    readonly property real layoutTileHeight: Math.round(76 * layoutScale)
    readonly property real layoutCardHeight: Math.round(132 * layoutScale)
    readonly property real layoutCardHeightLarge: Math.round(160 * layoutScale)
    readonly property real layoutEmptyHeight: Math.round(104 * layoutScale)
    readonly property real layoutEmptyHeightTight: Math.round(64 * layoutScale)

    // -------------------------------------------------------------------------
    // 4. 统一圆角系统 (Corner Radii Tokens)
    // -------------------------------------------------------------------------
    readonly property real radiusXs: Math.round(4 * uiScale)
    readonly property real radiusSm: Math.round(8 * uiScale)
    readonly property real radiusMd: Math.round(14 * uiScale)
    readonly property real radiusLg: Math.round(20 * uiScale)
    readonly property real radiusPill: Math.round(24 * uiScale)

    // -------------------------------------------------------------------------
    // 5. 栏目与组件尺寸
    // -------------------------------------------------------------------------
    readonly property real topBarHeight: Math.round(86 * uiScale)
    readonly property real bottomBarHeight: Math.round(52 * uiScale)
    readonly property real heroRightCardWidth: Math.round(400 * uiScale)
    readonly property real heroRightCardHeight: Math.round(225 * uiScale)

    // Dock 常用应用启动船坞组件尺寸
    readonly property real cardTileWidth: Math.round(136 * uiScale)
    readonly property real cardTileHeight: Math.round(160 * uiScale)
    readonly property real cardIconBoxSize: Math.round(92 * uiScale)
    readonly property real cardIconBoxRadius: Math.round(24 * uiScale)
    readonly property real cardIconSize: Math.round(44 * uiScale)
    readonly property real dockItemSpacing: Math.round(24 * uiScale)
    readonly property real dockContainerHeight: Math.round(180 * uiScale)

    // Home 米白船坞尺寸（与应用库的深色磁贴尺寸解耦）
    readonly property real shellTileWidth: Math.round(116 * uiScale)
    readonly property real shellTileHeight: Math.round(140 * uiScale)
    readonly property real shellIconBoxSize: Math.round(74 * uiScale)
    readonly property real shellIconBoxRadius: Math.round(22 * uiScale)
    readonly property real shellIconSize: Math.round(36 * uiScale)
    readonly property real shellDockSpacing: Math.round(18 * uiScale)
    readonly property real shellDockHeight: Math.round(152 * uiScale)

    // -------------------------------------------------------------------------
    // 6. 交互焦点与动画常数
    // -------------------------------------------------------------------------
    readonly property real focusScale: 1.08
    readonly property real focusBorderWidth: Math.max(2, Math.round(2.5 * uiScale))
    readonly property real glowBlurRadius: Math.round(18 * uiScale)
    readonly property int animDurationFast: 140
    readonly property int animDurationNormal: 220

    // -------------------------------------------------------------------------
    // 7. MusicPage 基准设计规范令牌 (全系统统一页面骨架)
    // -------------------------------------------------------------------------
    readonly property real pageSidebarWidth: scale.w(248)
    readonly property real pageHeaderHeight: scale.h(92)
    readonly property real pageContentPadH: scale.w(36)
    readonly property real pageSidebarPad: scale.w(22)
    readonly property real pageRowHeight: scale.h(64)
    readonly property real pageNavItemHeight: scale.h(46)
    readonly property real pageControlHeight: scale.h(40)
    readonly property real pageCardRadius: scale.w(14)
    readonly property real pageRowRadius: scale.w(12)
    readonly property real pageNavRadius: scale.w(10)
    readonly property real pageModalRadius: scale.w(18)
    readonly property real pagePillRadius: scale.w(20)
    readonly property int pageBrandTitleSize: scale.font(20)
    readonly property int pageHeaderTitleSize: scale.font(30)
    readonly property int pageHeaderSubtitleSize: scale.font(14)
    readonly property int pageNavTitleSize: scale.font(16)
    readonly property int pageRowTitleSize: scale.font(16)
    readonly property int pageRowSubtitleSize: scale.font(13)
    readonly property int pageMetaSize: scale.font(12)
    readonly property int pageModalTitleSize: scale.font(22)
    readonly property string fontMono: "Noto Sans Mono CJK SC, Sarasa Mono SC, Source Han Mono SC, WenQuanYi Zen Hei Mono, DejaVu Sans Mono, monospace"
}

