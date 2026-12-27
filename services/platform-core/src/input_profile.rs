//! Per-app input mode profile persistence (`~/.config/aetheris/input_profiles.json`)
//! and static native-gamepad-support detection.
//! Zero Qt/QML dependencies so it can be reused by future Rust frontends.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

/// Input routing mode for a third-party application.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "snake_case")]
pub enum InputMode {
    /// Virtual pointer mode: left stick moves cursor, right stick scrolls,
    /// Confirm = left click, Back = app-aware back (Alt+Left / XF86Back / Escape),
    /// X = right click, action hint bar stays visible with exclusiveZone.
    #[default]
    Pointer,
    /// Per-app mapped mode: applies Aetheris `swap_ab`, `back_strategy`, and custom
    /// key bindings without forcing the virtual mouse cursor.
    AppMapped,
    /// Native gamepad passthrough: daemon stops grabbing/synthesizing,
    /// skips `swap_ab` and LT/RT/L3/R3 interception, action hint bar hides
    /// and releases exclusiveZone (app takes 100% screen).
    Passthrough,
}

/// Layered back-button mapping strategy for third-party applications in `pointer` / `app_mapped` mode.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "snake_case")]
pub enum BackStrategy {
    /// Short press Back sends `Alt+Left` (universal browser / WebView / desktop history back).
    /// Long press Back sends `Escape` to dismiss popups, dialogs, or fullscreen overlays.
    AltLeft,
    /// Short press Back sends `XF86Back` (`KEY_BACK`).
    /// Long press Back sends `Escape`.
    Xf86Back,
    /// Short press Back sends `Escape` (`KEY_ESC`) for general viewers/terminals/dialogs.
    /// NEVER opens the power/system menu.
    #[default]
    Escape,
}

impl BackStrategy {
    pub fn as_str(self) -> &'static str {
        match self {
            BackStrategy::AltLeft => "alt_left",
            BackStrategy::Xf86Back => "xf86_back",
            BackStrategy::Escape => "escape",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "alt_left" | "alt+left" | "browser" | "browser_back" => Some(BackStrategy::AltLeft),
            "xf86_back" | "xf86back" | "key_back" | "back" => Some(BackStrategy::Xf86Back),
            "escape" | "esc" | "key_esc" => Some(BackStrategy::Escape),
            _ => None,
        }
    }
}

impl InputMode {
    pub fn as_str(self) -> &'static str {
        match self {
            InputMode::Pointer => "pointer",
            InputMode::AppMapped => "app_mapped",
            InputMode::Passthrough => "passthrough",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "pointer" | "virtual_pointer" | "mouse" | "cursor" => Some(InputMode::Pointer),
            "app_mapped" | "mapped" | "app" | "app-mapped" => Some(InputMode::AppMapped),
            "passthrough" | "native" | "gamepad" | "direct" => Some(InputMode::Passthrough),
            _ => None,
        }
    }
}

/// Persisted profile record for a single `app_id`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct InputProfileEntry {
    pub mode: InputMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub back_strategy: Option<BackStrategy>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub updated_at_epoch: Option<u64>,
}

/// On-disk JSON format for `~/.config/aetheris/input_profiles.json`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InputProfilesFile {
    #[serde(default = "default_version")]
    pub version: u32,
    #[serde(default)]
    pub profiles: BTreeMap<String, InputProfileEntry>,
    #[serde(default)]
    pub custom_gamepad_whitelist: Vec<String>,
}

fn default_version() -> u32 {
    1
}

impl Default for InputProfilesFile {
    fn default() -> Self {
        Self {
            version: 1,
            profiles: BTreeMap::new(),
            custom_gamepad_whitelist: Vec::new(),
        }
    }
}

/// Built-in native-gamepad-capable applications (normalized lowercase stems/app_ids).
pub const BUILTIN_GAMEPAD_WHITELIST: &[&str] = &[
    "steam",
    "com.valvesoftware.steam",
    "retroarch",
    "org.libretro.retroarch",
    "kodi",
    "org.xbmc.kodi",
    "moonlight",
    "com.moonlight_stream.moonlight",
    "chiaki",
    "chiaki4deck",
    "io.github.streetpea.chiaki4deck",
    "ppsspp",
    "org.ppsspp.ppsspp",
    "dolphin-emu",
    "org.dolphinemu.dolphinemu",
    "pcsx2",
    "pcsx2-qt",
    "rpcs3",
    "duckstation",
    "lutris",
    "net.lutris.lutris",
    "heroic",
    "com.heroicgameslauncher.hgl",
    "bottles",
    "com.usebottles.bottles",
    "es-de",
    "pegasus-fe",
    "gamescope",
    "scummvm",
    "dosbox",
    "dosbox-staging",
    "supertuxkart",
    "xonotic",
    "0ad",
    "wesnoth",
    "minetest",
    "luanti",
    "aetheris-gamepad-test",
    "aetheris-test-game",
];

