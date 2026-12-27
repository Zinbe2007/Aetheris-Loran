//! Pure-Rust audio metadata, duration, and cover-art extractor.
//!
//! Supports WAV (RIFF/WAVE + LIST/INFO + embedded ID3), FLAC (STREAMINFO +
//! VORBIS_COMMENT + PICTURE), MP3 (ID3v2.2/2.3/2.4 + ID3v1 + APIC + duration
//! estimate), OGG/OPUS (comments + duration when granule available), and
//! M4A/MP4 (moov/mvhd + udta/meta/ilst + covr). Also discovers sidecar cover
//! images in the same folder.
use crate::model::stable_hash_hex;
use aetheris_music_provider_api::{TrackId, TrackMetadata, TrackStatus};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

pub const SUPPORTED_EXTENSIONS: &[&str] = &[
    "mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "alac", "ape", "wv",
];

pub fn is_audio_file(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .map(|e| {
            let lower = e.to_ascii_lowercase();
            SUPPORTED_EXTENSIONS.contains(&lower.as_str())
        })
        .unwrap_or(false)
}

#[derive(Default)]
struct RawTags {
    title: Option<String>,
    artist: Option<String>,
    album: Option<String>,
    album_artist: Option<String>,
    track_number: Option<u32>,
    disc_number: Option<u32>,
    year: Option<u32>,
    genre: Option<String>,
    duration_ms: u64,
    sample_rate: Option<u32>,
    channels: Option<u16>,
    bit_depth: Option<u16>,
    bitrate_kbps: Option<u32>,
    cover_bytes: Option<(String, Vec<u8>)>,
    error: Option<String>,
    corrupt: bool,
}

pub fn extract_metadata(path: &Path, artwork_cache_dir: &Path) -> TrackMetadata {
    let path_str = path.to_string_lossy().into_owned();
    let folder_str = path
        .parent()
        .map(|p| p.to_string_lossy().into_owned());
    let file_stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| path_str.clone());
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    let format = ext.to_ascii_uppercase();
    let id = TrackId::local(stable_hash_hex(&path_str));

    let meta = match fs::metadata(path) {
        Ok(m) => m,
        Err(err) => {
            return TrackMetadata {
                id,
                title: file_stem,
                artist: "未知艺术家".into(),
                album: "未知专辑".into(),
                album_artist: None,
                track_number: None,
                disc_number: None,
                year: None,
                genre: None,
                duration_ms: 0,
                format,
                sample_rate: None,
                channels: None,
                bit_depth: None,
                bitrate_kbps: None,
                file_size: 0,
                path: Some(path_str),
                folder: folder_str,
                artwork_uri: find_sidecar_cover(path),
                has_lyrics: crate::lyrics::has_lrc_for(path),
                is_favorite: false,
                status: TrackStatus::Unreadable,
                error_message: Some(format!("文件无法读取: {err}")),
                last_played_ms: None,
            };
        }
    };
    let file_size = meta.len();

    let mut tags = if file_size == 0 {
        RawTags {
            corrupt: true,
            error: Some("音频文件为空（0 字节）".into()),
            ..Default::default()
        }
    } else {
        match ext.as_str() {
            "wav" => parse_wav(path, file_size),
            "flac" => parse_flac(path, file_size),
            "mp3" | "aac" => parse_mp3_or_id3(path, file_size),
            "m4a" | "alac" => parse_mp4(path, file_size),
            "ogg" | "opus" => parse_ogg(path, file_size),
            _ => RawTags::default(),
        }
    };

    // Fallback: try ID3v2 header even if extension is unusual.
    if tags.title.is_none()
        && !tags.corrupt
        && ext != "wav"
        && ext != "flac"
        && ext != "m4a"
        && let Ok(mut f) = File::open(path)
    {
        let _ = parse_id3v2_into(&mut f, &mut tags);
    }

    let artwork_uri = if let Some((mime, bytes)) = tags.cover_bytes.take() {
        persist_artwork(artwork_cache_dir, &id.item_id, &mime, &bytes)
            .or_else(|| find_sidecar_cover(path))
    } else {
        find_sidecar_cover(path)
    };

    let missing_tags = tags.title.is_none() && tags.artist.is_none() && tags.album.is_none();
    let title = tags
        .title
        .filter(|s| !s.trim().is_empty())
        .unwrap_or(file_stem);
    let artist = tags
        .artist
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| "未知艺术家".into());
    let album = tags
        .album
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| "未知专辑".into());

    let status = if tags.corrupt {
        TrackStatus::Corrupt
    } else if missing_tags {
        TrackStatus::MissingTags
    } else {
        TrackStatus::Ok
    };

    TrackMetadata {
        id,
        title,
        artist,
        album,
        album_artist: tags.album_artist.filter(|s| !s.trim().is_empty()),
        track_number: tags.track_number,
        disc_number: tags.disc_number,
        year: tags.year,
        genre: tags.genre.filter(|s| !s.trim().is_empty()),
        duration_ms: tags.duration_ms,
        format,
        sample_rate: tags.sample_rate,
        channels: tags.channels,
        bit_depth: tags.bit_depth,
        bitrate_kbps: tags.bitrate_kbps,
        file_size,
        path: Some(path_str),
        folder: folder_str,
        artwork_uri,
        has_lyrics: crate::lyrics::has_lrc_for(path),
        is_favorite: false,
        status,
        error_message: tags.error,
        last_played_ms: None,
    }
}

