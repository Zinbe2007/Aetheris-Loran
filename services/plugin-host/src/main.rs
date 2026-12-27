use aetheris_plugin_host::archive::pack_directory;
use aetheris_plugin_host::config::*;
use aetheris_plugin_host::dbus;
use aetheris_plugin_host::manager::{InstallOptions, Manager};
use aetheris_plugin_protocol::EntrypointKind;
use std::path::{Path, PathBuf};
use std::sync::Arc;

const HELP: &str = concat!("Aetheris plugin host ", env!("CARGO_PKG_VERSION"), "\n\
  aetheris-plugin-host run [--config PATH]\n\
  aetheris-plugin-host info [--config PATH]\n\
  aetheris-plugin-host host-status [--json] [--config PATH]\n\
  aetheris-plugin-host list [--json] [--config PATH]\n\
  aetheris-plugin-host entrypoints [--kind KIND] [--json] [--config PATH]\n\
  aetheris-plugin-host preflight SOURCE [--json] [--config PATH]\n\
  aetheris-plugin-host install SOURCE [--approve] [--enable] [--no-preserve-config] [--progress] [--json] [--config PATH]\n\
  aetheris-plugin-host uninstall ID [--purge] [--cascade] [--json] [--config PATH]\n\
  aetheris-plugin-host approve ID [--config PATH]\n\
  aetheris-plugin-host enable|disable ID [--cascade] [--json] [--config PATH]\n\
  aetheris-plugin-host quarantine ID [--json] [--config PATH]\n\
  aetheris-plugin-host disable-errored [--json] [--config PATH]\n\
  aetheris-plugin-host safe-mode [on|off] [--json] [--config PATH]\n\
  aetheris-plugin-host settings ID [--json] [--config PATH]\n\
  aetheris-plugin-host set-config ID --json VALUE [--config PATH]\n\
  aetheris-plugin-host reset-config ID [--json] [--config PATH]\n\
  aetheris-plugin-host configure ID --toml VALUE [--config PATH]\n\
  aetheris-plugin-host browse-fs [PATH] [--json] [--config PATH]\n\
  aetheris-plugin-host pack SOURCE OUT.aethplug [--json] [--config PATH]\n\
  aetheris-plugin-host invoke ID ACTION [--json PAYLOAD] [--config PATH]\n\
  aetheris-plugin-host catalog [--config PATH]\n");

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;

#[tokio::main]
async fn main() {
    if let Err(error) = run().await {
        eprintln!("error: {error}");
        std::process::exit(1);
    }
}

