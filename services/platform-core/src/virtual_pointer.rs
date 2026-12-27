//! Pure Rust `/dev/uinput` virtual pointer + virtual keyboard backend for
//! gamepad-to-desktop routing.
//!
//! Mapping in `pointer` mode:
//! - Left stick (`ABS_X` / `ABS_Y`): smooth cursor movement with deadzone + acceleration curve
//! - Right stick (`ABS_RX` / `ABS_RY`): vertical/horizontal scroll wheel with deadzone
//! - A (`BTN_SOUTH`): mouse left button (`BTN_LEFT`) via `Aetheris Virtual Pointer`
//! - B (`BTN_EAST`): app-aware back via `Aetheris Virtual Keyboard` (never triggers right click)
//!   - `BackStrategy::AltLeft` (browsers, WebViews, file managers): short press `Alt+Left`, long press `Escape`
//!   - `BackStrategy::Xf86Back`: short press `KEY_BACK` (`XF86Back`), long press `Escape`
//!   - `BackStrategy::Escape` (general apps/viewers/terminals): short press `KEY_ESC` (NEVER opens power menu)
//! - X (`BTN_NORTH`): mouse right button (`BTN_RIGHT`) via `Aetheris Virtual Pointer`
//!
//! Separating pointer (`EV_REL` + mouse buttons) from keyboard (`KEY_ESC`, `KEY_BACK`,
//! `KEY_LEFTALT`, `KEY_LEFT`) guarantees clean `udev` / `libinput` / `wlroots` classification
//! so keyboard back chords always reach the focused Wayland/XWayland window.
//! Zero Qt/QML dependencies; safe no-op fallback if `/dev/uinput` is unavailable.

use crate::input_profile::BackStrategy;
use std::fs::{File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::io::AsRawFd;
use std::thread;
use std::time::{Duration, Instant};

// Linux input / uinput constants
const EV_SYN: u16 = 0x00;
const EV_KEY: u16 = 0x01;
const EV_REL: u16 = 0x02;
const SYN_REPORT: u16 = 0x00;

const REL_X: u16 = 0x00;
const REL_Y: u16 = 0x01;
const REL_HWHEEL: u16 = 0x06;
const REL_WHEEL: u16 = 0x08;

const BTN_LEFT: u16 = 0x110;
const BTN_RIGHT: u16 = 0x111;
const BTN_MIDDLE: u16 = 0x112;

const KEY_ESC: u16 = 1;
const KEY_LEFTALT: u16 = 56;
const KEY_LEFT: u16 = 105;
const KEY_BACK: u16 = 158;

/// Hold threshold for B-key secondary fallback action (Escape or System Menu).
pub const B_LONG_PRESS_THRESHOLD: Duration = Duration::from_millis(550);
const KEY_STEP_DELAY: Duration = Duration::from_millis(6);

// uinput ioctl numbers (linux/uinput.h, x86_64/arm64 standard encoding)
const IOC_NRBITS: u32 = 8;
const IOC_TYPEBITS: u32 = 8;
const IOC_SIZEBITS: u32 = 14;
const IOC_NRSHIFT: u32 = 0;
const IOC_TYPESHIFT: u32 = IOC_NRSHIFT + IOC_NRBITS;
const IOC_SIZESHIFT: u32 = IOC_TYPESHIFT + IOC_TYPEBITS;
const IOC_DIRSHIFT: u32 = IOC_SIZESHIFT + IOC_SIZEBITS;
const IOC_NONE: u32 = 0;
const IOC_WRITE: u32 = 1;

const fn ioc(dir: u32, ty: u8, nr: u8, size: usize) -> libc::c_ulong {
    ((dir << IOC_DIRSHIFT)
        | ((ty as u32) << IOC_TYPESHIFT)
        | ((nr as u32) << IOC_NRSHIFT)
        | ((size as u32) << IOC_SIZESHIFT)) as libc::c_ulong
}

const UI_DEV_CREATE: libc::c_ulong = ioc(IOC_NONE, b'U', 1, 0);
const UI_DEV_DESTROY: libc::c_ulong = ioc(IOC_NONE, b'U', 2, 0);
const UI_DEV_SETUP: libc::c_ulong = ioc(IOC_WRITE, b'U', 3, std::mem::size_of::<UinputSetup>());
const UI_SET_EVBIT: libc::c_ulong = ioc(IOC_WRITE, b'U', 100, std::mem::size_of::<libc::c_int>());
const UI_SET_KEYBIT: libc::c_ulong = ioc(IOC_WRITE, b'U', 101, std::mem::size_of::<libc::c_int>());
const UI_SET_RELBIT: libc::c_ulong = ioc(IOC_WRITE, b'U', 102, std::mem::size_of::<libc::c_int>());

const UINPUT_MAX_NAME_SIZE: usize = 80;

#[repr(C)]
struct InputId {
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
}

#[repr(C)]
struct UinputSetup {
    id: InputId,
    name: [u8; UINPUT_MAX_NAME_SIZE],
    ff_effects_max: u32,
}

/// Result produced by the Back-key short/long press state machine.
/// Never contains a power/system menu trigger.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BackAction {
    None,
    SentAltLeft,
    SentXf86Back,
    SentEscape,
}