/// Metadata supplied when resolving how to route input for an app.
#[derive(Debug, Clone, Default)]
pub struct AppLaunchMeta<'a> {
    pub app_id: &'a str,
    pub desktop_file: &'a str,
    pub categories: &'a str,
    pub exec_cmd: &'a str,
}

/// Known browser / WebView identifiers (matched against normalized `app_id` or exec stem).
pub const BROWSER_APP_IDS: &[&str] = &[
    "firefox",
    "org.mozilla.firefox",
    "firefox-esr",
    "firefox-developer-edition",
    "chromium",
    "org.chromium.chromium",
    "google-chrome",
    "google-chrome-stable",
    "com.google.chrome",
    "chrome",
    "brave",
    "brave-browser",
    "com.brave.browser",
    "microsoft-edge",
    "microsoft-edge-stable",
    "com.microsoft.edge",
    "vivaldi",
    "vivaldi-stable",
    "opera",
    "epiphany",
    "org.gnome.epiphany",
    "librewolf",
    "io.gitlab.librewolf-community",
    "waterfox",
    "floorp",
    "zen",
    "zen-browser",
    "qutebrowser",
    "org.qutebrowser.qutebrowser",
    "falkon",
    "org.kde.falkon",
    "midori",
    "thorium",
    "ungoogled-chromium",
    "aetheris-browser",
];

/// Desktop apps with page/directory history navigation that respond well to `Alt+Left`.
pub const NAVIGATION_DESKTOP_APP_IDS: &[&str] = &[
    "nautilus",
    "org.gnome.nautilus",
    "dolphin",
    "org.kde.dolphin",
    "thunar",
    "pcmanfm",
    "pcmanfm-qt",
    "nemo",
    "caja",
    "konqueror",
    "spacefm",
    "doublecmd",
    "krusader",
    "code",
    "code-oss",
    "vscodium",
    "obsidian",
    "slack",
    "discord",
    "vesktop",
    "telegram",
    "telegram-desktop",
    "org.telegram.desktop",
    "thunderbird",
    "org.mozilla.thunderbird",
    "geary",
    "element",
    "spotify",
    "yelp",
    "gnome-control-center",
    "systemsettings",
];

/// Result of resolving an app's input mode.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LaunchDecision {
    pub app_id: String,
    pub mode: InputMode,
    pub back_strategy: BackStrategy,
    pub prompt_required: bool,
    pub is_saved: bool,
    pub is_native_gamepad: bool,
    pub reason: String,
}

fn has_category_token(categories: &str, token: &str) -> bool {
    categories
        .split(';')
        .map(str::trim)
        .any(|t| t.eq_ignore_ascii_case(token))
}

/// Classifies the best default back-button key strategy for a third-party app.
pub fn classify_back_strategy(app_id: &str, categories: &str, exec_cmd: &str) -> BackStrategy {
    let norm = normalize_app_id(app_id);
    let exe = exec_stem(exec_cmd);

    if has_category_token(categories, "WebBrowser") {
        return BackStrategy::AltLeft;
    }

    let is_browser_token = |s: &str| {
        if s.is_empty() {
            return false;
        }
        BROWSER_APP_IDS.contains(&s)
            || s.contains("firefox")
            || s.contains("chromium")
            || s.contains("chrome")
            || s.contains("brave")
            || s.contains("microsoft-edge")
            || s.contains("vivaldi")
            || s.contains("librewolf")
            || s.contains("qutebrowser")
            || s.contains("epiphany")
            || s.contains("webview")
            || s.contains("webkit")
            || s.contains("browser")
    };
    if is_browser_token(&norm) || is_browser_token(&exe) {
        return BackStrategy::AltLeft;
    }

    if has_category_token(categories, "FileManager")
        || NAVIGATION_DESKTOP_APP_IDS
            .iter()
            .any(|id| norm == *id || (!exe.is_empty() && exe == *id))
    {
        return BackStrategy::AltLeft;
    }

    BackStrategy::Escape
}

