//! Language-independent protocol types shared by the local music library
//! and optional future music plugins (online services, WebDAV, lyrics, metadata).
use crate::error::MUSIC_PROVIDER_API_VERSION;
use semver::Version;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Kind of music data source.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ProviderKind {
    Local,
    Online,
    WebDav,
    Lyrics,
    Metadata,
}

/// Feature flags advertised by a provider during registration.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProviderCapabilities {
    #[serde(default)]
    pub search: bool,
    #[serde(default)]
    pub browse: bool,
    #[serde(default)]
    pub stream: bool,
    #[serde(default)]
    pub artwork: bool,
    #[serde(default)]
    pub lyrics: bool,
    #[serde(default)]
    pub auth: bool,
    #[serde(default)]
    pub metadata_lookup: bool,
    #[serde(default)]
    pub playback_events: bool,
    #[serde(default)]
    pub local_proxy: bool,
}

impl ProviderCapabilities {
    pub fn to_manifest_capabilities(&self) -> Vec<String> {
        let mut out = Vec::new();
        if self.search {
            out.push(crate::error::CAP_SEARCH.to_string());
        }
        if self.browse {
            out.push(crate::error::CAP_BROWSE.to_string());
        }
        if self.stream {
            out.push(crate::error::CAP_STREAM.to_string());
        }
        if self.artwork {
            out.push(crate::error::CAP_ARTWORK.to_string());
        }
        if self.lyrics {
            out.push(crate::error::CAP_LYRICS.to_string());
        }
        if self.auth {
            out.push(crate::error::CAP_AUTH.to_string());
        }
        if self.metadata_lookup {
            out.push(crate::error::CAP_METADATA.to_string());
        }
        out
    }
}

/// Static registration descriptor announced by a provider.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProviderDescriptor {
    pub id: String,
    pub name: String,
    pub version: Version,
    #[serde(default = "default_api_version")]
    pub api_version: u32,
    pub kind: ProviderKind,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub capabilities: ProviderCapabilities,
    #[serde(default)]
    pub requires_network: bool,
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub builtin: bool,
}

fn default_api_version() -> u32 {
    MUSIC_PROVIDER_API_VERSION
}

impl ProviderDescriptor {
    pub fn is_compatible(&self) -> bool {
        self.api_version == MUSIC_PROVIDER_API_VERSION
    }
}

/// Provider-scoped track identifier.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct TrackId {
    pub provider_id: String,
    pub item_id: String,
}

impl TrackId {
    pub fn new(provider_id: impl Into<String>, item_id: impl Into<String>) -> Self {
        Self {
            provider_id: provider_id.into(),
            item_id: item_id.into(),
        }
    }

    pub fn local(item_id: impl Into<String>) -> Self {
        Self::new("local", item_id)
    }

    pub fn canonical(&self) -> String {
        format!("{}:{}", self.provider_id, self.item_id)
    }
}

/// Health state of a single track item.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum TrackStatus {
    #[default]
    Ok,
    MissingTags,
    Corrupt,
    Unreadable,
    MissingFile,
}

/// Normalized track metadata returned by both local and plugin providers.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrackMetadata {
    pub id: TrackId,
    pub title: String,
    pub artist: String,
    pub album: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub album_artist: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub track_number: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub disc_number: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub year: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub genre: Option<String>,
    pub duration_ms: u64,
    pub format: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sample_rate: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub channels: Option<u16>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bit_depth: Option<u16>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bitrate_kbps: Option<u32>,
    #[serde(default)]
    pub file_size: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub artwork_uri: Option<String>,
    #[serde(default)]
    pub has_lyrics: bool,
    #[serde(default)]
    pub is_favorite: bool,
    #[serde(default)]
    pub status: TrackStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error_message: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_played_ms: Option<u64>,
}

/// Summary card for albums, artists, folders, playlists, or plugin categories.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CollectionSummary {
    pub id: String,
    pub provider_id: String,
    pub kind: BrowseKind,
    pub title: String,
    #[serde(default)]
    pub subtitle: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub artwork_uri: Option<String>,
    #[serde(default)]
    pub track_count: usize,
    #[serde(default)]
    pub total_duration_ms: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
}

/// Browse categories supported by the unified music data source contract.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BrowseKind {
    Songs,
    Albums,
    Artists,
    Folders,
    Favorites,
    Recent,
    Playlists,
    Category,
}

/// Request to browse a category or open a specific collection.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BrowseRequest {
    pub kind: BrowseKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent_id: Option<String>,
    #[serde(default)]
    pub offset: usize,
    #[serde(default = "default_limit")]
    pub limit: usize,
}

fn default_limit() -> usize {
    200
}

/// Paginated browse response.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct BrowsePage {
    pub kind: String,
    #[serde(default)]
    pub collections: Vec<CollectionSummary>,
    #[serde(default)]
    pub tracks: Vec<TrackMetadata>,
    #[serde(default)]
    pub total: usize,
    #[serde(default)]
    pub has_more: bool,
}

/// Cross-provider search request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SearchRequest {
    pub query: String,
    #[serde(default = "default_search_limit")]
    pub limit: usize,
}