/// Applies radial deadzone + smooth nonlinear acceleration curve to a stick axis vector.
/// Input axes are normalized in `[-1.0, 1.0]`. Output is velocity in pixels per second.
pub fn compute_cursor_velocity(x: f64, y: f64, deadzone: f64, max_speed_px_s: f64) -> (f64, f64) {
    let mag = (x * x + y * y).sqrt();
    if mag <= deadzone {
        return (0.0, 0.0);
    }
    let clamped = mag.min(1.0);
    let norm = ((clamped - deadzone) / (1.0 - deadzone)).clamp(0.0, 1.0);
    // Gentle precision at low deflection, brisk traversal at full deflection.
    let speed_factor = norm * (0.30 + 0.70 * norm.powf(1.5));
    let speed = speed_factor * max_speed_px_s;
    let ux = x / mag;
    let uy = y / mag;
    (ux * speed, uy * speed)
}

/// Applies deadzone + acceleration curve to right-stick scroll axes.
/// Output is wheel ticks per second (positive y = scroll down in evdev stick -> negative REL_WHEEL).
pub fn compute_scroll_velocity(rx: f64, ry: f64, deadzone: f64, max_ticks_s: f64) -> (f64, f64) {
    let apply_axis = |v: f64| -> f64 {
        let a = v.abs();
        if a <= deadzone {
            return 0.0;
        }
        let norm = ((a - deadzone) / (1.0 - deadzone)).clamp(0.0, 1.0);
        let scaled = norm * (0.35 + 0.65 * norm);
        v.signum() * scaled * max_ticks_s
    };
    (apply_axis(rx), apply_axis(ry))
}

#[allow(unsafe_code)]
fn write_uinput_events(file: &mut File, events: &[(u16, u16, i32)]) -> io::Result<()> {
    if events.is_empty() {
        return Ok(());
    }
    let mut raw =
        Vec::with_capacity((events.len() + 1) * std::mem::size_of::<libc::input_event>());
    for &(type_, code, value) in events {
        let ev = libc::input_event {
            time: libc::timeval {
                tv_sec: 0,
                tv_usec: 0,
            },
            type_,
            code,
            value,
        };
        let bytes = unsafe {
            std::slice::from_raw_parts(
                (&ev as *const libc::input_event) as *const u8,
                std::mem::size_of::<libc::input_event>(),
            )
        };
        raw.extend_from_slice(bytes);
    }
    let syn = libc::input_event {
        time: libc::timeval {
            tv_sec: 0,
            tv_usec: 0,
        },
        type_: EV_SYN,
        code: SYN_REPORT,
        value: 0,
    };
    let syn_bytes = unsafe {
        std::slice::from_raw_parts(
            (&syn as *const libc::input_event) as *const u8,
            std::mem::size_of::<libc::input_event>(),
        )
    };
    raw.extend_from_slice(syn_bytes);
    file.write_all(&raw)
}

