use crate::archive::InspectedSource;
use crate::config::PluginState;
use aetheris_plugin_protocol::{ApiCompatibility, CompatibilityStatus, Manifest, PluginLifecycleState};
use semver::{Version, VersionReq};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum VersionRelation {
    NewInstall,
    Upgrade,
    Reinstall,
    Downgrade,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DiagnosticIssue {
    pub code: String,
    pub plugin_id: String,
    #[serde(default)]
    pub related_id: Option<String>,
    #[serde(default)]
    pub required: Option<String>,
    #[serde(default)]
    pub found: Option<String>,
    pub message: String,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AffectedPlugin {
    pub id: String,
    pub name: String,
    pub version: Version,
    pub required_range: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InstalledRecord {
    pub id: String,
    pub manifest: Option<Manifest>,
    pub manifest_error: Option<String>,
    pub state: PluginState,
    pub lifecycle: PluginLifecycleState,
    pub compatibility: Option<ApiCompatibility>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ManifestSummary {
    pub id: String,
    pub name: String,
    pub version: Version,
    pub description: String,
    pub author: String,
    pub license: Option<String>,
    pub icon: Option<String>,
    pub min_api_version: u32,
    pub target_api_version: u32,
    pub permissions: Vec<aetheris_plugin_protocol::Permission>,
    pub confirmation_permissions: Vec<aetheris_plugin_protocol::Permission>,
    pub capabilities: Vec<String>,
    pub entrypoints: Vec<aetheris_plugin_protocol::EntrypointDecl>,
    pub depends: BTreeMap<String, String>,
    pub optional_depends: BTreeMap<String, String>,
    pub conflicts: BTreeMap<String, String>,
    pub default_enabled: bool,
    pub has_settings_schema: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PreflightReport {
    pub ok: bool,
    pub source: String,
    pub source_kind: String,
    pub archive_sha256: Option<String>,
    pub executable_sha256: String,
    pub checksum_verified: bool,
    pub manifest: ManifestSummary,
    pub compatibility: ApiCompatibility,
    pub relation: VersionRelation,
    pub existing_version: Option<Version>,
    pub issues: Vec<DiagnosticIssue>,
    pub warnings: Vec<DiagnosticIssue>,
}

pub fn summarize_manifest(manifest: &Manifest) -> ManifestSummary {
    let min_api_version = manifest.resolved_min_api().unwrap_or(0);
    let target_api_version = manifest.resolved_target_api().unwrap_or(min_api_version);
    ManifestSummary {
        id: manifest.id.clone(),
        name: manifest.name.clone(),
        version: manifest.version.clone(),
        description: manifest.description.clone(),
        author: manifest.author.clone(),
        license: manifest.license.clone(),
        icon: manifest.icon.clone(),
        min_api_version,
        target_api_version,
        permissions: manifest.permissions.clone(),
        confirmation_permissions: manifest
            .permissions
            .iter()
            .copied()
            .filter(|p| p.requires_confirmation())
            .collect(),
        capabilities: manifest.capabilities.clone(),
        entrypoints: manifest.entrypoints.clone(),
        depends: manifest
            .depends
            .iter()
            .map(|(k, v)| (k.clone(), v.to_string()))
            .collect(),
        optional_depends: manifest
            .optional_depends
            .iter()
            .map(|(k, v)| (k.clone(), v.to_string()))
            .collect(),
        conflicts: manifest
            .conflicts
            .iter()
            .map(|(k, v)| (k.clone(), v.to_string()))
            .collect(),
        default_enabled: manifest.default_enabled,
        has_settings_schema: !manifest.settings_schema.fields().is_empty(),
    }
}

pub fn check_preflight(
    source_label: &str,
    inspected: &InspectedSource,
    installed: &BTreeMap<String, InstalledRecord>,
    require_signature: bool,
) -> PreflightReport {
    let manifest = &inspected.manifest;
    let compat = manifest.compatibility().unwrap_or_else(|e| ApiCompatibility {
        status: CompatibilityStatus::DeprecatedApiUnsupported,
        allowed: false,
        host_api_version: aetheris_plugin_protocol::HOST_API_VERSION,
        min_supported_api_version: aetheris_plugin_protocol::MIN_SUPPORTED_API_VERSION,
        plugin_min_api_version: 0,
        plugin_target_api_version: 0,
        effective_api_version: 0,
        code: "invalid_api".into(),
        reason: e.to_string(),
        gated_features: vec![],
    });

    let mut issues = Vec::new();
    let mut warnings = Vec::new();

    if !compat.allowed {
        issues.push(DiagnosticIssue {
            code: compat.code.clone(),
            plugin_id: manifest.id.clone(),
            related_id: None,
            required: Some(format!("min_api_version={}", compat.plugin_min_api_version)),
            found: Some(format!(
                "host_api_version={} (min_supported={})",
                compat.host_api_version, compat.min_supported_api_version
            )),
            message: compat.reason.clone(),
        });
    } else if compat.status == CompatibilityStatus::LegacyApi {
        warnings.push(DiagnosticIssue {
            code: "legacy_api".into(),
            plugin_id: manifest.id.clone(),
            related_id: None,
            required: Some(format!("target_api_version={}", compat.plugin_target_api_version)),
            found: Some(format!("host_api_version={}", compat.host_api_version)),
            message: compat.reason.clone(),
        });
    }

    if require_signature && manifest.signature.is_none() {
        issues.push(DiagnosticIssue {
            code: "signature_required".into(),
            plugin_id: manifest.id.clone(),
            related_id: None,
            required: Some("ed25519".into()),
            found: Some("none".into()),
            message: "宿主策略要求有效签名，但该插件包未提供签名。".into(),
        });
    }
    if manifest.signature.is_some() {
        issues.push(DiagnosticIssue {
            code: "signature_unverified".into(),
            plugin_id: manifest.id.clone(),
            related_id: None,
            required: Some("trusted_signature".into()),
            found: Some("unverified".into()),
            message: "宿主尚未配置受信任签名公钥库，已签名包暂被拦截以防未验签执行。".into(),
        });
    }

    let (relation, existing_version) = match installed.get(&manifest.id) {
        Some(existing) => {
            let old_ver = existing
                .manifest
                .as_ref()
                .map(|m| m.version.clone())
                .or_else(|| existing.state.installed_version.clone());
            match old_ver {
                Some(ref v) if manifest.version > *v => {
                    (VersionRelation::Upgrade, Some(v.clone()))
                }
                Some(ref v) if manifest.version < *v => {
                    warnings.push(DiagnosticIssue {
                        code: "downgrade".into(),
                        plugin_id: manifest.id.clone(),
                        related_id: None,
                        required: Some(manifest.version.to_string()),
                        found: Some(v.to_string()),
                        message: format!(
                            "当前已安装更高版本 v{v}，继续安装 v{} 将执行降级。",
                            manifest.version
                        ),
                    });
                    (VersionRelation::Downgrade, Some(v.clone()))
                }
                Some(v) => (VersionRelation::Reinstall, Some(v)),
                None => (VersionRelation::Reinstall, None),
            }
        }
        None => (VersionRelation::NewInstall, None),
    };

    // Build candidate map for dependency/conflict/cycle evaluation.
    check_dependencies_and_conflicts(
        manifest,
        installed,
        false,
        &mut issues,
        &mut warnings,
    );

    if let Some(cycle) = detect_cycle_with_candidate(manifest, installed) {
        issues.push(DiagnosticIssue {
            code: "dependency_cycle".into(),
            plugin_id: manifest.id.clone(),
            related_id: None,
            required: None,
            found: Some(cycle.join(" -> ")),
            message: format!("检测到循环依赖：{}", cycle.join(" -> ")),
        });
    }

    PreflightReport {
        ok: issues.is_empty(),
        source: source_label.into(),
        source_kind: inspected.source_kind.clone(),
        archive_sha256: inspected.archive_sha256.clone(),
        executable_sha256: inspected.executable_sha256.clone(),
        checksum_verified: inspected.checksum_verified,
        manifest: summarize_manifest(manifest),
        compatibility: compat,
        relation,
        existing_version,
        issues,
        warnings,
    }
}

/// Validate all dependencies, optional dependencies, conflicts, and cycles before enabling an installed plugin.
pub fn check_enable(
    manifest: &Manifest,
    installed: &BTreeMap<String, InstalledRecord>,
) -> Result<(), Vec<DiagnosticIssue>> {
    let mut issues = Vec::new();
    let mut warnings = Vec::new();
    if let Ok(compat) = manifest.compatibility()
        && !compat.allowed
    {
        issues.push(DiagnosticIssue {
            code: compat.code,
            plugin_id: manifest.id.clone(),
            related_id: None,
            required: Some(format!("min_api_version={}", compat.plugin_min_api_version)),
            found: Some(format!("host_api_version={}", compat.host_api_version)),
            message: compat.reason,
        });
    }
    check_dependencies_and_conflicts(manifest, installed, true, &mut issues, &mut warnings);
    if let Some(cycle) = detect_cycle_with_candidate(manifest, installed) {
        issues.push(DiagnosticIssue {
            code: "dependency_cycle".into(),
            plugin_id: manifest.id.clone(),
            related_id: None,
            required: None,
            found: Some(cycle.join(" -> ")),
            message: format!("检测到循环依赖：{}", cycle.join(" -> ")),
        });
    }
    if issues.is_empty() {
        Ok(())
    } else {
        Err(issues)
    }
}

fn check_dependencies_and_conflicts(
    manifest: &Manifest,
    installed: &BTreeMap<String, InstalledRecord>,
    require_enabled: bool,
    issues: &mut Vec<DiagnosticIssue>,
    warnings: &mut Vec<DiagnosticIssue>,
) {
    for (dep_id, req) in &manifest.depends {
        check_required_dep(&manifest.id, dep_id, req, installed, require_enabled, issues);
    }

    for (opt_id, req) in &manifest.optional_depends {
        if let Some(rec) = installed.get(opt_id)
            && let Some(dep_manifest) = &rec.manifest
            && !req.matches(&dep_manifest.version)
        {
            warnings.push(DiagnosticIssue {
                code: "optional_dependency_mismatch".into(),
                plugin_id: manifest.id.clone(),
                related_id: Some(opt_id.clone()),
                required: Some(req.to_string()),
                found: Some(dep_manifest.version.to_string()),
                message: format!(
                    "可选依赖 {opt_id} 版本为 {}，未满足建议范围 {req}。",
                    dep_manifest.version
                ),
            });
        }
    }

    // Forward conflict declarations: candidate conflicts with installed plugins.
    for (conflict_id, req) in &manifest.conflicts {
        if let Some(rec) = installed.get(conflict_id)
            && let Some(other_manifest) = &rec.manifest
            && req.matches(&other_manifest.version)
            && (!require_enabled || rec.state.enabled)
        {
            issues.push(DiagnosticIssue {
                code: "plugin_conflict".into(),
                plugin_id: manifest.id.clone(),
                related_id: Some(conflict_id.clone()),
                required: Some(format!("not {req}")),
                found: Some(other_manifest.version.to_string()),
                message: format!(
                    "插件「{}」与已安装插件「{}」({}) 存在互斥冲突（冲突约束 {req}）。",
                    manifest.id, other_manifest.name, other_manifest.version
                ),
            });
        }
    }

    // Reverse conflict declarations: already-installed plugins declare conflict with candidate.
    for (other_id, rec) in installed {
        if other_id == &manifest.id {
            continue;
        }
        if require_enabled && !rec.state.enabled {
            continue;
        }
        if let Some(other_manifest) = &rec.manifest
            && let Some(req) = other_manifest.conflicts.get(&manifest.id)
            && req.matches(&manifest.version)
        {
            issues.push(DiagnosticIssue {
                code: "plugin_conflict".into(),
                plugin_id: manifest.id.clone(),
                related_id: Some(other_id.clone()),
                required: Some(format!("conflicts declared by {other_id}: {req}")),
                found: Some(manifest.version.to_string()),
                message: format!(
                    "已安装插件「{}」声明与「{}」({}) 互斥（冲突范围 {req}）。",
                    other_manifest.name, manifest.id, manifest.version
                ),
            });
        }
    }
}

fn check_required_dep(
    plugin_id: &str,
    dep_id: &str,
    req: &VersionReq,
    installed: &BTreeMap<String, InstalledRecord>,
    require_enabled: bool,
    issues: &mut Vec<DiagnosticIssue>,
) {
    let Some(rec) = installed.get(dep_id) else {
        issues.push(DiagnosticIssue {
            code: "missing_dependency".into(),
            plugin_id: plugin_id.into(),
            related_id: Some(dep_id.into()),
            required: Some(req.to_string()),
            found: None,
            message: format!("缺少前置插件 {dep_id}（要求 {req}）"),
        });
        return;
    };
    let Some(dep_manifest) = &rec.manifest else {
        issues.push(DiagnosticIssue {
            code: "corrupt_dependency".into(),
            plugin_id: plugin_id.into(),
            related_id: Some(dep_id.into()),
            required: Some(req.to_string()),
            found: rec.manifest_error.clone(),
            message: format!("依赖插件 {dep_id} 状态损坏，无法满足 {plugin_id} 的依赖。"),
        });
        return;
    };
    if !req.matches(&dep_manifest.version) {
        issues.push(DiagnosticIssue {
            code: "dependency_version_mismatch".into(),
            plugin_id: plugin_id.into(),
            related_id: Some(dep_id.into()),
            required: Some(req.to_string()),
            found: Some(dep_manifest.version.to_string()),
            message: format!(
                "插件 {plugin_id} 需要 {dep_id} {req}，但当前已安装版本为 {}。",
                dep_manifest.version
            ),
        });
    }
    if matches!(
        rec.lifecycle,
        PluginLifecycleState::DeprecatedApiUnsupported | PluginLifecycleState::Error
    ) {
        issues.push(DiagnosticIssue {
            code: "dependency_unusable".into(),
            plugin_id: plugin_id.into(),
            related_id: Some(dep_id.into()),
            required: Some("compatible".into()),
            found: Some(format!("{:?}", rec.lifecycle)),
            message: format!("依赖插件 {dep_id} 处于不可用或异常状态。"),
        });
    } else if require_enabled && !rec.state.enabled {
        issues.push(DiagnosticIssue {
            code: "dependency_disabled".into(),
            plugin_id: plugin_id.into(),
            related_id: Some(dep_id.into()),
            required: Some("enabled".into()),
            found: Some("disabled".into()),
            message: format!("依赖插件 {dep_id} 已安装但未启用，请先启用 {dep_id}。"),
        });
    }
}

pub fn detect_cycle_with_candidate(
    candidate: &Manifest,
    installed: &BTreeMap<String, InstalledRecord>,
) -> Option<Vec<String>> {
    let mut graph: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for (id, rec) in installed {
        if let Some(m) = &rec.manifest {
            graph.insert(id.clone(), m.depends.keys().cloned().collect());
        }
    }
    graph.insert(
        candidate.id.clone(),
        candidate.depends.keys().cloned().collect(),
    );
    detect_cycles(&graph)
}

pub fn detect_cycles(graph: &BTreeMap<String, Vec<String>>) -> Option<Vec<String>> {
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Color {
        White,
        Gray,
        Black,
    }
    let mut color: BTreeMap<String, Color> = graph
        .keys()
        .map(|k| (k.clone(), Color::White))
        .collect();
    let mut stack: Vec<String> = Vec::new();

    fn dfs(
        node: &str,
        graph: &BTreeMap<String, Vec<String>>,
        color: &mut BTreeMap<String, Color>,
        stack: &mut Vec<String>,
    ) -> Option<Vec<String>> {
        color.insert(node.to_string(), Color::Gray);
        stack.push(node.to_string());
        if let Some(neighbors) = graph.get(node) {
            for next in neighbors {
                match color.get(next).copied().unwrap_or(Color::White) {
                    Color::Gray => {
                        let start = stack.iter().position(|n| n == next).unwrap_or(0);
                        let mut cycle = stack[start..].to_vec();
                        cycle.push(next.clone());
                        return Some(cycle);
                    }
                    Color::White if graph.contains_key(next) => {
                        if let Some(cycle) = dfs(next, graph, color, stack) {
                            return Some(cycle);
                        }
                    }
                    _ => {}
                }
            }
        }
        stack.pop();
        color.insert(node.to_string(), Color::Black);
        None
    }

    let keys: Vec<String> = graph.keys().cloned().collect();
    for k in keys {
        if color.get(&k).copied() == Some(Color::White)
            && let Some(cycle) = dfs(&k, graph, &mut color, &mut stack)
        {
            return Some(cycle);
        }
    }
    None
}

/// Find plugins that directly or transitively depend on `target_id`.
/// When `include_disabled` is true, disabled dependents are also returned so
/// uninstall never leaves orphaned broken dependencies behind.
pub fn find_reverse_dependents_with_mode(
    target_id: &str,
    installed: &BTreeMap<String, InstalledRecord>,
    include_disabled: bool,
) -> Vec<AffectedPlugin> {
    let mut affected = Vec::new();
    let mut queue = vec![target_id.to_string()];
    let mut seen = BTreeSet::from([target_id.to_string()]);

    while let Some(current) = queue.pop() {
        for (id, rec) in installed {
            if seen.contains(id) || (!include_disabled && !rec.state.enabled) {
                continue;
            }
            if let Some(m) = &rec.manifest
                && let Some(req) = m.depends.get(&current)
            {
                seen.insert(id.clone());
                queue.push(id.clone());
                affected.push(AffectedPlugin {
                    id: id.clone(),
                    name: m.name.clone(),
                    version: m.version.clone(),
                    required_range: req.to_string(),
                    enabled: rec.state.enabled,
                });
            }
        }
    }
    affected
}

/// Find all currently enabled plugins that directly or transitively depend on `target_id`.
pub fn find_reverse_dependents(
    target_id: &str,
    installed: &BTreeMap<String, InstalledRecord>,
) -> Vec<AffectedPlugin> {
    find_reverse_dependents_with_mode(target_id, installed, false)
}

/// Find all installed plugins (enabled or disabled) that depend on `target_id`.
pub fn find_all_reverse_dependents(
    target_id: &str,
    installed: &BTreeMap<String, InstalledRecord>,
) -> Vec<AffectedPlugin> {
    find_reverse_dependents_with_mode(target_id, installed, true)
}

/// Verify that a set of plugin manifests has no duplicate IDs and resolves cleanly.
pub fn validate_collection_unique_ids(manifests: &[Manifest]) -> Result<(), Box<DiagnosticIssue>> {
    let mut seen = BTreeSet::new();
    for m in manifests {
        if !seen.insert(m.id.clone()) {
            return Err(Box::new(DiagnosticIssue {
                code: "duplicate_plugin_id".into(),
                plugin_id: m.id.clone(),
                related_id: None,
                required: None,
                found: Some(m.version.to_string()),
                message: format!("检测到重复的插件 ID：{}", m.id),
            }));
        }
    }
    Ok(())
}
