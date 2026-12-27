//! Plugin-side pure Rust SDK. The host owns the socket; plugins never listen or expose a port.
use aetheris_plugin_protocol::{
    Frame, HOST_API_VERSION, Id, LogLevel, Notification, Request, Response, Result,
};
use serde_json::Value;
use std::collections::VecDeque;
use std::path::Path;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, BufWriter};
use tokio::net::UnixStream;

#[derive(Debug, Clone)]
pub struct HostCompatibilityInfo {
    pub effective_api_version: u32,
    pub host_api_version: u32,
    pub min_supported_api_version: u32,
    pub compatibility: String,
}

pub struct Plugin {
    reader: BufReader<tokio::net::unix::OwnedReadHalf>,
    writer: BufWriter<tokio::net::unix::OwnedWriteHalf>,
    next_id: Id,
    pending: VecDeque<Notification>,
    host_info: HostCompatibilityInfo,
}

impl Plugin {
    /// Connect using the current `HOST_API_VERSION`.
    pub async fn connect(
        socket: impl AsRef<Path>,
        id: &str,
        version: &str,
        capabilities: Vec<String>,
    ) -> Result<Self> {
        Self::connect_with_api(
            socket,
            id,
            version,
            HOST_API_VERSION,
            HOST_API_VERSION,
            capabilities,
        )
        .await
    }

    /// Connect with explicit `min_api_version` and `target_api_version` (iOS-style negotiation).
    pub async fn connect_with_api(
        socket: impl AsRef<Path>,
        id: &str,
        version: &str,
        min_api_version: u32,
        target_api_version: u32,
        capabilities: Vec<String>,
    ) -> Result<Self> {
        let version = semver::Version::parse(version)
            .map_err(|e| aetheris_plugin_protocol::Error::Protocol(e.to_string()))?;
        let stream = UnixStream::connect(socket).await?;
        let (reader, writer) = stream.into_split();
        let mut plugin = Self {
            reader: BufReader::new(reader),
            writer: BufWriter::new(writer),
            next_id: 1,
            pending: VecDeque::new(),
            host_info: HostCompatibilityInfo {
                effective_api_version: target_api_version,
                host_api_version: HOST_API_VERSION,
                min_supported_api_version: 1,
                compatibility: "compatible".into(),
            },
        };
        let response = plugin
            .call(Request::Initialize {
                plugin: id.into(),
                version,
                api_version: target_api_version,
                min_api_version: Some(min_api_version),
                target_api_version: Some(target_api_version),
            })
            .await?;
        match response {
            Response::Initialize {
                api_version,
                host_api_version,
                min_supported_api_version,
                compatibility,
                ..
            } => {
                plugin.host_info = HostCompatibilityInfo {
                    effective_api_version: api_version,
                    host_api_version,
                    min_supported_api_version,
                    compatibility,
                };
            }
            _ => {
                return Err(aetheris_plugin_protocol::Error::Protocol(
                    "invalid initialize response".into(),
                ));
            }
        }
        plugin.call(Request::Register { capabilities }).await?;
        Ok(plugin)
    }

    pub fn host_info(&self) -> &HostCompatibilityInfo {
        &self.host_info
    }

    pub async fn call(&mut self, request: Request) -> Result<Response> {
        let id = self.next_id;
        self.next_id += 1;
        let json = serde_json::json!({ "id": id, "request": request });
        let line = serde_json::to_string(&json)?;
        if line.len() > 1024 * 1024 {
            return Err(aetheris_plugin_protocol::Error::Protocol(
                "frame too large".into(),
            ));
        }
        self.writer.write_all(line.as_bytes()).await?;
        self.writer.write_all(b"\n").await?;
        self.writer.flush().await?;
        loop {
            let mut line = String::new();
            if self.reader.read_line(&mut line).await? == 0 {
                return Err(aetheris_plugin_protocol::Error::Protocol(
                    "host disconnected".into(),
                ));
            }
            if line.len() > 1024 * 1024 {
                return Err(aetheris_plugin_protocol::Error::Protocol(
                    "frame too large".into(),
                ));
            }
            let value: Value = serde_json::from_str(&line)?;
            if value.get("type").is_some() {
                let notification: Notification = serde_json::from_value(value)?;
                self.pending.push_back(notification);
                continue;
            }
            if value.get("error").is_some() {
                let error: aetheris_plugin_protocol::ErrorBody =
                    serde_json::from_value(value["error"].clone())?;
                return Err(aetheris_plugin_protocol::Error::Remote {
                    code: error.code,
                    message: error.message,
                    retryable: error.retryable,
                });
            }
            if value.get("id").and_then(Value::as_u64) != Some(id) {
                return Err(aetheris_plugin_protocol::Error::Protocol(
                    "response id mismatch".into(),
                ));
            }
            return serde_json::from_value(value["response"].clone()).map_err(Into::into);
        }
    }

