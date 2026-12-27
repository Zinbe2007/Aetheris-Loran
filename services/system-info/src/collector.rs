use std::{ffi::CString, fs, path::PathBuf, thread, time::Duration};

use crate::model::{CpuUsage, LoadAverage, SCHEMA_VERSION, Snapshot, Usage, timestamp_ms};
use crate::{Error, Result};

/// Linux data source rooted at the real `/proc` and `/etc` files.
pub struct ProcfsCollector {
    root: PathBuf,
    logical_cpus: u32,
    sample_window_ms: u64,
}

impl ProcfsCollector {
    pub fn linux(sample_window_ms: u64) -> Result<Self> {
        Ok(Self {
            root: PathBuf::from("/"),
            logical_cpus: u32::try_from(thread::available_parallelism()?.get()).map_err(|_| {
                Error::Parse {
                    datum: "logical CPUs",
                    message: "count exceeds u32".into(),
                }
            })?,
            sample_window_ms,
        })
    }

    pub fn snapshot(&self, sample_cpu: bool) -> Result<Snapshot> {
        let before = sample_cpu.then(|| self.read("proc/stat")).transpose()?;
        if sample_cpu {
            thread::sleep(Duration::from_millis(self.sample_window_ms));
        }
        let after = sample_cpu.then(|| self.read("proc/stat")).transpose()?;
        let data = RawSnapshot {
            cpuinfo: self.read("proc/cpuinfo")?,
            meminfo: self.read("proc/meminfo")?,
            uptime: self.read("proc/uptime")?,
            loadavg: self.read("proc/loadavg")?,
            os_release: self.read("etc/os-release")?,
            hostname: self.read("proc/sys/kernel/hostname")?,
        };
        collect_parts(
            timestamp_ms()?,
            self.logical_cpus,
            &data,
            before.as_deref(),
            after.as_deref(),
            self.sample_window_ms,
        )
    }

    fn read(&self, relative: &str) -> Result<String> {
        let path = self.root.join(relative);
        fs::read_to_string(&path).map_err(|source| Error::Io {
            path: path.display().to_string(),
            source,
        })
    }
}

pub fn collect(sample_cpu: bool, sample_window_ms: u64) -> Result<Snapshot> {
    ProcfsCollector::linux(sample_window_ms)?.snapshot(sample_cpu)
}

#[repr(C)]
struct StatVfs {
    total_blocks: u64,
    available_blocks: u64,
    block_size: u64,
}

unsafe extern "C" {
    fn aetheris_statvfs(path: *const std::ffi::c_char, buffer: *mut StatVfs) -> std::ffi::c_int;
}

fn root_filesystem() -> Result<Usage> {
    let path = CString::new("/").map_err(|_| Error::Missing("root path"))?;
    let mut stat = StatVfs {
        total_blocks: 0,
        available_blocks: 0,
        block_size: 0,
    };
    // SAFETY: both pointers are valid for the call; the shim only writes `stat`.
    let result = unsafe { aetheris_statvfs(path.as_ptr(), &raw mut stat) };
    if result != 0 {
        return Err(Error::System(std::io::Error::last_os_error()));
    }
    usage(
        stat.total_blocks,
        stat.available_blocks,
        stat.block_size,
        "root filesystem",
    )
}

fn kernel_version() -> Result<String> {
    let mut uts = std::mem::MaybeUninit::<libc::utsname>::uninit();
    // SAFETY: libc fills the whole utsname on success.
    if unsafe { libc::uname(uts.as_mut_ptr()) } != 0 {
        return Err(Error::System(std::io::Error::last_os_error()));
    }
    // SAFETY: uname succeeded and null-terminated release.
    let release = unsafe { std::ffi::CStr::from_ptr(uts.assume_init().release.as_ptr()) };
    Ok(release.to_string_lossy().into_owned())
}

struct RawSnapshot {
    cpuinfo: String,
    meminfo: String,
    uptime: String,
    loadavg: String,
    os_release: String,
    hostname: String,
}

fn collect_parts(
    captured_at_unix_ms: u64,
    logical_cpus: u32,
    data: &RawSnapshot,
    stat_before: Option<&str>,
    stat_after: Option<&str>,
    sample_window_ms: u64,
) -> Result<Snapshot> {
    let (cpu_model, cpu_model_source) = parse_cpu_model(&data.cpuinfo, "unknown")?;
    let cpu_usage = match (stat_before, stat_after) {
        (Some(before), Some(after)) => Some(cpu_usage(before, after, sample_window_ms)?),
        _ => None,
    };
    let memory = parse_memory(&data.meminfo)?;
    Ok(Snapshot {
        schema_version: SCHEMA_VERSION,
        captured_at_unix_ms,
        hostname: data.hostname.trim().to_owned(),
        kernel_version: kernel_version()?,
        os_pretty_name: parse_os_release(&data.os_release)?,
        uptime_seconds: parse_uptime(&data.uptime)?,
        logical_cpus,
        cpu_model: cpu_model.to_owned(),
        cpu_model_source: cpu_model_source.to_owned(),
        memory,
        root_filesystem: root_filesystem()?,
        load_average: parse_loadavg(&data.loadavg)?,
        cpu_usage,
    })
}

