//! Pure Rust Linux udev/kernel netlink hotplug monitor, unified hardware
//! inventory, and bounded exponential-backoff retry tracker.
//! Zero Qt/QML dependencies and zero extra crate dependencies.

use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::os::unix::io::RawFd;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const NETLINK_KOBJECT_UEVENT: libc::c_int = 15;
const UDEV_MONITOR_MAGIC: u32 = 0xfeed_cafe;
const UDEV_HEADER_MIN_LEN: usize = 40;
const UDEV_MCAST_GROUP_KERNEL: u32 = 1;
const UDEV_MCAST_GROUP_UDEV: u32 = 2;

pub const RETRY_BASE_MS: u64 = 100;
pub const RETRY_MAX_MS: u64 = 3_200;
pub const RETRY_MAX_ATTEMPTS: u32 = 8;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HardwareNode {
    pub subsystem: String,
    pub name: String,
    pub path: String,
    pub devpath: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Uevent {
    pub action: String,
    pub subsystem: String,
    pub devpath: String,
    pub devnode: String,
    pub devtype: String,
    pub sysname: String,
}

fn parse_kv_pairs(data: &[u8]) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for entry in data.split(|&b| b == 0) {
        if entry.is_empty() {
            continue;
        }
        let s = String::from_utf8_lossy(entry);
        if let Some((k, v)) = s.split_once('=') {
            map.insert(k.to_string(), v.to_string());
        }
    }
    map
}

fn sysname_from_devpath(devpath: &str) -> String {
    devpath
        .rsplit('/')
        .find(|seg| !seg.is_empty())
        .unwrap_or_default()
        .to_string()
}

fn build_uevent(mut kvs: HashMap<String, String>, fallback_action: &str, fallback_devpath: &str) -> Option<Uevent> {
    let action = kvs
        .remove("ACTION")
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| fallback_action.to_string());
    let devpath = kvs
        .remove("DEVPATH")
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| fallback_devpath.to_string());
    let subsystem = kvs.remove("SUBSYSTEM").unwrap_or_default();
    if action.is_empty() || subsystem.is_empty() {
        return None;
    }
    let devnode = kvs.remove("DEVNAME").unwrap_or_default();
    let devtype = kvs.remove("DEVTYPE").unwrap_or_default();
    let sysname = sysname_from_devpath(&devpath);
    Some(Uevent {
        action,
        subsystem,
        devpath,
        devnode,
        devtype,
        sysname,
    })
}

/// Parse a libudev netlink packet (multicast group 2, emitted after udev rules and ACLs run).
pub fn parse_libudev_packet(buf: &[u8]) -> Option<Uevent> {
    if buf.len() < UDEV_HEADER_MIN_LEN || !buf.starts_with(b"libudev\0") {
        return None;
    }
    let magic = u32::from_be_bytes([buf[8], buf[9], buf[10], buf[11]]);
    if magic != UDEV_MONITOR_MAGIC {
        return None;
    }
    let properties_off = u32::from_ne_bytes([buf[16], buf[17], buf[18], buf[19]]) as usize;
    let properties_len = u32::from_ne_bytes([buf[20], buf[21], buf[22], buf[23]]) as usize;
    if properties_off < UDEV_HEADER_MIN_LEN || properties_off >= buf.len() {
        return None;
    }
    let end = properties_off
        .saturating_add(properties_len)
        .min(buf.len());
    let kvs = parse_kv_pairs(&buf[properties_off..end]);
    build_uevent(kvs, "", "")
}

/// Parse a raw kernel kobject uevent packet (multicast group 1).
pub fn parse_kernel_packet(buf: &[u8]) -> Option<Uevent> {
    let first_nul = buf.iter().position(|&b| b == 0)?;
    let header = String::from_utf8_lossy(&buf[..first_nul]);
    let (action, devpath) = header.split_once('@')?;
    let kvs = parse_kv_pairs(&buf[first_nul + 1..]);
    build_uevent(kvs, action, devpath)
}

