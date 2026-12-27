use serde::{Deserialize, Serialize};
use std::fs;
use std::path::Path;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PowerCapability {
    pub can_suspend: bool,
    pub state_entries: Vec<String>,
    pub mem_sleep_modes: Vec<String>,
    pub active_mem_sleep: Option<String>,
    pub is_virtualized: bool,
    pub hypervisor: Option<String>,
    pub reason: String,
}

fn read_trimmed(path: &Path) -> Option<String> {
    fs::read_to_string(path).ok().map(|s| s.trim().to_string())
}

fn parse_mem_sleep(raw: &str) -> (Vec<String>, Option<String>) {
    let mut modes = Vec::new();
    let mut active = None;
    for tok in raw.split_whitespace() {
        if let Some(inner) = tok.strip_prefix('[').and_then(|t| t.strip_suffix(']')) {
            modes.push(inner.to_string());
            active = Some(inner.to_string());
        } else {
            modes.push(tok.to_string());
        }
    }
    (modes, active)
}

fn detect_hypervisor(sys_vendor: &str, product_name: &str, cpuinfo: &str) -> (bool, Option<String>) {
    let combined = format!("{sys_vendor} {product_name}").to_ascii_lowercase();
    for (needle, label) in [
        ("virtualbox", "VirtualBox"),
        ("innotek", "VirtualBox"),
        ("oracle", "VirtualBox"),
        ("qemu", "QEMU"),
        ("bochs", "Bochs"),
        ("vmware", "VMware"),
        ("kvm", "KVM"),
        ("parallels", "Parallels"),
        ("microsoft corporation virtual", "Hyper-V"),
        ("hyper-v", "Hyper-V"),
    ] {
        if combined.contains(needle) {
            return (true, Some(label.to_string()));
        }
    }
    let has_flag = cpuinfo.lines().any(|line| {
        line.starts_with("flags")
            && line
                .split_whitespace()
                .any(|f| f == "hypervisor")
    });
    if has_flag {
        return (true, Some("Virtual Machine".to_string()));
    }
    (false, None)
}

pub fn evaluate_power_capability(
    power_state_raw: Option<&str>,
    mem_sleep_raw: Option<&str>,
    sys_vendor: &str,
    product_name: &str,
    cpuinfo: &str,
) -> PowerCapability {
    let state_entries: Vec<String> = power_state_raw
        .map(|raw| raw.split_whitespace().map(str::to_string).collect())
        .unwrap_or_default();
    let (mem_sleep_modes, active_mem_sleep) = mem_sleep_raw
        .map(parse_mem_sleep)
        .unwrap_or_default();
    let (is_virtualized, hypervisor) = detect_hypervisor(sys_vendor, product_name, cpuinfo);

    let has_mem_state = state_entries.iter().any(|s| s == "mem");
    let has_freeze_state = state_entries.iter().any(|s| s == "freeze");
    let has_deep = mem_sleep_modes.iter().any(|m| m == "deep");
    let s2idle_only = !has_deep
        && (mem_sleep_modes.iter().any(|m| m == "s2idle")
            || active_mem_sleep.as_deref() == Some("s2idle")
            || (!has_mem_state && has_freeze_state));

    if !has_mem_state && !has_freeze_state {
        return PowerCapability {
            can_suspend: false,
            state_entries,
            mem_sleep_modes,
            active_mem_sleep,
            is_virtualized,
            hypervisor,
            reason: "当前设备不支持待机".into(),
        };
    }

    if is_virtualized && (s2idle_only || !has_deep) {
        let reason = format!(
            "当前设备不支持待机（{} 仅支持 s2idle，可能导致系统失联）",
            hypervisor.as_deref().unwrap_or("虚拟化环境")
        );
        return PowerCapability {
            can_suspend: false,
            state_entries,
            mem_sleep_modes,
            active_mem_sleep,
            is_virtualized,
            hypervisor,
            reason,
        };
    }

    if s2idle_only && active_mem_sleep.as_deref() == Some("s2idle") && !has_deep {
        return PowerCapability {
            can_suspend: false,
            state_entries,
            mem_sleep_modes,
            active_mem_sleep,
            is_virtualized,
            hypervisor,
            reason: "当前设备不支持安全待机（仅 s2idle 可用）".into(),
        };
    }

    PowerCapability {
        can_suspend: true,
        state_entries,
        mem_sleep_modes,
        active_mem_sleep,
        is_virtualized,
        hypervisor,
        reason: "支持待机".into(),
    }
}

pub fn probe_power_capability() -> PowerCapability {
    let power_state = read_trimmed(Path::new("/sys/power/state"));
    let mem_sleep = read_trimmed(Path::new("/sys/power/mem_sleep"));
    let sys_vendor = read_trimmed(Path::new("/sys/class/dmi/id/sys_vendor")).unwrap_or_default();
    let product_name = read_trimmed(Path::new("/sys/class/dmi/id/product_name")).unwrap_or_default();
    let cpuinfo = read_trimmed(Path::new("/proc/cpuinfo")).unwrap_or_default();
    evaluate_power_capability(
        power_state.as_deref(),
        mem_sleep.as_deref(),
        &sys_vendor,
        &product_name,
        &cpuinfo,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_s2idle_in_virtualbox() {
        let cap = evaluate_power_capability(
            Some("freeze mem disk"),
            Some("[s2idle]"),
            "innotek GmbH",
            "VirtualBox",
            "flags : fpu hypervisor",
        );
        assert!(!cap.can_suspend);
        assert!(cap.is_virtualized);
        assert_eq!(cap.hypervisor.as_deref(), Some("VirtualBox"));
    }

    #[test]
    fn allows_deep_sleep_on_physical_machine() {
        let cap = evaluate_power_capability(
            Some("freeze mem disk"),
            Some("s2idle [deep]"),
            "LENOVO",
            "ThinkPad",
            "flags : fpu sse",
        );
        assert!(cap.can_suspend);
        assert!(!cap.is_virtualized);
        assert_eq!(cap.active_mem_sleep.as_deref(), Some("deep"));
    }

    #[test]
    fn blocks_when_power_state_missing() {
        let cap = evaluate_power_capability(None, None, "Vendor", "Board", "");
        assert!(!cap.can_suspend);
    }
}
