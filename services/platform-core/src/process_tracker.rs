//! Pure Rust background application process lifecycle tracker.
//! Zero Qt/QML dependencies. Tracks managed child PIDs launched by Aetheris,
//! prunes dead entries via `kill(pid, 0)`, and escalates `SIGTERM` -> `SIGKILL`
//! after a configurable grace period.

use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub const DEFAULT_KILL_GRACE_MS: u64 = 1500;
const KILL_POLL_INTERVAL: Duration = Duration::from_millis(50);

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ManagedAppState {
    Running,
    Background,
    Stopping,
}

impl ManagedAppState {
    pub fn as_str(&self) -> &'static str {
        match self {
            ManagedAppState::Running => "running",
            ManagedAppState::Background => "background",
            ManagedAppState::Stopping => "stopping",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ManagedApp {
    pub pid: u32,
    pub app_id: String,
    pub display_name: String,
    pub icon: String,
    pub desktop_file: String,
    pub started_at_unix: u64,
    pub last_active_at_unix: u64,
    pub state: ManagedAppState,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ExternalWindowInfo {
    pub app_id: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub activated: bool,
    #[serde(default)]
    pub minimized: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TaskSnapshotEntry {
    pub pid: u32,
    pub app_id: String,
    pub norm_id: String,
    pub display_name: String,
    pub window_title: String,
    pub icon: String,
    pub desktop_file: String,
    pub started_at_unix: u64,
    pub is_foreground: bool,
    pub state: ManagedAppState,
    pub has_window: bool,
    pub source: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TerminateOutcome {
    pub pid: u32,
    pub app_id: String,
    pub signal_used: &'static str,
    pub exited: bool,
}

fn unix_now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn normalize_id(raw: &str) -> String {
    let mut s = raw.trim().to_ascii_lowercase();
    if let Some(stripped) = s.strip_suffix(".desktop") {
        s = stripped.to_string();
    }
    s.trim().to_string()
}

/// Checks whether a PID currently exists (and is not a zombie we should ignore).
#[allow(unsafe_code)]
pub fn is_pid_alive(pid: u32) -> bool {
    if pid <= 1 {
        return false;
    }
    let rc = unsafe { libc::kill(pid as libc::pid_t, 0) };
    if rc == 0 {
        // Distinguish living process from zombie so dead apps don't linger in switcher.
        if let Ok(stat) = std::fs::read_to_string(format!("/proc/{pid}/stat"))
            && let Some(rparen) = stat.rfind(')')
        {
            let after = stat[rparen + 1..].trim_start();
            if after.starts_with('Z') || after.starts_with('X') {
                return false;
            }
        }
        return true;
    }
    // EPERM means process exists but owned by another user.
    std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

#[allow(unsafe_code)]
pub fn send_signal(pid: u32, sig: libc::c_int) -> Result<(), String> {
    if pid <= 1 {
        return Err(format!("refusing to signal invalid pid {pid}"));
    }
    if pid == std::process::id() {
        return Err("refusing to signal self process".to_string());
    }
    let rc = unsafe { libc::kill(pid as libc::pid_t, sig) };
    if rc == 0 {
        Ok(())
    } else {
        let err = std::io::Error::last_os_error();
        if err.raw_os_error() == Some(libc::ESRCH) {
            Ok(())
        } else {
            Err(format!("kill({pid}, {sig}) failed: {err}"))
        }
    }
}

/// Blocking helper intended to run on a dedicated worker thread.
/// Sends SIGTERM, polls up to `grace_ms`, then escalates to SIGKILL if still alive.
pub fn terminate_pid_with_escalation(pid: u32, app_id: String, grace_ms: u64) -> TerminateOutcome {
    if !is_pid_alive(pid) {
        return TerminateOutcome {
            pid,
            app_id,
            signal_used: "already_exited",
            exited: true,
        };
    }

    if let Err(err) = send_signal(pid, libc::SIGTERM) {
        eprintln!("[process_tracker] SIGTERM failed for {app_id} (pid={pid}): {err}");
        return TerminateOutcome {
            pid,
            app_id,
            signal_used: "error",
            exited: false,
        };
    }

    let deadline = Instant::now() + Duration::from_millis(grace_ms.max(100));
    while Instant::now() < deadline {
        if !is_pid_alive(pid) {
            return TerminateOutcome {
                pid,
                app_id,
                signal_used: "SIGTERM",
                exited: true,
            };
        }
        std::thread::sleep(KILL_POLL_INTERVAL);
    }

    if let Err(err) = send_signal(pid, libc::SIGKILL) {
        eprintln!("[process_tracker] SIGKILL failed for {app_id} (pid={pid}): {err}");
    }
    let kill_deadline = Instant::now() + Duration::from_millis(500);
    while Instant::now() < kill_deadline {
        if !is_pid_alive(pid) {
            return TerminateOutcome {
                pid,
                app_id,
                signal_used: "SIGKILL",
                exited: true,
            };
        }
        std::thread::sleep(KILL_POLL_INTERVAL);
    }

    TerminateOutcome {
        pid,
        app_id,
        signal_used: "SIGKILL",
        exited: !is_pid_alive(pid),
    }
}

#[derive(Default)]
pub struct ProcessTracker {
    apps: Vec<ManagedApp>,
    external_windows: Vec<ExternalWindowInfo>,
    last_active_app_id: String,
}

impl ProcessTracker {
    pub fn new() -> Self {
        Self {
            apps: Vec::new(),
            external_windows: Vec::new(),
            last_active_app_id: String::new(),
        }
    }

    pub fn set_external_windows(&mut self, windows: Vec<ExternalWindowInfo>) -> bool {
        if self.external_windows == windows {
            return false;
        }
        self.external_windows = windows;
        if let Some(active_norm) = self
            .external_windows
            .iter()
            .find(|w| w.activated)
            .map(|w| normalize_id(&w.app_id))
            .filter(|id| !id.is_empty())
        {
            self.last_active_app_id = active_norm.clone();
            // Keep Rust managed-app state aligned with the real compositor focus.
            for app in &mut self.apps {
                if normalize_id(&app.app_id) == active_norm {
                    app.state = ManagedAppState::Running;
                } else if app.state == ManagedAppState::Running {
                    app.state = ManagedAppState::Background;
                }
            }
        }
        true
    }

    /// Reconciles Rust-managed child processes and compositor foreign-toplevel
    /// windows into the authoritative, deduplicated, foreground-first list.
    pub fn reconciled_snapshot(&self) -> Vec<TaskSnapshotEntry> {
        let mut out: Vec<TaskSnapshotEntry> = Vec::new();
        let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
        let mut wl_by_norm: std::collections::HashMap<String, &ExternalWindowInfo> =
            std::collections::HashMap::new();
        for w in &self.external_windows {
            let norm = normalize_id(&w.app_id);
            if !norm.is_empty() {
                wl_by_norm.entry(norm).or_insert(w);
            }
        }

        // 1. Authoritative Rust-managed child processes.
        for app in &self.apps {
            let norm = normalize_id(&app.app_id);
            if norm.is_empty() || !seen.insert(norm.clone()) {
                continue;
            }
            let wl = wl_by_norm.get(&norm).copied();
            let window_title = wl.map(|w| w.title.clone()).unwrap_or_default();
            let is_fg = app.state == ManagedAppState::Running
                || wl.is_some_and(|w| w.activated)
                || (!self.last_active_app_id.is_empty() && norm == self.last_active_app_id);
            out.push(TaskSnapshotEntry {
                pid: app.pid,
                app_id: app.app_id.clone(),
                norm_id: norm,
                display_name: app.display_name.clone(),
                window_title,
                icon: app.icon.clone(),
                desktop_file: app.desktop_file.clone(),
                started_at_unix: app.started_at_unix,
                is_foreground: is_fg,
                state: app.state.clone(),
                has_window: wl.is_some(),
                source: "rust".to_string(),
            });
        }

        // 2. External Wayland windows started outside AppManager.
        let now_unix = unix_now_secs();
        for w in &self.external_windows {
            let norm = normalize_id(&w.app_id);
            if norm.is_empty() || !seen.insert(norm.clone()) {
                continue;
            }
            let is_fg = w.activated
                || (!self.last_active_app_id.is_empty() && norm == self.last_active_app_id);
            let display_name = if w.title.trim().is_empty() {
                w.app_id.clone()
            } else {
                w.title.trim().to_string()
            };
            out.push(TaskSnapshotEntry {
                pid: 0,
                app_id: w.app_id.clone(),
                norm_id: norm,
                display_name,
                window_title: w.title.clone(),
                icon: String::new(),
                desktop_file: String::new(),
                started_at_unix: now_unix,
                is_foreground: is_fg,
                state: if is_fg {
                    ManagedAppState::Running
                } else {
                    ManagedAppState::Background
                },
                has_window: true,
                source: "wayland".to_string(),
            });
        }

        // Promote foreground entry to index 0 so Apple TV switcher opens on active app.
        if let Some(fg_idx) = out.iter().position(|e| e.is_foreground)
            && fg_idx > 0
        {
            let fg = out.remove(fg_idx);
            out.insert(0, fg);
        }

        out
    }

    pub fn register(
        &mut self,
        pid: u32,
        app_id: String,
        display_name: String,
        icon: String,
        desktop_file: String,
    ) {
        self.register_at(pid, app_id, display_name, icon, desktop_file, unix_now_secs());
    }

    pub fn register_at(
        &mut self,
        pid: u32,
        app_id: String,
        display_name: String,
        icon: String,
        desktop_file: String,
        now_unix: u64,
    ) {
        let norm = normalize_id(&app_id);
        if norm.is_empty() || pid <= 1 {
            return;
        }
        // Previously foreground apps move to background when a new app starts.
        for existing in &mut self.apps {
            if existing.state == ManagedAppState::Running {
                existing.state = ManagedAppState::Background;
            }
        }
        // Replace existing entry for the same PID (or reuse if exact same app relaunched).
        self.apps.retain(|e| e.pid != pid);
        let name = if display_name.trim().is_empty() {
            norm.clone()
        } else {
            display_name.trim().to_string()
        };
        self.apps.insert(
            0,
            ManagedApp {
                pid,
                app_id: norm,
                display_name: name,
                icon,
                desktop_file,
                started_at_unix: now_unix,
                last_active_at_unix: now_unix,
                state: ManagedAppState::Running,
            },
        );
    }

    pub fn unregister(&mut self, pid: u32, app_id: &str) -> bool {
        let norm = normalize_id(app_id);
        let before = self.apps.len();
        self.apps.retain(|e| {
            if pid > 1 {
                e.pid != pid
            } else {
                normalize_id(&e.app_id) != norm
            }
        });
        before != self.apps.len()
    }

    pub fn mark_foreground(&mut self, app_id: &str) -> bool {
        self.mark_foreground_at(app_id, unix_now_secs())
    }

    pub fn mark_foreground_at(&mut self, app_id: &str, now_unix: u64) -> bool {
        let norm = normalize_id(app_id);
        if norm.is_empty() {
            let mut changed = false;
            for app in &mut self.apps {
                if app.state == ManagedAppState::Running {
                    app.state = ManagedAppState::Background;
                    changed = true;
                }
            }
            return changed;
        }
        let Some(pos) = self.apps.iter().position(|e| normalize_id(&e.app_id) == norm) else {
            return false;
        };
        for (idx, app) in self.apps.iter_mut().enumerate() {
            if idx == pos {
                app.state = ManagedAppState::Running;
                app.last_active_at_unix = now_unix;
            } else if app.state == ManagedAppState::Running {
                app.state = ManagedAppState::Background;
            }
        }
        let entry = self.apps.remove(pos);
        self.apps.insert(0, entry);
        true
    }

    pub fn mark_stopping(&mut self, pid: u32, app_id: &str) -> Option<(u32, String)> {
        let norm = normalize_id(app_id);
        let entry = self.apps.iter_mut().find(|e| {
            if pid > 1 {
                e.pid == pid
            } else {
                !norm.is_empty() && normalize_id(&e.app_id) == norm
            }
        })?;
        entry.state = ManagedAppState::Stopping;
        Some((entry.pid, entry.app_id.clone()))
    }

    /// Removes entries whose PID is no longer alive. Returns removed `(pid, app_id)` pairs.
    pub fn prune_dead(&mut self) -> Vec<(u32, String)> {
        self.prune_dead_with(is_pid_alive)
    }

    pub fn prune_dead_with<F>(&mut self, mut alive: F) -> Vec<(u32, String)>
    where
        F: FnMut(u32) -> bool,
    {
        let mut dead = Vec::new();
        self.apps.retain(|e| {
            if alive(e.pid) {
                true
            } else {
                dead.push((e.pid, e.app_id.clone()));
                false
            }
        });
        dead
    }

    pub fn snapshot(&self) -> &[ManagedApp] {
        &self.apps
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn register_moves_previous_app_to_background() {
        let mut tracker = ProcessTracker::new();
        tracker.register_at(1001, "org.mozilla.firefox.desktop".into(), "Firefox".into(), "".into(), "".into(), 10);
        tracker.register_at(1002, "mpv.desktop".into(), "mpv".into(), "".into(), "".into(), 20);

        let snap = tracker.snapshot();
        assert_eq!(snap.len(), 2);
        assert_eq!(snap[0].app_id, "mpv");
        assert_eq!(snap[0].state, ManagedAppState::Running);
        assert_eq!(snap[1].app_id, "org.mozilla.firefox");
        assert_eq!(snap[1].state, ManagedAppState::Background);
    }

    #[test]
    fn mark_foreground_reorders_most_recent_first() {
        let mut tracker = ProcessTracker::new();
        tracker.register_at(1001, "app-a".into(), "A".into(), "".into(), "".into(), 10);
        tracker.register_at(1002, "app-b".into(), "B".into(), "".into(), "".into(), 20);

        assert!(tracker.mark_foreground_at("app-a", 30));
        let snap = tracker.snapshot();
        assert_eq!(snap[0].app_id, "app-a");
        assert_eq!(snap[0].state, ManagedAppState::Running);
        assert_eq!(snap[0].last_active_at_unix, 30);
        assert_eq!(snap[1].app_id, "app-b");
        assert_eq!(snap[1].state, ManagedAppState::Background);
    }

    #[test]
    fn prune_dead_returns_removed_entries() {
        let mut tracker = ProcessTracker::new();
        tracker.register_at(2001, "alive-app".into(), "Alive".into(), "".into(), "".into(), 1);
        tracker.register_at(2002, "dead-app".into(), "Dead".into(), "".into(), "".into(), 2);

        let dead = tracker.prune_dead_with(|pid| pid == 2001);
        assert_eq!(dead, vec![(2002, "dead-app".to_string())]);
        assert_eq!(tracker.snapshot().len(), 1);
        assert_eq!(tracker.snapshot()[0].pid, 2001);
    }

    #[test]
    fn mark_stopping_and_unregister_by_pid() {
        let mut tracker = ProcessTracker::new();
        tracker.register_at(3001, "foot".into(), "Foot".into(), "".into(), "".into(), 5);
        assert_eq!(tracker.mark_stopping(3001, ""), Some((3001, "foot".to_string())));
        assert_eq!(tracker.snapshot()[0].state, ManagedAppState::Stopping);
        assert!(tracker.unregister(3001, "foot"));
        assert!(tracker.snapshot().is_empty());
    }

    #[test]
    fn reconciled_snapshot_merges_and_promotes_foreground() {
        let mut tracker = ProcessTracker::new();
        tracker.register_at(1001, "mpv.desktop".into(), "mpv".into(), "".into(), "".into(), 10);
        tracker.set_external_windows(vec![
            ExternalWindowInfo {
                app_id: "mpv".into(),
                title: "Video.mp4".into(),
                activated: false,
                minimized: false,
            },
            ExternalWindowInfo {
                app_id: "org.freedesktop.weston.wayland-terminal".into(),
                title: "aetheris@archlinux:~".into(),
                activated: true,
                minimized: false,
            },
        ]);

        let merged = tracker.reconciled_snapshot();
        assert_eq!(merged.len(), 2, "duplicate mpv must be merged into 1 entry");
        assert_eq!(merged[0].norm_id, "org.freedesktop.weston.wayland-terminal");
        assert!(merged[0].is_foreground);
        assert_eq!(merged[0].source, "wayland");
        assert_eq!(merged[1].norm_id, "mpv");
        assert_eq!(merged[1].pid, 1001);
        assert_eq!(merged[1].window_title, "Video.mp4");
        assert!(merged[1].has_window);
        assert_eq!(merged[1].source, "rust");
    }
}