/// Low-level `/dev/uinput` virtual mouse wrapper (pointer motion, scroll, mouse buttons only).
pub struct UinputMouse {
    file: File,
}

impl UinputMouse {
    #[allow(unsafe_code)]
    pub fn open() -> io::Result<Self> {
        let file = OpenOptions::new().write(true).open("/dev/uinput")?;
        let fd = file.as_raw_fd();

        unsafe {
            for ev in [EV_KEY, EV_REL] {
                if libc::ioctl(fd, UI_SET_EVBIT, ev as libc::c_int) < 0 {
                    return Err(io::Error::last_os_error());
                }
            }
            for key in [BTN_LEFT, BTN_RIGHT, BTN_MIDDLE] {
                if libc::ioctl(fd, UI_SET_KEYBIT, key as libc::c_int) < 0 {
                    return Err(io::Error::last_os_error());
                }
            }
            for rel in [REL_X, REL_Y, REL_WHEEL, REL_HWHEEL] {
                if libc::ioctl(fd, UI_SET_RELBIT, rel as libc::c_int) < 0 {
                    return Err(io::Error::last_os_error());
                }
            }

            let mut setup = UinputSetup {
                id: InputId {
                    bustype: 0x06, // BUS_VIRTUAL
                    vendor: 0x1D6B,
                    product: 0xAE01,
                    version: 2,
                },
                name: [0u8; UINPUT_MAX_NAME_SIZE],
                ff_effects_max: 0,
            };
            let label = b"Aetheris Virtual Pointer";
            setup.name[..label.len()].copy_from_slice(label);

            if libc::ioctl(fd, UI_DEV_SETUP, &setup) < 0 {
                return Err(io::Error::last_os_error());
            }
            if libc::ioctl(fd, UI_DEV_CREATE) < 0 {
                return Err(io::Error::last_os_error());
            }
        }

        Ok(Self { file })
    }

    pub fn move_rel(&mut self, dx: i32, dy: i32) -> io::Result<()> {
        let mut evs = Vec::with_capacity(2);
        if dx != 0 {
            evs.push((EV_REL, REL_X, dx));
        }
        if dy != 0 {
            evs.push((EV_REL, REL_Y, dy));
        }
        write_uinput_events(&mut self.file, &evs)
    }

    pub fn scroll(&mut self, wheel_v: i32, wheel_h: i32) -> io::Result<()> {
        let mut evs = Vec::with_capacity(2);
        if wheel_v != 0 {
            evs.push((EV_REL, REL_WHEEL, wheel_v));
        }
        if wheel_h != 0 {
            evs.push((EV_REL, REL_HWHEEL, wheel_h));
        }
        write_uinput_events(&mut self.file, &evs)
    }

    pub fn set_button(&mut self, code: u16, pressed: bool) -> io::Result<()> {
        write_uinput_events(&mut self.file, &[(EV_KEY, code, i32::from(pressed))])
    }

    pub fn release_all(&mut self) {
        let _ = write_uinput_events(
            &mut self.file,
            &[
                (EV_KEY, BTN_LEFT, 0),
                (EV_KEY, BTN_RIGHT, 0),
                (EV_KEY, BTN_MIDDLE, 0),
            ],
        );
    }
}

impl Drop for UinputMouse {
    #[allow(unsafe_code)]
    fn drop(&mut self) {
        self.release_all();
        unsafe {
            let _ = libc::ioctl(self.file.as_raw_fd(), UI_DEV_DESTROY);
        }
    }
}