async fn run() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let command = args.first().map(String::as_str).unwrap_or("help");
    let json_mode = args.iter().any(|a| a == "--json");
    let config_path = option(&args, "--config")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            let user = PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
                .join(".config/aetheris/aetheris.toml");
            if user.exists() {
                user
            } else {
                PathBuf::from("/etc/aetheris/aetheris.toml")
            }
        });
    let config = Config::load(&config_path)?;
    config.validate()?;
    let manager = Arc::new(Manager::new(config.clone()));

    match command {
        "help" | "--help" | "-h" => print!("{HELP}"),
        "info" => println!("{}", serde_json::to_string_pretty(&protocol_info())?),
        "host-status" => {
            println!("{}", serde_json::to_string_pretty(&manager.host_status())?);
        }
        "catalog" => {
            let plugins = match &config.catalog_file {
                Some(path) if path.exists() => {
                    serde_json::from_str::<serde_json::Value>(&std::fs::read_to_string(path)?)?
                }
                _ => serde_json::json!({
                    "api_version": aetheris_plugin_protocol::HOST_API_VERSION,
                    "plugins": []
                }),
            };
            println!("{}", serde_json::to_string_pretty(&plugins)?);
        }
        "list" => {
            let entries = manager.list_entries();
            if json_mode {
                println!("{}", serde_json::to_string_pretty(&entries)?);
            } else {
                for entry in entries {
                    println!("{}", serde_json::to_string(&entry)?);
                }
            }
        }
        "entrypoints" => {
            let filter = option(&args, "--kind")
                .and_then(|k| serde_json::from_str::<EntrypointKind>(&format!("\"{k}\"")).ok());
            println!(
                "{}",
                serde_json::to_string_pretty(&manager.entrypoints(filter))?
            );
        }
        "preflight" => {
            let source = Path::new(positional(&args, 1)?);
            match manager.preflight(source) {
                Ok(report) => println!("{}", serde_json::to_string_pretty(&report)?),
                Err(err) if json_mode => {
                    println!(
                        "{}",
                        serde_json::to_string_pretty(&serde_json::json!({
                            "ok": false,
                            "code": err.code,
                            "message": err.message,
                            "issues": [{"code": err.code, "plugin_id": "", "message": err.message}]
                        }))?
                    );
                }
                Err(err) => return Err(err.into()),
            }
        }
        "install" => {
            let source = Path::new(positional(&args, 1)?);
            let progress_mode = args.iter().any(|a| a == "--progress");
            let opts = InstallOptions {
                approve: args.iter().any(|a| a == "--approve"),
                enable: args.iter().any(|a| a == "--enable"),
                preserve_config: !args.iter().any(|a| a == "--no-preserve-config"),
            };
            let mut on_progress = |stage: &str, percent: u8, message: &str| {
                if progress_mode {
                    println!(
                        "{}",
                        serde_json::json!({
                            "type": "progress",
                            "stage": stage,
                            "percent": percent,
                            "message": message
                        })
                    );
                }
            };
            match manager.install_with_progress(source, opts, &mut on_progress) {
                Ok(res) => {
                    if json_mode || progress_mode {
                        println!("{}", serde_json::to_string(&res)?);
                    } else {
                        println!(
                            "installed {} {} (approved={}, enabled={})",
                            res.id, res.version, res.approved, res.enabled
                        );
                    }
                }
                Err(err) if json_mode || progress_mode => {
                    println!(
                        "{}",
                        serde_json::to_string(&serde_json::json!({
                            "ok": false,
                            "code": err.code,
                            "message": err.message,
                            "issues": err.issues
                        }))?
                    );
                    if !progress_mode {
                        return Err(err.into());
                    }
                }
                Err(err) => return Err(err.into()),
            }
        }
        "uninstall" => {
            let id = positional(&args, 1)?;
            let purge = args.iter().any(|a| a == "--purge");
            let cascade = args.iter().any(|a| a == "--cascade");
            match manager.uninstall(id, purge, cascade) {
                Ok(res) => {
                    if res.ok {
                        for dep_id in &res.disabled_dependents {
                            manager.terminate_recorded_pid(dep_id);
                        }
                        manager.terminate_recorded_pid(id);
                    }
                    if json_mode {
                        println!("{}", serde_json::to_string_pretty(&res)?);
                    } else {
                        println!("{}", res.message);
                    }
                    if !res.ok && !json_mode {
                        return Err(res.message.into());
                    }
                }
                Err(err) if json_mode => {
                    println!(
                        "{}",
                        serde_json::to_string(&serde_json::json!({
                            "ok": false,
                            "code": err.code,
                            "message": err.message
                        }))?
                    );
                }
                Err(err) => return Err(err.into()),
            }
        }
        "approve" => {
            let id = positional(&args, 1)?;
            let mut state = read_state(&config, id);
            state.granted = read_manifest(&config.install_dir(id))?.permissions;
            state.approved = true;
            write_state(&config, id, &state)?;
            println!("approved {id}: {:?}", state.granted);
        }
        "enable" | "disable" => {
            let id = positional(&args, 1)?;
            let cascade = args.iter().any(|a| a == "--cascade");
            match manager.set_enabled(id, command == "enable", cascade) {
                Ok(entry) => {
                    if !entry.enabled {
                        manager.terminate_recorded_pid(id);
                    }
                    if json_mode {
                        println!(
                            "{}",
                            serde_json::to_string(&serde_json::json!({
                                "ok": true,
                                "plugin": entry
                            }))?
                        );
                    } else {
                        println!(
                            "{} {id}",
                            if entry.enabled { "enabled" } else { "disabled" }
                        );
                    }
                }
                Err(err) if json_mode => {
                    println!(
                        "{}",
                        serde_json::to_string(&serde_json::json!({
                            "ok": false,
                            "code": err.code,
                            "message": err.message,
                            "issues": err.issues
                        }))?
                    );
                }
                Err(err) => return Err(err.into()),
            }
        }
        "quarantine" => {
            let id = positional(&args, 1)?;
            match manager.quarantine(id) {
                Ok(entry) => {
                    manager.terminate_recorded_pid(id);
                    println!(
                        "{}",
                        serde_json::to_string(&serde_json::json!({"ok": true, "plugin": entry}))?
                    );
                }
                Err(err) if json_mode => {
                    println!(
                        "{}",
                        serde_json::to_string(&serde_json::json!({
                            "ok": false,
                            "code": err.code,
                            "message": err.message
                        }))?
                    );
                }
                Err(err) => return Err(err.into()),
            }
        }
        "disable-errored" => {
            let disabled = manager.disable_all_errored()?;
            for id in &disabled {
                manager.terminate_recorded_pid(id);
            }
            println!(
                "{}",
                serde_json::to_string(&serde_json::json!({
                    "ok": true,
                    "disabled": disabled
                }))?
            );
        }
        "safe-mode" => {
            let mode = args.get(1).map(String::as_str);
            let status = match mode {
                Some("on") | Some("true") | Some("1") => manager.set_safe_mode(true)?,
                Some("off") | Some("false") | Some("0") => manager.set_safe_mode(false)?,
                _ => manager.host_status(),
            };
            println!(
                "{}",
                serde_json::to_string(&serde_json::json!({
                    "ok": true,
                    "status": status
                }))?
            );
        }
        "settings" => {
            let id = positional(&args, 1)?;
            match manager.get_settings(id) {
                Ok(view) => println!(
                    "{}",
                    serde_json::to_string_pretty(&serde_json::json!({
                        "ok": true,
                        "settings": view
                    }))?
                ),
                Err(err) if json_mode => {
                    println!(
                        "{}",
                        serde_json::to_string(&serde_json::json!({
                            "ok": false,
                            "code": err.code,
                            "message": err.message
                        }))?
                    );
                }
                Err(err) => return Err(err.into()),
            }
        }
        "set-config" => {
            let id = positional(&args, 1)?;
            let raw = option(&args, "--json").ok_or("--json PAYLOAD is required")?;
            let patch: serde_json::Map<String, serde_json::Value> = serde_json::from_str(raw)?;
            match manager.set_config(id, &patch) {
                Ok(view) => println!(
                    "{}",
                    serde_json::to_string(&serde_json::json!({
                        "ok": true,
                        "settings": view
                    }))?
                ),
                Err(err) => {
                    println!(
                        "{}",
                        serde_json::to_string(&serde_json::json!({
                            "ok": false,
                            "code": err.code,
                            "message": err.message
                        }))?
                    );
                }
            }
        }
        "reset-config" => {
            let id = positional(&args, 1)?;
            match manager.reset_config(id) {
                Ok(view) => println!(
                    "{}",
                    serde_json::to_string(&serde_json::json!({
                        "ok": true,
                        "settings": view
                    }))?
                ),
                Err(err) => {
                    println!(
                        "{}",
                        serde_json::to_string(&serde_json::json!({
                            "ok": false,
                            "code": err.code,
                            "message": err.message
                        }))?
                    );
                }
            }
        }
        "configure" => {
            let id = positional(&args, 1)?;
            let value = option(&args, "--toml").ok_or("--toml is required")?;
            let mut state = read_state(&config, id);
            state.config = toml::from_str(value)?;
            write_state(&config, id, &state)?;
            println!("configured {id}");
        }
        "browse-fs" => {
            let path = positional(&args, 1).ok().map(PathBuf::from);
            println!(
                "{}",
                serde_json::to_string(&manager.browse_fs(path.as_deref()))?
            );
        }
        "pack" => {
            let source = Path::new(positional(&args, 1)?);
            let out = Path::new(positional(&args, 2)?);
            let sha = pack_directory(source, out)?;
            if json_mode {
                println!(
                    "{}",
                    serde_json::to_string(&serde_json::json!({
                        "ok": true,
                        "output": out.display().to_string(),
                        "sha256": sha
                    }))?
                );
            } else {
                println!("packed {} (sha256={sha})", out.display());
            }
        }
        "invoke" => {
            let id = positional(&args, 1)?;
            let action = positional(&args, 2)?;
            let payload = option(&args, "--json").unwrap_or("{}");
            let _: serde_json::Value = serde_json::from_str(payload)?;
            let result = manager.invoke_oneshot(id, action, payload).await;
            println!("{}", serde_json::to_string(&result)?);
        }
        "run" => {
            std::fs::create_dir_all(&config.directory)?;
            let _dbus_conn = match dbus::serve_dbus(manager.clone()).await {
                Ok(conn) => Some(conn),
                Err(err) => {
                    eprintln!("dbus session registration skipped: {err}");
                    None
                }
            };
            let supervisor = {
                let m = manager.clone();
                tokio::spawn(m.supervise())
            };
            let server = {
                let m = manager.clone();
                tokio::spawn(m.serve())
            };
            #[cfg(unix)]
            let mut sigterm =
                tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
            #[cfg(unix)]
            tokio::select! {
                result = server => { result??; }
                _ = tokio::signal::ctrl_c() => {}
                _ = sigterm.recv() => {}
            }
            #[cfg(not(unix))]
            tokio::select! {
                result = server => { result??; }
                _ = tokio::signal::ctrl_c() => {}
            }
            supervisor.abort();
            manager.shutdown().await;
        }
        _ => print!("{HELP}"),
    }
    Ok(())
}

fn option<'a>(args: &'a [String], name: &str) -> Option<&'a str> {
    args.windows(2)
        .find(|w| w[0] == name)
        .map(|w| w[1].as_str())
}

fn positional(args: &[String], index: usize) -> Result<&str> {
    args.iter()
        .filter(|a| !a.starts_with("--"))
        .nth(index)
        .map(String::as_str)
        .ok_or_else(|| format!("missing argument {index}").into())
}
