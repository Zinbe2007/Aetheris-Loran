use crate::inspect::{compute_sha256, run_preflight};
use crate::model::{
    JobState, JobStatus, PreflightReport, UpdateConfig, UpdateError, VersionRelation,
    is_effective_root, now_epoch_secs, validate_job_id,
};
use crate::snapshot::create_lightweight_snapshot;
use std::collections::VecDeque;
use std::fs::{self, File};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

const MAX_LOG_TAIL_LINES: usize = 60;

pub fn ensure_state_dirs(cfg: &UpdateConfig) -> Result<(), UpdateError> {
    fs::create_dir_all(cfg.jobs_dir())?;
    let _ = fs::set_permissions(&cfg.state_dir, fs::Permissions::from_mode(0o755));
    let _ = fs::set_permissions(cfg.jobs_dir(), fs::Permissions::from_mode(0o755));
    Ok(())
}

pub fn write_job_status(cfg: &UpdateConfig, status: &JobStatus) -> Result<(), UpdateError> {
    validate_job_id(&status.job_id)?;
    ensure_state_dirs(cfg)?;
    let target = cfg.job_status_path(&status.job_id);
    let tmp = cfg
        .jobs_dir()
        .join(format!(".{}.tmp.{}", status.job_id, std::process::id()));
    let payload = serde_json::to_string_pretty(status)?;
    {
        let mut f = File::create(&tmp)?;
        f.write_all(payload.as_bytes())?;
        f.sync_all()?;
    }
    let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o644));
    fs::rename(&tmp, &target)?;

    // Also update a readable pointer to the latest job ID.
    let latest_tmp = cfg.jobs_dir().join(format!(".latest.tmp.{}", std::process::id()));
    let latest = cfg.jobs_dir().join("latest.id");
    if fs::write(&latest_tmp, status.job_id.as_bytes()).is_ok() {
        let _ = fs::set_permissions(&latest_tmp, fs::Permissions::from_mode(0o644));
        let _ = fs::rename(&latest_tmp, &latest);
    }
    Ok(())
}

pub fn read_job_status(cfg: &UpdateConfig, job_id: Option<&str>) -> Result<JobStatus, UpdateError> {
    let resolved_id = match job_id {
        Some(id) if !id.trim().is_empty() => {
            let trimmed = id.trim();
            validate_job_id(trimmed)?;
            trimmed.to_string()
        }
        _ => {
            let latest_path = cfg.jobs_dir().join("latest.id");
            match fs::read_to_string(latest_path) {
                Ok(raw) => {
                    let trimmed = raw.trim().to_string();
                    if trimmed.is_empty() {
                        return Ok(JobStatus::idle());
                    }
                    validate_job_id(&trimmed)?;
                    trimmed
                }
                Err(_) => return Ok(JobStatus::idle()),
            }
        }
    };

    let path = cfg.job_status_path(&resolved_id);
    if !path.is_file() {
        return Ok(JobStatus::idle());
    }
    let raw = fs::read_to_string(path)?;
    let status: JobStatus = serde_json::from_str(&raw)?;
    Ok(status)
}

/// Copies the validated package into a root-owned staging file to eliminate
/// TOCTOU swap races between preflight and `pacman -U`, then verifies SHA-256
/// on the staged copy itself.
pub fn stage_package(
    cfg: &UpdateConfig,
    job_id: &str,
    src_pkg: &Path,
    expected_sha256: &str,
) -> Result<PathBuf, UpdateError> {
    validate_job_id(job_id)?;
    let staging_dir = cfg.staging_dir();
    fs::create_dir_all(&staging_dir)?;
    let _ = fs::set_permissions(&staging_dir, fs::Permissions::from_mode(0o700));

    let dst = staging_dir.join(format!("{job_id}.pkg.tar.zst"));
    fs::copy(src_pkg, &dst)?;
    let _ = fs::set_permissions(&dst, fs::Permissions::from_mode(0o600));

    let staged_sha = compute_sha256(&dst)?;
    if staged_sha != expected_sha256 {
        let _ = fs::remove_file(&dst);
        return Err(UpdateError::ChecksumFailed(
            "包文件在校验后发生变化，已中止升级".to_string(),
        ));
    }
    Ok(dst)
}

