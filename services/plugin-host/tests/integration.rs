use aetheris_plugin_host::archive::pack_directory;
use aetheris_plugin_host::config::{Config, read_state, write_state};
use aetheris_plugin_host::manager::{InstallOptions, Manager};
use aetheris_plugin_protocol::{
    CompatibilityStatus, Error as ProtoError, HOST_API_VERSION, MIN_SUPPORTED_API_VERSION,
    PluginLifecycleState,
};
use aetheris_plugin_sdk::Plugin;
use serde_json::json;
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use tempfile::TempDir;

fn make_config(base: &Path) -> Config {
    Config {
        directory: base.join("plugins"),
        runtime_directory: base.join("run"),
        catalog_file: None,
        default_permissions: vec![],
        require_signature: false,
        socket: Some(base.join("run/host.sock")),
        shutdown_timeout_secs: 2,
        restart_delay_secs: 0,
        max_restarts: 1,
        invoke_timeout_ms: 600,
    }
}

fn find_workspace_bin(name: &str) -> Option<PathBuf> {
    let host_bin = PathBuf::from(env!("CARGO_BIN_EXE_aetheris-plugin-host"));
    let dir = host_bin.parent()?;
    let candidate = dir.join(name);
    if candidate.is_file() {
        return Some(candidate);
    }
    None
}

fn write_mock_plugin_dir(
    root: &Path,
    id: &str,
    manifest_body: &str,
    bin_source: Option<&Path>,
) -> PathBuf {
    let dir = root.join(format!("src-{id}"));
    let bin_dir = dir.join("bin");
    std::fs::create_dir_all(&bin_dir).unwrap();
    let exe_path = bin_dir.join("plugin-bin");
    if let Some(src) = bin_source {
        std::fs::copy(src, &exe_path).unwrap();
    } else {
        // Fallback pure Rust binary for manifest/archive/solver tests when testing host crate alone.
        std::fs::copy(env!("CARGO_BIN_EXE_aetheris-plugin-host"), &exe_path).unwrap();
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(&exe_path).unwrap().permissions();
        perms.set_mode(0o755);
        std::fs::set_permissions(&exe_path, perms).unwrap();
    }
    let sha = hex::encode(Sha256::digest(std::fs::read(&exe_path).unwrap()));
    let full_manifest = manifest_body.replace("__EXE_SHA256__", &sha);
    std::fs::write(dir.join("manifest.toml"), full_manifest).unwrap();
    dir
}

