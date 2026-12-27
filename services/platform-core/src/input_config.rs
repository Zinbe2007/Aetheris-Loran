//! Persistent unified input control configuration (`~/.config/aetheris/input_config.json`).
//!
//! Stores:
//! - Default restrained 3-device mapping tables (Gamepad / Remote / KeyboardMouse)
//! - User custom overrides per device type
//! - `swap_ab` (gamepad A/B semantic swap; reserved comment for future `swap_xy`)
//! - `reserve_guide_for_steam` (let Guide pass through inside native gamepad apps)
//!
//! Also enforces all anti-lockout invariants:
//! - Core semantic actions (`confirm`, `back`, `nav_*`) cannot be unbound
//! - `open_multitask` cannot be unbound
//! - `Back` / `B` / `Esc` can never be bound to `power`
//! - Volume actions cannot steal core `confirm` / `back` / `nav_*` or multitask bindings

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// Actions that cannot be unbound (only A/B supports `swap_ab`).
pub const CORE_LOCKED_ACTIONS: &[&str] = &[
    "confirm",
    "back",
    "nav_up",
    "nav_down",
    "nav_left",
    "nav_right",
];

/// Actions that are forbidden to receive a volume binding.
pub const VOLUME_ACTIONS: &[&str] = &["volume_up", "volume_down", "mute"];

/// Physical keys forbidden from ever being bound to `power`.
pub const FORBIDDEN_POWER_KEYS: &[&str] = &["BTN_EAST", "B", "KEY_ESC", "ESC", "KEY_BACK", "BACK"];

/// Customizable/displayed semantic action list in UI order.
pub const ALL_SEMANTIC_ACTIONS: &[&str] = &[
    "confirm",
    "back",
    "nav_up",
    "nav_down",
    "nav_left",
    "nav_right",
    "open_multitask",
    "open_multitask_backup",
    "context_menu",
    "search",
    "prev_tab",
    "next_tab",
    "volume_down",
    "volume_up",
    "mute",
];

/// Persisted JSON structure stored in `~/.config/aetheris/input_config.json`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct InputControlConfig {
    #[serde(default = "default_version")]
    pub version: u32,
    /// Swap physical A (`BTN_SOUTH`) / B (`BTN_EAST`) -> semantic Confirm / Back
    /// in shell, multitask, settings, built-in apps, and mapped third-party apps.
    /// Skipped for native gamepad passthrough apps (Steam / native games).
    #[serde(default)]
    pub swap_ab: bool,
    // Reserved for future extension:
    // #[serde(default)]
    // pub swap_xy: bool,
    /// When true, native gamepad passthrough apps receive physical Guide (`BTN_MODE`)
    /// directly (for Steam overlay etc.); View / Alt+Tab still opens Aetheris Multitask.
    #[serde(default)]
    pub reserve_guide_for_steam: bool,
    /// User override map for gamepad: semantic_action -> physical_key_name (empty string = unbound).
    #[serde(default)]
    pub gamepad_overrides: BTreeMap<String, String>,
    /// User override map for remote: semantic_action -> physical_key_name.
    #[serde(default)]
    pub remote_overrides: BTreeMap<String, String>,
    /// User override map for keyboard/mouse: semantic_action -> physical_key_name.
    #[serde(default)]
    pub kbd_overrides: BTreeMap<String, String>,
}

fn default_version() -> u32 {
    1
}

impl Default for InputControlConfig {
    fn default() -> Self {
        Self {
            version: 1,
            swap_ab: false,
            reserve_guide_for_steam: false,
            gamepad_overrides: BTreeMap::new(),
            remote_overrides: BTreeMap::new(),
            kbd_overrides: BTreeMap::new(),
        }
    }
}

