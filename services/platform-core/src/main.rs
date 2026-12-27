use aetheris_platform_core::{fs_access, media_probe, network, power, system_state};
use std::path::Path;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let cmd = args.first().map(String::as_str).unwrap_or("system");

    let json = match cmd {
        "power" => serde_json::to_string(&power::probe_power_capability()),
        "display" => serde_json::to_string(&system_state::probe_display_wlr()),
        "network" => {
            if args.get(1).map(String::as_str) == Some("--classify-json") {
                match network::classify_from_stdin() {
                    Ok(snap) => serde_json::to_string(&snap),
                    Err(err) => {
                        eprintln!("{err}");
                        std::process::exit(1);
                    }
                }
            } else {
                serde_json::to_string(&network::probe_network_sysfs())
            }
        }
        "system" => {
            let gl = args
                .windows(2)
                .find(|w| w[0] == "--gl-renderer")
                .map(|w| w[1].as_str())
                .unwrap_or("");
            serde_json::to_string(&system_state::probe_system(gl))
        }
        "probe-media" => {
            let target = args.get(1).map(String::as_str).unwrap_or("");
            serde_json::to_string(&media_probe::probe_media_file(Path::new(target)))
        }
        "check-dir" => {
            let target = args.get(1).map(String::as_str).unwrap_or("");
            serde_json::to_string(&fs_access::check_directory_access(target))
        }
        _ => {
            eprintln!("usage: aetheris-platform-probe <power|display|network [--classify-json]|system [--gl-renderer STR]|probe-media PATH|check-dir PATH>");
            std::process::exit(2);
        }
    };

    match json {
        Ok(text) => println!("{text}"),
        Err(err) => {
            eprintln!("{err}");
            std::process::exit(1);
        }
    }
}
