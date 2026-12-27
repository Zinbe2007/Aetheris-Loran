use crate::archive::{StagingGuard, inspect_source, is_archive_path, stage_source};
use crate::config::*;
use crate::schema::{PluginSettingsView, build_settings_view, default_config_table, validate_and_merge_config};
use crate::solver::{
    AffectedPlugin, DiagnosticIssue, InstalledRecord, PreflightReport, check_enable,
    check_preflight, find_all_reverse_dependents, find_reverse_dependents,
};
use aetheris_plugin_protocol::{
    ARCHIVE_EXTENSION, ApiCompatibility, CompatibilityStatus, DEPRECATION_POLICY_NOTE,
    EntrypointDecl, EntrypointKind, Frame, HOST_API_VERSION, Lifecycle, LogLevel, MAX_FRAME_BYTES,
    MIN_SUPPORTED_API_VERSION, Manifest, Notification, Permission, PluginErrorRecord,
    PluginLifecycleState, Request, Response, evaluate_api_compatibility, feature_allowed,
    valid_plugin_id,
};
use semver::Version;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixListener;
use tokio::process::{Child, Command};
use tokio::sync::Notify;

type Writer = Arc<tokio::sync::Mutex<tokio::net::unix::OwnedWriteHalf>>;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HostOpError {
    pub code: String,
    pub message: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub technical_message: Option<String>,
    #[serde(default)]
    pub issues: Vec<DiagnosticIssue>,
}

/// Map low-level engine/protocol errors to concise user-facing Chinese messages.
pub fn humanize_error(code: &str, raw: &str) -> String {
    let lower = raw.to_ascii_lowercase();
    if lower.contains("invalid gzip header")
        || lower.contains("corrupt deflate stream")
        || lower.contains("failed to fill whole buffer")
        || lower.contains("invalid tar")
    {
        return "安装包格式已损坏或不是有效的 .aethplug 文件".into();
    }
    if lower.contains("executable checksum mismatch") || lower.contains("checksum mismatch") {
        return "插件完整性校验失败，文件可能已被修改或损坏".into();
    }
    if code == "handshake_timeout"
        || code == "start_failed"
        || lower.contains("plugin handshake timeout")
    {
        return "插件启动无响应，已自动隔离停用".into();
    }
    if code == "host_api_too_old" || lower.contains("host_api_too_old") {
        return "当前系统版本过低，请先更新系统".into();
    }
    if code == "deprecated_api_unsupported" || lower.contains("deprecated_api_unsupported") {
        return "插件版本过旧，已停止支持".into();
    }
    if code == "missing_dependency" || lower.contains("missing_dependency") {
        return "缺少前置插件".into();
    }
    if lower.contains("plugin version mismatch") {
        return "插件程序版本与清单声明不一致".into();
    }
    raw.to_string()
}

impl std::fmt::Display for HostOpError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.message)
    }
}

impl std::error::Error for HostOpError {}