#[test]
fn scenario1_and_archive_pack_install_settings_and_uninstall() {
    let temp = TempDir::new().unwrap();
    let cfg = make_config(temp.path());
    let mgr = Manager::new(cfg.clone());

    let modern_manifest = r#"
manifest_version = 1
id = "mock-modern"
name = "Modern V2 Plugin"
version = "2.0.0"
description = "Scenario 1 modern v2 plugin"
author = "Aetheris"
license = "GPL-3.0-or-later"
icon = "sparkle"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"
permissions = ["events_subscribe", "events_publish", "config_read", "state_read_write", "log_write"]
capabilities = ["mock.modern.v2"]
default_enabled = false

[[entrypoints]]
id = "modern_home"
kind = "home_entry"
label = "Modern Home Card"
icon = "sparkle"
action = "describe"
min_api_version = 2

[[entrypoints]]
id = "modern_topbar"
kind = "topbar_menu_item"
label = "Modern Topbar Item"
icon = "apps"
action = "open"
min_api_version = 2

[settings_schema.enabled_flag]
type = "boolean"
label = "启用同步"
default = true

[settings_schema.poll_interval]
type = "integer"
label = "刷新间隔"
default = 30
min = 10
max = 120

[settings_schema.quality]
type = "select"
label = "质量"
default = "high"
options = [
  { value = "standard", label = "标准" },
  { value = "high", label = "高清" }
]

[settings_schema.cache_dir]
type = "path"
label = "缓存目录"
path_kind = "directory"
default = "/tmp"
min_api_version = 2

[checksum]
algorithm = "sha256"
executable_sha256 = "__EXE_SHA256__"
"#;
    let src_dir = write_mock_plugin_dir(
        temp.path(),
        "mock-modern",
        modern_manifest,
        find_workspace_bin("aetheris-mock-plugin").as_deref(),
    );
    let pkg_path = temp.path().join("mock-modern.aethplug");
    let pkg_sha = pack_directory(&src_dir, &pkg_path).unwrap();
    assert_eq!(pkg_sha.len(), 64);

    // Preflight check (read-only)
    let report = mgr.preflight(&pkg_path).unwrap();
    assert!(report.ok);
    assert!(report.checksum_verified);
    assert_eq!(report.compatibility.status, CompatibilityStatus::Compatible);
    assert_eq!(report.compatibility.effective_api_version, HOST_API_VERSION);
    assert!(!cfg.install_dir("mock-modern").exists());

    // Install with progress stages
    let mut stages = Vec::new();
    let res = mgr
        .install_with_progress(
            &pkg_path,
            InstallOptions {
                approve: true,
                enable: true,
                preserve_config: true,
            },
            &mut |stage, pct, _| stages.push((stage.to_string(), pct)),
        )
        .unwrap();
    assert!(res.ok);
    assert_eq!(res.lifecycle, PluginLifecycleState::Enabled);
    assert_eq!(
        stages.iter().map(|s| s.0.as_str()).collect::<Vec<_>>(),
        vec!["validate", "resolve", "stage", "commit", "done"]
    );

    // Entrypoints registered cleanly for enabled v2 plugin
    let eps = mgr.entrypoints(None);
    assert_eq!(eps.len(), 2);

    // Schema settings read, validate, update, reset
    let view = mgr.get_settings("mock-modern").unwrap();
    assert_eq!(view.fields.len(), 4);
    assert!(view.fields.iter().all(|f| !f.gated_by_target_api));

    let mut bad_patch = serde_json::Map::new();
    bad_patch.insert("poll_interval".into(), json!(999));
    assert!(mgr.set_config("mock-modern", &bad_patch).is_err());

    let mut good_patch = serde_json::Map::new();
    good_patch.insert("poll_interval".into(), json!(60));
    good_patch.insert("quality".into(), json!("standard"));
    let updated = mgr.set_config("mock-modern", &good_patch).unwrap();
    assert_eq!(updated.values.get("poll_interval"), Some(&json!(60)));

    // Keep config on uninstall, then purge on second uninstall
    let un = mgr.uninstall("mock-modern", false, false).unwrap();
    assert!(un.ok);
    assert!(cfg.state_path("mock-modern").exists());

    // Reinstall preserving config
    mgr.install_with_progress(
        &pkg_path,
        InstallOptions {
            approve: true,
            enable: false,
            preserve_config: true,
        },
        &mut |_, _, _| {},
    )
    .unwrap();
    let restored = mgr.get_settings("mock-modern").unwrap();
    assert_eq!(restored.values.get("poll_interval"), Some(&json!(60)));

    let un_purge = mgr.uninstall("mock-modern", true, false).unwrap();
    assert!(un_purge.ok);
    assert!(!cfg.state_path("mock-modern").exists());
}

