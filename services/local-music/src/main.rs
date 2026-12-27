//! `aetheris-music-service`: pure-Rust local music library daemon & CLI.
//!
//! Default mode reads newline-delimited JSON commands from stdin and writes
//! JSON responses to stdout so the Shell UI stays thin and contains zero
//! library-indexing business logic. No online music plugins are enabled by
//! default; `providers.list` always reflects only the registered providers.
use aetheris_local_music::{LibraryStore, LocalMusicProvider, load_lyrics_for_track};
use aetheris_music_provider_api::{
    BrowseKind, BrowseRequest, MUSIC_PROVIDER_API_VERSION, MusicProviderRegistry, PlaybackEvent,
    StreamRequest, TrackId,
};
use serde_json::{Value, json};
use std::io::{self, BufRead, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};
use std::time::Duration;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut index_path: Option<PathBuf> = None;
    let mut scan_dir: Option<String> = None;
    let mut one_shot_request: Option<String> = None;
    let mut idx = 0usize;
    while idx < args.len() {
        match args[idx].as_str() {
            "--index-path" if idx + 1 < args.len() => {
                index_path = Some(PathBuf::from(&args[idx + 1]));
                idx += 2;
            }
            "--scan" if idx + 1 < args.len() => {
                scan_dir = Some(args[idx + 1].clone());
                idx += 2;
            }
            "--request" if idx + 1 < args.len() => {
                one_shot_request = Some(args[idx + 1].clone());
                idx += 2;
            }
            "--version" => {
                println!(
                    "{}",
                    json!({
                        "service": "aetheris-music-service",
                        "version": env!("CARGO_PKG_VERSION"),
                        "provider_api_version": MUSIC_PROVIDER_API_VERSION,
                    })
                );
                return;
            }
            _ => idx += 1,
        }
    }

    let resolved_index = index_path
        .or_else(|| std::env::var_os("AETHERIS_MUSIC_INDEX").map(PathBuf::from));
    let mut store = match resolved_index {
        Some(path) => LibraryStore::open_with_index_path(path),
        None => LibraryStore::open(LibraryStore::default_data_dir()),
    };

    if let Some(dir) = scan_dir {
        if let Err(err) = store.add_directory(&dir) {
            eprintln!("{err}");
            std::process::exit(1);
        }
        match store.scan() {
            Ok(report) => {
                println!("{}", serde_json::to_string_pretty(&report).unwrap());
                return;
            }
            Err(err) => {
                eprintln!("{err}");
                std::process::exit(1);
            }
        }
    }

    let shared_store = Arc::new(RwLock::new(store));
    let registry = MusicProviderRegistry::default();
    let local_provider = Arc::new(LocalMusicProvider::new(Arc::clone(&shared_store)));
    if let Err(err) = registry.register(local_provider, Duration::from_secs(5)) {
        eprintln!("failed to register local provider: {err}");
        std::process::exit(1);
    }

    if let Some(raw) = one_shot_request {
        let resp = handle_line(&raw, &shared_store, &registry);
        println!("{resp}");
        return;
    }

    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut out = stdout.lock();
    for line in stdin.lock().lines() {
        let Ok(line) = line else {
            break;
        };
        if line.trim().is_empty() {
            continue;
        }
        let resp = handle_line(&line, &shared_store, &registry);
        if writeln!(out, "{resp}").is_err() || out.flush().is_err() {
            break;
        }
    }
}

fn handle_line(
    raw: &str,
    store_lock: &Arc<RwLock<LibraryStore>>,
    registry: &MusicProviderRegistry,
) -> String {
    let parsed: Value = match serde_json::from_str(raw) {
        Ok(v) => v,
        Err(err) => {
            return serde_json::to_string(&json!({
                "ok": false,
                "error": format!("无效请求 JSON: {err}"),
            }))
            .unwrap();
        }
    };
    let req_id = parsed.get("id").cloned();
    let method = parsed.get("method").and_then(Value::as_str).unwrap_or("");
    let params = parsed.get("params").cloned().unwrap_or_else(|| json!({}));

    let result = dispatch(method, &params, store_lock, registry);
    let mut env = match result {
        Ok(data) => json!({ "ok": true, "data": data }),
        Err(err) => json!({ "ok": false, "error": err }),
    };
    if let Some(id) = req_id {
        env["id"] = id;
    }
    serde_json::to_string(&env).unwrap()
}

