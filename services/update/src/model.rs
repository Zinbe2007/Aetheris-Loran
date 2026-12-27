use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use thiserror::Error;

pub const ALLOWED_PACKAGES: &[&str] = &["aetheris-loran"];
pub const ALLOWED_ARCHES: &[&str] = &["x86_64"];
pub const SNAPSHOT_SCHEMA: &str = "aetheris-update-snapshot-v1";
pub const MAX_BACKUP_FILE_BYTES: u64 = 2 * 1024 * 1024;
pub const MAX_BACKUP_TOTAL_BYTES: u64 = 16 * 1024 * 1024;
pub const MIN_ROOT_FREE_BYTES: u64 = 128 * 1024 * 1024;
pub const ROOT_MARGIN_BYTES: u64 = 64 * 1024 * 1024;
pub const TEMP_MARGIN_BYTES: u64 = 32 * 1024 * 1024;
pub const MAX_KEPT_SNAPSHOTS: usize = 5;

pub const SYSTEM_BACKUP_FILES: &[&str] = &[
    "etc/aetheris/aetheris.toml",
    "etc/aetheris/system-info.toml",
    "etc/sddm.conf.d/90-aetheris.conf",
];

#[derive(Debug, Error)]
pub enum UpdateError {
    #[error("输入路径不存在或无法访问: {0}")]
    PathNotFound(String),
    #[error("无法读取文件或目录: {0}")]
    NotReadable(String),
    #[error("不支持的更新包格式（仅支持 Arch Linux .pkg.tar.zst 本地包）: {0}")]
    UnsupportedFormat(String),
    #[error("更新目录未找到可用的 .pkg.tar.zst 包: {0}")]
    NoPackageInDir(String),
    #[error("更新目录包含多个 .pkg.tar.zst 包且未通过 manifest.json 指定目标包: {0}")]
    AmbiguousPackageDir(String),
    #[error("更新包归档损坏或无效: {0}")]
    InvalidArchive(String),
    #[error("无法读取更新包元数据 (.PKGINFO): {0}")]
    InvalidMetadata(String),
    #[error("包名不在 Aetheris 允许白名单内: {0}")]
    PackageNotAllowed(String),
    #[error("架构不匹配: 仅支持 x86_64，实际为 {0}")]
    ArchMismatch(String),
    #[error("SHA-256 校验失败: {0}")]
    ChecksumFailed(String),
    #[error("检测到版本降级 ({installed} → {candidate})，需要用户明确二次确认后才允许执行")]
    DowngradeBlocked {
        installed: String,
        candidate: String,
    },
    #[error("目标磁盘或临时空间不足: {0}")]
    InsufficientSpace(String),
    #[error("软件包数据库正被占用 (db.lck)，请等待其他 pacman 任务结束后再试")]
    DatabaseLocked,
    #[error("检测到未追踪文件冲突或包冲突，已安全中止且未修改原系统: {0}")]
    TransactionConflict(String),
    #[error("更新事务执行失败: {0}")]
    TransactionFailed(String),
    #[error("无效的任务 ID: {0}")]
    InvalidJobId(String),
    #[error("权限不足或授权被取消: {0}")]
    AuthorizationFailed(String),
    #[error("IO 错误: {0}")]
    Io(#[from] std::io::Error),
    #[error("JSON 解析/序列化错误: {0}")]
    Json(#[from] serde_json::Error),
}

impl UpdateError {
    pub fn code(&self) -> &'static str {
        match self {
            UpdateError::PathNotFound(_) => "PATH_NOT_FOUND",
            UpdateError::NotReadable(_) => "NOT_READABLE",
            UpdateError::UnsupportedFormat(_) => "UNSUPPORTED_FORMAT",
            UpdateError::NoPackageInDir(_) => "NO_PACKAGE_IN_DIR",
            UpdateError::AmbiguousPackageDir(_) => "AMBIGUOUS_PACKAGE_DIR",
            UpdateError::InvalidArchive(_) => "INVALID_ARCHIVE",
            UpdateError::InvalidMetadata(_) => "INVALID_METADATA",
            UpdateError::PackageNotAllowed(_) => "PACKAGE_NOT_ALLOWED",
            UpdateError::ArchMismatch(_) => "ARCH_MISMATCH",
            UpdateError::ChecksumFailed(_) => "CHECKSUM_FAILED",
            UpdateError::DowngradeBlocked { .. } => "DOWNGRADE_BLOCKED",
            UpdateError::InsufficientSpace(_) => "INSUFFICIENT_SPACE",
            UpdateError::DatabaseLocked => "DATABASE_LOCKED",
            UpdateError::TransactionConflict(_) => "TRANSACTION_CONFLICT",
            UpdateError::TransactionFailed(_) => "TRANSACTION_FAILED",
            UpdateError::InvalidJobId(_) => "INVALID_JOB_ID",
            UpdateError::AuthorizationFailed(_) => "AUTHORIZATION_FAILED",
            UpdateError::Io(_) => "IO_ERROR",
            UpdateError::Json(_) => "JSON_ERROR",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UpdateSourceKind {
    Local,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VersionRelation {
    Upgrade,
    Reinstall,
    Downgrade,
    FreshInstall,
}

impl VersionRelation {
    pub fn label_zh(&self) -> &'static str {
        match self {
            VersionRelation::Upgrade => "版本升级",
            VersionRelation::Reinstall => "相同版本（已安装）",
            VersionRelation::Downgrade => "版本降级（高风险）",
            VersionRelation::FreshInstall => "首次安装",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ChecksumStatus {
    Verified,
    NotProvided,
    Failed,
}

impl ChecksumStatus {
    pub fn label_zh(&self) -> &'static str {
        match self {
            ChecksumStatus::Verified => "SHA-256 校验通过",
            ChecksumStatus::NotProvided => "未附带校验文件",
            ChecksumStatus::Failed => "SHA-256 校验失败",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PackageMetadata {
    pub pkgname: String,
    pub pkgver: String,
    pub arch: String,
    pub pkgdesc: String,
    pub installed_size_bytes: u64,
    pub backup_entries: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChecksumReport {
    pub status: ChecksumStatus,
    pub actual_sha256: String,
    pub expected_sha256: Option<String>,
    pub checksum_file: Option<String>,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SpaceCheck {
    pub ok: bool,
    pub root_available_bytes: u64,
    pub root_required_bytes: u64,
    pub temp_available_bytes: u64,
    pub temp_required_bytes: u64,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PreflightCheckItem {
    pub id: String,
    pub label: String,
    pub passed: bool,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PreflightReport {
    pub ok: bool,
    pub can_apply: bool,
    pub requires_downgrade_confirm: bool,
    pub source_kind: UpdateSourceKind,
    pub input_path: String,
    pub package_path: String,
    pub package_file_name: String,
    pub package_file_size_bytes: u64,
    pub manifest_path: Option<String>,
    pub pkgname: String,
    pub current_version: Option<String>,
    pub candidate_version: String,
    pub arch: String,
    pub pkgdesc: String,
    pub installed_size_bytes: u64,
    pub backup_entries: Vec<String>,
    pub version_relation: VersionRelation,
    pub version_relation_label: String,
    pub checksum: ChecksumReport,
    pub space: SpaceCheck,
    pub db_locked: bool,
    pub checks: Vec<PreflightCheckItem>,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupFileEntry {
    pub relative_path: String,
    pub sha256: String,
    pub size_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupRecord {
    pub schema: String,
    pub job_id: String,
    pub created_at_epoch_secs: u64,
    pub pkgname: String,
    pub old_version: Option<String>,
    pub new_version: String,
    pub candidate_package_path: String,
    pub candidate_sha256: String,
    pub snapshot_dir: String,
    pub backed_up_files: Vec<BackupFileEntry>,
    pub skipped_files: Vec<String>,
    pub rollback_hint: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum JobState {
    Idle,
    Preflighting,
    Snapshotting,
    Installing,
    Succeeded,
    Failed,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct JobStatus {
    pub job_id: String,
    pub state: JobState,
    pub phase: String,
    pub progress: u8,
    pub message: String,
    pub pkgname: String,
    pub old_version: Option<String>,
    pub new_version: Option<String>,
    pub package_path: Option<String>,
    pub snapshot_dir: Option<String>,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
    pub log_tail: Vec<String>,
    pub updated_at_epoch_secs: u64,
    pub restart_recommended: bool,
    pub is_noop_up_to_date: bool,
}

impl JobStatus {
    pub fn idle() -> Self {
        Self {
            job_id: String::new(),
            state: JobState::Idle,
            phase: "idle".to_string(),
            progress: 0,
            message: String::new(),
            pkgname: "aetheris-loran".to_string(),
            old_version: None,
            new_version: None,
            package_path: None,
            snapshot_dir: None,
            error_code: None,
            error_message: None,
            log_tail: Vec::new(),
            updated_at_epoch_secs: now_epoch_secs(),
            restart_recommended: false,
            is_noop_up_to_date: false,
        }
    }
}

#[derive(Debug, Clone)]
pub struct UpdateConfig {
    pub root_dir: PathBuf,
    pub db_path: PathBuf,
    pub state_dir: PathBuf,
    pub temp_dir: PathBuf,
    pub pacman_cmd: String,
    pub vercmp_cmd: String,
    pub bsdtar_cmd: String,
    pub systemd_run_cmd: String,
    pub allow_systemd_run: bool,
    pub min_root_free_bytes: u64,
    pub root_margin_bytes: u64,
    pub temp_margin_bytes: u64,
}

impl UpdateConfig {
    /// Production defaults. Always used unconditionally when euid == 0.
    pub fn production() -> Self {
        Self {
            root_dir: PathBuf::from("/"),
            db_path: PathBuf::from("/var/lib/pacman"),
            state_dir: PathBuf::from("/var/lib/aetheris-update"),
            temp_dir: PathBuf::from("/var/cache/pacman/pkg"),
            pacman_cmd: "/usr/bin/pacman".to_string(),
            vercmp_cmd: "/usr/bin/vercmp".to_string(),
            bsdtar_cmd: "/usr/bin/bsdtar".to_string(),
            systemd_run_cmd: "/usr/bin/systemd-run".to_string(),
            allow_systemd_run: true,
            min_root_free_bytes: MIN_ROOT_FREE_BYTES,
            root_margin_bytes: ROOT_MARGIN_BYTES,
            temp_margin_bytes: TEMP_MARGIN_BYTES,
        }
    }

    /// Reads optional test overrides ONLY when NOT running as root (euid != 0).
    /// When running as root (privileged helper), environment overrides are strictly
    /// ignored so callers can never redirect commands or paths.
    pub fn from_runtime_env() -> Self {
        let mut cfg = Self::production();
        if is_effective_root() {
            return cfg;
        }
        if let Ok(v) = std::env::var("AETHERIS_UPDATE_ROOT_DIR")
            && !v.trim().is_empty()
        {
            cfg.root_dir = PathBuf::from(v.trim());
        }
        if let Ok(v) = std::env::var("AETHERIS_UPDATE_DB_PATH")
            && !v.trim().is_empty()
        {
            cfg.db_path = PathBuf::from(v.trim());
        }
        if let Ok(v) = std::env::var("AETHERIS_UPDATE_STATE_DIR")
            && !v.trim().is_empty()
        {
            cfg.state_dir = PathBuf::from(v.trim());
        }
        if let Ok(v) = std::env::var("AETHERIS_UPDATE_TEMP_DIR")
            && !v.trim().is_empty()
        {
            cfg.temp_dir = PathBuf::from(v.trim());
        }
        if let Ok(v) = std::env::var("AETHERIS_UPDATE_PACMAN_CMD")
            && !v.trim().is_empty()
        {
            cfg.pacman_cmd = v.trim().to_string();
        }
        if let Ok(v) = std::env::var("AETHERIS_UPDATE_VERCMP_CMD")
            && !v.trim().is_empty()
        {
            cfg.vercmp_cmd = v.trim().to_string();
        }
        if let Ok(v) = std::env::var("AETHERIS_UPDATE_BSDTAR_CMD")
            && !v.trim().is_empty()
        {
            cfg.bsdtar_cmd = v.trim().to_string();
        }
        if let Ok(v) = std::env::var("AETHERIS_UPDATE_SYSTEMD_RUN")
            && (v == "0" || v.eq_ignore_ascii_case("false"))
        {
            cfg.allow_systemd_run = false;
        }
        cfg
    }

    pub fn jobs_dir(&self) -> PathBuf {
        self.state_dir.join("jobs")
    }

    pub fn snapshots_dir(&self) -> PathBuf {
        self.state_dir.join("snapshots")
    }

    pub fn staging_dir(&self) -> PathBuf {
        self.state_dir.join("staging")
    }

    pub fn job_status_path(&self, job_id: &str) -> PathBuf {
        self.jobs_dir().join(format!("{job_id}.json"))
    }
}

pub fn is_effective_root() -> bool {
    #[allow(unsafe_code)]
    unsafe {
        libc::geteuid() == 0
    }
}

pub fn now_epoch_secs() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub fn validate_job_id(job_id: &str) -> Result<(), UpdateError> {
    if job_id.len() < 4 || job_id.len() > 64 {
        return Err(UpdateError::InvalidJobId(job_id.to_string()));
    }
    if !job_id
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        return Err(UpdateError::InvalidJobId(job_id.to_string()));
    }
    Ok(())
}

pub fn generate_job_id() -> String {
    let ts = now_epoch_secs();
    let pid = std::process::id();
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.subsec_nanos())
        .unwrap_or(0);
    format!("upd-{ts}-{pid}-{:06x}", nanos & 0x00ff_ffff)
}