#[test]
fn scenario2_legacy_v1_runs_but_v2_features_are_strictly_gated() {
    let temp = TempDir::new().unwrap();
    let cfg = make_config(temp.path());
    let mgr = Manager::new(cfg.clone());

    let legacy_manifest = r#"
manifest_version = 1
id = "mock-legacy"
name = "Legacy V1 Plugin"
version = "1.0.0"
description = "Scenario 2 legacy compatible plugin"
author = "Aetheris"
min_api_version = 1
target_api_version = 1
executable = "bin/plugin-bin"
permissions = ["events_subscribe", "config_read", "state_read_write", "log_write"]
capabilities = ["mock.legacy.v1"]

[[entrypoints]]
id = "legacy_settings"
kind = "settings_entry"
label = "Legacy Settings"
min_api_version = 1

[[entrypoints]]
id = "legacy_blocked_topbar"
kind = "topbar_menu_item"
label = "Should Be Gated"
min_api_version = 2

[settings_schema.legacy_flag]
type = "boolean"
label = "旧版开关"
default = true

[settings_schema.v2_only_path]
type = "path"
label = "新版路径控件"
default = "/tmp"
min_api_version = 2
"#;
    let src_dir = write_mock_plugin_dir(temp.path(), "mock-legacy", legacy_manifest, None);
    let preflight = mgr.preflight(&src_dir).unwrap();
    assert!(preflight.ok);
    assert_eq!(preflight.compatibility.status, CompatibilityStatus::LegacyApi);
    assert_eq!(preflight.compatibility.effective_api_version, 1);

    let res = mgr
        .install_with_progress(
            &src_dir,
            InstallOptions {
                approve: true,
                enable: true,
                preserve_config: false,
            },
            &mut |_, _, _| {},
        )
        .unwrap();
    assert_eq!(res.lifecycle, PluginLifecycleState::LegacyApi);

    // TopbarMenuItem (v2) is strictly gated out; v1 settings_entry stays active.
    let eps = mgr.entrypoints(None);
    assert_eq!(eps.len(), 1);
    assert_eq!(eps[0].entrypoint.id, "legacy_settings");

    // v2 schema field is marked gated_by_target_api and rejected on write.
    let settings = mgr.get_settings("mock-legacy").unwrap();
    let v2_field = settings
        .fields
        .iter()
        .find(|f| f.key == "v2_only_path")
        .unwrap();
    assert!(v2_field.gated_by_target_api);
    let mut patch = serde_json::Map::new();
    patch.insert("v2_only_path".into(), json!("/var/tmp"));
    assert!(mgr.set_config("mock-legacy", &patch).is_err());
}

#[test]
fn scenario3_version_blocks_bad_manifests_and_archive_security() {
    let temp = TempDir::new().unwrap();
    let cfg = make_config(temp.path());
    let mgr = Manager::new(cfg.clone());

    // 3a: min_api_version > HOST_API_VERSION hard-blocked
    let future_manifest = format!(
        r#"
manifest_version = 1
id = "mock-future"
name = "Future Plugin"
version = "9.0.0"
description = "Requires newer host"
author = "Aetheris"
min_api_version = {}
target_api_version = {}
executable = "bin/plugin-bin"
"#,
        HOST_API_VERSION + 1,
        HOST_API_VERSION + 1
    );
    let future_dir = write_mock_plugin_dir(temp.path(), "mock-future", &future_manifest, None);
    let future_pre = mgr.preflight(&future_dir).unwrap();
    assert!(!future_pre.ok);
    assert_eq!(
        future_pre.compatibility.status,
        CompatibilityStatus::HostApiTooOld
    );
    assert!(
        mgr.install_with_progress(&future_dir, InstallOptions::default(), &mut |_, _, _| {})
            .is_err()
    );
    assert!(!cfg.install_dir("mock-future").exists());

    // 3b: min_api_version < MIN_SUPPORTED_API_VERSION rejected as deprecated
    let ancient_manifest = format!(
        r#"
manifest_version = 1
id = "mock-ancient"
name = "Ancient Plugin"
version = "0.1.0"
description = "Deprecated API"
author = "Aetheris"
min_api_version = {}
target_api_version = {}
executable = "bin/plugin-bin"
"#,
        MIN_SUPPORTED_API_VERSION.saturating_sub(1),
        MIN_SUPPORTED_API_VERSION.saturating_sub(1)
    );
    let ancient_dir = write_mock_plugin_dir(temp.path(), "mock-ancient", &ancient_manifest, None);
    let ancient_pre = mgr.preflight(&ancient_dir).unwrap();
    assert!(!ancient_pre.ok);
    assert_eq!(
        ancient_pre.compatibility.status,
        CompatibilityStatus::DeprecatedApiUnsupported
    );

    // 3c: Checksum tampering fails preflight & leaves no staging residue
    let bad_hash_manifest = r#"
manifest_version = 1
id = "mock-badhash"
name = "Tampered Plugin"
version = "1.0.0"
description = "Tampered checksum"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"

[checksum]
algorithm = "sha256"
executable_sha256 = "0000000000000000000000000000000000000000000000000000000000000000"
"#;
    let bad_hash_dir = write_mock_plugin_dir(temp.path(), "mock-badhash", bad_hash_manifest, None);
    assert!(mgr.preflight(&bad_hash_dir).is_err());

    // 3d: Path traversal in .aethplug archive is rejected
    let evil_pkg = temp.path().join("evil.aethplug");
    {
        let file = std::fs::File::create(&evil_pkg).unwrap();
        let enc = flate2::write::GzEncoder::new(file, flate2::Compression::default());
        let mut builder = tar::Builder::new(enc);
        let mut header = tar::Header::new_gnu();
        let payload = b"evil";
        header.set_size(payload.len() as u64);
        header.set_cksum();
        // Bypass tar builder path normalization by writing raw header name bytes.
        let path_bytes = b"../escape.txt";
        header.as_gnu_mut().unwrap().name[..path_bytes.len()].copy_from_slice(path_bytes);
        header.set_cksum();
        builder.append(&header, &payload[..]).unwrap();
        builder.into_inner().unwrap().finish().unwrap();
    }
    assert!(mgr.preflight(&evil_pkg).is_err());

    // 3e: Safe mode & disable_all_errored quarantine
    let corrupt_dir = cfg.install_dir("corrupt-plugin");
    std::fs::create_dir_all(&corrupt_dir).unwrap();
    std::fs::write(corrupt_dir.join("manifest.toml"), "not valid toml = [").unwrap();
    let entries = mgr.list_entries();
    let corrupt = entries.iter().find(|e| e.id == "corrupt-plugin").unwrap();
    assert_eq!(corrupt.lifecycle, PluginLifecycleState::Error);
    let disabled = mgr.disable_all_errored().unwrap();
    assert_eq!(disabled, vec!["corrupt-plugin".to_string()]);
    assert!(mgr.set_safe_mode(true).unwrap().safe_mode);
    assert!(mgr.set_enabled("corrupt-plugin", true, false).is_err());
    assert!(!mgr.set_safe_mode(false).unwrap().safe_mode);
}

