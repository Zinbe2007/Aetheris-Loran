use aetheris_plugin_protocol::{
    CompatibilityStatus, DEPRECATION_POLICY_NOTE, HOST_API_VERSION, MIN_SUPPORTED_API_VERSION,
    Manifest, Permission, PluginErrorRecord, PluginLifecycleState, valid_plugin_id,
};
use semver::Version;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub type BoxError = Box<dyn std::error::Error + Send + Sync>;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Config {
    #[serde(default = "default_plugins")]
    pub directory: PathBuf,
    #[serde(default = "default_runtime")]
    pub runtime_directory: PathBuf,
    #[serde(default)]
    pub catalog_file: Option<PathBuf>,
    #[serde(default)]
    pub default_permissions: Vec<Permission>,
    #[serde(default)]
    pub require_signature: bool,
    #[serde(default)]
    pub socket: Option<PathBuf>,
    #[serde(default = "default_timeout")]
    pub shutdown_timeout_secs: u64,
    #[serde(default = "default_delay")]
    pub restart_delay_secs: u64,
    #[serde(default = "default_restarts")]
    pub max_restarts: u32,
    #[serde(default = "default_invoke_timeout_ms")]
    pub invoke_timeout_ms: u64,
}

fn default_plugins() -> PathBuf {
    std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/share")
        })
        .join("aetheris/plugins")
}

fn default_runtime() -> PathBuf {
    std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join("aetheris/plugins")
}

fn default_timeout() -> u64 {
    5
}
fn default_delay() -> u64 {
    1
}
fn default_restarts() -> u32 {
    3
}
fn default_invoke_timeout_ms() -> u64 {
    3000
}

impl Default for Config {
    fn default() -> Self {
        Self {
            directory: default_plugins(),
            runtime_directory: default_runtime(),
            catalog_file: None,
            default_permissions: vec![],
            require_signature: false,
            socket: None,
            shutdown_timeout_secs: 5,
            restart_delay_secs: 1,
            max_restarts: 3,
            invoke_timeout_ms: 3000,
        }
    }
}