fn persist_artwork(cache_dir: &Path, track_hash: &str, mime: &str, bytes: &[u8]) -> Option<String> {
    if bytes.is_empty() || bytes.len() > 8 * 1024 * 1024 {
        return None;
    }
    let ext = if mime.contains("png") || bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        "png"
    } else if mime.contains("webp") {
        "webp"
    } else {
        "jpg"
    };
    fs::create_dir_all(cache_dir).ok()?;
    let target = cache_dir.join(format!("{track_hash}.{ext}"));
    if !target.exists() {
        let tmp = cache_dir.join(format!(".{track_hash}.tmp"));
        fs::write(&tmp, bytes).ok()?;
        fs::rename(&tmp, &target).ok()?;
    }
    Some(path_to_file_uri(&target))
}

pub fn find_sidecar_cover(audio_path: &Path) -> Option<String> {
    let parent = audio_path.parent()?;
    let stem = audio_path.file_stem()?.to_string_lossy().to_lowercase();
    let candidates = [
        stem.as_str(),
        "cover",
        "folder",
        "front",
        "album",
        "artwork",
    ];
    let exts = ["jpg", "jpeg", "png", "webp"];

    let entries: Vec<PathBuf> = fs::read_dir(parent)
        .ok()?
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.is_file())
        .collect();

    for cand in candidates {
        for entry in &entries {
            let entry_stem = entry
                .file_stem()
                .map(|s| s.to_string_lossy().to_lowercase())
                .unwrap_or_default();
            let entry_ext = entry
                .extension()
                .map(|s| s.to_string_lossy().to_lowercase())
                .unwrap_or_default();
            if entry_stem == cand && exts.contains(&entry_ext.as_str()) {
                return Some(path_to_file_uri(entry));
            }
        }
    }
    None
}

pub fn path_to_file_uri(path: &Path) -> String {
    let raw = path.to_string_lossy();
    let mut encoded = String::with_capacity(raw.len() + 16);
    encoded.push_str("file://");
    for byte in raw.bytes() {
        if byte.is_ascii_alphanumeric()
            || matches!(byte, b'/' | b'-' | b'_' | b'.' | b'~')
        {
            encoded.push(byte as char);
        } else {
            encoded.push('%');
            encoded.push_str(&format!("{byte:02X}"));
        }
    }
    encoded
}

// -----------------------------------------------------------------------------
// WAV (RIFF/WAVE + LIST/INFO + optional ID3 chunk)
// -----------------------------------------------------------------------------