/// Parse either a libudev-processed packet or a raw kernel uevent packet.
pub fn parse_uevent_packet(buf: &[u8]) -> Option<Uevent> {
    if buf.starts_with(b"libudev\0") {
        parse_libudev_packet(buf)
    } else {
        parse_kernel_packet(buf)
    }
}

/// Non-blocking AF_NETLINK listener for udev/kernel device hotplug events.
pub struct UeventMonitor {
    fd: RawFd,
    source: &'static str,
}

impl UeventMonitor {
    #[allow(unsafe_code)]
    pub fn open() -> Option<Self> {
        let fd = unsafe {
            libc::socket(
                libc::AF_NETLINK,
                libc::SOCK_DGRAM | libc::SOCK_NONBLOCK | libc::SOCK_CLOEXEC,
                NETLINK_KOBJECT_UEVENT,
            )
        };
        if fd < 0 {
            return None;
        }

        // Increase receive buffer to avoid dropping event bursts during cold boot.
        let rcvbuf: libc::c_int = 256 * 1024;
        unsafe {
            libc::setsockopt(
                fd,
                libc::SOL_SOCKET,
                libc::SO_RCVBUF,
                &rcvbuf as *const _ as *const libc::c_void,
                std::mem::size_of::<libc::c_int>() as libc::socklen_t,
            );
        }

        let try_bind = |group: u32| -> bool {
            let mut addr: libc::sockaddr_nl = unsafe { std::mem::zeroed() };
            addr.nl_family = libc::AF_NETLINK as libc::sa_family_t;
            addr.nl_pid = 0;
            addr.nl_groups = group;
            let rc = unsafe {
                libc::bind(
                    fd,
                    &addr as *const libc::sockaddr_nl as *const libc::sockaddr,
                    std::mem::size_of::<libc::sockaddr_nl>() as libc::socklen_t,
                )
            };
            rc == 0
        };

        // Prefer libudev group (2): events arrive after udev rules & uaccess ACLs complete.
        let source = if try_bind(UDEV_MCAST_GROUP_UDEV) {
            "udev"
        } else if try_bind(UDEV_MCAST_GROUP_KERNEL) {
            "kernel"
        } else {
            unsafe { libc::close(fd) };
            return None;
        };

        Some(Self { fd, source })
    }

    pub fn fd(&self) -> RawFd {
        self.fd
    }

    pub fn source(&self) -> &'static str {
        self.source
    }

    /// Drain all pending uevent packets without blocking.
    #[allow(unsafe_code)]
    pub fn drain(&self) -> Vec<Uevent> {
        let mut events = Vec::new();
        let mut buf = [0u8; 8192];
        loop {
            let n = unsafe {
                libc::recv(
                    self.fd,
                    buf.as_mut_ptr() as *mut libc::c_void,
                    buf.len(),
                    libc::MSG_DONTWAIT,
                )
            };
            if n <= 0 {
                break;
            }
            if let Some(ev) = parse_uevent_packet(&buf[..n as usize]) {
                events.push(ev);
            }
        }
        events
    }
}

impl Drop for UeventMonitor {
    #[allow(unsafe_code)]
    fn drop(&mut self) {
        if self.fd >= 0 {
            unsafe { libc::close(self.fd) };
        }
    }
}

fn is_tracked_input_name(name: &str) -> bool {
    name.starts_with("event")
}

fn is_tracked_drm_name(name: &str) -> bool {
    name.starts_with("card") || name.starts_with("renderD")
}

fn is_tracked_sound_name(name: &str) -> bool {
    name.starts_with("controlC")
        || name.starts_with("pcmC")
        || name.starts_with("hwC")
        || name == "seq"
        || name == "timer"
}

fn is_tracked_block_name(name: &str) -> bool {
    !name.is_empty() && !name.starts_with("loop") && !name.starts_with("ram")
}

