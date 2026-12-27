use crate::model::{
    ALLOWED_ARCHES, ALLOWED_PACKAGES, ChecksumReport, ChecksumStatus, PackageMetadata,
    PreflightCheckItem, PreflightReport, SpaceCheck, UpdateConfig, UpdateError, VersionRelation,
};
use crate::source::{LocalUpdateSource, UpdateCandidate, UpdateSource};
use sha2::{Digest, Sha256};
use std::cmp::Ordering;
use std::ffi::CString;
use std::fs::{self, File};
use std::io::{self, Read};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::process::Command;

pub fn format_bytes(bytes: u64) -> String {
    const MIB: f64 = 1024.0 * 1024.0;
    const GIB: f64 = 1024.0 * 1024.0 * 1024.0;
    if bytes >= 1024 * 1024 * 1024 {
        format!("{:.2} GiB", bytes as f64 / GIB)
    } else if bytes >= 1024 * 1024 {
        format!("{:.1} MiB", bytes as f64 / MIB)
    } else if bytes >= 1024 {
        format!("{:.1} KiB", bytes as f64 / 1024.0)
    } else {
        format!("{bytes} B")
    }
}

pub fn compute_sha256(path: &Path) -> Result<String, UpdateError> {
    let mut file = File::open(path)
        .map_err(|e| UpdateError::NotReadable(format!("{}: {e}", path.display())))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

fn parse_checksum_file(checksum_path: &Path, target_filename: &str) -> Result<String, UpdateError> {
    let raw = fs::read_to_string(checksum_path).map_err(|e| {
        UpdateError::ChecksumFailed(format!("无法读取校验文件 {}: {e}", checksum_path.display()))
    })?;
    let mut first_single: Option<String> = None;
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let mut parts = trimmed.split_whitespace();
        let Some(hash_raw) = parts.next() else {
            continue;
        };
        let hash = hash_raw.to_ascii_lowercase();
        let is_valid_hex = hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit());
        if !is_valid_hex {
            continue;
        }
        if let Some(name_raw) = parts.next() {
            let name = name_raw.trim_start_matches('*');
            let base = Path::new(name)
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| name.to_string());
            if base == target_filename || name == target_filename {
                return Ok(hash);
            }
        } else if first_single.is_none() {
            first_single = Some(hash);
        }
    }
    if let Some(hash) = first_single {
        return Ok(hash);
    }
    Err(UpdateError::ChecksumFailed(format!(
        "校验文件 {} 格式无效或不包含目标包 {}",
        checksum_path.display(),
        target_filename
    )))
}

pub fn verify_checksum(candidate: &UpdateCandidate) -> ChecksumReport {
    let target_name = candidate
        .package_path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();

    let actual = match compute_sha256(&candidate.package_path) {
        Ok(h) => h,
        Err(e) => {
            return ChecksumReport {
                status: ChecksumStatus::Failed,
                actual_sha256: String::new(),
                expected_sha256: None,
                checksum_file: candidate
                    .checksum_path
                    .as_ref()
                    .map(|p| p.display().to_string()),
                message: e.to_string(),
            };
        }
    };

    if let Some(ref cpath) = candidate.checksum_path {
        match parse_checksum_file(cpath, &target_name) {
            Ok(expected) if expected == actual => ChecksumReport {
                status: ChecksumStatus::Verified,
                actual_sha256: actual,
                expected_sha256: Some(expected),
                checksum_file: Some(cpath.display().to_string()),
                message: format!("SHA-256 校验通过 ({})", cpath.file_name().unwrap_or_default().to_string_lossy()),
            },
            Ok(expected) => ChecksumReport {
                status: ChecksumStatus::Failed,
                actual_sha256: actual,
                expected_sha256: Some(expected),
                checksum_file: Some(cpath.display().to_string()),
                message: "包文件 SHA-256 与校验文件不一致，已中止升级".to_string(),
            },
            Err(e) => ChecksumReport {
                status: ChecksumStatus::Failed,
                actual_sha256: actual,
                expected_sha256: None,
                checksum_file: Some(cpath.display().to_string()),
                message: e.to_string(),
            },
        }
    } else if let Some(ref expected_raw) = candidate.manifest_sha256 {
        let expected = expected_raw.trim().to_ascii_lowercase();
        if expected.len() != 64 || !expected.bytes().all(|b| b.is_ascii_hexdigit()) {
            ChecksumReport {
                status: ChecksumStatus::Failed,
                actual_sha256: actual,
                expected_sha256: Some(expected),
                checksum_file: candidate
                    .manifest_path
                    .as_ref()
                    .map(|p| p.display().to_string()),
                message: "manifest.json 中的 sha256 字段格式无效".to_string(),
            }
        } else if expected == actual {
            ChecksumReport {
                status: ChecksumStatus::Verified,
                actual_sha256: actual,
                expected_sha256: Some(expected),
                checksum_file: candidate
                    .manifest_path
                    .as_ref()
                    .map(|p| p.display().to_string()),
                message: "SHA-256 校验通过 (manifest.json)".to_string(),
            }
        } else {
            ChecksumReport {
                status: ChecksumStatus::Failed,
                actual_sha256: actual,
                expected_sha256: Some(expected),
                checksum_file: candidate
                    .manifest_path
                    .as_ref()
                    .map(|p| p.display().to_string()),
                message: "包文件 SHA-256 与 manifest.json 不一致，已中止升级".to_string(),
            }
        }
    } else {
        ChecksumReport {
            status: ChecksumStatus::NotProvided,
            actual_sha256: actual,
            expected_sha256: None,
            checksum_file: None,
            message: "未附带 .sha256 校验文件（已计算包摘要供核对）".to_string(),
        }
    }
}

