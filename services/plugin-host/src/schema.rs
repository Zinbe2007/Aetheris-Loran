use crate::config::PluginState;
use aetheris_plugin_protocol::{
    ApiCompatibility, Manifest, PathKind, SettingField, SettingOption, SettingType, feature_allowed,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SchemaFieldView {
    pub key: String,
    #[serde(rename = "type")]
    pub field_type: SettingType,
    pub label: String,
    pub description: String,
    pub default_value: Value,
    pub current_value: Value,
    pub min: Option<f64>,
    pub max: Option<f64>,
    pub step: Option<f64>,
    pub min_len: Option<usize>,
    pub max_len: Option<usize>,
    pub options: Vec<SettingOption>,
    pub path_kind: Option<PathKind>,
    pub required: bool,
    pub min_api_version: u32,
    pub gated_by_target_api: bool,
    pub gated_reason: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginSettingsView {
    pub plugin_id: String,
    pub plugin_name: String,
    pub target_api_version: u32,
    pub effective_api_version: u32,
    pub host_api_version: u32,
    pub fields: Vec<SchemaFieldView>,
    pub values: serde_json::Map<String, Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ValidationError {
    pub key: String,
    pub message: String,
}

fn toml_to_json(v: &toml::Value) -> Value {
    serde_json::to_value(v).unwrap_or(Value::Null)
}

fn json_to_toml(v: &Value) -> Result<toml::Value, String> {
    match v {
        Value::Null => Err("null values are not supported in TOML config".into()),
        Value::Bool(b) => Ok(toml::Value::Boolean(*b)),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                Ok(toml::Value::Integer(i))
            } else if let Some(f) = n.as_f64() {
                Ok(toml::Value::Float(f))
            } else {
                Err("invalid numeric value".into())
            }
        }
        Value::String(s) => Ok(toml::Value::String(s.clone())),
        Value::Array(arr) => {
            let mut out = Vec::with_capacity(arr.len());
            for item in arr {
                out.push(json_to_toml(item)?);
            }
            Ok(toml::Value::Array(out))
        }
        Value::Object(map) => {
            let mut table = toml::map::Map::new();
            for (k, val) in map {
                table.insert(k.clone(), json_to_toml(val)?);
            }
            Ok(toml::Value::Table(table))
        }
    }
}

fn fallback_default(field: &SettingField) -> Value {
    if let Some(d) = &field.default {
        return d.clone();
    }
    match field.field_type {
        SettingType::Boolean => Value::Bool(false),
        SettingType::Integer => serde_json::json!(field.min.map(|m| m as i64).unwrap_or(0)),
        SettingType::Number => serde_json::json!(field.min.unwrap_or(0.0)),
        SettingType::String | SettingType::Path => Value::String(String::new()),
        SettingType::Select => field
            .options
            .first()
            .map(|o| o.value.clone())
            .unwrap_or(Value::Null),
    }
}

fn field_required_api(field: &SettingField) -> u32 {
    field.min_api_version.max(field.field_type.required_host_api())
}

pub fn build_settings_view(
    manifest: &Manifest,
    state: &PluginState,
    compat: &ApiCompatibility,
) -> PluginSettingsView {
    let existing = state.config.as_table();
    let mut fields_out = Vec::new();
    let mut values_out = serde_json::Map::new();

    for field in manifest.settings_schema.fields() {
        let req_api = field_required_api(&field);
        let allowed = feature_allowed(compat.effective_api_version, req_api);
        let default_value = fallback_default(&field);
        let current_value = existing
            .and_then(|t| t.get(&field.key))
            .map(toml_to_json)
            .unwrap_or_else(|| default_value.clone());
        if allowed {
            values_out.insert(field.key.clone(), current_value.clone());
        }
        fields_out.push(SchemaFieldView {
            key: field.key.clone(),
            field_type: field.field_type,
            label: field.label.clone().unwrap_or_else(|| field.key.clone()),
            description: field.description.clone().unwrap_or_default(),
            default_value,
            current_value,
            min: field.min,
            max: field.max,
            step: field.step,
            min_len: field.min_len,
            max_len: field.max_len,
            options: field.options.clone(),
            path_kind: field.path_kind,
            required: field.required,
            min_api_version: req_api,
            gated_by_target_api: !allowed,
            gated_reason: (!allowed).then(|| {
                format!(
                    "控件「{}」需要插件目标接口 v{req_api}，当前插件 target_api_version 为 v{}，已按兼容策略忽略。",
                    field.label.as_deref().unwrap_or(&field.key),
                    compat.plugin_target_api_version
                )
            }),
        });
    }

    PluginSettingsView {
        plugin_id: manifest.id.clone(),
        plugin_name: manifest.name.clone(),
        target_api_version: compat.plugin_target_api_version,
        effective_api_version: compat.effective_api_version,
        host_api_version: compat.host_api_version,
        fields: fields_out,
        values: values_out,
    }
}

pub fn default_config_table(manifest: &Manifest, effective_api: u32) -> toml::Value {
    let mut table = toml::map::Map::new();
    for field in manifest.settings_schema.fields() {
        if !feature_allowed(effective_api, field_required_api(&field)) {
            continue;
        }
        let default = fallback_default(&field);
        if let Ok(toml_val) = json_to_toml(&default) {
            table.insert(field.key, toml_val);
        }
    }
    toml::Value::Table(table)
}

pub fn validate_and_merge_config(
    manifest: &Manifest,
    effective_api: u32,
    patch: &serde_json::Map<String, Value>,
    existing: &toml::Value,
) -> Result<toml::Value, Vec<ValidationError>> {
    let schema_fields = manifest.settings_schema.fields();
    let mut errors = Vec::new();
    let mut merged = existing.as_table().cloned().unwrap_or_default();

    for (key, value) in patch {
        let Some(field) = schema_fields.iter().find(|f| &f.key == key) else {
            errors.push(ValidationError {
                key: key.clone(),
                message: format!("未知配置项 '{key}'"),
            });
            continue;
        };
        let req_api = field_required_api(field);
        if !feature_allowed(effective_api, req_api) {
            errors.push(ValidationError {
                key: key.clone(),
                message: format!(
                    "配置项 '{key}' 需要 target_api_version >= {req_api}，当前插件仅支持 v{effective_api}"
                ),
            });
            continue;
        }
        if let Err(msg) = validate_field_value(field, value) {
            errors.push(ValidationError {
                key: key.clone(),
                message: msg,
            });
            continue;
        }
        match json_to_toml(value) {
            Ok(toml_val) => {
                merged.insert(key.clone(), toml_val);
            }
            Err(msg) => errors.push(ValidationError {
                key: key.clone(),
                message: msg,
            }),
        }
    }

    if errors.is_empty() {
        Ok(toml::Value::Table(merged))
    } else {
        Err(errors)
    }
}

fn validate_field_value(field: &SettingField, value: &Value) -> Result<(), String> {
    let label = field.label.as_deref().unwrap_or(&field.key);
    match field.field_type {
        SettingType::Boolean => {
            if !value.is_boolean() {
                return Err(format!("{label} 必须为布尔开关"));
            }
        }
        SettingType::Integer => {
            let Some(i) = value.as_i64() else {
                return Err(format!("{label} 必须为整数"));
            };
            let f = i as f64;
            if let Some(min) = field.min
                && f < min
            {
                return Err(format!("{label} 不能小于 {min}"));
            }
            if let Some(max) = field.max
                && f > max
            {
                return Err(format!("{label} 不能大于 {max}"));
            }
        }
        SettingType::Number => {
            let Some(f) = value.as_f64() else {
                return Err(format!("{label} 必须为数值"));
            };
            if !f.is_finite() {
                return Err(format!("{label} 必须为有效数值"));
            }
            if let Some(min) = field.min
                && f < min
            {
                return Err(format!("{label} 不能小于 {min}"));
            }
            if let Some(max) = field.max
                && f > max
            {
                return Err(format!("{label} 不能大于 {max}"));
            }
        }
        SettingType::String | SettingType::Path => {
            let Some(s) = value.as_str() else {
                return Err(format!("{label} 必须为文本"));
            };
            if s.contains('\0') {
                return Err(format!("{label} 包含非法空字符"));
            }
            if field.required && s.trim().is_empty() {
                return Err(format!("{label} 不能为空"));
            }
            let chars = s.chars().count();
            if let Some(min_len) = field.min_len
                && chars < min_len
            {
                return Err(format!("{label} 长度不能少于 {min_len} 个字符"));
            }
            if let Some(max_len) = field.max_len
                && chars > max_len
            {
                return Err(format!("{label} 长度不能超过 {max_len} 个字符"));
            }
        }
        SettingType::Select => {
            if !field.options.iter().any(|opt| &opt.value == value) {
                return Err(format!("{label} 的取值不在允许选项中"));
            }
        }
    }
    Ok(())
}