fn default_dev_path(subsystem: &str, name: &str) -> Option<String> {
    match subsystem {
        "input" if is_tracked_input_name(name) => Some(format!("/dev/input/{name}")),
        "drm" if is_tracked_drm_name(name) => Some(format!("/dev/dri/{name}")),
        "sound" if is_tracked_sound_name(name) => Some(format!("/dev/snd/{name}")),
        "block" if is_tracked_block_name(name) => Some(format!("/dev/{name}")),
        _ => None,
    }
}

fn canonical_dev_path(ev: &Uevent) -> Option<(String, String)> {
    let raw_name = if !ev.devnode.is_empty() {
        Path::new(&ev.devnode)
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or(&ev.sysname)
            .to_string()
    } else {
        ev.sysname.clone()
    };
    let path = if !ev.devnode.is_empty() && ev.devnode.starts_with("/dev/") {
        match ev.subsystem.as_str() {
            "input" if is_tracked_input_name(&raw_name) => Some(ev.devnode.clone()),
            "drm" if is_tracked_drm_name(&raw_name) => Some(ev.devnode.clone()),
            "sound" if is_tracked_sound_name(&raw_name) => Some(ev.devnode.clone()),
            "block" if is_tracked_block_name(&raw_name) => Some(ev.devnode.clone()),
            _ => None,
        }
    } else {
        default_dev_path(&ev.subsystem, &raw_name)
    }?;
    Some((raw_name, path))
}

/// Unified initial and live hardware inventory covering input, DRM, sound, and block nodes.
#[derive(Default)]
pub struct HardwareInventory {
    nodes: BTreeMap<String, HardwareNode>,
}

impl HardwareInventory {
    pub fn new() -> Self {
        Self::default()
    }

    fn key(subsystem: &str, path: &str) -> String {
        format!("{subsystem}:{path}")
    }

    fn scan_dir(&mut self, subsystem: &str, dir: &str, filter: fn(&str) -> bool, dev_prefix: &str) {
        let Ok(entries) = fs::read_dir(dir) else {
            return;
        };
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if !filter(&name) {
                continue;
            }
            let path = format!("{dev_prefix}{name}");
            let devpath = format!("/class/{subsystem}/{name}");
            self.nodes.insert(
                Self::key(subsystem, &path),
                HardwareNode {
                    subsystem: subsystem.to_string(),
                    name,
                    path,
                    devpath,
                },
            );
        }
    }

    /// Perform a full startup scan across `/dev/input/event*`, DRM, sound, and block devices.
    pub fn full_scan(&mut self) -> bool {
        let prev = self.nodes.clone();
        self.nodes.clear();
        self.scan_dir("input", "/dev/input", is_tracked_input_name, "/dev/input/");
        self.scan_dir("drm", "/dev/dri", is_tracked_drm_name, "/dev/dri/");
        self.scan_dir("sound", "/dev/snd", is_tracked_sound_name, "/dev/snd/");
        self.scan_dir("block", "/sys/class/block", is_tracked_block_name, "/dev/");
        self.nodes != prev
    }

    /// Dynamically apply a uevent (`add`/`change`/`remove`) to the inventory.
    pub fn apply_uevent(&mut self, ev: &Uevent) -> bool {
        let Some((name, path)) = canonical_dev_path(ev) else {
            return false;
        };
        let key = Self::key(&ev.subsystem, &path);
        match ev.action.as_str() {
            "add" | "change" | "bind" => {
                let node = HardwareNode {
                    subsystem: ev.subsystem.clone(),
                    name,
                    path,
                    devpath: ev.devpath.clone(),
                };
                match self.nodes.get(&key) {
                    Some(existing) if existing == &node => false,
                    _ => {
                        self.nodes.insert(key, node);
                        true
                    }
                }
            }
            "remove" | "unbind" => self.nodes.remove(&key).is_some(),
            _ => false,
        }
    }

    pub fn snapshot(&self) -> Vec<HardwareNode> {
        self.nodes.values().cloned().collect()
    }
}