/// Dedicated `/dev/uinput` virtual keyboard wrapper for app-aware Back chords
/// (`Alt+Left`, `XF86Back`, `Escape`). Keeping this separate from `UinputMouse`
/// ensures `libinput` / `wlroots` always attaches it to `wl_keyboard`.
pub struct UinputKeyboard {
    file: File,
}

impl UinputKeyboard {
    #[allow(unsafe_code)]
    pub fn open() -> io::Result<Self> {
        let file = OpenOptions::new().write(true).open("/dev/uinput")?;
        let fd = file.as_raw_fd();

        unsafe {
            if libc::ioctl(fd, UI_SET_EVBIT, EV_KEY as libc::c_int) < 0 {
                return Err(io::Error::last_os_error());
            }
            for key in [KEY_ESC, KEY_LEFTALT, KEY_LEFT, KEY_BACK] {
                if libc::ioctl(fd, UI_SET_KEYBIT, key as libc::c_int) < 0 {
                    return Err(io::Error::last_os_error());
                }
            }

            let mut setup = UinputSetup {
                id: InputId {
                    bustype: 0x06, // BUS_VIRTUAL
                    vendor: 0x1D6B,
                    product: 0xAE02,
                    version: 1,
                },
                name: [0u8; UINPUT_MAX_NAME_SIZE],
                ff_effects_max: 0,
            };
            let label = b"Aetheris Virtual Keyboard";
            setup.name[..label.len()].copy_from_slice(label);

            if libc::ioctl(fd, UI_DEV_SETUP, &setup) < 0 {
                return Err(io::Error::last_os_error());
            }
            if libc::ioctl(fd, UI_DEV_CREATE) < 0 {
                return Err(io::Error::last_os_error());
            }
        }

        Ok(Self { file })
    }

    pub fn tap_key(&mut self, code: u16) -> io::Result<()> {
        write_uinput_events(&mut self.file, &[(EV_KEY, code, 1)])?;
        thread::sleep(KEY_STEP_DELAY);
        write_uinput_events(&mut self.file, &[(EV_KEY, code, 0)])
    }

    pub fn send_alt_left(&mut self) -> io::Result<()> {
        write_uinput_events(&mut self.file, &[(EV_KEY, KEY_LEFTALT, 1)])?;
        thread::sleep(KEY_STEP_DELAY);
        write_uinput_events(&mut self.file, &[(EV_KEY, KEY_LEFT, 1)])?;
        thread::sleep(KEY_STEP_DELAY);
        write_uinput_events(&mut self.file, &[(EV_KEY, KEY_LEFT, 0)])?;
        thread::sleep(KEY_STEP_DELAY);
        write_uinput_events(&mut self.file, &[(EV_KEY, KEY_LEFTALT, 0)])
    }

    pub fn release_all(&mut self) {
        let _ = write_uinput_events(
            &mut self.file,
            &[
                (EV_KEY, KEY_LEFT, 0),
                (EV_KEY, KEY_LEFTALT, 0),
                (EV_KEY, KEY_BACK, 0),
                (EV_KEY, KEY_ESC, 0),
            ],
        );
    }
}

impl Drop for UinputKeyboard {
    #[allow(unsafe_code)]
    fn drop(&mut self) {
        self.release_all();
        unsafe {
            let _ = libc::ioctl(self.file.as_raw_fd(), UI_DEV_DESTROY);
        }
    }
}

/// Pure B-key short-press vs long-press state machine (testable without `/dev/uinput`).
#[derive(Debug, Default)]
pub struct BackButtonState {
    pressed_at: Option<Instant>,
    long_fired: bool,
}

impl BackButtonState {
    pub fn reset(&mut self) {
        self.pressed_at = None;
        self.long_fired = false;
    }

    pub fn is_held(&self) -> bool {
        self.pressed_at.is_some()
    }

    pub fn next_deadline(&self) -> Option<Instant> {
        if self.long_fired {
            None
        } else {
            self.pressed_at.map(|t| t + B_LONG_PRESS_THRESHOLD)
        }
    }

