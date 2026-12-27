use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

use crate::Result;

pub const SCHEMA_VERSION: u32 = 1;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub struct Snapshot {
    pub schema_version: u32,
    pub captured_at_unix_ms: u64,
    pub hostname: String,
    pub kernel_version: String,
    pub os_pretty_name: String,
    pub uptime_seconds: f64,
    pub logical_cpus: u32,
    pub cpu_model: String,
    pub cpu_model_source: String,
    pub memory: Usage,
    pub root_filesystem: Usage,
    pub load_average: LoadAverage,
    pub cpu_usage: Option<CpuUsage>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub struct Usage {
    pub total_bytes: u64,
    pub available_bytes: u64,
    pub used_bytes: u64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub struct LoadAverage {
    pub one_minute: f64,
    pub five_minutes: f64,
    pub fifteen_minutes: f64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub struct CpuUsage {
    pub percent: f64,
    pub sample_window_ms: u64,
}

pub fn timestamp_ms() -> Result<u64> {
    let duration = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| crate::Error::Time)?;
    Ok(duration.as_millis().min(u128::from(u64::MAX)) as u64)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_contract_uses_stable_names() {
        let snapshot = Snapshot {
            schema_version: SCHEMA_VERSION,
            captured_at_unix_ms: 1,
            hostname: "test".into(),
            kernel_version: "test".into(),
            os_pretty_name: "test".into(),
            uptime_seconds: 1.0,
            logical_cpus: 1,
            cpu_model: "test".into(),
            cpu_model_source: "proc_cpuinfo".into(),
            memory: Usage {
                total_bytes: 1,
                available_bytes: 1,
                used_bytes: 0,
            },
            root_filesystem: Usage {
                total_bytes: 1,
                available_bytes: 1,
                used_bytes: 0,
            },
            load_average: LoadAverage {
                one_minute: 0.0,
                five_minutes: 0.0,
                fifteen_minutes: 0.0,
            },
            cpu_usage: None,
        };
        let json = serde_json::to_value(&snapshot).unwrap();
        assert_eq!(json["schema_version"], 1);
        assert_eq!(json["captured_at_unix_ms"], 1);
        assert_eq!(json["cpu_model_source"], "proc_cpuinfo");
        assert!(json["cpu_usage"].is_null());
    }
}