fn default_search_limit() -> usize {
    50
}

/// Grouped search results.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SearchResult {
    #[serde(default)]
    pub query: String,
    #[serde(default)]
    pub tracks: Vec<TrackMetadata>,
    #[serde(default)]
    pub albums: Vec<CollectionSummary>,
    #[serde(default)]
    pub artists: Vec<CollectionSummary>,
    #[serde(default)]
    pub playlists: Vec<CollectionSummary>,
}

/// Stream resolution request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StreamRequest {
    pub track_id: TrackId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preferred_quality: Option<String>,
}

/// Resolved playback target consumed by libmpv.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum StreamSource {
    LocalFile {
        path: String,
    },
    RemoteUrl {
        url: String,
        #[serde(default)]
        headers: BTreeMap<String, String>,
    },
    LocalProxy {
        url: String,
        #[serde(default)]
        expires_at_ms: Option<u64>,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StreamResolution {
    pub track_id: TrackId,
    pub source: StreamSource,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mime_type: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub format: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u64>,
}

/// Artwork fetch request & response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ArtworkRequest {
    pub track_id: TrackId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preferred_size: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ArtworkResource {
    LocalFile { path: String, mime_type: String },
    RemoteUrl { url: String },
    InlineBase64 { mime_type: String, data: String },
}

/// Lyrics fetch request & parsed document.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricsRequest {
    pub track_id: TrackId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub artist: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LyricLine {
    pub time_ms: u64,
    pub text: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct LyricsDocument {
    #[serde(default)]
    pub source: String,
    #[serde(default)]
    pub has_synced: bool,
    #[serde(default)]
    pub offset_ms: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub artist: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub album: Option<String>,
    #[serde(default)]
    pub lines: Vec<LyricLine>,
    #[serde(default)]
    pub plain_text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub warning: Option<String>,
}

/// Optional authentication state for external plugins (local library is always `NotRequired`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum AuthState {
    NotRequired,
    SignedOut,
    Pending {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        message: Option<String>,
    },
    SignedIn {
        display_name: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        expires_at_ms: Option<u64>,
    },
    Expired {
        reason: String,
    },
}

/// Playback lifecycle events dispatched from the Shell to interested providers.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum PlaybackEvent {
    Started { track_id: TrackId, position_ms: u64 },
    Paused { track_id: TrackId, position_ms: u64 },
    Resumed { track_id: TrackId, position_ms: u64 },
    Stopped { track_id: Option<TrackId> },
    Seeked { track_id: TrackId, position_ms: u64 },
    Progress { track_id: TrackId, position_ms: u64, duration_ms: u64 },
    Ended { track_id: TrackId },
    Error { track_id: Option<TrackId>, message: String },
}

/// Versioned IPC request envelope carried inside `aetheris-plugin-protocol`.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "method", rename_all = "snake_case")]
pub enum MusicRpcRequest {
    Describe,
    Search(SearchRequest),
    Browse(BrowseRequest),
    GetTrack { track_id: TrackId },
    ResolveStream(StreamRequest),
    FetchArtwork(ArtworkRequest),
    FetchLyrics(LyricsRequest),
    AuthState,
    NotifyPlayback(PlaybackEvent),
}

/// Versioned IPC response envelope returned by a music provider plugin.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum MusicRpcResponse {
    Descriptor(ProviderDescriptor),
    SearchResult(SearchResult),
    BrowsePage(BrowsePage),
    Track(TrackMetadata),
    Stream(StreamResolution),
    Artwork(Option<ArtworkResource>),
    Lyrics(Option<LyricsDocument>),
    AuthState(AuthState),
    Ack,
}

/// Wrap a `MusicRpcRequest` as a JSON payload compatible with `plugin-host` pub/sub.
pub fn encode_rpc_request(request_id: u64, req: &MusicRpcRequest) -> serde_json::Value {
    serde_json::json!({
        "api_version": MUSIC_PROVIDER_API_VERSION,
        "request_id": request_id,
        "payload": req,
    })
}

/// Decode a `MusicRpcRequest` payload received from `plugin-host`.
pub fn decode_rpc_request(value: &serde_json::Value) -> crate::error::ProviderResult<(u64, MusicRpcRequest)> {
    let version = value
        .get("api_version")
        .and_then(serde_json::Value::as_u64)
        .ok_or_else(|| crate::error::MusicProviderError::invalid_request("missing api_version"))?;
    if version != u64::from(MUSIC_PROVIDER_API_VERSION) {
        return Err(crate::error::MusicProviderError::incompatible_version(
            version.min(u64::from(u32::MAX)) as u32,
        ));
    }
    let request_id = value
        .get("request_id")
        .and_then(serde_json::Value::as_u64)
        .unwrap_or(0);
    let payload = value
        .get("payload")
        .cloned()
        .ok_or_else(|| crate::error::MusicProviderError::invalid_request("missing payload"))?;
    let request: MusicRpcRequest = serde_json::from_value(payload)
        .map_err(|e| crate::error::MusicProviderError::invalid_request(e.to_string()))?;
    Ok((request_id, request))
}