pub fn parse_pkginfo(raw: &str) -> Result<PackageMetadata, UpdateError> {
    let mut pkgname = None;
    let mut pkgver = None;
    let mut arch = None;
    let mut pkgdesc = String::new();
    let mut installed_size_bytes: u64 = 0;
    let mut backup_entries = Vec::new();

    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let Some((k, v)) = trimmed.split_once('=') else {
            continue;
        };
        let key = k.trim();
        let val = v.trim();
        match key {
            "pkgname" => pkgname = Some(val.to_string()),
            "pkgver" => pkgver = Some(val.to_string()),
            "arch" => arch = Some(val.to_string()),
            "pkgdesc" => pkgdesc = val.to_string(),
            "size" => {
                if let Ok(n) = val.parse::<u64>() {
                    installed_size_bytes = n;
                }
            }
            "backup" => backup_entries.push(val.to_string()),
            _ => {}
        }
    }

    let pkgname = pkgname
        .filter(|s| !s.is_empty())
        .ok_or_else(|| UpdateError::InvalidMetadata("缺少 pkgname 字段".to_string()))?;
    let pkgver = pkgver
        .filter(|s| !s.is_empty())
        .ok_or_else(|| UpdateError::InvalidMetadata("缺少 pkgver 字段".to_string()))?;
    let arch = arch
        .filter(|s| !s.is_empty())
        .ok_or_else(|| UpdateError::InvalidMetadata("缺少 arch 字段".to_string()))?;

    Ok(PackageMetadata {
        pkgname,
        pkgver,
        arch,
        pkgdesc,
        installed_size_bytes,
        backup_entries,
    })
}

pub fn read_package_metadata(
    cfg: &UpdateConfig,
    pkg_path: &Path,
) -> Result<PackageMetadata, UpdateError> {
    // 1. Validate entire archive readability and integrity.
    let list_out = Command::new(&cfg.bsdtar_cmd)
        .arg("-tf")
        .arg(pkg_path)
        .output()
        .map_err(|e| UpdateError::InvalidArchive(format!("执行 {} 失败: {e}", cfg.bsdtar_cmd)))?;
    if !list_out.status.success() {
        let stderr = String::from_utf8_lossy(&list_out.stderr);
        return Err(UpdateError::InvalidArchive(
            stderr.trim().lines().next().unwrap_or("归档校验失败").to_string(),
        ));
    }

    // 2. Extract .PKGINFO from archive stdout without unpacking to disk.
    let pkginfo_out = Command::new(&cfg.bsdtar_cmd)
        .args(["-xOf"])
        .arg(pkg_path)
        .arg(".PKGINFO")
        .output()
        .map_err(|e| UpdateError::InvalidMetadata(format!("读取 .PKGINFO 失败: {e}")))?;
    if !pkginfo_out.status.success() {
        let stderr = String::from_utf8_lossy(&pkginfo_out.stderr);
        return Err(UpdateError::InvalidMetadata(
            stderr
                .trim()
                .lines()
                .next()
                .unwrap_or("包内缺少 .PKGINFO")
                .to_string(),
        ));
    }
    let raw = String::from_utf8(pkginfo_out.stdout)
        .map_err(|_| UpdateError::InvalidMetadata(".PKGINFO 不是有效的 UTF-8 文本".to_string()))?;
    parse_pkginfo(&raw)
}

pub fn query_installed_version(cfg: &UpdateConfig, pkgname: &str) -> Option<String> {
    let mut cmd = Command::new(&cfg.pacman_cmd);
    if cfg.db_path != Path::new("/var/lib/pacman") {
        cmd.arg("--dbpath").arg(&cfg.db_path);
    }
    cmd.args(["-Q", pkgname]);
    let out = cmd.output().ok()?;
    if !out.status.success() {
        return None;
    }
    let stdout = String::from_utf8_lossy(&out.stdout);
    let mut parts = stdout.split_whitespace();
    let _name = parts.next()?;
    let ver = parts.next()?;
    if ver.is_empty() {
        None
    } else {
        Some(ver.to_string())
    }
}