    pub fn on_press(&mut self, now: Instant) {
        if self.pressed_at.is_none() {
            self.pressed_at = Some(now);
            self.long_fired = false;
        }
    }

    pub fn on_release(&mut self, strategy: BackStrategy) -> BackAction {
        let Some(_) = self.pressed_at.take() else {
            return BackAction::None;
        };
        let was_long = self.long_fired;
        self.long_fired = false;
        if was_long {
            return BackAction::None;
        }
        match strategy {
            BackStrategy::AltLeft => BackAction::SentAltLeft,
            BackStrategy::Xf86Back => BackAction::SentXf86Back,
            BackStrategy::Escape => BackAction::SentEscape,
        }
    }

    pub fn poll_long_press(&mut self, strategy: BackStrategy, now: Instant) -> BackAction {
        let Some(t0) = self.pressed_at else {
            return BackAction::None;
        };
        if self.long_fired || now.duration_since(t0) < B_LONG_PRESS_THRESHOLD {
            return BackAction::None;
        }
        self.long_fired = true;
        match strategy {
            BackStrategy::AltLeft | BackStrategy::Xf86Back => BackAction::SentEscape,
            BackStrategy::Escape => BackAction::None,
        }
    }
}

/// Stateful virtual pointer + virtual keyboard controller driven by the daemon loop.
pub struct VirtualPointerController {
    device: Option<UinputMouse>,
    keyboard: Option<UinputKeyboard>,
    last_error: Option<String>,
    active: bool,
    back_strategy: BackStrategy,
    back_state: BackButtonState,
    stick_x: f64,
    stick_y: f64,
    rstick_x: f64,
    rstick_y: f64,
    accum_x: f64,
    accum_y: f64,
    accum_scroll_v: f64,
    accum_scroll_h: f64,
    left_held: bool,
    right_held: bool,
    deadzone: f64,
    scroll_deadzone: f64,
    max_speed_px_s: f64,
    max_scroll_ticks_s: f64,
}

impl Default for VirtualPointerController {
    fn default() -> Self {
        Self::new()
    }
}

impl VirtualPointerController {
    pub fn new() -> Self {
        Self {
            device: None,
            keyboard: None,
            last_error: None,
            active: false,
            back_strategy: BackStrategy::Escape,
            back_state: BackButtonState::default(),
            stick_x: 0.0,
            stick_y: 0.0,
            rstick_x: 0.0,
            rstick_y: 0.0,
            accum_x: 0.0,
            accum_y: 0.0,
            accum_scroll_v: 0.0,
            accum_scroll_h: 0.0,
            left_held: false,
            right_held: false,
            deadzone: 0.15,
            scroll_deadzone: 0.18,
            max_speed_px_s: 1100.0,
            max_scroll_ticks_s: 10.0,
        }
    }

    pub fn is_active(&self) -> bool {
        self.active
    }

    pub fn is_ready(&self) -> bool {
        self.device.is_some()
    }

    pub fn is_keyboard_ready(&self) -> bool {
        self.keyboard.is_some()
    }

    pub fn back_strategy(&self) -> BackStrategy {
        self.back_strategy
    }

    pub fn set_back_strategy(&mut self, strategy: BackStrategy) {
        if self.back_strategy != strategy {
            self.back_state.reset();
            self.back_strategy = strategy;
        }
    }

    pub fn last_error(&self) -> Option<&str> {
        self.last_error.as_deref()
    }