fn usage(total: u64, available: u64, multiplier: u64, datum: &'static str) -> Result<Usage> {
    if total == 0 || multiplier == 0 || available > total {
        return Err(Error::Parse {
            datum,
            message: "invalid capacity values".into(),
        });
    }
    let total_bytes = total.checked_mul(multiplier).ok_or_else(|| Error::Parse {
        datum,
        message: "capacity overflow".into(),
    })?;
    let available_bytes = available
        .checked_mul(multiplier)
        .ok_or_else(|| Error::Parse {
            datum,
            message: "capacity overflow".into(),
        })?;
    Ok(Usage {
        total_bytes,
        available_bytes,
        used_bytes: total_bytes - available_bytes,
    })
}

fn parse_cpu_model<'a>(cpuinfo: &'a str, fallback: &'a str) -> Result<(&'a str, &'static str)> {
    for line in cpuinfo.lines() {
        if let Some((key, value)) = line.split_once(':')
            && matches!(key.trim(), "model name" | "Hardware" | "Processor")
            && !value.trim().is_empty()
        {
            return Ok((value.trim(), "proc_cpuinfo"));
        }
    }
    if fallback.is_empty() {
        return Err(Error::Missing("cpu model"));
    }
    Ok((fallback, "architecture"))
}

fn parse_memory(meminfo: &str) -> Result<Usage> {
    let value = |key: &str| -> Result<u64> {
        meminfo
            .lines()
            .find_map(|line| {
                let (name, rest) = line.split_once(':')?;
                (name == key).then(|| rest.split_whitespace().next().unwrap_or("0"))
            })
            .ok_or(Error::Missing("MemTotal/MemAvailable"))?
            .parse()
            .map_err(|_| Error::Parse {
                datum: "meminfo",
                message: "invalid kB value".into(),
            })
    };
    usage(value("MemTotal")?, value("MemAvailable")?, 1024, "memory")
}

fn parse_uptime(text: &str) -> Result<f64> {
    let value = text
        .split_whitespace()
        .next()
        .ok_or(Error::Missing("uptime"))?;
    let uptime = value.parse::<f64>().map_err(|_| Error::Parse {
        datum: "uptime",
        message: "expected seconds".into(),
    })?;
    if !uptime.is_finite() || uptime < 0.0 {
        return Err(Error::Parse {
            datum: "uptime",
            message: "negative/NaN".into(),
        });
    }
    Ok(uptime)
}

fn parse_loadavg(text: &str) -> Result<LoadAverage> {
    let mut fields = text.split_whitespace();
    let mut number = || {
        fields
            .next()
            .and_then(|v| v.parse::<f64>().ok())
            .filter(|v| v.is_finite() && *v >= 0.0)
    };
    Ok(LoadAverage {
        one_minute: number().ok_or(Error::Parse {
            datum: "loadavg",
            message: "field 1".into(),
        })?,
        five_minutes: number().ok_or(Error::Parse {
            datum: "loadavg",
            message: "field 5".into(),
        })?,
        fifteen_minutes: number().ok_or(Error::Parse {
            datum: "loadavg",
            message: "field 15".into(),
        })?,
    })
}

fn parse_os_release(text: &str) -> Result<String> {
    for line in text.lines() {
        if let Some(value) = line.strip_prefix("PRETTY_NAME=") {
            let value = value.trim();
            if value.len() >= 2 && value.starts_with('"') && value.ends_with('"') {
                return Ok(unquote_double(&value[1..value.len() - 1]));
            }
            if value.len() >= 2 && value.starts_with('\'') && value.ends_with('\'') {
                return Ok(value[1..value.len() - 1].into());
            }
            return Err(Error::Parse {
                datum: "PRETTY_NAME",
                message: "expected quoted value".into(),
            });
        }
    }
    Err(Error::Missing("PRETTY_NAME"))
}

fn unquote_double(value: &str) -> String {
    let mut chars = value.chars();
    let mut output = String::with_capacity(value.len());
    while let Some(current) = chars.next() {
        if current == '\\'
            && let Some(escaped) = chars.next()
        {
            output.push(escaped);
            continue;
        }
        output.push(current);
    }
    output
}

fn parse_ticks(text: &str) -> Result<(u64, u64)> {
    let values = text
        .lines()
        .find(|line| line.starts_with("cpu "))
        .ok_or(Error::Missing("cpu stat"))?;
    let fields: Vec<u64> = values
        .split_whitespace()
        .skip(1)
        .take(8)
        .map(|field| {
            field.parse().map_err(|_| Error::Parse {
                datum: "cpu stat",
                message: "invalid tick".into(),
            })
        })
        .collect::<Result<_>>()?;
    if fields.len() != 8 {
        return Err(Error::Missing("cpu stat fields"));
    }
    Ok((fields.iter().sum(), fields[3] + fields[4]))
}

