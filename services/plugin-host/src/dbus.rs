use crate::manager::{InstallOptions, Manager};
use aetheris_plugin_protocol::EntrypointKind;
use std::path::Path;
use std::sync::Arc;
use zbus::interface;

pub struct PluginDbusService {
    manager: Arc<Manager>,
}

impl PluginDbusService {
    pub fn new(manager: Arc<Manager>) -> Self {
        Self { manager }
    }
}

fn to_json<T: serde::Serialize>(val: &T) -> String {
    serde_json::to_string(val).unwrap_or_else(|e| {
        serde_json::json!({"ok": false, "code": "serialize_error", "message": e.to_string()})
            .to_string()
    })
}

fn err_json(code: &str, message: &str) -> String {
    serde_json::json!({"ok": false, "code": code, "message": message}).to_string()
}

#[interface(name = "io.aetheris.Plugins1")]
impl PluginDbusService {
    fn host_status(&self) -> String {
        to_json(&self.manager.host_status())
    }

    fn list_plugins(&self) -> String {
        to_json(&self.manager.list_entries())
    }

    fn entrypoints(&self, kind: &str) -> String {
        let filter = if kind.trim().is_empty() {
            None
        } else {
            serde_json::from_str::<EntrypointKind>(&format!("\"{}\"", kind.trim())).ok()
        };
        to_json(&self.manager.entrypoints(filter))
    }

    fn preflight(&self, source: &str) -> String {
        match self.manager.preflight(Path::new(source)) {
            Ok(report) => to_json(&report),
            Err(err) => to_json(&err),
        }
    }

    fn install(&self, source: &str, approve: bool, enable: bool, preserve_config: bool) -> String {
        let mut noop = |_: &str, _: u8, _: &str| {};
        match self.manager.install_with_progress(
            Path::new(source),
            InstallOptions {
                approve,
                enable,
                preserve_config,
            },
            &mut noop,
        ) {
            Ok(res) => to_json(&res),
            Err(err) => to_json(&err),
        }
    }

    async fn uninstall(&self, id: &str, purge_data: bool, cascade_disable: bool) -> String {
        match self.manager.uninstall(id, purge_data, cascade_disable) {
            Ok(res) => {
                if res.ok {
                    for dep_id in &res.disabled_dependents {
                        let _ = self.manager.stop(dep_id).await;
                    }
                    let _ = self.manager.stop(id).await;
                }
                to_json(&res)
            }
            Err(err) => to_json(&err),
        }
    }

    async fn set_enabled(&self, id: &str, enabled: bool, cascade: bool) -> String {
        match self.manager.set_enabled(id, enabled, cascade) {
            Ok(entry) => {
                if !enabled {
                    let _ = self.manager.stop(id).await;
                } else {
                    self.manager.reconcile_sessions().await;
                }
                to_json(&serde_json::json!({"ok": true, "plugin": entry}))
            }
            Err(err) => to_json(&err),
        }
    }

    async fn quarantine(&self, id: &str) -> String {
        match self.manager.quarantine(id) {
            Ok(entry) => {
                let _ = self.manager.stop(id).await;
                to_json(&serde_json::json!({"ok": true, "plugin": entry}))
            }
            Err(err) => to_json(&err),
        }
    }

    async fn disable_errored(&self) -> String {
        match self.manager.disable_all_errored() {
            Ok(ids) => {
                for id in &ids {
                    let _ = self.manager.stop(id).await;
                }
                to_json(&serde_json::json!({"ok": true, "disabled": ids}))
            }
            Err(err) => to_json(&err),
        }
    }

    async fn set_safe_mode(&self, enabled: bool) -> String {
        match self.manager.set_safe_mode(enabled) {
            Ok(status) => {
                self.manager.reconcile_sessions().await;
                to_json(&serde_json::json!({"ok": true, "status": status}))
            }
            Err(err) => to_json(&err),
        }
    }

    fn get_settings(&self, id: &str) -> String {
        match self.manager.get_settings(id) {
            Ok(view) => to_json(&serde_json::json!({"ok": true, "settings": view})),
            Err(err) => to_json(&err),
        }
    }

    fn set_config(&self, id: &str, patch_json: &str) -> String {
        let Ok(patch) = serde_json::from_str::<serde_json::Map<String, serde_json::Value>>(patch_json)
        else {
            return err_json("invalid_json", "patch_json must be a JSON object");
        };
        match self.manager.set_config(id, &patch) {
            Ok(view) => to_json(&serde_json::json!({"ok": true, "settings": view})),
            Err(err) => to_json(&err),
        }
    }

    fn reset_config(&self, id: &str) -> String {
        match self.manager.reset_config(id) {
            Ok(view) => to_json(&serde_json::json!({"ok": true, "settings": view})),
            Err(err) => to_json(&err),
        }
    }

    fn browse_fs(&self, path: &str) -> String {
        let req = if path.trim().is_empty() {
            None
        } else {
            Some(Path::new(path))
        };
        to_json(&self.manager.browse_fs(req))
    }

    async fn invoke(&self, id: &str, action: &str, payload_json: &str) -> String {
        let payload = if payload_json.trim().is_empty() {
            "{}"
        } else {
            payload_json
        };
        to_json(&self.manager.invoke_oneshot(id, action, payload).await)
    }
}

pub async fn serve_dbus(manager: Arc<Manager>) -> Result<zbus::Connection, zbus::Error> {
    zbus::connection::Builder::session()
        .name("io.aetheris.Plugins1")
        .serve_at("/io/aetheris/Plugins1", PluginDbusService::new(manager))
        .build()
        .await
}