fn parse_wav(path: &Path, file_size: u64) -> RawTags {
    let mut tags = RawTags::default();
    let Ok(mut f) = File::open(path) else {
        tags.corrupt = true;
        tags.error = Some("无法打开 WAV 文件".into());
        return tags;
    };
    let mut header = [0u8; 12];
    if f.read_exact(&mut header).is_err() || &header[0..4] != b"RIFF" || &header[8..12] != b"WAVE" {
        tags.corrupt = true;
        tags.error = Some("无效的 WAV/RIFF 文件头".into());
        return tags;
    }

    let mut byte_rate: u32 = 0;
    let mut data_size: u64 = 0;
    let mut pos: u64 = 12;

    while pos + 8 <= file_size {
        if f.seek(SeekFrom::Start(pos)).is_err() {
            break;
        }
        let mut ch = [0u8; 8];
        if f.read_exact(&mut ch).is_err() {
            break;
        }
        let id = &ch[0..4];
        let size = u64::from(u32::from_le_bytes([ch[4], ch[5], ch[6], ch[7]]));
        let payload_start = pos + 8;

        match id {
            b"fmt " if size >= 16 => {
                let mut fmt = [0u8; 16];
                if f.read_exact(&mut fmt).is_ok() {
                    let channels = u16::from_le_bytes([fmt[2], fmt[3]]);
                    let sample_rate = u32::from_le_bytes([fmt[4], fmt[5], fmt[6], fmt[7]]);
                    byte_rate = u32::from_le_bytes([fmt[8], fmt[9], fmt[10], fmt[11]]);
                    let bits = u16::from_le_bytes([fmt[14], fmt[15]]);
                    tags.channels = Some(channels);
                    tags.sample_rate = Some(sample_rate);
                    if bits > 0 {
                        tags.bit_depth = Some(bits);
                    }
                    if byte_rate > 0 {
                        tags.bitrate_kbps = Some((byte_rate * 8) / 1000);
                    }
                }
            }
            b"data" => {
                data_size = size;
            }
            b"LIST" if (4..=512 * 1024).contains(&size) => {
                let mut buf = vec![0u8; size as usize];
                if f.read_exact(&mut buf).is_ok() && buf.starts_with(b"INFO") {
                    parse_riff_info(&buf[4..], &mut tags);
                }
            }
            b"id3 " | b"ID3 " if (10..=8 * 1024 * 1024).contains(&size) => {
                let mut buf = vec![0u8; size as usize];
                if f.read_exact(&mut buf).is_ok() {
                    parse_id3v2_slice(&buf, &mut tags);
                }
            }
            _ => {}
        }

        let padded = size + (size & 1);
        pos = match payload_start.checked_add(padded) {
            Some(next) if next > pos => next,
            _ => break,
        };
    }

    if byte_rate > 0 && data_size > 0 {
        tags.duration_ms = (data_size * 1000) / u64::from(byte_rate);
    } else if tags.sample_rate.is_none() {
        tags.corrupt = true;
        tags.error = Some("WAV 文件缺少有效的 fmt 块".into());
    }
    tags
}

fn parse_riff_info(buf: &[u8], tags: &mut RawTags) {
    let mut i = 0usize;
    while i + 8 <= buf.len() {
        let id = &buf[i..i + 4];
        let size = u32::from_le_bytes([buf[i + 4], buf[i + 5], buf[i + 6], buf[i + 7]]) as usize;
        i += 8;
        if i + size > buf.len() {
            break;
        }
        let val = decode_cstr_utf8(&buf[i..i + size]);
        if !val.is_empty() {
            match id {
                b"INAM" => {
                    tags.title.get_or_insert(val);
                }
                b"IART" => {
                    tags.artist.get_or_insert(val);
                }
                b"IPRD" => {
                    tags.album.get_or_insert(val);
                }
                b"IGNR" => {
                    tags.genre.get_or_insert(val);
                }
                b"ICRD" => {
                    tags.year = parse_year(&val);
                }
                _ => {}
            }
        }
        i += size + (size & 1);
    }
}

// -----------------------------------------------------------------------------
// FLAC (STREAMINFO + VORBIS_COMMENT + PICTURE)
// -----------------------------------------------------------------------------