/// Restrained default key binding table per device type.
pub fn default_bindings_for_device(device_type: &str) -> BTreeMap<String, String> {
    let mut map = BTreeMap::new();
    match normalize_device_type(device_type) {
        "gamepad" => {
            map.insert("confirm".into(), "A".into());
            map.insert("back".into(), "B".into());
            map.insert("nav_up".into(), "DPAD_UP".into());
            map.insert("nav_down".into(), "DPAD_DOWN".into());
            map.insert("nav_left".into(), "DPAD_LEFT".into());
            map.insert("nav_right".into(), "DPAD_RIGHT".into());
            map.insert("open_multitask".into(), "GUIDE".into());
            map.insert("open_multitask_backup".into(), "VIEW".into());
            map.insert("context_menu".into(), "X".into());
            map.insert("search".into(), "Y".into());
            map.insert("prev_tab".into(), "LB".into());
            map.insert("next_tab".into(), "RB".into());
            map.insert("volume_down".into(), "LT".into());
            map.insert("volume_up".into(), "RT".into());
            map.insert("mute".into(), "R3".into());
            // L3 is intentionally left unbound in the restrained default layout.
        }
        "remote" => {
            map.insert("confirm".into(), "OK".into());
            map.insert("back".into(), "BACK".into());
            map.insert("nav_up".into(), "UP".into());
            map.insert("nav_down".into(), "DOWN".into());
            map.insert("nav_left".into(), "LEFT".into());
            map.insert("nav_right".into(), "RIGHT".into());
            map.insert("home".into(), "HOME".into());
            map.insert("open_multitask".into(), "APPSELECT".into());
            map.insert("open_multitask_backup".into(), "HOLD_HOME".into());
            map.insert("context_menu".into(), "MENU".into());
            map.insert("search".into(), "".into());
            map.insert("prev_tab".into(), "CH-".into());
            map.insert("next_tab".into(), "CH+".into());
            map.insert("volume_down".into(), "VOL-".into());
            map.insert("volume_up".into(), "VOL+".into());
            map.insert("mute".into(), "MUTE".into());
        }
        "keyboard_mouse" => {
            map.insert("confirm".into(), "ENTER".into());
            map.insert("back".into(), "ESC".into());
            map.insert("nav_up".into(), "UP".into());
            map.insert("nav_down".into(), "DOWN".into());
            map.insert("nav_left".into(), "LEFT".into());
            map.insert("nav_right".into(), "RIGHT".into());
            map.insert("open_multitask".into(), "ALT+TAB".into());
            map.insert("open_multitask_backup".into(), "SUPER".into());
            map.insert("context_menu".into(), "CONTEXT_MENU".into());
            map.insert("search".into(), "CTRL+K".into());
            map.insert("prev_tab".into(), "PGUP".into());
            map.insert("next_tab".into(), "PGDN".into());
            map.insert("volume_down".into(), "XF86VOL-".into());
            map.insert("volume_up".into(), "XF86VOL+".into());
            map.insert("mute".into(), "XF86MUTE".into());
        }
        _ => {}
    }
    map
}

pub fn normalize_device_type(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "gamepad" => "gamepad",
        "remote" => "remote",
        "keyboard_mouse" | "keyboardmouse" | "kbd" | "keyboard" | "mouse" => "keyboard_mouse",
        _ => "unknown",
    }
}

pub fn normalize_key_token(raw: &str) -> String {
    raw.trim().to_ascii_uppercase()
}

pub fn is_core_locked(action: &str) -> bool {
    CORE_LOCKED_ACTIONS.contains(&action)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BindingError {
    InvalidDevice,
    LockedAction(String),
    MultitaskCannotBeUnbound,
    ForbiddenPowerKey(String),
    VolumeCannotStealCore(String),
    Conflict { existing_action: String, key: String },
}

impl BindingError {
    pub fn code(&self) -> &'static str {
        match self {
            BindingError::InvalidDevice => "invalid_device",
            BindingError::LockedAction(_) => "locked_action",
            BindingError::MultitaskCannotBeUnbound => "multitask_required",
            BindingError::ForbiddenPowerKey(_) => "forbidden_power_key",
            BindingError::VolumeCannotStealCore(_) => "volume_cannot_steal_core",
            BindingError::Conflict { .. } => "conflict",
        }
    }

    pub fn message(&self) -> String {
        match self {
            BindingError::InvalidDevice => "未知的设备类型".to_string(),
            BindingError::LockedAction(a) => format!("核心语义动作 {a} 不可解除或改绑"),
            BindingError::MultitaskCannotBeUnbound => "全局多任务入口不可留空".to_string(),
            BindingError::ForbiddenPowerKey(k) => {
                format!("禁止将返回键 ({k}) 绑定到电源菜单")
            }
            BindingError::VolumeCannotStealCore(k) => {
                format!("禁止将音量功能绑定到核心确认/返回/方向键 ({k})")
            }
            BindingError::Conflict {
                existing_action,
                key,
            } => format!("按键 {key} 已被「{existing_action}」占用"),
        }
    }
}