fn dispatch(
    method: &str,
    params: &Value,
    store_lock: &Arc<RwLock<LibraryStore>>,
    registry: &MusicProviderRegistry,
) -> Result<Value, String> {
    match method {
        "ping" => Ok(json!({
            "service": "aetheris-music-service",
            "api_version": MUSIC_PROVIDER_API_VERSION,
        })),
        "providers.list" => Ok(json!({
            "api_version": MUSIC_PROVIDER_API_VERSION,
            "providers": registry.list(),
        })),
        "fs.mounts" => {
            let mounts = aetheris_local_music::list_mount_points();
            Ok(json!({ "mounts": mounts }))
        }
        "fs.list_dir" => {
            let path = params.get("path").and_then(Value::as_str);
            let listing = aetheris_local_music::browse_directory(path);
            serde_json::to_value(listing).map_err(|e| e.to_string())
        }
        "library.snapshot" => {
            let store = store_lock.read().map_err(|_| "索引锁异常".to_string())?;
            let mut snap = store.snapshot_json();
            snap["providers"] = serde_json::to_value(registry.list()).unwrap_or_else(|_| json!([]));
            Ok(snap)
        }
        "library.add_directory" => {
            let path = params
                .get("path")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 path 参数".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let normalized = store.add_directory(path)?;
            let report = store.scan()?;
            Ok(json!({
                "directory": normalized,
                "report": report,
                "snapshot": store.snapshot_json(),
            }))
        }
        "library.remove_directory" => {
            let path = params
                .get("path")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 path 参数".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let removed = store.remove_directory(path)?;
            let report = store.scan()?;
            Ok(json!({
                "removed": removed,
                "report": report,
                "snapshot": store.snapshot_json(),
            }))
        }
        "library.scan" => {
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let report = store.scan()?;
            Ok(json!({
                "report": report,
                "snapshot": store.snapshot_json(),
            }))
        }
        "library.browse" => {
            let kind_str = params
                .get("kind")
                .and_then(Value::as_str)
                .unwrap_or("songs");
            let kind = match kind_str {
                "albums" => BrowseKind::Albums,
                "artists" => BrowseKind::Artists,
                "folders" => BrowseKind::Folders,
                "favorites" => BrowseKind::Favorites,
                "recent" => BrowseKind::Recent,
                "playlists" => BrowseKind::Playlists,
                _ => BrowseKind::Songs,
            };
            let parent_id = params
                .get("parent_id")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            let offset = params.get("offset").and_then(Value::as_u64).unwrap_or(0) as usize;
            let limit = params
                .get("limit")
                .and_then(Value::as_u64)
                .unwrap_or(500) as usize;
            let store = store_lock.read().map_err(|_| "索引锁异常".to_string())?;
            let page = store.browse(&BrowseRequest {
                kind,
                parent_id,
                offset,
                limit,
            });
            serde_json::to_value(page).map_err(|e| e.to_string())
        }
        "library.search" => {
            let query = params
                .get("query")
                .and_then(Value::as_str)
                .unwrap_or("");
            let limit = params
                .get("limit")
                .and_then(Value::as_u64)
                .unwrap_or(50) as usize;
            let store = store_lock.read().map_err(|_| "索引锁异常".to_string())?;
            serde_json::to_value(store.search(query, limit)).map_err(|e| e.to_string())
        }
        "favorites.toggle" => {
            let track_id = params
                .get("track_id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 track_id".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let is_favorite = store.toggle_favorite(track_id)?;
            Ok(json!({
                "track_id": track_id,
                "is_favorite": is_favorite,
                "snapshot": store.snapshot_json(),
            }))
        }
        "recent.record" => {
            let track_id = params
                .get("track_id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 track_id".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            store.record_played(track_id)?;
            Ok(json!({ "ok": true, "snapshot": store.snapshot_json() }))
        }
        "playlists.create" => {
            let name = params
                .get("name")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少歌单名称".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let playlist = store.create_playlist(name)?;
            Ok(json!({ "playlist": playlist, "snapshot": store.snapshot_json() }))
        }
        "playlists.rename" => {
            let id = params
                .get("id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少歌单 id".to_string())?;
            let name = params
                .get("name")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少新名称".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let playlist = store.rename_playlist(id, name)?;
            Ok(json!({ "playlist": playlist, "snapshot": store.snapshot_json() }))
        }
        "playlists.delete" => {
            let id = params
                .get("id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少歌单 id".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let deleted = store.delete_playlist(id)?;
            Ok(json!({ "deleted": deleted, "snapshot": store.snapshot_json() }))
        }
        "playlists.add_track" => {
            let playlist_id = params
                .get("playlist_id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 playlist_id".to_string())?;
            let track_id = params
                .get("track_id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 track_id".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let playlist = store.add_track_to_playlist(playlist_id, track_id)?;
            Ok(json!({ "playlist": playlist, "snapshot": store.snapshot_json() }))
        }
        "playlists.remove_track" => {
            let playlist_id = params
                .get("playlist_id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 playlist_id".to_string())?;
            let track_id = params
                .get("track_id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 track_id".to_string())?;
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            let playlist = store.remove_track_from_playlist(playlist_id, track_id)?;
            Ok(json!({ "playlist": playlist, "snapshot": store.snapshot_json() }))
        }
        "queue.save" => {
            let track_ids: Vec<String> = params
                .get("track_ids")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(Value::as_str)
                        .map(str::to_string)
                        .collect()
                })
                .unwrap_or_default();
            let current_index = params
                .get("current_index")
                .and_then(Value::as_i64)
                .unwrap_or(-1);
            let shuffle = params
                .get("shuffle")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let repeat_mode = params
                .get("repeat_mode")
                .and_then(Value::as_str)
                .unwrap_or("off")
                .to_string();
            let mut store = store_lock.write().map_err(|_| "索引锁异常".to_string())?;
            store.save_queue(track_ids, current_index, shuffle, repeat_mode)?;
            Ok(json!({ "saved": true }))
        }
        "lyrics.get" => {
            let path = params.get("path").and_then(Value::as_str);
            let track_id = params.get("track_id").and_then(Value::as_str);
            let resolved = if let Some(p) = path {
                Some(p.to_string())
            } else if let Some(id) = track_id {
                let store = store_lock.read().map_err(|_| "索引锁异常".to_string())?;
                let key = aetheris_local_music::store::strip_provider_prefix(id);
                store.index.tracks.get(key).and_then(|t| t.path.clone())
            } else {
                None
            };
            let doc = resolved.and_then(|p| load_lyrics_for_track(Path::new(&p)));
            Ok(json!({ "lyrics": doc }))
        }
        "track.inspect" => {
            let path_str = params
                .get("path")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|p| !p.is_empty())
                .ok_or_else(|| "缺少 path".to_string())?;
            let path = Path::new(path_str);
            let canonical_str = std::fs::canonicalize(path)
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or_else(|_| path_str.to_string());
            let (existing, artwork_cache_dir) = {
                let store = store_lock.read().map_err(|_| "索引锁异常".to_string())?;
                let found = store
                    .index
                    .tracks
                    .values()
                    .find(|t| {
                        t.path.as_deref() == Some(path_str)
                            || t.path.as_deref() == Some(canonical_str.as_str())
                    })
                    .cloned();
                (found, store.artwork_cache_dir().to_path_buf())
            };
            if let Some(track) = existing {
                Ok(json!({ "track": track }))
            } else {
                let target_path = if path.exists() {
                    path
                } else {
                    Path::new(&canonical_str)
                };
                let track =
                    aetheris_local_music::metadata::extract_metadata(target_path, &artwork_cache_dir);
                Ok(json!({ "track": track }))
            }
        }
        "playback.resolve" => {
            let provider_id = params
                .get("provider_id")
                .and_then(Value::as_str)
                .unwrap_or("local");
            let item_id = params
                .get("track_id")
                .and_then(Value::as_str)
                .ok_or_else(|| "缺少 track_id".to_string())?;
            let req = StreamRequest {
                track_id: TrackId::new(
                    provider_id,
                    aetheris_local_music::store::strip_provider_prefix(item_id),
                ),
                preferred_quality: None,
            };
            let rt = tokio::runtime::Builder::new_current_thread()
                .enable_time()
                .build()
                .map_err(|e| e.to_string())?;
            let res = rt
                .block_on(registry.resolve_stream(req))
                .map_err(|e| e.message)?;
            serde_json::to_value(res).map_err(|e| e.to_string())
        }
        "playback.event" => {
            if let Ok(event) = serde_json::from_value::<PlaybackEvent>(params.clone()) {
                let rt = tokio::runtime::Builder::new_current_thread()
                    .enable_time()
                    .build()
                    .map_err(|e| e.to_string())?;
                let _ = rt.block_on(registry.broadcast_playback_event(event));
            }
            Ok(json!({ "accepted": true }))
        }
        other => Err(format!("未知音乐服务方法: {other}")),
    }
}
