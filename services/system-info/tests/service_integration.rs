#![allow(unsafe_code, reason = "tests send POSIX signals to child processes")]

use std::{
    io::{BufRead, BufReader},
    ops::Deref,
    process::{Command, Stdio},
    time::Duration,
};

use serde_json::Value;

const BUS_NAME: &str = "io.aetheris.SystemInfo1";
const PATH: &str = "/io/aetheris/SystemInfo1";
const INTERFACE: &str = "io.aetheris.SystemInfo1";

struct ChildGuard(std::process::Child);

impl Deref for ChildGuard {
    type Target = std::process::Child;

    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

impl std::ops::DerefMut for ChildGuard {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.0
    }
}

impl Drop for ChildGuard {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn signal(pid: u32, value: i32) -> bool {
    // SAFETY: pid belongs to a child created and owned by this test.
    unsafe { libc::kill(libc::pid_t::try_from(pid).unwrap(), value) == 0 }
}

#[tokio::test(flavor = "multi_thread")]
async fn service_lifecycle_uses_real_procfs() {
    let mut bus = ChildGuard(
        Command::new("dbus-daemon")
            .args(["--session", "--nofork", "--print-address=1"])
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap(),
    );
    let mut address = String::new();
    BufReader::new(bus.stdout.take().unwrap())
        .read_line(&mut address)
        .unwrap();
    let config = config_file("cpu_sample_window_ms = 10\n");
    let mut service = ChildGuard(
        Command::new(env!("CARGO_BIN_EXE_aetheris-system-info"))
            .args(["serve", "--bus-address", address.trim(), "--config"])
            .arg(&config)
            .env("AETHERIS_LOG_FORMAT", "stderr")
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap(),
    );
    let connection = zbus::connection::Builder::address(address.trim())
        .build()
        .await
        .unwrap();

    let mut snapshot = None;
    let mut last_error = None;
    for _ in 0..100 {
        match call::<_, String>(&connection, "GetSnapshot", &(false,)).await {
            Ok(body) => {
                snapshot = Some(body);
                break;
            }
            Err(error) => last_error = Some(error.to_string()),
        }
        if service.try_wait().unwrap().is_some() {
            panic!("service exited during startup");
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let snapshot: Value = serde_json::from_str(
        &snapshot.unwrap_or_else(|| panic!("service failed before ready: {last_error:?}")),
    )
    .unwrap();
    assert_eq!(snapshot["schema_version"], 1);
    assert!(snapshot["memory"]["total_bytes"].as_u64().unwrap() > 0);
    assert!(snapshot["memory"]["used_bytes"].as_u64().unwrap() > 0);
    assert!(!snapshot["os_pretty_name"].as_str().unwrap().is_empty());
    assert!(snapshot["root_filesystem"]["total_bytes"].as_u64().unwrap() > 0);
    assert!(!snapshot["kernel_version"].as_str().unwrap().is_empty());
    assert!(snapshot["cpu_usage"].is_null());

    let sampled: Value = serde_json::from_str(
        &call::<_, String>(&connection, "GetSnapshot", &(true,))
            .await
            .unwrap(),
    )
    .unwrap();
    let cpu = &sampled["cpu_usage"];
    assert!(cpu["percent"].as_f64().unwrap() <= 100.0);
    assert_eq!(cpu["sample_window_ms"], 10);

    let identity: Value = serde_json::from_str(
        &call::<_, String>(&connection, "GetIdentity", &())
            .await
            .unwrap(),
    )
    .unwrap();
    assert_eq!(identity["service"], "aetheris-system-info");
    assert_eq!(identity["pid"].as_u64().unwrap(), u64::from(service.id()));
    assert_eq!(identity["write_methods_supported"], false);
    assert!(
        call::<_, String>(&connection, "WriteConfig", &())
            .await
            .is_err()
    );

    assert!(signal(service.id(), libc::SIGTERM));
    let status = tokio::time::timeout(
        Duration::from_secs(5),
        tokio::task::spawn_blocking(move || service.wait()),
    )
    .await
    .unwrap()
    .unwrap()
    .unwrap();
    assert!(status.success(), "graceful shutdown failed: {status}");
    assert!(
        call::<_, String>(&connection, "GetIdentity", &())
            .await
            .is_err()
    );
    drop(connection);
    assert!(signal(bus.id(), libc::SIGTERM));
    assert!(bus.wait().unwrap().success());
    std::fs::remove_file(config).unwrap();
}

async fn call<B, R>(connection: &zbus::Connection, method: &str, body: &B) -> zbus::Result<R>
where
    B: serde::ser::Serialize + zbus::zvariant::DynamicType,
    R: serde::de::DeserializeOwned + zbus::Type,
{
    let reply = connection
        .call_method(Some(BUS_NAME), PATH, Some(INTERFACE), method, body)
        .await?;
    reply.body().deserialize::<R>()
}

fn config_file(contents: &str) -> std::path::PathBuf {
    let path = std::env::temp_dir().join(format!(
        "aetheris-test-{}-{}.toml",
        std::process::id(),
        random_suffix()
    ));
    std::fs::write(&path, contents).unwrap();
    path
}

fn random_suffix() -> u128 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos()
}

#[test]
fn cli_dump_returns_real_data_and_invalid_config_fails() {
    let binary = env!("CARGO_BIN_EXE_aetheris-system-info");
    let dump = Command::new(binary)
        .arg("dump")
        .env("AETHERIS_LOG_FORMAT", "stderr")
        .output()
        .unwrap();
    assert!(dump.status.success());
    let snapshot: Value = serde_json::from_slice(&dump.stdout).unwrap();
    assert!(snapshot["memory"]["total_bytes"].as_u64().unwrap() > 0);
    let config = config_file("cpu_sample_window_ms = 0\n");
    let invalid = Command::new(binary)
        .args(["validate-config", "--config"])
        .arg(&config)
        .output()
        .unwrap();
    std::fs::remove_file(config).unwrap();
    assert_eq!(invalid.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&invalid.stderr).contains("configuration error"));
}