impl InputControlConfig {
    /// Returns the effective merged mapping table (`default + overrides`, with `swap_ab`
    /// applied) for a given device type. Volume bindings are always global and independent
    /// from the multitasking overlay.
    pub fn effective_bindings(&self, device_type: &str) -> BTreeMap<String, String> {
        let dev = normalize_device_type(device_type);
        let mut map = default_bindings_for_device(dev);
        let overrides = match dev {
            "gamepad" => &self.gamepad_overrides,
            "remote" => &self.remote_overrides,
            "keyboard_mouse" => &self.kbd_overrides,
            _ => return map,
        };
        for (action, key) in overrides {
            if is_core_locked(action) {
                continue;
            }
            map.insert(action.clone(), normalize_key_token(key));
        }
        if dev == "gamepad" {
            if self.swap_ab {
                map.insert("confirm".into(), "B".into());
                map.insert("back".into(), "A".into());
            } else {
                map.insert("confirm".into(), "A".into());
                map.insert("back".into(), "B".into());
            }
        }
        map
    }

    pub fn effective_all(&self) -> BTreeMap<String, BTreeMap<String, String>> {
        let mut out = BTreeMap::new();
        for dev in ["gamepad", "remote", "keyboard_mouse"] {
            out.insert(dev.to_string(), self.effective_bindings(dev));
        }
        out
    }

    /// Returns which semantic action a physical key token maps to on a given device
    /// (excluding core confirm/back when `skip_swap` is true).
    pub fn find_action_for_key(&self, device_type: &str, key_token: &str) -> Option<String> {
        let norm_key = normalize_key_token(key_token);
        if norm_key.is_empty() {
            return None;
        }
        let bindings = self.effective_bindings(device_type);
        for (action, bound) in bindings {
            if !bound.is_empty() && bound == norm_key {
                return Some(action);
            }
        }
        None
    }

    pub fn has_binding(&self, device_type: &str, action: &str) -> bool {
        self.effective_bindings(device_type)
            .get(action)
            .map(|s| !s.is_empty())
            .unwrap_or(false)
    }

    fn overrides_mut(&mut self, device_type: &str) -> Option<&mut BTreeMap<String, String>> {
        match normalize_device_type(device_type) {
            "gamepad" => Some(&mut self.gamepad_overrides),
            "remote" => Some(&mut self.remote_overrides),
            "keyboard_mouse" => Some(&mut self.kbd_overrides),
            _ => None,
        }
    }

