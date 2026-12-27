use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Component, Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DirAccessResult {
    pub allowed: bool,
    pub exists: bool,
    pub readable: bool,
    pub canonical_path: String,
    pub code: String,
    pub message: String,
}

fn has_parent_traversal(path: &Path) -> bool {
    path.components().any(|c| matches!(c, Component::ParentDir))
}

pub fn check_directory_access(raw_path: &str) -> DirAccessResult {
    let trimmed = raw_path.trim();
    if trimmed.is_empty() {
        return DirAccessResult {
            allowed: false,
            exists: false,
            readable: false,
            canonical_path: String::new(),
            code: "empty_path".into(),
            message: "目录路径为空".into(),
        };
    }
    let path = PathBuf::from(trimmed);
    if has_parent_traversal(&path) {
        return DirAccessResult {
            allowed: false,
            exists: false,
            readable: false,
            canonical_path: trimmed.into(),
            code: "invalid_path".into(),
            message: "目录路径包含非法跳转".into(),
        };
    }
    let canonical = fs::canonicalize(&path).unwrap_or_else(|_| path.clone());
    if !canonical.exists() {
        return DirAccessResult {
            allowed: false,
            exists: false,
            readable: false,
            canonical_path: canonical.display().to_string(),
            code: "not_found".into(),
            message: "目录不存在或已被移除".into(),
        };
    }
    if !canonical.is_dir() {
        return DirAccessResult {
            allowed: false,
            exists: true,
            readable: false,
            canonical_path: canonical.display().to_string(),
            code: "not_a_directory".into(),
            message: "目标路径不是目录".into(),
        };
    }
    // Check read permission directly without blocking valid root storage `/`.
    match fs::read_dir(&canonical) {
        Ok(_) => DirAccessResult {
            allowed: true,
            exists: true,
            readable: true,
            canonical_path: canonical.display().to_string(),
            code: "ok".into(),
            message: "OK".into(),
        },
        Err(err) => {
            let msg = match err.kind() {
                std::io::ErrorKind::PermissionDenied => "没有权限访问此目录",
                std::io::ErrorKind::NotFound => "目录不存在或已被移除",
                _ => "无法读取此目录内容",
            };
            DirAccessResult {
                allowed: false,
                exists: true,
                readable: false,
                canonical_path: canonical.display().to_string(),
                code: "permission_denied".into(),
                message: msg.into(),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn allows_root_storage_read_only() {
        let res = check_directory_access("/");
        assert!(res.allowed);
        assert!(res.readable);
        assert_eq!(res.canonical_path, "/");
    }

    #[test]
    fn rejects_parent_traversal_and_missing_dirs() {
        assert!(!check_directory_access("/tmp/../etc").allowed);
        let missing = check_directory_access("/definitely/nonexistent/aetheris-dir-xyz");
        assert!(!missing.allowed);
        assert_eq!(missing.code, "not_found");
    }
}
