use std::{path::PathBuf, process::ExitCode, time::Instant};

use aetheris_system_info::{Config, Error, collect};
use tracing_subscriber::EnvFilter;
use tracing_subscriber::prelude::*;

const USAGE: &str = "aetheris-system-info [OPTIONS] [COMMAND]\n\nCommands:\n  serve             Run the D-Bus service (default)\n  dump              Collect one real snapshot and print JSON\n  validate-config   Validate configuration and exit\n\nOptions:\n  --config PATH       TOML configuration (default: /etc/aetheris/system-info.toml)\n  --bus-address ADDR  Override system bus (testing only)\n  --once              With serve: collect once, then exit without owning a bus name\n  --help              Show this help\n";

#[derive(Debug)]
struct Args {
    command: String,
    config: Option<PathBuf>,
    bus_address: Option<String>,
    once: bool,
}

fn parse_args() -> std::result::Result<Option<Args>, String> {
    parse_args_from(std::env::args().skip(1))
}

fn parse_args_from(
    args: impl IntoIterator<Item = String>,
) -> std::result::Result<Option<Args>, String> {
    let mut args = args.into_iter();
    let mut command = None;
    let mut config = None;
    let mut bus_address = None;
    let mut once = false;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--help" | "-h" => return Ok(None),
            "--version" | "-V" => {
                println!("aetheris-system-info {}", env!("CARGO_PKG_VERSION"));
                return Ok(None);
            }
            "--config" => config = Some(PathBuf::from(args.next().ok_or("--config needs a path")?)),
            "--bus-address" => {
                bus_address = Some(args.next().ok_or("--bus-address needs an address")?)
            }
            "--once" => once = true,
            "serve" | "dump" | "validate-config" if command.is_none() => command = Some(arg),
            value if value.starts_with('-') => return Err(format!("unknown option: {value}")),
            value => return Err(format!("unknown command: {value}")),
        }
    }
    if command.is_none() {
        command = Some("serve".into());
    }
    Ok(Some(Args {
        command: command.unwrap_or_default(),
        config,
        bus_address,
        once,
    }))
}

fn init_logging() {
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info"));
    let use_journal = std::env::var("AETHERIS_LOG_FORMAT").as_deref() != Ok("stderr")
        && std::env::var_os("NOTIFY_SOCKET").is_some();
    if use_journal && let Ok(layer) = tracing_journald::layer() {
        tracing_subscriber::registry()
            .with(filter)
            .with(layer)
            .init();
        return;
    }
    tracing_subscriber::fmt()
        .with_env_filter(filter)
        .with_writer(std::io::stderr)
        .init();
}

fn report(error: &Error) -> ExitCode {
    match error {
        Error::Config(_) => {
            eprintln!("configuration error: {error}");
            ExitCode::from(2)
        }
        _ => {
            eprintln!("runtime error [{}]: {error}", error.code());
            ExitCode::FAILURE
        }
    }
}

#[tokio::main]
async fn main() -> ExitCode {
    init_logging();
    let args = match parse_args() {
        Ok(None) => {
            print!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        Ok(Some(args)) => args,
        Err(error) => {
            eprintln!("{error}\n\n{USAGE}");
            return ExitCode::from(2);
        }
    };
    let path = args.config.or_else(|| {
        let path = PathBuf::from("/etc/aetheris/system-info.toml");
        path.exists().then_some(path)
    });
    let config = match Config::load(path.as_ref()) {
        Ok(config) => config,
        Err(error) => return report(&error),
    };
    if args.command == "validate-config" {
        println!(
            "configuration valid: cpu_sample_window_ms={}",
            config.cpu_sample_window_ms
        );
        return ExitCode::SUCCESS;
    }
    if args.command == "dump" || args.once {
        let started = Instant::now();
        return match collect(true, config.cpu_sample_window_ms) {
            Ok(snapshot) => {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&snapshot).expect("snapshot serialization")
                );
                eprintln!("collection_ms={}", started.elapsed().as_millis());
                ExitCode::SUCCESS
            }
            Err(error) => report(&error),
        };
    }
    match aetheris_system_info::run(path.as_ref(), args.bus_address.as_deref()).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => report(&error),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_unknown_arguments() {
        assert!(parse_args_from(vec!["--unknown".into()]).is_err());
        assert!(parse_args_from(vec!["--config".into()]).is_err());
        let args = parse_args_from(vec!["dump".into(), "--once".into()])
            .unwrap()
            .unwrap();
        assert_eq!(args.command, "dump");
        assert!(args.once);
    }
}