/// Strict safety check on the exact pacman arguments we are allowed to emit.
/// Never contains `-R*`, `--overwrite`, `--nodeps`, or `--force`.
pub fn build_safe_pacman_args(cfg: &UpdateConfig, pkg_path: &Path) -> Vec<String> {
    let mut args = vec![
        "-U".to_string(),
        "--needed".to_string(),
        "--noconfirm".to_string(),
    ];
    if !is_effective_root() {
        if cfg.root_dir != Path::new("/") {
            args.push("--root".to_string());
            args.push(cfg.root_dir.display().to_string());
        }
        if cfg.db_path != Path::new("/var/lib/pacman") {
            args.push("--dbpath".to_string());
            args.push(cfg.db_path.display().to_string());
        }
    }
    args.push(pkg_path.display().to_string());
    args
}

fn classify_pacman_failure(lines: &[String]) -> UpdateError {
    let joined = lines.join("\n");
    let lower = joined.to_ascii_lowercase();
    if lower.contains("exists in filesystem")
        || lower.contains("conflicting files")
        || lower.contains("file conflict")
        || lower.contains("untracked")
    {
        return UpdateError::TransactionConflict(
            lines
                .iter()
                .rev()
                .take(4)
                .rev()
                .cloned()
                .collect::<Vec<_>>()
                .join(" | "),
        );
    }
    if lower.contains("unable to lock database") || lower.contains("db.lck") {
        return UpdateError::DatabaseLocked;
    }
    let summary = lines
        .iter()
        .rev()
        .find(|l| !l.trim().is_empty())
        .cloned()
        .unwrap_or_else(|| "pacman 事务未成功提交".to_string());
    UpdateError::TransactionFailed(summary)
}

fn push_log_line(buf: &mut VecDeque<String>, line: String) {
    let clean = line.trim_end().to_string();
    if clean.is_empty() {
        return;
    }
    if buf.len() >= MAX_LOG_TAIL_LINES {
        buf.pop_front();
    }
    buf.push_back(clean);
}

fn estimate_progress(line: &str, current: u8) -> u8 {
    let l = line.to_ascii_lowercase();
    if l.contains("loading packages") {
        35
    } else if l.contains("resolving dependencies") {
        42
    } else if l.contains("looking for conflicting") {
        50
    } else if l.contains("checking keys in keyring") || l.contains("checking package integrity") {
        60
    } else if l.contains("loading package files") {
        68
    } else if l.contains("checking for file conflicts") {
        76
    } else if l.contains("checking available disk space") {
        82
    } else if l.contains("processing package changes")
        || l.contains("upgrading ")
        || l.contains("installing ")
        || l.contains("downgrading ")
        || l.contains("reinstalling ")
    {
        88
    } else if l.contains("running post-transaction hooks") {
        94
    } else {
        current
    }
}