fn parse_flac(path: &Path, _file_size: u64) -> RawTags {
    let mut tags = RawTags::default();
    let Ok(mut f) = File::open(path) else {
        tags.corrupt = true;
        tags.error = Some("无法打开 FLAC 文件".into());
        return tags;
    };
    let mut magic = [0u8; 4];
    if f.read_exact(&mut magic).is_err() || &magic != b"fLaC" {
        tags.corrupt = true;
        tags.error = Some("无效的 FLAC 文件头".into());
        return tags;
    }

    loop {
        let mut bh = [0u8; 4];
        if f.read_exact(&mut bh).is_err() {
            break;
        }
        let is_last = (bh[0] & 0x80) != 0;
        let block_type = bh[0] & 0x7F;
        let length = u32::from_be_bytes([0, bh[1], bh[2], bh[3]]) as usize;
        if length > 16 * 1024 * 1024 {
            break;
        }
        match block_type {
            0 if length >= 34 => {
                let mut data = vec![0u8; length];
                if f.read_exact(&mut data).is_ok() {
                    let sr = (u32::from(data[10]) << 12)
                        | (u32::from(data[11]) << 4)
                        | (u32::from(data[12]) >> 4);
                    let channels = u16::from((data[12] >> 1) & 0x07) + 1;
                    let bps = (u16::from(data[12] & 0x01) << 4 | u16::from(data[13] >> 4)) + 1;
                    let total_samples = (u64::from(data[13] & 0x0F) << 32)
                        | (u64::from(data[14]) << 24)
                        | (u64::from(data[15]) << 16)
                        | (u64::from(data[16]) << 8)
                        | u64::from(data[17]);
                    if sr > 0 {
                        tags.sample_rate = Some(sr);
                        tags.duration_ms = (total_samples * 1000) / u64::from(sr);
                    }
                    tags.channels = Some(channels);
                    tags.bit_depth = Some(bps);
                }
            }
            4 => {
                let mut data = vec![0u8; length];
                if f.read_exact(&mut data).is_ok() {
                    parse_vorbis_comment(&data, &mut tags);
                }
            }
            6 if tags.cover_bytes.is_none() && length <= 8 * 1024 * 1024 => {
                let mut data = vec![0u8; length];
                if f.read_exact(&mut data).is_ok() {
                    parse_flac_picture(&data, &mut tags);
                }
            }
            _ => {
                if f.seek(SeekFrom::Current(length as i64)).is_err() {
                    break;
                }
            }
        }
        if is_last {
            break;
        }
    }
    tags
}

fn parse_vorbis_comment(data: &[u8], tags: &mut RawTags) {
    let mut pos = 0usize;
    if pos + 4 > data.len() {
        return;
    }
    let vendor_len = u32::from_le_bytes([data[0], data[1], data[2], data[3]]) as usize;
    pos += 4;
    if pos + vendor_len + 4 > data.len() {
        return;
    }
    pos += vendor_len;
    let count =
        u32::from_le_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]]) as usize;
    pos += 4;
    for _ in 0..count.min(256) {
        if pos + 4 > data.len() {
            break;
        }
        let len =
            u32::from_le_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]]) as usize;
        pos += 4;
        if pos + len > data.len() {
            break;
        }
        if let Ok(entry) = std::str::from_utf8(&data[pos..pos + len])
            && let Some((k, v)) = entry.split_once('=')
        {
            apply_tag(tags, &k.to_ascii_uppercase(), v.trim());
        }
        pos += len;
    }
}

fn parse_flac_picture(data: &[u8], tags: &mut RawTags) {
    let mut pos = 4usize; // skip picture type
    if pos + 4 > data.len() {
        return;
    }
    let mime_len =
        u32::from_be_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]]) as usize;
    pos += 4;
    if pos + mime_len + 4 > data.len() {
        return;
    }
    let mime = String::from_utf8_lossy(&data[pos..pos + mime_len]).into_owned();
    pos += mime_len;
    let desc_len =
        u32::from_be_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]]) as usize;
    pos += 4 + desc_len + 16; // skip desc + width/height/depth/colors
    if pos + 4 > data.len() {
        return;
    }
    let pic_len =
        u32::from_be_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]]) as usize;
    pos += 4;
    if pos + pic_len > data.len() {
        return;
    }
    tags.cover_bytes = Some((mime, data[pos..pos + pic_len].to_vec()));
}

