use aetheris_update::inspect::{query_installed_version, run_preflight};
use aetheris_update::model::{
    JobState, JobStatus, UpdateConfig, UpdateError, generate_job_id, is_effective_root,
    now_epoch_secs, validate_job_id,
};
use aetheris_update::transaction::{
    execute_worker, read_job_status, spawn_detached_worker, stage_package, write_job_status,
};
use serde_json::json;
use std::path::{Path, PathBuf};
use std::process::Command;

fn print_json<T: serde::Serialize>(val: &T) {
    if let Ok(s) = serde_json::to_string_pretty(val) {
        println!("{s}");
    }
}

fn print_error_json(err: &UpdateError) {
    print_json(&json!({
        "ok": false,
        "error_code": err.code(),
        "error_message": err.to_string(),
    }));
}

fn arg_value(args: &[String], flag: &str) -> Option<String> {
    let mut i = 0;
    while i + 1 < args.len() {
        if args[i] == flag {
            return Some(args[i + 1].clone());
        }
        i += 1;
    }
    None
}

fn has_flag(args: &[String], flag: &str) -> bool {
    args.iter().any(|a| a == flag)
}

fn cmd_version(cfg: &UpdateConfig) {
    let installed = query_installed_version(cfg, "aetheris-loran");
    print_json(&json!({
        "ok": true,
        "pkgname": "aetheris-loran",
        "installed_version": installed,
        "display_version": installed.clone().unwrap_or_else(|| env!("CARGO_PKG_VERSION").to_string()),
    }));
}

fn cmd_preflight(cfg: &UpdateConfig, args: &[String]) -> i32 {
    let Some(path_str) = arg_value(args, "--path") else {
        print_error_json(&UpdateError::PathNotFound("缺少 --path 参数".to_string()));
        return 2;
    };
    match run_preflight(cfg, Path::new(&path_str)) {
        Ok(report) => {
            print_json(&report);
            if report.ok { 0 } else { 1 }
        }
        Err(err) => {
            print_error_json(&err);
            1
        }
    }
}

fn cmd_status(cfg: &UpdateConfig, args: &[String]) -> i32 {
    let job_id = arg_value(args, "--job-id");
    match read_job_status(cfg, job_id.as_deref()) {
        Ok(status) => {
            print_json(&status);
            0
        }
        Err(err) => {
            print_error_json(&err);
            1
        }
    }
}

