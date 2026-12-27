//! Pure Rust evdev input + udev netlink hotplug + serialized audio control daemon.
//! Speaks newline-delimited JSON on stdin/stdout so any frontend (Qt/QML today,
//! pure Rust in 2.0) can drive it with zero framework coupling.

use aetheris_platform_core::audio::{spawn_audio_worker, AudioCommand, AudioOutcome};
use aetheris_platform_core::hotplug::{
    is_transient_open_error, HardwareInventory, HardwareNode, RetryTracker, UeventMonitor,
};
use aetheris_platform_core::input::{
    classify_capabilities, classify_passive_monitor, evdev_key_token, DeviceInfo, DeviceType,
    InputAction, InputConfig, InputOutput, InputStateMachine, TriggerRange, ABS_MT_POSITION_X,
    ABS_MT_POSITION_Y, ABS_RX, ABS_RY, ABS_RZ, ABS_X, ABS_Y, ABS_Z, BTN_1, BTN_2, BTN_3, BTN_EAST,
    BTN_LEFT, BTN_MIDDLE, BTN_MODE, BTN_NORTH, BTN_RIGHT, BTN_SELECT, BTN_SOUTH, BTN_START, EV_ABS,
    EV_KEY, EV_MAX, EV_REL, KEY_HOMEPAGE, KEY_MAX, KEY_MENU, KEY_POWER, REL_HWHEEL, REL_WHEEL,
    REL_X, REL_Y,
};
use aetheris_platform_core::input_config::{
    normalize_device_type, InputConfigStore, InputControlConfig,
};
use aetheris_platform_core::input_profile::{
    normalize_app_id, AppLaunchMeta, BackStrategy, InputMode, InputProfileEntry, InputProfileStore,
};
use aetheris_platform_core::process_tracker::{
    terminate_pid_with_escalation, ExternalWindowInfo, ManagedApp, ProcessTracker,
    TaskSnapshotEntry, DEFAULT_KILL_GRACE_MS,
};
use aetheris_platform_core::virtual_pointer::VirtualPointerController;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::ffi::CStr;
use std::fs::{self, File};
use std::io::{self, BufRead, BufReader, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::io::{AsRawFd, FromRawFd, RawFd};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

// Netlink uevents drive instant hotplug; this interval is only a low-frequency safety net
// (or faster when netlink is unavailable).
const SAFETY_SCAN_INTERVAL_NETLINK: Duration = Duration::from_secs(15);
const SAFETY_SCAN_INTERVAL_POLL: Duration = Duration::from_millis(500);
const AUDIO_REFRESH_DEBOUNCE: Duration = Duration::from_millis(250);
const MOUSE_MOVE_SWITCH_THRESHOLD: i32 = 6;
const MOUSE_MOVE_HYSTERESIS: Duration = Duration::from_millis(200);
const MOUSE_MOVE_ACCUM_RESET: Duration = Duration::from_millis(300);
const IDLE_POLL_TIMEOUT_MS: i32 = 2000;
const AUDIO_RETRY_BASE_MS: u64 = 300;
const AUDIO_RETRY_MAX_MS: u64 = 4800;
const AUDIO_RETRY_MAX_ATTEMPTS: u32 = 8;

// Linux input ioctl numbers computed without relying on unstable C macros.
const IOC_NRBITS: u32 = 8;
const IOC_TYPEBITS: u32 = 8;
const IOC_SIZEBITS: u32 = 14;
const IOC_NRSHIFT: u32 = 0;
const IOC_TYPESHIFT: u32 = IOC_NRSHIFT + IOC_NRBITS;
const IOC_SIZESHIFT: u32 = IOC_TYPESHIFT + IOC_TYPEBITS;
const IOC_DIRSHIFT: u32 = IOC_SIZESHIFT + IOC_SIZEBITS;
const IOC_READ: u32 = 2;
const IOC_WRITE: u32 = 1;

const fn ioc(dir: u32, ty: u8, nr: u8, size: usize) -> libc::c_ulong {
    ((dir << IOC_DIRSHIFT)
        | ((ty as u32) << IOC_TYPESHIFT)
        | ((nr as u32) << IOC_NRSHIFT)
        | ((size as u32) << IOC_SIZESHIFT)) as libc::c_ulong
}

const fn eviocgbit(ev: u32, len: usize) -> libc::c_ulong {
    ioc(IOC_READ, b'E', 0x20 + ev as u8, len)
}

const fn eviocgname(len: usize) -> libc::c_ulong {
    ioc(IOC_READ, b'E', 0x06, len)
}

const fn eviocgabs(axis: u16) -> libc::c_ulong {
    ioc(IOC_READ, b'E', 0x40 + axis as u8, std::mem::size_of::<InputAbsInfo>())
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct InputAbsInfo {
    value: i32,
    minimum: i32,
    maximum: i32,
    fuzz: i32,
    flat: i32,
    resolution: i32,
}

const EVIOCGRAB: libc::c_ulong = ioc(IOC_WRITE, b'E', 0x90, std::mem::size_of::<libc::c_int>());

const VIRTUAL_POINTER_TICK_MS: u64 = 16;
const KEY_CAPTURE_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Debug, Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case")]
enum DaemonCommand {
    Rescan,
    GetHardwareDevices,
    AudioToggleMute,
    AudioAdjustVolume { delta: i32 },
    AudioSetVolume { level: i32 },
    AudioRefresh,
    ResolveInputProfile {
        app_id: String,
        #[serde(default)]
        desktop_file: String,
        #[serde(default)]
        categories: String,
        #[serde(default)]
        exec_cmd: String,
    },
    SetInputProfile {
        app_id: String,
        mode: String,
    },
    GetInputProfiles,
    SetInputMode {
        #[serde(default)]
        app_id: String,
        mode: String,
        pointer_active: bool,
        #[serde(default)]
        overlay_active: bool,
        #[serde(default)]
        back_strategy: Option<String>,
    },
    InjectPointerMove {
        dx: i32,
        dy: i32,
    },
    NoteExternalInput {
        device_type: String,
    },
    RegisterManagedApp {
        pid: u32,
        app_id: String,
        #[serde(default)]
        display_name: String,
        #[serde(default)]
        icon: String,
        #[serde(default)]
        desktop_file: String,
    },
    UnregisterManagedApp {
        #[serde(default)]
        pid: u32,
        #[serde(default)]
        app_id: String,
    },
    MarkAppForeground {
        app_id: String,
    },
    TerminateManagedApp {
        #[serde(default)]
        pid: u32,
        #[serde(default)]
        app_id: String,
        #[serde(default)]
        grace_ms: Option<u64>,
    },
    SyncExternalWindows {
        windows: Vec<ExternalWindowInfo>,
    },
    ListManagedApps,
    GetInputControlConfig,
    SetControlOption {
        key: String,
        value: bool,
    },
    SetKeyBinding {
        device_type: String,
        action: String,
        key: String,
        #[serde(default)]
        overwrite: bool,
    },
    ResetDeviceBindings {
        device_type: String,
    },
    StartKeyCapture {
        device_type: String,
        action: String,
    },
    CancelKeyCapture,
    SubmitExternalCaptureKey {
        device_type: String,
        key: String,
    },
    Shutdown,
}

#[derive(Debug, Serialize)]
#[serde(tag = "event", rename_all = "snake_case")]
enum DaemonEvent<'a> {
    Devices {
        devices: &'a [DeviceInfo],
        gamepad_connected: bool,
        remote_connected: bool,
        handles_media_keys: bool,
        active_device_type: &'a str,
        active_device_name: &'a str,
        active_device_path: &'a str,
    },
    HardwareSnapshot {
        devices: &'a [HardwareNode],
        hotplug_source: &'a str,
    },
    DeviceEvent {
        action: &'a str,
        subsystem: &'a str,
        devpath: &'a str,
        devnode: &'a str,
    },
    Action {
        action: &'static str,
        source: &'static str,
        device_path: &'a str,
    },
    KeyState {
        action: &'static str,
        pressed: bool,
    },
    Stick {
        x: f64,
        y: f64,
    },
    RightStick {
        x: f64,
        y: f64,
    },
    AudioState {
        backend: &'static str,
        volume: u8,
        muted: bool,
        seq: u64,
    },
    AudioError {
        message: &'a str,
    },
    InputProfileResolved {
        app_id: &'a str,
        mode: &'static str,
        back_strategy: &'static str,
        prompt_required: bool,
        is_saved: bool,
        is_native_gamepad: bool,
        reason: &'a str,
    },
    InputProfileUpdated {
        app_id: &'a str,
        mode: &'static str,
        is_saved: bool,
    },
    InputProfilesSnapshot {
        path: &'a str,
        profiles: &'a BTreeMap<String, InputProfileEntry>,
        custom_gamepad_whitelist: &'a [String],
    },
    VirtualPointerStatus {
        enabled: bool,
        active: bool,
        mode: &'static str,
        app_id: &'a str,
        back_strategy: &'static str,
        uinput_ready: bool,
        keyboard_ready: bool,
        grabbed: bool,
        error: &'a str,
    },
    ManagedAppsSnapshot {
        apps: &'a [ManagedApp],
        tasks: &'a [TaskSnapshotEntry],
    },
    ManagedAppExited {
        pid: u32,
        app_id: &'a str,
        signal_used: &'static str,
    },
    InputControlSnapshot {
        path: &'a str,
        config: &'a InputControlConfig,
        effective_bindings: BTreeMap<String, BTreeMap<String, String>>,
    },
    KeyBindingResult {
        ok: bool,
        device_type: &'a str,
        action: &'a str,
        key: &'a str,
        error_code: &'a str,
        message: &'a str,
        conflict_action: &'a str,
    },
    KeyCaptureState {
        active: bool,
        device_type: &'a str,
        action: &'a str,
        captured_key: &'a str,
        conflict_action: &'a str,
        reason: &'a str,
    },
}

struct OpenDevice {
    file: File,
    path: String,
    name: String,
    device_type: DeviceType,
    vid: u32,
    pid: u32,
    handles_media_keys: bool,
    lt_range: TriggerRange,
    rt_range: TriggerRange,
    inode: u64,
    grabbed: bool,
    /// Read-only global activity monitor (keyboard/mouse/touchpad/tablet); NEVER grabbed.
    passive_only: bool,
    has_power_key: bool,
}

impl OpenDevice {
    fn fd(&self) -> RawFd {
        self.file.as_raw_fd()
    }

    #[allow(unsafe_code)]
    fn set_grab(&mut self, want: bool) -> bool {
        if self.grabbed == want {
            return true;
        }
        let arg: libc::c_int = i32::from(want);
        let rc = unsafe { libc::ioctl(self.fd(), EVIOCGRAB, arg) };
        if rc == 0 {
            self.grabbed = want;
            true
        } else {
            false
        }
    }
}

impl Drop for OpenDevice {
    fn drop(&mut self) {
        if self.grabbed {
            let _ = self.set_grab(false);
        }
    }
}

struct IgnoredKey {
    inode: u64,
    mtime_nsec: i64,
}

fn emit_event(out: &Arc<Mutex<io::Stdout>>, event: &DaemonEvent<'_>) {
    if let Ok(line) = serde_json::to_string(event)
        && let Ok(mut guard) = out.lock()
    {
        let _ = guard.write_all(line.as_bytes());
        let _ = guard.write_all(b"\n");
        let _ = guard.flush();
    }
}

fn read_sysfs_hex(event_name: &str, leaf: &str) -> u32 {
    let p = format!("/sys/class/input/{event_name}/device/id/{leaf}");
    fs::read_to_string(p)
        .ok()
        .and_then(|s| u32::from_str_radix(s.trim(), 16).ok())
        .unwrap_or(0)
}

fn is_transient_audio_error(msg: &str) -> bool {
    let lower = msg.to_ascii_lowercase();
    lower.contains("no such entity")
        || lower.contains("connection refused")
        || lower.contains("connection failure")
        || lower.contains("failed to create context")
        || lower.contains("could not connect")
}

#[allow(unsafe_code)]
fn open_and_classify(path: &Path) -> Result<Option<OpenDevice>, io::Error> {
    let meta = fs::metadata(path)?;
    let inode = meta.ino();

    let c_path = std::ffi::CString::new(path.as_os_str().as_bytes())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid path"))?;
    let fd =
        unsafe { libc::open(c_path.as_ptr(), libc::O_RDONLY | libc::O_NONBLOCK | libc::O_CLOEXEC) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    let file = unsafe { File::from_raw_fd(fd) };

    let mut ev_bits = vec![0u64; (EV_MAX / 64) + 1];
    let rc_ev = unsafe {
        libc::ioctl(
            fd,
            eviocgbit(0, ev_bits.len() * std::mem::size_of::<u64>()),
            ev_bits.as_mut_ptr(),
        )
    };
    if rc_ev < 0 {
        return Ok(None);
    }

    let mut key_bits = vec![0u64; (KEY_MAX / 64) + 2];
    let rc_key = unsafe {
        libc::ioctl(
            fd,
            eviocgbit(1, key_bits.len() * std::mem::size_of::<u64>()),
            key_bits.as_mut_ptr(),
        )
    };
    if rc_key < 0 {
        return Ok(None);
    }

    let mut name_buf = [0u8; 256];
    unsafe {
        libc::ioctl(fd, eviocgname(name_buf.len() - 1), name_buf.as_mut_ptr());
    }
    let name = unsafe { CStr::from_ptr(name_buf.as_ptr() as *const libc::c_char) }
        .to_string_lossy()
        .trim()
        .to_string();

    // Never classify or grab Aetheris's own virtual uinput devices.
    if name.starts_with("Aetheris Virtual ") {
        return Ok(None);
    }

    let (class, passive_only) = match classify_capabilities(&name, &ev_bits, &key_bits) {
        Some(c) => (c, false),
        None => match classify_passive_monitor(&name, &ev_bits, &key_bits) {
            Some(c) => (c, true),
            None => return Ok(None),
        },
    };
    let has_power_key = {
        let idx = (KEY_POWER as usize) / 64;
        let shift = (KEY_POWER as usize) % 64;
        key_bits.get(idx).map(|w| (w & (1u64 << shift)) != 0).unwrap_or(false)
    };

    let event_name = path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or_default();
    let vid = read_sysfs_hex(event_name, "vendor");
    let pid = read_sysfs_hex(event_name, "product");

    let mut lt_range = TriggerRange::default();
    let mut rt_range = TriggerRange::default();
    if class.device_type == DeviceType::Gamepad {
        let mut info = InputAbsInfo::default();
        if unsafe { libc::ioctl(fd, eviocgabs(ABS_Z), &mut info) } == 0 && info.maximum > info.minimum {
            lt_range = TriggerRange {
                min: info.minimum,
                max: info.maximum,
            };
        }
        let mut info_r = InputAbsInfo::default();
        if unsafe { libc::ioctl(fd, eviocgabs(ABS_RZ), &mut info_r) } == 0 && info_r.maximum > info_r.minimum {
            rt_range = TriggerRange {
                min: info_r.minimum,
                max: info_r.maximum,
            };
        }
    }

    Ok(Some(OpenDevice {
        file,
        path: path.to_string_lossy().into_owned(),
        name,
        device_type: class.device_type,
        vid,
        pid,
        handles_media_keys: class.handles_media_keys,
        lt_range,
        rt_range,
        inode,
        grabbed: false,
        passive_only,
        has_power_key,
    }))
}

struct KeyCaptureSession {
    device_type: String,
    action: String,
    deadline: Instant,
}

struct DaemonState {
    devices: Vec<OpenDevice>,
    ignored: HashMap<PathBuf, IgnoredKey>,
    retry: RetryTracker,
    inventory: HardwareInventory,
    hotplug_source: &'static str,
    active_type: String,
    active_name: String,
    active_path: String,
    last_active_switch: Instant,
    rel_motion_accum: i32,
    last_rel_motion: Instant,
    last_abs_pointer_x: i32,
    last_abs_pointer_y: i32,
    has_abs_pointer: bool,
    sm: InputStateMachine,
    control_store: InputConfigStore,
    key_capture: Option<KeyCaptureSession>,
    profile_store: InputProfileStore,
    process_tracker: ProcessTracker,
    app_meta_cache: HashMap<String, (String, String, String)>,
    vpointer: VirtualPointerController,
    active_app_id: String,
    active_input_mode: InputMode,
    pointer_requested: bool,
    overlay_active: bool,
    last_vp_tick: Instant,
    out: Arc<Mutex<io::Stdout>>,
}

fn read_device_battery_percent(event_path: &str) -> Option<u8> {
    let ev_name = Path::new(event_path).file_name()?.to_str()?;
    let base = Path::new("/sys/class/input").join(ev_name).join("device");
    let candidates = [base.join("power_supply"), base.join("../power_supply")];
    for ps_dir in candidates {
        let Ok(entries) = fs::read_dir(&ps_dir) else {
            continue;
        };
        for entry in entries.flatten() {
            let cap_path = entry.path().join("capacity");
            if let Ok(raw) = fs::read_to_string(cap_path)
                && let Ok(val) = raw.trim().parse::<u8>()
            {
                return Some(val.min(100));
            }
        }
    }
    None
}

impl DaemonState {
    fn new(out: Arc<Mutex<io::Stdout>>, hotplug_source: &'static str) -> Self {
        let control_store = InputConfigStore::load_default();
        let mut sm = InputStateMachine::new(InputConfig::from_env());
        sm.set_control_config(control_store.config().clone());
        let init_now = Instant::now();
        Self {
            devices: Vec::new(),
            ignored: HashMap::new(),
            retry: RetryTracker::new(),
            inventory: HardwareInventory::new(),
            hotplug_source,
            active_type: "keyboard_mouse".to_string(),
            active_name: String::new(),
            active_path: String::new(),
            last_active_switch: init_now,
            rel_motion_accum: 0,
            last_rel_motion: init_now,
            last_abs_pointer_x: 0,
            last_abs_pointer_y: 0,
            has_abs_pointer: false,
            sm,
            control_store,
            key_capture: None,
            profile_store: InputProfileStore::load_default(),
            process_tracker: ProcessTracker::new(),
            app_meta_cache: HashMap::new(),
            vpointer: VirtualPointerController::new(),
            active_app_id: String::new(),
            active_input_mode: InputMode::Pointer,
            pointer_requested: false,
            overlay_active: false,
            last_vp_tick: Instant::now(),
            out,
        }
    }

    fn pointer_effective(&self) -> bool {
        self.pointer_requested
            && self.active_input_mode == InputMode::Pointer
            && !self.overlay_active
            && !self.active_app_id.is_empty()
    }

    fn is_passthrough_active(&self) -> bool {
        !self.active_app_id.is_empty() && self.active_input_mode == InputMode::Passthrough
    }

    fn sync_gamepad_grabs(&mut self) {
        let want_gamepad_grab = self.overlay_active
            || (self.pointer_effective() && self.vpointer.is_ready());
        let want_remote_grab = self.overlay_active;
        for dev in &mut self.devices {
            if dev.passive_only {
                if dev.grabbed {
                    let _ = dev.set_grab(false);
                }
                continue;
            }
            match dev.device_type {
                DeviceType::Gamepad => {
                    let _ = dev.set_grab(want_gamepad_grab);
                }
                DeviceType::Remote => {
                    let _ = dev.set_grab(want_remote_grab);
                }
                DeviceType::KeyboardMouse => {
                    if dev.grabbed {
                        let _ = dev.set_grab(false);
                    }
                }
            }
        }
    }

    fn emit_control_snapshot(&self) {
        let path_str = self.control_store.path().to_string_lossy();
        let cfg = self.control_store.config();
        emit_event(
            &self.out,
            &DaemonEvent::InputControlSnapshot {
                path: &path_str,
                config: cfg,
                effective_bindings: cfg.effective_all(),
            },
        );
    }

    fn handle_captured_key(&mut self, device_type: &str, key_tok: &str) {
        let Some(cap) = self.key_capture.take() else {
            return;
        };
        let norm_dev = normalize_device_type(device_type);
        if norm_dev != cap.device_type {
            // Strictly ignore stray events from any other device class.
            self.key_capture = Some(cap);
            return;
        }
        let cfg = self.control_store.config();
        let existing = cfg.find_action_for_key(norm_dev, key_tok);
        let conflict = existing
            .as_deref()
            .filter(|&a| a != cap.action)
            .unwrap_or("");
        emit_event(
            &self.out,
            &DaemonEvent::KeyCaptureState {
                active: false,
                device_type: &cap.device_type,
                action: &cap.action,
                captured_key: key_tok,
                conflict_action: conflict,
                reason: "captured",
            },
        );
    }

    fn emit_virtual_pointer_status(&self) {
        let grabbed = self.devices.iter().any(|d| d.grabbed);
        let err = self.vpointer.last_error().unwrap_or("");
        emit_event(
            &self.out,
            &DaemonEvent::VirtualPointerStatus {
                enabled: self.pointer_requested && self.active_input_mode == InputMode::Pointer,
                active: self.vpointer.is_active(),
                mode: self.active_input_mode.as_str(),
                app_id: &self.active_app_id,
                back_strategy: self.vpointer.back_strategy().as_str(),
                uinput_ready: self.vpointer.is_ready(),
                keyboard_ready: self.vpointer.is_keyboard_ready(),
                grabbed,
                error: err,
            },
        );
    }

    fn emit_managed_apps_snapshot(&self) {
        let tasks = self.process_tracker.reconciled_snapshot();
        emit_event(
            &self.out,
            &DaemonEvent::ManagedAppsSnapshot {
                apps: self.process_tracker.snapshot(),
                tasks: &tasks,
            },
        );
    }

    fn prune_and_emit_managed_apps(&mut self) {
        let dead = self.process_tracker.prune_dead();
        if !dead.is_empty() {
            for (pid, app_id) in &dead {
                emit_event(
                    &self.out,
                    &DaemonEvent::ManagedAppExited {
                        pid: *pid,
                        app_id,
                        signal_used: "exit",
                    },
                );
            }
            self.emit_managed_apps_snapshot();
        }
    }

    fn emit_profiles_snapshot(&self) {
        let path_str = self.profile_store.path().to_string_lossy();
        emit_event(
            &self.out,
            &DaemonEvent::InputProfilesSnapshot {
                path: &path_str,
                profiles: self.profile_store.profiles(),
                custom_gamepad_whitelist: self.profile_store.custom_whitelist(),
            },
        );
    }

    fn apply_input_mode(
        &mut self,
        app_id: String,
        mode: InputMode,
        pointer_active: bool,
        overlay_active: bool,
        back_override: Option<BackStrategy>,
    ) {
        let norm = normalize_app_id(&app_id);
        let strategy = if let Some(ov) = back_override {
            ov
        } else if norm.is_empty() {
            BackStrategy::Escape
        } else if let Some((df, cats, exec)) = self.app_meta_cache.get(&norm) {
            self.profile_store.resolve_back_strategy(&AppLaunchMeta {
                app_id: &norm,
                desktop_file: df,
                categories: cats,
                exec_cmd: exec,
            })
        } else {
            self.profile_store.resolve_back_strategy(&AppLaunchMeta {
                app_id: &norm,
                desktop_file: "",
                categories: "",
                exec_cmd: "",
            })
        };

        self.active_app_id = app_id;
        self.active_input_mode = mode;
        self.pointer_requested = pointer_active;
        self.overlay_active = overlay_active;
        self.vpointer.set_back_strategy(strategy);
        self.sm
            .set_routing_flags(self.is_passthrough_active(), overlay_active);

        let effective = self.pointer_effective();
        if effective {
            self.vpointer.set_active(true);
            self.last_vp_tick = Instant::now();
        } else {
            self.vpointer.set_active(false);
        }
        self.sync_gamepad_grabs();
        self.emit_virtual_pointer_status();
    }

    fn emit_hardware_snapshot(&self) {
        let snap = self.inventory.snapshot();
        emit_event(
            &self.out,
            &DaemonEvent::HardwareSnapshot {
                devices: &snap,
                hotplug_source: self.hotplug_source,
            },
        );
    }

    fn emit_devices(&self) {
        let mut gamepad = false;
        let mut remote = false;
        let mut handles_media_keys = false;
        let list: Vec<DeviceInfo> = self
            .devices
            .iter()
            .map(|d| {
                match d.device_type {
                    DeviceType::Gamepad => gamepad = true,
                    DeviceType::Remote => remote = true,
                    DeviceType::KeyboardMouse => {}
                }
                if d.handles_media_keys {
                    handles_media_keys = true;
                }
                DeviceInfo {
                    name: d.name.clone(),
                    path: d.path.clone(),
                    device_type: d.device_type,
                    vid: d.vid,
                    pid: d.pid,
                    connected: true,
                    active: !self.active_path.is_empty() && d.path == self.active_path,
                    handles_media_keys: d.handles_media_keys,
                    battery_percent: read_device_battery_percent(&d.path),
                }
            })
            .collect();

        emit_event(
            &self.out,
            &DaemonEvent::Devices {
                devices: &list,
                gamepad_connected: gamepad,
                remote_connected: remote,
                handles_media_keys,
                active_device_type: &self.active_type,
                active_device_name: &self.active_name,
                active_device_path: &self.active_path,
            },
        );
    }

    fn update_active_for_presence(&mut self) {
        let prev = (
            self.active_type.clone(),
            self.active_name.clone(),
            self.active_path.clone(),
        );
        if !self.active_path.is_empty()
            && self.devices.iter().any(|d| d.path == self.active_path)
        {
            return;
        }
        // Keep keyboard_mouse as the safe baseline when no explicit gamepad/remote event
        // has claimed focus; plugging an idle gamepad must not overwrite keyboard_mouse.
        let has_controller = self
            .devices
            .iter()
            .any(|d| !d.passive_only && d.device_type != DeviceType::KeyboardMouse);
        if !has_controller || self.active_type == "keyboard_mouse" {
            self.active_type = "keyboard_mouse".to_string();
            self.active_name.clear();
            self.active_path.clear();
        } else {
            let want_gamepad = self.active_type == "gamepad";
            if let Some(d) = self
                .devices
                .iter()
                .rev()
                .find(|d| !d.passive_only && (d.device_type == DeviceType::Gamepad) == want_gamepad)
            {
                self.active_type = d.device_type.as_str().to_string();
                self.active_name = d.name.clone();
                self.active_path = d.path.clone();
            } else {
                self.active_type = "keyboard_mouse".to_string();
                self.active_name.clear();
                self.active_path.clear();
            }
        }
        if prev
            != (
                self.active_type.clone(),
                self.active_name.clone(),
                self.active_path.clone(),
            )
        {
            self.emit_devices();
        }
    }

    fn note_external_active_device(&mut self, device_type: &str) {
        let normalized = match device_type.trim() {
            "keyboard_mouse" | "keyboardMouse" => "keyboard_mouse",
            "gamepad" => "gamepad",
            "remote" => "remote",
            _ => return,
        };
        if self.active_type == normalized
            && (normalized == "keyboard_mouse" || !self.active_path.is_empty())
        {
            return;
        }
        self.active_type = normalized.to_string();
        self.last_active_switch = Instant::now();
        self.rel_motion_accum = 0;
        if normalized == "keyboard_mouse" {
            self.active_name.clear();
            self.active_path.clear();
        }
        self.emit_devices();
    }

    /// Global evdev KeyboardMouse activity transition with strict deduplication:
    /// emits `DaemonEvent::Devices` ONLY when `active_type` actually changes.
    fn mark_keyboard_mouse_active(&mut self, immediate: bool, delta: i32, now: Instant) {
        if self.active_type == "keyboard_mouse" {
            return;
        }
        if !immediate {
            if now.duration_since(self.last_active_switch) < MOUSE_MOVE_HYSTERESIS {
                return;
            }
            if now.duration_since(self.last_rel_motion) > MOUSE_MOVE_ACCUM_RESET {
                self.rel_motion_accum = 0;
            }
            self.last_rel_motion = now;
            self.rel_motion_accum = self.rel_motion_accum.saturating_add(delta.abs());
            if self.rel_motion_accum < MOUSE_MOVE_SWITCH_THRESHOLD {
                return;
            }
        }
        self.active_type = "keyboard_mouse".to_string();
        self.active_name.clear();
        self.active_path.clear();
        self.last_active_switch = now;
        self.rel_motion_accum = 0;
        self.emit_devices();
    }

    fn mark_active(&mut self, idx: usize, now: Instant) {
        let Some(d) = self.devices.get(idx) else {
            return;
        };
        let t = d.device_type.as_str();
        if self.active_type == t && self.active_name == d.name && self.active_path == d.path {
            return;
        }
        self.active_type = t.to_string();
        self.active_name = d.name.clone();
        self.active_path = d.path.clone();
        self.last_active_switch = now;
        self.rel_motion_accum = 0;
        self.emit_devices();
    }

    fn scan_devices(&mut self, now: Instant) {
        let mut changed = false;
        let mut present_paths = HashSet::new();

        let entries = match fs::read_dir("/dev/input") {
            Ok(e) => e,
            Err(_) => return,
        };

        let mut event_paths = Vec::new();
        for entry in entries.flatten() {
            let name = entry.file_name();
            let s = name.to_string_lossy();
            if s.starts_with("event") {
                let p = entry.path();
                present_paths.insert(p.clone());
                event_paths.push(p);
            }
        }
        event_paths.sort();

        // Remove disappeared devices or devices whose inode was replaced.
        let mut i = self.devices.len();
        while i > 0 {
            i -= 1;
            let path = PathBuf::from(&self.devices[i].path);
            let keep = present_paths.contains(&path)
                && fs::metadata(&path)
                    .map(|m| m.ino() == self.devices[i].inode)
                    .unwrap_or(false);
            if !keep {
                let removed = self.devices.remove(i);
                self.sm.clear_device(&removed.path);
                self.ignored.remove(Path::new(&removed.path));
                self.retry.clear_path(Path::new(&removed.path));
                changed = true;
            }
        }

        // Evict stale ignored/retry entries so recreated device nodes are probed immediately.
        self.ignored.retain(|p, _| present_paths.contains(p));
        self.retry.retain_present(&present_paths);

        for path in event_paths {
            let path_str = path.to_string_lossy();
            if self.devices.iter().any(|d| d.path == path_str) {
                continue;
            }
            let Ok(meta) = fs::metadata(&path) else {
                continue;
            };
            let inode = meta.ino();
            let mtime_nsec = meta.mtime_nsec();
            if let Some(ign) = self.ignored.get(&path)
                && ign.inode == inode
                && ign.mtime_nsec == mtime_nsec
            {
                continue;
            }
            if !self.retry.should_attempt(&path, inode, mtime_nsec, now) {
                continue;
            }
            match open_and_classify(&path) {
                Ok(Some(dev)) => {
                    self.ignored.remove(&path);
                    self.retry.clear_path(&path);
                    eprintln!(
                        "[aetheris-input-daemon] attached: {} ({}, media_keys={}) {}",
                        dev.name,
                        dev.device_type.as_str(),
                        dev.handles_media_keys,
                        dev.path
                    );
                    self.devices.push(dev);
                    changed = true;
                }
                Ok(None) => {
                    self.retry.clear_path(&path);
                    self.ignored.insert(path, IgnoredKey { inode, mtime_nsec });
                }
                Err(e) => {
                    let errno = e.raw_os_error();
                    if is_transient_audio_or_open_err(errno) {
                        match self.retry.record_failure(path.clone(), inode, mtime_nsec, now) {
                            Some(delay) => {
                                eprintln!(
                                    "[aetheris-input-daemon] transient open error on {} (errno={:?}), retrying in {}ms",
                                    path.display(),
                                    errno,
                                    delay.as_millis()
                                );
                            }
                            None => {
                                eprintln!(
                                    "[aetheris-input-daemon] open retries exhausted for {} (errno={:?}); will re-probe on next udev change",
                                    path.display(),
                                    errno
                                );
                            }
                        }
                    } else {
                        self.ignored.insert(path, IgnoredKey { inode, mtime_nsec });
                    }
                }
            }
        }

        if changed {
            self.sync_gamepad_grabs();
            self.update_active_for_presence();
            self.emit_devices();
        }
    }

    fn dispatch_outputs(&self, outputs: Vec<InputOutput>) {
        for item in outputs {
            match item {
                InputOutput::Action {
                    action,
                    device_type,
                    device_path,
                } => emit_event(
                    &self.out,
                    &DaemonEvent::Action {
                        action: action.as_str(),
                        source: device_type.as_str(),
                        device_path: &device_path,
                    },
                ),
                InputOutput::KeyState { name, pressed } => {
                    emit_event(&self.out, &DaemonEvent::KeyState { action: name, pressed });
                }
                InputOutput::Stick { x, y } => emit_event(&self.out, &DaemonEvent::Stick { x, y }),
                InputOutput::RightStick { x, y } => {
                    emit_event(&self.out, &DaemonEvent::RightStick { x, y })
                }
            }
        }
    }

    #[allow(unsafe_code)]
    fn read_ready_device(&mut self, idx: usize, now: Instant) -> bool {
        let mut buf = [libc::input_event {
            time: libc::timeval {
                tv_sec: 0,
                tv_usec: 0,
            },
            type_: 0,
            code: 0,
            value: 0,
        }; 32];

        loop {
            let n = unsafe {
                libc::read(
                    self.devices[idx].fd(),
                    buf.as_mut_ptr() as *mut libc::c_void,
                    std::mem::size_of_val(&buf),
                )
            };
            if n < 0 {
                let err = io::Error::last_os_error();
                if err.raw_os_error() == Some(libc::EAGAIN)
                    || err.raw_os_error() == Some(libc::EWOULDBLOCK)
                {
                    return true;
                }
                return false;
            }
            if n == 0 {
                return false;
            }
            let count = (n as usize) / std::mem::size_of::<libc::input_event>();
            let dtype = self.devices[idx].device_type;
            let passive_only = self.devices[idx].passive_only;
            let has_power_key = self.devices[idx].has_power_key;
            let path = self.devices[idx].path.clone();
            let lt_range = self.devices[idx].lt_range;
            let rt_range = self.devices[idx].rt_range;
            if passive_only {
                // Global read-only monitor for keyboard/mouse/touchpad/tablet devices.
                // Detects real input even when Wayland focus sits inside a browser window,
                // emits `Devices` ONLY when `active_type` actually transitions, and never
                // intercepts or grabs normal input events.
                for ev in &buf[..count] {
                    match ev.type_ {
                        x if x == EV_KEY => {
                            if ev.code == KEY_POWER && has_power_key {
                                let outs = self.sm.handle_key(dtype, &path, ev.code, ev.value, now);
                                self.dispatch_outputs(outs);
                            } else if ev.value == 1 {
                                let is_mouse_btn = matches!(ev.code, BTN_LEFT | BTN_RIGHT | BTN_MIDDLE);
                                if is_mouse_btn || ev.code != KEY_POWER {
                                    self.mark_keyboard_mouse_active(true, 0, now);
                                }
                            }
                        }
                        x if x == EV_REL => match ev.code {
                            REL_WHEEL | REL_HWHEEL if ev.value != 0 => {
                                self.mark_keyboard_mouse_active(true, 0, now);
                            }
                            REL_X | REL_Y if ev.value != 0 => {
                                self.mark_keyboard_mouse_active(false, ev.value, now);
                            }
                            _ => {}
                        },
                        x if x == EV_ABS => {
                            if matches!(ev.code, ABS_X | ABS_Y | ABS_MT_POSITION_X | ABS_MT_POSITION_Y) {
                                let is_x = matches!(ev.code, ABS_X | ABS_MT_POSITION_X);
                                if !self.has_abs_pointer {
                                    self.has_abs_pointer = true;
                                    if is_x {
                                        self.last_abs_pointer_x = ev.value;
                                    } else {
                                        self.last_abs_pointer_y = ev.value;
                                    }
                                } else {
                                    let prev = if is_x {
                                        let p = self.last_abs_pointer_x;
                                        self.last_abs_pointer_x = ev.value;
                                        p
                                    } else {
                                        let p = self.last_abs_pointer_y;
                                        self.last_abs_pointer_y = ev.value;
                                        p
                                    };
                                    let delta = ev.value.saturating_sub(prev).abs();
                                    if delta > 0 {
                                        self.mark_keyboard_mouse_active(false, delta, now);
                                    }
                                }
                            }
                        }
                        _ => {}
                    }
                }
                continue;
            }
            if dtype == DeviceType::Gamepad {
                self.sm.set_trigger_ranges(lt_range, rt_range);
            }
            let vp_active = self.pointer_effective() && dtype == DeviceType::Gamepad;
            let swap_ab = self.control_store.config().swap_ab;
            for ev in &buf[..count] {
                match ev.type_ {
                    x if x == EV_KEY => {
                        if ev.value == 1 || ev.value == 2 {
                            if dtype != DeviceType::KeyboardMouse {
                                self.mark_active(idx, now);
                            } else if ev.value == 1 && ev.code != KEY_POWER {
                                self.mark_keyboard_mouse_active(true, 0, now);
                            }
                        }
                        if self.key_capture.is_some() && ev.value == 1 {
                            if let Some(ref cap) = self.key_capture
                                && cap.device_type == dtype.as_str()
                                && let Some(tok) = evdev_key_token(dtype, ev.code)
                            {
                                self.handle_captured_key(dtype.as_str(), &tok);
                            }
                            continue;
                        }
                        if vp_active {
                            let is_south = matches!(ev.code, BTN_SOUTH | BTN_1);
                            let is_east = matches!(ev.code, BTN_EAST | BTN_2);
                            let is_confirm = (is_south && !swap_ab) || (is_east && swap_ab);
                            let is_back = (is_east && !swap_ab) || (is_south && swap_ab);
                            if is_confirm {
                                if ev.value == 1 || ev.value == 0 {
                                    self.vpointer.set_primary_button(ev.value == 1);
                                }
                                continue;
                            }
                            if is_back {
                                if ev.value == 1 || ev.value == 0 {
                                    let _ = self.vpointer.set_back_pressed(ev.value == 1, now);
                                }
                                continue;
                            }
                            match ev.code {
                                BTN_NORTH | BTN_3 => {
                                    if ev.value == 1 || ev.value == 0 {
                                        self.vpointer.set_right_button(ev.value == 1);
                                    }
                                    continue;
                                }
                                BTN_MODE | KEY_HOMEPAGE | BTN_SELECT | BTN_START | KEY_MENU => {
                                    let outs = self.sm.handle_key(dtype, &path, ev.code, ev.value, now);
                                    self.dispatch_outputs(outs);
                                    continue;
                                }
                                _ => {
                                    let outs = self.sm.handle_key(dtype, &path, ev.code, ev.value, now);
                                    let filtered: Vec<InputOutput> = outs
                                        .into_iter()
                                        .filter(|o| {
                                            matches!(
                                                o,
                                                InputOutput::Action {
                                                    action: InputAction::Mute
                                                        | InputAction::VolumeUp
                                                        | InputAction::VolumeDown
                                                        | InputAction::OpenMultitask
                                                        | InputAction::Power,
                                                    ..
                                                }
                                            )
                                        })
                                        .collect();
                                    self.dispatch_outputs(filtered);
                                    continue;
                                }
                            }
                        }
                        let outs = self.sm.handle_key(dtype, &path, ev.code, ev.value, now);
                        self.dispatch_outputs(outs);
                    }
                    x if x == EV_ABS => {
                        let is_trigger = matches!(ev.code, ABS_Z | ABS_RZ);
                        let is_stick_axis = matches!(ev.code, ABS_X | ABS_Y | ABS_RX | ABS_RY);
                        if dtype != DeviceType::KeyboardMouse
                            && ((!is_stick_axis && !is_trigger)
                                || (is_stick_axis && ev.value.abs() > 4000)
                                || (is_trigger && ev.value > 120))
                        {
                            self.mark_active(idx, now);
                        }
                        if self.key_capture.is_some() {
                            if is_trigger
                                && let Some(ref cap) = self.key_capture
                                && cap.device_type == dtype.as_str()
                            {
                                let range = if ev.code == ABS_RZ { rt_range } else { lt_range };
                                if range.normalize(ev.value) >= 0.75 {
                                    let tok = if ev.code == ABS_RZ { "RT" } else { "LT" };
                                    self.handle_captured_key(dtype.as_str(), tok);
                                }
                            }
                            continue;
                        }
                        if vp_active {
                            if is_trigger {
                                let outs = self.sm.handle_abs(dtype, &path, ev.code, ev.value, now);
                                self.dispatch_outputs(outs);
                                continue;
                            }
                            let norm = (f64::from(ev.value) / 32767.0).clamp(-1.0, 1.0);
                            match ev.code {
                                ABS_X => {
                                    let sy = self.sm.last_stick_y();
                                    self.vpointer.update_left_stick(norm, sy);
                                }
                                ABS_Y => {
                                    let sx = self.sm.last_stick_x();
                                    self.vpointer.update_left_stick(sx, norm);
                                }
                                ABS_RX => {
                                    let ry = self.sm.last_rstick_y();
                                    self.vpointer.update_right_stick(norm, ry);
                                }
                                ABS_RY => {
                                    let rx = self.sm.last_rstick_x();
                                    self.vpointer.update_right_stick(rx, norm);
                                }
                                _ => {}
                            }
                            let _ = self.sm.handle_abs(dtype, &path, ev.code, ev.value, now);
                            continue;
                        }
                        let outs = self.sm.handle_abs(dtype, &path, ev.code, ev.value, now);
                        self.dispatch_outputs(outs);
                    }
                    _ => {}
                }
            }
        }
    }
}

fn is_transient_audio_or_open_err(errno: Option<i32>) -> bool {
    is_transient_open_error(errno)
}

#[allow(unsafe_code)]
fn main() {
    let out = Arc::new(Mutex::new(io::stdout()));
    let running = Arc::new(AtomicBool::new(true));

    let audio_out = Arc::clone(&out);
    let audio_retry_attempts = Arc::new(AtomicU32::new(0));
    let audio_retry_deadline = Arc::new(Mutex::new(None::<Instant>));
    let audio_retry_attempts_cb = Arc::clone(&audio_retry_attempts);
    let audio_retry_deadline_cb = Arc::clone(&audio_retry_deadline);

    let audio = spawn_audio_worker(move |outcome| match outcome {
        AudioOutcome::State(s) => {
            audio_retry_attempts_cb.store(0, Ordering::SeqCst);
            if let Ok(mut dl) = audio_retry_deadline_cb.lock() {
                *dl = None;
            }
            emit_event(
                &audio_out,
                &DaemonEvent::AudioState {
                    backend: s.backend.as_str(),
                    volume: s.volume,
                    muted: s.muted,
                    seq: s.seq,
                },
            );
        }
        AudioOutcome::Error(msg) => {
            if is_transient_audio_error(&msg) {
                let prev = audio_retry_attempts_cb.fetch_add(1, Ordering::SeqCst);
                let attempt = prev.saturating_add(1);
                if attempt <= AUDIO_RETRY_MAX_ATTEMPTS {
                    let shift = prev.min(5);
                    let delay_ms = AUDIO_RETRY_BASE_MS
                        .saturating_mul(1u64 << shift)
                        .min(AUDIO_RETRY_MAX_MS);
                    if let Ok(mut dl) = audio_retry_deadline_cb.lock() {
                        *dl = Some(Instant::now() + Duration::from_millis(delay_ms));
                    }
                    // Suppress initial transient cold-boot audio error while retrying.
                    return;
                }
            }
            emit_event(&audio_out, &DaemonEvent::AudioError { message: &msg });
        }
    });

    let (term_tx, term_rx) = mpsc::channel::<(u32, String, &'static str)>();
    let (cmd_tx, cmd_rx) = mpsc::channel::<DaemonCommand>();
    let stdin_running = Arc::clone(&running);
    let stdin_thread = thread::Builder::new()
        .name("aetheris-input-stdin".to_string())
        .spawn(move || {
            let stdin = io::stdin();
            let reader = BufReader::new(stdin.lock());
            for line in reader.lines() {
                let Ok(line) = line else { break };
                let trimmed = line.trim();
                if trimmed.is_empty() {
                    continue;
                }
                if let Ok(cmd) = serde_json::from_str::<DaemonCommand>(trimmed) {
                    let is_shutdown = matches!(cmd, DaemonCommand::Shutdown);
                    let _ = cmd_tx.send(cmd);
                    if is_shutdown {
                        return;
                    }
                }
            }
            let _ = cmd_tx.send(DaemonCommand::Shutdown);
            drop(stdin_running);
        })
        .expect("failed to spawn stdin thread");

    let monitor = UeventMonitor::open();
    let hotplug_source = monitor.as_ref().map(|m| m.source()).unwrap_or("poll");
    let safety_interval = if monitor.is_some() {
        SAFETY_SCAN_INTERVAL_NETLINK
    } else {
        SAFETY_SCAN_INTERVAL_POLL
    };
    eprintln!("[aetheris-input-daemon] hotplug monitor active: source={hotplug_source}");

    let mut state = DaemonState::new(Arc::clone(&out), hotplug_source);

    // 1. Initial full hardware scan (input, DRM, sound, block) + emit snapshot.
    state.inventory.full_scan();
    state.emit_hardware_snapshot();

    // 2. Initial full evdev scan + always publish presence snapshot so frontend knows daemon is live.
    let start_now = Instant::now();
    state.scan_devices(start_now);
    state.emit_devices();
    state.emit_profiles_snapshot();
    state.emit_control_snapshot();
    state.emit_virtual_pointer_status();
    audio.send(AudioCommand::Refresh);

    let mut last_scan = start_now;
    let mut pending_audio_refresh: Option<Instant> = None;

    while running.load(Ordering::SeqCst) {
        while let Ok(cmd) = cmd_rx.try_recv() {
            match cmd {
                DaemonCommand::Rescan => {
                    state.retry.reset_all();
                    state.ignored.clear();
                    if state.inventory.full_scan() {
                        state.emit_hardware_snapshot();
                    }
                    state.scan_devices(Instant::now());
                    state.emit_devices();
                }
                DaemonCommand::GetHardwareDevices => {
                    state.inventory.full_scan();
                    state.emit_hardware_snapshot();
                    state.scan_devices(Instant::now());
                    state.emit_devices();
                }
                DaemonCommand::AudioToggleMute => audio.send(AudioCommand::ToggleMute),
                DaemonCommand::AudioAdjustVolume { delta } => {
                    audio.send(AudioCommand::AdjustVolume(delta))
                }
                DaemonCommand::AudioSetVolume { level } => {
                    audio.send(AudioCommand::SetVolume(level))
                }
                DaemonCommand::AudioRefresh => audio.send(AudioCommand::Refresh),
                DaemonCommand::ResolveInputProfile {
                    app_id,
                    desktop_file,
                    categories,
                    exec_cmd,
                } => {
                    state.profile_store.reload();
                    let norm = normalize_app_id(&app_id);
                    if !norm.is_empty() {
                        state
                            .app_meta_cache
                            .insert(norm, (desktop_file.clone(), categories.clone(), exec_cmd.clone()));
                    }
                    let decision = state.profile_store.resolve_launch(&AppLaunchMeta {
                        app_id: &app_id,
                        desktop_file: &desktop_file,
                        categories: &categories,
                        exec_cmd: &exec_cmd,
                    });
                    emit_event(
                        &state.out,
                        &DaemonEvent::InputProfileResolved {
                            app_id: &decision.app_id,
                            mode: decision.mode.as_str(),
                            back_strategy: decision.back_strategy.as_str(),
                            prompt_required: decision.prompt_required,
                            is_saved: decision.is_saved,
                            is_native_gamepad: decision.is_native_gamepad,
                            reason: &decision.reason,
                        },
                    );
                }
                DaemonCommand::SetInputProfile { app_id, mode } => {
                    if let Some(parsed) = InputMode::parse(&mode) {
                        match state.profile_store.set_mode(&app_id, parsed) {
                            Ok(()) => {
                                let norm = aetheris_platform_core::input_profile::normalize_app_id(&app_id);
                                emit_event(
                                    &state.out,
                                    &DaemonEvent::InputProfileUpdated {
                                        app_id: &norm,
                                        mode: parsed.as_str(),
                                        is_saved: true,
                                    },
                                );
                                state.emit_profiles_snapshot();
                            }
                            Err(e) => {
                                eprintln!(
                                    "[aetheris-input-daemon] failed to save input profile for {app_id}: {e}"
                                );
                            }
                        }
                    }
                }
                DaemonCommand::GetInputProfiles => {
                    state.profile_store.reload();
                    state.emit_profiles_snapshot();
                }
                DaemonCommand::SetInputMode {
                    app_id,
                    mode,
                    pointer_active,
                    overlay_active,
                    back_strategy,
                } => {
                    let parsed = InputMode::parse(&mode).unwrap_or(InputMode::Pointer);
                    let back_override = back_strategy.as_deref().and_then(BackStrategy::parse);
                    state.apply_input_mode(app_id, parsed, pointer_active, overlay_active, back_override);
                }
                DaemonCommand::InjectPointerMove { dx, dy } => {
                    if let Err(e) = state.vpointer.inject_move(dx, dy) {
                        eprintln!("[aetheris-input-daemon] inject pointer move failed: {e}");
                    }
                    state.emit_virtual_pointer_status();
                }
                DaemonCommand::NoteExternalInput { device_type } => {
                    state.note_external_active_device(&device_type);
                }
                DaemonCommand::RegisterManagedApp {
                    pid,
                    app_id,
                    display_name,
                    icon,
                    desktop_file,
                } => {
                    state.process_tracker.register(pid, app_id, display_name, icon, desktop_file);
                    state.emit_managed_apps_snapshot();
                }
                DaemonCommand::UnregisterManagedApp { pid, app_id } => {
                    if state.process_tracker.unregister(pid, &app_id) {
                        state.emit_managed_apps_snapshot();
                    }
                }
                DaemonCommand::MarkAppForeground { app_id } => {
                    if state.process_tracker.mark_foreground(&app_id) {
                        state.emit_managed_apps_snapshot();
                    }
                }
                DaemonCommand::TerminateManagedApp {
                    pid,
                    app_id,
                    grace_ms,
                } => {
                    let target = state
                        .process_tracker
                        .mark_stopping(pid, &app_id)
                        .or_else(|| {
                            if pid > 1 {
                                Some((pid, normalize_app_id(&app_id)))
                            } else {
                                None
                            }
                        });
                    if let Some((target_pid, target_app_id)) = target {
                        state.emit_managed_apps_snapshot();
                        let tx = term_tx.clone();
                        let grace = grace_ms.unwrap_or(DEFAULT_KILL_GRACE_MS);
                        thread::spawn(move || {
                            let outcome =
                                terminate_pid_with_escalation(target_pid, target_app_id, grace);
                            let _ = tx.send((outcome.pid, outcome.app_id, outcome.signal_used));
                        });
                    }
                }
                DaemonCommand::SyncExternalWindows { windows } => {
                    if state.process_tracker.set_external_windows(windows) {
                        state.emit_managed_apps_snapshot();
                    }
                }
                DaemonCommand::ListManagedApps => {
                    let _ = state.process_tracker.prune_dead();
                    state.emit_managed_apps_snapshot();
                }
                DaemonCommand::GetInputControlConfig => {
                    state.control_store.reload();
                    let next = state.control_store.config().clone();
                    state.sm.set_control_config(next);
                    state.emit_control_snapshot();
                }
                DaemonCommand::SetControlOption { key, value } => {
                    let mut next = state.control_store.config().clone();
                    let changed = match key.as_str() {
                        "swap_ab" => {
                            next.swap_ab = value;
                            true
                        }
                        "reserve_guide_for_steam" => {
                            next.reserve_guide_for_steam = value;
                            true
                        }
                        _ => false,
                    };
                    if changed {
                        *state.control_store.config_mut() = next.clone();
                        let _ = state.control_store.save();
                        state.sm.set_control_config(next);
                        state.emit_control_snapshot();
                    }
                }
                DaemonCommand::SetKeyBinding {
                    device_type,
                    action,
                    key,
                    overwrite,
                } => {
                    let mut next = state.control_store.config().clone();
                    match next.set_binding(&device_type, &action, &key, overwrite) {
                        Ok(()) => {
                            *state.control_store.config_mut() = next.clone();
                            let _ = state.control_store.save();
                            state.sm.set_control_config(next);
                            emit_event(
                                &state.out,
                                &DaemonEvent::KeyBindingResult {
                                    ok: true,
                                    device_type: &device_type,
                                    action: &action,
                                    key: &key,
                                    error_code: "",
                                    message: "已保存",
                                    conflict_action: "",
                                },
                            );
                            state.emit_control_snapshot();
                        }
                        Err(err) => {
                            let conflict = match &err {
                                aetheris_platform_core::input_config::BindingError::Conflict {
                                    existing_action,
                                    ..
                                } => existing_action.as_str(),
                                _ => "",
                            };
                            let msg = err.message();
                            emit_event(
                                &state.out,
                                &DaemonEvent::KeyBindingResult {
                                    ok: false,
                                    device_type: &device_type,
                                    action: &action,
                                    key: &key,
                                    error_code: err.code(),
                                    message: &msg,
                                    conflict_action: conflict,
                                },
                            );
                        }
                    }
                }
                DaemonCommand::ResetDeviceBindings { device_type } => {
                    let mut next = state.control_store.config().clone();
                    if next.reset_device(&device_type) {
                        *state.control_store.config_mut() = next.clone();
                        let _ = state.control_store.save();
                        state.sm.set_control_config(next);
                        state.emit_control_snapshot();
                    }
                }
                DaemonCommand::StartKeyCapture {
                    device_type,
                    action,
                } => {
                    let norm_dev = normalize_device_type(&device_type);
                    let active_norm = normalize_device_type(&state.active_type);
                    if norm_dev == "unknown" || (active_norm != "unknown" && active_norm != norm_dev) {
                        emit_event(
                            &state.out,
                            &DaemonEvent::KeyCaptureState {
                                active: false,
                                device_type: norm_dev,
                                action: &action,
                                captured_key: "",
                                conflict_action: "",
                                reason: "device_mismatch",
                            },
                        );
                    } else {
                        state.key_capture = Some(KeyCaptureSession {
                            device_type: norm_dev.to_string(),
                            action: action.clone(),
                            deadline: Instant::now() + KEY_CAPTURE_TIMEOUT,
                        });
                        emit_event(
                            &state.out,
                            &DaemonEvent::KeyCaptureState {
                                active: true,
                                device_type: norm_dev,
                                action: &action,
                                captured_key: "",
                                conflict_action: "",
                                reason: "waiting",
                            },
                        );
                    }
                }
                DaemonCommand::CancelKeyCapture => {
                    if let Some(cap) = state.key_capture.take() {
                        emit_event(
                            &state.out,
                            &DaemonEvent::KeyCaptureState {
                                active: false,
                                device_type: &cap.device_type,
                                action: &cap.action,
                                captured_key: "",
                                conflict_action: "",
                                reason: "cancelled",
                            },
                        );
                    }
                }
                DaemonCommand::SubmitExternalCaptureKey { device_type, key } => {
                    state.handle_captured_key(&device_type, &key);
                }
                DaemonCommand::Shutdown => running.store(false, Ordering::SeqCst),
            }
        }

        let now = Instant::now();

        // Execute debounced audio refresh triggered by sound hotplug events.
        if let Some(dl) = pending_audio_refresh
            && now >= dl
        {
            pending_audio_refresh = None;
            audio_retry_attempts.store(0, Ordering::SeqCst);
            audio.send(AudioCommand::Refresh);
        }

        // Execute bounded cold-boot audio retry when PipeWire/WirePlumber comes up late.
        let retry_audio_now = if let Ok(mut dl) = audio_retry_deadline.lock() {
            if let Some(t) = *dl
                && now >= t
            {
                *dl = None;
                true
            } else {
                false
            }
        } else {
            false
        };
        if retry_audio_now {
            audio.send(AudioCommand::Refresh);
        }

        while let Ok((pid, app_id, signal_used)) = term_rx.try_recv() {
            state.process_tracker.unregister(pid, &app_id);
            emit_event(
                &state.out,
                &DaemonEvent::ManagedAppExited {
                    pid,
                    app_id: &app_id,
                    signal_used,
                },
            );
            state.emit_managed_apps_snapshot();
        }

        let retry_due = state.retry.next_deadline().is_some_and(|dl| now >= dl);
        if retry_due || now.duration_since(last_scan) >= safety_interval {
            if state.inventory.full_scan() {
                state.emit_hardware_snapshot();
            }
            state.scan_devices(now);
            state.prune_and_emit_managed_apps();
            last_scan = now;
        }

        let ticks = state.sm.tick(now);
        if !state.pointer_effective() {
            state.dispatch_outputs(ticks);
        } else {
            let allowed_ticks: Vec<InputOutput> = ticks
                .into_iter()
                .filter(|item| {
                    matches!(
                        item,
                        InputOutput::Action {
                            action: InputAction::Home
                                | InputAction::OpenMultitask
                                | InputAction::VolumeUp
                                | InputAction::VolumeDown
                                | InputAction::Mute
                                | InputAction::Power,
                            ..
                        }
                    )
                })
                .collect();
            if !allowed_ticks.is_empty() {
                state.dispatch_outputs(allowed_ticks);
            }
        }

        if let Some(ref cap) = state.key_capture
            && now >= cap.deadline
            && let Some(expired) = state.key_capture.take()
        {
            emit_event(
                &state.out,
                &DaemonEvent::KeyCaptureState {
                    active: false,
                    device_type: &expired.device_type,
                    action: &expired.action,
                    captured_key: "",
                    conflict_action: "",
                    reason: "timeout",
                },
            );
        }

        if state.pointer_effective() {
            let _ = state.vpointer.poll_back_timer(now);
        }
        if state.vpointer.has_motion() {
            let dt = now.saturating_duration_since(state.last_vp_tick);
            state.vpointer.tick(dt);
            state.last_vp_tick = now;
        } else {
            state.last_vp_tick = now;
        }

        let mut timeout_ms = IDLE_POLL_TIMEOUT_MS;
        if state.vpointer.has_motion() {
            timeout_ms = timeout_ms.min(VIRTUAL_POINTER_TICK_MS as i32);
        }
        if let Some(deadline) = state.vpointer.next_back_deadline() {
            let until = deadline.saturating_duration_since(now).as_millis() as i32;
            timeout_ms = timeout_ms.min(until.max(1));
        }
        if let Some(deadline) = state.key_capture.as_ref().map(|c| c.deadline) {
            let until = deadline.saturating_duration_since(now).as_millis() as i32;
            timeout_ms = timeout_ms.min(until.max(1));
        }
        if let Some(deadline) = state.sm.next_deadline() {
            let until = deadline.saturating_duration_since(now).as_millis() as i32;
            timeout_ms = timeout_ms.min(until.max(1));
        }
        if let Some(deadline) = state.retry.next_deadline() {
            let until = deadline.saturating_duration_since(now).as_millis() as i32;
            timeout_ms = timeout_ms.min(until.max(1));
        }
        if let Some(deadline) = pending_audio_refresh {
            let until = deadline.saturating_duration_since(now).as_millis() as i32;
            timeout_ms = timeout_ms.min(until.max(1));
        }
        if let Ok(dl) = audio_retry_deadline.lock()
            && let Some(deadline) = *dl
        {
            let until = deadline.saturating_duration_since(now).as_millis() as i32;
            timeout_ms = timeout_ms.min(until.max(1));
        }

        let mut pollfds: Vec<libc::pollfd> =
            Vec::with_capacity(state.devices.len() + usize::from(monitor.is_some()));
        let monitor_idx = monitor.as_ref().map(|m| {
            let idx = pollfds.len();
            pollfds.push(libc::pollfd {
                fd: m.fd(),
                events: libc::POLLIN,
                revents: 0,
            });
            idx
        });
        let dev_base = pollfds.len();
        for d in &state.devices {
            pollfds.push(libc::pollfd {
                fd: d.fd(),
                events: libc::POLLIN,
                revents: 0,
            });
        }

        if pollfds.is_empty() {
            thread::sleep(Duration::from_millis(timeout_ms.min(50) as u64));
            continue;
        }

        let rc =
            unsafe { libc::poll(pollfds.as_mut_ptr(), pollfds.len() as libc::nfds_t, timeout_ms) };
        if rc > 0 {
            let event_now = Instant::now();

            // Process netlink uevents immediately.
            if let Some(midx) = monitor_idx
                && (pollfds[midx].revents & libc::POLLIN) != 0
                && let Some(ref mon) = monitor
            {
                let uevents = mon.drain();
                let mut need_input_scan = false;
                let mut inventory_changed = false;
                for ev in uevents {
                    if state.inventory.apply_uevent(&ev) {
                        inventory_changed = true;
                    }
                    let subsys = ev.subsystem.as_str();
                    if matches!(subsys, "input" | "usb" | "sound" | "block" | "drm" | "hidraw" | "cec")
                    {
                        emit_event(
                            &state.out,
                            &DaemonEvent::DeviceEvent {
                                action: &ev.action,
                                subsystem: &ev.subsystem,
                                devpath: &ev.devpath,
                                devnode: &ev.devnode,
                            },
                        );
                    }
                    match subsys {
                        "input" => {
                            if ev.action == "add" || ev.action == "change" {
                                if ev.devnode.starts_with("/dev/") {
                                    let p = Path::new(&ev.devnode);
                                    state.ignored.remove(p);
                                    state.retry.reset_for_event(p);
                                } else if !ev.devnode.is_empty() {
                                    let full = format!("/dev/{}", ev.devnode);
                                    let p = Path::new(&full);
                                    state.ignored.remove(p);
                                    state.retry.reset_for_event(p);
                                } else {
                                    state.retry.reset_all();
                                }
                            }
                            need_input_scan = true;
                        }
                        "usb" | "hidraw" => {
                            if ev.action == "add" || ev.action == "change" {
                                state.retry.reset_all();
                                need_input_scan = true;
                            }
                        }
                        "sound" => {
                            pending_audio_refresh = Some(event_now + AUDIO_REFRESH_DEBOUNCE);
                        }
                        _ => {}
                    }
                }
                if inventory_changed {
                    state.emit_hardware_snapshot();
                }
                if need_input_scan {
                    state.scan_devices(event_now);
                    last_scan = event_now;
                }
            }

            // Process ready evdev devices.
            let mut disconnected = Vec::new();
            for (idx, pfd) in pollfds[dev_base..].iter().enumerate() {
                if idx >= state.devices.len() {
                    break;
                }
                let error_event =
                    (pfd.revents & (libc::POLLERR | libc::POLLHUP | libc::POLLNVAL)) != 0;
                let read_failed =
                    (pfd.revents & libc::POLLIN) != 0 && !state.read_ready_device(idx, event_now);
                if error_event || read_failed {
                    disconnected.push(idx);
                }
            }
            if !disconnected.is_empty() {
                disconnected.sort_unstable();
                for idx in disconnected.into_iter().rev() {
                    if idx >= state.devices.len() {
                        continue;
                    }
                    let removed = state.devices.remove(idx);
                    state.sm.clear_device(&removed.path);
                    state.ignored.remove(Path::new(&removed.path));
                    state.retry.clear_path(Path::new(&removed.path));
                }
                state.update_active_for_presence();
                state.emit_devices();
                // Re-scan quickly after disconnect in case of device recreation.
                last_scan = Instant::now() - safety_interval;
            }
        }
    }

    audio.shutdown();
    drop(stdin_thread);
}