    /// Validates and updates a single key binding with anti-lockout & conflict checks.
    pub fn set_binding(
        &mut self,
        device_type: &str,
        action: &str,
        new_key: &str,
        overwrite: bool,
    ) -> Result<(), BindingError> {
        let dev = normalize_device_type(device_type);
        if dev == "unknown" {
            return Err(BindingError::InvalidDevice);
        }
        let act = action.trim().to_ascii_lowercase();
        let key = normalize_key_token(new_key);

        if is_core_locked(&act) {
            return Err(BindingError::LockedAction(act));
        }

        if act == "power" && FORBIDDEN_POWER_KEYS.contains(&key.as_str()) {
            return Err(BindingError::ForbiddenPowerKey(key));
        }

        if act == "open_multitask" && key.is_empty() {
            return Err(BindingError::MultitaskCannotBeUnbound);
        }

        if VOLUME_ACTIONS.contains(&act.as_str()) && !key.is_empty() {
            // Check against core physical keys (always include A/B/DPAD/OK/BACK/ESC/UP/DOWN/LEFT/RIGHT)
            // and multitask entry keys so volume can never collide with navigation or multitask.
            let forbidden_core = match dev {
                "gamepad" => &["A", "B", "BTN_SOUTH", "BTN_EAST", "DPAD_UP", "DPAD_DOWN", "DPAD_LEFT", "DPAD_RIGHT", "GUIDE", "VIEW"][..],
                "remote" => &["OK", "BACK", "UP", "DOWN", "LEFT", "RIGHT", "APPSELECT", "HOLD_HOME"][..],
                "keyboard_mouse" => &["ENTER", "ESC", "UP", "DOWN", "LEFT", "RIGHT", "ALT+TAB", "SUPER"][..],
                _ => &[][..],
            };
            if forbidden_core.contains(&key.as_str()) {
                return Err(BindingError::VolumeCannotStealCore(key));
            }
        }

        // Conflict detection against other actions on the same device.
        if !key.is_empty() {
            let current = self.effective_bindings(dev);
            if let Some((other, _)) = current
                .iter()
                .find(|(other_act, bound)| other_act.as_str() != act && bound.as_str() == key)
            {
                if is_core_locked(other) {
                    return Err(BindingError::LockedAction(other.clone()));
                }
                if other == "open_multitask" && !overwrite {
                    return Err(BindingError::Conflict {
                        existing_action: other.clone(),
                        key,
                    });
                }
                if !overwrite {
                    return Err(BindingError::Conflict {
                        existing_action: other.clone(),
                        key,
                    });
                }
                if other == "open_multitask" {
                    return Err(BindingError::MultitaskCannotBeUnbound);
                }
                if let Some(ov) = self.overrides_mut(dev) {
                    ov.insert(other.clone(), String::new());
                }
            }
        }

        let defaults = default_bindings_for_device(dev);
        let default_for_act = defaults.get(&act).map(String::as_str).unwrap_or("");
        if let Some(ov) = self.overrides_mut(dev) {
            if key == default_for_act {
                ov.remove(&act);
            } else {
                ov.insert(act, key);
            }
        }
        Ok(())
    }

    /// Resets only the specified device's overrides.
    /// When resetting `gamepad`, also resets `swap_ab` and `reserve_guide_for_steam` back to defaults.
    pub fn reset_device(&mut self, device_type: &str) -> bool {
        match normalize_device_type(device_type) {
            "gamepad" => {
                self.gamepad_overrides.clear();
                self.swap_ab = false;
                self.reserve_guide_for_steam = false;
                true
            }
            "remote" => {
                self.remote_overrides.clear();
                true
            }
            "keyboard_mouse" => {
                self.kbd_overrides.clear();
                true
            }
            _ => false,
        }
    }
}

/// Manages loading and atomically saving `input_config.json`.
pub struct InputConfigStore {
    path: PathBuf,
    config: InputControlConfig,
}

impl InputConfigStore {
    pub fn default_path() -> PathBuf {
        if let Ok(xdg) = std::env::var("XDG_CONFIG_HOME")
            && !xdg.trim().is_empty()
        {
            return PathBuf::from(xdg).join("aetheris/input_config.json");
        }
        if let Ok(home) = std::env::var("HOME")
            && !home.trim().is_empty()
        {
            return PathBuf::from(home).join(".config/aetheris/input_config.json");
        }
        PathBuf::from("/tmp/aetheris/input_config.json")
    }

    pub fn load(path: PathBuf) -> Self {
        let config = fs::read_to_string(&path)
            .ok()
            .and_then(|text| serde_json::from_str::<InputControlConfig>(&text).ok())
            .unwrap_or_default();
        Self { path, config }
    }

