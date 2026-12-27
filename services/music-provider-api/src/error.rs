//! Stable versioned contract and error model for Aetheris music providers.
use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Version of the music provider IPC and trait contract.
/// Aligned with `aetheris-plugin-protocol` API version 1.
pub const MUSIC_PROVIDER_API_VERSION: u32 = 1;

/// D-Bus interface name reserved for music provider plugins.
pub const MUSIC_PROVIDER_DBUS_INTERFACE: &str = "io.aetheris.MusicProvider1";

/// Plugin host pub/sub topics for music provider communication.
pub const TOPIC_MUSIC_REQUEST: &str = "music.provider.request";
pub const TOPIC_MUSIC_RESPONSE: &str = "music.provider.response";
pub const TOPIC_MUSIC_PLAYBACK_EVENT: &str = "music.playback.event";
pub const TOPIC_MUSIC_PROVIDER_STATUS: &str = "music.provider.status";

/// Capability identifiers declared in a plugin manifest.
pub const CAP_LOCAL_LIBRARY: &str = "music.local";
pub const CAP_SEARCH: &str = "music.search";
pub const CAP_BROWSE: &str = "music.browse";
pub const CAP_STREAM: &str = "music.stream";
pub const CAP_ARTWORK: &str = "music.artwork";
pub const CAP_LYRICS: &str = "music.lyrics";
pub const CAP_AUTH: &str = "music.auth";
pub const CAP_WEBDAV: &str = "music.webdav";
pub const CAP_METADATA: &str = "music.metadata";

/// Default per-call timeout when communicating with an external plugin provider.
pub const DEFAULT_PROVIDER_TIMEOUT_MS: u64 = 5_000;

/// Error codes returned across the IPC boundary and trait surface.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    Unavailable,
    Timeout,
    NotFound,
    PermissionDenied,
    AuthRequired,
    InvalidRequest,
    IncompatibleVersion,
    UnsupportedCapability,
    IoError,
    CorruptMedia,
    NetworkError,
    PluginCrashed,
    Internal,
}

/// Structured error returned by any music data source or plugin bridge.
#[derive(Debug, Clone, Error, Serialize, Deserialize)]
#[error("{code:?}: {message}")]
pub struct MusicProviderError {
    pub code: ErrorCode,
    pub message: String,
    pub retryable: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub provider_id: Option<String>,
}

impl MusicProviderError {
    pub fn new(code: ErrorCode, message: impl Into<String>, retryable: bool) -> Self {
        Self {
            code,
            message: message.into(),
            retryable,
            provider_id: None,
        }
    }

    pub fn with_provider(mut self, provider_id: impl Into<String>) -> Self {
        self.provider_id = Some(provider_id.into());
        self
    }

    pub fn unavailable(message: impl Into<String>) -> Self {
        Self::new(ErrorCode::Unavailable, message, true)
    }

    pub fn timeout(provider_id: &str, timeout_ms: u64) -> Self {
        Self::new(
            ErrorCode::Timeout,
            format!("provider '{provider_id}' timed out after {timeout_ms}ms"),
            true,
        )
        .with_provider(provider_id)
    }

    pub fn not_found(message: impl Into<String>) -> Self {
        Self::new(ErrorCode::NotFound, message, false)
    }

    pub fn unsupported(capability: &str) -> Self {
        Self::new(
            ErrorCode::UnsupportedCapability,
            format!("capability '{capability}' is not supported by this provider"),
            false,
        )
    }

    pub fn invalid_request(message: impl Into<String>) -> Self {
        Self::new(ErrorCode::InvalidRequest, message, false)
    }

    pub fn incompatible_version(found: u32) -> Self {
        Self::new(
            ErrorCode::IncompatibleVersion,
            format!(
                "music provider API version {found} is incompatible with shell version {MUSIC_PROVIDER_API_VERSION}"
            ),
            false,
        )
    }

    pub fn plugin_crashed(provider_id: &str, message: impl Into<String>) -> Self {
        Self::new(ErrorCode::PluginCrashed, message, true).with_provider(provider_id)
    }

    /// Convert to the shared `aetheris-plugin-protocol` error body.
    pub fn to_protocol_error(&self) -> aetheris_plugin_protocol::ErrorBody {
        aetheris_plugin_protocol::ErrorBody {
            code: format!("{:?}", self.code).to_lowercase(),
            message: self.message.clone(),
            retryable: self.retryable,
        }
    }
}

pub type ProviderResult<T> = std::result::Result<T, MusicProviderError>;
