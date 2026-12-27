use crate::config::{BoxError, parse_manifest_str};
use aetheris_plugin_protocol::{
    ARCHIVE_EXTENSION, MAX_ARCHIVE_BYTES, MAX_ARCHIVE_ENTRIES, MAX_EXTRACTED_BYTES,
    MAX_PLUGIN_FILE_BYTES, Manifest,
};
use flate2::Compression;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::File;
use std::io::Read;
use std::path::{Component, Path, PathBuf};
use tar::{Archive, Builder, Header};

/// RAII temporary staging directory guard; guarantees cleanup on any error path.
pub struct StagingGuard {
    pub path: PathBuf,
    armed: bool,
}

impl StagingGuard {
    pub fn create(base_dir: &Path, prefix: &str) -> std::io::Result<Self> {
        std::fs::create_dir_all(base_dir)?;
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let dir = base_dir.join(format!(".staging.{prefix}.{}.{nanos}", std::process::id()));
        if dir.exists() {
            std::fs::remove_dir_all(&dir)?;
        }
        std::fs::create_dir_all(&dir)?;
        Ok(Self {
            path: dir,
            armed: true,
        })
    }

    pub fn disarm(&mut self) {
        self.armed = false;
    }
}

impl Drop for StagingGuard {
    fn drop(&mut self) {
        if self.armed && self.path.exists() {
            let _ = std::fs::remove_dir_all(&self.path);
        }
    }
}

#[derive(Debug, Clone)]
pub struct InspectedSource {
    pub manifest: Manifest,
    pub source_kind: String,
    pub archive_sha256: Option<String>,
    pub executable_sha256: String,
    pub checksum_verified: bool,
    pub file_hashes: BTreeMap<String, String>,
}

pub fn is_archive_path(path: &Path) -> bool {
    path.is_file()
        && path
            .extension()
            .and_then(|e| e.to_str())
            .is_some_and(|ext| ext.eq_ignore_ascii_case(ARCHIVE_EXTENSION))
}

fn normalize_relative_path(raw: &Path) -> Result<PathBuf, String> {
    let text = raw.to_string_lossy();
    if text.contains('\0') || text.contains('\\') {
        return Err(format!("unsafe path characters in '{}'", raw.display()));
    }
    let mut clean = PathBuf::new();
    for comp in raw.components() {
        match comp {
            Component::CurDir => {}
            Component::Normal(part) => clean.push(part),
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                return Err(format!("path traversal rejected: '{}'", raw.display()));
            }
        }
    }
    if clean.as_os_str().is_empty() {
        return Err("empty archive entry path".into());
    }
    Ok(clean)
}

fn sha256_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

fn verify_manifest_and_hashes(
    manifest: &Manifest,
    file_hashes: &BTreeMap<String, String>,
) -> Result<(String, bool), BoxError> {
    let exe_key = normalize_relative_path(Path::new(&manifest.executable))?
        .to_string_lossy()
        .into_owned();
    let exe_hash = file_hashes
        .get(&exe_key)
        .cloned()
        .ok_or_else(|| format!("declared executable '{}' is missing", manifest.executable))?;

    let mut verified = false;
    if let Some(chk) = &manifest.checksum {
        if let Some(expected_exe) = &chk.executable_sha256
            && !expected_exe.eq_ignore_ascii_case(&exe_hash)
        {
            return Err(format!(
                "插件完整性校验失败，文件可能已被修改或损坏 (executable checksum mismatch: expected {expected_exe}, got {exe_hash})"
            )
            .into());
        }
        for (rel, expected) in &chk.files {
            let norm = normalize_relative_path(Path::new(rel))?
                .to_string_lossy()
                .into_owned();
            let actual = file_hashes
                .get(&norm)
                .ok_or_else(|| format!("插件文件缺失：{rel}"))?;
            if !expected.eq_ignore_ascii_case(actual) {
                return Err(format!(
                    "插件完整性校验失败，文件可能已被修改或损坏 (checksum mismatch for '{rel}': expected {expected}, got {actual})"
                )
                .into());
            }
        }
        verified = chk.executable_sha256.is_some() || !chk.files.is_empty();
    }
    Ok((exe_hash, verified))
}

/// Read-only inspection of a `.aethplug` package or local plugin directory.
pub fn inspect_source(source: &Path) -> Result<InspectedSource, BoxError> {
    if !source.exists() {
        return Err(format!("plugin source does not exist: {}", source.display()).into());
    }
    if source.is_file() {
        if !is_archive_path(source) {
            return Err(format!(
                "unsupported plugin file '{}'; expected .{ARCHIVE_EXTENSION} archive or plugin directory",
                source.display()
            )
            .into());
        }
        return inspect_archive(source);
    }
    if source.is_dir() {
        return inspect_directory(source);
    }
    Err("plugin source must be a .aethplug archive or directory".into())
}

