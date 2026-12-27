use std::{path::PathBuf, sync::Arc};

use serde_json::json;
use zbus::{connection, fdo, interface};

use crate::{Config, collect};

pub const BUS_NAME: &str = "io.aetheris.SystemInfo1";
pub const OBJECT_PATH: &str = "/io/aetheris/SystemInfo1";

#[derive(Clone)]
pub struct SystemInfo {
    config: Arc<Config>,
    identity: Arc<str>,
}

impl SystemInfo {
    pub fn new(config: Arc<Config>) -> Self {
        Self {
            config,
            identity: json!({
                "schema_version": 1,
                "service": "aetheris-system-info",
                "version": env!("CARGO_PKG_VERSION"),
                "build_timestamp": include_str!(concat!(env!("OUT_DIR"), "/build_timestamp")),
                "pid": std::process::id(),
                "sample_cpu_supported": true,
                "write_methods_supported": false,
            })
            .to_string()
            .into(),
        }
    }
}

#[interface(name = "io.aetheris.SystemInfo1")]
impl SystemInfo {
    async fn get_snapshot(&self, sample_cpu: bool) -> fdo::Result<String> {
        let window = self.config.cpu_sample_window_ms;
        let snapshot = tokio::task::spawn_blocking(move || collect(sample_cpu, window))
            .await
            .map_err(|error| failed("collection_task_error", &error))?
            .map_err(|error| failed(error.code(), &error))?;
        serde_json::to_string(&snapshot).map_err(|error| failed("serialization_error", &error))
    }

    async fn get_identity(&self) -> fdo::Result<String> {
        Ok(self.identity.to_string())
    }

    async fn get_power_capability(&self) -> fdo::Result<String> {
        let cap = tokio::task::spawn_blocking(aetheris_platform_core::power::probe_power_capability)
            .await
            .map_err(|error| failed("power_probe_error", &error))?;
        serde_json::to_string(&cap).map_err(|error| failed("serialization_error", &error))
    }

    async fn get_system_probe(&self, gl_renderer: &str) -> fdo::Result<String> {
        let renderer = gl_renderer.to_owned();
        let probe = tokio::task::spawn_blocking(move || {
            aetheris_platform_core::system_state::probe_system(&renderer)
        })
        .await
        .map_err(|error| failed("system_probe_error", &error))?;
        serde_json::to_string(&probe).map_err(|error| failed("serialization_error", &error))
    }
}

fn failed(code: &str, error: &impl std::fmt::Display) -> fdo::Error {
    fdo::Error::Failed(format!("{code}: {error}"))
}

pub async fn run(
    config_path: Option<&PathBuf>,
    address_override: Option<&str>,
) -> crate::Result<()> {
    let config = Arc::new(Config::load(config_path)?);
    let builder = match address_override {
        Some(address) => connection::Builder::address(address),
        None => connection::Builder::system(),
    }
    .name(BUS_NAME)
    .serve_at(OBJECT_PATH, SystemInfo::new(config));
    let connection = builder.build().await?;
    tracing::info!(service = BUS_NAME, pid = std::process::id(), "ready");
    shutdown().await?;
    connection.release_name(BUS_NAME).await?;
    connection.close().await?;
    tracing::info!("stopped cleanly");
    Ok(())
}

async fn shutdown() -> std::io::Result<()> {
    let mut terminate = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    tokio::select! {
        result = tokio::signal::ctrl_c() => result,
        Some(()) = terminate.recv() => Ok(()),
    }
}
