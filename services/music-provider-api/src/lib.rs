//! Aetheris Music Provider API (v1).
//!
//! Defines the versioned Rust trait, IPC/D-Bus protocol envelopes, and
//! timeout/error-isolated provider registry shared by the built-in local music
//! library and optional future music plugins (online sources, WebDAV, lyrics,
//! metadata). No online music plugin is enabled or bundled by default.

pub mod error;
pub mod protocol;
pub mod registry;

pub use error::{
    CAP_ARTWORK, CAP_AUTH, CAP_BROWSE, CAP_LOCAL_LIBRARY, CAP_LYRICS, CAP_METADATA, CAP_SEARCH,
    CAP_STREAM, CAP_WEBDAV, DEFAULT_PROVIDER_TIMEOUT_MS, ErrorCode, MUSIC_PROVIDER_API_VERSION,
    MUSIC_PROVIDER_DBUS_INTERFACE, MusicProviderError, ProviderResult, TOPIC_MUSIC_PLAYBACK_EVENT,
    TOPIC_MUSIC_PROVIDER_STATUS, TOPIC_MUSIC_REQUEST, TOPIC_MUSIC_RESPONSE,
};
pub use protocol::{
    ArtworkRequest, ArtworkResource, AuthState, BrowseKind, BrowsePage, BrowseRequest,
    CollectionSummary, LyricLine, LyricsDocument, LyricsRequest, MusicRpcRequest,
    MusicRpcResponse, PlaybackEvent, ProviderCapabilities, ProviderDescriptor, ProviderKind,
    SearchRequest, SearchResult, StreamRequest, StreamResolution, StreamSource, TrackId,
    TrackMetadata, TrackStatus, decode_rpc_request, encode_rpc_request,
};
pub use registry::{MusicProvider, MusicProviderRegistry, ProviderHealth};

#[cfg(test)]
mod tests {
    use super::*;
    use semver::Version;
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    struct MockOnlineProvider {
        id: &'static str,
        api_version: u32,
        sleep_ms: u64,
        panic_on_search: bool,
        events: Arc<Mutex<Vec<String>>>,
    }

    impl MusicProvider for MockOnlineProvider {
        fn descriptor(&self) -> ProviderDescriptor {
            ProviderDescriptor {
                id: self.id.into(),
                name: "Mock Online Stub".into(),
                version: Version::new(0, 1, 0),
                api_version: self.api_version,
                kind: ProviderKind::Online,
                description: "Unit test stub only; never packaged".into(),
                capabilities: ProviderCapabilities {
                    search: true,
                    browse: true,
                    stream: true,
                    artwork: true,
                    lyrics: true,
                    auth: true,
                    metadata_lookup: true,
                    playback_events: true,
                    local_proxy: true,
                },
                requires_network: true,
                enabled: true,
                builtin: false,
            }
        }

        fn search(&self, req: &SearchRequest) -> ProviderResult<SearchResult> {
            if self.sleep_ms > 0 {
                std::thread::sleep(Duration::from_millis(self.sleep_ms));
            }
            if self.panic_on_search {
                panic!("simulated plugin crash");
            }
            Ok(SearchResult {
                query: req.query.clone(),
                tracks: vec![TrackMetadata {
                    id: TrackId::new(self.id, "mock-1"),
                    title: format!("Result for {}", req.query),
                    artist: "Mock Artist".into(),
                    album: "Mock Album".into(),
                    album_artist: None,
                    track_number: Some(1),
                    disc_number: None,
                    year: Some(2026),
                    genre: None,
                    duration_ms: 180_000,
                    format: "AAC".into(),
                    sample_rate: Some(44_100),
                    channels: Some(2),
                    bit_depth: None,
                    bitrate_kbps: Some(256),
                    file_size: 0,
                    path: None,
                    folder: None,
                    artwork_uri: None,
                    has_lyrics: true,
                    is_favorite: false,
                    status: TrackStatus::Ok,
                    error_message: None,
                    last_played_ms: None,
                }],
                ..Default::default()
            })
        }

