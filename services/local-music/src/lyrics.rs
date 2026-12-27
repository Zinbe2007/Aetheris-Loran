//! Local `.lrc` lyrics discovery and parser with clean fallback handling.
use aetheris_music_provider_api::{LyricLine, LyricsDocument};
use std::path::{Path, PathBuf};

/// Locate a sidecar `.lrc` file beside the audio file or inside a `lyrics/` subdirectory.
pub fn find_lrc_path(audio_path: &Path) -> Option<PathBuf> {
    let parent = audio_path.parent()?;
    let stem = audio_path.file_stem()?.to_string_lossy();

    // Exact match first (fast path on case-sensitive filesystems).
    let direct = parent.join(format!("{stem}.lrc"));
    if direct.is_file() {
        return Some(direct);
    }
    let sub = parent.join("lyrics").join(format!("{stem}.lrc"));
    if sub.is_file() {
        return Some(sub);
    }

    // Case-insensitive search in the track's directory.
    let target_lower = format!("{stem}.lrc").to_lowercase();
    for dir in [parent.to_path_buf(), parent.join("lyrics")] {
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().to_lowercase();
            if name == target_lower && entry.path().is_file() {
                return Some(entry.path());
            }
        }
    }
    None
}

pub fn has_lrc_for(audio_path: &Path) -> bool {
    find_lrc_path(audio_path).is_some()
}

pub fn load_lyrics_for_track(audio_path: &Path) -> Option<LyricsDocument> {
    let lrc_path = find_lrc_path(audio_path)?;
    let raw = std::fs::read(&lrc_path).ok()?;
    if raw.len() > 2 * 1024 * 1024 {
        return Some(LyricsDocument {
            source: lrc_path.to_string_lossy().into_owned(),
            warning: Some("歌词文件过大，已跳过解析".into()),
            ..Default::default()
        });
    }
    let (content, encoding_warning) = decode_text_with_warning(&raw);
    let mut doc = parse_lrc(&content, &lrc_path.to_string_lossy());
    if encoding_warning.is_some() {
        doc.warning = encoding_warning;
    }
    Some(doc)
}

fn decode_text_with_warning(bytes: &[u8]) -> (String, Option<String>) {
    if let Some(stripped) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        return match std::str::from_utf8(stripped) {
            Ok(s) => (s.to_string(), None),
            Err(_) => (
                String::from_utf8_lossy(stripped).into_owned(),
                Some("歌词文件含非 UTF-8 字节，已尽力显示".into()),
            ),
        };
    }
    if let Some(stripped) = bytes.strip_prefix(&[0xFF, 0xFE]) {
        let units: Vec<u16> = stripped
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_le_bytes(*c))
            .collect();
        return (String::from_utf16_lossy(&units), None);
    }
    if let Some(stripped) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        let units: Vec<u16> = stripped
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_be_bytes(*c))
            .collect();
        return (String::from_utf16_lossy(&units), None);
    }
    match std::str::from_utf8(bytes) {
        Ok(s) => (s.to_string(), None),
        Err(_) => (
            String::from_utf8_lossy(bytes).into_owned(),
            Some("歌词文件不是 UTF-8 编码，建议转换为 UTF-8".into()),
        ),
    }
}