/// Unprivileged entrypoint invoked by the Qt Shell bridge.
/// Validates preflight first, then invokes `pkexec /usr/bin/aetheris-update helper-exec`
/// which performs full independent validation as root and launches a detached worker.
fn cmd_apply(cfg: &UpdateConfig, args: &[String]) -> i32 {
    let Some(path_str) = arg_value(args, "--path") else {
        print_error_json(&UpdateError::PathNotFound("缺少 --path 参数".to_string()));
        return 2;
    };
    let allow_downgrade = has_flag(args, "--allow-downgrade");
    let dry_run = has_flag(args, "--dry-run");
    let input = PathBuf::from(&path_str);

    let report = match run_preflight(cfg, &input) {
        Ok(r) => r,
        Err(err) => {
            print_error_json(&err);
            return 1;
        }
    };
    if !report.ok {
        print_json(&report);
        return 1;
    }
    if report.requires_downgrade_confirm && !allow_downgrade {
        print_error_json(&UpdateError::DowngradeBlocked {
            installed: report.current_version.unwrap_or_else(|| "未知".to_string()),
            candidate: report.candidate_version,
        });
        return 1;
    }

    let job_id = arg_value(args, "--job-id").unwrap_or_else(generate_job_id);
    if let Err(err) = validate_job_id(&job_id) {
        print_error_json(&err);
        return 2;
    }

    if dry_run {
        print_json(&json!({
            "ok": true,
            "dry_run": true,
            "job_id": job_id,
            "package_path": report.package_path,
            "sha256": report.checksum.actual_sha256,
            "current_version": report.current_version,
            "candidate_version": report.candidate_version,
            "requires_downgrade_confirm": report.requires_downgrade_confirm,
        }));
        return 0;
    }

    // In direct/isolated non-root test mode with custom root/pacman overrides, run directly
    // without pkexec so we never touch the host system during automated tests.
    let is_isolated_test = !is_effective_root()
        && (cfg.root_dir != Path::new("/") || cfg.pacman_cmd != "/usr/bin/pacman");
    if is_isolated_test {
        let mut cmd_args = vec![
            "helper-exec".to_string(),
            "--job-id".to_string(),
            job_id.clone(),
            "--path".to_string(),
            report.package_path.clone(),
        ];
        if allow_downgrade {
            cmd_args.push("--allow-downgrade".to_string());
        }
        let self_exe = match std::env::current_exe() {
            Ok(p) => p,
            Err(e) => {
                print_error_json(&UpdateError::Io(e));
                return 1;
            }
        };
        let out = Command::new(self_exe).args(&cmd_args).output();
        match out {
            Ok(o) if o.status.success() => {
                let s = String::from_utf8_lossy(&o.stdout);
                print!("{}", s);
                return 0;
            }
            Ok(o) => {
                let s = String::from_utf8_lossy(&o.stdout);
                let e = String::from_utf8_lossy(&o.stderr);
                if !s.trim().is_empty() {
                    print!("{}", s);
                } else {
                    print_error_json(&UpdateError::TransactionFailed(e.trim().to_string()));
                }
                return 1;
            }
            Err(e) => {
                print_error_json(&UpdateError::TransactionFailed(e.to_string()));
                return 1;
            }
        }
    }

    // Production path: invoke privileged helper via pkexec (polkit action io.aetheris.update.apply-local).
    let helper_bin = if Path::new("/usr/bin/aetheris-update").is_file() {
        PathBuf::from("/usr/bin/aetheris-update")
    } else {
        match std::env::current_exe() {
            Ok(p) => p,
            Err(e) => {
                print_error_json(&UpdateError::Io(e));
                return 1;
            }
        }
    };

    let mut pk_args = vec![
        helper_bin.display().to_string(),
        "helper-exec".to_string(),
        "--job-id".to_string(),
        job_id.clone(),
        "--path".to_string(),
        report.package_path.clone(),
    ];
    if allow_downgrade {
        pk_args.push("--allow-downgrade".to_string());
    }

    let out = match Command::new("/usr/bin/pkexec").args(&pk_args).output() {
        Ok(o) => o,
        Err(e) => {
            print_error_json(&UpdateError::AuthorizationFailed(format!(
                "无法调用 pkexec 进行管理员授权: {e}"
            )));
            return 1;
        }
    };

    if out.status.success() {
        let stdout = String::from_utf8_lossy(&out.stdout);
        if !stdout.trim().is_empty() {
            print!("{stdout}");
        } else {
            print_json(&json!({
                "ok": true,
                "job_id": job_id,
                "status_file": cfg.job_status_path(&job_id).display().to_string(),
            }));
        }
        0
    } else {
        let code = out.status.code().unwrap_or(1);
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
        let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if code == 126 || code == 127 {
            print_error_json(&UpdateError::AuthorizationFailed(if stderr.is_empty() {
                "管理员授权已取消或被拒绝".to_string()
            } else {
                stderr
            }));
        } else if !stdout.is_empty() && stdout.starts_with('{') {
            print!("{stdout}");
        } else {
            print_error_json(&UpdateError::TransactionFailed(if stderr.is_empty() {
                "启动提权更新服务失败".to_string()
            } else {
                stderr
            }));
        }
        1
    }
}

