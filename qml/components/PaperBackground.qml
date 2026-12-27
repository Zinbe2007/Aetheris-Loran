pragma ComponentBehavior: Bound
import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 全局统一米白纸感背景组件 (PaperBackground)
// =============================================================================
// 复用主桌面（HomeView）的暖米白/暖炭墨垂直渐变与淡雅暖色环境光晕，
// 辅以极轻微垂直纹理质感；当传入内置预设 wallpaper 对象时同步渲染对应低饱和浅色样式。
// =============================================================================

Item {
    id: bg
    anchors.fill: parent

    required property Theme theme
    property var wallpaper: null
    readonly property bool isDark: theme ? theme.isDarkMode : false
    readonly property bool usePreset: !isDark && wallpaper && wallpaper.kind === "preset"
    readonly property bool showStripes: (wallpaper && wallpaper.stripes !== undefined)
                                        ? (wallpaper.stripes === true)
                                        : true

    // 纸感底：浅色暖米白（或低饱和预设）/ 深色暖炭，跟随全局主题切换
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: bg.isDark ? "#1A1916" : (bg.usePreset && bg.wallpaper.topColor ? bg.wallpaper.topColor : "#F7F3EB") }
            GradientStop { position: 0.55; color: bg.isDark ? "#161513" : (bg.usePreset && bg.wallpaper.midColor ? bg.wallpaper.midColor : "#F1ECE2") }
            GradientStop { position: 1.0; color: bg.isDark ? "#12110F" : (bg.usePreset && bg.wallpaper.bottomColor ? bg.wallpaper.bottomColor : "#EAE3D7") }
        }
    }

    // 极淡暖色水平光晕（与 HomeView 完全一致）
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: bg.isDark ? "#0FB47B55" : (bg.usePreset && bg.wallpaper.glowStart ? bg.wallpaper.glowStart : "#14B47B55") }
            GradientStop { position: 0.38; color: "#00B47B55" }
            GradientStop { position: 1.0; color: bg.isDark ? "#0A77856F" : (bg.usePreset && bg.wallpaper.glowEnd ? bg.wallpaper.glowEnd : "#0F77856F") }
        }
    }

    // 极轻微垂直纸纤维肌理（24 条静态色条，直接将透明度烘焙进色值，零 group opacity 与零 Shader 依赖）
    Repeater {
        model: bg.showStripes ? 24 : 0
        delegate: Rectangle {
            required property int index
            readonly property real stripeStep: bg.width / 24
            x: index * stripeStep
            y: 0
            width: Math.max(1, stripeStep * 0.5)
            height: bg.height
            color: {
                const baseAlpha = bg.isDark ? 0.025 : 0.028
                const weight = (index % 2 === 0) ? 0.65 : 0.25
                return bg.isDark ? Qt.rgba(1, 1, 1, baseAlpha * weight)
                                 : Qt.rgba(0.227, 0.196, 0.173, baseAlpha * weight)
            }
        }
    }
}
