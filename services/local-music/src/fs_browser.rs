//! Safe mount-point enumeration (`/proc/mounts`) and subdirectory listing for
//! keyboard/remote folder picking without relying on typed paths.
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MountPoint {
    pub name: String,
    pub path: String,
    pub fs_type: String,
    pub kind: String, // "external" | "network"
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DirEntryItem {
    pub name: String,
    pub path: String,
    pub readable: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DirListing {
    pub current: String,
    pub parent: Option<String>,
    pub entries: Vec<DirEntryItem>,
    pub error: Option<String>,
}

const VIRTUAL_FS_TYPES: &[&str] = &[
    "proc",
    "sysfs",
    "devtmpfs",
    "devpts",
    "tmpfs",
    "ramfs",
    "cgroup",
    "cgroup2",
    "pstore",
    "efivarfs",
    "bpf",
    "tracefs",
    "debugfs",
    "securityfs",
    "configfs",
    "fusectl",
    "mqueue",
    "hugetlbfs",
    "autofs",
    "overlay",
    "squashfs",
    "nsfs",
    "binfmt_misc",
    "rpc_pipefs",
    "fuse.gvfsd-fuse",
    "fuse.portal",
];

const NETWORK_FS_TYPES: &[&str] = &["cifs", "smb3", "nfs", "nfs4", "sshfs", "fuse.rclone", "davfs"];

const REMOVABLE_FS_TYPES: &[&str] = &["exfat", "vfat", "msdos", "ntfs", "ntfs3", "btrfs", "ext4", "xfs", "f2fs"];

/// Enumerate user-relevant external storage and NAS mount points from `/proc/mounts`.
pub fn list_mount_points() -> Vec<MountPoint> {
    let Ok(content) = fs::read_to_string("/proc/mounts") else {
        return Vec::new();
    };
    parse_mounts(&content)
}

pub fn parse_mounts(content: &str) -> Vec<MountPoint> {
    let mut out = Vec::new();
    for line in content.lines() {
        let mut parts = line.split_whitespace();
        let Some(_device) = parts.next() else {
            continue;
        };
        let Some(raw_target) = parts.next() else {
            continue;
        };
        let Some(fs_type) = parts.next() else {
            continue;
        };

        if VIRTUAL_FS_TYPES.contains(&fs_type) {
            continue;
        }
        let target = unescape_mount_path(raw_target);
        if target == "/"
            || target.starts_with("/boot")
            || target.starts_with("/efi")
            || target.starts_with("/proc")
            || target.starts_with("/sys")
            || target.starts_with("/dev")
            || target.starts_with("/var")
            || target.starts_with("/usr")
            || target.starts_with("/run/user")
            || target.starts_with("/run/credentials")
            || target.starts_with("/snap")
        {
            continue;
        }

        let is_network = NETWORK_FS_TYPES.contains(&fs_type);
        let is_user_mount_prefix = target.starts_with("/media/")
            || target.starts_with("/run/media/")
            || target.starts_with("/mnt/");
        let is_removable_fs = REMOVABLE_FS_TYPES.contains(&fs_type);

        if !(is_network || (is_user_mount_prefix && (is_removable_fs || fs_type.starts_with("fuse")))) {
            continue;
        }

        let path = Path::new(&target);
        if !path.is_dir() {
            continue;
        }
        // Only surface readable directories so remote UI never presents dead buttons.
        if fs::read_dir(path).is_err() {
            continue;
        }
        let name = path
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .filter(|n| !n.is_empty())
            .unwrap_or_else(|| target.clone());

        out.push(MountPoint {
            name,
            path: target,
            fs_type: fs_type.to_string(),
            kind: if is_network { "network" } else { "external" }.to_string(),
        });
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out.dedup_by(|a, b| a.path == b.path);
    out
}

fn unescape_mount_path(input: &str) -> String {
    input
        .replace("\\040", " ")
        .replace("\\011", "\t")
        .replace("\\012", "\n")
        .replace("\\134", "\\")
}

/// List immediate subdirectories for pure D-pad folder browsing.
pub fn browse_directory(raw_path: Option<&str>) -> DirListing {
    let default_root = std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_dir())
        .unwrap_or_else(|| PathBuf::from("/"));

    let target = raw_path
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(expand_home)
        .map(PathBuf::from)
        .filter(|p| p.exists() && p.is_dir())
        .unwrap_or(default_root);

    let canonical = fs::canonicalize(&target).unwrap_or(target);
    let current = canonical.to_string_lossy().into_owned();
    let parent = canonical
        .parent()
        .map(|p| p.to_string_lossy().into_owned())
        .filter(|p| p != &current);

    let read_res = match fs::read_dir(&canonical) {
        Ok(it) => it,
        Err(err) => {
            return DirListing {
                current,
                parent,
                entries: Vec::new(),
                error: Some(format!("目录不可读取：{err}")),
            };
        }
    };

    let mut entries = Vec::new();
    for entry in read_res.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') {
            continue;
        }
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let readable = fs::read_dir(&path).is_ok();
        entries.push(DirEntryItem {
            name,
            path: path.to_string_lossy().into_owned(),
            readable,
        });
    }
    entries.sort_by_key(|e| e.name.to_lowercase());

    DirListing {
        current,
        parent,
        entries,
        error: None,
    }
}

fn expand_home(path: &str) -> String {
    if let Some(rest) = path.strip_prefix("~/")
        && let Some(home) = std::env::var_os("HOME")
    {
        return PathBuf::from(home).join(rest).to_string_lossy().into_owned();
    }
    if path == "~"
        && let Some(home) = std::env::var_os("HOME")
    {
        return PathBuf::from(home).to_string_lossy().into_owned();
    }
    path.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filters_virtual_and_system_mounts_and_keeps_external_and_nas() {
        let tmp = tempfile::tempdir().unwrap();
        let ext_dir = tmp.path().join("MyDrive");
        fs::create_dir_all(&ext_dir).unwrap();
        // Simulate `/proc/mounts` lines (only existing readable dirs pass).
        let fake = format!(
            "proc /proc proc rw 0 0\n\
             tmpfs /tmp tmpfs rw 0 0\n\
             /dev/sda2 / ext4 rw 0 0\n\
             /dev/sda1 /efi vfat rw 0 0\n\
             //nas/music {} cifs rw 0 0\n",
            ext_dir.display()
        );
        let parsed = parse_mounts(&fake);
        assert_eq!(parsed.len(), 1);
        assert_eq!(parsed[0].kind, "network");
        assert_eq!(parsed[0].fs_type, "cifs");
    }

    #[test]
    fn browse_directory_lists_subdirectories_only() {
        let tmp = tempfile::tempdir().unwrap();
        fs::create_dir_all(tmp.path().join("专辑A")).unwrap();
        fs::create_dir_all(tmp.path().join("专辑B")).unwrap();
        fs::create_dir_all(tmp.path().join(".hidden")).unwrap();
        fs::write(tmp.path().join("ignore.wav"), b"x").unwrap();

        let listing = browse_directory(Some(&tmp.path().to_string_lossy()));
        assert!(listing.error.is_none());
        assert_eq!(listing.entries.len(), 2);
        assert_eq!(listing.entries[0].name, "专辑A");
        assert_eq!(listing.entries[1].name, "专辑B");
    }
}