pub fn is_transient_open_error(raw_errno: Option<i32>) -> bool {
    matches!(
        raw_errno,
        Some(libc::EACCES)
            | Some(libc::ENOENT)
            | Some(libc::EAGAIN)
            | Some(libc::EBUSY)
            | Some(libc::ENODEV)
            | Some(libc::ENXIO)
    )
}

#[derive(Debug, Clone)]
struct RetryEntry {
    inode: u64,
    mtime_nsec: i64,
    attempts: u32,
    next_attempt: Instant,
    exhausted: bool,
}

/// Bounded exponential-backoff tracker for transient device open failures.
#[derive(Default)]
pub struct RetryTracker {
    entries: HashMap<PathBuf, RetryEntry>,
}

impl RetryTracker {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn backoff_delay(attempt: u32) -> Duration {
        let shift = attempt.saturating_sub(1).min(6);
        let ms = RETRY_BASE_MS.saturating_mul(1u64 << shift).min(RETRY_MAX_MS);
        Duration::from_millis(ms)
    }

    pub fn should_attempt(&self, path: &Path, inode: u64, mtime_nsec: i64, now: Instant) -> bool {
        let Some(entry) = self.entries.get(path) else {
            return true;
        };
        if entry.inode != inode || entry.mtime_nsec != mtime_nsec {
            return true;
        }
        if entry.exhausted {
            return false;
        }
        now >= entry.next_attempt
    }

    /// Record a transient open failure. Returns `Some(delay)` if another retry is scheduled,
    /// or `None` once bounded retries are exhausted.
    pub fn record_failure(
        &mut self,
        path: PathBuf,
        inode: u64,
        mtime_nsec: i64,
        now: Instant,
    ) -> Option<Duration> {
        let attempts = match self.entries.get(&path) {
            Some(existing) if existing.inode == inode && existing.mtime_nsec == mtime_nsec => {
                existing.attempts.saturating_add(1)
            }
            _ => 1,
        };
        if attempts > RETRY_MAX_ATTEMPTS {
            self.entries.insert(
                path,
                RetryEntry {
                    inode,
                    mtime_nsec,
                    attempts,
                    next_attempt: now,
                    exhausted: true,
                },
            );
            return None;
        }
        let delay = Self::backoff_delay(attempts);
        self.entries.insert(
            path,
            RetryEntry {
                inode,
                mtime_nsec,
                attempts,
                next_attempt: now + delay,
                exhausted: false,
            },
        );
        Some(delay)
    }

    pub fn clear_path(&mut self, path: &Path) {
        self.entries.remove(path);
    }

    /// Reset retry state immediately when a netlink `add`/`change` event arrives.
    pub fn reset_for_event(&mut self, path: &Path) {
        self.entries.remove(path);
    }

    pub fn reset_all(&mut self) {
        self.entries.clear();
    }

    pub fn retain_present(&mut self, present: &HashSet<PathBuf>) {
        self.entries.retain(|p, _| present.contains(p));
    }

