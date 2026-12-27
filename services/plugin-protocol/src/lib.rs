//! Aetheris public plugin protocol & compatibility layer.
//!
//! Pure Rust, Qt/QML/C++-free wire protocol, manifest schema, extension points,
//! and unidirectional iOS-style API compatibility policy.
use semver::{Version, VersionReq};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const PROTOCOL_NAME: &str = "aetheris-plugin";

/// Current single evolving compatibility layer API version.
pub const HOST_API_VERSION: u32 = 2;

/// Lowest plugin `min_api_version` still supported by the compatibility layer.
/// Plugins below this floor are rejected as deprecated and unsupported.
pub const MIN_SUPPORTED_API_VERSION: u32 = 1;

/// Backward-compatible alias for the current host API version.
pub const API_VERSION: u32 = HOST_API_VERSION;

pub const MIN_SHELL_VERSION: &str = "0.10.0";
pub const MAX_FRAME_BYTES: usize = 1024 * 1024;
pub const ARCHIVE_EXTENSION: &str = "aethplug";
pub const MAX_ARCHIVE_BYTES: u64 = 64 * 1024 * 1024;
pub const MAX_EXTRACTED_BYTES: u64 = 256 * 1024 * 1024;
pub const MAX_PLUGIN_FILE_BYTES: u64 = 128 * 1024 * 1024;
pub const MAX_ARCHIVE_ENTRIES: usize = 2048;

pub const DEPRECATION_POLICY_NOTE: &str = "Aetheris maintains one evolving compatibility layer (no frozen legacy loaders). Plugins with min_api_version > host_api_version are blocked; plugins within [min_supported_api_version, host_api_version] run in compatibility mode with features gated by target_api_version; plugins below min_supported_api_version are rejected as deprecated.";

/// v2 host feature identifiers gated by `target_api_version`.
pub const FEATURE_V2_STRUCTURED_METRICS: &str = "host.v2.metrics";
pub const FEATURE_V2_ENTRYPOINT_DISPATCH: &str = "host.v2.entrypoint_dispatch";
pub const FEATURE_V2_TOPBAR_MENU: &str = "host.v2.topbar_menu";
pub const FEATURE_V2_ADVANCED_SCHEMA: &str = "host.v2.advanced_schema";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Lifecycle {
    Installed,
    Disabled,
    Starting,
    Running,
    Stopping,
    Stopped,
    Failed,
}