    /// Enables or disables virtual pointer & keyboard emission. Ensures all held
    /// buttons and keys are cleanly released whenever disabled.
    pub fn set_active(&mut self, active: bool) -> bool {
        if active {
            let was_active = self.active;
            if self.device.is_none() {
                match UinputMouse::open() {
                    Ok(dev) => {
                        eprintln!("[aetheris-input-daemon] virtual pointer uinput ready");
                        self.device = Some(dev);
                        self.last_error = None;
                    }
                    Err(err) => {
                        let msg = format!("open /dev/uinput pointer failed: {err}");
                        eprintln!("[aetheris-input-daemon] {msg}");
                        self.last_error = Some(msg);
                        self.active = false;
                        return false;
                    }
                }
            }
            if self.keyboard.is_none() {
                match UinputKeyboard::open() {
                    Ok(kbd) => {
                        eprintln!("[aetheris-input-daemon] virtual keyboard uinput ready");
                        self.keyboard = Some(kbd);
                    }
                    Err(err) => {
                        eprintln!(
                            "[aetheris-input-daemon] open /dev/uinput keyboard failed: {err}"
                        );
                    }
                }
            }
            self.active = true;
            // Send a zero-net wake pulse when entering pointer mode so wlroots/labwc
            // immediately reveals the software pointer cursor even after idle/typing.
            if !was_active
                && let Some(dev) = self.device.as_mut()
            {
                let _ = dev.move_rel(1, 0);
                let _ = dev.move_rel(-1, 0);
            }
            true
        } else {
            self.reset_state();
            self.active = false;
            true
        }
    }

    pub fn reset_state(&mut self) {
        self.stick_x = 0.0;
        self.stick_y = 0.0;
        self.rstick_x = 0.0;
        self.rstick_y = 0.0;
        self.accum_x = 0.0;
        self.accum_y = 0.0;
        self.accum_scroll_v = 0.0;
        self.accum_scroll_h = 0.0;
        self.back_state.reset();
        if let Some(dev) = self.device.as_mut()
            && (self.left_held || self.right_held)
        {
            dev.release_all();
        }
        if let Some(kbd) = self.keyboard.as_mut() {
            kbd.release_all();
        }
        self.left_held = false;
        self.right_held = false;
    }

    pub fn update_left_stick(&mut self, x: f64, y: f64) {
        self.stick_x = x.clamp(-1.0, 1.0);
        self.stick_y = y.clamp(-1.0, 1.0);
    }

    pub fn update_right_stick(&mut self, x: f64, y: f64) {
        self.rstick_x = x.clamp(-1.0, 1.0);
        self.rstick_y = y.clamp(-1.0, 1.0);
    }

    pub fn set_primary_button(&mut self, pressed: bool) {
        if !self.active || self.left_held == pressed {
            return;
        }
        if let Some(dev) = self.device.as_mut()
            && dev.set_button(BTN_LEFT, pressed).is_ok()
        {
            self.left_held = pressed;
        }
    }

    fn dispatch_back_action(&mut self, action: BackAction) -> BackAction {
        match action {
            BackAction::SentAltLeft => {
                if let Some(kbd) = self.keyboard.as_mut() {
                    if let Err(e) = kbd.send_alt_left() {
                        eprintln!("[aetheris-input-daemon] B -> Alt+Left failed: {e}");
                        return BackAction::None;
                    }
                    eprintln!("[aetheris-input-daemon] B (short) -> Alt+Left");
                }
            }
            BackAction::SentXf86Back => {
                if let Some(kbd) = self.keyboard.as_mut() {
                    if let Err(e) = kbd.tap_key(KEY_BACK) {
                        eprintln!("[aetheris-input-daemon] B -> XF86Back failed: {e}");
                        return BackAction::None;
                    }
                    eprintln!("[aetheris-input-daemon] B (short) -> XF86Back");
                }
            }
            BackAction::SentEscape => {
                if let Some(kbd) = self.keyboard.as_mut() {
                    if let Err(e) = kbd.tap_key(KEY_ESC) {
                        eprintln!("[aetheris-input-daemon] B -> Escape failed: {e}");
                        return BackAction::None;
                    }
                    eprintln!("[aetheris-input-daemon] B -> Escape");
                }
            }
            BackAction::None => {}
        }
        action
    }

