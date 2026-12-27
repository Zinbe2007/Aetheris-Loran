//! Provider trait, timeout/error isolation wrapper, and provider registry.
use crate::error::{ErrorCode, MusicProviderError, ProviderResult};
use crate::protocol::{
    ArtworkRequest, ArtworkResource, AuthState, BrowsePage, BrowseRequest, LyricsDocument,
    LyricsRequest, PlaybackEvent, ProviderDescriptor, SearchRequest, SearchResult, StreamRequest,
    StreamResolution, TrackId, TrackMetadata,
};
use std::collections::BTreeMap;
use std::sync::{Arc, RwLock};
use std::time::Duration;

/// Stable trait implemented by both the built-in local music provider and
/// external IPC/plugin proxy adapters.
///
/// Methods are synchronous on the trait boundary so local operations stay
/// lightweight while external IPC proxies can run inside bounded Tokio tasks
/// or worker threads via `IsolatedProvider`.
pub trait MusicProvider: Send + Sync {
    fn descriptor(&self) -> ProviderDescriptor;

    fn search(&self, req: &SearchRequest) -> ProviderResult<SearchResult> {
        let _ = req;
        Err(MusicProviderError::unsupported("music.search")
            .with_provider(self.descriptor().id))
    }

    fn browse(&self, req: &BrowseRequest) -> ProviderResult<BrowsePage> {
        let _ = req;
        Err(MusicProviderError::unsupported("music.browse")
            .with_provider(self.descriptor().id))
    }

    fn get_track(&self, id: &TrackId) -> ProviderResult<TrackMetadata> {
        let _ = id;
        Err(MusicProviderError::unsupported("music.metadata")
            .with_provider(self.descriptor().id))
    }

    fn resolve_stream(&self, req: &StreamRequest) -> ProviderResult<StreamResolution> {
        let _ = req;
        Err(MusicProviderError::unsupported("music.stream")
            .with_provider(self.descriptor().id))
    }

    fn fetch_artwork(&self, req: &ArtworkRequest) -> ProviderResult<Option<ArtworkResource>> {
        let _ = req;
        Ok(None)
    }

    fn fetch_lyrics(&self, req: &LyricsRequest) -> ProviderResult<Option<LyricsDocument>> {
        let _ = req;
        Ok(None)
    }

    fn auth_state(&self) -> ProviderResult<AuthState> {
        Ok(AuthState::NotRequired)
    }

    fn on_playback_event(&self, event: &PlaybackEvent) -> ProviderResult<()> {
        let _ = event;
        Ok(())
    }
}

/// Health snapshot exposed to diagnostics and the UI.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct ProviderHealth {
    pub descriptor: ProviderDescriptor,
    pub available: bool,
    pub consecutive_failures: u32,
    pub degraded: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_error: Option<String>,
}

struct ProviderEntry {
    provider: Arc<dyn MusicProvider>,
    timeout: Duration,
    consecutive_failures: u32,
    degraded: bool,
    last_error: Option<String>,
}

/// Thread-safe registry that isolates plugin failures and timeouts so that a
/// missing, slow, or crashed plugin never interrupts local playback.
pub struct MusicProviderRegistry {
    entries: RwLock<BTreeMap<String, ProviderEntry>>,
    max_consecutive_failures: u32,
}

impl Default for MusicProviderRegistry {
    fn default() -> Self {
        Self::new(3)
    }
}

impl MusicProviderRegistry {
    pub fn new(max_consecutive_failures: u32) -> Self {
        Self {
            entries: RwLock::new(BTreeMap::new()),
            max_consecutive_failures: max_consecutive_failures.max(1),
        }
    }

    /// Register a provider after checking contract API version compatibility.
    pub fn register(
        &self,
        provider: Arc<dyn MusicProvider>,
        timeout: Duration,
    ) -> ProviderResult<()> {
        let descriptor = provider.descriptor();
        if descriptor.id.trim().is_empty() {
            return Err(MusicProviderError::invalid_request("provider id cannot be empty"));
        }
        if !descriptor.is_compatible() {
            return Err(MusicProviderError::incompatible_version(descriptor.api_version)
                .with_provider(descriptor.id));
        }
        let mut entries = self
            .entries
            .write()
            .map_err(|_| MusicProviderError::new(ErrorCode::Internal, "registry lock poisoned", false))?;
        entries.insert(
            descriptor.id.clone(),
            ProviderEntry {
                provider,
                timeout,
                consecutive_failures: 0,
                degraded: false,
                last_error: None,
            },
        );
        Ok(())
    }

    pub fn unregister(&self, provider_id: &str) -> bool {
        self.entries
            .write()
            .map(|mut map| map.remove(provider_id).is_some())
            .unwrap_or(false)
    }

    pub fn list(&self) -> Vec<ProviderHealth> {
        let Ok(entries) = self.entries.read() else {
            return Vec::new();
        };
        entries
            .values()
            .map(|e| ProviderHealth {
                descriptor: e.provider.descriptor(),
                available: !e.degraded,
                consecutive_failures: e.consecutive_failures,
                degraded: e.degraded,
                last_error: e.last_error.clone(),
            })
            .collect()
    }