/// Normalize an `app_id` / desktop filename for consistent profile lookup and storage.
pub fn normalize_app_id(raw: &str) -> String {
    let trimmed = raw.trim();
    let lower = trimmed.to_ascii_lowercase();
    let no_ext = lower.strip_suffix(".desktop").unwrap_or(&lower);
    no_ext.trim().to_string()
}

fn has_game_category(categories: &str) -> bool {
    categories
        .split(';')
        .map(str::trim)
        .any(|token| token.eq_ignore_ascii_case("Game"))
}

fn is_steam_app(meta: &AppLaunchMeta<'_>, norm_id: &str) -> bool {
    if norm_id == "steam"
        || norm_id.starts_with("steam_app_")
        || norm_id.starts_with("com.valvesoftware.steam")
    {
        return true;
    }
    let exec_lower = meta.exec_cmd.to_ascii_lowercase();
    if exec_lower.contains("steam://rungameid/")
        || exec_lower.contains("steam://launch/")
        || exec_lower.contains("/steamapps/")
        || exec_lower.contains("steam-runtime")
    {
        return true;
    }
    let df_lower = meta.desktop_file.to_ascii_lowercase();
    df_lower.contains("steam_app_") || df_lower.contains("/steam/steamapps/")
}

fn exec_stem(exec_cmd: &str) -> String {
    let first = exec_cmd.split_whitespace().next().unwrap_or("");
    let cleaned = first.trim_matches(|c| c == '"' || c == '\'');
    Path::new(cleaned)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
}

/// Reads `[Desktop Entry]` Categories/Exec from a `.desktop` file when caller did not pass them.
fn read_desktop_fields(path: &Path) -> (String, String) {
    let Ok(content) = fs::read_to_string(path) else {
        return (String::new(), String::new());
    };
    let mut in_entry = false;
    let mut categories = String::new();
    let mut exec_cmd = String::new();
    for raw in content.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            in_entry = line == "[Desktop Entry]";
            continue;
        }
        if !in_entry {
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            let key = k.trim();
            let val = v.trim();
            if key == "Categories" && categories.is_empty() {
                categories = val.to_string();
            } else if key == "Exec" && exec_cmd.is_empty() {
                exec_cmd = val.to_string();
            }
        }
    }
    (categories, exec_cmd)
}

fn find_desktop_file(meta: &AppLaunchMeta<'_>, norm_id: &str) -> Option<PathBuf> {
    if !meta.desktop_file.is_empty() {
        let p = Path::new(meta.desktop_file);
        if p.is_file() {
            return Some(p.to_path_buf());
        }
    }
    if norm_id.is_empty() {
        return None;
    }
    let home = std::env::var_os("HOME").map(PathBuf::from);
    let mut dirs = Vec::new();
    if let Some(h) = home {
        dirs.push(h.join(".local/share/applications"));
    }
    dirs.push(PathBuf::from("/usr/share/applications"));
    dirs.push(PathBuf::from("/var/lib/flatpak/exports/share/applications"));
    dirs.push(PathBuf::from("/var/lib/snapd/desktop/applications"));

    let candidates = [
        format!("{norm_id}.desktop"),
        format!("{}.desktop", meta.app_id.trim().trim_end_matches(".desktop")),
    ];
    for dir in dirs {
        for name in &candidates {
            let full = dir.join(name);
            if full.is_file() {
                return Some(full);
            }
        }
    }
    None
}

/// Manages loading, resolving, and atomically saving `input_profiles.json`.
pub struct InputProfileStore {
    path: PathBuf,
    data: InputProfilesFile,
}

impl InputProfileStore {
    /// Default path: `$XDG_CONFIG_HOME/aetheris/input_profiles.json`
    /// or `$HOME/.config/aetheris/input_profiles.json`.
    pub fn default_path() -> PathBuf {
        if let Ok(xdg) = std::env::var("XDG_CONFIG_HOME")
            && !xdg.trim().is_empty()
        {
            return PathBuf::from(xdg).join("aetheris/input_profiles.json");
        }
        if let Ok(home) = std::env::var("HOME")
            && !home.trim().is_empty()
        {
            return PathBuf::from(home).join(".config/aetheris/input_profiles.json");
        }
        PathBuf::from("/tmp/aetheris/input_profiles.json")
    }

