//! `MusicProvider` trait implementation backed by the local filesystem index.
use crate::lyrics::load_lyrics_for_track;
use crate::store::{LibraryStore, strip_provider_prefix};
use aetheris_music_provider_api::{
    ArtworkRequest, ArtworkResource, AuthState, BrowsePage, BrowseRequest, LyricsDocument,
    LyricsRequest, MUSIC_PROVIDER_API_VERSION, MusicProvider, MusicProviderError, PlaybackEvent,
    ProviderCapabilities, ProviderDescriptor, ProviderKind, ProviderResult, SearchRequest,
    SearchResult, StreamRequest, StreamResolution, StreamSource, TrackId, TrackMetadata,
};
use semver::Version;
use std::path::Path;
use std::sync::{Arc, RwLock};

pub struct LocalMusicProvider {
    store: Arc<RwLock<LibraryStore>>,
}

impl LocalMusicProvider {
    pub fn new(store: Arc<RwLock<LibraryStore>>) -> Self {
        Self { store }
    }
}

impl MusicProvider for LocalMusicProvider {
    fn descriptor(&self) -> ProviderDescriptor {
        ProviderDescriptor {
            id: "local".into(),
            name: "本地音乐库".into(),
            version: Version::parse(env!("CARGO_PKG_VERSION")).unwrap_or_else(|_| Version::new(0, 10, 0)),
            api_version: MUSIC_PROVIDER_API_VERSION,
            kind: ProviderKind::Local,
            description: "扫描本机目录，解析音频标签、封面与同名 .lrc 歌词".into(),
            capabilities: ProviderCapabilities {
                search: true,
                browse: true,
                stream: true,
                artwork: true,
                lyrics: true,
                auth: false,
                metadata_lookup: true,
                playback_events: true,
                local_proxy: false,
            },
            requires_network: false,
            enabled: true,
            builtin: true,
        }
    }

    fn search(&self, req: &SearchRequest) -> ProviderResult<SearchResult> {
        let store = self
            .store
            .read()
            .map_err(|_| MusicProviderError::unavailable("local library lock poisoned"))?;
        Ok(store.search(&req.query, req.limit))
    }

    fn browse(&self, req: &BrowseRequest) -> ProviderResult<BrowsePage> {
        let store = self
            .store
            .read()
            .map_err(|_| MusicProviderError::unavailable("local library lock poisoned"))?;
        Ok(store.browse(req))
    }

    fn get_track(&self, id: &TrackId) -> ProviderResult<TrackMetadata> {
        let store = self
            .store
            .read()
            .map_err(|_| MusicProviderError::unavailable("local library lock poisoned"))?;
        let key = strip_provider_prefix(&id.item_id);
        store
            .index
            .tracks
            .get(key)
            .cloned()
            .ok_or_else(|| MusicProviderError::not_found(format!("未找到本地曲目: {key}")))
    }

    fn resolve_stream(&self, req: &StreamRequest) -> ProviderResult<StreamResolution> {
        let track = self.get_track(&req.track_id)?;
        let path = track
            .path
            .clone()
            .ok_or_else(|| MusicProviderError::not_found("本地曲目缺少文件路径"))?;
        if !Path::new(&path).exists() {
            return Err(MusicProviderError::not_found(format!("音频文件不存在: {path}")));
        }
        let mime_type = match track.format.as_str() {
            "FLAC" => Some("audio/flac".into()),
            "WAV" => Some("audio/wav".into()),
            "MP3" => Some("audio/mpeg".into()),
            "OGG" => Some("audio/ogg".into()),
            "OPUS" => Some("audio/opus".into()),
            "M4A" | "ALAC" | "AAC" => Some("audio/mp4".into()),
            _ => None,
        };
        Ok(StreamResolution {
            track_id: track.id,
            source: StreamSource::LocalFile { path },
            mime_type,
            format: Some(track.format),
            duration_ms: Some(track.duration_ms),
        })
    }

    fn fetch_artwork(&self, req: &ArtworkRequest) -> ProviderResult<Option<ArtworkResource>> {
        let track = self.get_track(&req.track_id)?;
        let Some(uri) = track.artwork_uri else {
            return Ok(None);
        };
        let mime = if uri.ends_with(".png") {
            "image/png"
        } else if uri.ends_with(".webp") {
            "image/webp"
        } else {
            "image/jpeg"
        };
        Ok(Some(ArtworkResource::LocalFile {
            path: uri,
            mime_type: mime.into(),
        }))
    }

    fn fetch_lyrics(&self, req: &LyricsRequest) -> ProviderResult<Option<LyricsDocument>> {
        let track = self.get_track(&req.track_id)?;
        let Some(path) = track.path else {
            return Ok(None);
        };
        Ok(load_lyrics_for_track(Path::new(&path)))
    }

    fn auth_state(&self) -> ProviderResult<AuthState> {
        Ok(AuthState::NotRequired)
    }

    fn on_playback_event(&self, event: &PlaybackEvent) -> ProviderResult<()> {
        if let PlaybackEvent::Started { track_id, .. } = event
            && track_id.provider_id == "local"
            && let Ok(mut store) = self.store.write()
        {
            let _ = store.record_played(&track_id.item_id);
        }
        Ok(())
    }
}