    pub fn next_deadline(&self) -> Option<Instant> {
        self.entries
            .values()
            .filter(|e| !e.exhausted)
            .map(|e| e.next_attempt)
            .min()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_kernel_uevent_packet() {
        let raw = b"add@/devices/pci0000:00/input/event7\0ACTION=add\0DEVPATH=/devices/pci0000:00/input/event7\0SUBSYSTEM=input\0DEVNAME=input/event7\0\0";
        let ev = parse_uevent_packet(raw).expect("valid kernel uevent");
        assert_eq!(ev.action, "add");
        assert_eq!(ev.subsystem, "input");
        assert_eq!(ev.sysname, "event7");
        assert_eq!(ev.devnode, "input/event7");
    }

    #[test]
    fn parses_libudev_uevent_packet() {
        let props = b"ACTION=change\0SUBSYSTEM=sound\0DEVPATH=/devices/sound/card1/controlC1\0DEVNAME=/dev/snd/controlC1\0";
        let mut pkt = Vec::new();
        pkt.extend_from_slice(b"libudev\0");
        pkt.extend_from_slice(&UDEV_MONITOR_MAGIC.to_be_bytes());
        pkt.extend_from_slice(&40u32.to_ne_bytes()); // header_size
        pkt.extend_from_slice(&40u32.to_ne_bytes()); // properties_off
        pkt.extend_from_slice(&(props.len() as u32).to_ne_bytes()); // properties_len
        pkt.extend_from_slice(&0u32.to_ne_bytes());
        pkt.extend_from_slice(&0u32.to_ne_bytes());
        pkt.extend_from_slice(&0u32.to_ne_bytes());
        pkt.extend_from_slice(&0u32.to_ne_bytes());
        pkt.extend_from_slice(props);

        let ev = parse_uevent_packet(&pkt).expect("valid libudev uevent");
        assert_eq!(ev.action, "change");
        assert_eq!(ev.subsystem, "sound");
        assert_eq!(ev.devnode, "/dev/snd/controlC1");
        assert_eq!(ev.sysname, "controlC1");
    }

    #[test]
    fn inventory_tracks_add_change_remove() {
        let mut inv = HardwareInventory::new();
        let add_ev = Uevent {
            action: "add".into(),
            subsystem: "block".into(),
            devpath: "/devices/usb/sda1".into(),
            devnode: "/dev/sda1".into(),
            devtype: "partition".into(),
            sysname: "sda1".into(),
        };
        assert!(inv.apply_uevent(&add_ev));
        assert!(!inv.apply_uevent(&add_ev)); // duplicate no-op
        assert_eq!(inv.snapshot().len(), 1);

        let mut loop_ev = add_ev.clone();
        loop_ev.devnode = "/dev/loop0".into();
        loop_ev.sysname = "loop0".into();
        assert!(!inv.apply_uevent(&loop_ev));

        let mut rm_ev = add_ev;
        rm_ev.action = "remove".into();
        assert!(inv.apply_uevent(&rm_ev));
        assert!(inv.snapshot().is_empty());
    }

    #[test]
    fn retry_tracker_applies_bounded_exponential_backoff() {
        let mut tracker = RetryTracker::new();
        let path = PathBuf::from("/dev/input/event9");
        let start = Instant::now();

        let mut delays = Vec::new();
        for _ in 0..RETRY_MAX_ATTEMPTS {
            let d = tracker
                .record_failure(path.clone(), 42, 100, start)
                .expect("should schedule retry");
            delays.push(d);
        }
        assert_eq!(delays[0], Duration::from_millis(100));
        assert_eq!(delays[1], Duration::from_millis(200));
        assert_eq!(delays[2], Duration::from_millis(400));
        assert_eq!(*delays.last().unwrap(), Duration::from_millis(RETRY_MAX_MS));

        // Exhausted after max attempts.
        assert!(tracker.record_failure(path.clone(), 42, 100, start).is_none());
        assert!(!tracker.should_attempt(&path, 42, 100, start + Duration::from_secs(60)));

        // Netlink change event resets backoff immediately.
        tracker.reset_for_event(&path);
        assert!(tracker.should_attempt(&path, 42, 100, start));
    }

    #[test]
    fn retry_tracker_resets_when_inode_changes() {
        let mut tracker = RetryTracker::new();
        let path = PathBuf::from("/dev/input/event4");
        let start = Instant::now();
        tracker.record_failure(path.clone(), 1, 10, start);
        assert!(!tracker.should_attempt(&path, 1, 10, start));
        assert!(tracker.should_attempt(&path, 2, 10, start));
    }
}