/// Complete plugin host lifecycle state machine exposed to UI/CLI/IPC.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PluginLifecycleState {
    NotInstalled,
    PreflightFailed,
    InstalledDisabled,
    Enabled,
    LegacyApi,
    PendingRestart,
    DeprecatedApiUnsupported,
    Error,
    Uninstalling,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CompatibilityStatus {
    Compatible,
    LegacyApi,
    HostApiTooOld,
    DeprecatedApiUnsupported,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ApiCompatibility {
    pub status: CompatibilityStatus,
    pub allowed: bool,
    pub host_api_version: u32,
    pub min_supported_api_version: u32,
    pub plugin_min_api_version: u32,
    pub plugin_target_api_version: u32,
    pub effective_api_version: u32,
    pub code: String,
    pub reason: String,
    #[serde(default)]
    pub gated_features: Vec<String>,
}

/// Evaluate unidirectional iOS-style API compatibility against the single host layer.
pub fn evaluate_api_compatibility(
    plugin_name: &str,
    min_api_version: u32,
    target_api_version: u32,
) -> ApiCompatibility {
    if min_api_version > HOST_API_VERSION {
        return ApiCompatibility {
            status: CompatibilityStatus::HostApiTooOld,
            allowed: false,
            host_api_version: HOST_API_VERSION,
            min_supported_api_version: MIN_SUPPORTED_API_VERSION,
            plugin_min_api_version: min_api_version,
            plugin_target_api_version: target_api_version,
            effective_api_version: 0,
            code: "host_api_too_old".into(),
            reason: format!(
                "当前系统兼容层版本为 v{HOST_API_VERSION}，插件「{plugin_name}」最低要求 v{min_api_version}，请先更新系统后再安装或启用。"
            ),
            gated_features: vec![],
        };
    }
    if min_api_version < MIN_SUPPORTED_API_VERSION {
        return ApiCompatibility {
            status: CompatibilityStatus::DeprecatedApiUnsupported,
            allowed: false,
            host_api_version: HOST_API_VERSION,
            min_supported_api_version: MIN_SUPPORTED_API_VERSION,
            plugin_min_api_version: min_api_version,
            plugin_target_api_version: target_api_version,
            effective_api_version: 0,
            code: "deprecated_api_unsupported".into(),
            reason: format!(
                "插件「{plugin_name}」要求的最低兼容层版本 v{min_api_version} 低于当前支持下限 v{MIN_SUPPORTED_API_VERSION}，接口过旧已停止支持，请更新插件。"
            ),
            gated_features: vec![],
        };
    }

    let effective_api_version = target_api_version.min(HOST_API_VERSION);
    if effective_api_version < HOST_API_VERSION {
        let gated = vec![
            FEATURE_V2_STRUCTURED_METRICS.into(),
            FEATURE_V2_ENTRYPOINT_DISPATCH.into(),
            FEATURE_V2_TOPBAR_MENU.into(),
            FEATURE_V2_ADVANCED_SCHEMA.into(),
        ];
        return ApiCompatibility {
            status: CompatibilityStatus::LegacyApi,
            allowed: true,
            host_api_version: HOST_API_VERSION,
            min_supported_api_version: MIN_SUPPORTED_API_VERSION,
            plugin_min_api_version: min_api_version,
            plugin_target_api_version: target_api_version,
            effective_api_version,
            code: "legacy_api".into(),
            reason: format!(
                "插件「{plugin_name}」目标接口为 v{target_api_version}（当前宿主为 v{HOST_API_VERSION}），已以旧版兼容模式运行，暂不支持 v{HOST_API_VERSION} 新增扩展点与设置控件。"
            ),
            gated_features: gated,
        };
    }

    ApiCompatibility {
        status: CompatibilityStatus::Compatible,
        allowed: true,
        host_api_version: HOST_API_VERSION,
        min_supported_api_version: MIN_SUPPORTED_API_VERSION,
        plugin_min_api_version: min_api_version,
        plugin_target_api_version: target_api_version,
        effective_api_version,
        code: "compatible".into(),
        reason: format!(
            "兼容当前宿主接口 v{HOST_API_VERSION}（最低要求 v{min_api_version}，目标 v{target_api_version}）。"
        ),
        gated_features: vec![],
    }
}

/// Check whether a feature requiring `required_api` is unlocked for `effective_api`.
pub fn feature_allowed(effective_api: u32, required_api: u32) -> bool {
    effective_api >= required_api && required_api <= HOST_API_VERSION
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Permission {
    EventsSubscribe,
    EventsPublish,
    ConfigRead,
    StateReadWrite,
    LogWrite,
    NetworkClient,
    FilesRead,
    FilesWrite,
    ProcessSpawn,
}

impl Permission {
    pub fn requires_confirmation(self) -> bool {
        !matches!(
            self,
            Self::EventsSubscribe | Self::ConfigRead | Self::LogWrite
        )
    }
}

/// Declarative Fabric-style extension point categories.
/// Completely framework-agnostic: no QML component names, Qt types, or qrc paths.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EntrypointKind {
    HomeEntry,
    MediaSource,
    StorageProvider,
    AccountProvider,
    SettingsEntry,
    TopbarMenuItem,
    BackgroundService,
    VideoAction,
    VideoSubtitleProvider,
    VideoDecoderProvider,
    ImageViewerAction,
    BrowserMenuAction,
    BrowserStartWidget,
    BrowserSearchProvider,
    FileContextAction,
    TerminalCommandProvider,
    SettingsCategory,
    ImeDictionaryProvider,
    ImeThemeProvider,
}

impl EntrypointKind {
    pub fn required_host_api(self) -> u32 {
        match self {
            Self::TopbarMenuItem
            | Self::VideoAction
            | Self::VideoSubtitleProvider
            | Self::VideoDecoderProvider
            | Self::ImageViewerAction
            | Self::BrowserMenuAction
            | Self::BrowserStartWidget
            | Self::BrowserSearchProvider
            | Self::FileContextAction
            | Self::TerminalCommandProvider
            | Self::SettingsCategory
            | Self::ImeDictionaryProvider
            | Self::ImeThemeProvider => 2,
            _ => 1,
        }
    }
}

fn default_one_u32() -> u32 {
    1
}

fn default_entrypoint_action() -> String {
    "describe".into()
}

fn default_min_shell() -> Version {
    Version::parse(MIN_SHELL_VERSION).expect("valid MIN_SHELL_VERSION")
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct EntrypointDecl {
    pub id: String,
    pub kind: EntrypointKind,
    pub label: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub icon: Option<String>,
    #[serde(default = "default_entrypoint_action")]
    pub action: String,
    #[serde(default = "default_one_u32")]
    pub min_api_version: u32,
    #[serde(default)]
    pub metadata: BTreeMap<String, serde_json::Value>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SettingType {
    Boolean,
    Integer,
    Number,
    String,
    Select,
    Path,
}

impl SettingType {
    pub fn required_host_api(self) -> u32 {
        match self {
            Self::Path => 2,
            _ => 1,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PathKind {
    File,
    Directory,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct SettingOption {
    pub value: serde_json::Value,
    pub label: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct SettingField {
    pub key: String,
    #[serde(rename = "type")]
    pub field_type: SettingType,
    #[serde(default)]
    pub label: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub default: Option<serde_json::Value>,
    #[serde(default)]
    pub min: Option<f64>,
    #[serde(default)]
    pub max: Option<f64>,
    #[serde(default)]
    pub step: Option<f64>,
    #[serde(default)]
    pub min_len: Option<usize>,
    #[serde(default)]
    pub max_len: Option<usize>,
    #[serde(default)]
    pub options: Vec<SettingOption>,
    #[serde(default)]
    pub path_kind: Option<PathKind>,
    #[serde(default)]
    pub required: bool,
    #[serde(default = "default_one_u32")]
    pub min_api_version: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct SettingFieldBody {
    #[serde(rename = "type")]
    pub field_type: SettingType,
    #[serde(default)]
    pub label: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub default: Option<serde_json::Value>,
    #[serde(default)]
    pub min: Option<f64>,
    #[serde(default)]
    pub max: Option<f64>,
    #[serde(default)]
    pub step: Option<f64>,
    #[serde(default)]
    pub min_len: Option<usize>,
    #[serde(default)]
    pub max_len: Option<usize>,
    #[serde(default)]
    pub options: Vec<SettingOption>,
    #[serde(default)]
    pub path_kind: Option<PathKind>,
    #[serde(default)]
    pub required: bool,
    #[serde(default = "default_one_u32")]
    pub min_api_version: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(untagged)]
pub enum SettingsSchemaDecl {
    List(Vec<SettingField>),
    Map(BTreeMap<String, SettingFieldBody>),
}

impl Default for SettingsSchemaDecl {
    fn default() -> Self {
        Self::Map(BTreeMap::new())
    }
}

impl SettingsSchemaDecl {
    pub fn fields(&self) -> Vec<SettingField> {
        match self {
            Self::List(items) => items.clone(),
            Self::Map(map) => map
                .iter()
                .map(|(key, body)| SettingField {
                    key: key.clone(),
                    field_type: body.field_type,
                    label: body.label.clone(),
                    description: body.description.clone(),
                    default: body.default.clone(),
                    min: body.min,
                    max: body.max,
                    step: body.step,
                    min_len: body.min_len,
                    max_len: body.max_len,
                    options: body.options.clone(),
                    path_kind: body.path_kind,
                    required: body.required,
                    min_api_version: body.min_api_version,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct ChecksumInfo {
    pub algorithm: String,
    #[serde(default)]
    pub executable_sha256: Option<String>,
    #[serde(default)]
    pub files: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Manifest {
    pub manifest_version: u32,
    pub id: String,
    pub name: String,
    pub version: Version,
    pub description: String,
    pub author: String,
    #[serde(default)]
    pub license: Option<String>,
    #[serde(default)]
    pub icon: Option<String>,
    /// Minimum host compatibility API version required to install and run.
    #[serde(default)]
    pub min_api_version: Option<u32>,
    /// Compatibility API version this plugin was compiled/adapted against (controls new feature gating).
    #[serde(default)]
    pub target_api_version: Option<u32>,
    /// Legacy 0.10 field mapped cleanly to `min_api_version` & `target_api_version` when omitted.
    #[serde(default)]
    pub api_version: Option<u32>,
    #[serde(default = "default_min_shell")]
    pub min_shell_version: Version,
    pub executable: String,
    #[serde(default)]
    pub entrypoint: Option<String>,
    #[serde(default)]
    pub entrypoints: Vec<EntrypointDecl>,
    #[serde(default)]
    pub permissions: Vec<Permission>,
    #[serde(default)]
    pub capabilities: Vec<String>,
    #[serde(default, alias = "dependencies")]
    pub depends: BTreeMap<String, VersionReq>,
    #[serde(default)]
    pub optional_depends: BTreeMap<String, VersionReq>,
    #[serde(default)]
    pub conflicts: BTreeMap<String, VersionReq>,
    #[serde(default, alias = "config_schema")]
    pub settings_schema: SettingsSchemaDecl,
    #[serde(default)]
    pub checksum: Option<ChecksumInfo>,
    #[serde(default)]
    pub default_enabled: bool,
    #[serde(default)]
    pub source: Option<String>,
    #[serde(default)]
    pub signature: Option<Signature>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Signature {
    pub algorithm: String,
    pub public_key: String,
    pub digest: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PluginErrorRecord {
    pub code: String,
    pub message: String,
    pub timestamp_unix: u64,
    pub recoverable: bool,
}

const FORBIDDEN_FRONTEND_TOKENS: &[&str] = &[
    "qrc:/",
    ".qml",
    "qvariant",
    "qobject",
    "qtquick",
    "qt.signal",
    "q_signal",
    "qmlcomponent",
];

fn contains_forbidden_frontend_token(value: &str) -> Option<&'static str> {
    let lower = value.to_ascii_lowercase();
    FORBIDDEN_FRONTEND_TOKENS
        .iter()
        .copied()
        .find(|token| lower.contains(token))
}

pub fn valid_plugin_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 64
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

fn valid_sha256_hex(s: &str) -> bool {
    s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit())
}

impl Manifest {
    pub fn resolved_min_api(&self) -> Result<u32> {
        self.min_api_version.or(self.api_version).ok_or_else(|| {
            Error::Manifest("missing min_api_version (or legacy api_version)".into())
        })
    }

    pub fn resolved_target_api(&self) -> Result<u32> {
        let min_api = self.resolved_min_api()?;
        Ok(self
            .target_api_version
            .or(self.api_version)
            .unwrap_or(min_api))
    }

    pub fn compatibility(&self) -> Result<ApiCompatibility> {
        let min_api = self.resolved_min_api()?;
        let target_api = self.resolved_target_api()?;
        Ok(evaluate_api_compatibility(&self.name, min_api, target_api))
    }

    /// Structural and security validation (independent of host API version window).
    pub fn validate_structure(&self) -> Result<()> {
        if self.manifest_version != 1 {
            return Err(Error::Manifest("manifest_version must be 1".into()));
        }
        if !valid_plugin_id(&self.id) {
            return Err(Error::Manifest(
                "id must be 1..=64 ASCII letters, digits, '-' or '_'".into(),
            ));
        }
        if self.name.trim().is_empty() || self.author.trim().is_empty() {
            return Err(Error::Manifest("name and author must not be empty".into()));
        }
        let min_api = self.resolved_min_api()?;
        let target_api = self.resolved_target_api()?;
        if target_api < min_api {
            return Err(Error::Manifest(format!(
                "target_api_version ({target_api}) cannot be lower than min_api_version ({min_api})"
            )));
        }
        if self.min_shell_version > Version::parse(MIN_SHELL_VERSION).unwrap() {
            return Err(Error::Protocol(format!(
                "requires Shell >= {}",
                self.min_shell_version
            )));
        }
        if self.executable.is_empty()
            || self.executable.starts_with('/')
            || self.executable.contains('\\')
            || self.executable.split('/').any(|p| p == "..")
        {
            return Err(Error::Manifest(
                "executable must be a relative path inside the plugin".into(),
            ));
        }
        if let Some(icon) = &self.icon {
            if let Some(tok) = contains_forbidden_frontend_token(icon) {
                return Err(Error::Manifest(format!(
                    "icon must be framework-agnostic (forbidden token: {tok})"
                )));
            }
            if icon.starts_with('/') || icon.split('/').any(|p| p == "..") {
                return Err(Error::Manifest("icon path cannot escape plugin root".into()));
            }
        }
        let mut permissions = self.permissions.clone();
        permissions.sort();
        permissions.dedup();
        if permissions.len() != self.permissions.len() {
            return Err(Error::Manifest("duplicate permissions".into()));
        }
        let mut seen_ep = std::collections::BTreeSet::new();
        for ep in &self.entrypoints {
            if !valid_plugin_id(&ep.id) {
                return Err(Error::Manifest(format!(
                    "invalid entrypoint id '{}'",
                    ep.id
                )));
            }
            if !seen_ep.insert(&ep.id) {
                return Err(Error::Manifest(format!("duplicate entrypoint '{}'", ep.id)));
            }
            for text in [
                Some(ep.label.as_str()),
                ep.description.as_deref(),
                ep.icon.as_deref(),
                Some(ep.action.as_str()),
            ]
            .into_iter()
            .flatten()
            {
                if let Some(tok) = contains_forbidden_frontend_token(text) {
                    return Err(Error::Manifest(format!(
                        "entrypoint '{}' contains forbidden frontend token '{tok}'",
                        ep.id
                    )));
                }
            }
            if let Ok(meta_json) = serde_json::to_string(&ep.metadata)
                && let Some(tok) = contains_forbidden_frontend_token(&meta_json)
            {
                return Err(Error::Manifest(format!(
                    "entrypoint '{}' metadata contains forbidden frontend token '{tok}'",
                    ep.id
                )));
            }
        }
        for (dep_id, _) in self
            .depends
            .iter()
            .chain(self.optional_depends.iter())
            .chain(self.conflicts.iter())
        {
            if !valid_plugin_id(dep_id) {
                return Err(Error::Manifest(format!(
                    "invalid dependency/conflict plugin id '{dep_id}'"
                )));
            }
            if dep_id == &self.id {
                return Err(Error::Manifest(format!(
                    "plugin '{}' cannot depend on or conflict with itself",
                    self.id
                )));
            }
        }
        let mut seen_keys = std::collections::BTreeSet::new();
        for field in self.settings_schema.fields() {
            if !valid_plugin_id(&field.key) {
                return Err(Error::Manifest(format!(
                    "invalid settings_schema key '{}'",
                    field.key
                )));
            }
            if !seen_keys.insert(field.key.clone()) {
                return Err(Error::Manifest(format!(
                    "duplicate settings_schema key '{}'",
                    field.key
                )));
            }
            for text in [
                Some(field.key.as_str()),
                field.label.as_deref(),
                field.description.as_deref(),
            ]
            .into_iter()
            .flatten()
            {
                if let Some(tok) = contains_forbidden_frontend_token(text) {
                    return Err(Error::Manifest(format!(
                        "settings_schema '{}' contains forbidden frontend token '{tok}'",
                        field.key
                    )));
                }
            }
            if matches!(field.field_type, SettingType::Select) && field.options.is_empty() {
                return Err(Error::Manifest(format!(
                    "select setting '{}' must define at least one option",
                    field.key
                )));
            }
            if let (Some(min), Some(max)) = (field.min, field.max)
                && min > max
            {
                return Err(Error::Manifest(format!(
                    "setting '{}' has min > max",
                    field.key
                )));
            }
        }
        if let Some(chk) = &self.checksum {
            if chk.algorithm != "sha256" {
                return Err(Error::Manifest("checksum algorithm must be sha256".into()));
            }
            if let Some(exe_hash) = &chk.executable_sha256
                && !valid_sha256_hex(exe_hash)
            {
                return Err(Error::Manifest("invalid executable_sha256 hex".into()));
            }
            for (rel, hash) in &chk.files {
                if rel.starts_with('/')
                    || rel.split('/').any(|p| p == "..")
                    || !valid_sha256_hex(hash)
                {
                    return Err(Error::Manifest(format!(
                        "invalid checksum entry for '{rel}'"
                    )));
                }
            }
        }
        if let Some(sig) = &self.signature
            && (sig.algorithm != "ed25519" || sig.public_key.is_empty() || sig.digest.is_empty())
        {
            return Err(Error::Manifest(
                "unsupported or incomplete signature declaration".into(),
            ));
        }
        Ok(())
    }

    pub fn validate(&self) -> Result<()> {
        self.validate_structure()?;
        let compat = self.compatibility()?;
        if !compat.allowed {
            return Err(Error::Protocol(compat.reason));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum Request {
    Initialize {
        plugin: String,
        version: Version,
        api_version: u32,
        #[serde(default)]
        min_api_version: Option<u32>,
        #[serde(default)]
        target_api_version: Option<u32>,
    },
    Register {
        capabilities: Vec<String>,
    },
    Shutdown,
    Ping,
    GetConfig,
    GetState,
    SetState {
        value: toml::Value,
    },
    Subscribe {
        topics: Vec<String>,
    },
    Unsubscribe {
        topics: Vec<String>,
    },
    Publish {
        topic: String,
        payload: serde_json::Value,
    },
    Log {
        level: LogLevel,
        message: String,
    },
    /// Host v2 gated feature call. Rejected with `api_feature_gated` for v1 target plugins.
    HostFeatureV2 {
        feature: String,
        #[serde(default)]
        payload: serde_json::Value,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum Response {
    Initialize {
        protocol: String,
        api_version: u32,
        #[serde(default = "default_host_api")]
        host_api_version: u32,
        #[serde(default = "default_one_u32")]
        min_supported_api_version: u32,
        #[serde(default = "default_compat_label")]
        compatibility: String,
        shell_version: Version,
        lifecycle: Lifecycle,
    },
    Register {
        accepted: bool,
    },
    Shutdown,
    Pong,
    Config {
        value: toml::Value,
    },
    State {
        value: toml::Value,
    },
    SetState,
    Subscribe,
    Unsubscribe,
    Publish {
        delivered: bool,
    },
    Log {
        accepted: bool,
    },
    HostFeatureV2 {
        feature: String,
        data: serde_json::Value,
    },
}

fn default_host_api() -> u32 {
    HOST_API_VERSION
}

fn default_compat_label() -> String {
    "compatible".into()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum Notification {
    Event {
        topic: String,
        payload: serde_json::Value,
    },
    Stopping {
        reason: String,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged)]
pub enum Frame {
    Request(Request),
    Response(Response),
    Notification(Notification),
    Error { id: u64, error: ErrorBody },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ErrorBody {
    pub code: String,
    pub message: String,
    pub retryable: bool,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LogLevel {
    Debug,
    Info,
    Warn,
    Error,
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("I/O: {0}")]
    Io(#[from] std::io::Error),
    #[error("JSON: {0}")]
    Json(#[from] serde_json::Error),
    #[error("protocol: {0}")]
    Protocol(String),
    #[error("manifest: {0}")]
    Manifest(String),
    #[error("permission denied: {0}")]
    Permission(String),
    #[error("plugin error {code}: {message}")]
    Remote {
        code: String,
        message: String,
        retryable: bool,
    },
}

pub type Id = u64;
pub type Result<T> = std::result::Result<T, Error>;

#[cfg(test)]
mod tests {
    use super::*;

    fn modern_manifest() -> Manifest {
        toml::from_str(
            r#"
manifest_version = 1
id = "sample"
name = "Sample"
version = "1.2.3"
description = "test"
author = "Aetheris"
license = "GPL-3.0-or-later"
min_api_version = 2
target_api_version = 2
min_shell_version = "0.10.0"
executable = "bin/sample"
permissions = ["events_subscribe"]
capabilities = ["sample"]
default_enabled = false

[[entrypoints]]
id = "main_card"
kind = "home_entry"
label = "Sample Card"
icon = "apps"
action = "describe"
min_api_version = 2

[settings_schema.refresh_secs]
type = "integer"
label = "Refresh"
default = 30
min = 5
max = 120
"#,
        )
        .unwrap()
    }

    #[test]
    fn evaluates_ios_style_api_compatibility_and_gating() {
        let modern = evaluate_api_compatibility("Modern", 2, 2);
        assert_eq!(modern.status, CompatibilityStatus::Compatible);
        assert!(modern.allowed);
        assert_eq!(modern.effective_api_version, 2);
        assert!(modern.gated_features.is_empty());

        let legacy = evaluate_api_compatibility("Legacy", 1, 1);
        assert_eq!(legacy.status, CompatibilityStatus::LegacyApi);
        assert!(legacy.allowed);
        assert_eq!(legacy.effective_api_version, 1);
        assert!(legacy.gated_features.contains(&FEATURE_V2_TOPBAR_MENU.to_string()));

        let too_new = evaluate_api_compatibility("Future", 99, 99);
        assert_eq!(too_new.status, CompatibilityStatus::HostApiTooOld);
        assert!(!too_new.allowed);

        let too_old = evaluate_api_compatibility("Ancient", 0, 0);
        assert_eq!(too_old.status, CompatibilityStatus::DeprecatedApiUnsupported);
        assert!(!too_old.allowed);
    }

    #[test]
    fn rejects_incompatible_api_and_unsafe_executable() {
        let mut value = modern_manifest();
        value.min_api_version = Some(99);
        value.target_api_version = Some(99);
        assert!(matches!(value.validate(), Err(Error::Protocol(_))));

        let mut value = modern_manifest();
        value.executable = "../escape".into();
        assert!(matches!(value.validate(), Err(Error::Manifest(_))));
    }

    #[test]
    fn rejects_qt_or_qml_tokens_in_manifest() {
        let mut value = modern_manifest();
        value.icon = Some("qrc:/qml/Bad.qml".into());
        assert!(matches!(value.validate_structure(), Err(Error::Manifest(_))));

        let mut value = modern_manifest();
        value.entrypoints[0].label = "QVariant Bridge".into();
        assert!(matches!(value.validate_structure(), Err(Error::Manifest(_))));
    }

    #[test]
    fn supports_legacy_api_version_and_config_schema_mapping() {
        let legacy: Manifest = toml::from_str(
            r#"
manifest_version = 1
id = "legacy-one"
name = "Legacy One"
version = "0.10.0"
description = "legacy"
author = "Aetheris"
api_version = 1
min_shell_version = "0.10.0"
executable = "bin/legacy"

[config_schema]
greeting = { type = "string", default = "hi" }
"#,
        )
        .unwrap();
        legacy.validate().unwrap();
        assert_eq!(legacy.resolved_min_api().unwrap(), 1);
        assert_eq!(legacy.resolved_target_api().unwrap(), 1);
        assert_eq!(
            legacy.compatibility().unwrap().status,
            CompatibilityStatus::LegacyApi
        );
        assert_eq!(legacy.settings_schema.fields().len(), 1);
    }

    #[test]
    fn json_wire_format_is_language_independent() {
        let request = Request::Subscribe {
            topics: vec!["media.changed".into()],
        };
        let json = serde_json::to_string(&request).unwrap();
        assert!(json.contains("subscribe"));
        let decoded: Request = serde_json::from_str(&json).unwrap();
        assert!(matches!(decoded, Request::Subscribe { .. }));
        let event = Notification::Event {
            topic: "media.changed".into(),
            payload: serde_json::json!({"playing":true}),
        };
        let decoded: Notification =
            serde_json::from_str(&serde_json::to_string(&event).unwrap()).unwrap();
        assert!(matches!(decoded, Notification::Event { .. }));
    }

    #[test]
    fn module_extension_entrypoints_roundtrip_and_require_v2() {
        let cases = [
            (EntrypointKind::VideoAction, "\"video_action\""),
            (EntrypointKind::VideoSubtitleProvider, "\"video_subtitle_provider\""),
            (EntrypointKind::VideoDecoderProvider, "\"video_decoder_provider\""),
            (EntrypointKind::ImageViewerAction, "\"image_viewer_action\""),
            (EntrypointKind::BrowserMenuAction, "\"browser_menu_action\""),
            (EntrypointKind::BrowserStartWidget, "\"browser_start_widget\""),
            (EntrypointKind::BrowserSearchProvider, "\"browser_search_provider\""),
            (EntrypointKind::FileContextAction, "\"file_context_action\""),
            (EntrypointKind::TerminalCommandProvider, "\"terminal_command_provider\""),
            (EntrypointKind::SettingsCategory, "\"settings_category\""),
            (EntrypointKind::ImeDictionaryProvider, "\"ime_dictionary_provider\""),
            (EntrypointKind::ImeThemeProvider, "\"ime_theme_provider\""),
        ];
        for (kind, expected_json) in cases {
            let encoded = serde_json::to_string(&kind).unwrap();
            assert_eq!(encoded, expected_json);
            let decoded: EntrypointKind = serde_json::from_str(&encoded).unwrap();
            assert_eq!(decoded, kind);
            assert_eq!(kind.required_host_api(), 2);
        }
    }
}