fn empty_toml() -> toml::Value {
    toml::Value::Table(Default::default())
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct HostGlobalState {
    #[serde(default)]
    pub safe_mode: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginState {
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub approved: bool,
    #[serde(default)]
    pub origin: Option<String>,
    #[serde(default)]
    pub granted: Vec<Permission>,
    #[serde(default = "empty_toml")]
    pub config: toml::Value,
    #[serde(default = "empty_toml")]
    pub data: toml::Value,
    #[serde(default)]
    pub restarts: u32,
    #[serde(default)]
    pub quarantined: bool,
    #[serde(default)]
    pub pending_restart: bool,
    #[serde(default)]
    pub last_error: Option<PluginErrorRecord>,
    #[serde(default)]
    pub archive_sha256: Option<String>,
    #[serde(default)]
    pub installed_version: Option<Version>,
}

impl Default for PluginState {
    fn default() -> Self {
        Self {
            enabled: false,
            approved: false,
            origin: None,
            granted: vec![],
            config: empty_toml(),
            data: empty_toml(),
            restarts: 0,
            quarantined: false,
            pending_restart: false,
            last_error: None,
            archive_sha256: None,
            installed_version: None,
        }
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
struct SectionedPackage {
    #[allow(dead_code)]
    name: Option<String>,
    #[allow(dead_code)]
    version: Option<String>,
    #[allow(dead_code)]
    schema: Option<u32>,
}

#[derive(Debug, Clone, Default, Deserialize)]
struct SectionedPlugins {
    directory: Option<PathBuf>,
    runtime_directory: Option<PathBuf>,
    catalog_file: Option<PathBuf>,
    default_permissions: Option<Vec<Permission>>,
    require_signature: Option<bool>,
    socket: Option<PathBuf>,
}

#[derive(Debug, Clone, Default, Deserialize)]
struct SectionedHost {
    shutdown_timeout_secs: Option<u64>,
    restart_delay_secs: Option<u64>,
    max_restarts: Option<u32>,
    invoke_timeout_ms: Option<u64>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct SectionedConfig {
    #[serde(default)]
    #[allow(dead_code)]
    package: Option<SectionedPackage>,
    #[serde(default)]
    plugins: SectionedPlugins,
    #[serde(default)]
    host: SectionedHost,
}

impl Config {
    pub fn load(path: &Path) -> Result<Self, BoxError> {
        if !path.exists() {
            return Ok(Self::default());
        }
        let raw = std::fs::read_to_string(path)?;
        if let Ok(flat) = toml::from_str::<Self>(&raw) {
            return Ok(flat);
        }
        let sectioned: SectionedConfig = toml::from_str(&raw)?;
        let mut cfg = Self::default();
        if let Some(dir) = sectioned.plugins.directory {
            cfg.directory = dir;
        }
        if let Some(rdir) = sectioned.plugins.runtime_directory {
            cfg.runtime_directory = rdir;
        }
        if let Some(cat) = sectioned.plugins.catalog_file {
            cfg.catalog_file = Some(cat);
        }
        if let Some(perms) = sectioned.plugins.default_permissions {
            cfg.default_permissions = perms;
        }
        if let Some(req) = sectioned.plugins.require_signature {
            cfg.require_signature = req;
        }
        if let Some(sock) = sectioned.plugins.socket {
            cfg.socket = Some(sock);
        }
        if let Some(v) = sectioned.host.shutdown_timeout_secs {
            cfg.shutdown_timeout_secs = v;
        }
        if let Some(v) = sectioned.host.restart_delay_secs {
            cfg.restart_delay_secs = v;
        }
        if let Some(v) = sectioned.host.max_restarts {
            cfg.max_restarts = v;
        }
        if let Some(v) = sectioned.host.invoke_timeout_ms {
            cfg.invoke_timeout_ms = v;
        }
        Ok(cfg)
    }

    pub fn install_dir(&self, id: &str) -> PathBuf {
        self.directory.join(id)
    }

    pub fn state_dir(&self) -> PathBuf {
        self.directory.join("state")
    }

    pub fn state_path(&self, id: &str) -> PathBuf {
        self.state_dir().join(format!("{id}.toml"))
    }

    pub fn host_state_path(&self) -> PathBuf {
        self.state_dir().join("_host.toml")
    }

    pub fn plugin_data_dir(&self, id: &str) -> PathBuf {
        self.state_dir().join(id)
    }

    pub fn socket_path(&self) -> PathBuf {
        self.socket
            .clone()
            .unwrap_or_else(|| self.runtime_directory.join("host.sock"))
    }

    pub fn validate(&self) -> Result<(), String> {
        if self.directory.is_absolute() && self.runtime_directory.is_absolute() {
            Ok(())
        } else {
            Err("plugin directories must be absolute".into())
        }
    }
}

pub fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub fn parse_manifest_str(raw: &str, is_json: bool) -> Result<Manifest, BoxError> {
    let manifest: Manifest = if is_json {
        serde_json::from_str(raw)?
    } else {
        toml::from_str(raw)?
    };
    manifest.validate_structure()?;
    Ok(manifest)
}

/// Read and structurally validate `manifest.toml` or `manifest.json` from a plugin dir.
/// Note: Compatibility against `HOST_API_VERSION` / `MIN_SUPPORTED_API_VERSION` is
/// evaluated separately so installed deprecated/incompatible plugins surface cleanly.
pub fn read_manifest_lenient(dir: &Path) -> Result<Manifest, BoxError> {
    let toml_path = dir.join("manifest.toml");
    if toml_path.is_file() {
        return parse_manifest_str(&std::fs::read_to_string(&toml_path)?, false);
    }
    let json_path = dir.join("manifest.json");
    if json_path.is_file() {
        return parse_manifest_str(&std::fs::read_to_string(&json_path)?, true);
    }
    Err("missing manifest.toml or manifest.json".into())
}

pub fn read_manifest(dir: &Path) -> Result<Manifest, BoxError> {
    let manifest = read_manifest_lenient(dir)?;
    manifest.validate()?;
    Ok(manifest)
}

pub fn read_state(config: &Config, id: &str) -> PluginState {
    if !valid_plugin_id(id) {
        return PluginState::default();
    }
    std::fs::read_to_string(config.state_path(id))
        .ok()
        .and_then(|s| toml::from_str(&s).ok())
        .unwrap_or_default()
}

pub fn write_state(config: &Config, id: &str, state: &PluginState) -> Result<(), BoxError> {
    if !valid_plugin_id(id) {
        return Err("invalid plugin id".into());
    }
    atomic_write(&config.state_path(id), toml::to_string(state)?.as_bytes())?;
    Ok(())
}

pub fn read_host_state(config: &Config) -> HostGlobalState {
    let mut state: HostGlobalState = std::fs::read_to_string(config.host_state_path())
        .ok()
        .and_then(|s| toml::from_str(&s).ok())
        .unwrap_or_default();
    if std::env::var("AETHERIS_PLUGIN_SAFE_MODE").ok().as_deref() == Some("1") {
        state.safe_mode = true;
    }
    state
}

pub fn write_host_state(config: &Config, state: &HostGlobalState) -> Result<(), BoxError> {
    atomic_write(
        &config.host_state_path(),
        toml::to_string(state)?.as_bytes(),
    )?;
    Ok(())
}

pub fn atomic_write(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let tmp = path.with_extension(format!("tmp.{}", std::process::id()));
    std::fs::write(&tmp, bytes)?;
    std::fs::rename(tmp, path)
}

pub fn dir_size_bytes(path: &Path) -> u64 {
    let Ok(entries) = std::fs::read_dir(path) else {
        return 0;
    };
    let mut total = 0u64;
    for entry in entries.flatten() {
        let Ok(meta) = entry.metadata() else {
            continue;
        };
        if meta.is_file() {
            total = total.saturating_add(meta.len());
        } else if meta.is_dir() {
            total = total.saturating_add(dir_size_bytes(&entry.path()));
        }
    }
    total
}

pub fn resolve_lifecycle_state(
    manifest: Option<&Manifest>,
    manifest_error: Option<&str>,
    state: &PluginState,
) -> PluginLifecycleState {
    if manifest_error.is_some() {
        return PluginLifecycleState::Error;
    }
    let Some(manifest) = manifest else {
        return PluginLifecycleState::Error;
    };
    if let Ok(compat) = manifest.compatibility() {
        if compat.status == CompatibilityStatus::DeprecatedApiUnsupported {
            return PluginLifecycleState::DeprecatedApiUnsupported;
        }
        if compat.status == CompatibilityStatus::HostApiTooOld {
            return PluginLifecycleState::Error;
        }
        if state.last_error.is_some() || state.quarantined {
            return PluginLifecycleState::Error;
        }
        if !state.enabled {
            return PluginLifecycleState::InstalledDisabled;
        }
        if state.pending_restart {
            return PluginLifecycleState::PendingRestart;
        }
        if compat.status == CompatibilityStatus::LegacyApi {
            return PluginLifecycleState::LegacyApi;
        }
        return PluginLifecycleState::Enabled;
    }
    PluginLifecycleState::Error
}

pub fn protocol_info() -> serde_json::Value {
    serde_json::json!({
        "protocol": "aetheris-plugin",
        "host_api_version": HOST_API_VERSION,
        "min_supported_api_version": MIN_SUPPORTED_API_VERSION,
        "api_version": HOST_API_VERSION,
        "archive_extension": aetheris_plugin_protocol::ARCHIVE_EXTENSION,
        "deprecation_policy": DEPRECATION_POLICY_NOTE,
        "transport": "unix-json-lines+dbus"
    })
}
