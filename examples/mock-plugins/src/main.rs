use aetheris_plugin_protocol::{LogLevel, Notification};
use aetheris_plugin_sdk::Plugin;
use serde_json::{Value, json};
use std::path::PathBuf;

/// Multi-behavior pure Rust mock plugin binary used by tests and local verification.
/// Never installed or enabled by default in system packages.
#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let mut args = std::env::args().skip(1);
    let mut socket: Option<String> = None;
    let mut plugin_id: Option<String> = None;
    let mut action: Option<String> = None;
    let mut payload_raw: Option<String> = None;
    let mut mode: Option<String> = None;

    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--host-socket" => socket = args.next(),
            "--plugin-id" => plugin_id = args.next(),
            "--action" => action = args.next(),
            "--payload" => payload_raw = args.next(),
            "--state-dir" => {
                let _ = args.next();
            }
            other if !other.starts_with("--") && mode.is_none() => mode = Some(other.to_string()),
            _ => {}
        }
    }

    let id = plugin_id
        .or_else(|| std::env::var("AETHERIS_PLUGIN_ID").ok())
        .unwrap_or_else(|| "mock-modern".into());
    let mode = mode.unwrap_or_else(|| id.clone());

    if let Some(act) = action {
        return run_oneshot(&id, &mode, &act, payload_raw.as_deref().unwrap_or("{}"));
    }

    let socket = socket
        .or_else(|| std::env::var("AETHERIS_PLUGIN_SOCKET").ok())
        .ok_or("--host-socket or --action required")?;

    match mode.as_str() {
        m if m == "observer" || m.contains("observer") => run_observer(&socket, &id).await,
        m if m == "denied" || m.contains("denied") => run_denied(&socket, &id).await,
        m if m.contains("legacy") || m.contains("v1") => run_legacy_v1(&socket, &id).await,
        m if m.contains("crash") => std::process::exit(42),
        _ => run_modern_v2(&socket, &id).await,
    }
}

fn run_oneshot(
    id: &str,
    mode: &str,
    action: &str,
    payload_raw: &str,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let payload: Value = serde_json::from_str(payload_raw).unwrap_or_else(|_| json!({}));
    match mode {
        "crash" | "mock-crasher" => {
            if action == "hang" {
                std::thread::sleep(std::time::Duration::from_secs(10));
            }
            eprintln!("simulated plugin crash in {id}");
            std::process::exit(23);
        }
        "legacy" | "mock-legacy" => {
            if action == "use_v2" {
                println!(
                    "{}",
                    json!({
                        "ok": false,
                        "code": "api_feature_gated",
                        "message": "legacy v1 plugin cannot invoke v2 feature"
                    })
                );
            } else {
                println!(
                    "{}",
                    json!({
                        "ok": true,
                        "plugin_id": id,
                        "mode": "legacy_v1",
                        "action": action,
                        "payload": payload
                    })
                );
            }
        }
        _ => {
            println!(
                "{}",
                json!({
                    "ok": true,
                    "plugin_id": id,
                    "mode": "modern_v2",
                    "action": action,
                    "payload": payload
                })
            );
        }
    }
    Ok(())
}

fn env_version(fallback: &str) -> String {
    std::env::var("AETHERIS_PLUGIN_VERSION")
        .ok()
        .filter(|v| !v.trim().is_empty())
        .unwrap_or_else(|| fallback.into())
}

fn env_u32(name: &str, fallback: u32) -> u32 {
    std::env::var(name)
        .ok()
        .and_then(|v| v.parse::<u32>().ok())
        .unwrap_or(fallback)
}