    /// Handles B-button press/release events with app-aware short-press vs long-press mapping.
    pub fn set_back_pressed(&mut self, pressed: bool, now: Instant) -> BackAction {
        if !self.active {
            return BackAction::None;
        }
        if pressed {
            self.back_state.on_press(now);
            BackAction::None
        } else {
            let action = self.back_state.on_release(self.back_strategy);
            self.dispatch_back_action(action)
        }
    }

    /// Checks whether a held B button has crossed the long-press threshold.
    pub fn poll_back_timer(&mut self, now: Instant) -> BackAction {
        if !self.active {
            return BackAction::None;
        }
        let action = self.back_state.poll_long_press(self.back_strategy, now);
        self.dispatch_back_action(action)
    }

    pub fn next_back_deadline(&self) -> Option<Instant> {
        if !self.active {
            return None;
        }
        self.back_state.next_deadline()
    }

    /// X button: independently maps to mouse right click (`BTN_RIGHT`).
    pub fn set_right_button(&mut self, pressed: bool) {
        if !self.active || self.right_held == pressed {
            return;
        }
        if let Some(dev) = self.device.as_mut()
            && dev.set_button(BTN_RIGHT, pressed).is_ok()
        {
            self.right_held = pressed;
        }
    }

    pub fn is_left_held(&self) -> bool {
        self.left_held
    }

    pub fn is_back_held(&self) -> bool {
        self.back_state.is_held()
    }

    pub fn is_right_held(&self) -> bool {
        self.right_held
    }

    pub fn inject_move(&mut self, dx: i32, dy: i32) -> io::Result<()> {
        if self.device.is_none() {
            let dev = UinputMouse::open()?;
            self.device = Some(dev);
            self.last_error = None;
        }
        if let Some(dev) = self.device.as_mut() {
            dev.move_rel(dx, dy)?;
        }
        Ok(())
    }

    pub fn has_motion(&self) -> bool {
        if !self.active {
            return false;
        }
        let (vx, vy) =
            compute_cursor_velocity(self.stick_x, self.stick_y, self.deadzone, self.max_speed_px_s);
        let (sx, sy) = compute_scroll_velocity(
            self.rstick_x,
            self.rstick_y,
            self.scroll_deadzone,
            self.max_scroll_ticks_s,
        );
        vx.abs() > 0.0 || vy.abs() > 0.0 || sx.abs() > 0.0 || sy.abs() > 0.0
    }