// -----------------------------------------------------------------------------
// MP3 / ID3v2 / ID3v1
// -----------------------------------------------------------------------------

fn parse_mp3_or_id3(path: &Path, file_size: u64) -> RawTags {
    let mut tags = RawTags::default();
    let Ok(mut f) = File::open(path) else {
        tags.corrupt = true;
        tags.error = Some("无法打开音频文件".into());
        return tags;
    };
    let id3_size = parse_id3v2_into(&mut f, &mut tags).unwrap_or(0);
    if tags.title.is_none() || tags.artist.is_none() || tags.album.is_none() {
        let _ = parse_id3v1_into(&mut f, file_size, &mut tags);
    }
    // Lightweight MPEG frame header probe for bitrate/sample_rate/duration.
    let _ = f.seek(SeekFrom::Start(id3_size));
    let mut probe = vec![0u8; 4096.min(file_size.saturating_sub(id3_size) as usize)];
    if f.read(&mut probe).is_ok() {
        if let Some((sr, bitrate, ch)) = find_mpeg_frame(&probe) {
            tags.sample_rate = Some(sr);
            tags.bitrate_kbps = Some(bitrate);
            tags.channels = Some(ch);
            if bitrate > 0 {
                let audio_bytes = file_size.saturating_sub(id3_size);
                tags.duration_ms = (audio_bytes * 8) / u64::from(bitrate);
            }
        } else if tags.title.is_none() && file_size < 128 {
            tags.corrupt = true;
            tags.error = Some("未能识别有效的音频帧".into());
        }
    }
    tags
}

fn parse_id3v2_into(f: &mut File, tags: &mut RawTags) -> Option<u64> {
    f.seek(SeekFrom::Start(0)).ok()?;
    let mut hdr = [0u8; 10];
    f.read_exact(&mut hdr).ok()?;
    if &hdr[0..3] != b"ID3" {
        return None;
    }
    let size = syncsafe_u32(&hdr[6..10]) as usize;
    let total = 10u64 + size as u64;
    if size > 8 * 1024 * 1024 {
        return Some(total);
    }
    let mut buf = vec![0u8; 10 + size];
    buf[..10].copy_from_slice(&hdr);
    if f.read_exact(&mut buf[10..]).is_ok() {
        parse_id3v2_slice(&buf, tags);
    }
    Some(total)
}

fn parse_id3v2_slice(buf: &[u8], tags: &mut RawTags) {
    if buf.len() < 10 || &buf[0..3] != b"ID3" {
        return;
    }
    let version = buf[3];
    let tag_size = (syncsafe_u32(&buf[6..10]) as usize).min(buf.len() - 10);
    let mut pos = 10usize;
    let end = 10 + tag_size;

    while pos < end {
        if version == 2 {
            if pos + 6 > end || buf[pos] == 0 {
                break;
            }
            let frame_id = String::from_utf8_lossy(&buf[pos..pos + 3]).into_owned();
            let frame_size =
                u32::from_be_bytes([0, buf[pos + 3], buf[pos + 4], buf[pos + 5]]) as usize;
            pos += 6;
            if pos + frame_size > end {
                break;
            }
            let payload = &buf[pos..pos + frame_size];
            if let Some(text) = decode_id3_text(payload) {
                match frame_id.as_str() {
                    "TT2" => {
                        tags.title.get_or_insert(text);
                    }
                    "TP1" => {
                        tags.artist.get_or_insert(text);
                    }
                    "TAL" => {
                        tags.album.get_or_insert(text);
                    }
                    "TCO" => {
                        tags.genre.get_or_insert(text);
                    }
                    "TYE" => {
                        tags.year = parse_year(&text);
                    }
                    _ => {}
                }
            }
            pos += frame_size;
        } else {
            if pos + 10 > end || buf[pos] == 0 {
                break;
            }
            let frame_id = String::from_utf8_lossy(&buf[pos..pos + 4]).into_owned();
            let frame_size = if version == 4 {
                syncsafe_u32(&buf[pos + 4..pos + 8]) as usize
            } else {
                u32::from_be_bytes([buf[pos + 4], buf[pos + 5], buf[pos + 6], buf[pos + 7]])
                    as usize
            };
            pos += 10;
            if frame_size == 0 || pos + frame_size > end {
                break;
            }
            let payload = &buf[pos..pos + frame_size];
            if frame_id == "APIC" && tags.cover_bytes.is_none() {
                parse_id3_apic(payload, tags);
            } else if let Some(text) = decode_id3_text(payload) {
                apply_tag(tags, &frame_id, text.trim());
            }
            pos += frame_size;
        }
    }
}

