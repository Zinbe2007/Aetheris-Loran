//! Generates tiny temporary WAV audio fixtures (with Chinese metadata, one
//! sidecar `.lrc` file, one track without cover/tags, and one corrupt file)
//! for live manual/automated testing. Never packaged or installed.
use std::fs;
use std::path::PathBuf;

fn main() {
    let target = std::env::args()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            eprintln!("Usage: gen_test_audio <output-dir>");
            std::process::exit(1);
        });
    fs::create_dir_all(&target).expect("create output dir");

    // Track 1: warm C-major chord progression with Chinese tags & synced LRC.
    let t1 = target.join("01-晴夜微风 (测试版).wav");
    fs::write(
        &t1,
        build_wav(
            &[261.63, 329.63, 392.00, 523.25],
            22_050,
            6,
            "晴夜微风",
            "观澜实验乐团",
            "晚风与海岸",
        ),
    )
    .expect("write track 1");
    fs::write(
        target.join("01-晴夜微风 (测试版).lrc"),
        "\
[ti:晴夜微风]
[ar:观澜实验乐团]
[al:晚风与海岸]
[00:00.00]晚风拂过客厅的窗沿
[00:01.80]海浪声在远处轻轻回响
[00:03.60]留一盏柔和的暖灯
[00:05.00]音乐慢慢落入寂静
",
    )
    .expect("write lrc");

    // Track 2: gentle A-minor arpeggio with Chinese tags, NO cover, NO lyrics.
    let t2 = target.join("02-雨后石阶.wav");
    fs::write(
        &t2,
        build_wav(
            &[220.00, 261.63, 329.63, 440.00],
            22_050,
            5,
            "雨后石阶",
            "林间记录",
            "未命名清晨",
        ),
    )
    .expect("write track 2");

    // Track 3: no tags, no cover, special characters in filename.
    let t3 = target.join("无标签_测试曲 [demo].wav");
    fs::write(
        &t3,
        build_wav(&[196.00, 246.94, 293.66], 22_050, 4, "", "", ""),
    )
    .expect("write track 3");

    println!("Generated 3 temporary WAV tracks + 1 LRC in {}", target.display());
}

fn build_wav(
    notes: &[f32],
    sample_rate: u32,
    seconds: u32,
    title: &str,
    artist: &str,
    album: &str,
) -> Vec<u8> {
    let channels: u16 = 1;
    let bits: u16 = 16;
    let byte_rate = sample_rate * u32::from(channels) * u32::from(bits / 8);
    let total_samples = sample_rate * seconds;
    let seg_len = (total_samples / notes.len().max(1) as u32).max(1);

    let mut pcm = Vec::with_capacity((total_samples * 2) as usize);
    for i in 0..total_samples {
        let freq = notes[((i / seg_len) as usize).min(notes.len() - 1)];
        let t = i as f32 / sample_rate as f32;
        let local = (i % seg_len) as f32 / seg_len as f32;
        let env = (1.0 - local).powf(0.6) * 0.25;
        let val = ((t * freq * std::f32::consts::TAU).sin() * env * i16::MAX as f32) as i16;
        pcm.extend_from_slice(&val.to_le_bytes());
    }

    let mut body = Vec::new();
    body.extend_from_slice(b"WAVE");
    body.extend_from_slice(b"fmt ");
    body.extend_from_slice(&16u32.to_le_bytes());
    body.extend_from_slice(&1u16.to_le_bytes());
    body.extend_from_slice(&channels.to_le_bytes());
    body.extend_from_slice(&sample_rate.to_le_bytes());
    body.extend_from_slice(&byte_rate.to_le_bytes());
    body.extend_from_slice(&(channels * (bits / 8)).to_le_bytes());
    body.extend_from_slice(&bits.to_le_bytes());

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
    if info.len() > 4 {
        body.extend_from_slice(b"LIST");
        body.extend_from_slice(&(info.len() as u32).to_le_bytes());
        body.extend_from_slice(&info);
    }

    body.extend_from_slice(b"data");
    body.extend_from_slice(&(pcm.len() as u32).to_le_bytes());
    body.extend_from_slice(&pcm);

    let mut wav = Vec::with_capacity(body.len() + 8);
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&(body.len() as u32).to_le_bytes());
    wav.extend_from_slice(&body);
    wav
}
