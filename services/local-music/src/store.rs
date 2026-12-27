//! Atomic JSON persistence and mutation helpers for the local music library.
use crate::model::{
    INDEX_SCHEMA_VERSION, LibraryIndex, PlaylistRecord, RecentEntry, now_ms,
};
use crate::scanner::{ScanReport, scan_library};
use aetheris_music_provider_api::{
    BrowseKind, BrowsePage, BrowseRequest, CollectionSummary, SearchResult, TrackMetadata,
};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

const MAX_RECENT_ITEMS: usize = 100;

pub struct LibraryStore {
    index_path: PathBuf,
    artwork_cache_dir: PathBuf,
    pub index: LibraryIndex,
}

impl LibraryStore {
    pub fn default_data_dir() -> PathBuf {
        std::env::var_os("XDG_DATA_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                let home = std::env::var_os("HOME").unwrap_or_default();
                PathBuf::from(home).join(".local/share")
            })
            .join("aetheris/music")
    }

    pub fn open(data_dir: impl AsRef<Path>) -> Self {
        let dir = data_dir.as_ref().to_path_buf();
        let index_path = dir.join("library.json");
        let artwork_cache_dir = dir.join("artwork");
        let index = fs::read_to_string(&index_path)
            .ok()
            .and_then(|raw| serde_json::from_str::<LibraryIndex>(&raw).ok())
            .filter(|idx| idx.schema_version == INDEX_SCHEMA_VERSION)
            .unwrap_or_default();
        Self {
            index_path,
            artwork_cache_dir,
            index,
        }
    }

    pub fn open_with_index_path(index_path: impl AsRef<Path>) -> Self {
        let path = index_path.as_ref().to_path_buf();
        let dir = path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(Self::default_data_dir);
        let artwork_cache_dir = dir.join("artwork");
        let index = fs::read_to_string(&path)
            .ok()
            .and_then(|raw| serde_json::from_str::<LibraryIndex>(&raw).ok())
            .filter(|idx| idx.schema_version == INDEX_SCHEMA_VERSION)
            .unwrap_or_default();
        Self {
            index_path: path,
            artwork_cache_dir,
            index,
        }
    }

    pub fn artwork_cache_dir(&self) -> &Path {
        &self.artwork_cache_dir
    }

    pub fn save(&self) -> Result<(), String> {
        if let Some(parent) = self.index_path.parent() {
            fs::create_dir_all(parent).map_err(|e| format!("无法创建索引目录: {e}"))?;
        }
        let tmp_path = self.index_path.with_extension("json.tmp");
        let json = serde_json::to_string_pretty(&self.index)
            .map_err(|e| format!("序列化索引失败: {e}"))?;
        fs::write(&tmp_path, json).map_err(|e| format!("写入临时索引失败: {e}"))?;
        fs::rename(&tmp_path, &self.index_path)
            .map_err(|e| format!("提交索引文件失败: {e}"))?;
        Ok(())
    }

    pub fn add_directory(&mut self, raw_path: &str) -> Result<String, String> {
        let trimmed = raw_path.trim();
        if trimmed.is_empty() {
            return Err("目录路径不能为空".into());
        }
        let expanded = expand_tilde(trimmed);
        let path = PathBuf::from(&expanded);
        if !path.exists() {
            return Err(format!("目录不存在：{expanded}"));
        }
        if !path.is_dir() {
            return Err(format!("所选路径不是文件夹：{expanded}"));
        }
        if let Err(err) = fs::read_dir(&path) {
            return Err(format!("目录不可读取（{expanded}）：{err}"));
        }
        let normalized = fs::canonicalize(&path)
            .unwrap_or(path)
            .to_string_lossy()
            .into_owned();
        if !self.index.directories.contains(&normalized) {
            self.index.directories.push(normalized.clone());
            self.save()?;
        }
        Ok(normalized)
    }

    pub fn remove_directory(&mut self, raw_path: &str) -> Result<bool, String> {
        let target = raw_path.trim();
        let before = self.index.directories.len();
        self.index.directories.retain(|d| d != target);
        let changed = self.index.directories.len() != before;
        if changed {
            self.save()?;
        }
        Ok(changed)
    }

    pub fn scan(&mut self) -> Result<ScanReport, String> {
        let report = scan_library(&mut self.index, &self.artwork_cache_dir);
        self.save()?;
        Ok(report)
    }

    pub fn sorted_tracks(&self) -> Vec<TrackMetadata> {
        let mut tracks: Vec<TrackMetadata> = self.index.tracks.values().cloned().collect();
        tracks.sort_by(|a, b| {
            a.artist
                .to_lowercase()
                .cmp(&b.artist.to_lowercase())
                .then_with(|| a.album.to_lowercase().cmp(&b.album.to_lowercase()))
                .then_with(|| a.disc_number.cmp(&b.disc_number))
                .then_with(|| a.track_number.cmp(&b.track_number))
                .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
        });
        tracks
    }

    pub fn toggle_favorite(&mut self, track_hash: &str) -> Result<bool, String> {
        let normalized = strip_provider_prefix(track_hash);
        if !self.index.tracks.contains_key(normalized) {
            return Err("未找到指定曲目".into());
        }
        let is_fav = if self.index.favorites.contains(normalized) {
            self.index.favorites.remove(normalized);
            false
        } else {
            self.index.favorites.insert(normalized.to_string());
            true
        };
        if let Some(track) = self.index.tracks.get_mut(normalized) {
            track.is_favorite = is_fav;
        }
        self.save()?;
        Ok(is_fav)
    }

    pub fn record_played(&mut self, track_hash: &str) -> Result<(), String> {
        let normalized = strip_provider_prefix(track_hash);
        if !self.index.tracks.contains_key(normalized) {
            return Ok(());
        }
        let ts = now_ms();
        self.index.recent.retain(|r| r.track_id != normalized);
        self.index.recent.insert(
            0,
            RecentEntry {
                track_id: normalized.to_string(),
                played_at_ms: ts,
            },
        );
        self.index.recent.truncate(MAX_RECENT_ITEMS);
        if let Some(track) = self.index.tracks.get_mut(normalized) {
            track.last_played_ms = Some(ts);
        }
        self.save()
    }

    pub fn create_playlist(&mut self, name: &str) -> Result<PlaylistRecord, String> {
        let clean = name.trim();
        if clean.is_empty() {
            return Err("歌单名称不能为空".into());
        }
        let id = format!("pl-{}", self.index.next_playlist_seq);
        self.index.next_playlist_seq += 1;
        let ts = now_ms();
        let record = PlaylistRecord {
            id,
            name: clean.to_string(),
            created_at_ms: ts,
            updated_at_ms: ts,
            track_ids: Vec::new(),
        };
        self.index.playlists.push(record.clone());
        self.save()?;
        Ok(record)
    }

    pub fn rename_playlist(&mut self, id: &str, name: &str) -> Result<PlaylistRecord, String> {
        let clean = name.trim();
        if clean.is_empty() {
            return Err("歌单名称不能为空".into());
        }
        let pl = self
            .index
            .playlists
            .iter_mut()
            .find(|p| p.id == id)
            .ok_or_else(|| "未找到指定歌单".to_string())?;
        pl.name = clean.to_string();
        pl.updated_at_ms = now_ms();
        let out = pl.clone();
        self.save()?;
        Ok(out)
    }

    pub fn delete_playlist(&mut self, id: &str) -> Result<bool, String> {
        let before = self.index.playlists.len();
        self.index.playlists.retain(|p| p.id != id);
        let changed = self.index.playlists.len() != before;
        if changed {
            self.save()?;
        }
        Ok(changed)
    }

    pub fn add_track_to_playlist(
        &mut self,
        playlist_id: &str,
        track_hash: &str,
    ) -> Result<PlaylistRecord, String> {
        let normalized = strip_provider_prefix(track_hash);
        if !self.index.tracks.contains_key(normalized) {
            return Err("未找到指定曲目".into());
        }
        let pl = self
            .index
            .playlists
            .iter_mut()
            .find(|p| p.id == playlist_id)
            .ok_or_else(|| "未找到指定歌单".to_string())?;
        if !pl.track_ids.iter().any(|id| id == normalized) {
            pl.track_ids.push(normalized.to_string());
        }
        pl.updated_at_ms = now_ms();
        let out = pl.clone();
        self.save()?;
        Ok(out)
    }

    pub fn remove_track_from_playlist(
        &mut self,
        playlist_id: &str,
        track_hash: &str,
    ) -> Result<PlaylistRecord, String> {
        let normalized = strip_provider_prefix(track_hash);
        let pl = self
            .index
            .playlists
            .iter_mut()
            .find(|p| p.id == playlist_id)
            .ok_or_else(|| "未找到指定歌单".to_string())?;
        pl.track_ids.retain(|id| id != normalized);
        pl.updated_at_ms = now_ms();
        let out = pl.clone();
        self.save()?;
        Ok(out)
    }

    pub fn save_queue(
        &mut self,
        track_ids: Vec<String>,
        current_index: i64,
        shuffle: bool,
        repeat_mode: String,
    ) -> Result<(), String> {
        self.index.queue.track_ids = track_ids
            .into_iter()
            .map(|id| strip_provider_prefix(&id).to_string())
            .filter(|id| self.index.tracks.contains_key(id))
            .collect();
        self.index.queue.current_index = if self.index.queue.track_ids.is_empty() {
            -1
        } else {
            current_index.clamp(0, self.index.queue.track_ids.len() as i64 - 1)
        };
        self.index.queue.shuffle = shuffle;
        self.index.queue.repeat_mode = match repeat_mode.as_str() {
            "all" | "one" => repeat_mode,
            _ => "off".into(),
        };
        self.save()
    }

    pub fn browse(&self, req: &BrowseRequest) -> BrowsePage {
        match req.kind {
            BrowseKind::Songs | BrowseKind::Category => {
                let all = self.sorted_tracks();
                let total = all.len();
                let tracks = paginate(all, req.offset, req.limit);
                BrowsePage {
                    kind: "songs".into(),
                    total,
                    has_more: req.offset + tracks.len() < total,
                    tracks,
                    ..Default::default()
                }
            }
            BrowseKind::Favorites => {
                let all: Vec<TrackMetadata> = self
                    .sorted_tracks()
                    .into_iter()
                    .filter(|t| self.index.favorites.contains(&t.id.item_id))
                    .collect();
                let total = all.len();
                let tracks = paginate(all, req.offset, req.limit);
                BrowsePage {
                    kind: "favorites".into(),
                    total,
                    has_more: req.offset + tracks.len() < total,
                    tracks,
                    ..Default::default()
                }
            }
            BrowseKind::Recent => {
                let all: Vec<TrackMetadata> = self
                    .index
                    .recent
                    .iter()
                    .filter_map(|r| self.index.tracks.get(&r.track_id).cloned())
                    .collect();
                let total = all.len();
                let tracks = paginate(all, req.offset, req.limit);
                BrowsePage {
                    kind: "recent".into(),
                    total,
                    has_more: req.offset + tracks.len() < total,
                    tracks,
                    ..Default::default()
                }
            }
            BrowseKind::Albums => {
                if let Some(album_id) = &req.parent_id {
                    let tracks: Vec<TrackMetadata> = self
                        .sorted_tracks()
                        .into_iter()
                        .filter(|t| album_key(t) == *album_id)
                        .collect();
                    let total = tracks.len();
                    return BrowsePage {
                        kind: "album_tracks".into(),
                        total,
                        tracks: paginate(tracks, req.offset, req.limit),
                        ..Default::default()
                    };
                }
                let cols = self.build_albums();
                let total = cols.len();
                let collections = paginate(cols, req.offset, req.limit);
                BrowsePage {
                    kind: "albums".into(),
                    total,
                    has_more: req.offset + collections.len() < total,
                    collections,
                    ..Default::default()
                }
            }
            BrowseKind::Artists => {
                if let Some(artist_id) = &req.parent_id {
                    let tracks: Vec<TrackMetadata> = self
                        .sorted_tracks()
                        .into_iter()
                        .filter(|t| artist_key(t) == *artist_id)
                        .collect();
                    let total = tracks.len();
                    return BrowsePage {
                        kind: "artist_tracks".into(),
                        total,
                        tracks: paginate(tracks, req.offset, req.limit),
                        ..Default::default()
                    };
                }
                let cols = self.build_artists();
                let total = cols.len();
                let collections = paginate(cols, req.offset, req.limit);
                BrowsePage {
                    kind: "artists".into(),
                    total,
                    has_more: req.offset + collections.len() < total,
                    collections,
                    ..Default::default()
                }
            }
            BrowseKind::Folders => {
                if let Some(folder_path) = &req.parent_id {
                    let tracks: Vec<TrackMetadata> = self
                        .sorted_tracks()
                        .into_iter()
                        .filter(|t| t.folder.as_deref() == Some(folder_path.as_str()))
                        .collect();
                    let total = tracks.len();
                    return BrowsePage {
                        kind: "folder_tracks".into(),
                        total,
                        tracks: paginate(tracks, req.offset, req.limit),
                        ..Default::default()
                    };
                }
                let cols = self.build_folders();
                let total = cols.len();
                let collections = paginate(cols, req.offset, req.limit);
                BrowsePage {
                    kind: "folders".into(),
                    total,
                    has_more: req.offset + collections.len() < total,
                    collections,
                    ..Default::default()
                }
            }
            BrowseKind::Playlists => {
                if let Some(pl_id) = &req.parent_id {
                    let tracks: Vec<TrackMetadata> = self
                        .index
                        .playlists
                        .iter()
                        .find(|p| p.id == *pl_id)
                        .map(|p| {
                            p.track_ids
                                .iter()
                                .filter_map(|id| self.index.tracks.get(id).cloned())
                                .collect()
                        })
                        .unwrap_or_default();
                    let total = tracks.len();
                    return BrowsePage {
                        kind: "playlist_tracks".into(),
                        total,
                        tracks: paginate(tracks, req.offset, req.limit),
                        ..Default::default()
                    };
                }
                let cols = self.build_playlists();
                let total = cols.len();
                let collections = paginate(cols, req.offset, req.limit);
                BrowsePage {
                    kind: "playlists".into(),
                    total,
                    has_more: req.offset + collections.len() < total,
                    collections,
                    ..Default::default()
                }
            }
        }
    }

    pub fn search(&self, query: &str, limit: usize) -> SearchResult {
        let q = query.trim().to_lowercase();
        if q.is_empty() {
            return SearchResult::default();
        }
        let tracks: Vec<TrackMetadata> = self
            .sorted_tracks()
            .into_iter()
            .filter(|t| {
                t.title.to_lowercase().contains(&q)
                    || t.artist.to_lowercase().contains(&q)
                    || t.album.to_lowercase().contains(&q)
                    || t.path
                        .as_deref()
                        .map(|p| p.to_lowercase().contains(&q))
                        .unwrap_or(false)
            })
            .take(limit)
            .collect();
        let albums: Vec<CollectionSummary> = self
            .build_albums()
            .into_iter()
            .filter(|c| c.title.to_lowercase().contains(&q) || c.subtitle.to_lowercase().contains(&q))
            .take(limit)
            .collect();
        let artists: Vec<CollectionSummary> = self
            .build_artists()
            .into_iter()
            .filter(|c| c.title.to_lowercase().contains(&q))
            .take(limit)
            .collect();
        let playlists: Vec<CollectionSummary> = self
            .build_playlists()
            .into_iter()
            .filter(|c| c.title.to_lowercase().contains(&q))
            .take(limit)
            .collect();
        SearchResult {
            query: query.trim().to_string(),
            tracks,
            albums,
            artists,
            playlists,
        }
    }

    pub fn build_albums(&self) -> Vec<CollectionSummary> {
        let mut map: BTreeMap<String, CollectionSummary> = BTreeMap::new();
        for track in self.index.tracks.values() {
            let key = album_key(track);
            let entry = map.entry(key.clone()).or_insert_with(|| CollectionSummary {
                id: key,
                provider_id: "local".into(),
                kind: BrowseKind::Albums,
                title: track.album.clone(),
                subtitle: track
                    .album_artist
                    .clone()
                    .unwrap_or_else(|| track.artist.clone()),
                artwork_uri: track.artwork_uri.clone(),
                track_count: 0,
                total_duration_ms: 0,
                path: None,
            });
            entry.track_count += 1;
            entry.total_duration_ms += track.duration_ms;
            if entry.artwork_uri.is_none() && track.artwork_uri.is_some() {
                entry.artwork_uri = track.artwork_uri.clone();
            }
        }
        let mut out: Vec<CollectionSummary> = map.into_values().collect();
        out.sort_by_key(|a| a.title.to_lowercase());
        out
    }

    pub fn build_artists(&self) -> Vec<CollectionSummary> {
        let mut map: BTreeMap<String, CollectionSummary> = BTreeMap::new();
        for track in self.index.tracks.values() {
            let key = artist_key(track);
            let entry = map.entry(key.clone()).or_insert_with(|| CollectionSummary {
                id: key,
                provider_id: "local".into(),
                kind: BrowseKind::Artists,
                title: track.artist.clone(),
                subtitle: String::new(),
                artwork_uri: track.artwork_uri.clone(),
                track_count: 0,
                total_duration_ms: 0,
                path: None,
            });
            entry.track_count += 1;
            entry.total_duration_ms += track.duration_ms;
            if entry.artwork_uri.is_none() && track.artwork_uri.is_some() {
                entry.artwork_uri = track.artwork_uri.clone();
            }
        }
        for artist in map.values_mut() {
            artist.subtitle = format!("{} 首曲目", artist.track_count);
        }
        let mut out: Vec<CollectionSummary> = map.into_values().collect();
        out.sort_by_key(|a| a.title.to_lowercase());
        out
    }

    pub fn build_folders(&self) -> Vec<CollectionSummary> {
        let mut map: BTreeMap<String, CollectionSummary> = BTreeMap::new();
        for track in self.index.tracks.values() {
            let Some(folder) = &track.folder else {
                continue;
            };
            let folder_name = Path::new(folder)
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| folder.clone());
            let entry = map
                .entry(folder.clone())
                .or_insert_with(|| CollectionSummary {
                    id: folder.clone(),
                    provider_id: "local".into(),
                    kind: BrowseKind::Folders,
                    title: folder_name,
                    subtitle: folder.clone(),
                    artwork_uri: track.artwork_uri.clone(),
                    track_count: 0,
                    total_duration_ms: 0,
                    path: Some(folder.clone()),
                });
            entry.track_count += 1;
            entry.total_duration_ms += track.duration_ms;
            if entry.artwork_uri.is_none() && track.artwork_uri.is_some() {
                entry.artwork_uri = track.artwork_uri.clone();
            }
        }
        let mut out: Vec<CollectionSummary> = map.into_values().collect();
        out.sort_by(|a, b| a.path.cmp(&b.path));
        out
    }

    pub fn build_playlists(&self) -> Vec<CollectionSummary> {
        self.index
            .playlists
            .iter()
            .map(|pl| {
                let mut total_ms = 0u64;
                let mut artwork = None;
                let mut valid_count = 0usize;
                for tid in &pl.track_ids {
                    if let Some(t) = self.index.tracks.get(tid) {
                        valid_count += 1;
                        total_ms += t.duration_ms;
                        if artwork.is_none() && t.artwork_uri.is_some() {
                            artwork = t.artwork_uri.clone();
                        }
                    }
                }
                CollectionSummary {
                    id: pl.id.clone(),
                    provider_id: "local".into(),
                    kind: BrowseKind::Playlists,
                    title: pl.name.clone(),
                    subtitle: format!("{valid_count} 首曲目"),
                    artwork_uri: artwork,
                    track_count: valid_count,
                    total_duration_ms: total_ms,
                    path: None,
                }
            })
            .collect()
    }

    pub fn snapshot_json(&self) -> serde_json::Value {
        let queue_tracks: Vec<TrackMetadata> = self
            .index
            .queue
            .track_ids
            .iter()
            .filter_map(|id| self.index.tracks.get(id).cloned())
            .collect();
        serde_json::json!({
            "directories": self.index.directories,
            "tracks": self.sorted_tracks(),
            "albums": self.build_albums(),
            "artists": self.build_artists(),
            "folders": self.build_folders(),
            "favorites": self.browse(&BrowseRequest { kind: BrowseKind::Favorites, parent_id: None, offset: 0, limit: 10000 }).tracks,
            "recent": self.browse(&BrowseRequest { kind: BrowseKind::Recent, parent_id: None, offset: 0, limit: 100 }).tracks,
            "playlists": self.build_playlists(),
            "queue": {
                "tracks": queue_tracks,
                "current_index": self.index.queue.current_index,
                "shuffle": self.index.queue.shuffle,
                "repeat_mode": self.index.queue.repeat_mode,
            },
            "warnings": self.index.warnings,
            "last_scan_ms": self.index.last_scan_ms,
            "index_path": self.index_path.to_string_lossy(),
        })
    }
}

pub fn strip_provider_prefix(id: &str) -> &str {
    id.strip_prefix("local:").unwrap_or(id)
}

fn album_key(track: &TrackMetadata) -> String {
    let artist = track.album_artist.as_deref().unwrap_or(&track.artist);
    crate::model::stable_hash_hex(&format!("{}::{}", track.album.to_lowercase(), artist.to_lowercase()))
}

fn artist_key(track: &TrackMetadata) -> String {
    crate::model::stable_hash_hex(&track.artist.to_lowercase())
}

fn expand_tilde(path: &str) -> String {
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

fn paginate<T>(items: Vec<T>, offset: usize, limit: usize) -> Vec<T> {
    items.into_iter().skip(offset).take(limit).collect()
}
