use crate::inspect::compute_sha256;
use crate::model::{
    BackupFileEntry, BackupRecord, MAX_BACKUP_FILE_BYTES, MAX_BACKUP_TOTAL_BYTES,
    MAX_KEPT_SNAPSHOTS, SNAPSHOT_SCHEMA, SYSTEM_BACKUP_FILES, UpdateConfig, UpdateError,
    now_epoch_secs,
};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

fn sanitize_version(v: &str) -> String {
    v.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

/// Creates a lightweight safety snapshot of package metadata and small critical
/// `/etc` configuration files only. Never performs a full-disk image backup and
/// never touches user homes, media libraries, databases, or installed plugins.
pub fn create_lightweight_snapshot(
    cfg: &UpdateConfig,
    job_id: &str,
    pkgname: &str,
    old_version: Option<&str>,
    new_version: &str,
    candidate_package_path: &Path,
    candidate_sha256: &str,
) -> Result<BackupRecord, UpdateError> {
    let snapshots_root = cfg.snapshots_dir();
    fs::create_dir_all(&snapshots_root)?;
    let _ = fs::set_permissions(&snapshots_root, fs::Permissions::from_mode(0o755));

    let ts = now_epoch_secs();
    let old_tag = sanitize_version(old_version.unwrap_or("none"));
    let snap_dir = snapshots_root.join(format!("{ts}-{old_tag}-{job_id}"));
    let files_dir = snap_dir.join("files");
    fs::create_dir_all(&files_dir)?;

    let mut backed_up_files = Vec::new();
    let mut skipped_files = Vec::new();
    let mut total_bytes: u64 = 0;

    for rel in SYSTEM_BACKUP_FILES {
        let src = cfg.root_dir.join(rel);
        if !src.is_file() {
            continue;
        }
        let meta = match fs::metadata(&src) {
            Ok(m) => m,
            Err(_) => {
                skipped_files.push(format!("{rel} (无法读取)"));
                continue;
            }
        };
        let size = meta.len();
        if size > MAX_BACKUP_FILE_BYTES {
            skipped_files.push(format!("{rel} (超过单文件 2 MiB 限制)"));
            continue;
        }
        if total_bytes.saturating_add(size) > MAX_BACKUP_TOTAL_BYTES {
            skipped_files.push(format!("{rel} (超过快照总体积 16 MiB 限制)"));
            continue;
        }
        let dst = files_dir.join(rel);
        if let Some(parent) = dst.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::copy(&src, &dst)?;
        let sha256 = compute_sha256(&dst).unwrap_or_default();
        total_bytes = total_bytes.saturating_add(size);
        backed_up_files.push(BackupFileEntry {
            relative_path: (*rel).to_string(),
            sha256,
            size_bytes: size,
        });
    }

    let rollback_hint = match old_version {
        Some(ver) => format!(
            "如需回滚，请在获取 {pkgname}-{ver}-x86_64.pkg.tar.zst 后执行: sudo pacman -U --needed <旧版包路径>"
        ),
        None => "升级前未安装该包，如需恢复可检查 snapshot_dir/files 下配置副本。".to_string(),
    };

    let record = BackupRecord {
        schema: SNAPSHOT_SCHEMA.to_string(),
        job_id: job_id.to_string(),
        created_at_epoch_secs: ts,
        pkgname: pkgname.to_string(),
        old_version: old_version.map(|s| s.to_string()),
        new_version: new_version.to_string(),
        candidate_package_path: candidate_package_path.display().to_string(),
        candidate_sha256: candidate_sha256.to_string(),
        snapshot_dir: snap_dir.display().to_string(),
        backed_up_files,
        skipped_files,
        rollback_hint,
    };

    let meta_path = snap_dir.join("metadata.json");
    let json = serde_json::to_string_pretty(&record)?;
    let tmp_path = snap_dir.join("metadata.json.tmp");
    fs::write(&tmp_path, json.as_bytes())?;
    let _ = fs::set_permissions(&tmp_path, fs::Permissions::from_mode(0o644));
    fs::rename(&tmp_path, &meta_path)?;

    prune_old_snapshots(&snapshots_root);

    Ok(record)
}

/// Only removes old direct child directories under `snapshots_root` that carry
/// our exact `aetheris-update-snapshot-v1` schema metadata file.
fn prune_old_snapshots(snapshots_root: &Path) {
    let Ok(rd) = fs::read_dir(snapshots_root) else {
        return;
    };
    let mut dirs: Vec<(u64, PathBuf)> = Vec::new();
    for entry in rd.flatten() {
        let p = entry.path();
        if !p.is_dir() {
            continue;
        }
        let meta_file = p.join("metadata.json");
        let Ok(raw) = fs::read_to_string(&meta_file) else {
            continue;
        };
        let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) else {
            continue;
        };
        if val.get("schema").and_then(|v| v.as_str()) != Some(SNAPSHOT_SCHEMA) {
            continue;
        }
        let ts = val
            .get("created_at_epoch_secs")
            .and_then(|v| v.as_u64())
            .unwrap_or(0);
        dirs.push((ts, p));
    }
    if dirs.len() <= MAX_KEPT_SNAPSHOTS {
        return;
    }
    dirs.sort_by_key(|a| std::cmp::Reverse(a.0));
    for (_, old_dir) in dirs.into_iter().skip(MAX_KEPT_SNAPSHOTS) {
        let _ = fs::remove_dir_all(old_dir);
    }
}
