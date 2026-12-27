//! Persistent data model for the local music library.
use aetheris_music_provider_api::TrackMetadata;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

pub const INDEX_SCHEMA_VERSION: u32 = 1;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlaylistRecord {
    pub id: String,
    pub name: String,
    pub created_at_ms: u64,
    pub updated_at_ms: u64,
    #[serde(default)]
    pub track_ids: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecentEntry {
    pub track_id: String,
    pub played_at_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DirectoryWarning {
    pub path: String,
    pub reason: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct QueueState {
    #[serde(default)]
    pub track_ids: Vec<String>,
    pub current_index: i64,
    #[serde(default)]
    pub shuffle: bool,
    #[serde(default = "default_repeat")]
    pub repeat_mode: String,
}

impl Default for QueueState {
    fn default() -> Self {
        Self {
            track_ids: Vec::new(),
            current_index: -1,
            shuffle: false,
            repeat_mode: default_repeat(),
        }
    }
}

fn default_repeat() -> String {
    "off".into()
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CachedFingerprint {
    pub size: u64,
    pub modified_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LibraryIndex {
    pub schema_version: u32,
    #[serde(default)]
    pub directories: Vec<String>,
    #[serde(default)]
    pub tracks: BTreeMap<String, TrackMetadata>,
    #[serde(default)]
    pub fingerprints: BTreeMap<String, CachedFingerprint>,
    #[serde(default)]
    pub favorites: BTreeSet<String>,
    #[serde(default)]
    pub recent: Vec<RecentEntry>,
    #[serde(default)]
    pub playlists: Vec<PlaylistRecord>,
    #[serde(default)]
    pub queue: QueueState,
    #[serde(default)]
    pub warnings: Vec<DirectoryWarning>,
    #[serde(default)]
    pub last_scan_ms: Option<u64>,
    #[serde(default)]
    pub next_playlist_seq: u64,
}

impl Default for LibraryIndex {
    fn default() -> Self {
        Self {
            schema_version: INDEX_SCHEMA_VERSION,
            directories: Vec::new(),
            tracks: BTreeMap::new(),
            fingerprints: BTreeMap::new(),
            favorites: BTreeSet::new(),
            recent: Vec::new(),
            playlists: Vec::new(),
            queue: QueueState::default(),
            warnings: Vec::new(),
            last_scan_ms: None,
            next_playlist_seq: 1,
        }
    }
}

/// Deterministic 128-bit FNV-1a hex digest for stable track IDs & artwork cache filenames.
pub fn stable_hash_hex(input: &str) -> String {
    let mut h1: u64 = 0xcbf2_9ce4_8422_2325;
    let mut h2: u64 = 0xaf63_dc4c_8601_ec8c;
    for byte in input.as_bytes() {
        h1 ^= u64::from(*byte);
        h1 = h1.wrapping_mul(0x0100_0000_01b3);
        h2 ^= u64::from(*byte).wrapping_add(0x9e);
        h2 = h2.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{h1:016x}{h2:016x}")
}

pub fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis().min(u128::from(u64::MAX)) as u64)
        .unwrap_or(0)
}
