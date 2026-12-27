use serde::{Deserialize, Serialize};
use std::fs::{self, File};
use std::io::Read;
use std::path::Path;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct MediaProbeResult {
    pub ok: bool,
    pub format: Option<String>,
    pub code: String,
    pub message: String,
}

const ERR_UNPLAYABLE: &str = "无法播放：视频文件已损坏或格式不受支持";

pub fn probe_media_file(path: &Path) -> MediaProbeResult {
    if !path.exists() {
        return MediaProbeResult {
            ok: false,
            format: None,
            code: "not_found".into(),
            message: "无法播放：找不到指定的媒体文件".into(),
        };
    }
    let meta = match fs::metadata(path) {
        Ok(m) => m,
        Err(e) => {
            return MediaProbeResult {
                ok: false,
                format: None,
                code: "io_error".into(),
                message: format!("无法播放：读取文件失败（{e}）"),
            };
        }
    };
    if !meta.is_file() || meta.len() < 16 {
        return MediaProbeResult {
            ok: false,
            format: None,
            code: "empty_or_truncated".into(),
            message: ERR_UNPLAYABLE.into(),
        };
    }
    let mut file = match File::open(path) {
        Ok(f) => f,
        Err(e) => {
            return MediaProbeResult {
                ok: false,
                format: None,
                code: "permission_denied".into(),
                message: format!("无法播放：没有读取权限（{e}）"),
            };
        }
    };
    let mut head = [0u8; 4096];
    let n = match file.read(&mut head) {
        Ok(n) => n,
        Err(_) => {
            return MediaProbeResult {
                ok: false,
                format: None,
                code: "read_error".into(),
                message: ERR_UNPLAYABLE.into(),
            };
        }
    };
    let buf = &head[..n];
    probe_media_header(buf, path)
}

pub fn probe_media_header(buf: &[u8], path: &Path) -> MediaProbeResult {
    if buf.len() < 16 || buf.iter().all(|&b| b == 0) {
        return MediaProbeResult {
            ok: false,
            format: None,
            code: "empty_or_zeroed".into(),
            message: ERR_UNPLAYABLE.into(),
        };
    }
    let ok = |fmt: &str| MediaProbeResult {
        ok: true,
        format: Some(fmt.into()),
        code: "ok".into(),
        message: "OK".into(),
    };
    let bad = |code: &str| MediaProbeResult {
        ok: false,
        format: None,
        code: code.into(),
        message: ERR_UNPLAYABLE.into(),
    };

    // ISO BMFF (MP4 / M4V / MOV / M4A)
    if buf.len() >= 12 && &buf[4..8] == b"ftyp" {
        return ok("mp4");
    }
    // Check leading box types for fragmented/headerless MP4/MOV
    if buf.len() >= 8 && matches!(&buf[4..8], b"moov" | b"mdat" | b"wide" | b"free") {
        let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
        if matches!(ext.as_str(), "mp4" | "m4v" | "mov" | "mkv" | "m4a") {
            return ok("mp4");
        }
    }
    // MKV / WebM (EBML header)
    if buf.len() >= 4 && buf[..4] == [0x1A, 0x45, 0xDF, 0xA3] {
        return ok("matroska");
    }
    // AVI (RIFF....AVI )
    if buf.len() >= 12 && &buf[..4] == b"RIFF" && &buf[8..12] == b"AVI " {
        return ok("avi");
    }
    // FLV
    if buf.len() >= 4 && &buf[..3] == b"FLV" && buf[3] == 0x01 {
        return ok("flv");
    }
    // OGG / OGV
    if buf.len() >= 4 && &buf[..4] == b"OggS" {
        return ok("ogg");
    }
    // MPEG-PS / VOB
    if buf.len() >= 4 && buf[..4] == [0x00, 0x00, 0x01, 0xBA] {
        return ok("mpeg_ps");
    }
    // WMV / ASF
    if buf.len() >= 16
        && buf[..16]
            == [
                0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62,
                0xCE, 0x6C,
            ]
    {
        return ok("asf");
    }
    // MPEG-TS (0x47 sync byte every 188 bytes)
    if buf.len() >= 188 * 2 && buf[0] == 0x47 && buf[188] == 0x47 {
        return ok("mpeg_ts");
    }
    // RMVB / RealMedia
    if buf.len() >= 4 && &buf[..4] == b".RMF" {
        return ok("realmedia");
    }

    bad("invalid_container_header")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_valid_mp4_and_mkv_headers() {
        let mut mp4 = vec![0u8; 32];
        mp4[4..8].copy_from_slice(b"ftyp");
        mp4[8..12].copy_from_slice(b"isom");
        assert!(probe_media_header(&mp4, Path::new("movie.mp4")).ok);

        let mut mkv = vec![0u8; 32];
        mkv[..4].copy_from_slice(&[0x1A, 0x45, 0xDF, 0xA3]);
        assert!(probe_media_header(&mkv, Path::new("movie.mkv")).ok);
    }

    #[test]
    fn rejects_garbage_and_zeroed_files() {
        assert!(!probe_media_header(b"not a valid video file at all", Path::new("bad.mp4")).ok);
        assert!(!probe_media_header(&vec![0u8; 64], Path::new("zero.mp4")).ok);
        assert!(!probe_media_header(b"tiny", Path::new("tiny.mp4")).ok);
    }
}