pub fn compare_versions(cfg: &UpdateConfig, installed: &str, candidate: &str) -> Ordering {
    if let Ok(out) = Command::new(&cfg.vercmp_cmd)
        .args([candidate, installed])
        .output()
        && out.status.success()
        && let Ok(text) = String::from_utf8(out.stdout)
        && let Ok(n) = text.trim().parse::<i32>()
    {
        return n.cmp(&0);
    }
    // Simple deterministic fallback if vercmp is unavailable.
    candidate.cmp(installed)
}

pub fn available_bytes_for_path(path: &Path) -> io::Result<u64> {
    let mut probe = path;
    while !probe.exists() {
        match probe.parent() {
            Some(parent) => probe = parent,
            None => break,
        }
    }
    let c_path = CString::new(probe.as_os_str().as_bytes())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid path"))?;
    #[allow(unsafe_code)]
    unsafe {
        let mut st: libc::statvfs = std::mem::zeroed();
        if libc::statvfs(c_path.as_ptr(), &mut st) != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok((st.f_bavail as u64).saturating_mul(st.f_frsize as u64))
    }
}

pub fn check_disk_space(
    cfg: &UpdateConfig,
    pkg_file_size: u64,
    installed_size: u64,
) -> SpaceCheck {
    let root_avail = available_bytes_for_path(&cfg.root_dir).unwrap_or(0);
    let temp_avail = available_bytes_for_path(&cfg.temp_dir)
        .or_else(|_| available_bytes_for_path(&cfg.state_dir))
        .unwrap_or(root_avail);

    let root_required = installed_size
        .saturating_add(cfg.root_margin_bytes)
        .max(cfg.min_root_free_bytes);
    let temp_required = pkg_file_size.saturating_add(cfg.temp_margin_bytes);

    let root_ok = root_avail >= root_required;
    let temp_ok = temp_avail >= temp_required;
    let ok = root_ok && temp_ok;

    let message = if ok {
        format!(
            "空间充足（系统分区可用 {}，临时空间可用 {}）",
            format_bytes(root_avail),
            format_bytes(temp_avail)
        )
    } else if !root_ok {
        format!(
            "系统分区空间不足：可用 {}，至少需要 {}",
            format_bytes(root_avail),
            format_bytes(root_required)
        )
    } else {
        format!(
            "临时/缓存分区空间不足：可用 {}，至少需要 {}",
            format_bytes(temp_avail),
            format_bytes(temp_required)
        )
    };

    SpaceCheck {
        ok,
        root_available_bytes: root_avail,
        root_required_bytes: root_required,
        temp_available_bytes: temp_avail,
        temp_required_bytes: temp_required,
        message,
    }
}

pub fn is_db_locked(cfg: &UpdateConfig) -> bool {
    cfg.db_path.join("db.lck").exists()
}

pub fn run_preflight(cfg: &UpdateConfig, input: &Path) -> Result<PreflightReport, UpdateError> {
    let source = LocalUpdateSource::new();
    let candidate = source.resolve(input)?;
    run_preflight_for_candidate(cfg, input, &candidate)
}

