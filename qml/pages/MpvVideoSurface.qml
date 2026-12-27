import QtQuick
import Aetheris.Media 1.0

// =============================================================================
// Aetheris 观澜 · Loran - 内嵌视频渲染表面包装
// 单独成文件的原因：纯 QML 预览/测试环境不会注册 Aetheris.Media 模块，
// VideoPlayerPage 通过 Loader 动态加载本文件，避免测试环境启动失败。
// =============================================================================
MpvVideoItem {
    anchors.fill: parent
}
