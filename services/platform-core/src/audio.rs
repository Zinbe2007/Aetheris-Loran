//! Serialized audio volume & mute controller with live-state read-before-write
//! and post-write verification. Zero Qt/QML dependencies.

use serde::{Deserialize, Serialize};
use std::process::Command;
use std::sync::mpsc::{self, Receiver, Sender};
use std::thread::{self, JoinHandle};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AudioBackend {
    Pactl,
    Wpctl,
    None,
}

impl AudioBackend {
    pub fn as_str(self) -> &'static str {
        match self {
            AudioBackend::Pactl => "pactl",
            AudioBackend::Wpctl => "wpctl",
            AudioBackend::None => "none",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioState {
    pub backend: AudioBackend,
    pub volume: u8,
    pub muted: bool,
    pub seq: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AudioCommand {
    ToggleMute,
    AdjustVolume(i32),
    SetVolume(i32),
    Refresh,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AudioOutcome {
    State(AudioState),
    Error(String),
}

pub trait AudioExecutor: Send {
    fn backend(&self) -> AudioBackend;
    fn read_volume_and_mute(&mut self) -> Result<(u8, bool), String>;
    fn set_mute(&mut self, muted: bool) -> Result<(), String>;
    fn set_volume(&mut self, volume: u8) -> Result<(), String>;
}

pub fn parse_wpctl_output(output: &str) -> Option<(u8, bool)> {
    let idx = output.find("Volume:")?;
    let rest = output[idx + "Volume:".len()..].trim_start();
    let num_str = rest.split_whitespace().next()?;
    let val = num_str.parse::<f32>().ok()?;
    let vol = (val * 100.0).round().clamp(0.0, 100.0) as u8;
    let muted = output.contains("[MUTED]");
    Some((vol, muted))
}

pub fn parse_pactl_volume(output: &str) -> Option<u8> {
    let bytes = output.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i].is_ascii_digit() {
            let start = i;
            while i < bytes.len() && bytes[i].is_ascii_digit() {
                i += 1;
            }
            if i < bytes.len()
                && bytes[i] == b'%'
                && let Ok(v) = output[start..i].parse::<u32>()
            {
                return Some(v.clamp(0, 100) as u8);
            }
        } else {
            i += 1;
        }
    }
    None
}

pub fn parse_pactl_mute(output: &str) -> Option<bool> {
    let lower = output.to_ascii_lowercase();
    if lower.contains("yes") || output.contains("是") {
        Some(true)
    } else if lower.contains("no") || output.contains("否") {
        Some(false)
    } else {
        None
    }
}

/// Real system executor backed by `pactl` (preferred) or `wpctl`.
pub struct SystemAudioExecutor {
    backend: AudioBackend,
}

impl Default for SystemAudioExecutor {
    fn default() -> Self {
        Self::detect()
    }
}

impl SystemAudioExecutor {
    pub fn detect() -> Self {
        if command_exists("pactl") {
            Self {
                backend: AudioBackend::Pactl,
            }
        } else if command_exists("wpctl") {
            Self {
                backend: AudioBackend::Wpctl,
            }
        } else {
            Self {
                backend: AudioBackend::None,
            }
        }
    }

    fn run(program: &str, args: &[&str]) -> Result<String, String> {
        let out = Command::new(program)
            .args(args)
            .env("LC_ALL", "C.UTF-8")
            .env("LANG", "C.UTF-8")
            .output()
            .map_err(|e| format!("{program}: {e}"))?;
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            return Err(if err.is_empty() {
                format!("{program} exited with {}", out.status)
            } else {
                format!("{program}: {err}")
            });
        }
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    }
}

fn command_exists(name: &str) -> bool {
    let Some(path) = std::env::var_os("PATH") else {
        return false;
    };
    std::env::split_paths(&path).any(|dir| {
        let candidate = dir.join(name);
        candidate.is_file()
    })
}

impl AudioExecutor for SystemAudioExecutor {
    fn backend(&self) -> AudioBackend {
        self.backend
    }

    fn read_volume_and_mute(&mut self) -> Result<(u8, bool), String> {
        match self.backend {
            AudioBackend::Pactl => {
                let vol_out = Self::run("pactl", &["get-sink-volume", "@DEFAULT_SINK@"])?;
                let mute_out = Self::run("pactl", &["get-sink-mute", "@DEFAULT_SINK@"])?;
                let vol = parse_pactl_volume(&vol_out)
                    .ok_or_else(|| format!("unable to parse pactl volume: {vol_out}"))?;
                let muted = parse_pactl_mute(&mute_out)
                    .ok_or_else(|| format!("unable to parse pactl mute: {mute_out}"))?;
                Ok((vol, muted))
            }
            AudioBackend::Wpctl => {
                let out = Self::run("wpctl", &["get-volume", "@DEFAULT_AUDIO_SINK@"])?;
                parse_wpctl_output(&out)
                    .ok_or_else(|| format!("unable to parse wpctl output: {out}"))
            }
            AudioBackend::None => Err("no audio backend (pactl/wpctl) available".to_string()),
        }
    }