/// Executes the full preflight + snapshot + safe `pacman -U --needed` transaction
/// synchronously inside the detached worker process, updating the status file atomically.
pub fn execute_worker(
    cfg: &UpdateConfig,
    job_id: &str,
    pkg_path: &Path,
    expected_sha256: &str,
    allow_downgrade: bool,
    cleanup_staging: bool,
) -> Result<JobStatus, UpdateError> {
    validate_job_id(job_id)?;

    let mut status = JobStatus {
        job_id: job_id.to_string(),
        state: JobState::Preflighting,
        phase: "preflight".to_string(),
        progress: 10,
        message: "正在复核更新包安全性与完整性...".to_string(),
        pkgname: "aetheris-loran".to_string(),
        old_version: None,
        new_version: None,
        package_path: Some(pkg_path.display().to_string()),
        snapshot_dir: None,
        error_code: None,
        error_message: None,
        log_tail: Vec::new(),
        updated_at_epoch_secs: now_epoch_secs(),
        restart_recommended: false,
        is_noop_up_to_date: false,
    };
    write_job_status(cfg, &status)?;

    let finish_err = |status: &mut JobStatus, err: UpdateError| -> UpdateError {
        status.state = JobState::Failed;
        status.phase = "failed".to_string();
        status.error_code = Some(err.code().to_string());
        status.error_message = Some(err.to_string());
        status.message = err.to_string();
        status.updated_at_epoch_secs = now_epoch_secs();
        let _ = write_job_status(cfg, status);
        if cleanup_staging && pkg_path.starts_with(cfg.staging_dir()) {
            let _ = fs::remove_file(pkg_path);
        }
        err
    };

    // 1. Re-verify package integrity & metadata independently inside the worker.
    let report: PreflightReport = match run_preflight(cfg, pkg_path) {
        Ok(r) => r,
        Err(e) => return Err(finish_err(&mut status, e)),
    };
    status.pkgname = report.pkgname.clone();
    status.old_version = report.current_version.clone();
    status.new_version = Some(report.candidate_version.clone());

    if !expected_sha256.is_empty() && report.checksum.actual_sha256 != expected_sha256 {
        return Err(finish_err(
            &mut status,
            UpdateError::ChecksumFailed("暂存包校验和与预检结果不一致，已中止".to_string()),
        ));
    }
    if !report.ok {
        let msg = report
            .error_message
            .clone()
            .unwrap_or_else(|| "预检未通过".to_string());
        return Err(finish_err(
            &mut status,
            match report.error_code.as_deref() {
                Some("CHECKSUM_FAILED") => UpdateError::ChecksumFailed(msg),
                Some("PACKAGE_NOT_ALLOWED") => UpdateError::PackageNotAllowed(msg),
                Some("ARCH_MISMATCH") => UpdateError::ArchMismatch(report.arch),
                Some("DATABASE_LOCKED") => UpdateError::DatabaseLocked,
                Some("INSUFFICIENT_SPACE") => UpdateError::InsufficientSpace(msg),
                _ => UpdateError::TransactionFailed(msg),
            },
        ));
    }
    if report.requires_downgrade_confirm && !allow_downgrade {
        return Err(finish_err(
            &mut status,
            UpdateError::DowngradeBlocked {
                installed: report.current_version.unwrap_or_else(|| "未知".to_string()),
                candidate: report.candidate_version,
            },
        ));
    }

    // 2. Lightweight config/metadata snapshot before invoking pacman.
    status.state = JobState::Snapshotting;
    status.phase = "snapshot".to_string();
    status.progress = 25;
    status.message = "正在保存轻量级配置快照与版本回滚记录...".to_string();
    status.updated_at_epoch_secs = now_epoch_secs();
    write_job_status(cfg, &status)?;

    let snap = match create_lightweight_snapshot(
        cfg,
        job_id,
        &report.pkgname,
        report.current_version.as_deref(),
        &report.candidate_version,
        pkg_path,
        &report.checksum.actual_sha256,
    ) {
        Ok(s) => s,
        Err(e) => return Err(finish_err(&mut status, e)),
    };
    status.snapshot_dir = Some(snap.snapshot_dir.clone());

    // 3. Execute safe in-place `pacman -U --needed --noconfirm`.
    status.state = JobState::Installing;
    status.phase = "installing".to_string();
    status.progress = 32;
    status.message = format!(
        "正在就地更新 {} ({} → {})...",
        report.pkgname,
        report.current_version.as_deref().unwrap_or("未安装"),
        report.candidate_version
    );
    status.updated_at_epoch_secs = now_epoch_secs();
    write_job_status(cfg, &status)?;

    let args = build_safe_pacman_args(cfg, pkg_path);
    let mut cmd = Command::new(&cfg.pacman_cmd);
    cmd.args(&args)
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => {
            return Err(finish_err(
                &mut status,
                UpdateError::TransactionFailed(format!("启动 pacman 失败: {e}")),
            ));
        }
    };

    let mut log_buf = VecDeque::with_capacity(MAX_LOG_TAIL_LINES);
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();

    // Drain stdout and stderr in separate reader threads so pipes can never deadlock.
    let err_thread = stderr.map(|pipe| {
        std::thread::spawn(move || {
            let mut lines = Vec::new();
            let reader = BufReader::new(pipe);
            for line in reader.lines().map_while(Result::ok) {
                lines.push(line);
            }
            lines
        })
    });

    if let Some(pipe) = stdout {
        let reader = BufReader::new(pipe);
        for line in reader.lines().map_while(Result::ok) {
            let next_prog = estimate_progress(&line, status.progress);
            push_log_line(&mut log_buf, line);
            if next_prog != status.progress || log_buf.len() % 3 == 0 {
                status.progress = next_prog;
                status.log_tail = log_buf.iter().cloned().collect();
                status.updated_at_epoch_secs = now_epoch_secs();
                let _ = write_job_status(cfg, &status);
            }
        }
    }

    let exit = match child.wait() {
        Ok(s) => s,
        Err(e) => {
            return Err(finish_err(
                &mut status,
                UpdateError::TransactionFailed(format!("等待 pacman 事务结束失败: {e}")),
            ));
        }
    };

    if let Some(handle) = err_thread
        && let Ok(err_lines) = handle.join()
    {
        for line in err_lines {
            push_log_line(&mut log_buf, line);
        }
    }

    status.log_tail = log_buf.iter().cloned().collect();

    if cleanup_staging && pkg_path.starts_with(cfg.staging_dir()) {
        let _ = fs::remove_file(pkg_path);
    }

    if !exit.success() {
        let all_lines: Vec<String> = log_buf.into_iter().collect();
        return Err(finish_err(&mut status, classify_pacman_failure(&all_lines)));
    }

    let joined_lower = status.log_tail.join("\n").to_ascii_lowercase();
    let is_noop = report.version_relation == VersionRelation::Reinstall
        && (joined_lower.contains("is up to date -- skipping")
            || joined_lower.contains("nothing to do"));

    status.state = JobState::Succeeded;
    status.phase = "succeeded".to_string();
    status.progress = 100;
    status.is_noop_up_to_date = is_noop;
    status.restart_recommended = !is_noop;
    status.message = if is_noop {
        format!("当前已是 {}，无需重复安装", report.candidate_version)
    } else {
        format!(
            "已成功就地更新至 {}，全部用户资料、设置与插件已保留",
            report.candidate_version
        )
    };
    status.updated_at_epoch_secs = now_epoch_secs();
    write_job_status(cfg, &status)?;
    Ok(status)
}