    pub fn load(path: PathBuf) -> Self {
        let data = fs::read_to_string(&path)
            .ok()
            .and_then(|text| parse_profiles_json(&text))
            .unwrap_or_default();
        Self { path, data }
    }

    pub fn load_default() -> Self {
        Self::load(Self::default_path())
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn profiles(&self) -> &BTreeMap<String, InputProfileEntry> {
        &self.data.profiles
    }

    pub fn custom_whitelist(&self) -> &[String] {
        &self.data.custom_gamepad_whitelist
    }

    /// Re-reads the JSON file from disk so external/manual edits take effect immediately.
    pub fn reload(&mut self) {
        if let Ok(text) = fs::read_to_string(&self.path)
            && let Some(parsed) = parse_profiles_json(&text)
        {
            self.data = parsed;
        }
    }

    pub fn get_mode(&self, app_id: &str) -> Option<InputMode> {
        let norm = normalize_app_id(app_id);
        self.data.profiles.get(&norm).map(|e| e.mode)
    }

    pub fn set_mode(&mut self, app_id: &str, mode: InputMode) -> io::Result<()> {
        let norm = normalize_app_id(app_id);
        if norm.is_empty() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "app_id cannot be empty",
            ));
        }
        let now_epoch = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .ok()
            .map(|d| d.as_secs());
        let existing_back = self.data.profiles.get(&norm).and_then(|e| e.back_strategy);
        self.data.profiles.insert(
            norm,
            InputProfileEntry {
                mode,
                back_strategy: existing_back,
                updated_at_epoch: now_epoch,
            },
        );
        self.save()
    }

    /// Resolves the effective back-button mapping for an application.
    /// Explicit per-app `back_strategy` in `input_profiles.json` overrides heuristics.
    pub fn resolve_back_strategy(&self, meta: &AppLaunchMeta<'_>) -> BackStrategy {
        let norm_id = normalize_app_id(meta.app_id);
        if let Some(saved) = self
            .data
            .profiles
            .get(&norm_id)
            .and_then(|e| e.back_strategy)
        {
            return saved;
        }
        let mut categories = meta.categories.to_string();
        let mut exec_cmd = meta.exec_cmd.to_string();
        if (categories.is_empty() || exec_cmd.is_empty())
            && let Some(df) = find_desktop_file(meta, &norm_id)
        {
            let (df_cats, df_exec) = read_desktop_fields(&df);
            if categories.is_empty() {
                categories = df_cats;
            }
            if exec_cmd.is_empty() {
                exec_cmd = df_exec;
            }
        }
        classify_back_strategy(&norm_id, &categories, &exec_cmd)
    }

    pub fn save(&self) -> io::Result<()> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent)?;
        }
        let mut json = serde_json::to_string_pretty(&self.data)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        json.push('\n');

        let tmp = self.path.with_extension("json.tmp");
        fs::write(&tmp, json)?;
        fs::rename(&tmp, &self.path)?;
        Ok(())
    }

    fn matches_whitelist(&self, norm_id: &str, exec_name: &str) -> Option<&'static str> {
        let matches = |entry: &str| {
            let e = normalize_app_id(entry);
            !e.is_empty() && (e == norm_id || (!exec_name.is_empty() && e == exec_name))
        };
        if BUILTIN_GAMEPAD_WHITELIST.iter().any(|w| matches(w)) {
            return Some("builtin_whitelist");
        }
        if self
            .data
            .custom_gamepad_whitelist
            .iter()
            .any(|w| matches(w))
        {
            return Some("custom_whitelist");
        }
        if let Ok(env_list) = std::env::var("AETHERIS_GAMEPAD_WHITELIST")
            && env_list.split(',').any(matches)
        {
            return Some("env_whitelist");
        }
        None
    }

    /// Evaluates whether an app supports native gamepad input.
    pub fn detect_native_gamepad(&self, meta: &AppLaunchMeta<'_>) -> (bool, &'static str) {
        let norm_id = normalize_app_id(meta.app_id);

        let mut categories = meta.categories.to_string();
        let mut exec_cmd = meta.exec_cmd.to_string();
        if (categories.is_empty() || exec_cmd.is_empty())
            && let Some(df) = find_desktop_file(meta, &norm_id)
        {
            let (df_cats, df_exec) = read_desktop_fields(&df);
            if categories.is_empty() {
                categories = df_cats;
            }
            if exec_cmd.is_empty() {
                exec_cmd = df_exec;
            }
        }

        let filled = AppLaunchMeta {
            app_id: meta.app_id,
            desktop_file: meta.desktop_file,
            categories: &categories,
            exec_cmd: &exec_cmd,
        };
        let exe = exec_stem(&exec_cmd);

        if is_steam_app(&filled, &norm_id) {
            return (true, "steam");
        }
        if has_game_category(&categories) {
            return (true, "desktop_category_game");
        }
        if let Some(reason) = self.matches_whitelist(&norm_id, &exe) {
            return (true, reason);
        }
        (false, "default_pointer")
    }

    /// Full launch routing decision following the Aetheris specification:
    /// 1. Saved record in `input_profiles.json` -> apply directly, no prompt.
    /// 2. No record + native gamepad detected -> prompt user on first launch.
    /// 3. No record + non-gamepad app -> default to `pointer`, no prompt.
    pub fn resolve_launch(&self, meta: &AppLaunchMeta<'_>) -> LaunchDecision {
        let norm_id = normalize_app_id(meta.app_id);
        let (is_native_gamepad, detect_reason) = self.detect_native_gamepad(meta);
        let back_strategy = self.resolve_back_strategy(meta);

        if let Some(saved) = self.data.profiles.get(&norm_id) {
            return LaunchDecision {
                app_id: norm_id,
                mode: saved.mode,
                back_strategy,
                prompt_required: false,
                is_saved: true,
                is_native_gamepad,
                reason: "saved_profile".to_string(),
            };
        }

        if is_native_gamepad {
            return LaunchDecision {
                app_id: norm_id,
                mode: InputMode::Passthrough,
                back_strategy,
                prompt_required: true,
                is_saved: false,
                is_native_gamepad: true,
                reason: detect_reason.to_string(),
            };
        }

        LaunchDecision {
            app_id: norm_id,
            mode: InputMode::Pointer,
            back_strategy,
            prompt_required: false,
            is_saved: false,
            is_native_gamepad: false,
            reason: "default_pointer".to_string(),
        }
    }
}