        fn resolve_stream(&self, req: &StreamRequest) -> ProviderResult<StreamResolution> {
            Ok(StreamResolution {
                track_id: req.track_id.clone(),
                source: StreamSource::LocalProxy {
                    url: "http://127.0.0.1:0/mock-stream".into(),
                    expires_at_ms: Some(9_999_999),
                },
                mime_type: Some("audio/aac".into()),
                format: Some("AAC".into()),
                duration_ms: Some(180_000),
            })
        }

        fn auth_state(&self) -> ProviderResult<AuthState> {
            Ok(AuthState::SignedOut)
        }

        fn on_playback_event(&self, event: &PlaybackEvent) -> ProviderResult<()> {
            self.events
                .lock()
                .unwrap()
                .push(serde_json::to_string(event).unwrap());
            Ok(())
        }
    }

    #[tokio::test]
    async fn registry_isolates_timeouts_panics_and_missing_providers() {
        let registry = MusicProviderRegistry::new(2);
        let events = Arc::new(Mutex::new(Vec::new()));

        // Incompatible version rejected at registration.
        let bad = Arc::new(MockOnlineProvider {
            id: "mock-bad-ver",
            api_version: 99,
            sleep_ms: 0,
            panic_on_search: false,
            events: Arc::clone(&events),
        });
        assert!(matches!(
            registry.register(bad, Duration::from_millis(200)),
            Err(MusicProviderError {
                code: ErrorCode::IncompatibleVersion,
                ..
            })
        ));

        // Healthy mock provider.
        let good = Arc::new(MockOnlineProvider {
            id: "mock-ok",
            api_version: MUSIC_PROVIDER_API_VERSION,
            sleep_ms: 0,
            panic_on_search: false,
            events: Arc::clone(&events),
        });
        registry.register(good, Duration::from_millis(200)).unwrap();

        // Slow provider times out without blocking the healthy provider.
        let slow = Arc::new(MockOnlineProvider {
            id: "mock-slow",
            api_version: MUSIC_PROVIDER_API_VERSION,
            sleep_ms: 400,
            panic_on_search: false,
            events: Arc::clone(&events),
        });
        registry.register(slow, Duration::from_millis(40)).unwrap();

        // Crashing provider is isolated.
        let crash = Arc::new(MockOnlineProvider {
            id: "mock-crash",
            api_version: MUSIC_PROVIDER_API_VERSION,
            sleep_ms: 0,
            panic_on_search: true,
            events: Arc::clone(&events),
        });
        registry
            .register(crash, Duration::from_millis(200))
            .unwrap();

        let (res, errs) = registry
            .search_all(SearchRequest {
                query: "night".into(),
                limit: 10,
            })
            .await;
        assert_eq!(res.tracks.len(), 1);
        assert_eq!(res.tracks[0].id.provider_id, "mock-ok");
        assert_eq!(errs.len(), 2);

        // Missing provider degrades cleanly.
        let missing = registry
            .resolve_stream(StreamRequest {
                track_id: TrackId::new("not-installed", "1"),
                preferred_quality: None,
            })
            .await;
        assert!(matches!(
            missing,
            Err(MusicProviderError {
                code: ErrorCode::Unavailable,
                ..
            })
        ));

        // Playback event fan-out reaches healthy provider.
        let ev_errors = registry
            .broadcast_playback_event(PlaybackEvent::Started {
                track_id: TrackId::new("mock-ok", "mock-1"),
                position_ms: 0,
            })
            .await;
        assert!(ev_errors.is_empty());
        // All 3 registered providers accept playback events.
        assert_eq!(events.lock().unwrap().len(), 3);
    }

    #[test]
    fn rpc_envelope_roundtrip_and_version_check() {
        let req = MusicRpcRequest::Search(SearchRequest {
            query: "星海".into(),
            limit: 5,
        });
        let encoded = encode_rpc_request(42, &req);
        let (id, decoded) = decode_rpc_request(&encoded).unwrap();
        assert_eq!(id, 42);
        assert!(matches!(decoded, MusicRpcRequest::Search(_)));

        let mut bad = encoded;
        bad["api_version"] = serde_json::json!(2);
        assert!(matches!(
            decode_rpc_request(&bad),
            Err(MusicProviderError {
                code: ErrorCode::IncompatibleVersion,
                ..
            })
        ));
    }
}