async fn run_modern_v2(
    socket: &str,
    id: &str,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let version = env_version("2.0.0");
    let min_api = env_u32("AETHERIS_PLUGIN_MIN_API", 2);
    let target_api = env_u32("AETHERIS_PLUGIN_TARGET_API", 2);
    let mut plugin = Plugin::connect_with_api(
        socket,
        id,
        &version,
        min_api,
        target_api,
        vec!["mock.modern.v2".into()],
    )
    .await?;
    let cfg = plugin.config().await?;
    let v2_res = if plugin.host_info().effective_api_version >= 2 {
        plugin
            .call_v2_feature("host.v2.metrics", json!({"probe": "v2"}))
            .await?
    } else {
        json!({"skipped": true, "effective_api": plugin.host_info().effective_api_version})
    };
    plugin
        .set_state(toml::Value::Table(
            [
                ("api".to_owned(), toml::Value::Integer(2)),
                ("config_seen".to_owned(), cfg),
            ]
            .into_iter()
            .collect(),
        ))
        .await?;
    plugin
        .log(LogLevel::Info, format!("modern v2 ready: {v2_res}"))
        .await?;
    plugin.subscribe(vec!["mock.v2.ping".into()]).await?;
    while let Some(event) = plugin.next_notification().await? {
        match event {
            Notification::Stopping { .. } => break,
            Notification::Event { topic, payload } if topic == "mock.v2.ping" => {
                plugin
                    .publish("mock.v2.pong".into(), json!({"v2": v2_res, "echo": payload}))
                    .await?;
            }
            _ => {}
        }
    }
    Ok(())
}

async fn run_legacy_v1(
    socket: &str,
    id: &str,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let version = env_version("1.0.0");
    let min_api = env_u32("AETHERIS_PLUGIN_MIN_API", 1);
    let target_api = env_u32("AETHERIS_PLUGIN_TARGET_API", 1);
    let mut plugin = Plugin::connect_with_api(
        socket,
        id,
        &version,
        min_api,
        target_api,
        vec!["mock.legacy.v1".into()],
    )
    .await?;
    let gated = plugin
        .call_v2_feature("host.v2.metrics", json!({}))
        .await
        .err()
        .map(|e| e.to_string())
        .unwrap_or_default();
    let cfg = plugin.config().await?;
    plugin
        .set_state(toml::Value::Table(
            [
                ("api".to_owned(), toml::Value::Integer(1)),
                ("gated_error".to_owned(), toml::Value::String(gated)),
                ("config_seen".to_owned(), cfg),
            ]
            .into_iter()
            .collect(),
        ))
        .await?;
    plugin
        .log(
            LogLevel::Info,
            format!("legacy v1 running (compat={})", plugin.host_info().compatibility),
        )
        .await?;
    while let Some(event) = plugin.next_notification().await? {
        if matches!(event, Notification::Stopping { .. }) {
            break;
        }
    }
    Ok(())
}

async fn run_observer(
    socket: &str,
    id: &str,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let marker = PathBuf::from(
        std::env::var("AETHERIS_TEST_MARKER").unwrap_or_else(|_| "/tmp/aetheris-observer.json".into()),
    );
    let version = env_version("1.0.0");
    let mut plugin = Plugin::connect_with_api(
        socket,
        id,
        &version,
        1,
        2,
        vec!["test.observer".into()],
    )
    .await?;
    plugin
        .subscribe(vec!["shell.test.response".into()])
        .await?;
    for _ in 0..100 {
        plugin
            .publish(
                "shell.test.request".into(),
                json!({"from": "rust-observer"}),
            )
            .await?;
        if let Ok(Some(Notification::Event { topic, payload })) =
            tokio::time::timeout(std::time::Duration::from_millis(100), plugin.next_notification())
                .await?
            && topic == "shell.test.response"
        {
            std::fs::write(&marker, serde_json::to_string(&payload)?)?;
            break;
        }
    }
    while let Some(event) = plugin.next_notification().await? {
        if matches!(event, Notification::Stopping { .. }) {
            break;
        }
    }
    Ok(())
}

async fn run_denied(
    socket: &str,
    id: &str,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let marker = PathBuf::from(
        std::env::var("AETHERIS_TEST_MARKER").unwrap_or_else(|_| "/tmp/aetheris-denied.json".into()),
    );
    let version = env_version("1.0.0");
    let mut plugin = Plugin::connect_with_api(socket, id, &version, 1, 2, vec![]).await?;
    let err_json = match plugin.state().await {
        Err(aetheris_plugin_protocol::Error::Remote { code, message, .. }) => {
            json!({"code": code, "message": message})
        }
        other => json!({"unexpected": format!("{other:?}")}),
    };
    std::fs::write(&marker, serde_json::to_string(&err_json)?)?;
    while let Some(event) = plugin.next_notification().await? {
        if matches!(event, Notification::Stopping { .. }) {
            break;
        }
    }
    Ok(())
}