/// Accepts both structured `{ version, profiles: { id: { mode } }, custom_gamepad_whitelist }`
/// and flat `{ id: "pointer" }` manual maps.
fn parse_profiles_json(text: &str) -> Option<InputProfilesFile> {
    if let Ok(parsed) = serde_json::from_str::<InputProfilesFile>(text)
        && (!parsed.profiles.is_empty()
            || !parsed.custom_gamepad_whitelist.is_empty()
            || text.contains("\"profiles\""))
    {
        return Some(parsed);
    }
    if let Ok(flat) = serde_json::from_str::<BTreeMap<String, String>>(text) {
        let mut out = InputProfilesFile::default();
        for (k, v) in flat {
            if let Some(mode) = InputMode::parse(&v) {
                out.profiles.insert(
                    normalize_app_id(&k),
                    InputProfileEntry {
                        mode,
                        back_strategy: None,
                        updated_at_epoch: None,
                    },
                );
            }
        }
        return Some(out);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_store(name: &str) -> InputProfileStore {
        let path = std::env::temp_dir().join(format!(
            "aetheris-input-profile-test-{}-{}.json",
            std::process::id(),
            name
        ));
        let _ = fs::remove_file(&path);
        InputProfileStore::load(path)
    }

    #[test]
    fn non_gamepad_app_defaults_to_pointer_without_prompt() {
        let store = temp_store("default-pointer");
        let decision = store.resolve_launch(&AppLaunchMeta {
            app_id: "firefox.desktop",
            desktop_file: "",
            categories: "Network;WebBrowser;",
            exec_cmd: "firefox %u",
        });
        assert_eq!(decision.app_id, "firefox");
        assert_eq!(decision.mode, InputMode::Pointer);
        assert!(!decision.prompt_required);
        assert!(!decision.is_saved);
        assert!(!decision.is_native_gamepad);
    }

    #[test]
    fn game_category_and_whitelist_trigger_first_launch_prompt() {
        let store = temp_store("game-prompt");
        let by_cat = store.resolve_launch(&AppLaunchMeta {
            app_id: "my-indie-app.desktop",
            desktop_file: "",
            categories: "Application;Game;",
            exec_cmd: "my-indie-app",
        });
        assert!(by_cat.prompt_required);
        assert!(by_cat.is_native_gamepad);
        assert_eq!(by_cat.reason, "desktop_category_game");

        let by_wl = store.resolve_launch(&AppLaunchMeta {
            app_id: "org.libretro.RetroArch",
            desktop_file: "",
            categories: "",
            exec_cmd: "",
        });
        assert!(by_wl.prompt_required);
        assert!(by_wl.is_native_gamepad);
        assert_eq!(by_wl.reason, "builtin_whitelist");

        let by_steam = store.resolve_launch(&AppLaunchMeta {
            app_id: "steam_app_12345",
            desktop_file: "",
            categories: "",
            exec_cmd: "steam steam://rungameid/12345",
        });
        assert!(by_steam.prompt_required);
        assert!(by_steam.is_native_gamepad);
        assert_eq!(by_steam.reason, "steam");
    }

    #[test]
    fn saved_profile_persists_and_suppresses_prompt() {
        let mut store = temp_store("persist");
        store.set_mode("RetroArch.desktop", InputMode::Pointer).unwrap();
        let reloaded = InputProfileStore::load(store.path().to_path_buf());
        let decision = reloaded.resolve_launch(&AppLaunchMeta {
            app_id: "retroarch",
            desktop_file: "",
            categories: "Game;",
            exec_cmd: "retroarch",
        });
        assert!(!decision.prompt_required);
        assert!(decision.is_saved);
        assert_eq!(decision.mode, InputMode::Pointer);
        let _ = fs::remove_file(store.path());
    }

    #[test]
    fn flat_manual_json_is_accepted() {
        let parsed = parse_profiles_json(r#"{"firefox":"pointer","kodi":"passthrough"}"#).unwrap();
        assert_eq!(parsed.profiles["firefox"].mode, InputMode::Pointer);
        assert_eq!(parsed.profiles["kodi"].mode, InputMode::Passthrough);
    }

    #[test]
    fn back_strategy_classifies_browsers_nav_apps_and_general_apps() {
        assert_eq!(
            classify_back_strategy("firefox", "", ""),
            BackStrategy::AltLeft
        );
        assert_eq!(
            classify_back_strategy("org.chromium.Chromium", "", ""),
            BackStrategy::AltLeft
        );
        assert_eq!(
            classify_back_strategy("custom-app", "Network;WebBrowser;", "myweb %u"),
            BackStrategy::AltLeft
        );
        assert_eq!(
            classify_back_strategy("pcmanfm-qt", "", ""),
            BackStrategy::AltLeft
        );
        assert_eq!(
            classify_back_strategy("thunar", "System;FileManager;", "thunar"),
            BackStrategy::AltLeft
        );
        assert_eq!(
            classify_back_strategy("mpv", "AudioVideo;Player;", "mpv"),
            BackStrategy::Escape
        );
        assert_eq!(
            classify_back_strategy("foot", "System;TerminalEmulator;", "foot"),
            BackStrategy::Escape
        );
    }

    #[test]
    fn back_strategy_override_in_profile_takes_precedence() {
        let json = r#"{
            "version": 1,
            "profiles": {
                "firefox": { "mode": "pointer", "back_strategy": "xf86_back" },
                "custom-reader": { "mode": "pointer", "back_strategy": "alt_left" }
            }
        }"#;
        let path = std::env::temp_dir().join(format!(
            "aetheris-back-strategy-test-{}.json",
            std::process::id()
        ));
        fs::write(&path, json).unwrap();
        let store = InputProfileStore::load(path.clone());
        assert_eq!(
            store.resolve_back_strategy(&AppLaunchMeta {
                app_id: "firefox",
                desktop_file: "",
                categories: "WebBrowser;",
                exec_cmd: "firefox",
            }),
            BackStrategy::Xf86Back
        );
        assert_eq!(
            store.resolve_back_strategy(&AppLaunchMeta {
                app_id: "custom-reader",
                desktop_file: "",
                categories: "",
                exec_cmd: "",
            }),
            BackStrategy::AltLeft
        );
        let _ = fs::remove_file(path);
    }
}
