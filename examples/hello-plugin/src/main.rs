use aetheris_plugin_protocol::{LogLevel, Notification};
use aetheris_plugin_sdk::Plugin;
use serde_json::json;

#[tokio::main]
async fn main() -> aetheris_plugin_protocol::Result<()> {
    let mut args = std::env::args().skip(1);
    let mut socket = None;
    let mut id = None;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--host-socket" => socket = args.next(),
            "--plugin-id" => id = args.next(),
            _ => {}
        }
    }
    let socket = socket.ok_or_else(|| {
        aetheris_plugin_protocol::Error::Protocol("--host-socket is required".into())
    })?;
    let id = id.unwrap_or_else(|| "hello-plugin".into());
    let mut plugin = Plugin::connect(
        &socket,
        &id,
        env!("CARGO_PKG_VERSION"),
        vec!["demo.greeting".into()],
    )
    .await?;
    plugin.subscribe(vec!["shell.test.request".into()]).await?;
    plugin.log(LogLevel::Info, "plugin started").await?;
    while let Some(event) = plugin.next_notification().await? {
        match event {
            Notification::Stopping { .. } => break,
            event => handle(&mut plugin, event).await?,
        }
    }
    Ok(())
}

async fn handle(plugin: &mut Plugin, event: Notification) -> aetheris_plugin_protocol::Result<()> {
    if let Notification::Event { topic, payload } = event
        && topic == "shell.test.request"
    {
        let previous = plugin
            .state()
            .await?
            .get("requests")
            .and_then(|v| v.as_integer())
            .unwrap_or(0);
        plugin
            .set_state(toml::Value::Table(
                [("requests".to_owned(), toml::Value::Integer(previous + 1))]
                    .into_iter()
                    .collect(),
            ))
            .await?;
        plugin
            .log(LogLevel::Info, format!("handled request {}", payload))
            .await?;
        plugin
            .publish(
                "shell.test.response".into(),
                json!({"message":"hello from Rust", "received":payload, "requests":previous + 1}),
            )
            .await?;
    }
    Ok(())
}