impl HostOpError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        let code = code.into();
        let raw = message.into();
        let friendly = humanize_error(&code, &raw);
        let technical_message = (friendly != raw).then_some(raw);
        Self {
            code,
            message: friendly,
            technical_message,
            issues: vec![],
        }
    }

    pub fn with_issues(
        code: impl Into<String>,
        message: impl Into<String>,
        issues: Vec<DiagnosticIssue>,
    ) -> Self {
        let code = code.into();
        let raw = message.into();
        let friendly = humanize_error(&code, &raw);
        let technical_message = (friendly != raw).then_some(raw);
        Self {
            code,
            message: friendly,
            technical_message,
            issues,
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct InstallOptions {
    pub approve: bool,
    pub enable: bool,
    pub preserve_config: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InstallResult {
    pub ok: bool,
    pub id: String,
    pub name: String,
    pub version: Version,
    pub approved: bool,
    pub enabled: bool,
    pub lifecycle: PluginLifecycleState,
    pub compatibility: ApiCompatibility,
    pub checksum_verified: bool,
    pub archive_sha256: Option<String>,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UninstallResult {
    pub ok: bool,
    pub id: String,
    pub blocked_by_dependents: bool,
    pub affected_plugins: Vec<AffectedPlugin>,
    pub disabled_dependents: Vec<String>,
    pub purged_data: bool,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginListEntry {
    pub id: String,
    pub name: String,
    pub description: String,
    pub author: String,
    pub license: Option<String>,
    pub icon: Option<String>,
    pub version: Option<Version>,
    pub min_api_version: Option<u32>,
    pub target_api_version: Option<u32>,
    pub effective_api_version: Option<u32>,
    pub lifecycle: PluginLifecycleState,
    pub compatibility: Option<ApiCompatibility>,
    pub enabled: bool,
    pub approved: bool,
    pub quarantined: bool,
    pub pending_restart: bool,
    pub origin: Option<String>,
    pub permissions: Vec<Permission>,
    pub granted: Vec<Permission>,
    pub capabilities: Vec<String>,
    pub entrypoints: Vec<EntrypointDecl>,
    pub depends: BTreeMap<String, String>,
    pub optional_depends: BTreeMap<String, String>,
    pub conflicts: BTreeMap<String, String>,
    pub has_settings_schema: bool,
    pub last_error: Option<PluginErrorRecord>,
    pub manifest_error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HostStatusSummary {
    pub host_api_version: u32,
    pub min_supported_api_version: u32,
    pub safe_mode: bool,
    pub plugin_directory: String,
    pub runtime_directory: String,
    pub disk_usage_bytes: u64,
    pub total_installed: usize,
    pub enabled_count: usize,
    pub disabled_count: usize,
    pub legacy_count: usize,
    pub error_count: usize,
    pub deprecated_count: usize,
    pub pending_restart_count: usize,
    pub deprecation_policy: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ActiveEntrypoint {
    pub plugin_id: String,
    pub plugin_name: String,
    pub plugin_version: Version,
    pub compatibility_status: CompatibilityStatus,
    pub entrypoint: EntrypointDecl,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FsBrowseEntry {
    pub name: String,
    pub path: String,
    pub kind: String,
    pub size_bytes: u64,
    pub readable: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FsBrowseResult {
    pub ok: bool,
    pub current_path: String,
    pub parent_path: Option<String>,
    pub roots: Vec<FsBrowseEntry>,
    pub entries: Vec<FsBrowseEntry>,
    pub error: Option<String>,
}

struct Session {
    manifest: Manifest,
    effective_api: u32,
    state: PluginState,
    child: Option<Child>,
    writer: Option<Writer>,
    subscriptions: BTreeSet<String>,
}

pub struct Manager {
    pub config: Config,
    sessions: Mutex<BTreeMap<String, Session>>,
    handshake_errors: Mutex<BTreeMap<String, String>>,
    changed: Notify,
}

impl Manager {
    pub fn new(config: Config) -> Self {
        Self {
            config,
            sessions: Mutex::new(BTreeMap::new()),
            handshake_errors: Mutex::new(BTreeMap::new()),
            changed: Notify::new(),
        }
    }

    fn pids_dir(&self) -> PathBuf {
        self.config.runtime_directory.join("pids")
    }

    fn pid_file(&self, id: &str) -> PathBuf {
        self.pids_dir().join(format!("{id}.pid"))
    }

    fn write_pid_file(&self, id: &str, pid: u32) {
        let dir = self.pids_dir();
        let _ = std::fs::create_dir_all(&dir);
        let _ = std::fs::write(self.pid_file(id), pid.to_string());
    }

    fn remove_pid_file(&self, id: &str) {
        let _ = std::fs::remove_file(self.pid_file(id));
    }

    /// Best-effort stop using a recorded pid file (used by CLI calls when no in-process Session exists).
    pub fn terminate_recorded_pid(&self, id: &str) {
        let path = self.pid_file(id);
        let Ok(raw) = std::fs::read_to_string(&path) else {
            return;
        };
        if let Ok(pid) = raw.trim().parse::<u32>() {
            let pid_str = pid.to_string();
            let _ = std::process::Command::new("kill")
                .args(["-TERM", &pid_str])
                .status();
            for _ in 0..10 {
                let alive = std::process::Command::new("kill")
                    .args(["-0", &pid_str])
                    .stderr(std::process::Stdio::null())
                    .status()
                    .is_ok_and(|s| s.success());
                if !alive {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(100));
            }
            let alive = std::process::Command::new("kill")
                .args(["-0", &pid_str])
                .stderr(std::process::Stdio::null())
                .status()
                .is_ok_and(|s| s.success());
            if alive {
                let _ = std::process::Command::new("kill")
                    .args(["-KILL", &pid_str])
                    .status();
            }
        }
        let _ = std::fs::remove_file(&path);
    }

    /// Collect installed plugins resiliently: one corrupted plugin never breaks listing.
    pub fn installed_records(&self) -> Result<BTreeMap<String, InstalledRecord>, BoxError> {
        let mut result = BTreeMap::new();
        if !self.config.directory.exists() {
            return Ok(result);
        }
        for entry in std::fs::read_dir(&self.config.directory)? {
            let entry = entry?;
            if !entry.file_type()?.is_dir() || entry.file_name() == "state" {
                continue;
            }
            let id = entry.file_name().to_string_lossy().into_owned();
            if id.starts_with('.') {
                continue;
            }
            let state = read_state(&self.config, &id);
            match read_manifest_lenient(&entry.path()) {
                Ok(manifest) if manifest.id != id => {
                    let err = format!("目录名 '{id}' 与 manifest.id '{}' 不一致", manifest.id);
                    result.insert(
                        id.clone(),
                        InstalledRecord {
                            id,
                            manifest: None,
                            manifest_error: Some(err),
                            state,
                            lifecycle: PluginLifecycleState::Error,
                            compatibility: None,
                        },
                    );
                }
                Ok(manifest) => {
                    let compat = manifest.compatibility().ok();
                    let lifecycle = resolve_lifecycle_state(Some(&manifest), None, &state);
                    result.insert(
                        id,
                        InstalledRecord {
                            id: manifest.id.clone(),
                            manifest: Some(manifest),
                            manifest_error: None,
                            state,
                            lifecycle,
                            compatibility: compat,
                        },
                    );
                }
                Err(err) => {
                    let msg = err.to_string();
                    result.insert(
                        id.clone(),
                        InstalledRecord {
                            id,
                            manifest: None,
                            manifest_error: Some(msg),
                            state,
                            lifecycle: PluginLifecycleState::Error,
                            compatibility: None,
                        },
                    );
                }
            }
        }
        Ok(result)
    }

    /// Backward-compatible helper returning validated installed versions & states.
    pub fn installed(&self) -> Result<BTreeMap<String, (Version, PluginState)>, BoxError> {
        let records = self.installed_records()?;
        let mut out = BTreeMap::new();
        for (id, rec) in records {
            if let Some(m) = rec.manifest {
                out.insert(id, (m.version, rec.state));
            }
        }
        Ok(out)
    }

    pub fn list_entries(&self) -> Vec<PluginListEntry> {
        let records = self.installed_records().unwrap_or_default();
        records
            .into_values()
            .map(|rec| Self::record_to_entry(&rec))
            .collect()
    }

    fn record_to_entry(rec: &InstalledRecord) -> PluginListEntry {
        let m = rec.manifest.as_ref();
        let compat = rec.compatibility.clone();
        PluginListEntry {
            id: rec.id.clone(),
            name: m.map(|x| x.name.clone()).unwrap_or_else(|| rec.id.clone()),
            description: m.map(|x| x.description.clone()).unwrap_or_default(),
            author: m.map(|x| x.author.clone()).unwrap_or_default(),
            license: m.and_then(|x| x.license.clone()),
            icon: m.and_then(|x| x.icon.clone()),
            version: m
                .map(|x| x.version.clone())
                .or_else(|| rec.state.installed_version.clone()),
            min_api_version: m.and_then(|x| x.resolved_min_api().ok()),
            target_api_version: m.and_then(|x| x.resolved_target_api().ok()),
            effective_api_version: compat.as_ref().map(|c| c.effective_api_version),
            lifecycle: rec.lifecycle,
            compatibility: compat,
            enabled: rec.state.enabled,
            approved: rec.state.approved,
            quarantined: rec.state.quarantined,
            pending_restart: rec.state.pending_restart,
            origin: rec.state.origin.clone(),
            permissions: m.map(|x| x.permissions.clone()).unwrap_or_default(),
            granted: rec.state.granted.clone(),
            capabilities: m.map(|x| x.capabilities.clone()).unwrap_or_default(),
            entrypoints: m.map(|x| x.entrypoints.clone()).unwrap_or_default(),
            depends: m
                .map(|x| {
                    x.depends
                        .iter()
                        .map(|(k, v)| (k.clone(), v.to_string()))
                        .collect()
                })
                .unwrap_or_default(),
            optional_depends: m
                .map(|x| {
                    x.optional_depends
                        .iter()
                        .map(|(k, v)| (k.clone(), v.to_string()))
                        .collect()
                })
                .unwrap_or_default(),
            conflicts: m
                .map(|x| {
                    x.conflicts
                        .iter()
                        .map(|(k, v)| (k.clone(), v.to_string()))
                        .collect()
                })
                .unwrap_or_default(),
            has_settings_schema: m
                .map(|x| !x.settings_schema.fields().is_empty())
                .unwrap_or(false),
            last_error: rec.state.last_error.clone(),
            manifest_error: rec.manifest_error.clone(),
        }
    }

    pub fn host_status(&self) -> HostStatusSummary {
        let host_state = read_host_state(&self.config);
        let entries = self.list_entries();
        let disk_usage_bytes = dir_size_bytes(&self.config.directory);
        let total_installed = entries.len();
        let enabled_count = entries.iter().filter(|e| e.enabled).count();
        let disabled_count = entries
            .iter()
            .filter(|e| e.lifecycle == PluginLifecycleState::InstalledDisabled)
            .count();
        let legacy_count = entries
            .iter()
            .filter(|e| e.lifecycle == PluginLifecycleState::LegacyApi)
            .count();
        let error_count = entries
            .iter()
            .filter(|e| e.lifecycle == PluginLifecycleState::Error)
            .count();
        let deprecated_count = entries
            .iter()
            .filter(|e| e.lifecycle == PluginLifecycleState::DeprecatedApiUnsupported)
            .count();
        let pending_restart_count = entries
            .iter()
            .filter(|e| e.lifecycle == PluginLifecycleState::PendingRestart)
            .count();
        HostStatusSummary {
            host_api_version: HOST_API_VERSION,
            min_supported_api_version: MIN_SUPPORTED_API_VERSION,
            safe_mode: host_state.safe_mode,
            plugin_directory: self.config.directory.display().to_string(),
            runtime_directory: self.config.runtime_directory.display().to_string(),
            disk_usage_bytes,
            total_installed,
            enabled_count,
            disabled_count,
            legacy_count,
            error_count,
            deprecated_count,
            pending_restart_count,
            deprecation_policy: DEPRECATION_POLICY_NOTE.into(),
        }
    }

    pub fn set_safe_mode(&self, enabled: bool) -> Result<HostStatusSummary, HostOpError> {
        let mut hs = read_host_state(&self.config);
        hs.safe_mode = enabled;
        write_host_state(&self.config, &hs)
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        Ok(self.host_status())
    }

    pub fn preflight(&self, source: &Path) -> Result<PreflightReport, HostOpError> {
        let inspected = inspect_source(source)
            .map_err(|e| HostOpError::new("invalid_package", e.to_string()))?;
        let installed = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        Ok(check_preflight(
            &source.display().to_string(),
            &inspected,
            &installed,
            self.config.require_signature,
        ))
    }

    pub fn install_with_progress(
        &self,
        source: &Path,
        opts: InstallOptions,
        on_progress: &mut dyn FnMut(&str, u8, &str),
    ) -> Result<InstallResult, HostOpError> {
        on_progress("validate", 20, "正在校验清单与包校验和...");
        let inspected = inspect_source(source)
            .map_err(|e| HostOpError::new("invalid_package", e.to_string()))?;
        let installed = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        let preflight = check_preflight(
            &source.display().to_string(),
            &inspected,
            &installed,
            self.config.require_signature,
        );

        on_progress("resolve", 45, "正在执行版本兼容与依赖冲突检查...");
        if !preflight.ok {
            let summary = preflight
                .issues
                .iter()
                .map(|i| i.message.as_str())
                .collect::<Vec<_>>()
                .join("；");
            let code = preflight
                .issues
                .first()
                .map(|i| i.code.clone())
                .unwrap_or_else(|| "preflight_failed".into());
            return Err(HostOpError::with_issues(code, summary, preflight.issues));
        }

        on_progress("stage", 70, "正在安全解压至临时暂存目录...");
        std::fs::create_dir_all(&self.config.directory)
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        let mut staging = StagingGuard::create(&self.config.directory, &inspected.manifest.id)
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        stage_source(source, &staging.path)
            .map_err(|e| HostOpError::new("stage_failed", e.to_string()))?;

        on_progress("commit", 90, "正在原子提交安装并写入配置...");
        let id = inspected.manifest.id.clone();
        let prev_exists = self.config.install_dir(&id).exists();
        let mut state = if opts.preserve_config {
            read_state(&self.config, &id)
        } else {
            PluginState::default()
        };

        let effective_api = preflight.compatibility.effective_api_version;
        let defaults = default_config_table(&inspected.manifest, effective_api);
        if !opts.preserve_config {
            state.config = defaults;
        } else if let (Some(existing_tbl), Some(default_tbl)) =
            (state.config.as_table_mut(), defaults.as_table())
        {
            for (k, v) in default_tbl {
                existing_tbl.entry(k.clone()).or_insert_with(|| v.clone());
            }
        }

        let requested: Vec<Permission> = inspected
            .manifest
            .permissions
            .iter()
            .copied()
            .filter(|p| {
                opts.approve
                    || !p.requires_confirmation()
                    || self.config.default_permissions.contains(p)
            })
            .collect();
        state.granted = requested.clone();
        state.origin = Some(
            std::fs::canonicalize(source)
                .unwrap_or_else(|_| source.to_path_buf())
                .to_string_lossy()
                .into_owned(),
        );
        state.approved =
            opts.approve || requested.len() == inspected.manifest.permissions.len();
        state.enabled = (opts.enable || inspected.manifest.default_enabled) && state.approved;
        state.quarantined = false;
        state.last_error = None;
        state.restarts = 0;
        state.archive_sha256 = inspected.archive_sha256.clone();
        state.installed_version = Some(inspected.manifest.version.clone());
        state.pending_restart = prev_exists && state.enabled;

        let target = self.config.install_dir(&id);
        let backup = self
            .config
            .directory
            .join(format!(".{id}.old.{}", std::process::id()));
        if backup.exists() {
            let _ = std::fs::remove_dir_all(&backup);
        }
        if target.exists() {
            std::fs::rename(&target, &backup)
                .map_err(|e| HostOpError::new("commit_failed", e.to_string()))?;
        }
        if let Err(error) = std::fs::rename(&staging.path, &target) {
            if backup.exists() {
                let _ = std::fs::rename(&backup, &target);
            }
            return Err(HostOpError::new("commit_failed", error.to_string()));
        }
        staging.disarm();

        if let Err(error) = write_state(&self.config, &id, &state) {
            // Rollback directory swap if state write fails.
            let _ = std::fs::remove_dir_all(&target);
            if backup.exists() {
                let _ = std::fs::rename(&backup, &target);
            }
            return Err(HostOpError::new("state_write_failed", error.to_string()));
        }
        if backup.exists() {
            let _ = std::fs::remove_dir_all(&backup);
        }

        let lifecycle =
            resolve_lifecycle_state(Some(&inspected.manifest), None, &state);
        on_progress("done", 100, "插件安装完成");
        Ok(InstallResult {
            ok: true,
            id,
            name: inspected.manifest.name,
            version: inspected.manifest.version,
            approved: state.approved,
            enabled: state.enabled,
            lifecycle,
            compatibility: preflight.compatibility,
            checksum_verified: inspected.checksum_verified,
            archive_sha256: inspected.archive_sha256,
            message: "安装完成".into(),
        })
    }

    pub fn uninstall(
        &self,
        id: &str,
        purge_data: bool,
        cascade_disable: bool,
    ) -> Result<UninstallResult, HostOpError> {
        if !valid_plugin_id(id) {
            return Err(HostOpError::new("invalid_id", "非法的插件 ID"));
        }
        let dir = self.config.install_dir(id);
        if !dir.exists() {
            return Err(HostOpError::new(
                "not_installed",
                format!("插件 {id} 未安装"),
            ));
        }

        let records = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        let affected = find_all_reverse_dependents(id, &records);
        if !affected.is_empty() && !cascade_disable {
            let names = affected
                .iter()
                .map(|a| {
                    let st = if a.enabled { "已启用" } else { "未启用" };
                    format!("{} ({}，{st})", a.name, a.id)
                })
                .collect::<Vec<_>>()
                .join("、");
            return Ok(UninstallResult {
                ok: false,
                id: id.into(),
                blocked_by_dependents: true,
                affected_plugins: affected,
                disabled_dependents: vec![],
                purged_data: false,
                message: format!("以下插件依赖「{id}」：{names}。请选择取消或一并处理后卸载"),
            });
        }

        let mut disabled_dependents = Vec::new();
        for dep in &affected {
            let mut dep_state = read_state(&self.config, &dep.id);
            dep_state.enabled = false;
            dep_state.pending_restart = false;
            write_state(&self.config, &dep.id, &dep_state)
                .map_err(|e| HostOpError::new("state_write_failed", e.to_string()))?;
            disabled_dependents.push(dep.id.clone());
            self.changed.notify_waiters();
        }

        let removed_tmp = self
            .config
            .directory
            .join(format!(".{id}.removing.{}", std::process::id()));
        if removed_tmp.exists() {
            let _ = std::fs::remove_dir_all(&removed_tmp);
        }
        std::fs::rename(&dir, &removed_tmp)
            .map_err(|e| HostOpError::new("uninstall_failed", e.to_string()))?;
        let _ = std::fs::remove_dir_all(&removed_tmp);

        if purge_data {
            let _ = std::fs::remove_file(self.config.state_path(id));
            let data_dir = self.config.plugin_data_dir(id);
            if data_dir.exists() {
                let _ = std::fs::remove_dir_all(&data_dir);
            }
        } else {
            let mut state = read_state(&self.config, id);
            state.enabled = false;
            state.pending_restart = false;
            state.restarts = 0;
            let _ = write_state(&self.config, id, &state);
        }

        Ok(UninstallResult {
            ok: true,
            id: id.into(),
            blocked_by_dependents: false,
            affected_plugins: affected,
            disabled_dependents,
            purged_data: purge_data,
            message: if purge_data {
                format!("已卸载插件 {id} 并彻底清除配置与数据")
            } else {
                format!("已卸载插件 {id}（已保留配置文件）")
            },
        })
    }

    pub fn set_enabled(
        &self,
        id: &str,
        enabled: bool,
        cascade: bool,
    ) -> Result<PluginListEntry, HostOpError> {
        if !valid_plugin_id(id) {
            return Err(HostOpError::new("invalid_id", "非法的插件 ID"));
        }
        let dir = self.config.install_dir(id);
        if !dir.exists() {
            return Err(HostOpError::new(
                "not_installed",
                format!("插件 {id} 未安装"),
            ));
        }

        let records = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        let rec = records
            .get(id)
            .ok_or_else(|| HostOpError::new("not_installed", format!("插件 {id} 未安装")))?;

        let mut state = rec.state.clone();
        if enabled {
            let host_state = read_host_state(&self.config);
            if host_state.safe_mode {
                return Err(HostOpError::new(
                    "safe_mode_active",
                    "当前处于安全模式（仅核心启动），已禁止启用非核心插件。",
                ));
            }
            let manifest = rec.manifest.as_ref().ok_or_else(|| {
                HostOpError::new(
                    "corrupt_manifest",
                    rec.manifest_error
                        .clone()
                        .unwrap_or_else(|| "插件 manifest 损坏".into()),
                )
            })?;
            if let Err(issues) = check_enable(manifest, &records) {
                let msg = issues
                    .iter()
                    .map(|i| i.message.as_str())
                    .collect::<Vec<_>>()
                    .join("；");
                let code = issues
                    .first()
                    .map(|i| i.code.clone())
                    .unwrap_or_else(|| "dependency_error".into());
                return Err(HostOpError::with_issues(code, msg, issues));
            }
            if !state.approved {
                state.granted = manifest.permissions.clone();
                state.approved = true;
            }
            state.enabled = true;
            state.quarantined = false;
            state.last_error = None;
            state.restarts = 0;
        } else {
            let affected = find_reverse_dependents(id, &records);
            if !affected.is_empty() && !cascade {
                let names = affected
                    .iter()
                    .map(|a| format!("{} ({})", a.name, a.id))
                    .collect::<Vec<_>>()
                    .join("、");
                return Err(HostOpError::new(
                    "blocked_by_dependents",
                    format!("以下已启用插件依赖「{id}」：{names}"),
                ));
            }
            for dep in &affected {
                let mut ds = read_state(&self.config, &dep.id);
                ds.enabled = false;
                write_state(&self.config, &dep.id, &ds)
                    .map_err(|e| HostOpError::new("state_write_failed", e.to_string()))?;
            }
            state.enabled = false;
            state.pending_restart = false;
        }

        write_state(&self.config, id, &state)
            .map_err(|e| HostOpError::new("state_write_failed", e.to_string()))?;
        self.changed.notify_waiters();

        let updated = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        Ok(Self::record_to_entry(&updated[id]))
    }

    pub fn quarantine(&self, id: &str) -> Result<PluginListEntry, HostOpError> {
        if !valid_plugin_id(id) || !self.config.install_dir(id).exists() {
            return Err(HostOpError::new(
                "not_installed",
                format!("插件 {id} 未安装"),
            ));
        }
        let mut state = read_state(&self.config, id);
        state.enabled = false;
        state.quarantined = true;
        state.pending_restart = false;
        if state.last_error.is_none() {
            state.last_error = Some(PluginErrorRecord {
                code: "quarantined".into(),
                message: "已手动隔离禁用该插件".into(),
                timestamp_unix: now_unix(),
                recoverable: true,
            });
        }
        write_state(&self.config, id, &state)
            .map_err(|e| HostOpError::new("state_write_failed", e.to_string()))?;
        self.changed.notify_waiters();
        let updated = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        Ok(Self::record_to_entry(&updated[id]))
    }

    pub fn disable_all_errored(&self) -> Result<Vec<String>, HostOpError> {
        let records = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        let mut disabled = Vec::new();
        for (id, rec) in records {
            if matches!(
                rec.lifecycle,
                PluginLifecycleState::Error | PluginLifecycleState::DeprecatedApiUnsupported
            ) {
                let mut state = rec.state;
                state.enabled = false;
                state.quarantined = true;
                state.pending_restart = false;
                write_state(&self.config, &id, &state)
                    .map_err(|e| HostOpError::new("state_write_failed", e.to_string()))?;
                disabled.push(id);
            }
        }
        if !disabled.is_empty() {
            self.changed.notify_waiters();
        }
        Ok(disabled)
    }

    pub fn get_settings(&self, id: &str) -> Result<PluginSettingsView, HostOpError> {
        let records = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        let rec = records
            .get(id)
            .ok_or_else(|| HostOpError::new("not_installed", format!("插件 {id} 未安装")))?;
        let manifest = rec.manifest.as_ref().ok_or_else(|| {
            HostOpError::new(
                "corrupt_manifest",
                rec.manifest_error
                    .clone()
                    .unwrap_or_else(|| "插件 manifest 损坏".into()),
            )
        })?;
        let compat = rec.compatibility.clone().unwrap_or_else(|| {
            evaluate_api_compatibility(&manifest.name, 1, 1)
        });
        Ok(build_settings_view(manifest, &rec.state, &compat))
    }

    pub fn set_config(
        &self,
        id: &str,
        patch: &serde_json::Map<String, serde_json::Value>,
    ) -> Result<PluginSettingsView, HostOpError> {
        let records = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        let rec = records
            .get(id)
            .ok_or_else(|| HostOpError::new("not_installed", format!("插件 {id} 未安装")))?;
        let manifest = rec.manifest.as_ref().ok_or_else(|| {
            HostOpError::new("corrupt_manifest", "插件 manifest 损坏，无法写入配置")
        })?;
        let compat = rec.compatibility.as_ref().ok_or_else(|| {
            HostOpError::new("incompatible", "插件兼容状态异常")
        })?;
        let merged = validate_and_merge_config(
            manifest,
            compat.effective_api_version,
            patch,
            &rec.state.config,
        )
        .map_err(|errs| {
            let msg = errs
                .iter()
                .map(|e| format!("{}: {}", e.key, e.message))
                .collect::<Vec<_>>()
                .join("；");
            HostOpError::new("validation_failed", msg)
        })?;

        let mut state = rec.state.clone();
        state.config = merged;
        if state.enabled {
            state.pending_restart = true;
        }
        write_state(&self.config, id, &state)
            .map_err(|e| HostOpError::new("state_write_failed", e.to_string()))?;
        Ok(build_settings_view(manifest, &state, compat))
    }

    pub fn reset_config(&self, id: &str) -> Result<PluginSettingsView, HostOpError> {
        let records = self
            .installed_records()
            .map_err(|e| HostOpError::new("io_error", e.to_string()))?;
        let rec = records
            .get(id)
            .ok_or_else(|| HostOpError::new("not_installed", format!("插件 {id} 未安装")))?;
        let manifest = rec.manifest.as_ref().ok_or_else(|| {
            HostOpError::new("corrupt_manifest", "插件 manifest 损坏")
        })?;
        let compat = rec.compatibility.as_ref().ok_or_else(|| {
            HostOpError::new("incompatible", "插件兼容状态异常")
        })?;
        let mut state = rec.state.clone();
        state.config = default_config_table(manifest, compat.effective_api_version);
        if state.enabled {
            state.pending_restart = true;
        }
        write_state(&self.config, id, &state)
            .map_err(|e| HostOpError::new("state_write_failed", e.to_string()))?;
        Ok(build_settings_view(manifest, &state, compat))
    }

    pub fn entrypoints(&self, kind_filter: Option<EntrypointKind>) -> Vec<ActiveEntrypoint> {
        if read_host_state(&self.config).safe_mode {
            return vec![];
        }
        let records = self.installed_records().unwrap_or_default();
        let mut out = Vec::new();
        for rec in records.into_values() {
            if !rec.state.enabled || rec.state.quarantined || rec.state.last_error.is_some() {
                continue;
            }
            let (Some(manifest), Some(compat)) = (rec.manifest, rec.compatibility) else {
                continue;
            };
            if !compat.allowed {
                continue;
            }
            for ep in manifest.entrypoints {
                let req_api = ep.min_api_version.max(ep.kind.required_host_api());
                if !feature_allowed(compat.effective_api_version, req_api) {
                    continue;
                }
                if let Some(filter) = kind_filter
                    && ep.kind != filter
                {
                    continue;
                }
                out.push(ActiveEntrypoint {
                    plugin_id: manifest.id.clone(),
                    plugin_name: manifest.name.clone(),
                    plugin_version: manifest.version.clone(),
                    compatibility_status: compat.status,
                    entrypoint: ep,
                });
            }
        }
        out
    }

    pub fn browse_fs(&self, requested: Option<&Path>) -> FsBrowseResult {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("/"));
        let mut roots = Vec::new();
        for (name, path) in [
            ("主目录", home.clone()),
            ("系统插件目录", PathBuf::from("/usr/lib/aetheris/plugins")),
            ("临时目录", PathBuf::from("/tmp")),
            ("挂载目录", PathBuf::from("/run/media")),
        ] {
            if path.exists() {
                roots.push(FsBrowseEntry {
                    name: name.into(),
                    path: path.display().to_string(),
                    kind: "root".into(),
                    size_bytes: 0,
                    readable: std::fs::read_dir(&path).is_ok(),
                });
            }
        }

        let target = requested
            .filter(|p| !p.as_os_str().is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                if home.exists() {
                    home
                } else {
                    PathBuf::from("/")
                }
            });

        let canonical = std::fs::canonicalize(&target).unwrap_or(target);
        if !canonical.exists() {
            return FsBrowseResult {
                ok: false,
                current_path: canonical.display().to_string(),
                parent_path: canonical.parent().map(|p| p.display().to_string()),
                roots,
                entries: vec![],
                error: Some(format!("目录不存在：{}", canonical.display())),
            };
        }
        if !canonical.is_dir() {
            return FsBrowseResult {
                ok: false,
                current_path: canonical.display().to_string(),
                parent_path: canonical.parent().map(|p| p.display().to_string()),
                roots,
                entries: vec![],
                error: Some("所选路径不是目录".into()),
            };
        }
        let read_dir = match std::fs::read_dir(&canonical) {
            Ok(rd) => rd,
            Err(err) => {
                return FsBrowseResult {
                    ok: false,
                    current_path: canonical.display().to_string(),
                    parent_path: canonical.parent().map(|p| p.display().to_string()),
                    roots,
                    entries: vec![],
                    error: Some(format!("无法读取目录：{err}")),
                };
            }
        };

        let mut dirs = Vec::new();
        let mut pkgs = Vec::new();
        for item in read_dir.flatten() {
            let name = item.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') {
                continue;
            }
            let path = item.path();
            let Ok(meta) = item.metadata() else {
                continue;
            };
            if meta.is_dir() {
                let is_manifest_dir =
                    path.join("manifest.toml").is_file() || path.join("manifest.json").is_file();
                let readable = std::fs::read_dir(&path).is_ok();
                dirs.push(FsBrowseEntry {
                    name,
                    path: path.display().to_string(),
                    kind: if is_manifest_dir {
                        "manifest_dir".into()
                    } else {
                        "dir".into()
                    },
                    size_bytes: 0,
                    readable,
                });
            } else if meta.is_file() && is_archive_path(&path) {
                pkgs.push(FsBrowseEntry {
                    name,
                    path: path.display().to_string(),
                    kind: ARCHIVE_EXTENSION.into(),
                    size_bytes: meta.len(),
                    readable: true,
                });
            }
        }
        dirs.sort_by_key(|a| a.name.to_lowercase());
        pkgs.sort_by_key(|a| a.name.to_lowercase());
        let mut entries = pkgs;
        entries.extend(dirs);

        FsBrowseResult {
            ok: true,
            current_path: canonical.display().to_string(),
            parent_path: canonical.parent().map(|p| p.display().to_string()),
            roots,
            entries,
            error: None,
        }
    }

    /// Isolated one-shot plugin action invocation with hard timeout and error recording.
    pub async fn invoke_oneshot(
        &self,
        id: &str,
        action: &str,
        payload: &str,
    ) -> serde_json::Value {
        if !valid_plugin_id(id) || !valid_plugin_id(action) {
            return serde_json::json!({
                "ok": false,
                "code": "invalid_argument",
                "message": "非法的插件 ID 或动作名称"
            });
        }
        if read_host_state(&self.config).safe_mode {
            return serde_json::json!({
                "ok": false,
                "code": "safe_mode_active",
                "message": "当前处于安全模式，已暂停执行可选插件"
            });
        }
        let dir = self.config.install_dir(id);
        if !dir.exists() {
            return serde_json::json!({
                "ok": false,
                "code": "not_installed",
                "message": format!("插件 {id} 未安装")
            });
        }
        let mut state = read_state(&self.config, id);
        if !state.approved {
            return serde_json::json!({
                "ok": false,
                "code": "not_approved",
                "message": format!("插件 {id} 权限尚未确认")
            });
        }
        if !state.enabled {
            return serde_json::json!({
                "ok": false,
                "code": "disabled",
                "message": format!("插件 {id} 未启用")
            });
        }
        if state.quarantined {
            return serde_json::json!({
                "ok": false,
                "code": "quarantined",
                "message": format!("插件 {id} 已被隔离，请先检查错误并恢复启用")
            });
        }
        let manifest = match read_manifest(&dir) {
            Ok(m) => m,
            Err(err) => {
                self.record_plugin_error(id, &mut state, "manifest_error", &err.to_string(), false);
                return serde_json::json!({
                    "ok": false,
                    "code": "manifest_error",
                    "message": err.to_string()
                });
            }
        };
        let executable = dir.join(&manifest.executable);
        if !executable.is_file() {
            self.record_plugin_error(id, &mut state, "missing_executable", "插件可执行文件缺失", false);
            return serde_json::json!({
                "ok": false,
                "code": "missing_executable",
                "message": "插件可执行文件缺失"
            });
        }
        let state_dir = self.config.state_dir();
        if let Err(err) = std::fs::create_dir_all(&state_dir) {
            return serde_json::json!({
                "ok": false,
                "code": "io_error",
                "message": err.to_string()
            });
        }

        let mut cmd = Command::new(&executable);
        cmd.arg("--plugin-id")
            .arg(id)
            .arg("--state-dir")
            .arg(&state_dir)
            .arg("--action")
            .arg(action)
            .arg("--payload")
            .arg(payload)
            .env("AETHERIS_PLUGIN_ID", id)
            .env("AETHERIS_PLUGIN_STATE_DIR", &state_dir)
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .kill_on_drop(true);

        let timeout = std::time::Duration::from_millis(self.config.invoke_timeout_ms.max(200));
        let Ok(child) = cmd.spawn() else {
            self.record_plugin_error(id, &mut state, "spawn_failed", "无法启动插件进程", true);
            return serde_json::json!({
                "ok": false,
                "code": "spawn_failed",
                "message": "无法启动插件进程"
            });
        };

        let output = match tokio::time::timeout(timeout, child.wait_with_output()).await {
            Ok(Ok(out)) => out,
            Ok(Err(err)) => {
                self.record_plugin_error(id, &mut state, "io_error", &err.to_string(), true);
                return serde_json::json!({
                    "ok": false,
                    "code": "io_error",
                    "message": err.to_string()
                });
            }
            Err(_) => {
                self.record_plugin_error(
                    id,
                    &mut state,
                    "timeout",
                    &format!("插件响应超时（>{}ms）", timeout.as_millis()),
                    true,
                );
                return serde_json::json!({
                    "ok": false,
                    "code": "timeout",
                    "message": format!("插件调用超时（{}ms）", timeout.as_millis())
                });
            }
        };

        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
            let msg = if stderr.is_empty() {
                format!("插件进程异常退出：{}", output.status)
            } else {
                stderr
            };
            self.record_plugin_error(id, &mut state, "plugin_crashed", &msg, true);
            return serde_json::json!({
                "ok": false,
                "code": "plugin_exec_failed",
                "message": msg
            });
        }

        let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
        match serde_json::from_str::<serde_json::Value>(&stdout) {
            Ok(parsed) => parsed,
            Err(err) => {
                let msg = format!("插件返回无效 JSON：{err}");
                self.record_plugin_error(id, &mut state, "invalid_response", &msg, true);
                serde_json::json!({
                    "ok": false,
                    "code": "invalid_response",
                    "message": msg
                })
            }
        }
    }

    fn record_plugin_error(
        &self,
        id: &str,
        state: &mut PluginState,
        code: &str,
        message: &str,
        recoverable: bool,
    ) {
        state.last_error = Some(PluginErrorRecord {
            code: code.into(),
            message: message.into(),
            timestamp_unix: now_unix(),
            recoverable,
        });
        state.restarts = state.restarts.saturating_add(1);
        if !recoverable || state.restarts >= self.config.max_restarts.max(1) {
            state.quarantined = true;
            state.enabled = false;
        }
        let _ = write_state(&self.config, id, state);
    }

    pub async fn start(self: &Arc<Self>, id: &str) -> Result<(), BoxError> {
        if read_host_state(&self.config).safe_mode {
            return Err("host is in safe mode".into());
        }
        let records = self.installed_records()?;
        let rec = records.get(id).ok_or("plugin not installed")?;
        let mut state = rec.state.clone();
        if !state.enabled {
            return Err("plugin is disabled".into());
        }
        if state.quarantined {
            return Err("plugin is quarantined".into());
        }
        if !state.approved {
            return Err("plugin permissions have not been approved".into());
        }
        let manifest = rec
            .manifest
            .clone()
            .ok_or_else(|| rec.manifest_error.clone().unwrap_or_else(|| "corrupt manifest".into()))?;
        let compat = manifest.compatibility()?;
        if !compat.allowed {
            return Err(compat.reason.into());
        }
        check_enable(&manifest, &records).map_err(|issues| {
            issues
                .into_iter()
                .map(|i| i.message)
                .collect::<Vec<_>>()
                .join("; ")
        })?;

        state.restarts = 0;
        state.pending_restart = false;
        state.last_error = None;
        write_state(&self.config, id, &state)?;

        std::fs::create_dir_all(&self.config.runtime_directory)?;
        self.handshake_errors.lock().unwrap().remove(id);
        self.sessions.lock().unwrap().insert(
            id.into(),
            Session {
                manifest: manifest.clone(),
                effective_api: compat.effective_api_version,
                state,
                child: None,
                writer: None,
                subscriptions: BTreeSet::new(),
            },
        );
        self.spawn(id, manifest).await?;
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        loop {
            let handshake_err = self.handshake_errors.lock().unwrap().remove(id);
            if let Some(err) = handshake_err {
                let _ = self.stop(id).await;
                let mut s = read_state(&self.config, id);
                self.record_plugin_error(id, &mut s, "handshake_failed", &humanize_error("handshake_failed", &err), false);
                return Err(err.into());
            }
            let (connected, exited) = {
                let mut sessions = self.sessions.lock().unwrap();
                let Some(sess) = sessions.get_mut(id) else {
                    return Err("plugin session removed during startup".into());
                };
                let conn = sess.writer.is_some();
                let ex = if conn {
                    None
                } else {
                    sess.child.as_mut().and_then(|c| c.try_wait().ok().flatten())
                };
                (conn, ex)
            };
            if connected {
                return Ok(());
            }
            if let Some(status) = exited {
                self.remove_pid_file(id);
                self.sessions.lock().unwrap().remove(id);
                let mut s = read_state(&self.config, id);
                let msg = format!("插件启动后立即退出（{status}），已自动隔离停用");
                self.record_plugin_error(id, &mut s, "start_failed", &msg, false);
                return Err(msg.into());
            }
            if std::time::Instant::now() > deadline {
                let _ = self.stop(id).await;
                let mut s = read_state(&self.config, id);
                self.record_plugin_error(id, &mut s, "handshake_timeout", "插件启动无响应，已自动隔离停用", false);
                return Err("插件启动无响应，已自动隔离停用".into());
            }
            tokio::time::timeout(
                std::time::Duration::from_millis(50),
                self.changed.notified(),
            )
            .await
            .ok();
        }
    }

    async fn spawn(self: &Arc<Self>, id: &str, manifest: Manifest) -> Result<(), BoxError> {
        let executable = self.config.install_dir(id).join(&manifest.executable);
        let socket = self.config.socket_path();
        let min_api = manifest.resolved_min_api().unwrap_or(1);
        let target_api = manifest.resolved_target_api().unwrap_or(min_api);
        let mut command = Command::new(executable);
        command
            .arg("--host-socket")
            .arg(&socket)
            .arg("--plugin-id")
            .arg(id);
        if let Some(entrypoint) = &manifest.entrypoint {
            command.arg(entrypoint);
        }
        command
            .env("AETHERIS_PLUGIN_ID", id)
            .env("AETHERIS_PLUGIN_VERSION", manifest.version.to_string())
            .env("AETHERIS_PLUGIN_MIN_API", min_api.to_string())
            .env("AETHERIS_PLUGIN_TARGET_API", target_api.to_string())
            .env("AETHERIS_PLUGIN_SOCKET", &socket)
            .env("AETHERIS_HOST_API_VERSION", HOST_API_VERSION.to_string());
        let child = command.kill_on_drop(true).spawn()?;
        if let Some(pid) = child.id() {
            self.write_pid_file(id, pid);
        }
        if let Some(session) = self.sessions.lock().unwrap().get_mut(id) {
            session.child = Some(child);
        }
        Ok(())
    }

    pub async fn serve(self: Arc<Self>) -> Result<(), BoxError> {
        std::fs::create_dir_all(&self.config.runtime_directory)?;
        let socket = self.config.socket_path();
        if socket.exists() {
            if tokio::time::timeout(
                std::time::Duration::from_millis(200),
                tokio::net::UnixStream::connect(&socket),
            )
            .await
            .is_ok_and(|result| result.is_ok())
            {
                return Err("plugin host is already running".into());
            }
            std::fs::remove_file(&socket)?;
        }
        let listener = UnixListener::bind(&socket)?;
        loop {
            let (stream, _) = listener.accept().await?;
            let manager = self.clone();
            tokio::spawn(async move {
                if let Err(e) = manager.serve_connection(stream).await {
                    eprintln!("plugin connection: {e}");
                }
            });
        }
    }

    async fn serve_connection(
        self: Arc<Self>,
        stream: tokio::net::UnixStream,
    ) -> Result<(), BoxError> {
        let (reader, writer) = stream.into_split();
        let writer = Arc::new(tokio::sync::Mutex::new(writer));
        let mut reader = BufReader::new(reader);
        let mut plugin_id = None;
        let mut line = String::new();
        loop {
            line.clear();
            if reader.read_line(&mut line).await? == 0 {
                break;
            }
            if line.len() > MAX_FRAME_BYTES {
                return Err("oversized frame".into());
            }
            let value: serde_json::Value = serde_json::from_str(&line)?;
            let id = value
                .get("id")
                .and_then(|v| v.as_u64())
                .ok_or("missing request id")?;
            let request: Request =
                serde_json::from_value(value.get("request").cloned().ok_or("missing request")?)?;
            if let Request::Initialize {
                plugin,
                version,
                api_version,
                min_api_version,
                target_api_version,
            } = &request
            {
                if plugin_id.is_some() {
                    return Err("duplicate initialize".into());
                }
                plugin_id = Some(plugin.clone());
                let response = match self
                    .initialize(
                        plugin,
                        version,
                        *api_version,
                        *min_api_version,
                        *target_api_version,
                        writer.clone(),
                    )
                    .await
                {
                    Ok(resp) => resp,
                    Err(err) => {
                        let msg = err.to_string();
                        self.handshake_errors
                            .lock()
                            .unwrap()
                            .insert(plugin.clone(), msg.clone());
                        let err_frame = serde_json::json!({
                            "id": id,
                            "error": remote("handshake_failed", &humanize_error("handshake_failed", &msg), false)
                        });
                        let mut writer = writer.lock().await;
                        let _ = writer
                            .write_all(serde_json::to_string(&err_frame)?.as_bytes())
                            .await;
                        let _ = writer.write_all(b"\n").await;
                        let _ = writer.flush().await;
                        drop(writer);
                        self.changed.notify_waiters();
                        return Err(err);
                    }
                };
                let frame =
                    serde_json::to_string(&serde_json::json!({"id": id, "response": response}))?;
                let mut writer = writer.lock().await;
                writer.write_all(frame.as_bytes()).await?;
                writer.write_all(b"\n").await?;
                writer.flush().await?;
                drop(writer);
                self.changed.notify_waiters();
                continue;
            }
            let plugin = plugin_id.as_ref().ok_or("initialize required")?;
            let result = self.handle(plugin, request).await;
            let response = match result {
                Ok(response) => serde_json::json!({"id": id, "response": response}),
                Err(error) => serde_json::json!({"id": id, "error": error}),
            };
            let mut writer = writer.lock().await;
            writer
                .write_all(serde_json::to_string(&response)?.as_bytes())
                .await?;
            writer.write_all(b"\n").await?;
            writer.flush().await?;
        }
        if let Some(id) = plugin_id {
            let mut sessions = self.sessions.lock().unwrap();
            if let Some(session) = sessions.get_mut(&id) {
                session.writer = None;
                session.subscriptions.clear();
            }
        }
        Ok(())
    }

    async fn initialize(
        &self,
        id: &str,
        version: &Version,
        api_version: u32,
        min_api_version: Option<u32>,
        target_api_version: Option<u32>,
        writer: Writer,
    ) -> Result<Response, BoxError> {
        let (effective_api, compat_label) = {
            let mut sessions = self.sessions.lock().unwrap();
            let session = sessions.get_mut(id).ok_or("plugin is not starting")?;
            if session.writer.is_some() {
                return Err("plugin already connected".into());
            }
            if &session.manifest.version != version {
                return Err("plugin version mismatch".into());
            }
            let min_api = min_api_version.unwrap_or(api_version);
            let target_api = target_api_version.unwrap_or(api_version);
            let compat = evaluate_api_compatibility(&session.manifest.name, min_api, target_api);
            if !compat.allowed {
                return Err(compat.reason.into());
            }
            let effective = session.effective_api.min(compat.effective_api_version);
            session.effective_api = effective;
            session.writer = Some(writer);
            let label = match compat.status {
                CompatibilityStatus::LegacyApi => "legacy_api",
                CompatibilityStatus::Compatible => "compatible",
                CompatibilityStatus::HostApiTooOld => "host_api_too_old",
                CompatibilityStatus::DeprecatedApiUnsupported => "deprecated_api_unsupported",
            };
            (effective, label.to_string())
        };
        self.log(
            id,
            LogLevel::Info,
            format!("running API {effective_api} (host {HOST_API_VERSION}, mode={compat_label})"),
        )
        .await?;
        Ok(Response::Initialize {
            protocol: "aetheris-plugin".into(),
            api_version: effective_api,
            host_api_version: HOST_API_VERSION,
            min_supported_api_version: MIN_SUPPORTED_API_VERSION,
            compatibility: compat_label,
            shell_version: Version::parse(env!("CARGO_PKG_VERSION"))?,
            lifecycle: Lifecycle::Running,
        })
    }

    async fn handle(&self, id: &str, request: Request) -> Result<Response, serde_json::Value> {
        let denied = |permission| {
            serde_json::json!({
                "code": "permission_denied",
                "message": format!("missing {permission:?}"),
                "retryable": false
            })
        };
        let (manifest, granted, effective_api) = {
            let sessions = self.sessions.lock().unwrap();
            let session = sessions
                .get(id)
                .ok_or_else(|| remote("not_running", "plugin not running", false))?;
            (
                session.manifest.clone(),
                session.state.granted.clone(),
                session.effective_api,
            )
        };
        let authorized = |p| manifest.permissions.contains(&p) && granted.contains(&p);
        let response = match request {
            Request::Initialize { .. } => {
                return Err(remote("invalid_state", "already initialized", false));
            }
            Request::Register { capabilities } => {
                let mut sessions = self.sessions.lock().unwrap();
                let session = sessions.get_mut(id).unwrap();
                if !capabilities
                    .iter()
                    .all(|c| session.manifest.capabilities.contains(c))
                {
                    return Err(remote(
                        "capability_denied",
                        "capability not declared in manifest",
                        false,
                    ));
                }
                Response::Register { accepted: true }
            }
            Request::Shutdown => Response::Shutdown,
            Request::Ping => Response::Pong,
            Request::GetConfig => {
                if !authorized(Permission::ConfigRead) {
                    return Err(denied(Permission::ConfigRead));
                }
                let sessions = self.sessions.lock().unwrap();
                Response::Config {
                    value: sessions.get(id).unwrap().state.config.clone(),
                }
            }
            Request::GetState => {
                if !authorized(Permission::StateReadWrite) {
                    return Err(denied(Permission::StateReadWrite));
                }
                let sessions = self.sessions.lock().unwrap();
                Response::State {
                    value: sessions.get(id).unwrap().state.data.clone(),
                }
            }
            Request::SetState { value } => {
                if !authorized(Permission::StateReadWrite) {
                    return Err(denied(Permission::StateReadWrite));
                }
                let mut sessions = self.sessions.lock().unwrap();
                let session = sessions.get_mut(id).unwrap();
                session.state.data = value;
                write_state(&self.config, id, &session.state)
                    .map_err(|e| remote("state_write", &e.to_string(), true))?;
                Response::SetState
            }
            Request::Subscribe { topics } => {
                if !authorized(Permission::EventsSubscribe) {
                    return Err(denied(Permission::EventsSubscribe));
                }
                self.sessions
                    .lock()
                    .unwrap()
                    .get_mut(id)
                    .unwrap()
                    .subscriptions
                    .extend(topics);
                Response::Subscribe
            }
            Request::Unsubscribe { topics } => {
                if !authorized(Permission::EventsSubscribe) {
                    return Err(denied(Permission::EventsSubscribe));
                }
                let mut sessions = self.sessions.lock().unwrap();
                let subscriptions = &mut sessions.get_mut(id).unwrap().subscriptions;
                for topic in topics {
                    subscriptions.remove(&topic);
                }
                Response::Unsubscribe
            }
            Request::Publish { topic, payload } => {
                if !authorized(Permission::EventsPublish) {
                    return Err(denied(Permission::EventsPublish));
                }
                self.publish(&topic, payload)
                    .await
                    .map_err(|e| remote("publish", &e.to_string(), true))?;
                Response::Publish { delivered: true }
            }
            Request::Log { level, message } => {
                if !authorized(Permission::LogWrite) {
                    return Err(denied(Permission::LogWrite));
                }
                self.log(id, level, message)
                    .await
                    .map_err(|e| remote("log", &e.to_string(), true))?;
                Response::Log { accepted: true }
            }
            Request::HostFeatureV2 { feature, payload } => {
                if !feature_allowed(effective_api, 2) {
                    return Err(remote(
                        "api_feature_gated",
                        &format!(
                            "特性 '{feature}' 需要 target_api_version >= 2；插件当前运行在兼容接口 v{effective_api}，禁止调用新版特性。"
                        ),
                        false,
                    ));
                }
                Response::HostFeatureV2 {
                    feature,
                    data: serde_json::json!({
                        "host_api_version": HOST_API_VERSION,
                        "effective_api_version": effective_api,
                        "echo": payload
                    }),
                }
            }
        };
        Ok(response)
    }

    async fn log(&self, id: &str, level: LogLevel, message: String) -> Result<(), BoxError> {
        eprintln!("[aetheris:{id}] {:?}: {message}", level);
        Ok(())
    }

    async fn publish(&self, topic: &str, payload: serde_json::Value) -> Result<(), BoxError> {
        let targets: Vec<_> = {
            let sessions = self.sessions.lock().unwrap();
            sessions
                .iter()
                .filter(|(_, s)| s.subscriptions.contains(topic))
                .filter_map(|(id, s)| s.writer.clone().map(|w| (id.clone(), w)))
                .collect()
        };
        let frame = serde_json::to_string(&Frame::Notification(Notification::Event {
            topic: topic.into(),
            payload,
        }))?;
        for (id, writer) in targets {
            let delivery = async {
                let mut writer = writer.lock().await;
                writer.write_all(frame.as_bytes()).await?;
                writer.write_all(b"\n").await?;
                writer.flush().await
            };
            match tokio::time::timeout(std::time::Duration::from_secs(2), delivery).await {
                Ok(Ok(())) => {}
                Ok(Err(error)) => eprintln!("event delivery failed for {id}: {error}"),
                Err(_) => eprintln!("event delivery timeout for {id}"),
            }
        }
        Ok(())
    }

    pub async fn stop(&self, id: &str) -> Result<(), BoxError> {
        let writer = self
            .sessions
            .lock()
            .unwrap()
            .get_mut(id)
            .and_then(|s| s.writer.take());
        if let Some(writer) = writer.as_ref() {
            let mut writer = writer.lock().await;
            let frame = serde_json::to_string(&Frame::Notification(Notification::Stopping {
                reason: "host shutdown".into(),
            }))?;
            let _ = writer.write_all(frame.as_bytes()).await;
            let _ = writer.write_all(b"\n").await;
            let _ = writer.flush().await;
        }
        let mut child = self
            .sessions
            .lock()
            .unwrap()
            .get_mut(id)
            .and_then(|s| s.child.take());
        if let Some(child) = child.as_mut()
            && tokio::time::timeout(
                std::time::Duration::from_secs(self.config.shutdown_timeout_secs.clamp(1, 2)),
                child.wait(),
            )
            .await
            .is_err()
        {
            let _ = child.start_kill();
            let _ = tokio::time::timeout(std::time::Duration::from_secs(1), child.wait()).await;
        }
        self.remove_pid_file(id);
        self.sessions.lock().unwrap().remove(id);
        Ok(())
    }

    pub async fn shutdown(&self) {
        let ids: Vec<_> = self.sessions.lock().unwrap().keys().cloned().collect();
        for id in ids {
            let _ = self.stop(&id).await;
        }
        let socket = self.config.socket_path();
        if socket.exists() {
            let _ = std::fs::remove_file(&socket);
        }
        let pids_dir = self.pids_dir();
        if pids_dir.exists() {
            let _ = std::fs::remove_dir_all(&pids_dir);
        }
    }

    pub async fn reconcile_sessions(self: &Arc<Self>) {
        let safe_mode = read_host_state(&self.config).safe_mode;
        let records = self.installed_records().unwrap_or_default();
        let running: Vec<String> = self.sessions.lock().unwrap().keys().cloned().collect();

        for id in running {
            let keep = !safe_mode
                && records.get(&id).is_some_and(|rec| {
                    rec.state.enabled
                        && !rec.state.quarantined
                        && rec.compatibility.as_ref().is_some_and(|c| c.allowed)
                });
            if !keep {
                let _ = self.stop(&id).await;
            }
        }

        if safe_mode {
            return;
        }
        let to_start: Vec<String> = {
            let sessions = self.sessions.lock().unwrap();
            records
                .iter()
                .filter(|(id, rec)| {
                    !sessions.contains_key(*id)
                        && rec.state.enabled
                        && !rec.state.quarantined
                        && rec.state.approved
                        && rec.compatibility.as_ref().is_some_and(|c| c.allowed)
                })
                .map(|(id, _)| id.clone())
                .collect()
        };
        for id in to_start {
            if let Err(e) = self.start(&id).await {
                eprintln!("cannot start {id}: {e}");
            }
        }
    }

    pub async fn supervise(self: Arc<Self>) {
        self.reconcile_sessions().await;
        let mut interval = tokio::time::interval(std::time::Duration::from_secs(1));
        loop {
            tokio::select! {
                _ = interval.tick() => {}
                _ = self.changed.notified() => {
                    self.reconcile_sessions().await;
                }
            }
            let exited: Vec<_> = {
                let mut sessions = self.sessions.lock().unwrap();
                sessions
                    .iter_mut()
                    .filter_map(|(id, s)| {
                        s.child
                            .as_mut()
                            .and_then(|c| c.try_wait().ok().flatten())
                            .map(|status| (id.clone(), status))
                    })
                    .collect()
            };
            for (id, status) in exited {
                self.remove_pid_file(&id);
                let (manifest, mut state, effective_api) = {
                    let mut sessions = self.sessions.lock().unwrap();
                    let Some(s) = sessions.remove(&id) else {
                        continue;
                    };
                    (s.manifest, s.state, s.effective_api)
                };
                // Re-read persistent state so an intentional disable/uninstall/quarantine is never restarted.
                let latest_state = read_state(&self.config, &id);
                if !self.config.install_dir(&id).exists()
                    || !latest_state.enabled
                    || latest_state.quarantined
                    || read_host_state(&self.config).safe_mode
                {
                    continue;
                }
                eprintln!("plugin {id} exited: {status}");
                if state.restarts < self.config.max_restarts && state.enabled && !state.quarantined
                {
                    state.restarts += 1;
                    state.last_error = Some(PluginErrorRecord {
                        code: "process_exited".into(),
                        message: format!("插件进程异常退出（{status}），正在尝试第 {} 次重启", state.restarts),
                        timestamp_unix: now_unix(),
                        recoverable: true,
                    });
                    let _ = write_state(&self.config, &id, &state);
                    tokio::time::sleep(std::time::Duration::from_secs(
                        self.config.restart_delay_secs,
                    ))
                    .await;
                    let recheck = read_state(&self.config, &id);
                    if !self.config.install_dir(&id).exists()
                        || !recheck.enabled
                        || recheck.quarantined
                        || read_host_state(&self.config).safe_mode
                    {
                        continue;
                    }
                    self.sessions.lock().unwrap().insert(
                        id.clone(),
                        Session {
                            manifest: manifest.clone(),
                            effective_api,
                            state,
                            child: None,
                            writer: None,
                            subscriptions: BTreeSet::new(),
                        },
                    );
                    let _ = self.spawn(&id, manifest).await;
                } else {
                    self.record_plugin_error(
                        &id,
                        &mut state,
                        "crash_loop_quarantined",
                        "插件连续异常退出，已自动隔离停用",
                        false,
                    );
                }
            }
        }
    }
}

pub fn remote(code: &str, message: &str, retryable: bool) -> serde_json::Value {
    serde_json::json!({"code":code,"message":message,"retryable":retryable})
}
