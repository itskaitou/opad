use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::HashSet;

pub const MAX_CATALOG_BYTES: usize = 512 * 1024;
pub const MAX_MANIFEST_BYTES: usize = 64 * 1024;
pub const MAX_COLORS_TOML_BYTES: usize = 256 * 1024;
pub const MAX_SLUG_LEN: usize = 64;
pub const SUPPORTED_SCHEMA_VERSION: u32 = 1;

#[derive(uniffi::Error, thiserror::Error, Debug, Clone, PartialEq, Eq)]
pub enum PluginError {
    #[error("Invalid JSON: {detail}")]
    InvalidJson { detail: String },
    #[error("Unsupported plugin catalog schema version: {version}")]
    UnsupportedSchemaVersion { version: u32 },
    #[error("Payload exceeds maximum allowed size of {max_bytes} bytes")]
    PayloadTooLarge { max_bytes: u64 },
    #[error("Invalid plugin slug '{slug}': {reason}")]
    InvalidSlug { slug: String, reason: String },
    #[error("Invalid plugin manifest: {detail}")]
    InvalidManifest { detail: String },
    #[error("Invalid colors.toml: {detail}")]
    InvalidColorsToml { detail: String },
    #[error("Configuration error: {detail}")]
    ConfigError { detail: String },
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum PluginKind {
    Theme,
    Widget,
    WebApp,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginWidgetSpec {
    pub name: String,
    pub exec: String,
    #[serde(default, alias = "return-type")]
    pub return_type: Option<String>,
    #[serde(default)]
    pub interval: Option<u32>,
    #[serde(default, alias = "on-click")]
    pub on_click: Option<String>,
    #[serde(default, alias = "on-click-right")]
    pub on_click_right: Option<String>,
    #[serde(default)]
    pub format: Option<String>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginWebAppSpec {
    pub name: String,
    pub url: String,
    #[serde(default)]
    pub icon: Option<String>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginManifest {
    pub slug: String,
    pub name: String,
    pub kind: PluginKind,
    pub version: String,
    pub author: String,
    pub summary: String,
    #[serde(default)]
    pub icon: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub colors_toml: Option<String>,
    #[serde(default)]
    pub widget: Option<PluginWidgetSpec>,
    #[serde(default)]
    pub web_app: Option<PluginWebAppSpec>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginCatalog {
    pub schema_version: u32,
    pub catalog_url: String,
    pub plugins: Vec<PluginManifest>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct PluginInstallResult {
    pub updated_config_json: String,
    pub theme_slug: Option<String>,
    pub theme_colors_toml: Option<String>,
    pub installed_slugs: Vec<String>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct PluginRemoveResult {
    pub updated_config_json: String,
    pub remove_theme_slug: Option<String>,
    pub installed_slugs: Vec<String>,
}

/// Validates a plugin slug: lowercase ASCII `[a-z0-9-]`, non-empty, 1..=64 chars,
/// no leading/trailing hyphen, no path separators or traversal (`..`, `/`, `\`).
#[uniffi::export]
pub fn validate_plugin_slug(slug: String) -> Result<String, PluginError> {
    if slug.is_empty() {
        return Err(PluginError::InvalidSlug {
            slug,
            reason: "slug must not be empty".to_string(),
        });
    }
    if slug.len() > MAX_SLUG_LEN {
        return Err(PluginError::InvalidSlug {
            slug,
            reason: format!("slug exceeds {MAX_SLUG_LEN} characters"),
        });
    }
    if slug.contains("..") || slug.contains('/') || slug.contains('\\') {
        return Err(PluginError::InvalidSlug {
            slug,
            reason: "path traversal or path separators are forbidden".to_string(),
        });
    }
    if slug.starts_with('-') || slug.ends_with('-') {
        return Err(PluginError::InvalidSlug {
            slug,
            reason: "slug must start and end with an ASCII letter or digit".to_string(),
        });
    }
    if !slug
        .bytes()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
    {
        return Err(PluginError::InvalidSlug {
            slug,
            reason: "slug may only contain lowercase letters, digits, and hyphens".to_string(),
        });
    }
    Ok(slug)
}

fn is_valid_hex_color(value: &str) -> bool {
    let bytes = value.as_bytes();
    bytes.len() == 7 && bytes[0] == b'#' && bytes[1..].iter().all(|b| b.is_ascii_hexdigit())
}

/// Validates an Omarchy `colors.toml` theme palette.
/// Requires valid `#RRGGBB` hex colors for `background`, `foreground`, `accent`, and `color0`..=`color15`.
#[uniffi::export]
pub fn validate_colors_toml(toml_text: String) -> Result<(), PluginError> {
    if toml_text.len() > MAX_COLORS_TOML_BYTES {
        return Err(PluginError::PayloadTooLarge {
            max_bytes: MAX_COLORS_TOML_BYTES as u64,
        });
    }
    let table: toml::Table =
        toml::from_str(&toml_text).map_err(|e| PluginError::InvalidColorsToml {
            detail: format!("TOML syntax error: {e}"),
        })?;

    let mut required: Vec<String> = vec![
        "background".to_string(),
        "foreground".to_string(),
        "accent".to_string(),
    ];
    for i in 0..16 {
        required.push(format!("color{i}"));
    }

    for key in &required {
        let Some(val) = table.get(key) else {
            return Err(PluginError::InvalidColorsToml {
                detail: format!("missing required key '{key}'"),
            });
        };
        let Some(s) = val.as_str() else {
            return Err(PluginError::InvalidColorsToml {
                detail: format!("key '{key}' must be a #RRGGBB string"),
            });
        };
        if !is_valid_hex_color(s) {
            return Err(PluginError::InvalidColorsToml {
                detail: format!("key '{key}' has invalid hex color '{s}' (expected #RRGGBB)"),
            });
        }
    }

    if let Some(mode) = table.get("mode") {
        match mode.as_str() {
            Some("dark") | Some("light") => {}
            _ => {
                return Err(PluginError::InvalidColorsToml {
                    detail: "optional 'mode' must be \"dark\" or \"light\"".to_string(),
                });
            }
        }
    }

    let optional_color_keys = [
        "cursor",
        "selection",
        "selection_background",
        "selection_foreground",
        "lighter_background",
        "dark_foreground",
        "muted",
        "border",
        "background_alt",
    ];
    for key in optional_color_keys {
        if let Some(val) = table.get(key) {
            let Some(s) = val.as_str() else {
                return Err(PluginError::InvalidColorsToml {
                    detail: format!("key '{key}' must be a #RRGGBB string"),
                });
            };
            if !is_valid_hex_color(s) {
                return Err(PluginError::InvalidColorsToml {
                    detail: format!(
                        "key '{key}' has invalid hex color '{s}' (expected #RRGGBB)"
                    ),
                });
            }
        }
    }

    Ok(())
}

fn validate_manifest(manifest: &PluginManifest) -> Result<(), PluginError> {
    validate_plugin_slug(manifest.slug.clone())?;
    if manifest.name.trim().is_empty() {
        return Err(PluginError::InvalidManifest {
            detail: "plugin name must not be empty".to_string(),
        });
    }
    if manifest.version.trim().is_empty() {
        return Err(PluginError::InvalidManifest {
            detail: "plugin version must not be empty".to_string(),
        });
    }
    if manifest.author.trim().is_empty() {
        return Err(PluginError::InvalidManifest {
            detail: "plugin author must not be empty".to_string(),
        });
    }
    if manifest.summary.trim().is_empty() {
        return Err(PluginError::InvalidManifest {
            detail: "plugin summary must not be empty".to_string(),
        });
    }

    match manifest.kind {
        PluginKind::Theme => {
            let Some(ref colors) = manifest.colors_toml else {
                return Err(PluginError::InvalidManifest {
                    detail: "theme plugin must include 'colorsToml'".to_string(),
                });
            };
            validate_colors_toml(colors.clone())?;
        }
        PluginKind::Widget => {
            let Some(ref widget) = manifest.widget else {
                return Err(PluginError::InvalidManifest {
                    detail: "widget plugin must include 'widget' specification".to_string(),
                });
            };
            let canonical = canonical_widget_name(&widget.name);
            if canonical.is_empty() {
                return Err(PluginError::InvalidManifest {
                    detail: "widget name must not be empty".to_string(),
                });
            }
            if widget.exec.trim().is_empty() {
                return Err(PluginError::InvalidManifest {
                    detail: "widget exec command must not be empty".to_string(),
                });
            }
            if let Some(interval) = widget.interval {
                if interval == 0 || interval > 86_400 {
                    return Err(PluginError::InvalidManifest {
                        detail: "widget interval must be between 1 and 86400 seconds".to_string(),
                    });
                }
            }
        }
        PluginKind::WebApp => {
            let Some(ref app) = manifest.web_app else {
                return Err(PluginError::InvalidManifest {
                    detail: "web-app plugin must include 'webApp' specification".to_string(),
                });
            };
            if app.name.trim().is_empty() {
                return Err(PluginError::InvalidManifest {
                    detail: "webApp name must not be empty".to_string(),
                });
            }
            let url = app.url.trim();
            if !(url.starts_with("https://") || url.starts_with("http://")) || url.len() <= 8 {
                return Err(PluginError::InvalidManifest {
                    detail: format!(
                        "webApp url must start with http:// or https:// (got '{url}')"
                    ),
                });
            }
        }
    }
    Ok(())
}

/// Parses and validates a versioned `catalog/plugins.json` payload.
#[uniffi::export]
pub fn parse_plugin_catalog(raw_json: String) -> Result<PluginCatalog, PluginError> {
    if raw_json.len() > MAX_CATALOG_BYTES {
        return Err(PluginError::PayloadTooLarge {
            max_bytes: MAX_CATALOG_BYTES as u64,
        });
    }
    let catalog: PluginCatalog =
        serde_json::from_str(&raw_json).map_err(|e| PluginError::InvalidJson {
            detail: e.to_string(),
        })?;
    if catalog.schema_version != SUPPORTED_SCHEMA_VERSION {
        return Err(PluginError::UnsupportedSchemaVersion {
            version: catalog.schema_version,
        });
    }
    let mut seen_slugs = HashSet::new();
    for plugin in &catalog.plugins {
        validate_manifest(plugin)?;
        if !seen_slugs.insert(plugin.slug.clone()) {
            return Err(PluginError::InvalidManifest {
                detail: format!("duplicate plugin slug '{}'", plugin.slug),
            });
        }
    }
    Ok(catalog)
}

/// Parses and validates a single plugin manifest JSON payload (for "Install from URL").
#[uniffi::export]
pub fn parse_plugin_manifest(raw_json: String) -> Result<PluginManifest, PluginError> {
    if raw_json.len() > MAX_MANIFEST_BYTES {
        return Err(PluginError::PayloadTooLarge {
            max_bytes: MAX_MANIFEST_BYTES as u64,
        });
    }
    let manifest: PluginManifest =
        serde_json::from_str(&raw_json).map_err(|e| PluginError::InvalidJson {
            detail: e.to_string(),
        })?;
    validate_manifest(&manifest)?;
    Ok(manifest)
}

fn canonical_widget_name(name: &str) -> String {
    let trimmed = name.trim();
    if trimmed.to_ascii_lowercase().starts_with("custom/") {
        trimmed["custom/".len()..].to_string()
    } else {
        trimmed.to_string()
    }
}

fn parse_config_object(config_json: &str) -> Result<Map<String, Value>, PluginError> {
    if config_json.trim().is_empty() {
        return Ok(Map::new());
    }
    let value: Value =
        serde_json::from_str(config_json).map_err(|e| PluginError::ConfigError {
            detail: format!("invalid omarchy-pad.json: {e}"),
        })?;
    match value {
        Value::Object(map) => Ok(map),
        _ => Err(PluginError::ConfigError {
            detail: "omarchy-pad.json root must be a JSON object".to_string(),
        }),
    }
}

fn read_installed_slugs(root: &Map<String, Value>) -> Vec<String> {
    root.get("plugins")
        .and_then(|v| v.as_object())
        .and_then(|p| p.get("installed"))
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str().map(|s| s.to_string()))
                .collect()
        })
        .unwrap_or_default()
}

fn write_installed_slugs(root: &mut Map<String, Value>, slugs: &[String]) {
    let plugins_entry = root
        .entry("plugins".to_string())
        .or_insert_with(|| Value::Object(Map::new()));
    if !plugins_entry.is_object() {
        *plugins_entry = Value::Object(Map::new());
    }
    if let Some(obj) = plugins_entry.as_object_mut() {
        obj.insert(
            "installed".to_string(),
            Value::Array(slugs.iter().cloned().map(Value::String).collect()),
        );
    }
}

fn widget_spec_to_json(spec: &PluginWidgetSpec) -> Value {
    let mut obj = Map::new();
    obj.insert(
        "name".to_string(),
        Value::String(canonical_widget_name(&spec.name)),
    );
    obj.insert("exec".to_string(), Value::String(spec.exec.clone()));
    if let Some(ref rt) = spec.return_type {
        obj.insert("return-type".to_string(), Value::String(rt.clone()));
    }
    if let Some(interval) = spec.interval {
        obj.insert("interval".to_string(), Value::Number(interval.into()));
    }
    if let Some(ref on_click) = spec.on_click {
        obj.insert("on-click".to_string(), Value::String(on_click.clone()));
    }
    if let Some(ref on_click_right) = spec.on_click_right {
        obj.insert(
            "on-click-right".to_string(),
            Value::String(on_click_right.clone()),
        );
    }
    if let Some(ref format) = spec.format {
        obj.insert("format".to_string(), Value::String(format.clone()));
    }
    Value::Object(obj)
}

fn upsert_widget(root: &mut Map<String, Value>, spec: &PluginWidgetSpec) {
    let target = canonical_widget_name(&spec.name).to_ascii_lowercase();
    let new_item = widget_spec_to_json(spec);

    let upsert_in_array = |arr: &mut Vec<Value>| {
        if let Some(pos) = arr.iter().position(|item| {
            item.get("name")
                .and_then(|v| v.as_str())
                .map(|n| canonical_widget_name(n).to_ascii_lowercase() == target)
                .unwrap_or(false)
        }) {
            arr[pos] = new_item.clone();
        } else {
            arr.push(new_item.clone());
        }
    };

    match root.get_mut("widgets") {
        Some(Value::Array(arr)) => upsert_in_array(arr),
        Some(Value::Object(obj)) => {
            let items = obj
                .entry("items".to_string())
                .or_insert_with(|| Value::Array(Vec::new()));
            if let Some(arr) = items.as_array_mut() {
                upsert_in_array(arr);
            } else {
                *items = Value::Array(vec![new_item]);
            }
        }
        _ => {
            root.insert("widgets".to_string(), Value::Array(vec![new_item]));
        }
    }
}

fn remove_widget(root: &mut Map<String, Value>, widget_name: &str) {
    let target = canonical_widget_name(widget_name).to_ascii_lowercase();
    let filter_fn = |item: &Value| {
        item.get("name")
            .and_then(|v| v.as_str())
            .map(|n| canonical_widget_name(n).to_ascii_lowercase() != target)
            .unwrap_or(true)
    };
    match root.get_mut("widgets") {
        Some(Value::Array(arr)) => arr.retain(filter_fn),
        Some(Value::Object(obj)) => {
            if let Some(Value::Array(arr)) = obj.get_mut("items") {
                arr.retain(filter_fn);
            }
        }
        _ => {}
    }
}

fn upsert_web_app(root: &mut Map<String, Value>, spec: &PluginWebAppSpec) {
    let mut entry = Map::new();
    entry.insert("name".to_string(), Value::String(spec.name.clone()));
    entry.insert("url".to_string(), Value::String(spec.url.clone()));
    if let Some(ref icon) = spec.icon {
        entry.insert("icon".to_string(), Value::String(icon.clone()));
    }
    let new_item = Value::Object(entry);
    let target_lower = spec.name.to_ascii_lowercase();

    let web_apps = root
        .entry("webApps".to_string())
        .or_insert_with(|| Value::Array(Vec::new()));
    if let Some(arr) = web_apps.as_array_mut() {
        if let Some(pos) = arr.iter().position(|item| {
            item.get("name")
                .and_then(|v| v.as_str())
                .map(|n| n.to_ascii_lowercase() == target_lower)
                .unwrap_or(false)
        }) {
            arr[pos] = new_item;
        } else {
            arr.push(new_item);
        }
    } else {
        *web_apps = Value::Array(vec![new_item]);
    }

    if let Some(Value::Array(removed)) = root.get_mut("removedWebApps") {
        removed.retain(|v| {
            v.as_str()
                .map(|n| n.to_ascii_lowercase() != target_lower)
                .unwrap_or(true)
        });
    }
}

fn remove_web_app(root: &mut Map<String, Value>, app_name: &str) {
    let target_lower = app_name.to_ascii_lowercase();
    if let Some(Value::Array(arr)) = root.get_mut("webApps") {
        arr.retain(|item| {
            item.get("name")
                .and_then(|v| v.as_str())
                .map(|n| n.to_ascii_lowercase() != target_lower)
                .unwrap_or(true)
        });
    }
}

/// Pure, lossless install helper: merges a validated plugin manifest into `omarchy-pad.json`
/// without clobbering any unrelated user settings, and returns theme file content when applicable.
#[uniffi::export]
pub fn install_plugin_into_config(
    config_json: String,
    manifest_json: String,
) -> Result<PluginInstallResult, PluginError> {
    let manifest = parse_plugin_manifest(manifest_json)?;
    install_plugin_manifest_into_config(config_json, manifest)
}

/// Pure, lossless install helper taking an already-parsed `PluginManifest`.
#[uniffi::export]
pub fn install_plugin_manifest_into_config(
    config_json: String,
    manifest: PluginManifest,
) -> Result<PluginInstallResult, PluginError> {
    validate_manifest(&manifest)?;
    let mut root = parse_config_object(&config_json)?;

    let mut installed = read_installed_slugs(&root);
    if !installed.iter().any(|s| s == &manifest.slug) {
        installed.push(manifest.slug.clone());
        installed.sort();
    }
    write_installed_slugs(&mut root, &installed);

    let mut theme_slug = None;
    let mut theme_colors_toml = None;

    match manifest.kind {
        PluginKind::Theme => {
            theme_slug = Some(manifest.slug.clone());
            theme_colors_toml = manifest.colors_toml.clone();
        }
        PluginKind::Widget => {
            if let Some(ref widget) = manifest.widget {
                upsert_widget(&mut root, widget);
            }
        }
        PluginKind::WebApp => {
            if let Some(ref app) = manifest.web_app {
                upsert_web_app(&mut root, app);
            }
        }
    }

    let updated_config_json =
        serde_json::to_string_pretty(&Value::Object(root)).map_err(|e| {
            PluginError::ConfigError {
                detail: e.to_string(),
            }
        })?;

    Ok(PluginInstallResult {
        updated_config_json,
        theme_slug,
        theme_colors_toml,
        installed_slugs: installed,
    })
}

/// Pure, lossless remove helper: removes a plugin from `omarchy-pad.json` without clobbering
/// unrelated user settings, and indicates if a user theme directory should be removed.
#[uniffi::export]
pub fn remove_plugin_from_config(
    config_json: String,
    slug: String,
    kind: PluginKind,
    widget_name: Option<String>,
    web_app_name: Option<String>,
) -> Result<PluginRemoveResult, PluginError> {
    let valid_slug = validate_plugin_slug(slug)?;
    let mut root = parse_config_object(&config_json)?;

    let mut installed = read_installed_slugs(&root);
    installed.retain(|s| s != &valid_slug);
    write_installed_slugs(&mut root, &installed);

    let mut remove_theme_slug = None;
    match kind {
        PluginKind::Theme => {
            remove_theme_slug = Some(valid_slug.clone());
            if root.get("theme").and_then(|v| v.as_str()) == Some(&format!("user:{valid_slug}")) {
                root.remove("theme");
            }
        }
        PluginKind::Widget => {
            let target = widget_name.unwrap_or_else(|| valid_slug.clone());
            remove_widget(&mut root, &target);
        }
        PluginKind::WebApp => {
            let target = web_app_name.unwrap_or_else(|| valid_slug.clone());
            remove_web_app(&mut root, &target);
        }
    }

    let updated_config_json =
        serde_json::to_string_pretty(&Value::Object(root)).map_err(|e| {
            PluginError::ConfigError {
                detail: e.to_string(),
            }
        })?;

    Ok(PluginRemoveResult {
        updated_config_json,
        remove_theme_slug,
        installed_slugs: installed,
    })
}

/// Reads the installed plugin slugs from an `omarchy-pad.json` document.
#[uniffi::export]
pub fn installed_plugin_slugs_from_config(config_json: String) -> Result<Vec<String>, PluginError> {
    let root = parse_config_object(&config_json)?;
    Ok(read_installed_slugs(&root))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_colors_toml() -> String {
        r##"
mode = "dark"
background = "#282a36"
foreground = "#f8f8f2"
accent = "#bd93f9"
cursor = "#f8f8f2"
selection_background = "#44475a"
selection_foreground = "#f8f8f2"
color0 = "#21222c"
color1 = "#ff5555"
color2 = "#50fa7b"
color3 = "#f1fa8c"
color4 = "#bd93f9"
color5 = "#ff79c6"
color6 = "#8be9fd"
color7 = "#f8f8f2"
color8 = "#6272a4"
color9 = "#ff6e6e"
color10 = "#69ff94"
color11 = "#ffffa5"
color12 = "#d6acff"
color13 = "#ff92df"
color14 = "#a4ffff"
color15 = "#ffffff"
"##
        .to_string()
    }

    fn sample_theme_manifest_json() -> String {
        serde_json::json!({
            "slug": "dracula",
            "name": "Dracula",
            "kind": "theme",
            "version": "1.0.0",
            "author": "community",
            "summary": "Dark theme with purple and cyan accents",
            "colorsToml": sample_colors_toml()
        })
        .to_string()
    }

    fn sample_widget_manifest_json() -> String {
        serde_json::json!({
            "slug": "docker-count",
            "name": "Docker Containers",
            "kind": "widget",
            "version": "1.0.0",
            "author": "community",
            "summary": "Running Docker container pill",
            "widget": {
                "name": "docker-count",
                "exec": "docker ps -q | wc -l",
                "returnType": "json",
                "interval": 10
            }
        })
        .to_string()
    }

    fn sample_webapp_manifest_json() -> String {
        serde_json::json!({
            "slug": "github",
            "name": "GitHub",
            "kind": "web-app",
            "version": "1.0.0",
            "author": "community",
            "summary": "Code hosting and PR reviews",
            "webApp": {
                "name": "GitHub",
                "url": "https://github.com"
            }
        })
        .to_string()
    }

    #[test]
    fn validates_good_slugs_and_rejects_malicious_ones() {
        assert_eq!(validate_plugin_slug("dracula".into()).unwrap(), "dracula");
        assert_eq!(
            validate_plugin_slug("docker-count-2".into()).unwrap(),
            "docker-count-2"
        );
        for bad in [
            "",
            "..",
            "../etc/passwd",
            "foo/bar",
            "foo\\bar",
            "-leading",
            "trailing-",
            "UpperCase",
            "has space",
            "semi;colon",
            &"a".repeat(65),
        ] {
            assert!(
                validate_plugin_slug(bad.into()).is_err(),
                "expected slug '{bad}' to be rejected"
            );
        }
    }

    #[test]
    fn validates_colors_toml_strictly() {
        assert!(validate_colors_toml(sample_colors_toml()).is_ok());
        let missing = sample_colors_toml().replace("accent = \"#bd93f9\"", "");
        assert!(matches!(
            validate_colors_toml(missing),
            Err(PluginError::InvalidColorsToml { .. })
        ));
        let bad_hex = sample_colors_toml().replace("#bd93f9", "#zzzzzz");
        assert!(matches!(
            validate_colors_toml(bad_hex),
            Err(PluginError::InvalidColorsToml { .. })
        ));
        let huge = "# ".to_string() + &"a".repeat(MAX_COLORS_TOML_BYTES + 10);
        assert!(matches!(
            validate_colors_toml(huge),
            Err(PluginError::PayloadTooLarge { .. })
        ));
    }

    #[test]
    fn parses_catalog_and_rejects_duplicates_and_bad_schema() {
        let catalog_json = serde_json::json!({
            "schemaVersion": 1,
            "catalogUrl": "https://raw.githubusercontent.com/itskaitou/opad/main/catalog/plugins.json",
            "plugins": [
                serde_json::from_str::<Value>(&sample_theme_manifest_json()).unwrap(),
                serde_json::from_str::<Value>(&sample_widget_manifest_json()).unwrap(),
                serde_json::from_str::<Value>(&sample_webapp_manifest_json()).unwrap()
            ]
        })
        .to_string();
        let cat = parse_plugin_catalog(catalog_json).unwrap();
        assert_eq!(cat.schema_version, 1);
        assert_eq!(cat.plugins.len(), 3);

        let dup_json = serde_json::json!({
            "schemaVersion": 1,
            "catalogUrl": "https://example.com/plugins.json",
            "plugins": [
                serde_json::from_str::<Value>(&sample_webapp_manifest_json()).unwrap(),
                serde_json::from_str::<Value>(&sample_webapp_manifest_json()).unwrap()
            ]
        })
        .to_string();
        assert!(parse_plugin_catalog(dup_json).is_err());

        let bad_ver = serde_json::json!({
            "schemaVersion": 99,
            "catalogUrl": "https://example.com/plugins.json",
            "plugins": []
        })
        .to_string();
        assert!(matches!(
            parse_plugin_catalog(bad_ver),
            Err(PluginError::UnsupportedSchemaVersion { version: 99 })
        ));
    }

    #[test]
    fn lossless_install_and_remove_preserves_user_config() {
        let original = serde_json::json!({
            "theme": "Tokyo Night",
            "hosts": [{ "name": "workstation", "hostname": "10.0.0.5", "username": "alice" }],
            "dock": { "position": "bottom", "visibility": "always" },
            "widgets": { "telemetry": true, "items": [{ "name": "vpn", "exec": "vpn-status" }] },
            "plugins": { "workspacePreviewEnabled": true },
            "webApps": [{ "name": "Custom", "url": "https://custom.local" }],
            "removedWebApps": ["GitHub"]
        })
        .to_string();

        let res_w = install_plugin_into_config(original, sample_widget_manifest_json()).unwrap();
        assert_eq!(res_w.installed_slugs, vec!["docker-count"]);
        let v_w: Value = serde_json::from_str(&res_w.updated_config_json).unwrap();
        assert_eq!(v_w["hosts"][0]["name"], "workstation");
        assert_eq!(v_w["dock"]["position"], "bottom");
        assert_eq!(v_w["widgets"]["telemetry"], true);
        assert_eq!(v_w["widgets"]["items"].as_array().unwrap().len(), 2);
        assert_eq!(v_w["plugins"]["workspacePreviewEnabled"], true);

        let res_app =
            install_plugin_into_config(res_w.updated_config_json, sample_webapp_manifest_json())
                .unwrap();
        assert_eq!(res_app.installed_slugs, vec!["docker-count", "github"]);
        let v_app: Value = serde_json::from_str(&res_app.updated_config_json).unwrap();
        assert_eq!(v_app["webApps"].as_array().unwrap().len(), 2);
        assert_eq!(v_app["removedWebApps"].as_array().unwrap().len(), 0);

        let res_t =
            install_plugin_into_config(res_app.updated_config_json, sample_theme_manifest_json())
                .unwrap();
        assert_eq!(res_t.theme_slug.as_deref(), Some("dracula"));
        assert!(res_t.theme_colors_toml.is_some());
        assert_eq!(
            res_t.installed_slugs,
            vec!["docker-count", "dracula", "github"]
        );

        let rem_w = remove_plugin_from_config(
            res_t.updated_config_json,
            "docker-count".into(),
            PluginKind::Widget,
            Some("docker-count".into()),
            None,
        )
        .unwrap();
        let v_rw: Value = serde_json::from_str(&rem_w.updated_config_json).unwrap();
        assert_eq!(v_rw["widgets"]["telemetry"], true);
        assert_eq!(v_rw["widgets"]["items"].as_array().unwrap().len(), 1);
        assert_eq!(v_rw["widgets"]["items"][0]["name"], "vpn");

        let rem_app = remove_plugin_from_config(
            rem_w.updated_config_json,
            "github".into(),
            PluginKind::WebApp,
            None,
            Some("GitHub".into()),
        )
        .unwrap();
        let v_ra: Value = serde_json::from_str(&rem_app.updated_config_json).unwrap();
        assert_eq!(v_ra["webApps"].as_array().unwrap().len(), 1);
        assert_eq!(v_ra["webApps"][0]["name"], "Custom");

        let rem_t = remove_plugin_from_config(
            rem_app.updated_config_json,
            "dracula".into(),
            PluginKind::Theme,
            None,
            None,
        )
        .unwrap();
        assert_eq!(rem_t.remove_theme_slug.as_deref(), Some("dracula"));
        assert!(rem_t.installed_slugs.is_empty());
        assert_eq!(
            installed_plugin_slugs_from_config(rem_t.updated_config_json).unwrap(),
            Vec::<String>::new()
        );
    }

    #[test]
    fn rejects_oversized_manifest_and_bad_webapp_url() {
        let huge = "{".to_string() + &" ".repeat(MAX_MANIFEST_BYTES + 10) + "}";
        assert!(matches!(
            parse_plugin_manifest(huge),
            Err(PluginError::PayloadTooLarge { .. })
        ));

        let bad_url = serde_json::json!({
            "slug": "evil-app",
            "name": "Evil",
            "kind": "web-app",
            "version": "1.0.0",
            "author": "x",
            "summary": "bad scheme",
            "webApp": { "name": "Evil", "url": "javascript:alert(1)" }
        })
        .to_string();
        assert!(matches!(
            parse_plugin_manifest(bad_url),
            Err(PluginError::InvalidManifest { .. })
        ));
    }

    #[test]
    fn validates_bundled_catalog_json_if_present() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../catalog/plugins.json");
        if path.exists() {
            let raw = std::fs::read_to_string(&path).expect("read catalog/plugins.json");
            let catalog = parse_plugin_catalog(raw).expect("bundled catalog/plugins.json must validate");
            assert!(catalog.plugins.len() >= 8);
        }
    }
}
