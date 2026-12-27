//! Recursive local directory scanner with symlink loop protection and incremental cache.
use crate::metadata::{extract_metadata, is_audio_file};
use crate::model::{CachedFingerprint, DirectoryWarning, LibraryIndex, now_ms};
use aetheris_music_provider_api::TrackMetadata;
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct ScanReport {
    pub scanned_directories: usize,
    pub total_tracks: usize,
    pub added_or_updated: usize,
    pub removed: usize,
    pub corrupt_count: usize,
    pub warnings: Vec<DirectoryWarning>,
}

pub fn scan_library(index: &mut LibraryIndex, artwork_cache_dir: &Path) -> ScanReport {
    let mut visited_dirs: BTreeSet<PathBuf> = BTreeSet::new();
    let mut discovered_paths: BTreeSet<String> = BTreeSet::new();
    let mut new_tracks: BTreeMap<String, TrackMetadata> = BTreeMap::new();
    let mut new_fingerprints: BTreeMap<String, CachedFingerprint> = BTreeMap::new();
    let mut warnings: Vec<DirectoryWarning> = Vec::new();
    let mut added_or_updated = 0usize;

    let dirs = index.directories.clone();
    for dir_str in &dirs {
        let dir = Path::new(dir_str);
        if !dir.exists() {
            warnings.push(DirectoryWarning {
                path: dir_str.clone(),
                reason: "目录不存在或已移除".into(),
            });
            continue;
        }
        if !dir.is_dir() {
            warnings.push(DirectoryWarning {
                path: dir_str.clone(),
                reason: "路径不是文件夹".into(),
            });
            continue;
        }
        if let Err(err) = fs::read_dir(dir) {
            warnings.push(DirectoryWarning {
                path: dir_str.clone(),
                reason: format!("目录无法读取: {err}"),
            });
            continue;
        }
        walk_dir(
            dir,
            artwork_cache_dir,
            &mut visited_dirs,
            &mut discovered_paths,
            index,
            &mut new_tracks,
            &mut new_fingerprints,
            &mut warnings,
            &mut added_or_updated,
        );
    }

    let prev_count = index.tracks.len();
    let mut removed = 0usize;
    for old_id in index.tracks.keys() {
        if !new_tracks.contains_key(old_id) {
            removed += 1;
        }
    }

    // Preserve user favorite flag and last_played_ms across rescans.
    let recent_map: BTreeMap<String, u64> = index
        .recent
        .iter()
        .map(|r| (r.track_id.clone(), r.played_at_ms))
        .collect();
    for (id, track) in &mut new_tracks {
        track.is_favorite = index.favorites.contains(id);
        track.last_played_ms = recent_map.get(id).copied();
    }

    let corrupt_count = new_tracks
        .values()
        .filter(|t| {
            matches!(
                t.status,
                aetheris_music_provider_api::TrackStatus::Corrupt
                    | aetheris_music_provider_api::TrackStatus::Unreadable
            )
        })
        .count();

    index.tracks = new_tracks;
    index.fingerprints = new_fingerprints;
    index.warnings = warnings.clone();
    index.last_scan_ms = Some(now_ms());

    // Prune deleted tracks from queue only if completely absent.
    index
        .queue
        .track_ids
        .retain(|id| index.tracks.contains_key(id));
    if index.queue.track_ids.is_empty() {
        index.queue.current_index = -1;
    } else if index.queue.current_index >= index.queue.track_ids.len() as i64 {
        index.queue.current_index = index.queue.track_ids.len() as i64 - 1;
    }

    let _ = prev_count;
    ScanReport {
        scanned_directories: dirs.len(),
        total_tracks: index.tracks.len(),
        added_or_updated,
        removed,
        corrupt_count,
        warnings,
    }
}

#[allow(clippy::too_many_arguments)]
fn walk_dir(
    dir: &Path,
    artwork_cache_dir: &Path,
    visited_dirs: &mut BTreeSet<PathBuf>,
    discovered_paths: &mut BTreeSet<String>,
    old_index: &LibraryIndex,
    new_tracks: &mut BTreeMap<String, TrackMetadata>,
    new_fingerprints: &mut BTreeMap<String, CachedFingerprint>,
    warnings: &mut Vec<DirectoryWarning>,
    added_or_updated: &mut usize,
) {
    let canonical = fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
    if !visited_dirs.insert(canonical) {
        return;
    }
    let entries = match fs::read_dir(dir) {
        Ok(it) => it,
        Err(err) => {
            warnings.push(DirectoryWarning {
                path: dir.to_string_lossy().into_owned(),
                reason: format!("子目录无法读取: {err}"),
            });
            return;
        }
    };

    for entry in entries {
        let entry = match entry {
            Ok(e) => e,
            Err(err) => {
                warnings.push(DirectoryWarning {
                    path: dir.to_string_lossy().into_owned(),
                    reason: format!("读取目录项失败: {err}"),
                });
                continue;
            }
        };
        let name = entry.file_name();
        let name_str = name.to_string_lossy();
        if name_str.starts_with('.') {
            continue;
        }
        let path = entry.path();
        if path.is_dir() {
            walk_dir(
                &path,
                artwork_cache_dir,
                visited_dirs,
                discovered_paths,
                old_index,
                new_tracks,
                new_fingerprints,
                warnings,
                added_or_updated,
            );
            continue;
        }
        if !path.is_file() || !is_audio_file(&path) {
            continue;
        }
        let path_key = path.to_string_lossy().into_owned();
        if !discovered_paths.insert(path_key.clone()) {
            continue;
        }

        let fp = fs::metadata(&path).ok().map(|m| CachedFingerprint {
            size: m.len(),
            modified_ms: m
                .modified()
                .ok()
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_millis().min(u128::from(u64::MAX)) as u64)
                .unwrap_or(0),
        });

        let track_hash = crate::model::stable_hash_hex(&path_key);
        let cache_hit = match (&fp, old_index.fingerprints.get(&track_hash), old_index.tracks.get(&track_hash)) {
            (Some(cur), Some(prev), Some(track)) => {
                cur.size == prev.size && cur.modified_ms == prev.modified_ms
                    && track.has_lyrics == crate::lyrics::has_lrc_for(&path)
            }
            _ => false,
        };

        let track = if cache_hit {
            old_index.tracks.get(&track_hash).cloned().unwrap()
        } else {
            *added_or_updated += 1;
            extract_metadata(&path, artwork_cache_dir)
        };

        if let Some(fingerprint) = fp {
            new_fingerprints.insert(track_hash.clone(), fingerprint);
        }
        new_tracks.insert(track_hash, track);
    }
}
