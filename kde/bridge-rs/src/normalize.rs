//! State normalization, frozen by `kde/tests/fixtures/bridge-protocol.json`.
//!
//! `without_shell_windows` reproduces the Python function byte for byte:
//! compact separators, insertion-order keys preserved, `timestamp` dropped,
//! Quickshell surfaces filtered, and non-list `windows` returned untouched.

use serde_json::{Map, Value};

pub const SHELL_WINDOW_CLASSES: [&str; 2] = ["quickshell", "org.quickshell"];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NormalizeError {
    /// Python exception class name (`TypeError` / `AttributeError`).
    pub python_type: &'static str,
    pub message: String,
}

impl NormalizeError {
    fn for_non_object(value: &Value) -> Self {
        let (python_type, name) = match value {
            Value::Array(_) => ("TypeError", "list"),
            Value::Bool(_) => ("AttributeError", "bool"),
            Value::Number(_) => ("AttributeError", "int"),
            Value::String(_) => ("AttributeError", "str"),
            Value::Null => ("AttributeError", "NoneType"),
            Value::Object(_) => unreachable!(),
        };
        let message = if python_type == "TypeError" {
            "'list' object cannot be interpreted as an integer".to_string()
        } else {
            format!("'{name}' object has no attribute 'pop'")
        };
        Self {
            python_type,
            message,
        }
    }
}

impl std::fmt::Display for NormalizeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.python_type, self.message)
    }
}

/// Serialize like `json.dumps(value, separators=(",", ":"))`.
///
/// `ensure_ascii` is Python's default, and Quickshell parses either form, but
/// keeping the escape style makes the Rust and Python byte streams identical.
pub fn dump_compact(value: &Value) -> String {
    let raw = serde_json::to_string(value).expect("serde_json never fails on Value");
    ensure_ascii(&raw)
}

fn ensure_ascii(input: &str) -> String {
    use std::fmt::Write as _;
    let mut out = String::with_capacity(input.len());
    let mut buf = [0u16; 2];
    for ch in input.chars() {
        if (ch as u32) < 0x80 {
            out.push(ch);
        } else {
            for unit in ch.encode_utf16(&mut buf) {
                let _ = write!(out, "\\u{unit:04x}");
            }
        }
    }
    out
}

fn is_shell_window(window: &Value) -> bool {
    let class = match window.get("class") {
        Some(Value::String(value)) => value.clone(),
        Some(other) => display_scalar(other),
        None => String::new(),
    };
    let class = class.to_lowercase();
    SHELL_WINDOW_CLASSES.contains(&class.as_str())
}

/// Python: `str(window.get("class", "")).lower()`.
fn display_scalar(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        Value::Null => "None".to_string(),
        Value::Bool(flag) => {
            if *flag {
                "True".to_string()
            } else {
                "False".to_string()
            }
        }
        Value::Number(number) => number.to_string(),
        other => dump_compact(other),
    }
}

/// Python `_without_shell_windows`.
pub fn without_shell_windows(payload: &str) -> Result<String, NormalizeError> {
    let mut state: Value = match serde_json::from_str(payload) {
        Ok(value) => value,
        // Python returns the raw payload when json.loads raises.
        Err(_) => return Ok(payload.to_string()),
    };
    let map: &mut Map<String, Value> = match state.as_object_mut() {
        Some(map) => map,
        None => return Err(NormalizeError::for_non_object(&state)),
    };
    // Python drops the timestamp before the list check, but returns the raw
    // payload when `windows` is not a list, so the removal is not observable.
    if !matches!(map.get("windows"), Some(Value::Array(_))) {
        return Ok(payload.to_string());
    }
    map.remove("timestamp");
    if let Some(Value::Array(windows)) = map.get_mut("windows") {
        windows.retain(|window| !is_shell_window(window));
    }
    Ok(dump_compact(&state))
}

/// Python `json.dumps(json.loads(payload), sort_keys=True, separators=(",", ":"))`.
pub fn canonical(payload: &str) -> String {
    match serde_json::from_str::<Value>(payload) {
        Ok(value) => dump_compact(&sort_keys(value)),
        Err(_) => payload.to_string(),
    }
}

fn sort_keys(value: Value) -> Value {
    match value {
        Value::Object(map) => {
            let mut entries: Vec<(String, Value)> = map.into_iter().collect();
            entries.sort_by(|left, right| left.0.cmp(&right.0));
            Value::Object(
                entries
                    .into_iter()
                    .map(|(k, v)| (k, sort_keys(v)))
                    .collect(),
            )
        }
        Value::Array(items) => Value::Array(items.into_iter().map(sort_keys).collect()),
        other => other,
    }
}
