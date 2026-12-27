pub mod fs_browser;
pub mod lyrics;
pub mod metadata;
pub mod model;
pub mod provider;
pub mod scanner;
pub mod store;

pub use fs_browser::{DirEntryItem, DirListing, MountPoint, browse_directory, list_mount_points};

pub use lyrics::{find_lrc_path, load_lyrics_for_track, parse_lrc};
pub use metadata::{SUPPORTED_EXTENSIONS, extract_metadata, is_audio_file, path_to_file_uri};
pub use model::{DirectoryWarning, LibraryIndex, PlaylistRecord, QueueState, RecentEntry};
pub use provider::LocalMusicProvider;
pub use scanner::{ScanReport, scan_library};
pub use store::LibraryStore;

#[cfg(test)]
mod tests {
    use super::*;
    use aetheris_music_provider_api::{
        BrowseKind, BrowseRequest, LyricsRequest, MusicProvider, MusicProviderRegistry,
        PlaybackEvent, SearchRequest, StreamRequest, StreamSource, TrackStatus,
    };
    use std::sync::{Arc, RwLock};
    use std::time::Duration;

    fn make_wav_with_info(title: &str, artist: &str, album: &str, sample_rate: u32, seconds: u32) -> Vec<u8> {
        let channels: u16 = 1;
        let bits: u16 = 16;
        let byte_rate = sample_rate * u32::from(channels) * u32::from(bits / 8);
        let num_samples = sample_rate * seconds;
        let mut pcm = Vec::with_capacity((num_samples * 2) as usize);
        for i in 0..num_samples {
            let t = i as f32 / sample_rate as f32;
            let sample = (t * 440.0 * std::f32::consts::TAU).sin() * 4000.0;
            pcm.extend_from_slice(&(sample as i16).to_le_bytes());
        }

        let mut info = Vec::new();
        info.extend_from_slice(b"INFO");
        for (tag, val) in [(b"INAM", title), (b"IART", artist), (b"IPRD", album)] {
            if val.is_empty() {
                continue;
            }
            let mut bytes = val.as_bytes().to_vec();
            bytes.push(0);
            info.extend_from_slice(tag);
            info.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
            info.extend_from_slice(&bytes);
            if bytes.len() % 2 == 1 {
                info.push(0);
            }
        }

        let mut body = Vec::new();
        body.extend_from_slice(b"WAVE");
        // fmt chunk
        body.extend_from_slice(b"fmt ");
        body.extend_from_slice(&16u32.to_le_bytes());
        body.extend_from_slice(&1u16.to_le_bytes()); // PCM
        body.extend_from_slice(&channels.to_le_bytes());
        body.extend_from_slice(&sample_rate.to_le_bytes());
        body.extend_from_slice(&byte_rate.to_le_bytes());
        body.extend_from_slice(&(channels * (bits / 8)).to_le_bytes());
        body.extend_from_slice(&bits.to_le_bytes());
        // LIST INFO chunk
        body.extend_from_slice(b"LIST");
        body.extend_from_slice(&(info.len() as u32).to_le_bytes());
        body.extend_from_slice(&info);
        // data chunk
        body.extend_from_slice(b"data");
        body.extend_from_slice(&(pcm.len() as u32).to_le_bytes());
        body.extend_from_slice(&pcm);

        let mut wav = Vec::with_capacity(body.len() + 8);
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(body.len() as u32).to_le_bytes());
        wav.extend_from_slice(&body);
        wav
    }

    #[tokio::test]
    async fn full_local_library_workflow_with_chinese_lyrics_and_corrupt_file() {
        let tmp = tempfile::tempdir().unwrap();
        let music_dir = tmp.path().join("音乐库 [测试]");
        std::fs::create_dir_all(&music_dir).unwrap();

        let track1 = music_dir.join("01-晴夜微风 (特别版).wav");
        std::fs::write(
            &track1,
            make_wav_with_info("晴夜微风", "观澜测试", "晚风专辑", 22050, 2),
        )
        .unwrap();
        std::fs::write(
            music_dir.join("01-晴夜微风 (特别版).lrc"),
            "[00:00.00]晚风轻轻吹过\n[00:01.00]星光照亮海面\n",
        )
        .unwrap();

        let track2 = music_dir.join("无标签曲目.wav");
        std::fs::write(&track2, make_wav_with_info("", "", "", 22050, 1)).unwrap();

        let corrupt = music_dir.join("损坏文件.wav");
        std::fs::write(&corrupt, b"NOT_A_REAL_WAV").unwrap();

        let data_dir = tmp.path().join("data");
        let mut store = LibraryStore::open(&data_dir);
        store.add_directory(&music_dir.to_string_lossy()).unwrap();
        let report = store.scan().unwrap();
        assert_eq!(report.total_tracks, 3);
        assert_eq!(report.corrupt_count, 1);

        let tracks = store.sorted_tracks();
        let t1 = tracks.iter().find(|t| t.title == "晴夜微风").unwrap().clone();
        assert_eq!(t1.artist, "观澜测试");
        assert_eq!(t1.album, "晚风专辑");
        assert_eq!(t1.duration_ms, 2000);
        assert!(t1.has_lyrics);
        assert_eq!(t1.status, TrackStatus::Ok);

        let t_missing = tracks.iter().find(|t| t.title == "无标签曲目").unwrap();
        assert_eq!(t_missing.status, TrackStatus::MissingTags);
        assert_eq!(t_missing.artist, "未知艺术家");

        let t_bad = tracks.iter().find(|t| t.title == "损坏文件").unwrap();
        assert_eq!(t_bad.status, TrackStatus::Corrupt);

        // Favorites & playlist
        assert!(store.toggle_favorite(&t1.id.item_id).unwrap());
        let pl = store.create_playlist("夜间歌单").unwrap();
        store.add_track_to_playlist(&pl.id, &t1.id.item_id).unwrap();
        let favs = store.browse(&BrowseRequest {
            kind: BrowseKind::Favorites,
            parent_id: None,
            offset: 0,
            limit: 20,
        });
        assert_eq!(favs.total, 1);

        // Provider trait + registry integration
        let shared = Arc::new(RwLock::new(store));
        let provider = Arc::new(LocalMusicProvider::new(Arc::clone(&shared)));
        let registry = MusicProviderRegistry::default();
        registry
            .register(provider.clone(), Duration::from_secs(2))
            .unwrap();

        let (found, errs) = registry
            .search_all(SearchRequest {
                query: "晴夜".into(),
                limit: 10,
            })
            .await;
        assert!(errs.is_empty());
        assert_eq!(found.tracks.len(), 1);

        let stream = registry
            .resolve_stream(StreamRequest {
                track_id: t1.id.clone(),
                preferred_quality: None,
            })
            .await
            .unwrap();
        assert!(matches!(stream.source, StreamSource::LocalFile { .. }));

        let lyrics = provider
            .fetch_lyrics(&LyricsRequest {
                track_id: t1.id.clone(),
                title: Some(t1.title.clone()),
                artist: Some(t1.artist.clone()),
                duration_ms: Some(t1.duration_ms),
            })
            .unwrap()
            .unwrap();
        assert_eq!(lyrics.lines.len(), 2);
        assert_eq!(lyrics.lines[0].text, "晚风轻轻吹过");

        // Playback event updates recent history.
        registry
            .broadcast_playback_event(PlaybackEvent::Started {
                track_id: t1.id,
                position_ms: 0,
            })
            .await;
        let recent = shared.read().unwrap().browse(&BrowseRequest {
            kind: BrowseKind::Recent,
            parent_id: None,
            offset: 0,
            limit: 10,
        });
        assert_eq!(recent.total, 1);
    }
}