    fn set_mute(&mut self, muted: bool) -> Result<(), String> {
        let flag = if muted { "1" } else { "0" };
        match self.backend {
            AudioBackend::Pactl => {
                Self::run("pactl", &["set-sink-mute", "@DEFAULT_SINK@", flag])?;
                Ok(())
            }
            AudioBackend::Wpctl => {
                Self::run("wpctl", &["set-mute", "@DEFAULT_AUDIO_SINK@", flag])?;
                Ok(())
            }
            AudioBackend::None => Err("no audio backend (pactl/wpctl) available".to_string()),
        }
    }

    fn set_volume(&mut self, volume: u8) -> Result<(), String> {
        let clamped = volume.min(100);
        match self.backend {
            AudioBackend::Pactl => {
                let arg = format!("{clamped}%");
                Self::run("pactl", &["set-sink-volume", "@DEFAULT_SINK@", &arg])?;
                Ok(())
            }
            AudioBackend::Wpctl => {
                let arg = format!("{:.2}", f32::from(clamped) / 100.0);
                Self::run("wpctl", &["set-volume", "@DEFAULT_AUDIO_SINK@", &arg])?;
                Ok(())
            }
            AudioBackend::None => Err("no audio backend (pactl/wpctl) available".to_string()),
        }
    }
}

/// Strictly serialized audio state controller.
/// Guarantees every toggle reads the live backend state, writes an explicit
/// target (`0`/`1`), verifies the post-write state (retrying once on mismatch),
/// and assigns a monotonic sequence number.
pub struct AudioController<E: AudioExecutor> {
    executor: E,
    seq: u64,
}

impl<E: AudioExecutor> AudioController<E> {
    pub fn new(executor: E) -> Self {
        Self { executor, seq: 0 }
    }

    fn next_state(&mut self, volume: u8, muted: bool) -> AudioState {
        self.seq = self.seq.saturating_add(1);
        AudioState {
            backend: self.executor.backend(),
            volume: volume.min(100),
            muted,
            seq: self.seq,
        }
    }

    pub fn execute(&mut self, cmd: AudioCommand) -> AudioOutcome {
        if self.executor.backend() == AudioBackend::None {
            return AudioOutcome::Error("no audio backend (pactl/wpctl) available".to_string());
        }

        match cmd {
            AudioCommand::Refresh => match self.executor.read_volume_and_mute() {
                Ok((vol, muted)) => AudioOutcome::State(self.next_state(vol, muted)),
                Err(err) => AudioOutcome::Error(err),
            },
            AudioCommand::ToggleMute => {
                let (_live_vol, live_muted) = match self.executor.read_volume_and_mute() {
                    Ok(v) => v,
                    Err(err) => return AudioOutcome::Error(err),
                };
                let target_muted = !live_muted;
                if let Err(err) = self.executor.set_mute(target_muted) {
                    return AudioOutcome::Error(err);
                }
                match self.executor.read_volume_and_mute() {
                    Ok((vol, actual_muted)) if actual_muted == target_muted => {
                        AudioOutcome::State(self.next_state(vol, actual_muted))
                    }
                    Ok(_) => {
                        // Retry once if the compositor/daemon returned a stale readback.
                        if let Err(err) = self.executor.set_mute(target_muted) {
                            return AudioOutcome::Error(err);
                        }
                        match self.executor.read_volume_and_mute() {
                            Ok((vol, actual_muted)) => {
                                AudioOutcome::State(self.next_state(vol, actual_muted))
                            }
                            Err(err) => AudioOutcome::Error(err),
                        }
                    }
                    Err(err) => AudioOutcome::Error(err),
                }
            }
            AudioCommand::AdjustVolume(delta) => {
                let (live_vol, _live_muted) = match self.executor.read_volume_and_mute() {
                    Ok(v) => v,
                    Err(err) => return AudioOutcome::Error(err),
                };
                let target = (i32::from(live_vol) + delta).clamp(0, 100) as u8;
                if let Err(err) = self.executor.set_volume(target) {
                    return AudioOutcome::Error(err);
                }
                match self.executor.read_volume_and_mute() {
                    Ok((vol, muted)) => AudioOutcome::State(self.next_state(vol, muted)),
                    Err(err) => AudioOutcome::Error(err),
                }
            }
            AudioCommand::SetVolume(level) => {
                let target = level.clamp(0, 100) as u8;
                if let Err(err) = self.executor.set_volume(target) {
                    return AudioOutcome::Error(err);
                }
                match self.executor.read_volume_and_mute() {
                    Ok((vol, muted)) => AudioOutcome::State(self.next_state(vol, muted)),
                    Err(err) => AudioOutcome::Error(err),
                }
            }
        }
    }
}

pub struct AudioWorkerHandle {
    tx: Sender<AudioCommand>,
    join: Option<JoinHandle<()>>,
}

impl AudioWorkerHandle {
    pub fn send(&self, cmd: AudioCommand) {
        let _ = self.tx.send(cmd);
    }