/// Privileged helper invoked via `pkexec`.
/// When running as root (euid == 0), ALL env overrides are ignored by `UpdateConfig::from_runtime_env()`
/// and every check is re-executed independently before staging & detaching the worker.
fn cmd_helper_exec(cfg: &UpdateConfig, args: &[String]) -> i32 {
    let Some(job_id) = arg_value(args, "--job-id") else {
        print_error_json(&UpdateError::InvalidJobId("缺少 --job-id".to_string()));
        return 2;
    };
    if let Err(err) = validate_job_id(&job_id) {
        print_error_json(&err);
        return 2;
    }
    let Some(path_str) = arg_value(args, "--path") else {
        print_error_json(&UpdateError::PathNotFound("缺少 --path".to_string()));
        return 2;
    };
    let allow_downgrade = has_flag(args, "--allow-downgrade");

    let report = match run_preflight(cfg, Path::new(&path_str)) {
        Ok(r) => r,
        Err(err) => {
            print_error_json(&err);
            return 1;
        }
    };
    if !report.ok {
        print_json(&report);
        return 1;
    }
    if report.requires_downgrade_confirm && !allow_downgrade {
        print_error_json(&UpdateError::DowngradeBlocked {
            installed: report.current_version.unwrap_or_else(|| "未知".to_string()),
            candidate: report.candidate_version,
        });
        return 1;
    }

    let staged_pkg = match stage_package(
        cfg,
        &job_id,
        Path::new(&report.package_path),
        &report.checksum.actual_sha256,
    ) {
        Ok(p) => p,
        Err(err) => {
            print_error_json(&err);
            return 1;
        }
    };

    let initial = JobStatus {
        job_id: job_id.clone(),
        state: JobState::Preflighting,
        phase: "starting".to_string(),
        progress: 5,
        message: "正在启动独立更新事务...".to_string(),
        pkgname: report.pkgname.clone(),
        old_version: report.current_version.clone(),
        new_version: Some(report.candidate_version.clone()),
        package_path: Some(report.package_path.clone()),
        snapshot_dir: None,
        error_code: None,
        error_message: None,
        log_tail: Vec::new(),
        updated_at_epoch_secs: now_epoch_secs(),
        restart_recommended: false,
        is_noop_up_to_date: false,
    };
    if let Err(err) = write_job_status(cfg, &initial) {
        let _ = std::fs::remove_file(&staged_pkg);
        print_error_json(&err);
        return 1;
    }

    if let Err(err) = spawn_detached_worker(
        cfg,
        &job_id,
        &staged_pkg,
        &report.checksum.actual_sha256,
        allow_downgrade,
    ) {
        let _ = std::fs::remove_file(&staged_pkg);
        let mut failed = initial;
        failed.state = JobState::Failed;
        failed.phase = "failed".to_string();
        failed.error_code = Some(err.code().to_string());
        failed.error_message = Some(err.to_string());
        failed.message = err.to_string();
        let _ = write_job_status(cfg, &failed);
        print_error_json(&err);
        return 1;
    }

    print_json(&json!({
        "ok": true,
        "job_id": job_id,
        "status_file": cfg.job_status_path(&job_id).display().to_string(),
    }));
    0
}

fn cmd_worker_exec(cfg: &UpdateConfig, args: &[String]) -> i32 {
    let Some(job_id) = arg_value(args, "--job-id") else {
        return 2;
    };
    let Some(pkg_str) = arg_value(args, "--package") else {
        return 2;
    };
    let sha256 = arg_value(args, "--sha256").unwrap_or_default();
    let allow_downgrade = has_flag(args, "--allow-downgrade");
    let cleanup_staging = has_flag(args, "--cleanup-staging");

    match execute_worker(
        cfg,
        &job_id,
        Path::new(&pkg_str),
        &sha256,
        allow_downgrade,
        cleanup_staging,
    ) {
        Ok(_) => 0,
        Err(_) => 1,
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let sub = args.get(1).map(|s| s.as_str()).unwrap_or("version");
    let rest = if args.len() > 2 { &args[2..] } else { &[] };
    let cfg = UpdateConfig::from_runtime_env();

    let code = match sub {
        "version" => {
            cmd_version(&cfg);
            0
        }
        "preflight" => cmd_preflight(&cfg, rest),
        "status" => cmd_status(&cfg, rest),
        "apply" => cmd_apply(&cfg, rest),
        "helper-exec" => cmd_helper_exec(&cfg, rest),
        "worker-exec" => cmd_worker_exec(&cfg, rest),
        _ => {
            eprintln!("Usage: aetheris-update <version|preflight|status|apply|helper-exec|worker-exec> [...]");
            2
        }
    };
    std::process::exit(code);
}