/// Parse standard LRC text (`[mm:ss.xx]`, `[mm:ss.xxx]`, multi-timestamp lines, `[offset:...]`).
pub fn parse_lrc(input: &str, source: &str) -> LyricsDocument {
    let mut offset_ms: i64 = 0;
    let mut title = None;
    let mut artist = None;
    let mut album = None;
    let mut lines: Vec<LyricLine> = Vec::new();
    let mut plain_lines: Vec<String> = Vec::new();

    for raw_line in input.lines() {
        let mut rest = raw_line.trim();
        if rest.is_empty() {
            continue;
        }
        let mut timestamps: Vec<i64> = Vec::new();
        let mut consumed_meta = false;

        while rest.starts_with('[') {
            let Some(end) = rest.find(']') else {
                break;
            };
            let tag = &rest[1..end];
            if let Some(ms) = parse_timestamp(tag) {
                timestamps.push(ms);
                rest = &rest[end + 1..];
                continue;
            }
            if let Some((key, val)) = tag.split_once(':') {
                let k = key.trim().to_ascii_lowercase();
                let v = val.trim();
                match k.as_str() {
                    "ti" if !v.is_empty() => title = Some(v.to_string()),
                    "ar" if !v.is_empty() => artist = Some(v.to_string()),
                    "al" if !v.is_empty() => album = Some(v.to_string()),
                    "offset" => {
                        if let Ok(parsed) = v.parse::<i64>() {
                            offset_ms = parsed;
                        }
                    }
                    _ => {}
                }
                consumed_meta = true;
                rest = &rest[end + 1..];
                continue;
            }
            break;
        }

        let text = rest.trim();
        if !timestamps.is_empty() {
            if !text.is_empty() {
                for ts in timestamps {
                    let adjusted = (ts - offset_ms).max(0) as u64;
                    lines.push(LyricLine {
                        time_ms: adjusted,
                        text: text.to_string(),
                    });
                }
                plain_lines.push(text.to_string());
            }
        } else if !consumed_meta && !text.is_empty() {
            plain_lines.push(text.to_string());
        }
    }

    lines.sort_by_key(|l| l.time_ms);
    let has_synced = !lines.is_empty();
    let plain_text = if has_synced {
        lines
            .iter()
            .map(|l| l.text.as_str())
            .collect::<Vec<_>>()
            .join("\n")
    } else {
        plain_lines.join("\n")
    };

    LyricsDocument {
        source: source.to_string(),
        has_synced,
        offset_ms,
        title,
        artist,
        album,
        lines,
        plain_text,
        warning: None,
    }
}

fn parse_timestamp(tag: &str) -> Option<i64> {
    let (min_s, sec_part) = tag.split_once(':')?;
    let minutes: i64 = min_s.trim().parse().ok()?;
    let (sec_s, frac_ms) = if let Some((s, f)) = sec_part.split_once('.') {
        let frac = parse_fraction_ms(f.trim())?;
        (s, frac)
    } else if let Some((s, f)) = sec_part.split_once(':') {
        let frac = parse_fraction_ms(f.trim())?;
        (s, frac)
    } else {
        (sec_part, 0)
    };
    let seconds: i64 = sec_s.trim().parse().ok()?;
    if !(0..60).contains(&seconds) {
        return None;
    }
    Some(minutes * 60_000 + seconds * 1_000 + frac_ms)
}

fn parse_fraction_ms(frac: &str) -> Option<i64> {
    if frac.is_empty() || !frac.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let val: i64 = frac[..frac.len().min(3)].parse().ok()?;
    let scaled = match frac.len() {
        1 => val * 100,
        2 => val * 10,
        _ => val,
    };
    Some(scaled)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_synced_lrc_with_chinese_and_offset() {
        let input = "\
[ti:晴夜微风]
[ar:观澜测试]
[offset:500]
[00:01.00][00:05.50]海面泛起微光
[00:03.250]晚风轻轻吹过
";
        let doc = parse_lrc(input, "test.lrc");
        assert!(doc.has_synced);
        assert_eq!(doc.title.as_deref(), Some("晴夜微风"));
        assert_eq!(doc.artist.as_deref(), Some("观澜测试"));
        assert_eq!(doc.lines.len(), 3);
        assert_eq!(doc.lines[0].time_ms, 500);
        assert_eq!(doc.lines[0].text, "海面泛起微光");
        assert_eq!(doc.lines[1].time_ms, 2750);
        assert_eq!(doc.lines[2].time_ms, 5000);
    }

    #[test]
    fn plain_text_lyrics_fallback_without_sync() {
        let doc = parse_lrc("第一行歌词\n第二行歌词\n", "plain.lrc");
        assert!(!doc.has_synced);
        assert_eq!(doc.plain_text, "第一行歌词\n第二行歌词");
    }
}
