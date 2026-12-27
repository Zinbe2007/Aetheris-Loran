import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 应用数据模型 (AppModel)
// =============================================================================
// 职责：统一维护常用应用槽位定义及其关联的富媒体上下文信息。
// 顺序规范：影视 - 音乐 - 网络浏览 - 文件 - 应用库
// 注意：系统设置属于系统级能力，不进入 Home 内容船坞或应用库，
//       统一由 Main.qml 的全局系统菜单 (PowerDialog) 承载。
// =============================================================================

QtObject {
    id: appModel

    readonly property var entries: [
        {
            appId: "media",
            title: "影视",
            icon: Qt.resolvedUrl("../../assets/icons/shell/media.svg"),
            desktopFile: "io.github.celluloid_player.Celluloid.desktop",
            execCmd: "celluloid",
            isRealApp: true,
            isSystemApp: true,
            heroTitle: "影视中心"
        },
        {
            appId: "music",
            title: "音乐",
            icon: Qt.resolvedUrl("../../assets/icons/shell/music.svg"),
            desktopFile: "",
            execCmd: "aetheris-music",
            isRealApp: true,
            isSystemApp: true,
            heroTitle: "本地音乐"
        },
        {
            appId: "browser",
            title: "网络浏览",
            icon: Qt.resolvedUrl("../../assets/icons/shell/browser.svg"),
            desktopFile: "",
            execCmd: "aetheris-browser",
            isRealApp: false,
            heroTitle: "网络浏览"
        },
        {
            appId: "files",
            title: "文件",
            icon: Qt.resolvedUrl("../../assets/icons/shell/folder.svg"),
            desktopFile: "nemo.desktop",
            execCmd: "nemo",
            isRealApp: true,
            isSystemApp: true,
            heroTitle: "文件与存储"
        },
        {
            appId: "apps",
            title: "应用库",
            icon: Qt.resolvedUrl("../../assets/icons/shell/apps.svg"),
            desktopFile: "",
            execCmd: "drawer",
            isRealApp: false,
            isSystemApp: true,
            heroTitle: "应用库"
        }
    ]

    readonly property int count: entries.length

    function get(index) {
        if (index >= 0 && index < entries.length) {
            return entries[index]
        }
        return entries[0]
    }
}