    /// Advances the pointer and wheel accumulators by `dt`.
    pub fn tick(&mut self, dt: Duration) {
        if !self.active {
            return;
        }
        let secs = dt.as_secs_f64().clamp(0.0, 0.05);
        if secs <= 0.0 {
            return;
        }

        let (vx, vy) =
            compute_cursor_velocity(self.stick_x, self.stick_y, self.deadzone, self.max_speed_px_s);
        self.accum_x += vx * secs;
        self.accum_y += vy * secs;
        let dx = self.accum_x.trunc() as i32;
        let dy = self.accum_y.trunc() as i32;
        self.accum_x -= f64::from(dx);
        self.accum_y -= f64::from(dy);

        let (sx, sy) = compute_scroll_velocity(
            self.rstick_x,
            self.rstick_y,
            self.scroll_deadzone,
            self.max_scroll_ticks_s,
        );
        // Pushing right stick down (positive ry) scrolls down (negative REL_WHEEL).
        self.accum_scroll_v += (-sy) * secs;
        self.accum_scroll_h += sx * secs;
        let wv = self.accum_scroll_v.trunc() as i32;
        let wh = self.accum_scroll_h.trunc() as i32;
        self.accum_scroll_v -= f64::from(wv);
        self.accum_scroll_h -= f64::from(wh);

        if let Some(dev) = self.device.as_mut() {
            if dx != 0 || dy != 0 {
                let _ = dev.move_rel(dx, dy);
            }
            if wv != 0 || wh != 0 {
                let _ = dev.scroll(wv, wh);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deadzone_suppresses_stick_drift() {
        let (vx, vy) = compute_cursor_velocity(0.05, -0.08, 0.15, 1000.0);
        assert_eq!(vx, 0.0);
        assert_eq!(vy, 0.0);
    }

    #[test]
    fn acceleration_curve_is_monotonic_and_bounded() {
        let (slow_x, _) = compute_cursor_velocity(0.3, 0.0, 0.15, 1000.0);
        let (mid_x, _) = compute_cursor_velocity(0.6, 0.0, 0.15, 1000.0);
        let (fast_x, _) = compute_cursor_velocity(1.0, 0.0, 0.15, 1000.0);
        assert!(slow_x > 0.0);
        assert!(mid_x > slow_x);
        assert!(fast_x > mid_x);
        assert!((fast_x - 1000.0).abs() < 1e-6);
    }

    #[test]
    fn scroll_velocity_respects_deadzone() {
        let (sx, sy) = compute_scroll_velocity(0.1, -0.1, 0.18, 10.0);
        assert_eq!(sx, 0.0);
        assert_eq!(sy, 0.0);
        let (_, down) = compute_scroll_velocity(0.0, 1.0, 0.18, 10.0);
        assert!((down - 10.0).abs() < 1e-6);
    }

    #[test]
    fn decoupled_button_codes_are_distinct() {
        assert_eq!(BTN_LEFT, 0x110);
        assert_eq!(BTN_RIGHT, 0x111);
        assert_eq!(KEY_ESC, 1);
        assert_eq!(KEY_LEFTALT, 56);
        assert_eq!(KEY_LEFT, 105);
        assert_eq!(KEY_BACK, 158);
        assert_ne!(BTN_LEFT, BTN_RIGHT);
        assert_ne!(BTN_LEFT, KEY_ESC);
        assert_ne!(BTN_RIGHT, KEY_ESC);
        assert_ne!(BTN_RIGHT, KEY_BACK);
        let ctrl = VirtualPointerController::new();
        assert!(!ctrl.is_left_held());
        assert!(!ctrl.is_back_held());
        assert!(!ctrl.is_right_held());
    }

    #[test]
    fn back_state_machine_short_vs_long_no_double_fire() {
        let t0 = Instant::now();
        let mut bs = BackButtonState::default();

        // Browser / AltLeft: short press -> Alt+Left
        bs.on_press(t0);
        assert!(bs.next_deadline().is_some());
        assert_eq!(
            bs.poll_long_press(BackStrategy::AltLeft, t0 + Duration::from_millis(200)),
            BackAction::None
        );
        assert_eq!(bs.on_release(BackStrategy::AltLeft), BackAction::SentAltLeft);

        // Browser / AltLeft: long press -> Escape, release does not fire again
        bs.on_press(t0);
        assert_eq!(
            bs.poll_long_press(BackStrategy::AltLeft, t0 + B_LONG_PRESS_THRESHOLD),
            BackAction::SentEscape
        );
        assert_eq!(bs.on_release(BackStrategy::AltLeft), BackAction::None);

        // Xf86Back: short press -> XF86Back, long press -> Escape
        bs.on_press(t0);
        assert_eq!(bs.on_release(BackStrategy::Xf86Back), BackAction::SentXf86Back);

        // General app / Escape: short press -> Escape, long press NEVER opens power/system menu
        bs.on_press(t0);
        assert_eq!(bs.on_release(BackStrategy::Escape), BackAction::SentEscape);
        bs.on_press(t0);
        assert_eq!(
            bs.poll_long_press(BackStrategy::Escape, t0 + B_LONG_PRESS_THRESHOLD),
            BackAction::None
        );
        assert_eq!(bs.on_release(BackStrategy::Escape), BackAction::None);

        // Reset cancels pending hold cleanly
        bs.on_press(t0);
        bs.reset();
        assert!(!bs.is_held());
        assert_eq!(bs.on_release(BackStrategy::AltLeft), BackAction::None);
    }
}