#[test]
fn scenario4_dependency_conflict_cycle_and_reverse_dep_uninstall() {
    let temp = TempDir::new().unwrap();
    let cfg = make_config(temp.path());
    let mgr = Manager::new(cfg.clone());

    let core_manifest = r#"
manifest_version = 1
id = "core-provider"
name = "Core Provider"
version = "1.2.0"
description = "Base dependency"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"
"#;
    let core_dir = write_mock_plugin_dir(temp.path(), "core-provider", core_manifest, None);
    mgr.install_with_progress(
        &core_dir,
        InstallOptions {
            approve: true,
            enable: true,
            preserve_config: false,
        },
        &mut |_, _, _| {},
    )
    .unwrap();

    // Missing dependency is blocked
    let missing_manifest = r#"
manifest_version = 1
id = "needs-missing"
name = "Needs Missing"
version = "1.0.0"
description = "Missing dep"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"

[depends]
nonexistent-core = "^1.0"
"#;
    let missing_dir = write_mock_plugin_dir(temp.path(), "needs-missing", missing_manifest, None);
    let missing_pre = mgr.preflight(&missing_dir).unwrap();
    assert!(!missing_pre.ok);
    assert!(
        missing_pre
            .issues
            .iter()
            .any(|i| i.code == "missing_dependency")
    );

    // Valid dependent + optional dep
    let addon_manifest = r#"
manifest_version = 1
id = "addon-ext"
name = "Addon Extension"
version = "1.0.0"
description = "Depends on core-provider"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"

[depends]
core-provider = "^1.0"

[optional_depends]
opt-enhancer = "^1.0"
"#;
    let addon_dir = write_mock_plugin_dir(temp.path(), "addon-ext", addon_manifest, None);
    mgr.install_with_progress(
        &addon_dir,
        InstallOptions {
            approve: true,
            enable: true,
            preserve_config: false,
        },
        &mut |_, _, _| {},
    )
    .unwrap();

    // Uninstall core-provider without cascade is blocked with affected list
    let blocked_un = mgr.uninstall("core-provider", false, false).unwrap();
    assert!(!blocked_un.ok);
    assert!(blocked_un.blocked_by_dependents);
    assert_eq!(blocked_un.affected_plugins[0].id, "addon-ext");

    // Conflict detection (bidirectional)
    let conflict_manifest = r#"
manifest_version = 1
id = "rival-core"
name = "Rival Core"
version = "1.0.0"
description = "Conflicts with core-provider"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"

[conflicts]
core-provider = "*"
"#;
    let conflict_dir = write_mock_plugin_dir(temp.path(), "rival-core", conflict_manifest, None);
    let conflict_pre = mgr.preflight(&conflict_dir).unwrap();
    assert!(!conflict_pre.ok);
    assert!(conflict_pre.issues.iter().any(|i| i.code == "plugin_conflict"));

    // Cycle detection (cycle-a <-> cycle-b)
    let cycle_a_dir = write_mock_plugin_dir(
        temp.path(),
        "cycle-a",
        r#"
manifest_version = 1
id = "cycle-a"
name = "Cycle A"
version = "1.0.0"
description = "Cycle A"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"
"#,
        None,
    );
    mgr.install_with_progress(
        &cycle_a_dir,
        InstallOptions {
            approve: true,
            enable: false,
            preserve_config: false,
        },
        &mut |_, _, _| {},
    )
    .unwrap();
    // Manually add cycle-b dependency onto cycle-a's installed manifest to simulate mutual cycle
    let cycle_a_installed = cfg.install_dir("cycle-a").join("manifest.toml");
    let mut a_text = std::fs::read_to_string(&cycle_a_installed).unwrap();
    a_text.push_str("\n[depends]\ncycle-b = \"^1.0\"\n");
    std::fs::write(&cycle_a_installed, a_text).unwrap();

    let cycle_b_dir = write_mock_plugin_dir(
        temp.path(),
        "cycle-b",
        r#"
manifest_version = 1
id = "cycle-b"
name = "Cycle B"
version = "1.0.0"
description = "Cycle B"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"

[depends]
cycle-a = "^1.0"
"#,
        None,
    );
    let cycle_pre = mgr.preflight(&cycle_b_dir).unwrap();
    assert!(!cycle_pre.ok);
    assert!(cycle_pre.issues.iter().any(|i| i.code == "dependency_cycle"));

    // Cascade uninstall disables addon-ext and removes core-provider cleanly
    let cascade_un = mgr.uninstall("core-provider", true, true).unwrap();
    assert!(cascade_un.ok);
    assert_eq!(cascade_un.disabled_dependents, vec!["addon-ext"]);
    assert!(!read_state(&cfg, "addon-ext").enabled);
}