/// Launches `worker-exec` detached from the caller process group/cgroup so
/// upgrading `appAetherisLoran` or closing the Shell can never interrupt pacman.
pub fn spawn_detached_worker(
    cfg: &UpdateConfig,
    job_id: &str,
    staged_pkg: &Path,
    sha256: &str,
    allow_downgrade: bool,
) -> Result<(), UpdateError> {
    let self_exe = std::env::current_exe()
        .map_err(|e| UpdateError::TransactionFailed(format!("无法定位 aetheris-update: {e}")))?;

    let mut worker_args = vec![
        "worker-exec".to_string(),
        "--job-id".to_string(),
        job_id.to_string(),
        "--package".to_string(),
        staged_pkg.display().to_string(),
        "--sha256".to_string(),
        sha256.to_string(),
        "--cleanup-staging".to_string(),
    ];
    if allow_downgrade {
        worker_args.push("--allow-downgrade".to_string());
    }

    // Prefer systemd transient unit with KillMode=process when running as root under systemd.
    let use_systemd = cfg.allow_systemd_run
        && is_effective_root()
        && Path::new("/run/systemd/system").is_dir()
        && Path::new(&cfg.systemd_run_cmd).is_file();

    if use_systemd {
        let unit_name = format!("aetheris-local-update-{job_id}");
        let status = Command::new(&cfg.systemd_run_cmd)
            .args([
                "--unit",
                &unit_name,
                "--collect",
                "--no-block",
                "--property=KillMode=process",
                "--property=StandardOutput=journal",
                "--property=StandardError=journal",
                "--",
            ])
            .arg(&self_exe)
            .args(&worker_args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();

        if let Ok(s) = status
            && s.success()
        {
            return Ok(());
        }
    }

    // Fallback: detached session (`setsid`) so parent death never kills the worker.
    let mut cmd = Command::new(&self_exe);
    cmd.args(&worker_args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    #[allow(unsafe_code)]
    unsafe {
        cmd.pre_exec(|| {
            libc::setsid();
            Ok(())
        });
    }
    cmd.spawn()
        .map_err(|e| UpdateError::TransactionFailed(format!("启动独立更新工作进程失败: {e}")))?;
    Ok(())
}
