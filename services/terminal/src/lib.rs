//! Pure Rust PTY + VT100/ANSI terminal backend for Aetheris.
//! Zero Qt/QML/qrc dependencies; communicates via newline-delimited JSON.

pub mod pty;
pub mod vt;