    /// Reset a degraded provider after reconnect/restart.
    pub fn reset_health(&self, provider_id: &str) {
        if let Ok(mut entries) = self.entries.write()
            && let Some(entry) = entries.get_mut(provider_id)
        {
            entry.consecutive_failures = 0;
            entry.degraded = false;
            entry.last_error = None;
        }
    }

    /// Execute a closure against a provider with timeout and panic/error isolation.
    pub async fn call_isolated<T, F>(&self, provider_id: &str, op: F) -> ProviderResult<T>
    where
        T: Send + 'static,
        F: FnOnce(Arc<dyn MusicProvider>) -> ProviderResult<T> + Send + 'static,
    {
        let (provider, timeout, degraded) = {
            let entries = self.entries.read().map_err(|_| {
                MusicProviderError::new(ErrorCode::Internal, "registry lock poisoned", false)
            })?;
            let Some(entry) = entries.get(provider_id) else {
                return Err(MusicProviderError::unavailable(format!(
                    "music provider '{provider_id}' is not installed or enabled"
                ))
                .with_provider(provider_id));
            };
            (Arc::clone(&entry.provider), entry.timeout, entry.degraded)
        };

        if degraded {
            return Err(MusicProviderError::unavailable(format!(
                "music provider '{provider_id}' is temporarily degraded"
            ))
            .with_provider(provider_id));
        }

        let id_owned = provider_id.to_string();
        let handle = tokio::task::spawn_blocking(move || {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| op(provider)))
        });

        let result = match tokio::time::timeout(timeout, handle).await {
            Err(_) => Err(MusicProviderError::timeout(
                provider_id,
                timeout.as_millis().min(u128::from(u64::MAX)) as u64,
            )),
            Ok(Err(join_err)) => Err(MusicProviderError::plugin_crashed(
                provider_id,
                join_err.to_string(),
            )),
            Ok(Ok(Err(_panic_payload))) => Err(MusicProviderError::plugin_crashed(
                provider_id,
                "provider panicked while handling request",
            )),
            Ok(Ok(Ok(inner))) => inner.map_err(|e| {
                if e.provider_id.is_none() {
                    e.with_provider(id_owned)
                } else {
                    e
                }
            }),
        };

        self.record_outcome(provider_id, &result);
        result
    }

    fn record_outcome<T>(&self, provider_id: &str, result: &ProviderResult<T>) {
        let Ok(mut entries) = self.entries.write() else {
            return;
        };
        let Some(entry) = entries.get_mut(provider_id) else {
            return;
        };
        match result {
            Ok(_) => {
                entry.consecutive_failures = 0;
                entry.degraded = false;
                entry.last_error = None;
            }
            Err(err) => {
                if matches!(
                    err.code,
                    ErrorCode::Timeout
                        | ErrorCode::PluginCrashed
                        | ErrorCode::Unavailable
                        | ErrorCode::NetworkError
                ) {
                    entry.consecutive_failures = entry.consecutive_failures.saturating_add(1);
                    entry.last_error = Some(err.message.clone());
                    if entry.consecutive_failures >= self.max_consecutive_failures {
                        entry.degraded = true;
                    }
                }
            }
        }
    }

    /// Resolve a stream with automatic graceful error propagation.
    pub async fn resolve_stream(&self, req: StreamRequest) -> ProviderResult<StreamResolution> {
        let pid = req.track_id.provider_id.clone();
        self.call_isolated(&pid, move |p| p.resolve_stream(&req))
            .await
    }

    /// Search across all enabled providers that advertise `search`, isolating failures.
    pub async fn search_all(&self, req: SearchRequest) -> (SearchResult, Vec<MusicProviderError>) {
        let targets: Vec<String> = self
            .list()
            .into_iter()
            .filter(|h| h.available && h.descriptor.enabled && h.descriptor.capabilities.search)
            .map(|h| h.descriptor.id)
            .collect();
        let mut combined = SearchResult {
            query: req.query.clone(),
            ..Default::default()
        };
        let mut errors = Vec::new();
        for pid in targets {
            let req_clone = req.clone();
            match self.call_isolated(&pid, move |p| p.search(&req_clone)).await {
                Ok(res) => {
                    combined.tracks.extend(res.tracks);
                    combined.albums.extend(res.albums);
                    combined.artists.extend(res.artists);
                    combined.playlists.extend(res.playlists);
                }
                Err(err) => errors.push(err),
            }
        }
        (combined, errors)
    }

    /// Best-effort fan-out of playback events; failures are isolated and returned.
    pub async fn broadcast_playback_event(&self, event: PlaybackEvent) -> Vec<MusicProviderError> {
        let targets: Vec<String> = self
            .list()
            .into_iter()
            .filter(|h| {
                h.available && h.descriptor.enabled && h.descriptor.capabilities.playback_events
            })
            .map(|h| h.descriptor.id)
            .collect();
        let mut errors = Vec::new();
        for pid in targets {
            let ev = event.clone();
            if let Err(err) = self
                .call_isolated(&pid, move |p| p.on_playback_event(&ev))
                .await
            {
                errors.push(err);
            }
        }
        errors
    }
}
