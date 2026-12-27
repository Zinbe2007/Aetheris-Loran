import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 可复用高精 Material Design 矢量图标 (LineGlyph)
// =============================================================================
// 基于 Material Icons Round 纯矢量字形引擎，彻底告别低分辨率与 Canvas 模糊。
// 使用方式：LineGlyph { kind: "folder"; stroke: "#FFFFFF"; strokeThickness: 1.6 }
// =============================================================================

Item {
    id: glyph
    property string kind: "dot"
    property color stroke: "#FFFFFF"
    property real strokeThickness: 1.6

    implicitWidth: 24
    implicitHeight: 24

    // 兼容旧版 Canvas 调用接口
    function requestPaint() {}

    // Material Icons Round 已在 main.cpp 启动阶段与 Main.qml 中全局注册一次，
    // 避免每个图标实例重复创建 FontLoader（尤其是列表 delegate 复用与多任务切卡场景）。
    readonly property var kindMap: ({
        "film": "movie",
        "tv": "tv",
        "clock": "schedule",
        "star": "star",
        "folder": "folder",
        "settings": "settings",
        "server": "dns",
        "usb": "usb",
        "refresh": "refresh",
        "chevron-left": "chevron_left",
        "chevron-right": "chevron_right",
        "chevron-down": "expand_more",
        "arrow-up": "arrow_upward",
        "play": "play_arrow",
        "fullscreen": "fullscreen",
        "display": "desktop_windows",
        "audio": "volume_up",
        "volume": "volume_up",
        "volume-off": "volume_off",
        "wifi": "wifi",
        "wifi-off": "wifi_off",
        "ethernet": "settings_ethernet",
        "router": "router",
        "network-check": "network_check",
        "public-off": "public_off",
        "signal": "signal_cellular_alt",
        "globe": "language",
        "gamepad": "sports_esports",
        "users": "group",
        "user": "person",
        "shield": "security",
        "timer": "timer",
        "calendar": "calendar_today",
        "power": "power_settings_new",
        "rocket": "speed",
        "trash": "delete",
        "broom": "cleaning_services",
        "resize": "aspect_ratio",
        "resize-vertical": "unfold_more",
        "overscan": "crop_free",
        "palette": "palette",
        "sliders": "tune",
        "bell": "notifications",
        "mic": "mic",
        "bolt": "flash_on",
        "apps": "apps",
        "terminal": "code",
        "health": "favorite",
        "file": "insert_drive_file",
        "layers": "layers",
        "sparkle": "stars",
        "plus": "add",
        "home": "home",
        "drive": "storage",
        "bluetooth": "bluetooth",
        "eject": "eject",
        "moon": "bedtime",
        "child": "child_care",
        "keyboard": "keyboard",
        "key": "vpn_key",
        "mouse": "mouse",
        "phone": "phone_android",
        "crown": "military_tech",
        "restore": "restore",
        "alert": "warning",
        "info": "info",
        "check": "check",
        "image": "image",
        "music": "music_note",
        "album": "album",
        "queue": "queue_music",
        "equalizer": "graphic_eq",
        "shuffle": "shuffle",
        "repeat": "repeat",
        "repeat-one": "repeat_one",
        "skip-next": "skip_next",
        "skip-previous": "skip_previous",
        "pause": "pause",
        "heart": "favorite",
        "heart-outline": "favorite_border",
        "login": "login",
        "logout": "logout",
        "cloud": "cloud",
        "offline": "cloud_off",
        "download": "get_app",
        "package": "archive",
        "dot": "fiber_manual_record",
        "search": "search",
        "restart": "replay",
        "cancel": "close",
        "close": "close",
        "volume_mute": "volume_mute",
        "volume_down": "volume_down",
        "fast-rewind": "fast_rewind",
        "fast-forward": "fast_forward",
        "replay-10": "replay_10",
        "forward-10": "forward_10",
        "subtitles": "subtitles",
        "audiotrack": "audiotrack",
        "speed": "speed",
        "tune": "tune",
        "zoom-in": "zoom_in",
        "zoom-out": "zoom_out",
        "fit-screen": "fit_screen",
        "actual-size": "crop_original",
        "rotate-right": "rotate_right",
        "rotate-left": "rotate_left",
        "slideshow": "slideshow",
        "memory": "memory",
        "picture-in-picture": "picture_in_picture_alt"
    })

    readonly property string ligature: {
        if (!glyph.kind || glyph.kind === "") return "fiber_manual_record"
        if (glyph.kindMap[glyph.kind] !== undefined) return glyph.kindMap[glyph.kind]
        return glyph.kind
    }

    Text {
        anchors.centerIn: parent
        font.family: "Material Icons Round"
        font.pixelSize: Math.max(1, Math.min(glyph.width, glyph.height))
        color: glyph.stroke
        text: glyph.ligature
        verticalAlignment: Text.AlignVCenter
        horizontalAlignment: Text.AlignHCenter
    }
}