    pub fn load_default() -> Self {
        Self::load(Self::default_path())
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn config(&self) -> &InputControlConfig {
        &self.config
    }

    pub fn config_mut(&mut self) -> &mut InputControlConfig {
        &mut self.config
    }

    pub fn reload(&mut self) {
        if let Ok(text) = fs::read_to_string(&self.path)
            && let Ok(parsed) = serde_json::from_str::<InputControlConfig>(&text)
        {
            self.config = parsed;
        }
    }

    pub fn save(&self) -> io::Result<()> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent)?;
        }
        let mut json = serde_json::to_string_pretty(&self.config)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        json.push('\n');
        let tmp = self.path.with_extension("json.tmp");
        fs::write(&tmp, json)?;
        fs::rename(&tmp, &self.path)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn swap_ab_updates_effective_gamepad_bindings_only() {
        let mut cfg = InputControlConfig::default();
        assert_eq!(cfg.effective_bindings("gamepad")["confirm"], "A");
        assert_eq!(cfg.effective_bindings("gamepad")["back"], "B");
        assert_eq!(cfg.effective_bindings("remote")["confirm"], "OK");

        cfg.swap_ab = true;
        assert_eq!(cfg.effective_bindings("gamepad")["confirm"], "B");
        assert_eq!(cfg.effective_bindings("gamepad")["back"], "A");
        assert_eq!(cfg.effective_bindings("remote")["confirm"], "OK");
    }

    #[test]
    fn anti_lockout_rules_block_dangerous_bindings() {
        let mut cfg = InputControlConfig::default();
        assert!(cfg.set_binding("gamepad", "confirm", "", false).is_err());
        assert!(cfg.set_binding("gamepad", "back", "X", false).is_err());
        assert!(cfg.set_binding("gamepad", "open_multitask", "", false).is_err());
        assert!(cfg.set_binding("gamepad", "power", "BTN_EAST", true).is_err());
        assert!(cfg.set_binding("keyboard_mouse", "power", "ESC", true).is_err());
        assert!(cfg.set_binding("gamepad", "volume_up", "A", true).is_err());
        assert!(cfg.set_binding("gamepad", "volume_down", "DPAD_UP", true).is_err());
        assert!(cfg.set_binding("gamepad", "volume_up", "GUIDE", true).is_err());
        assert!(cfg.set_binding("gamepad", "volume_down", "VIEW", true).is_err());
        assert!(cfg.set_binding("remote", "mute", "APPSELECT", true).is_err());
        assert!(cfg.set_binding("keyboard_mouse", "volume_up", "ALT+TAB", true).is_err());
    }

    #[test]
    fn custom_mute_rebind_conflict_and_reset() {
        let mut cfg = InputControlConfig::default();
        // L3 is free -> binds cleanly.
        assert!(cfg.set_binding("gamepad", "mute", "L3", false).is_ok());
        assert_eq!(cfg.effective_bindings("gamepad")["mute"], "L3");
        // X is taken by context_menu -> conflict without overwrite, succeeds with overwrite.
        assert!(matches!(
            cfg.set_binding("gamepad", "mute", "X", false),
            Err(BindingError::Conflict { .. })
        ));
        assert!(cfg.set_binding("gamepad", "mute", "X", true).is_ok());
        assert_eq!(cfg.effective_bindings("gamepad")["mute"], "X");
        assert_eq!(cfg.effective_bindings("gamepad")["context_menu"], "");

        // Reset gamepad restores defaults and resets swap_ab + reserve_guide_for_steam.
        cfg.swap_ab = true;
        cfg.reserve_guide_for_steam = true;
        assert!(cfg.reset_device("gamepad"));
        assert!(!cfg.swap_ab);
        assert!(!cfg.reserve_guide_for_steam);
        assert_eq!(cfg.effective_bindings("gamepad")["mute"], "R3");
        assert_eq!(cfg.effective_bindings("gamepad")["context_menu"], "X");
    }

    #[test]
    fn legacy_volume_only_in_multitask_field_is_ignored_globally() {
        let parsed: InputControlConfig = serde_json::from_str(
            r#"{"version":1,"swap_ab":false,"volume_only_in_multitask":true}"#,
        )
        .expect("legacy config must deserialize cleanly");
        assert_eq!(parsed.effective_bindings("gamepad")["volume_down"], "LT");
        assert_eq!(parsed.effective_bindings("gamepad")["volume_up"], "RT");
    }
}
