use std::io;

/// Stable errors returned at library boundaries; secrets are never included.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("I/O error while reading {path}: {source}")]
    Io { path: String, source: io::Error },
    #[error("invalid {datum}: {message}")]
    Parse {
        datum: &'static str,
        message: String,
    },
    #[error("required datum missing: {0}")]
    Missing(&'static str),
    #[error("invalid configuration: {0}")]
    Config(String),
    #[error("system time predates the Unix epoch")]
    Time,
    #[error("system call failed: {0}")]
    System(#[from] io::Error),
    #[error("D-Bus error: {0}")]
    Bus(#[from] zbus::Error),
}

impl Error {
    pub fn code(&self) -> &'static str {
        match self {
            Self::Io { .. } => "io_error",
            Self::Parse { .. } => "parse_error",
            Self::Missing(_) => "missing_datum",
            Self::Config(_) => "invalid_config",
            Self::Time => "time_error",
            Self::System(_) => "system_error",
            Self::Bus(_) => "dbus_error",
        }
    }
}

pub type Result<T> = std::result::Result<T, Error>;