pub fn run_preflight_for_candidate(
    cfg: &UpdateConfig,
    input: &Path,
    candidate: &UpdateCandidate,
) -> Result<PreflightReport, UpdateError> {
    let pkg_path = &candidate.package_path;
    let file_meta = fs::metadata(pkg_path)
        .map_err(|e| UpdateError::NotReadable(format!("{}: {e}", pkg_path.display())))?;
    let pkg_file_size = file_meta.len();
    if pkg_file_size == 0 {
        return Err(UpdateError::InvalidArchive("更新包文件为空".to_string()));
    }
    let pkg_file_name = pkg_path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();

    let mut checks = Vec::new();
    checks.push(PreflightCheckItem {
        id: "file_readable".to_string(),
        label: "文件可读".to_string(),
        passed: true,
        detail: format!("{} ({})", pkg_file_name, format_bytes(pkg_file_size)),
    });

    // Check SHA-256 early (if present, fail hard on mismatch).
    let checksum = verify_checksum(candidate);
    let checksum_ok = checksum.status != ChecksumStatus::Failed;
    checks.push(PreflightCheckItem {
        id: "checksum".to_string(),
        label: "完整性校验".to_string(),
        passed: checksum_ok,
        detail: checksum.message.clone(),
    });

    // Validate archive & read .PKGINFO.
    let meta = read_package_metadata(cfg, pkg_path)?;
    checks.push(PreflightCheckItem {
        id: "archive_valid".to_string(),
        label: "归档有效".to_string(),
        passed: true,
        detail: format!("{} {}", meta.pkgname, meta.pkgver),
    });

    // Allowlist check.
    let pkg_allowed = ALLOWED_PACKAGES.contains(&meta.pkgname.as_str());
    checks.push(PreflightCheckItem {
        id: "package_allowlist".to_string(),
        label: "包名白名单".to_string(),
        passed: pkg_allowed,
        detail: if pkg_allowed {
            format!("{} 在允许白名单内", meta.pkgname)
        } else {
            format!("{} 不在 Aetheris 允许白名单内", meta.pkgname)
        },
    });

    // Architecture check.
    let arch_ok = ALLOWED_ARCHES.contains(&meta.arch.as_str());
    checks.push(PreflightCheckItem {
        id: "arch".to_string(),
        label: "架构匹配".to_string(),
        passed: arch_ok,
        detail: if arch_ok {
            format!("{}（匹配）", meta.arch)
        } else {
            format!("{}（仅支持 x86_64）", meta.arch)
        },
    });

    // Current version & downgrade detection.
    let current_version = query_installed_version(cfg, &meta.pkgname);
    let version_relation = match current_version.as_deref() {
        None => VersionRelation::FreshInstall,
        Some(installed) => match compare_versions(cfg, installed, &meta.pkgver) {
            Ordering::Greater => VersionRelation::Upgrade,
            Ordering::Equal => VersionRelation::Reinstall,
            Ordering::Less => VersionRelation::Downgrade,
        },
    };
    let requires_downgrade_confirm = version_relation == VersionRelation::Downgrade;
    checks.push(PreflightCheckItem {
        id: "version".to_string(),
        label: "版本对比".to_string(),
        passed: !requires_downgrade_confirm,
        detail: match current_version.as_deref() {
            Some(cur) => format!("{} → {} ({})", cur, meta.pkgver, version_relation.label_zh()),
            None => format!("未检测到已安装版本 → {}", meta.pkgver),
        },
    });

    // Space check.
    let space = check_disk_space(cfg, pkg_file_size, meta.installed_size_bytes);
    checks.push(PreflightCheckItem {
        id: "space".to_string(),
        label: "磁盘空间".to_string(),
        passed: space.ok,
        detail: space.message.clone(),
    });

    // Database lock check.
    let db_locked = is_db_locked(cfg);
    checks.push(PreflightCheckItem {
        id: "db_lock".to_string(),
        label: "包数据库状态".to_string(),
        passed: !db_locked,
        detail: if db_locked {
            "pacman 数据库被锁定 (db.lck)".to_string()
        } else {
            "数据库可用".to_string()
        },
    });

    let mut error_code = None;
    let mut error_message = None;
    if !checksum_ok {
        error_code = Some("CHECKSUM_FAILED".to_string());
        error_message = Some(checksum.message.clone());
    } else if !pkg_allowed {
        error_code = Some("PACKAGE_NOT_ALLOWED".to_string());
        error_message = Some(format!("包名不在 Aetheris 允许白名单内: {}", meta.pkgname));
    } else if !arch_ok {
        error_code = Some("ARCH_MISMATCH".to_string());
        error_message = Some(format!("架构不匹配: 仅支持 x86_64，实际为 {}", meta.arch));
    } else if db_locked {
        error_code = Some("DATABASE_LOCKED".to_string());
        error_message = Some("软件包数据库正被占用 (db.lck)，请等待其他 pacman 任务结束后再试".to_string());
    } else if !space.ok {
        error_code = Some("INSUFFICIENT_SPACE".to_string());
        error_message = Some(space.message.clone());
    }

    let ok = error_code.is_none();
    let can_apply = ok && !requires_downgrade_confirm;

    Ok(PreflightReport {
        ok,
        can_apply,
        requires_downgrade_confirm,
        source_kind: candidate.source_kind,
        input_path: input.display().to_string(),
        package_path: pkg_path.display().to_string(),
        package_file_name: pkg_file_name,
        package_file_size_bytes: pkg_file_size,
        manifest_path: candidate
            .manifest_path
            .as_ref()
            .map(|p| p.display().to_string()),
        pkgname: meta.pkgname,
        current_version,
        candidate_version: meta.pkgver,
        arch: meta.arch,
        pkgdesc: meta.pkgdesc,
        installed_size_bytes: meta.installed_size_bytes,
        backup_entries: meta.backup_entries,
        version_relation,
        version_relation_label: version_relation.label_zh().to_string(),
        checksum,
        space,
        db_locked,
        checks,
        error_code,
        error_message,
    })
}
