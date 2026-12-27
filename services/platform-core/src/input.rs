//! Pure Rust evdev input classification, edge deduplication, stick deadzone,
//! analog trigger hysteresis (LT/RT), semantic A/B decoupling (`swap_ab`),
//! zero-delay Guide -> `OpenMultitask`, and repeat-timing state machine.
//! Zero Qt/QML dependencies.

use crate::input_config::{normalize_key_token, InputControlConfig};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

/// Standardized semantic input actions shared with the Qt/QML forwarding layer.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum InputAction {
    Up,
    Down,
    Left,
    Right,
    Confirm,
    Back,
    Menu,
    Home,
    OpenMultitask,
    Power,
    VolumeUp,
    VolumeDown,
    Mute,
    PlayPause,
    ButtonX,
    ButtonY,
    L1,
    R1,
    Start,
    View,
}

impl InputAction {
    /// Canonical action string shared with the Qt/QML forwarding layer.
    pub fn as_str(self) -> &'static str {
        match self {
            InputAction::Up => "UP",
            InputAction::Down => "DOWN",
            InputAction::Left => "LEFT",
            InputAction::Right => "RIGHT",
            InputAction::Confirm => "A",
            InputAction::Back => "B",
            InputAction::Menu => "MENU",
            InputAction::Home => "HOME",
            InputAction::OpenMultitask => "OPEN_MULTITASK",
            InputAction::Power => "POWER",
            InputAction::VolumeUp => "VOL+",
            InputAction::VolumeDown => "VOL-",
            InputAction::Mute => "MUTE",
            InputAction::PlayPause => "PLAYPAUSE",
            InputAction::ButtonX => "X",
            InputAction::ButtonY => "Y",
            InputAction::L1 => "L1",
            InputAction::R1 => "R1",
            InputAction::Start => "START",
            InputAction::View => "VIEW",
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "snake_case")]
pub enum DeviceType {
    Gamepad,
    Remote,
    KeyboardMouse,
}