fn inspect_directory(dir: &Path) -> Result<InspectedSource, BoxError> {
    let mut file_hashes = BTreeMap::new();
    let mut total_bytes = 0u64;
    let mut entry_count = 0usize;
    collect_dir_hashes(dir, Path::new(""), &mut file_hashes, &mut total_bytes, &mut entry_count)?;

    let manifest = if dir.join("manifest.toml").is_file() {
        parse_manifest_str(&std::fs::read_to_string(dir.join("manifest.toml"))?, false)?
    } else if dir.join("manifest.json").is_file() {
        parse_manifest_str(&std::fs::read_to_string(dir.join("manifest.json"))?, true)?
    } else {
        return Err("missing manifest.toml or manifest.json".into());
    };

    let (exe_hash, verified) = verify_manifest_and_hashes(&manifest, &file_hashes)?;
    Ok(InspectedSource {
        manifest,
        source_kind: "directory".into(),
        archive_sha256: None,
        executable_sha256: exe_hash,
        checksum_verified: verified,
        file_hashes,
    })
}

fn collect_dir_hashes(
    root: &Path,
    rel: &Path,
    hashes: &mut BTreeMap<String, String>,
    total_bytes: &mut u64,
    entry_count: &mut usize,
) -> Result<(), BoxError> {
    let current = if rel.as_os_str().is_empty() {
        root.to_path_buf()
    } else {
        root.join(rel)
    };
    for entry in std::fs::read_dir(&current)? {
        let entry = entry?;
        let name = entry.file_name();
        if name == "state" || name == ".git" {
            continue;
        }
        let ty = entry.file_type()?;
        if ty.is_symlink() {
            return Err(format!("symlink not allowed: {}", entry.path().display()).into());
        }
        *entry_count += 1;
        if *entry_count > MAX_ARCHIVE_ENTRIES {
            return Err("plugin exceeds maximum entry count".into());
        }
        let child_rel = rel.join(&name);
        if ty.is_dir() {
            collect_dir_hashes(root, &child_rel, hashes, total_bytes, entry_count)?;
        } else if ty.is_file() {
            let len = entry.metadata()?.len();
            if len > MAX_PLUGIN_FILE_BYTES {
                return Err("plugin file exceeds 128 MiB".into());
            }
            *total_bytes = total_bytes.saturating_add(len);
            if *total_bytes > MAX_EXTRACTED_BYTES {
                return Err("plugin total extracted size exceeds limit".into());
            }
            let bytes = std::fs::read(entry.path())?;
            hashes.insert(child_rel.to_string_lossy().into_owned(), sha256_hex(&bytes));
        } else {
            return Err("unsupported plugin file type".into());
        }
    }
    Ok(())
}

fn inspect_archive(archive_path: &Path) -> Result<InspectedSource, BoxError> {
    let meta = std::fs::metadata(archive_path)?;
    if meta.len() > MAX_ARCHIVE_BYTES {
        return Err(format!(
            "archive '{}' exceeds {} MiB limit",
            archive_path.display(),
            MAX_ARCHIVE_BYTES / (1024 * 1024)
        )
        .into());
    }
    let archive_bytes = std::fs::read(archive_path)?;
    let archive_sha = sha256_hex(&archive_bytes);

    let decoder = GzDecoder::new(&archive_bytes[..]);
    let mut archive = Archive::new(decoder);
    let mut file_hashes = BTreeMap::new();
    let mut manifest_toml: Option<String> = None;
    let mut manifest_json: Option<String> = None;
    let mut total_bytes = 0u64;
    let mut entry_count = 0usize;

    for item in archive.entries()? {
        let mut entry = item?;
        entry_count += 1;
        if entry_count > MAX_ARCHIVE_ENTRIES {
            return Err("archive exceeds maximum entry count".into());
        }
        let header_type = entry.header().entry_type();
        if !(header_type.is_file() || header_type.is_dir()) {
            return Err(format!(
                "unsupported archive entry type ({header_type:?}); symlinks/devices are blocked"
            )
            .into());
        }
        let rel = normalize_relative_path(&entry.path()?)?;
        if header_type.is_dir() {
            continue;
        }
        let size = entry.header().size()?;
        if size > MAX_PLUGIN_FILE_BYTES {
            return Err(format!("archive entry '{}' exceeds 128 MiB", rel.display()).into());
        }
        total_bytes = total_bytes.saturating_add(size);
        if total_bytes > MAX_EXTRACTED_BYTES {
            return Err("archive extracted size exceeds safety limit".into());
        }
        let mut buf = Vec::with_capacity(usize::try_from(size).unwrap_or(0));
        entry.by_ref().take(MAX_PLUGIN_FILE_BYTES + 1).read_to_end(&mut buf)?;
        if buf.len() as u64 > MAX_PLUGIN_FILE_BYTES {
            return Err("archive entry exceeds size limit".into());
        }
        let rel_str = rel.to_string_lossy().into_owned();
        if rel_str == "manifest.toml" {
            manifest_toml = Some(String::from_utf8(buf.clone())?);
        } else if rel_str == "manifest.json" {
            manifest_json = Some(String::from_utf8(buf.clone())?);
        }
        file_hashes.insert(rel_str, sha256_hex(&buf));
    }

    let manifest = if let Some(raw) = manifest_toml {
        parse_manifest_str(&raw, false)?
    } else if let Some(raw) = manifest_json {
        parse_manifest_str(&raw, true)?
    } else {
        return Err("archive missing manifest.toml or manifest.json".into());
    };

    let (exe_hash, verified) = verify_manifest_and_hashes(&manifest, &file_hashes)?;
    Ok(InspectedSource {
        manifest,
        source_kind: ARCHIVE_EXTENSION.into(),
        archive_sha256: Some(archive_sha),
        executable_sha256: exe_hash,
        checksum_verified: verified,
        file_hashes,
    })
}

