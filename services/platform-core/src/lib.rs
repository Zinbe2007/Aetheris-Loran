//! Framework-agnostic pure Rust platform primitives for Aetheris.
//! Contains zero Qt/QML dependencies so a future Rust frontend can reuse it directly.

pub mod audio;
pub mod fs_access;
pub mod hotplug;
pub mod input;
pub mod input_config;
pub mod input_profile;
pub mod media_probe;
pub mod network;
pub mod power;
pub mod process_tracker;
pub mod system_state;
pub mod virtual_pointer;