impl DeviceType {
    pub fn as_str(self) -> &'static str {
        match self {
            DeviceType::Gamepad => "gamepad",
            DeviceType::Remote => "remote",
            DeviceType::KeyboardMouse => "keyboard_mouse",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DeviceInfo {
    pub name: String,
    pub path: String,
    #[serde(rename = "type")]
    pub device_type: DeviceType,
    pub vid: u32,
    pub pid: u32,
    pub connected: bool,
    pub active: bool,
    pub handles_media_keys: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub battery_percent: Option<u8>,
}

// Linux evdev constants (linux/input-event-codes.h)
pub const EV_KEY: u16 = 0x01;
pub const EV_REL: u16 = 0x02;
pub const EV_ABS: u16 = 0x03;

pub const REL_X: u16 = 0x00;
pub const REL_Y: u16 = 0x01;
pub const REL_HWHEEL: u16 = 0x06;
pub const REL_WHEEL: u16 = 0x08;

pub const ABS_X: u16 = 0x00;
pub const ABS_Y: u16 = 0x01;
pub const ABS_Z: u16 = 0x02; // LT on Xbox-layout controllers
pub const ABS_RX: u16 = 0x03;
pub const ABS_RY: u16 = 0x04;
pub const ABS_RZ: u16 = 0x05; // RT on Xbox-layout controllers
pub const ABS_HAT0X: u16 = 0x10;
pub const ABS_HAT0Y: u16 = 0x11;
pub const ABS_MT_POSITION_X: u16 = 0x35;
pub const ABS_MT_POSITION_Y: u16 = 0x36;

pub const KEY_ESC: u16 = 1;
pub const KEY_A: u16 = 30;
pub const KEY_Z: u16 = 44;
pub const KEY_LEFTSHIFT: u16 = 42;
pub const KEY_ENTER: u16 = 28;
pub const KEY_KPENTER: u16 = 96;
pub const KEY_HOME: u16 = 102;
pub const KEY_UP: u16 = 103;
pub const KEY_PAGEUP: u16 = 104;
pub const KEY_LEFT: u16 = 105;
pub const KEY_RIGHT: u16 = 106;
pub const KEY_DOWN: u16 = 108;
pub const KEY_PAGEDOWN: u16 = 109;
pub const KEY_MUTE: u16 = 113;
pub const KEY_VOLUMEDOWN: u16 = 114;
pub const KEY_VOLUMEUP: u16 = 115;
pub const KEY_POWER: u16 = 116;
pub const KEY_PAUSE: u16 = 119;
pub const KEY_COMPOSE: u16 = 127; // ContextMenu
pub const KEY_MENU: u16 = 139;
pub const KEY_BACK: u16 = 158;
pub const KEY_PLAYPAUSE: u16 = 164;
pub const KEY_HOMEPAGE: u16 = 172;
pub const KEY_PLAYCD: u16 = 200;
pub const KEY_PAUSECD: u16 = 201;
pub const KEY_PLAY: u16 = 207;
pub const KEY_OK: u16 = 352;
pub const KEY_SELECT: u16 = 353;
pub const KEY_CHANNELUP: u16 = 402;
pub const KEY_CHANNELDOWN: u16 = 403;
pub const KEY_CYCLEWINDOWS: u16 = 154;
pub const KEY_APPSELECT: u16 = 580; // Dedicated remote multitask / app switcher key

pub const BTN_LEFT: u16 = 272;
pub const BTN_RIGHT: u16 = 273;
pub const BTN_MIDDLE: u16 = 274;
pub const BTN_1: u16 = 257;
pub const BTN_2: u16 = 258;
pub const BTN_3: u16 = 259;
pub const BTN_4: u16 = 260;
pub const BTN_5: u16 = 261;
pub const BTN_6: u16 = 262;
pub const BTN_TRIGGER: u16 = 288;
pub const BTN_JOYSTICK: u16 = 288;
pub const BTN_GAMEPAD: u16 = 304;
pub const BTN_SOUTH: u16 = 304;
pub const BTN_A: u16 = 304;
pub const BTN_EAST: u16 = 305;
pub const BTN_C: u16 = 306;
pub const BTN_NORTH: u16 = 307;
pub const BTN_WEST: u16 = 308;
pub const BTN_Z: u16 = 309;
pub const BTN_TL: u16 = 310;
pub const BTN_TR: u16 = 311;
pub const BTN_TL2: u16 = 312;
pub const BTN_TR2: u16 = 313;
pub const BTN_SELECT: u16 = 314;
pub const BTN_START: u16 = 315;
pub const BTN_MODE: u16 = 316;
pub const BTN_THUMBL: u16 = 317;
pub const BTN_THUMBR: u16 = 318;
pub const BTN_DPAD_UP: u16 = 544;
pub const BTN_DPAD_DOWN: u16 = 545;
pub const BTN_DPAD_LEFT: u16 = 546;
pub const BTN_DPAD_RIGHT: u16 = 547;
// Common extra / back-paddle buttons on Xbox Elite / 8BitDo / SteamDeck / Switch Pro controllers
pub const BTN_TRIGGER_HAPPY1: u16 = 704;
pub const BTN_TRIGGER_HAPPY2: u16 = 705;
pub const BTN_TRIGGER_HAPPY3: u16 = 706;
pub const BTN_TRIGGER_HAPPY4: u16 = 707;
pub const KEY_RECORD: u16 = 167;

pub const KEY_MAX: usize = 0x2ff;
pub const EV_MAX: usize = 0x1f;

pub const STICK_ENGAGE_THRESHOLD: i32 = 16_000;
pub const STICK_RELEASE_THRESHOLD: i32 = 6_000;

/// Analog trigger hysteresis thresholds (normalized [0.0, 1.0]).
pub const TRIGGER_ENGAGE_NORM: f64 = 0.75;
pub const TRIGGER_RELEASE_NORM: f64 = 0.45;
pub const TRIGGER_REPEAT_DELAY_MS: u64 = 350;
pub const TRIGGER_REPEAT_INTERVAL_MS: u64 = 120;

/// Remote Home button long-press threshold to trigger global Multitask.
pub const REMOTE_HOME_LONG_PRESS_MS: u64 = 500;

pub const LETTER_KEY_CODES: [u16; 26] = [
    30, 48, 46, 32, 18, 33, 34, 35, 23, 36, 37, 38, 50, 49, 24, 25, 16, 19, 31, 20, 22, 47, 17, 45,
    21, 44,
];

pub fn test_bit(bits: &[u64], bit: u16) -> bool {
    let idx = (bit as usize) / 64;
    let shift = (bit as usize) % 64;
    bits.get(idx).map(|w| (w & (1u64 << shift)) != 0).unwrap_or(false)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DeviceClassification {
    pub device_type: DeviceType,
    pub handles_media_keys: bool,
}

/// Pure classifier operating on evdev capability bitsets and device name.
/// Classifies Gamepad / Remote / KeyboardMouse accurately.
pub fn classify_capabilities(
    name: &str,
    ev_bits: &[u64],
    key_bits: &[u64],
) -> Option<DeviceClassification> {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return None;
    }
    let has_key = test_bit(ev_bits, EV_KEY);
    let has_abs = test_bit(ev_bits, EV_ABS);
    let has_rel = test_bit(ev_bits, EV_REL);
    if !has_key {
        return None;
    }

    let has_gamepad_btn = test_bit(key_bits, BTN_GAMEPAD)
        || test_bit(key_bits, BTN_JOYSTICK)
        || test_bit(key_bits, BTN_SOUTH)
        || test_bit(key_bits, BTN_TRIGGER);
    let has_thumb_stick = test_bit(key_bits, BTN_THUMBL) || test_bit(key_bits, BTN_THUMBR);

    let letter_keys = LETTER_KEY_CODES
        .iter()
        .filter(|&&code| test_bit(key_bits, code))
        .count();
    let looks_like_keyboard = letter_keys >= 20 || test_bit(key_bits, KEY_LEFTSHIFT);
    let looks_like_mouse =
        has_rel && test_bit(key_bits, BTN_LEFT) && !has_gamepad_btn && !test_bit(key_bits, KEY_OK);

    let handles_media_keys = test_bit(key_bits, KEY_MUTE)
        || test_bit(key_bits, KEY_VOLUMEUP)
        || test_bit(key_bits, KEY_VOLUMEDOWN)
        || test_bit(key_bits, KEY_PLAYPAUSE)
        || test_bit(key_bits, KEY_PLAY)
        || test_bit(key_bits, KEY_PAUSE);

    if has_gamepad_btn
        || (has_abs
            && (has_thumb_stick || test_bit(key_bits, BTN_A) || test_bit(key_bits, BTN_EAST))
            && !looks_like_keyboard)
    {
        return Some(DeviceClassification {
            device_type: DeviceType::Gamepad,
            handles_media_keys,
        });
    }

    if looks_like_keyboard || looks_like_mouse {
        // Keep returning None for direct evdev grabbing on keyboards/mice so wlroots/libinput
        // retains normal text entry & pointer handling; use `classify_device_category` when
        // distinguishing power/media-only nodes or full KeyboardMouse devices.
        return None;
    }

    let has_ok = test_bit(key_bits, KEY_OK) || test_bit(key_bits, KEY_SELECT);
    let has_enter = test_bit(key_bits, KEY_ENTER) || test_bit(key_bits, KEY_KPENTER);
    let has_dirs = test_bit(key_bits, KEY_UP)
        && test_bit(key_bits, KEY_DOWN)
        && test_bit(key_bits, KEY_LEFT)
        && test_bit(key_bits, KEY_RIGHT);
    let lower = trimmed.to_ascii_lowercase();
    let name_says_remote = lower.contains("remote")
        || lower.contains("air mouse")
        || lower.contains("rc ")
        || lower.contains("tv box");

    if (has_dirs && (has_ok || has_enter || name_says_remote)) || (name_says_remote && has_ok) {
        Some(DeviceClassification {
            device_type: DeviceType::Remote,
            handles_media_keys,
        })
    } else if test_bit(key_bits, KEY_POWER) {
        // Dedicated ACPI/hardware power button node: listen passively without grabbing.
        Some(DeviceClassification {
            device_type: DeviceType::KeyboardMouse,
            handles_media_keys: false,
        })
    } else {
        None
    }
}

/// Passive read-only classifier for global input-mode tracking (`keyboard_mouse`).
/// Devices matched here are opened `O_RDONLY` and NEVER grabbed (`EVIOCGRAB`),
/// so wlroots/libinput keeps full control of typing and pointer handling even
/// when Wayland focus sits inside a third-party browser or fullscreen app.
pub fn classify_passive_monitor(
    name: &str,
    ev_bits: &[u64],
    key_bits: &[u64],
) -> Option<DeviceClassification> {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return None;
    }
    let has_key = test_bit(ev_bits, EV_KEY);
    let has_rel = test_bit(ev_bits, EV_REL);
    let has_abs = test_bit(ev_bits, EV_ABS);

    let letter_keys = LETTER_KEY_CODES
        .iter()
        .filter(|&&code| test_bit(key_bits, code))
        .count();
    let looks_like_keyboard = has_key && (letter_keys >= 20 || test_bit(key_bits, KEY_LEFTSHIFT));
    let looks_like_mouse = (has_rel || has_abs)
        && has_key
        && (test_bit(key_bits, BTN_LEFT)
            || test_bit(key_bits, BTN_RIGHT)
            || test_bit(key_bits, BTN_MIDDLE));
    let looks_like_rel_pointer = has_rel && !has_key;

    if looks_like_keyboard || looks_like_mouse || looks_like_rel_pointer {
        let handles_media_keys = has_key
            && (test_bit(key_bits, KEY_MUTE)
                || test_bit(key_bits, KEY_VOLUMEUP)
                || test_bit(key_bits, KEY_VOLUMEDOWN)
                || test_bit(key_bits, KEY_PLAYPAUSE)
                || test_bit(key_bits, KEY_PLAY)
                || test_bit(key_bits, KEY_PAUSE));
        Some(DeviceClassification {
            device_type: DeviceType::KeyboardMouse,
            handles_media_keys,
        })
    } else {
        None
    }
}

/// Converts a physical evdev key code to a canonical customizable token string.
pub fn evdev_key_token(device_type: DeviceType, code: u16) -> Option<String> {
    let tok = match device_type {
        DeviceType::Gamepad => match code {
            BTN_SOUTH | BTN_1 => "A",
            BTN_EAST | BTN_2 => "B",
            BTN_NORTH | BTN_3 => "X",
            BTN_WEST | BTN_4 => "Y",
            BTN_TL | BTN_5 => "LB",
            BTN_TR | BTN_6 => "RB",
            BTN_TL2 => "LT",
            BTN_TR2 => "RT",
            BTN_SELECT => "VIEW",
            BTN_START => "START",
            BTN_MODE | KEY_HOMEPAGE => "GUIDE",
            BTN_THUMBL => "L3",
            BTN_THUMBR => "R3",
            BTN_DPAD_UP => "DPAD_UP",
            BTN_DPAD_DOWN => "DPAD_DOWN",
            BTN_DPAD_LEFT => "DPAD_LEFT",
            BTN_DPAD_RIGHT => "DPAD_RIGHT",
            BTN_TRIGGER_HAPPY1 => "PADDLE1",
            BTN_TRIGGER_HAPPY2 => "PADDLE2",
            BTN_TRIGGER_HAPPY3 => "PADDLE3",
            BTN_TRIGGER_HAPPY4 => "PADDLE4",
            BTN_C => "BTN_C",
            BTN_Z => "BTN_Z",
            KEY_RECORD => "SHARE",
            KEY_POWER => "POWER",
            _ => return Some(format!("KEY_{code}")),
        },
        DeviceType::Remote => match code {
            KEY_UP => "UP",
            KEY_DOWN => "DOWN",
            KEY_LEFT => "LEFT",
            KEY_RIGHT => "RIGHT",
            KEY_OK | KEY_ENTER | KEY_KPENTER | KEY_SELECT => "OK",
            KEY_BACK | KEY_ESC => "BACK",
            KEY_MENU => "MENU",
            KEY_HOMEPAGE | KEY_HOME => "HOME",
            KEY_APPSELECT | KEY_CYCLEWINDOWS => "APPSELECT",
            KEY_CHANNELDOWN => "CH-",
            KEY_CHANNELUP => "CH+",
            KEY_VOLUMEUP => "VOL+",
            KEY_VOLUMEDOWN => "VOL-",
            KEY_MUTE => "MUTE",
            KEY_PLAYPAUSE | KEY_PLAYCD | KEY_PAUSECD | KEY_PLAY | KEY_PAUSE => "PLAYPAUSE",
            KEY_POWER => "POWER",
            _ => return None,
        },
        DeviceType::KeyboardMouse => match code {
            KEY_POWER => "POWER",
            KEY_VOLUMEUP => "XF86VOL+",
            KEY_VOLUMEDOWN => "XF86VOL-",
            KEY_MUTE => "XF86MUTE",
            KEY_PLAYPAUSE | KEY_PLAYCD | KEY_PAUSECD | KEY_PLAY | KEY_PAUSE => "PLAYPAUSE",
            KEY_ESC => "ESC",
            KEY_ENTER | KEY_KPENTER => "ENTER",
            KEY_UP => "UP",
            KEY_DOWN => "DOWN",
            KEY_LEFT => "LEFT",
            KEY_RIGHT => "RIGHT",
            KEY_PAGEUP => "PGUP",
            KEY_PAGEDOWN => "PGDN",
            KEY_COMPOSE => "CONTEXT_MENU",
            _ => return None,
        },
    };
    Some(tok.to_string())
}

/// Maps a semantic action string from `InputControlConfig` to `InputAction`.
pub fn semantic_name_to_action(name: &str) -> Option<InputAction> {
    match name {
        "confirm" => Some(InputAction::Confirm),
        "back" => Some(InputAction::Back),
        "nav_up" => Some(InputAction::Up),
        "nav_down" => Some(InputAction::Down),
        "nav_left" => Some(InputAction::Left),
        "nav_right" => Some(InputAction::Right),
        "home" => Some(InputAction::Home),
        "open_multitask" | "open_multitask_backup" => Some(InputAction::OpenMultitask),
        "context_menu" => Some(InputAction::ButtonX),
        "search" => Some(InputAction::ButtonY),
        "prev_tab" => Some(InputAction::L1),
        "next_tab" => Some(InputAction::R1),
        "volume_up" => Some(InputAction::VolumeUp),
        "volume_down" => Some(InputAction::VolumeDown),
        "mute" => Some(InputAction::Mute),
        "power" => Some(InputAction::Power),
        _ => None,
    }
}

/// Legacy static mapping helper kept for unit tests and direct evdev lookups.
pub fn map_evdev_key(code: u16) -> Option<InputAction> {
    match code {
        KEY_UP | BTN_DPAD_UP => Some(InputAction::Up),
        KEY_DOWN | BTN_DPAD_DOWN => Some(InputAction::Down),
        KEY_LEFT | BTN_DPAD_LEFT => Some(InputAction::Left),
        KEY_RIGHT | BTN_DPAD_RIGHT => Some(InputAction::Right),
        KEY_OK | KEY_ENTER | KEY_KPENTER | KEY_SELECT | BTN_SOUTH => Some(InputAction::Confirm),
        KEY_BACK | KEY_ESC | BTN_EAST => Some(InputAction::Back),
        KEY_MENU => Some(InputAction::Menu),
        KEY_HOME | KEY_HOMEPAGE => Some(InputAction::Home),
        BTN_MODE | BTN_SELECT | KEY_APPSELECT | KEY_CYCLEWINDOWS => Some(InputAction::OpenMultitask),
        KEY_POWER => Some(InputAction::Power),
        KEY_VOLUMEUP => Some(InputAction::VolumeUp),
        KEY_VOLUMEDOWN => Some(InputAction::VolumeDown),
        KEY_MUTE => Some(InputAction::Mute),
        KEY_PLAYPAUSE | KEY_PLAYCD | KEY_PAUSECD | KEY_PLAY | KEY_PAUSE => {
            Some(InputAction::PlayPause)
        }
        BTN_NORTH => Some(InputAction::ButtonX),
        BTN_WEST => Some(InputAction::ButtonY),
        BTN_TL | KEY_CHANNELDOWN => Some(InputAction::L1),
        BTN_TR | KEY_CHANNELUP => Some(InputAction::R1),
        BTN_START => Some(InputAction::Start),
        BTN_THUMBR => Some(InputAction::Mute),
        _ => None,
    }
}

/// Maps a physical key code for a specific device type obeying `swap_ab` (when not passthrough).
pub fn map_device_key_with_config(
    device_type: DeviceType,
    code: u16,
    config: &InputControlConfig,
    passthrough_active: bool,
) -> Option<InputAction> {
    // Physical power key always triggers Power directly.
    if code == KEY_POWER {
        return Some(InputAction::Power);
    }

    match device_type {
        DeviceType::Gamepad => {
            // Core A/B semantic decoupling (skipped for native gamepad passthrough apps).
            if matches!(code, BTN_SOUTH | BTN_1) {
                return Some(if !passthrough_active && config.swap_ab {
                    InputAction::Back
                } else {
                    InputAction::Confirm
                });
            }
            if matches!(code, BTN_EAST | BTN_2) {
                return Some(if !passthrough_active && config.swap_ab {
                    InputAction::Confirm
                } else {
                    InputAction::Back
                });
            }
            if matches!(code, BTN_DPAD_UP) {
                return Some(InputAction::Up);
            }
            if matches!(code, BTN_DPAD_DOWN) {
                return Some(InputAction::Down);
            }
            if matches!(code, BTN_DPAD_LEFT) {
                return Some(InputAction::Left);
            }
            if matches!(code, BTN_DPAD_RIGHT) {
                return Some(InputAction::Right);
            }

            // Custom overrides and defaults via canonical token.
            if let Some(tok) = evdev_key_token(DeviceType::Gamepad, code) {
                let norm = normalize_key_token(&tok);
                if let Some(action_name) = config.find_action_for_key("gamepad", &norm) {
                    return semantic_name_to_action(&action_name);
                }
            }
            // Start is kept quiet/unbound in default restrained layout so it never opens power menu.
            None
        }
        DeviceType::Remote => match code {
            KEY_UP => Some(InputAction::Up),
            KEY_DOWN => Some(InputAction::Down),
            KEY_LEFT => Some(InputAction::Left),
            KEY_RIGHT => Some(InputAction::Right),
            KEY_OK | KEY_ENTER | KEY_KPENTER | KEY_SELECT => Some(InputAction::Confirm),
            KEY_BACK | KEY_ESC => Some(InputAction::Back),
            KEY_PLAYPAUSE | KEY_PLAYCD | KEY_PAUSECD | KEY_PLAY | KEY_PAUSE => {
                Some(InputAction::PlayPause)
            }
            _ => {
                let tok = evdev_key_token(DeviceType::Remote, code)?;
                let action_name = config.find_action_for_key("remote", &tok)?;
                semantic_name_to_action(&action_name)
            }
        },
        DeviceType::KeyboardMouse => match code {
            KEY_VOLUMEUP => Some(InputAction::VolumeUp),
            KEY_VOLUMEDOWN => Some(InputAction::VolumeDown),
            KEY_MUTE => Some(InputAction::Mute),
            KEY_PLAYPAUSE | KEY_PLAYCD | KEY_PAUSECD | KEY_PLAY | KEY_PAUSE => {
                Some(InputAction::PlayPause)
            }
            _ => None,
        },
    }
}

pub fn map_device_key(device_type: DeviceType, code: u16) -> Option<InputAction> {
    map_device_key_with_config(device_type, code, &InputControlConfig::default(), false)
}

pub fn key_state_name_with_config(
    device_type: DeviceType,
    code: u16,
    config: &InputControlConfig,
    passthrough_active: bool,
) -> Option<&'static str> {
    if device_type == DeviceType::Gamepad {
        if matches!(code, BTN_SOUTH | BTN_1) {
            return Some(if !passthrough_active && config.swap_ab {
                "B"
            } else {
                "A"
            });
        }
        if matches!(code, BTN_EAST | BTN_2) {
            return Some(if !passthrough_active && config.swap_ab {
                "A"
            } else {
                "B"
            });
        }
    }
    match code {
        BTN_SOUTH | BTN_1 | KEY_OK => Some("A"),
        BTN_EAST | BTN_2 | KEY_BACK | KEY_ESC => Some("B"),
        BTN_NORTH | BTN_3 | KEY_MENU => Some("X"),
        BTN_WEST | BTN_4 => Some("Y"),
        BTN_TL | BTN_5 | KEY_CHANNELDOWN => Some("L1"),
        BTN_TR | BTN_6 | KEY_CHANNELUP => Some("R1"),
        BTN_MODE => Some("GUIDE"),
        BTN_SELECT => Some("VIEW"),
        BTN_START => Some("START"),
        BTN_THUMBL => Some("L3"),
        BTN_THUMBR => Some("R3"),
        BTN_DPAD_UP | KEY_UP => Some("UP"),
        BTN_DPAD_DOWN | KEY_DOWN => Some("DOWN"),
        BTN_DPAD_LEFT | KEY_LEFT => Some("LEFT"),
        BTN_DPAD_RIGHT | KEY_RIGHT => Some("RIGHT"),
        KEY_MUTE => Some("MUTE"),
        KEY_PLAYPAUSE | KEY_PLAYCD | KEY_PAUSECD | KEY_PLAY | KEY_PAUSE => Some("PLAYPAUSE"),
        _ => None,
    }
}