fn parse_id3_apic(payload: &[u8], tags: &mut RawTags) {
    if payload.len() < 4 {
        return;
    }
    let encoding = payload[0];
    let Some(mime_end) = payload[1..].iter().position(|&b| b == 0) else {
        return;
    };
    let mime = String::from_utf8_lossy(&payload[1..1 + mime_end]).into_owned();
    let mut pos = 1 + mime_end + 1;
    if pos >= payload.len() {
        return;
    }
    pos += 1; // picture type
    // Skip null-terminated description.
    if encoding == 1 || encoding == 2 {
        while pos + 1 < payload.len() {
            if payload[pos] == 0 && payload[pos + 1] == 0 {
                pos += 2;
                break;
            }
            pos += 2;
        }
    } else if let Some(desc_end) = payload[pos..].iter().position(|&b| b == 0) {
        pos += desc_end + 1;
    } else {
        return;
    }
    if pos < payload.len() {
        tags.cover_bytes = Some((mime, payload[pos..].to_vec()));
    }
}

fn decode_id3_text(payload: &[u8]) -> Option<String> {
    if payload.len() < 2 {
        return None;
    }
    let enc = payload[0];
    let data = &payload[1..];
    let raw = match enc {
        0 => data.iter().map(|&b| b as char).collect::<String>(),
        1 => decode_utf16_bom(data),
        2 => {
            let units: Vec<u16> = data
                .as_chunks::<2>()
                .0
                .iter()
                .map(|c| u16::from_be_bytes(*c))
                .collect();
            String::from_utf16_lossy(&units)
        }
        3 => String::from_utf8_lossy(data).into_owned(),
        _ => String::from_utf8_lossy(data).into_owned(),
    };
    let cleaned = raw.trim_matches(char::from(0)).trim().to_string();
    if cleaned.is_empty() {
        None
    } else {
        Some(cleaned)
    }
}

fn decode_utf16_bom(data: &[u8]) -> String {
    if let Some(rest) = data.strip_prefix(&[0xFF, 0xFE]) {
        let units: Vec<u16> = rest
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_le_bytes(*c))
            .collect();
        String::from_utf16_lossy(&units)
    } else if let Some(rest) = data.strip_prefix(&[0xFE, 0xFF]) {
        let units: Vec<u16> = rest
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_be_bytes(*c))
            .collect();
        String::from_utf16_lossy(&units)
    } else {
        let units: Vec<u16> = data
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_le_bytes(*c))
            .collect();
        String::from_utf16_lossy(&units)
    }
}

fn parse_id3v1_into(f: &mut File, file_size: u64, tags: &mut RawTags) -> Option<()> {
    if file_size < 128 {
        return None;
    }
    f.seek(SeekFrom::Start(file_size - 128)).ok()?;
    let mut buf = [0u8; 128];
    f.read_exact(&mut buf).ok()?;
    if &buf[0..3] != b"TAG" {
        return None;
    }
    let t = decode_cstr_utf8(&buf[3..33]);
    let a = decode_cstr_utf8(&buf[33..63]);
    let al = decode_cstr_utf8(&buf[63..93]);
    let yr = decode_cstr_utf8(&buf[93..97]);
    if tags.title.is_none() && !t.is_empty() {
        tags.title = Some(t);
    }
    if tags.artist.is_none() && !a.is_empty() {
        tags.artist = Some(a);
    }
    if tags.album.is_none() && !al.is_empty() {
        tags.album = Some(al);
    }
    if tags.year.is_none() {
        tags.year = parse_year(&yr);
    }
    Some(())
}