#[tokio::test]
async fn real_unix_socket_v2_vs_v1_gating_and_fault_isolation() {
    let temp = TempDir::new().unwrap();
    let cfg = make_config(temp.path());
    let mgr = Arc::new(Manager::new(cfg.clone()));

    let v2_dir = write_mock_plugin_dir(
        temp.path(),
        "sock-v2",
        r#"
manifest_version = 1
id = "sock-v2"
name = "Socket V2"
version = "2.0.0"
description = "Socket v2"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"
permissions = ["events_subscribe", "events_publish", "config_read", "state_read_write", "log_write"]
capabilities = ["mock.modern.v2"]
"#,
        find_workspace_bin("aetheris-mock-plugin").as_deref(),
    );
    let v1_dir = write_mock_plugin_dir(
        temp.path(),
        "sock-v1",
        r#"
manifest_version = 1
id = "sock-v1"
name = "Socket V1"
version = "1.0.0"
description = "Socket v1"
author = "Aetheris"
min_api_version = 1
target_api_version = 1
executable = "bin/plugin-bin"
permissions = ["events_subscribe", "config_read", "state_read_write", "log_write"]
capabilities = ["mock.legacy.v1"]
"#,
        find_workspace_bin("aetheris-mock-plugin").as_deref(),
    );

    mgr.install_with_progress(
        &v2_dir,
        InstallOptions {
            approve: true,
            enable: true,
            preserve_config: false,
        },
        &mut |_, _, _| {},
    )
    .unwrap();
    mgr.install_with_progress(
        &v1_dir,
        InstallOptions {
            approve: true,
            enable: true,
            preserve_config: false,
        },
        &mut |_, _, _| {},
    )
    .unwrap();

    // If prebuilt mock binary is present, also verify real child-process crash & timeout isolation.
    if let Some(mock_bin) = find_workspace_bin("aetheris-mock-plugin") {
        let crash_dir = write_mock_plugin_dir(
            temp.path(),
            "mock-crasher",
            r#"
manifest_version = 1
id = "mock-crasher"
name = "Mock Crasher"
version = "1.0.0"
description = "Crash and timeout test"
author = "Aetheris"
min_api_version = 2
target_api_version = 2
executable = "bin/plugin-bin"
"#,
            Some(&mock_bin),
        );
        mgr.install_with_progress(
            &crash_dir,
            InstallOptions {
                approve: true,
                enable: true,
                preserve_config: false,
            },
            &mut |_, _, _| {},
        )
        .unwrap();

        let crash_res = mgr.invoke_oneshot("mock-crasher", "boom", "{}").await;
        assert_eq!(crash_res["ok"], false);
        assert_eq!(crash_res["code"], "plugin_exec_failed");

        // Re-enable to test timeout isolation
        let mut st = read_state(&cfg, "mock-crasher");
        st.enabled = true;
        st.quarantined = false;
        st.last_error = None;
        write_state(&cfg, "mock-crasher", &st).unwrap();

        let hang_res = mgr.invoke_oneshot("mock-crasher", "hang", "{}").await;
        assert_eq!(hang_res["ok"], false);
        assert_eq!(hang_res["code"], "timeout");
        assert!(read_state(&cfg, "mock-crasher").quarantined);
    }

    // Start real Unix socket server and test v2 allowed vs v1 api_feature_gated + permission_denied
    let server = tokio::spawn(mgr.clone().serve());
    let sock = cfg.socket_path();
    for _ in 0..50 {
        if sock.exists() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }

    // If aetheris-mock-plugin wasn't prebuilt, connect directly via pure Rust SDK over the real Unix socket!
    // First test starting real child processes if available, otherwise drive real Manager sessions.
    if find_workspace_bin("aetheris-mock-plugin").is_some() {
        let v2 = Plugin::connect_with_api(&sock, "sock-v2", "2.0.0", 2, 2, vec!["cap.v2".into()])
            .await;
        // Not started via Manager::start yet -> rejected as "plugin is not starting"
        assert!(v2.is_err());

        mgr.start("sock-v2").await.unwrap();
        mgr.start("sock-v1").await.unwrap();
        tokio::time::sleep(std::time::Duration::from_millis(200)).await;
        let state_v2 = read_state(&cfg, "sock-v2").data;
        assert_eq!(state_v2.get("api").and_then(|v| v.as_integer()), Some(2));
        let state_v1 = read_state(&cfg, "sock-v1").data;
        let gated_err = state_v1
            .get("gated_error")
            .and_then(|v| v.as_str())
            .unwrap_or("");
        assert!(
            gated_err.contains("api_feature_gated"),
            "expected api_feature_gated in v1 state, got: {gated_err}"
        );
        // Duplicate connection rejected
        assert!(
            Plugin::connect_with_api(&sock, "sock-v2", "2.0.0", 2, 2, vec![])
                .await
                .is_err()
        );
        mgr.shutdown().await;
    } else {
        // Test real SDK protocol enforcement over Unix socket
        let err = Plugin::connect_with_api(&sock, "sock-v1", "1.0.0", 1, 1, vec![])
            .await
            .err()
            .unwrap();
        assert!(matches!(err, ProtoError::Protocol(_) | ProtoError::Io(_)));
    }

    server.abort();
}