pub fn allows_repeat(action: InputAction) -> bool {
    matches!(
        action,
        InputAction::Up
            | InputAction::Down
            | InputAction::Left
            | InputAction::Right
            | InputAction::VolumeUp
            | InputAction::VolumeDown
    )
}

pub fn dedup_window_ms(action: InputAction) -> u64 {
    match action {
        InputAction::Mute | InputAction::PlayPause => 120,
        InputAction::VolumeUp | InputAction::VolumeDown => 85,
        InputAction::Power => 400,
        InputAction::OpenMultitask => 180,
        _ => 45,
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum InputOutput {
    Action {
        action: InputAction,
        device_type: DeviceType,
        device_path: String,
    },
    KeyState {
        name: &'static str,
        pressed: bool,
    },
    Stick {
        x: f64,
        y: f64,
    },
    RightStick {
        x: f64,
        y: f64,
    },
}

#[derive(Debug, Clone)]
pub struct InputConfig {
    pub repeat_delay: Duration,
    pub repeat_interval: Duration,
    pub volume_repeat_delay: Duration,
    pub volume_repeat_interval: Duration,
    pub trigger_repeat_delay: Duration,
    pub trigger_repeat_interval: Duration,
    pub remote_home_long_press: Duration,
}

impl Default for InputConfig {
    fn default() -> Self {
        Self {
            repeat_delay: Duration::from_millis(400),
            repeat_interval: Duration::from_millis(90),
            volume_repeat_delay: Duration::from_millis(320),
            volume_repeat_interval: Duration::from_millis(90),
            trigger_repeat_delay: Duration::from_millis(TRIGGER_REPEAT_DELAY_MS),
            trigger_repeat_interval: Duration::from_millis(TRIGGER_REPEAT_INTERVAL_MS),
            remote_home_long_press: Duration::from_millis(REMOTE_HOME_LONG_PRESS_MS),
        }
    }
}

impl InputConfig {
    pub fn from_env() -> Self {
        let mut cfg = Self::default();
        if let Ok(v) = std::env::var("AETHERIS_GAMEPAD_REPEAT_DELAY_MS")
            && let Ok(ms) = v.parse::<u64>()
            && ms >= 100
        {
            cfg.repeat_delay = Duration::from_millis(ms);
        }
        if let Ok(v) = std::env::var("AETHERIS_GAMEPAD_REPEAT_INTERVAL_MS")
            && let Ok(ms) = v.parse::<u64>()
            && ms >= 30
        {
            cfg.repeat_interval = Duration::from_millis(ms);
        }
        cfg
    }
}

/// Real axis range for analog triggers (read via `EVIOCGABS`, defaults to `0..255`).
#[derive(Debug, Clone, Copy)]
pub struct TriggerRange {
    pub min: i32,
    pub max: i32,
}

impl Default for TriggerRange {
    fn default() -> Self {
        Self { min: 0, max: 255 }
    }
}

impl TriggerRange {
    pub fn normalize(self, value: i32) -> f64 {
        let span = f64::from(self.max.saturating_sub(self.min));
        if span <= 0.0 {
            return if value > 0 { 1.0 } else { 0.0 };
        }
        (f64::from(value - self.min) / span).clamp(0.0, 1.0)
    }
}

/// Deterministic, single-source input state machine.
pub struct InputStateMachine {
    config: InputConfig,
    control: InputControlConfig,
    passthrough_active: bool,
    overlay_active: bool,
    last_action_at: HashMap<InputAction, Instant>,
    held_dir: Option<(InputAction, DeviceType, String)>,
    dir_next_repeat: Option<Instant>,
    held_vol: Option<(InputAction, DeviceType, String)>,
    vol_next_repeat: Option<Instant>,
    /// Analog trigger repeat state (LT / RT with 350ms delay, 120ms interval).
    lt_engaged: bool,
    rt_engaged: bool,
    lt_range: TriggerRange,
    rt_range: TriggerRange,
    held_trigger_vol: Option<(InputAction, DeviceType, String)>,
    trigger_next_repeat: Option<Instant>,
    /// Remote Home button short-press vs long-press (`OpenMultitask`) tracking.
    remote_home_held: Option<(String, Instant, bool)>,
    /// Held physical face buttons for `swap_ab` toggle release suppression.
    held_physical_ab: HashSet<u16>,
    suppress_ab_release: HashSet<u16>,
    last_hat_x: i32,
    last_hat_y: i32,
    stick_x: f64,
    stick_y: f64,
    rstick_x: f64,
    rstick_y: f64,
    stick_left: bool,
    stick_right: bool,
    stick_up: bool,
    stick_down: bool,
}

impl InputStateMachine {
    pub fn new(config: InputConfig) -> Self {
        Self {
            config,
            control: InputControlConfig::default(),
            passthrough_active: false,
            overlay_active: false,
            last_action_at: HashMap::new(),
            held_dir: None,
            dir_next_repeat: None,
            held_vol: None,
            vol_next_repeat: None,
            lt_engaged: false,
            rt_engaged: false,
            lt_range: TriggerRange::default(),
            rt_range: TriggerRange::default(),
            held_trigger_vol: None,
            trigger_next_repeat: None,
            remote_home_held: None,
            held_physical_ab: HashSet::new(),
            suppress_ab_release: HashSet::new(),
            last_hat_x: 0,
            last_hat_y: 0,
            stick_x: 0.0,
            stick_y: 0.0,
            rstick_x: 0.0,
            rstick_y: 0.0,
            stick_left: false,
            stick_right: false,
            stick_up: false,
            stick_down: false,
        }
    }

    pub fn set_control_config(&mut self, next: InputControlConfig) {
        if self.control.swap_ab != next.swap_ab {
            // Suppress release events of any currently held A/B button across the toggle boundary.
            for &code in &self.held_physical_ab {
                self.suppress_ab_release.insert(code);
            }
        }
        self.control = next;
    }

    pub fn control_config(&self) -> &InputControlConfig {
        &self.control
    }

    pub fn set_routing_flags(&mut self, passthrough_active: bool, overlay_active: bool) {
        self.passthrough_active = passthrough_active;
        self.overlay_active = overlay_active;
        if passthrough_active && !overlay_active {
            self.held_trigger_vol = None;
            self.trigger_next_repeat = None;
            self.lt_engaged = false;
            self.rt_engaged = false;
        }
    }

    pub fn set_trigger_ranges(&mut self, lt: TriggerRange, rt: TriggerRange) {
        self.lt_range = lt;
        self.rt_range = rt;
    }

    fn accept_action(&mut self, action: InputAction, now: Instant) -> bool {
        let window = Duration::from_millis(dedup_window_ms(action));
        if let Some(last) = self.last_action_at.get(&action)
            && now.duration_since(*last) < window
        {
            return false;
        }
        self.last_action_at.insert(action, now);
        true
    }

    fn start_dir_repeat(
        &mut self,
        action: InputAction,
        device_type: DeviceType,
        device_path: &str,
        now: Instant,
    ) {
        if self.held_dir.as_ref().map(|(a, _, _)| *a) == Some(action) {
            return;
        }
        self.held_dir = Some((action, device_type, device_path.to_string()));
        self.dir_next_repeat = Some(now + self.config.repeat_delay);
    }

    fn stop_dir_repeat(&mut self, only: Option<InputAction>) {
        if let Some(target) = only
            && self.held_dir.as_ref().map(|(a, _, _)| *a) != Some(target)
        {
            return;
        }
        self.held_dir = None;
        self.dir_next_repeat = None;
    }

    fn start_vol_repeat(
        &mut self,
        action: InputAction,
        device_type: DeviceType,
        device_path: &str,
        now: Instant,
    ) {
        self.held_vol = Some((action, device_type, device_path.to_string()));
        self.vol_next_repeat = Some(now + self.config.volume_repeat_delay);
    }

    fn stop_vol_repeat(&mut self) {
        self.held_vol = None;
        self.vol_next_repeat = None;
    }

    pub fn clear_device(&mut self, device_path: &str) {
        if self.held_dir.as_ref().map(|(_, _, p)| p.as_str()) == Some(device_path) {
            self.stop_dir_repeat(None);
        }
        if self.held_vol.as_ref().map(|(_, _, p)| p.as_str()) == Some(device_path) {
            self.stop_vol_repeat();
        }
        if self.held_trigger_vol.as_ref().map(|(_, _, p)| p.as_str()) == Some(device_path) {
            self.held_trigger_vol = None;
            self.trigger_next_repeat = None;
            self.lt_engaged = false;
            self.rt_engaged = false;
        }
        if self.remote_home_held.as_ref().map(|(p, _, _)| p.as_str()) == Some(device_path) {
            self.remote_home_held = None;
        }
    }

    pub fn handle_key(
        &mut self,
        device_type: DeviceType,
        device_path: &str,
        code: u16,
        value: i32,
        now: Instant,
    ) -> Vec<InputOutput> {
        let mut out = Vec::new();
        let effective_passthrough = self.passthrough_active && !self.overlay_active;

        // Track physical face buttons for `swap_ab` toggle suppression.
        let is_ab_code = device_type == DeviceType::Gamepad
            && matches!(code, BTN_SOUTH | BTN_EAST | BTN_1 | BTN_2);
        if is_ab_code {
            if value == 1 {
                self.held_physical_ab.insert(code);
                self.suppress_ab_release.remove(&code);
            } else if value == 0 {
                self.held_physical_ab.remove(&code);
                if self.suppress_ab_release.remove(&code) {
                    // Swallow release of a button held across a `swap_ab` switch.
                    return out;
                }
            }
        }

        // In native passthrough (when overlay is NOT open), respect `reserve_guide_for_steam`:
        // skip Guide/LT/RT/L3/R3/AB interception while still allowing dedicated hardware volume keys globally.
        if effective_passthrough && device_type == DeviceType::Gamepad {
            if matches!(code, KEY_VOLUMEUP | KEY_VOLUMEDOWN | KEY_MUTE) {
                if value == 0 && (code == KEY_VOLUMEUP || code == KEY_VOLUMEDOWN) {
                    self.stop_vol_repeat();
                    return out;
                }
                if (value == 1 || value == 2)
                    && let Some(action) = match code {
                        KEY_VOLUMEUP => Some(InputAction::VolumeUp),
                        KEY_VOLUMEDOWN => Some(InputAction::VolumeDown),
                        KEY_MUTE if value == 1 => Some(InputAction::Mute),
                        _ => None,
                    }
                    && self.accept_action(action, now)
                {
                    out.push(InputOutput::Action {
                        action,
                        device_type,
                        device_path: device_path.to_string(),
                    });
                    if value == 1
                        && matches!(action, InputAction::VolumeUp | InputAction::VolumeDown)
                    {
                        self.start_vol_repeat(action, device_type, device_path, now);
                    }
                }
                return out;
            }
            if code == BTN_MODE && self.control.reserve_guide_for_steam {
                return out;
            }
            if matches!(code, BTN_THUMBL | BTN_THUMBR | BTN_TL2 | BTN_TR2) {
                return out;
            }
            // Only allow Guide (if not reserved) or View (backup) to open Multitask.
            if value == 1 && matches!(code, BTN_MODE | BTN_SELECT) {
                if self.accept_action(InputAction::OpenMultitask, now) {
                    out.push(InputOutput::Action {
                        action: InputAction::OpenMultitask,
                        device_type,
                        device_path: device_path.to_string(),
                    });
                }
            }
            return out;
        }

        // Remote Home button: short press -> Home, long press (>=500ms) -> OpenMultitask.
        if device_type == DeviceType::Remote && matches!(code, KEY_HOME | KEY_HOMEPAGE) {
            if value == 1 {
                self.remote_home_held = Some((device_path.to_string(), now, false));
            } else if value == 0
                && let Some((_, _t0, fired_long)) = self.remote_home_held.take()
                && !fired_long
                && self.accept_action(InputAction::Home, now)
            {
                out.push(InputOutput::Action {
                    action: InputAction::Home,
                    device_type,
                    device_path: device_path.to_string(),
                });
            }
            return out;
        }

        if let Some(name) =
            key_state_name_with_config(device_type, code, &self.control, effective_passthrough)
        {
            if value == 1 {
                out.push(InputOutput::KeyState {
                    name,
                    pressed: true,
                });
            } else if value == 0 {
                match name {
                    "UP" => self.stop_dir_repeat(Some(InputAction::Up)),
                    "DOWN" => self.stop_dir_repeat(Some(InputAction::Down)),
                    "LEFT" => self.stop_dir_repeat(Some(InputAction::Left)),
                    "RIGHT" => self.stop_dir_repeat(Some(InputAction::Right)),
                    _ => {}
                }
                out.push(InputOutput::KeyState {
                    name,
                    pressed: false,
                });
            }
        }

        if value == 0 && (code == KEY_VOLUMEUP || code == KEY_VOLUMEDOWN) {
            self.stop_vol_repeat();
            return out;
        }

        if value != 1 && value != 2 {
            return out;
        }

        let Some(action) =
            map_device_key_with_config(device_type, code, &self.control, effective_passthrough)
        else {
            return out;
        };

        if value == 2 && !allows_repeat(action) {
            return out;
        }

        if !self.accept_action(action, now) {
            return out;
        }

        out.push(InputOutput::Action {
            action,
            device_type,
            device_path: device_path.to_string(),
        });

        match action {
            InputAction::Up | InputAction::Down | InputAction::Left | InputAction::Right => {
                self.start_dir_repeat(action, device_type, device_path, now);
            }
            InputAction::VolumeUp | InputAction::VolumeDown if value == 1 => {
                self.start_vol_repeat(action, device_type, device_path, now);
            }
            _ => {}
        }

        out
    }

    fn handle_trigger_axis(
        &mut self,
        is_right: bool,
        device_type: DeviceType,
        device_path: &str,
        value: i32,
        now: Instant,
    ) -> Vec<InputOutput> {
        let mut out = Vec::new();
        // Never intercept analog triggers in native passthrough apps (unless Multitask overlay is open).
        if self.passthrough_active && !self.overlay_active {
            return out;
        }
        // Check effective bindings for LT/RT volume control (always global outside passthrough).
        let action_key = if is_right { "volume_up" } else { "volume_down" };
        let expected_tok = if is_right { "RT" } else { "LT" };
        let bound_to_trigger = self
            .control
            .effective_bindings("gamepad")
            .get(action_key)
            .map(String::as_str)
            == Some(expected_tok);
        if !bound_to_trigger {
            return out;
        }

        let range = if is_right { self.rt_range } else { self.lt_range };
        let norm = range.normalize(value);
        let engaged = if is_right {
            &mut self.rt_engaged
        } else {
            &mut self.lt_engaged
        };
        let action = if is_right {
            InputAction::VolumeUp
        } else {
            InputAction::VolumeDown
        };

        if !*engaged && norm >= TRIGGER_ENGAGE_NORM {
            *engaged = true;
            if self.accept_action(action, now) {
                out.push(InputOutput::Action {
                    action,
                    device_type,
                    device_path: device_path.to_string(),
                });
            }
            self.held_trigger_vol = Some((action, device_type, device_path.to_string()));
            self.trigger_next_repeat = Some(now + self.config.trigger_repeat_delay);
        } else if *engaged && norm < TRIGGER_RELEASE_NORM {
            *engaged = false;
            if self.held_trigger_vol.as_ref().map(|(a, _, _)| *a) == Some(action) {
                self.held_trigger_vol = None;
                self.trigger_next_repeat = None;
            }
        }
        out
    }

    pub fn handle_abs(
        &mut self,
        device_type: DeviceType,
        device_path: &str,
        code: u16,
        value: i32,
        now: Instant,
    ) -> Vec<InputOutput> {
        let mut out = Vec::new();

        match code {
            ABS_Z => {
                return self.handle_trigger_axis(false, device_type, device_path, value, now);
            }
            ABS_RZ => {
                return self.handle_trigger_axis(true, device_type, device_path, value, now);
            }
            ABS_HAT0X => {
                if value < 0 && self.last_hat_x >= 0 {
                    if self.accept_action(InputAction::Left, now) {
                        out.push(InputOutput::Action {
                            action: InputAction::Left,
                            device_type,
                            device_path: device_path.to_string(),
                        });
                        self.start_dir_repeat(InputAction::Left, device_type, device_path, now);
                    }
                } else if value > 0 && self.last_hat_x <= 0 {
                    if self.accept_action(InputAction::Right, now) {
                        out.push(InputOutput::Action {
                            action: InputAction::Right,
                            device_type,
                            device_path: device_path.to_string(),
                        });
                        self.start_dir_repeat(InputAction::Right, device_type, device_path, now);
                    }
                } else if value == 0 {
                    self.stop_dir_repeat(Some(InputAction::Left));
                    self.stop_dir_repeat(Some(InputAction::Right));
                }
                self.last_hat_x = value;
            }
            ABS_HAT0Y => {
                if value < 0 && self.last_hat_y >= 0 {
                    if self.accept_action(InputAction::Up, now) {
                        out.push(InputOutput::Action {
                            action: InputAction::Up,
                            device_type,
                            device_path: device_path.to_string(),
                        });
                        self.start_dir_repeat(InputAction::Up, device_type, device_path, now);
                    }
                } else if value > 0 && self.last_hat_y <= 0 {
                    if self.accept_action(InputAction::Down, now) {
                        out.push(InputOutput::Action {
                            action: InputAction::Down,
                            device_type,
                            device_path: device_path.to_string(),
                        });
                        self.start_dir_repeat(InputAction::Down, device_type, device_path, now);
                    }
                } else if value == 0 {
                    self.stop_dir_repeat(Some(InputAction::Up));
                    self.stop_dir_repeat(Some(InputAction::Down));
                }
                self.last_hat_y = value;
            }
            ABS_X => {
                self.stick_x = (f64::from(value) / 32767.0).clamp(-1.0, 1.0);
                out.push(InputOutput::Stick {
                    x: self.stick_x,
                    y: self.stick_y,
                });
                if value < -STICK_ENGAGE_THRESHOLD && !self.stick_left {
                    self.stick_left = true;
                    if self.accept_action(InputAction::Left, now) {
                        out.push(InputOutput::Action {
                            action: InputAction::Left,
                            device_type,
                            device_path: device_path.to_string(),
                        });
                        self.start_dir_repeat(InputAction::Left, device_type, device_path, now);
                    }
                } else if value > -STICK_RELEASE_THRESHOLD {
                    if self.stick_left {
                        self.stop_dir_repeat(Some(InputAction::Left));
                    }
                    self.stick_left = false;
                }
                if value > STICK_ENGAGE_THRESHOLD && !self.stick_right {
                    self.stick_right = true;
                    if self.accept_action(InputAction::Right, now) {
                        out.push(InputOutput::Action {
                            action: InputAction::Right,
                            device_type,
                            device_path: device_path.to_string(),
                        });
                        self.start_dir_repeat(InputAction::Right, device_type, device_path, now);
                    }
                } else if value < STICK_RELEASE_THRESHOLD {
                    if self.stick_right {
                        self.stop_dir_repeat(Some(InputAction::Right));
                    }
                    self.stick_right = false;
                }
            }
            ABS_Y => {
                self.stick_y = (f64::from(value) / 32767.0).clamp(-1.0, 1.0);
                out.push(InputOutput::Stick {
                    x: self.stick_x,
                    y: self.stick_y,
                });
                if value < -STICK_ENGAGE_THRESHOLD && !self.stick_up {
                    self.stick_up = true;
                    if self.accept_action(InputAction::Up, now) {
                        out.push(InputOutput::Action {
                            action: InputAction::Up,
                            device_type,
                            device_path: device_path.to_string(),
                        });
                        self.start_dir_repeat(InputAction::Up, device_type, device_path, now);
                    }
                } else if value > -STICK_RELEASE_THRESHOLD {
                    if self.stick_up {
                        self.stop_dir_repeat(Some(InputAction::Up));
                    }
                    self.stick_up = false;
                }
                if value > STICK_ENGAGE_THRESHOLD && !self.stick_down {
                    self.stick_down = true;
                    if self.accept_action(InputAction::Down, now) {
                        out.push(InputOutput::Action {
                            action: InputAction::Down,
                            device_type,
                            device_path: device_path.to_string(),
                        });
                        self.start_dir_repeat(InputAction::Down, device_type, device_path, now);
                    }
                } else if value < STICK_RELEASE_THRESHOLD {
                    if self.stick_down {
                        self.stop_dir_repeat(Some(InputAction::Down));
                    }
                    self.stick_down = false;
                }
            }
            ABS_RX => {
                self.rstick_x = (f64::from(value) / 32767.0).clamp(-1.0, 1.0);
                out.push(InputOutput::RightStick {
                    x: self.rstick_x,
                    y: self.rstick_y,
                });
            }
            ABS_RY => {
                self.rstick_y = (f64::from(value) / 32767.0).clamp(-1.0, 1.0);
                out.push(InputOutput::RightStick {
                    x: self.rstick_x,
                    y: self.rstick_y,
                });
            }
            _ => {}
        }

        out
    }

    pub fn tick(&mut self, now: Instant) -> Vec<InputOutput> {
        let mut out = Vec::new();
        // Remote Home long-press detection -> OpenMultitask.
        if let Some((path, t0, fired)) = self.remote_home_held.as_mut()
            && !*fired
            && now.duration_since(*t0) >= self.config.remote_home_long_press
        {
            *fired = true;
            let p = path.clone();
            if self.accept_action(InputAction::OpenMultitask, now) {
                out.push(InputOutput::Action {
                    action: InputAction::OpenMultitask,
                    device_type: DeviceType::Remote,
                    device_path: p,
                });
            }
        }
        if let (Some(next), Some((action, dtype, path))) =
            (self.dir_next_repeat, self.held_dir.clone())
            && now >= next
        {
            out.push(InputOutput::Action {
                action,
                device_type: dtype,
                device_path: path,
            });
            self.dir_next_repeat = Some(now + self.config.repeat_interval);
        }
        if let (Some(next), Some((action, dtype, path))) =
            (self.vol_next_repeat, self.held_vol.clone())
            && now >= next
        {
            out.push(InputOutput::Action {
                action,
                device_type: dtype,
                device_path: path,
            });
            self.vol_next_repeat = Some(now + self.config.volume_repeat_interval);
        }
        if let (Some(next), Some((action, dtype, path))) =
            (self.trigger_next_repeat, self.held_trigger_vol.clone())
            && now >= next
        {
            out.push(InputOutput::Action {
                action,
                device_type: dtype,
                device_path: path,
            });
            self.trigger_next_repeat = Some(now + self.config.trigger_repeat_interval);
        }
        out
    }

    pub fn last_stick_x(&self) -> f64 {
        self.stick_x
    }

    pub fn last_stick_y(&self) -> f64 {
        self.stick_y
    }

    pub fn last_rstick_x(&self) -> f64 {
        self.rstick_x
    }

    pub fn last_rstick_y(&self) -> f64 {
        self.rstick_y
    }

    pub fn next_deadline(&self) -> Option<Instant> {
        let mut next: Option<Instant> = None;
        for cand in [
            self.dir_next_repeat,
            self.vol_next_repeat,
            self.trigger_next_repeat,
            self.remote_home_held
                .as_ref()
                .and_then(|(_, t0, fired)| {
                    if *fired {
                        None
                    } else {
                        Some(*t0 + self.config.remote_home_long_press)
                    }
                }),
        ]
        .into_iter()
        .flatten()
        {
            next = Some(next.map_or(cand, |cur| cur.min(cand)));
        }
        next
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn set_bit(bits: &mut [u64], bit: u16) {
        let idx = (bit as usize) / 64;
        let shift = (bit as usize) % 64;
        bits[idx] |= 1u64 << shift;
    }

    fn make_bits() -> (Vec<u64>, Vec<u64>) {
        (vec![0u64; 1], vec![0u64; (KEY_MAX / 64) + 2])
    }

    #[test]
    fn guide_single_press_triggers_open_multitask_zero_delay() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        let t0 = Instant::now();

        let outs = sm.handle_key(DeviceType::Gamepad, "/dev/input/event4", BTN_MODE, 1, t0);
        assert!(
            outs.iter()
                .any(|e| matches!(e, InputOutput::Action { action: InputAction::OpenMultitask, .. })),
            "Guide single press must emit OpenMultitask immediately with zero delay"
        );
        // Backup View (Select) also emits OpenMultitask.
        let view_outs = sm.handle_key(
            DeviceType::Gamepad,
            "/dev/input/event4",
            BTN_SELECT,
            1,
            t0 + Duration::from_millis(300),
        );
        assert!(view_outs
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::OpenMultitask, .. })));
    }

    #[test]
    fn swap_ab_decouples_semantic_actions_and_suppresses_held_release() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        let t0 = Instant::now();

        // Default swap_ab=false: A -> Confirm, B -> Back
        let a_down = sm.handle_key(DeviceType::Gamepad, "/dev/input/event4", BTN_SOUTH, 1, t0);
        assert!(a_down
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Confirm, .. })));

        // Toggle swap_ab while BTN_SOUTH is still physically held!
        let mut swapped = InputControlConfig::default();
        swapped.swap_ab = true;
        sm.set_control_config(swapped.clone());

        // Releasing BTN_SOUTH right after toggling must be suppressed (no spurious KeyState/Action).
        let a_up = sm.handle_key(
            DeviceType::Gamepad,
            "/dev/input/event4",
            BTN_SOUTH,
            0,
            t0 + Duration::from_millis(20),
        );
        assert!(a_up.is_empty());

        // Next press obeys swap_ab=true: A -> Back, B -> Confirm
        let a2 = sm.handle_key(
            DeviceType::Gamepad,
            "/dev/input/event4",
            BTN_SOUTH,
            1,
            t0 + Duration::from_millis(120),
        );
        assert!(a2
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Back, .. })));
        let b2 = sm.handle_key(
            DeviceType::Gamepad,
            "/dev/input/event4",
            BTN_EAST,
            1,
            t0 + Duration::from_millis(220),
        );
        assert!(b2
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Confirm, .. })));

        // Passthrough mode exempts swap_ab!
        sm.set_routing_flags(true, false);
        assert_eq!(
            map_device_key_with_config(DeviceType::Gamepad, BTN_SOUTH, &swapped, true),
            Some(InputAction::Confirm)
        );
        assert_eq!(
            map_device_key_with_config(DeviceType::Gamepad, BTN_EAST, &swapped, true),
            Some(InputAction::Back)
        );
    }

    #[test]
    fn analog_trigger_hysteresis_and_repeat_throttle() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        sm.set_trigger_ranges(TriggerRange { min: 0, max: 255 }, TriggerRange { min: 0, max: 255 });
        let t0 = Instant::now();

        // Below 0.75 (180/255 ≈ 0.706): no trigger.
        assert!(sm
            .handle_abs(DeviceType::Gamepad, "/dev/input/event4", ABS_RZ, 180, t0)
            .is_empty());

        // Cross 0.75 (200/255 ≈ 0.784): first VolumeUp fires immediately.
        let first = sm.handle_abs(
            DeviceType::Gamepad,
            "/dev/input/event4",
            ABS_RZ,
            200,
            t0 + Duration::from_millis(10),
        );
        assert!(first
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::VolumeUp, .. })));

        // Dip to 0.55 (140/255) — still above release threshold (0.45): stays engaged, no re-trigger.
        assert!(sm
            .handle_abs(
                DeviceType::Gamepad,
                "/dev/input/event4",
                ABS_RZ,
                140,
                t0 + Duration::from_millis(100),
            )
            .is_empty());

        // Hold repeat fires after 350ms delay, then every 120ms.
        assert!(sm.tick(t0 + Duration::from_millis(300)).is_empty());
        let rep1 = sm.tick(t0 + Duration::from_millis(370));
        assert!(rep1
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::VolumeUp, .. })));
        let rep2 = sm.tick(t0 + Duration::from_millis(500));
        assert!(rep2
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::VolumeUp, .. })));

        // Release below 0.45 (100/255 ≈ 0.392): stops repeat.
        sm.handle_abs(
            DeviceType::Gamepad,
            "/dev/input/event4",
            ABS_RZ,
            100,
            t0 + Duration::from_millis(520),
        );
        assert!(sm.tick(t0 + Duration::from_millis(1000)).is_empty());
    }

    #[test]
    fn passthrough_blocks_game_triggers_and_allows_global_volume_keys() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        let t0 = Instant::now();

        // Native passthrough blocks LT/RT/L3/R3 game inputs.
        sm.set_routing_flags(true, false);
        assert!(sm
            .handle_abs(DeviceType::Gamepad, "/dev/input/event4", ABS_RZ, 255, t0)
            .is_empty());
        assert!(sm
            .handle_key(DeviceType::Gamepad, "/dev/input/event4", BTN_THUMBR, 1, t0)
            .is_empty());
        // Dedicated hardware volume keys still work globally in passthrough mode.
        let vol_up = sm.handle_key(DeviceType::Gamepad, "/dev/input/event4", KEY_VOLUMEUP, 1, t0);
        assert!(vol_up
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::VolumeUp, .. })));
        let vol_mute = sm.handle_key(DeviceType::Gamepad, "/dev/input/event4", KEY_MUTE, 1, t0);
        assert!(vol_mute
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Mute, .. })));
        assert!(sm
            .handle_key(DeviceType::Gamepad, "/dev/input/event4", KEY_VOLUMEUP, 0, t0 + Duration::from_millis(50))
            .is_empty());

        // Reserve Guide for Steam lets BTN_MODE pass through while View still opens Multitask.
        let mut cfg = InputControlConfig::default();
        cfg.reserve_guide_for_steam = true;
        sm.set_control_config(cfg);
        assert!(sm
            .handle_key(DeviceType::Gamepad, "/dev/input/event4", BTN_MODE, 1, t0)
            .is_empty());
        let view_outs = sm.handle_key(DeviceType::Gamepad, "/dev/input/event4", BTN_SELECT, 1, t0);
        assert!(view_outs
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::OpenMultitask, .. })));

        // Outside passthrough, LT/RT trigger volume adjustment globally without requiring multitask overlay.
        sm.set_routing_flags(false, false);
        let lt_outs = sm.handle_abs(
            DeviceType::Gamepad,
            "/dev/input/event4",
            ABS_Z,
            255,
            t0 + Duration::from_millis(200),
        );
        assert!(lt_outs
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::VolumeDown, .. })));
    }

    #[test]
    fn remote_home_short_vs_long_press() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        let t0 = Instant::now();

        // Short press -> Home
        sm.handle_key(DeviceType::Remote, "/dev/input/event5", KEY_HOME, 1, t0);
        let up = sm.handle_key(
            DeviceType::Remote,
            "/dev/input/event5",
            KEY_HOME,
            0,
            t0 + Duration::from_millis(120),
        );
        assert!(up
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Home, .. })));

        // Long press (>=500ms) -> OpenMultitask (and release does not emit Home)
        sm.handle_key(
            DeviceType::Remote,
            "/dev/input/event5",
            KEY_HOME,
            1,
            t0 + Duration::from_millis(400),
        );
        let long = sm.tick(t0 + Duration::from_millis(950));
        assert!(long
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::OpenMultitask, .. })));
        let up_after = sm.handle_key(
            DeviceType::Remote,
            "/dev/input/event5",
            KEY_HOME,
            0,
            t0 + Duration::from_millis(1000),
        );
        assert!(up_after.is_empty());
    }

    #[test]
    fn r3_mutes_and_l3_is_unbound_by_default() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        let t0 = Instant::now();
        let r3 = sm.handle_key(DeviceType::Gamepad, "/dev/input/event4", BTN_THUMBR, 1, t0);
        assert!(r3
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Mute, .. })));
        let l3 = sm.handle_key(DeviceType::Gamepad, "/dev/input/event4", BTN_THUMBL, 1, t0);
        assert!(!l3.iter().any(|e| matches!(e, InputOutput::Action { .. })));
    }

    #[test]
    fn power_key_maps_to_power_and_start_does_not_open_menu() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        let t0 = Instant::now();
        let pwr = sm.handle_key(DeviceType::KeyboardMouse, "/dev/input/event0", KEY_POWER, 1, t0);
        assert!(pwr
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Power, .. })));
        let start = sm.handle_key(DeviceType::Gamepad, "/dev/input/event4", BTN_START, 1, t0);
        assert!(!start.iter().any(|e| matches!(e, InputOutput::Action { .. })));
    }

    #[test]
    fn classifies_gamepad_and_remote_and_rejects_keyboard_mouse() {
        let (mut ev, mut keys) = make_bits();
        set_bit(&mut ev, EV_KEY);
        set_bit(&mut ev, EV_ABS);
        set_bit(&mut keys, BTN_SOUTH);
        set_bit(&mut keys, BTN_EAST);
        set_bit(&mut keys, BTN_MODE);
        assert_eq!(
            classify_capabilities("Xbox One S Controller", &ev, &keys),
            Some(DeviceClassification {
                device_type: DeviceType::Gamepad,
                handles_media_keys: false,
            })
        );

        let (mut ev, mut keys) = make_bits();
        set_bit(&mut ev, EV_KEY);
        for k in [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_OK, KEY_MUTE, KEY_VOLUMEUP] {
            set_bit(&mut keys, k);
        }
        assert_eq!(
            classify_capabilities("Aetheris Virtual IR Remote", &ev, &keys),
            Some(DeviceClassification {
                device_type: DeviceType::Remote,
                handles_media_keys: true,
            })
        );

        // Keyboard rejected for evdev grab
        let (mut ev, mut keys) = make_bits();
        set_bit(&mut ev, EV_KEY);
        for &code in &LETTER_KEY_CODES {
            set_bit(&mut keys, code);
        }
        set_bit(&mut keys, KEY_UP);
        set_bit(&mut keys, KEY_DOWN);
        set_bit(&mut keys, KEY_LEFT);
        set_bit(&mut keys, KEY_RIGHT);
        set_bit(&mut keys, KEY_ENTER);
        assert_eq!(classify_capabilities("USB Keyboard", &ev, &keys), None);

        // Mouse rejected for evdev grab
        let (mut ev, mut keys) = make_bits();
        set_bit(&mut ev, EV_KEY);
        set_bit(&mut ev, EV_REL);
        set_bit(&mut keys, BTN_LEFT);
        assert_eq!(classify_capabilities("USB Mouse", &ev, &keys), None);
    }

    #[test]
    fn classifies_passive_keyboard_and_mouse_monitors() {
        // Keyboard monitored passively as keyboard_mouse
        let (mut ev, mut keys) = make_bits();
        set_bit(&mut ev, EV_KEY);
        for &code in &LETTER_KEY_CODES {
            set_bit(&mut keys, code);
        }
        set_bit(&mut keys, KEY_ENTER);
        assert_eq!(
            classify_passive_monitor("AT Translated Set 2 keyboard", &ev, &keys),
            Some(DeviceClassification {
                device_type: DeviceType::KeyboardMouse,
                handles_media_keys: false,
            })
        );

        // Relative mouse monitored passively
        let (mut ev, mut keys) = make_bits();
        set_bit(&mut ev, EV_KEY);
        set_bit(&mut ev, EV_REL);
        set_bit(&mut keys, BTN_LEFT);
        assert_eq!(
            classify_passive_monitor("ImExPS/2 Generic Explorer Mouse", &ev, &keys),
            Some(DeviceClassification {
                device_type: DeviceType::KeyboardMouse,
                handles_media_keys: false,
            })
        );

        // VirtualBox USB Tablet (EV_ABS + BTN_LEFT) monitored passively
        let (mut ev, mut keys) = make_bits();
        set_bit(&mut ev, EV_KEY);
        set_bit(&mut ev, EV_ABS);
        set_bit(&mut keys, BTN_LEFT);
        assert_eq!(
            classify_passive_monitor("VirtualBox USB Tablet", &ev, &keys),
            Some(DeviceClassification {
                device_type: DeviceType::KeyboardMouse,
                handles_media_keys: false,
            })
        );

        // Non-input ACPI sensor ignored
        let (mut ev, keys) = make_bits();
        set_bit(&mut ev, EV_ABS);
        assert_eq!(classify_passive_monitor("Lid Switch", &ev, &keys), None);
    }

    #[test]
    fn mute_dedup_accepts_200ms_and_rejects_bounce_and_autorepeat() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        let start = Instant::now();
        let mut now = start;
        let intervals = [200u64, 500, 1000];
        let mut count = 0;
        for i in 0..20 {
            let events = sm.handle_key(DeviceType::Remote, "/dev/input/event5", KEY_MUTE, 1, now);
            count += events
                .iter()
                .filter(|e| matches!(e, InputOutput::Action { action: InputAction::Mute, .. }))
                .count();
            let rep = sm.handle_key(
                DeviceType::Remote,
                "/dev/input/event5",
                KEY_MUTE,
                2,
                now + Duration::from_millis(50),
            );
            assert!(
                !rep.iter()
                    .any(|e| matches!(e, InputOutput::Action { action: InputAction::Mute, .. }))
            );
            let bounce = sm.handle_key(
                DeviceType::Remote,
                "/dev/input/event5",
                KEY_MUTE,
                1,
                now + Duration::from_millis(40),
            );
            assert!(
                !bounce
                    .iter()
                    .any(|e| matches!(e, InputOutput::Action { action: InputAction::Mute, .. }))
            );
            now += Duration::from_millis(intervals[i % intervals.len()]);
        }
        assert_eq!(count, 20);
    }

    #[test]
    fn stick_deadzone_hysteresis_and_repeat_fire() {
        let mut sm = InputStateMachine::new(InputConfig::default());
        let t0 = Instant::now();

        let out = sm.handle_abs(DeviceType::Gamepad, "/dev/input/event4", ABS_Y, 10_000, t0);
        assert!(!out.iter().any(|e| matches!(e, InputOutput::Action { .. })));

        let out = sm.handle_abs(
            DeviceType::Gamepad,
            "/dev/input/event4",
            ABS_Y,
            24_000,
            t0 + Duration::from_millis(20),
        );
        assert!(out
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Down, .. })));

        let jitter = sm.handle_abs(
            DeviceType::Gamepad,
            "/dev/input/event4",
            ABS_Y,
            18_000,
            t0 + Duration::from_millis(120),
        );
        assert!(!jitter.iter().any(|e| matches!(e, InputOutput::Action { .. })));

        let rep = sm.tick(t0 + Duration::from_millis(430));
        assert!(rep
            .iter()
            .any(|e| matches!(e, InputOutput::Action { action: InputAction::Down, .. })));

        sm.handle_abs(
            DeviceType::Gamepad,
            "/dev/input/event4",
            ABS_Y,
            1_000,
            t0 + Duration::from_millis(440),
        );
        assert!(sm.tick(t0 + Duration::from_millis(1_000)).is_empty());
    }
}
