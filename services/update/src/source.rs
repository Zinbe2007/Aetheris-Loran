use crate::model::{UpdateError, UpdateSourceKind};
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

/// Optional manifest.json that may accompany a local `.pkg.tar.zst` directory.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct LocalUpdateManifest {
    pub package: Option<String>,
    pub sha256: Option<String>,
    pub version: Option<String>,
    pub notes: Option<String>,
}

/// Discovered update candidate returned by any `UpdateSource`.
/// Future online OTA implementations can return candidates with a staging path
/// while reusing the exact same preflight, snapshot, and transaction pipeline.
#[derive(Debug, Clone)]
pub struct UpdateCandidate {
    pub source_kind: UpdateSourceKind,
    pub package_path: PathBuf,
    pub checksum_path: Option<PathBuf>,
    pub manifest_path: Option<PathBuf>,
    pub manifest_sha256: Option<String>,
}

/// Abstract update source interface reserved for future online OTA integration.
/// Only `LocalUpdateSource` is implemented and exposed in this release.
pub trait UpdateSource {
    fn kind(&self) -> UpdateSourceKind;
    fn resolve(&self, input: &Path) -> Result<UpdateCandidate, UpdateError>;
}

#[derive(Debug, Default)]
pub struct LocalUpdateSource;

impl LocalUpdateSource {
    pub fn new() -> Self {
        Self
    }
}

impl UpdateSource for LocalUpdateSource {
    fn kind(&self) -> UpdateSourceKind {
        UpdateSourceKind::Local
    }

    fn resolve(&self, input: &Path) -> Result<UpdateCandidate, UpdateError> {
        if !input.exists() {
            return Err(UpdateError::PathNotFound(input.display().to_string()));
        }

        let meta = fs::metadata(input)
            .map_err(|e| UpdateError::NotReadable(format!("{}: {e}", input.display())))?;

        if meta.is_file() {
            let pkg_path = validate_pkg_extension(input)?;
            let parent = pkg_path.parent().unwrap_or_else(|| Path::new("."));
            let manifest_path = find_manifest(parent);
            let manifest_sha256 = manifest_path
                .as_deref()
                .and_then(|mp| read_manifest_sha256_for(mp, &pkg_path));
            let checksum_path = find_checksum_file(&pkg_path, parent);

            return Ok(UpdateCandidate {
                source_kind: UpdateSourceKind::Local,
                package_path: pkg_path,
                checksum_path,
                manifest_path,
                manifest_sha256,
            });
        }

        if meta.is_dir() {
            let manifest_path = find_manifest(input);
            let manifest = manifest_path.as_deref().and_then(load_manifest);

            let mut pkgs = Vec::new();
            let rd = fs::read_dir(input)
                .map_err(|e| UpdateError::NotReadable(format!("{}: {e}", input.display())))?;
            for entry in rd.flatten() {
                let p = entry.path();
                if p.is_file() && is_arch_pkg_file(&p) {
                    pkgs.push(p);
                }
            }
            pkgs.sort();

            if pkgs.is_empty() {
                return Err(UpdateError::NoPackageInDir(input.display().to_string()));
            }

            let pkg_path = if let Some(ref m) = manifest
                && let Some(ref target_name) = m.package
            {
                let clean = Path::new(target_name)
                    .file_name()
                    .ok_or_else(|| UpdateError::InvalidMetadata("manifest.json package 字段无效".to_string()))?;
                let candidate = input.join(clean);
                if !candidate.is_file() || !is_arch_pkg_file(&candidate) {
                    return Err(UpdateError::PathNotFound(candidate.display().to_string()));
                }
                candidate
            } else if pkgs.len() == 1 {
                pkgs.remove(0)
            } else {
                return Err(UpdateError::AmbiguousPackageDir(input.display().to_string()));
            };

            let manifest_sha256 = manifest.as_ref().and_then(|m| {
                m.sha256
                    .as_deref()
                    .map(|s| s.trim().to_ascii_lowercase())
                    .filter(|s| !s.is_empty())
            });
            let checksum_path = find_checksum_file(&pkg_path, input);

            return Ok(UpdateCandidate {
                source_kind: UpdateSourceKind::Local,
                package_path: pkg_path,
                checksum_path,
                manifest_path,
                manifest_sha256,
            });
        }

        Err(UpdateError::UnsupportedFormat(input.display().to_string()))
    }
}

pub fn is_arch_pkg_file(path: &Path) -> bool {
    path.file_name()
        .and_then(|n| n.to_str())
        .map(|s| s.ends_with(".pkg.tar.zst"))
        .unwrap_or(false)
}

fn validate_pkg_extension(path: &Path) -> Result<PathBuf, UpdateError> {
    if !is_arch_pkg_file(path) {
        return Err(UpdateError::UnsupportedFormat(path.display().to_string()));
    }
    Ok(path.to_path_buf())
}

fn find_manifest(dir: &Path) -> Option<PathBuf> {
    let p = dir.join("manifest.json");
    if p.is_file() { Some(p) } else { None }
}

fn load_manifest(path: &Path) -> Option<LocalUpdateManifest> {
    let raw = fs::read_to_string(path).ok()?;
    serde_json::from_str::<LocalUpdateManifest>(&raw).ok()
}

fn read_manifest_sha256_for(manifest_path: &Path, pkg_path: &Path) -> Option<String> {
    let m = load_manifest(manifest_path)?;
    if let Some(ref pkg_field) = m.package {
        let m_name = Path::new(pkg_field).file_name()?;
        let p_name = pkg_path.file_name()?;
        if m_name != p_name {
            return None;
        }
    }
    m.sha256
        .map(|s| s.trim().to_ascii_lowercase())
        .filter(|s| !s.is_empty())
}

fn find_checksum_file(pkg_path: &Path, dir: &Path) -> Option<PathBuf> {
    let fname = pkg_path.file_name()?.to_string_lossy();
    let direct = dir.join(format!("{fname}.sha256"));
    if direct.is_file() {
        return Some(direct);
    }
    if let Some(stem) = fname.strip_suffix(".pkg.tar.zst") {
        let alt = dir.join(format!("{stem}.sha256"));
        if alt.is_file() {
            return Some(alt);
        }
    }
    let sums = dir.join("SHA256SUMS");
    if sums.is_file() {
        // Only treat SHA256SUMS as relevant if it references this package file or if we validate it strictly.
        if let Ok(content) = fs::read_to_string(&sums)
            && content.lines().any(|l| l.contains(fname.as_ref()))
        {
            return Some(sums);
        }
    }
    None
}