    pub async fn config(&mut self) -> Result<toml::Value> {
        match self.call(Request::GetConfig).await? {
            Response::Config { value } => Ok(value),
            _ => Err(invalid()),
        }
    }
    pub async fn state(&mut self) -> Result<toml::Value> {
        match self.call(Request::GetState).await? {
            Response::State { value } => Ok(value),
            _ => Err(invalid()),
        }
    }
    pub async fn set_state(&mut self, value: toml::Value) -> Result<()> {
        self.call(Request::SetState { value }).await.map(|_| ())
    }
    pub async fn subscribe(&mut self, topics: Vec<String>) -> Result<()> {
        self.call(Request::Subscribe { topics }).await.map(|_| ())
    }
    pub async fn unsubscribe(&mut self, topics: Vec<String>) -> Result<()> {
        self.call(Request::Unsubscribe { topics }).await.map(|_| ())
    }
    pub async fn publish(&mut self, topic: String, payload: Value) -> Result<()> {
        self.call(Request::Publish { topic, payload })
            .await
            .map(|_| ())
    }
    pub async fn log(&mut self, level: LogLevel, message: impl Into<String>) -> Result<()> {
        self.call(Request::Log {
            level,
            message: message.into(),
        })
        .await
        .map(|_| ())
    }
    pub async fn ping(&mut self) -> Result<()> {
        self.call(Request::Ping).await.map(|_| ())
    }
    pub async fn call_v2_feature(&mut self, feature: &str, payload: Value) -> Result<Value> {
        match self
            .call(Request::HostFeatureV2 {
                feature: feature.into(),
                payload,
            })
            .await?
        {
            Response::HostFeatureV2 { data, .. } => Ok(data),
            _ => Err(invalid()),
        }
    }
    pub async fn next_notification(&mut self) -> Result<Option<Notification>> {
        if let Some(notification) = self.pending.pop_front() {
            return Ok(Some(notification));
        }
        let mut line = String::new();
        if self.reader.read_line(&mut line).await? == 0 {
            return Ok(None);
        }
        if line.len() > 1024 * 1024 {
            return Err(aetheris_plugin_protocol::Error::Protocol(
                "frame too large".into(),
            ));
        }
        let frame: Frame = serde_json::from_str(&line)?;
        match frame {
            Frame::Notification(n) => Ok(Some(n)),
            _ => Err(invalid()),
        }
    }
    pub async fn shutdown(&mut self) -> Result<()> {
        self.call(Request::Shutdown).await.map(|_| ())
    }
}

fn invalid() -> aetheris_plugin_protocol::Error {
    aetheris_plugin_protocol::Error::Protocol("unexpected response type".into())
}

/// Convenience entry point for plugins with no custom event loop.
pub async fn run<F>(
    socket: impl AsRef<Path>,
    id: &str,
    version: &str,
    capabilities: Vec<String>,
    mut handler: F,
) -> Result<()>
where
    F: FnMut(
        &mut Plugin,
        Notification,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = Result<()>> + Send + '_>>,
{
    let mut plugin = Plugin::connect(socket, id, version, capabilities).await?;
    plugin.log(LogLevel::Info, "plugin started").await?;
    while let Some(event) = plugin.next_notification().await? {
        handler(&mut plugin, event).await?;
    }
    Ok(())
}