    pub fn shutdown(mut self) {
        drop(self.tx);
        if let Some(handle) = self.join.take() {
            let _ = handle.join();
        }
    }
}

pub fn spawn_audio_worker<F>(on_outcome: F) -> AudioWorkerHandle
where
    F: Fn(AudioOutcome) + Send + 'static,
{
    let (tx, rx): (Sender<AudioCommand>, Receiver<AudioCommand>) = mpsc::channel();
    let join = thread::Builder::new()
        .name("aetheris-audio".to_string())
        .spawn(move || {
            let mut controller = AudioController::new(SystemAudioExecutor::detect());
            while let Ok(cmd) = rx.recv() {
                on_outcome(controller.execute(cmd));
            }
        })
        .expect("failed to spawn audio worker");
    AudioWorkerHandle {
        tx,
        join: Some(join),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct FakeAudio {
        volume: u8,
        muted: bool,
        ignore_first_mute: bool,
        set_mute_calls: Vec<bool>,
    }

    impl FakeAudio {
        fn new(volume: u8, muted: bool) -> Self {
            Self {
                volume,
                muted,
                ignore_first_mute: false,
                set_mute_calls: Vec::new(),
            }
        }
    }

    impl AudioExecutor for FakeAudio {
        fn backend(&self) -> AudioBackend {
            AudioBackend::Pactl
        }

        fn read_volume_and_mute(&mut self) -> Result<(u8, bool), String> {
            Ok((self.volume, self.muted))
        }

        fn set_mute(&mut self, muted: bool) -> Result<(), String> {
            self.set_mute_calls.push(muted);
            if self.ignore_first_mute {
                self.ignore_first_mute = false;
                return Ok(());
            }
            self.muted = muted;
            Ok(())
        }

        fn set_volume(&mut self, volume: u8) -> Result<(), String> {
            self.volume = volume.min(100);
            Ok(())
        }
    }

    #[test]
    fn parses_wpctl_and_pactl_outputs() {
        assert_eq!(parse_wpctl_output("Volume: 0.65"), Some((65, false)));
        assert_eq!(
            parse_wpctl_output("Volume: 0.42 [MUTED]"),
            Some((42, true))
        );
        assert_eq!(
            parse_pactl_volume("Volume: front-left: 49152 /  75% / -7.50 dB"),
            Some(75)
        );
        assert_eq!(parse_pactl_volume("Volume: front-left: 72089 / 110%"), Some(100));
        assert_eq!(parse_pactl_mute("Mute: yes\n"), Some(true));
        assert_eq!(parse_pactl_mute("Mute: no\n"), Some(false));
        assert_eq!(parse_pactl_mute("静音: 是\n"), Some(true));
        assert_eq!(parse_pactl_mute("静音: 否\n"), Some(false));
    }

    #[test]
    fn twenty_sequential_mute_toggles_strictly_alternate() {
        let mut ctrl = AudioController::new(FakeAudio::new(50, false));
        let mut observed = Vec::new();
        for _ in 0..20 {
            match ctrl.execute(AudioCommand::ToggleMute) {
                AudioOutcome::State(s) => observed.push(s.muted),
                AudioOutcome::Error(e) => panic!("unexpected error: {e}"),
            }
        }
        let expected: Vec<bool> = (0..20).map(|i| i % 2 == 0).collect();
        assert_eq!(observed, expected);
        assert_eq!(ctrl.seq, 20);
    }

    #[test]
    fn retries_once_when_readback_mismatches() {
        let mut fake = FakeAudio::new(40, false);
        fake.ignore_first_mute = true;
        let mut ctrl = AudioController::new(fake);
        match ctrl.execute(AudioCommand::ToggleMute) {
            AudioOutcome::State(s) => assert!(s.muted),
            AudioOutcome::Error(e) => panic!("unexpected error: {e}"),
        }
        assert_eq!(ctrl.executor.set_mute_calls, vec![true, true]);
    }

    #[test]
    fn volume_adjust_clamps_to_zero_and_hundred() {
        let mut ctrl = AudioController::new(FakeAudio::new(98, false));
        match ctrl.execute(AudioCommand::AdjustVolume(5)) {
            AudioOutcome::State(s) => assert_eq!(s.volume, 100),
            AudioOutcome::Error(e) => panic!("unexpected error: {e}"),
        }
        match ctrl.execute(AudioCommand::SetVolume(-10)) {
            AudioOutcome::State(s) => assert_eq!(s.volume, 0),
            AudioOutcome::Error(e) => panic!("unexpected error: {e}"),
        }
    }
}