/// Extract or copy a validated source into `staging_dir`.
pub fn stage_source(source: &Path, staging_dir: &Path) -> Result<InspectedSource, BoxError> {
    let inspected = inspect_source(source)?;
    if is_archive_path(source) {
        let file = File::open(source)?;
        let decoder = GzDecoder::new(file);
        let mut archive = Archive::new(decoder);
        let mut total_bytes = 0u64;
        for item in archive.entries()? {
            let mut entry = item?;
            let header_type = entry.header().entry_type();
            if !(header_type.is_file() || header_type.is_dir()) {
                return Err("unsupported archive entry type".into());
            }
            let rel = normalize_relative_path(&entry.path()?)?;
            let target = staging_dir.join(&rel);
            if header_type.is_dir() {
                std::fs::create_dir_all(&target)?;
                continue;
            }
            let size = entry.header().size()?;
            total_bytes = total_bytes.saturating_add(size);
            if total_bytes > MAX_EXTRACTED_BYTES {
                return Err("archive extracted size exceeds safety limit".into());
            }
            if let Some(parent) = target.parent() {
                std::fs::create_dir_all(parent)?;
            }
            let mut out = File::create(&target)?;
            std::io::copy(&mut entry, &mut out)?;
        }
    } else {
        copy_plugin_dir(source, staging_dir)?;
    }

    let exe_path = staging_dir.join(&inspected.manifest.executable);
    if !exe_path.is_file() {
        return Err("declared executable is missing after staging".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(&exe_path)?.permissions();
        perms.set_mode(0o755);
        std::fs::set_permissions(&exe_path, perms)?;
    }
    Ok(inspected)
}

fn copy_plugin_dir(source: &Path, target: &Path) -> Result<(), BoxError> {
    for entry in std::fs::read_dir(source)? {
        let entry = entry?;
        let ty = entry.file_type()?;
        if ty.is_symlink() {
            return Err(format!("symlink not allowed: {}", entry.path().display()).into());
        }
        let name = entry.file_name();
        if name == "state" || name == ".git" {
            continue;
        }
        let destination = target.join(name);
        if ty.is_dir() {
            std::fs::create_dir_all(&destination)?;
            copy_plugin_dir(&entry.path(), &destination)?;
        } else if ty.is_file() {
            let length = entry.metadata()?.len();
            if length > MAX_PLUGIN_FILE_BYTES {
                return Err("plugin file exceeds 128 MiB".into());
            }
            std::fs::copy(entry.path(), destination)?;
        } else {
            return Err("unsupported plugin file type".into());
        }
    }
    Ok(())
}

/// Pack a validated plugin directory into a `.aethplug` gzipped tar archive.
/// Returns the SHA-256 hex digest of the generated archive.
pub fn pack_directory(source_dir: &Path, out_file: &Path) -> Result<String, BoxError> {
    let inspected = inspect_directory(source_dir)?;
    if let Some(parent) = out_file.parent()
        && !parent.as_os_str().is_empty()
    {
        std::fs::create_dir_all(parent)?;
    }
    let tmp = out_file.with_extension(format!("{ARCHIVE_EXTENSION}.tmp.{}", std::process::id()));
    {
        let f = File::create(&tmp)?;
        let enc = GzEncoder::new(f, Compression::default());
        let mut builder = Builder::new(enc);
        for rel in inspected.file_hashes.keys() {
            let full = source_dir.join(rel);
            let meta = std::fs::metadata(&full)?;
            let mut header = Header::new_gnu();
            header.set_size(meta.len());
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                header.set_mode(meta.permissions().mode());
            }
            header.set_cksum();
            let mut file = File::open(&full)?;
            builder.append_data(&mut header, rel, &mut file)?;
        }
        let enc = builder.into_inner()?;
        enc.finish()?;
    }
    let bytes = std::fs::read(&tmp)?;
    let digest = sha256_hex(&bytes);
    std::fs::rename(&tmp, out_file)?;
    Ok(digest)
}
