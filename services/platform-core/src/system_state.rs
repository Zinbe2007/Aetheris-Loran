use serde::{Deserialize, Serialize};
use std::fs;
use std::path::Path;
use std::process::Command;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct MemoryProbe {
    pub total_bytes: u64,
    pub available_bytes: u64,
    pub used_bytes: u64,
    pub total_gb: f64,
    pub available_gb: f64,
    pub used_gb: f64,
    pub usage_percent: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct RendererProbe {
    pub label: String,
    pub raw_renderer: String,
    pub is_software: bool,
    pub drm_drivers: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DisplayProbe {
    pub connector: String,
    pub resolution: String,
    pub refresh_hz: u32,
    pub backend: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SystemProbe {
    pub memory: Option<MemoryProbe>,
    pub renderer: RendererProbe,
    pub display: DisplayProbe,
}

pub fn parse_meminfo(raw: &str) -> Option<MemoryProbe> {
    let mut total_kb = None;
    let mut avail_kb = None;
    for line in raw.lines() {
        if let Some((k, rest)) = line.split_once(':') {
            let val = rest.split_whitespace().next()?.parse::<u64>().ok()?;
            match k.trim() {
                "MemTotal" => total_kb = Some(val),
                "MemAvailable" => avail_kb = Some(val),
                _ => {}
            }
        }
    }
    let total_kb = total_kb?;
    let avail_kb = avail_kb?.min(total_kb);
    let total_bytes = total_kb * 1024;
    let available_bytes = avail_kb * 1024;
    let used_bytes = total_bytes - available_bytes;
    let total_gb = total_bytes as f64 / (1024.0 * 1024.0 * 1024.0);
    let available_gb = available_bytes as f64 / (1024.0 * 1024.0 * 1024.0);
    let used_gb = used_bytes as f64 / (1024.0 * 1024.0 * 1024.0);
    let usage_percent = if total_bytes == 0 {
        0
    } else {
        ((used_bytes as f64 / total_bytes as f64) * 100.0).round() as u32
    }
    .min(100);
    Some(MemoryProbe {
        total_bytes,
        available_bytes,
        used_bytes,
        total_gb,
        available_gb,
        used_gb,
        usage_percent,
    })
}

pub fn classify_renderer(gl_renderer: &str, drm_drivers: &[String]) -> RendererProbe {
    let raw = gl_renderer.trim();
    let lower = raw.to_ascii_lowercase();
    let is_sw_name = lower.contains("llvmpipe")
        || lower.contains("softpipe")
        || lower.contains("swrast")
        || lower.contains("swiftshader")
        || lower.contains("pixman");
    let is_vm_sw_drm = drm_drivers
        .iter()
        .any(|d| matches!(d.as_str(), "bochs-drm" | "simpledrm" | "cirrus" | "fbdev"));

    if !raw.is_empty() {
        if is_sw_name {
            let tag = if lower.contains("llvmpipe") {
                "llvmpipe"
            } else if lower.contains("softpipe") {
                "softpipe"
            } else if lower.contains("pixman") {
                "pixman"
            } else {
                "swrast"
            };
            return RendererProbe {
                label: format!("软件渲染 ({tag})"),
                raw_renderer: raw.to_string(),
                is_software: true,
                drm_drivers: drm_drivers.to_vec(),
            };
        }
        return RendererProbe {
            label: format!("硬件渲染 ({raw})"),
            raw_renderer: raw.to_string(),
            is_software: false,
            drm_drivers: drm_drivers.to_vec(),
        };
    }

    // No GL_RENDERER supplied: probe Mesa/environment/DRM honestly.
    let libgl_sw = std::env::var("LIBGL_ALWAYS_SOFTWARE").ok().as_deref() == Some("1");
    let wlr_pixman = std::env::var("WLR_RENDERER")
        .ok()
        .is_some_and(|v| v.eq_ignore_ascii_case("pixman"));
    if libgl_sw || wlr_pixman || is_vm_sw_drm {
        let tag = if wlr_pixman { "pixman" } else { "llvmpipe" };
        return RendererProbe {
            label: format!("软件渲染 ({tag})"),
            raw_renderer: tag.into(),
            is_software: true,
            drm_drivers: drm_drivers.to_vec(),
        };
    }
    let drv_label = if drm_drivers.is_empty() {
        "未知渲染器".to_string()
    } else {
        format!("Mesa / DRM ({})", drm_drivers.join(", "))
    };
    RendererProbe {
        label: drv_label,
        raw_renderer: drm_drivers.join(", "),
        is_software: false,
        drm_drivers: drm_drivers.to_vec(),
    }
}

pub fn probe_drm_drivers() -> Vec<String> {
    let mut drivers = Vec::new();
    let Ok(entries) = fs::read_dir(Path::new("/sys/class/drm")) else {
        return drivers;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if !name.starts_with("card") || name.contains('-') {
            continue;
        }
        let drv_link = entry.path().join("device/driver");
        if let Ok(target) = fs::read_link(drv_link)
            && let Some(drv) = target.file_name().and_then(|n| n.to_str())
        {
            let s = drv.to_string();
            if !drivers.contains(&s) {
                drivers.push(s);
            }
        }
    }
    drivers.sort();
    drivers
}

pub fn probe_display_wlr() -> DisplayProbe {
    let output = Command::new("wlr-randr").arg("--json").output();
    if let Ok(out) = output
        && out.status.success()
        && let Ok(val) = serde_json::from_slice::<serde_json::Value>(&out.stdout)
        && let Some(arr) = val.as_array()
    {
        for item in arr {
            if !item.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false) {
                continue;
            }
            let connector = item
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("unknown")
                .to_string();
            let mut mode = item.get("current_mode").filter(|v| v.is_object()).cloned();
            if mode.is_none()
                && let Some(modes) = item.get("modes").and_then(|v| v.as_array())
            {
                mode = modes
                    .iter()
                    .find(|m| m.get("current").and_then(|c| c.as_bool()).unwrap_or(false))
                    .cloned();
            }
            if let Some(m) = mode {
                let w = m.get("width").and_then(|v| v.as_u64()).unwrap_or(0);
                let h = m.get("height").and_then(|v| v.as_u64()).unwrap_or(0);
                let mut hz = m.get("refresh").and_then(|v| v.as_f64()).unwrap_or(0.0);
                if hz > 1000.0 {
                    hz /= 1000.0;
                }
                if w > 0 && h > 0 {
                    return DisplayProbe {
                        connector,
                        resolution: format!("{w}x{h}"),
                        refresh_hz: hz.round() as u32,
                        backend: "wlr-randr".into(),
                    };
                }
            }
        }
    }
    DisplayProbe {
        connector: "未知输出".into(),
        resolution: String::new(),
        refresh_hz: 0,
        backend: "none".into(),
    }
}

pub fn probe_system(gl_renderer: &str) -> SystemProbe {
    let memory = fs::read_to_string("/proc/meminfo")
        .ok()
        .and_then(|s| parse_meminfo(&s));
    let drm_drivers = probe_drm_drivers();
    let renderer = classify_renderer(gl_renderer, &drm_drivers);
    let display = probe_display_wlr();
    SystemProbe {
        memory,
        renderer,
        display,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_real_meminfo_accurately() {
        let raw = "MemTotal:       4000000 kB\nMemAvailable:   2500000 kB\n";
        let mem = parse_meminfo(raw).unwrap();
        assert_eq!(mem.used_bytes, 1500000 * 1024);
        assert_eq!(mem.usage_percent, 38);
    }

    #[test]
    fn classifies_llvmpipe_as_software_rendering() {
        let r = classify_renderer("llvmpipe (LLVM 19.1.0, 256 bits)", &["vmwgfx".into()]);
        assert!(r.is_software);
        assert_eq!(r.label, "软件渲染 (llvmpipe)");
    }
}