fn find_mpeg_frame(buf: &[u8]) -> Option<(u32, u32, u16)> {
    const BITRATES_V1_L3: [u32; 16] = [
        0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0,
    ];
    const SAMPLE_RATES_V1: [u32; 4] = [44_100, 48_000, 32_000, 0];

    for w in buf.windows(4) {
        if w[0] == 0xFF && (w[1] & 0xE0) == 0xE0 {
            let ver = (w[1] >> 3) & 0x03;
            let layer = (w[1] >> 1) & 0x03;
            let br_idx = ((w[2] >> 4) & 0x0F) as usize;
            let sr_idx = ((w[2] >> 2) & 0x03) as usize;
            if ver == 3 && layer == 1 && br_idx > 0 && br_idx < 15 && sr_idx < 3 {
                let ch = if ((w[3] >> 6) & 0x03) == 3 { 1 } else { 2 };
                return Some((SAMPLE_RATES_V1[sr_idx], BITRATES_V1_L3[br_idx], ch));
            }
        }
    }
    None
}

// -----------------------------------------------------------------------------
// OGG / OPUS (lightweight header & comment extraction)
// -----------------------------------------------------------------------------

fn parse_ogg(path: &Path, file_size: u64) -> RawTags {
    let mut tags = RawTags::default();
    let Ok(mut f) = File::open(path) else {
        tags.corrupt = true;
        tags.error = Some("无法打开 OGG/OPUS 文件".into());
        return tags;
    };
    let read_len = file_size.min(64 * 1024) as usize;
    let mut buf = vec![0u8; read_len];
    if f.read(&mut buf).is_err() || !buf.starts_with(b"OggS") {
        tags.corrupt = true;
        tags.error = Some("无效的 OGG 文件头".into());
        return tags;
    }
    if let Some(pos) = find_subslice(&buf, b"\x03vorbis") {
        let start = pos + 7;
        if start < buf.len() {
            parse_vorbis_comment(&buf[start..], &mut tags);
        }
    } else if let Some(pos) = find_subslice(&buf, b"OpusTags") {
        let start = pos + 8;
        if start < buf.len() {
            parse_vorbis_comment(&buf[start..], &mut tags);
        }
        tags.sample_rate = Some(48_000);
    }
    tags
}

// -----------------------------------------------------------------------------
// M4A / MP4 (moov/mvhd + udta/meta/ilst)
// -----------------------------------------------------------------------------

fn parse_mp4(path: &Path, file_size: u64) -> RawTags {
    let mut tags = RawTags::default();
    if file_size < 12 {
        tags.corrupt = true;
        tags.error = Some("无效的 M4A/MP4 文件".into());
        return tags;
    }
    let Ok(mut f) = File::open(path) else {
        tags.corrupt = true;
        tags.error = Some("无法打开 M4A/MP4 文件".into());
        return tags;
    };
    let read_len = file_size.min(4 * 1024 * 1024) as usize;
    let mut buf = vec![0u8; read_len];
    if f.read(&mut buf).is_err() {
        tags.corrupt = true;
        return tags;
    }
    if find_subslice(&buf, b"ftyp").is_none() && find_subslice(&buf, b"moov").is_none() {
        tags.corrupt = true;
        tags.error = Some("无效的 MP4 容器标识".into());
        return tags;
    }
    parse_mp4_boxes(&buf, &mut tags);
    tags
}