fn cpu_usage(before: &str, after: &str, window: u64) -> Result<CpuUsage> {
    let (total_before, idle_before) = parse_ticks(before)?;
    let (total_after, idle_after) = parse_ticks(after)?;
    let total = total_after.checked_sub(total_before).ok_or(Error::Parse {
        datum: "cpu stat",
        message: "counter regressed".into(),
    })?;
    let idle = idle_after.checked_sub(idle_before).ok_or(Error::Parse {
        datum: "cpu stat",
        message: "counter regressed".into(),
    })?;
    let percent = if total == 0 {
        0.0
    } else {
        (total - idle) as f64 * 100.0 / total as f64
    };
    Ok(CpuUsage {
        percent: percent.clamp(0.0, 100.0),
        sample_window_ms: window,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_memory_and_rejects_bad_values() {
        let memory = parse_memory("MemTotal:       1024 kB\nMemAvailable:    256 kB\n").unwrap();
        assert_eq!(memory.total_bytes, 1024 * 1024);
        assert_eq!(memory.used_bytes, 768 * 1024);
        assert!(parse_memory("MemTotal: nope kB\nMemAvailable: 1 kB").is_err());
        assert!(parse_memory("MemTotal: 1 kB\nMemAvailable: 2 kB").is_err());
        assert!(parse_memory("MemAvailable: 2 kB").is_err());
    }

    #[test]
    fn parses_uptime_and_load_average() {
        assert_eq!(parse_uptime("123.45 987.65\n").unwrap(), 123.45);
        assert!(parse_uptime("NaN 1.0").is_err());
        assert!(parse_uptime("-1 1.0").is_err());
        let load = parse_loadavg("1.25 2.50 3.75 1/100 123\n").unwrap();
        assert_eq!(
            (load.one_minute, load.five_minutes, load.fifteen_minutes),
            (1.25, 2.5, 3.75)
        );
        assert!(parse_loadavg("bad 1 2").is_err());
    }

    #[test]
    fn parses_os_release_quoting() {
        assert_eq!(
            parse_os_release("NAME=X\nPRETTY_NAME=\"A \\\"B\\\" C\"\n").unwrap(),
            "A \"B\" C"
        );
        assert_eq!(
            parse_os_release("PRETTY_NAME=\"A \\\\ B\"").unwrap(),
            "A \\ B"
        );
        assert_eq!(
            parse_os_release("PRETTY_NAME='Arch Linux'").unwrap(),
            "Arch Linux"
        );
        assert!(parse_os_release("NAME=Arch").is_err());
        assert!(parse_os_release("PRETTY_NAME=unquoted").is_err());
    }

    #[test]
    fn cpu_model_has_explicit_fallback() {
        assert_eq!(
            parse_cpu_model("model name : Test CPU\n", "unknown").unwrap(),
            ("Test CPU", "proc_cpuinfo")
        );
        assert_eq!(
            parse_cpu_model("processor: 0\n", "unknown").unwrap(),
            ("unknown", "architecture")
        );
        assert_eq!(
            parse_cpu_model("", "x86_64").unwrap(),
            ("x86_64", "architecture")
        );
    }

    #[test]
    fn calculates_cpu_usage_without_counter_regression() {
        let before = "cpu  10 0 10 80 0 0 0 0 0 0\n";
        let after = "cpu  20 0 20 160 0 0 0 0 0 0\n";
        let usage = cpu_usage(before, after, 200).unwrap();
        assert_eq!(usage.percent, 20.0);
        assert_eq!(usage.sample_window_ms, 200);
        assert!(cpu_usage(after, before, 200).is_err());
        assert!(parse_ticks("cpu 1 2").is_err());
    }

    #[test]
    fn real_linux_snapshot_is_not_fake_data() {
        let snapshot = ProcfsCollector::linux(1).unwrap().snapshot(false).unwrap();
        assert_eq!(snapshot.schema_version, SCHEMA_VERSION);
        assert!(snapshot.memory.total_bytes > 0);
        assert!(snapshot.memory.used_bytes > 0);
        assert_eq!(
            snapshot.memory.used_bytes,
            snapshot.memory.total_bytes - snapshot.memory.available_bytes
        );
        assert!(snapshot.root_filesystem.total_bytes > 0);
        assert!(snapshot.root_filesystem.used_bytes > 0);
        assert!(!snapshot.kernel_version.is_empty());
        assert!(!snapshot.os_pretty_name.is_empty(), "{snapshot:?}");
        assert!(!snapshot.hostname.is_empty());
        assert!(snapshot.logical_cpus > 0);
        assert!(snapshot.cpu_usage.is_none());
    }
}