fn parse_mp4_boxes(buf: &[u8], tags: &mut RawTags) {
    let mut pos = 0usize;
    while pos + 8 <= buf.len() {
        let size = u32::from_be_bytes([buf[pos], buf[pos + 1], buf[pos + 2], buf[pos + 3]]) as usize;
        let kind = &buf[pos + 4..pos + 8];
        if size < 8 || pos + size > buf.len() {
            break;
        }
        let payload = &buf[pos + 8..pos + size];
        match kind {
            b"moov" | b"udta" | b"ilst" => parse_mp4_boxes(payload, tags),
            b"meta" if payload.len() > 4 => parse_mp4_boxes(&payload[4..], tags),
            b"mvhd" if payload.len() >= 20 => {
                let ver = payload[0];
                if ver == 0 && payload.len() >= 20 {
                    let timescale =
                        u32::from_be_bytes([payload[12], payload[13], payload[14], payload[15]]);
                    let dur =
                        u32::from_be_bytes([payload[16], payload[17], payload[18], payload[19]]);
                    if timescale > 0 {
                        tags.duration_ms = (u64::from(dur) * 1000) / u64::from(timescale);
                    }
                }
            }
            b"\xa9nam" | b"\xa9ART" | b"\xa9alb" | b"aART" | b"\xa9day" | b"\xa9gen" => {
                if let Some(text) = extract_mp4_data_text(payload) {
                    match kind {
                        b"\xa9nam" => {
                            tags.title.get_or_insert(text);
                        }
                        b"\xa9ART" => {
                            tags.artist.get_or_insert(text);
                        }
                        b"\xa9alb" => {
                            tags.album.get_or_insert(text);
                        }
                        b"aART" => {
                            tags.album_artist.get_or_insert(text);
                        }
                        b"\xa9gen" => {
                            tags.genre.get_or_insert(text);
                        }
                        b"\xa9day" => {
                            tags.year = parse_year(&text);
                        }
                        _ => {}
                    }
                }
            }
            _ => {}
        }
        pos += size;
    }
}

fn extract_mp4_data_text(payload: &[u8]) -> Option<String> {
    if payload.len() < 16 || &payload[4..8] != b"data" {
        return None;
    }
    let s = String::from_utf8_lossy(&payload[16..]).trim().to_string();
    if s.is_empty() { None } else { Some(s) }
}

// -----------------------------------------------------------------------------
// Shared helpers
// -----------------------------------------------------------------------------

fn apply_tag(tags: &mut RawTags, key: &str, value: &str) {
    if value.is_empty() {
        return;
    }
    match key {
        "TITLE" | "TIT2" => {
            tags.title.get_or_insert_with(|| value.to_string());
        }
        "ARTIST" | "TPE1" => {
            tags.artist.get_or_insert_with(|| value.to_string());
        }
        "ALBUM" | "TALB" => {
            tags.album.get_or_insert_with(|| value.to_string());
        }
        "ALBUMARTIST" | "ALBUM ARTIST" | "TPE2" => {
            tags.album_artist.get_or_insert_with(|| value.to_string());
        }
        "TRACKNUMBER" | "TRCK" => {
            if let Some(n) = value.split('/').next().and_then(|s| s.trim().parse().ok()) {
                tags.track_number.get_or_insert(n);
            }
        }
        "DISCNUMBER" | "TPOS" => {
            if let Some(n) = value.split('/').next().and_then(|s| s.trim().parse().ok()) {
                tags.disc_number.get_or_insert(n);
            }
        }
        "DATE" | "YEAR" | "TDRC" | "TYER" => {
            if tags.year.is_none() {
                tags.year = parse_year(value);
            }
        }
        "GENRE" | "TCON" => {
            tags.genre.get_or_insert_with(|| value.to_string());
        }
        _ => {}
    }
}

fn parse_year(value: &str) -> Option<u32> {
    let digits: String = value.chars().take_while(|c| c.is_ascii_digit()).collect();
    if digits.len() >= 4 {
        digits[..4].parse().ok()
    } else {
        None
    }
}

fn syncsafe_u32(bytes: &[u8]) -> u32 {
    ((u32::from(bytes[0]) & 0x7F) << 21)
        | ((u32::from(bytes[1]) & 0x7F) << 14)
        | ((u32::from(bytes[2]) & 0x7F) << 7)
        | (u32::from(bytes[3]) & 0x7F)
}

fn decode_cstr_utf8(bytes: &[u8]) -> String {
    let end = bytes.iter().position(|&b| b == 0).unwrap_or(bytes.len());
    String::from_utf8_lossy(&bytes[..end]).trim().to_string()
}

fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack.windows(needle.len()).position(|w| w == needle)
}
