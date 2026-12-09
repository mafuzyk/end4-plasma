//! Pure command planning: every observable side effect of `execute()` in the
//! Python daemon, split out so tests can assert it without a bus.

use crate::normalize::dump_compact;
use crate::paths::Paths;
use serde_json::{json, Map, Value};

pub const SCRIPT_NAME: &str = "end4-pc-bridge";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BusCall {
    SetCurrentDesktop(i32),
    NextDesktop,
    PreviousDesktop,
    LoadScript { path: String, name: String },
    UnloadScript { name: String },
    Start,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    pub ack: Option<Value>,
    pub scripts: Vec<String>,
    pub bus_calls: Vec<BusCall>,
    pub reset_move_shortcuts_ready: bool,
}

impl Plan {
    fn script(source: String) -> Self {
        Self {
            ack: None,
            scripts: vec![source],
            bus_calls: Vec::new(),
            reset_move_shortcuts_ready: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommandError(pub String);

impl std::fmt::Display for CommandError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for CommandError {}

fn key_error(key: &str) -> CommandError {
    CommandError(format!("'{key}'"))
}

fn py_type_name(value: &Value) -> &'static str {
    match value {
        Value::Null => "NoneType",
        Value::Bool(_) => "bool",
        Value::Number(number) => {
            if number.is_f64() {
                "float"
            } else {
                "int"
            }
        }
        Value::String(_) => "str",
        Value::Array(_) => "list",
        Value::Object(_) => "dict",
    }
}

/// Python `str(value)` for scalars, used in `unknown command: {name}`.
pub fn py_str(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        Value::Null => "None".to_string(),
        Value::Bool(flag) => (if *flag { "True" } else { "False" }).to_string(),
        other => other.to_string(),
    }
}

/// Python `int(value)` including its error strings.
fn to_int(value: &Value) -> Result<i64, CommandError> {
    const INT_ERROR: &str = "int() argument must be a string, a bytes-like object or a real number";
    match value {
        Value::Bool(flag) => Ok(i64::from(*flag)),
        Value::Number(number) => {
            if let Some(value) = number.as_i64() {
                return Ok(value);
            }
            if let Some(value) = number.as_u64() {
                return i64::try_from(value).map_err(|_| {
                    CommandError(format!("invalid literal for int() with base 10: '{value}'"))
                });
            }
            match number.as_f64() {
                Some(value) if value.is_finite() => Ok(value.trunc() as i64),
                _ => Err(CommandError(format!(
                    "invalid literal for int() with base 10: '{number}'"
                ))),
            }
        }
        Value::String(text) => text
            .trim()
            .parse::<i64>()
            .map_err(|_| CommandError(format!("invalid literal for int() with base 10: '{text}'"))),
        other => Err(CommandError(format!(
            "{INT_ERROR}, not '{}'",
            py_type_name(other)
        ))),
    }
}

fn int_field(command: &Map<String, Value>, key: &str) -> Result<i64, CommandError> {
    match command.get(key) {
        Some(value) => to_int(value),
        None => Err(key_error(key)),
    }
}

fn int_or(command: &Map<String, Value>, key: &str, default: i64) -> Result<i64, CommandError> {
    match command.get(key) {
        Some(value) => to_int(value),
        None => Ok(default),
    }
}

fn window_script(uid: &Value, body: &str) -> String {
    [
        format!("const target = {};\n", dump_compact(uid)),
        "const w = workspace.windowList().find(w => String(w.internalId) === target);\n"
            .to_string(),
        "if (!w) { console.warn('[end4 cmd] window not found ' + target); }\n".to_string(),
        "else {\n".to_string(),
        body.to_string(),
        "\n}\n".to_string(),
    ]
    .concat()
}

fn move_window_to_desktop_body(desktop_num: i64) -> String {
    let index = desktop_num - 1;
    [
        format!("  const targetNum = {desktop_num};\n"),
        "  const ds = workspace.desktops;\n".to_string(),
        "  if (ds && ds.length > 0) {\n".to_string(),
        format!(
            "    const target = ds.find(d => d.x11DesktopNumber === targetNum) ?? (({index} >= 0 && {index} < ds.length) ? ds[{index}] : null);\n"
        ),
        "    if (target) {\n".to_string(),
        "      if (typeof w.desktops !== 'undefined') { w.desktops = [target]; }\n".to_string(),
        "      else { w.desktop = targetNum; }\n".to_string(),
        "    }\n".to_string(),
        "  } else if (targetNum >= 1) {\n".to_string(),
        "    w.desktop = targetNum;\n".to_string(),
        "  }".to_string(),
    ]
    .concat()
}

fn move_active_window_script(desktop_num: i64) -> String {
    [
        "const w = workspace.activeWindow;\n".to_string(),
        "if (!w) { console.warn('[end4 cmd] no active window'); }\n".to_string(),
        "else {\n".to_string(),
        move_window_to_desktop_body(desktop_num),
        "\n}\n".to_string(),
    ]
    .concat()
}

fn window_id(command: &Map<String, Value>) -> Result<&Value, CommandError> {
    command.get("id").ok_or_else(|| key_error("id"))
}

fn desktop_number(command: &Map<String, Value>) -> Result<i64, CommandError> {
    let desktop_num = int_field(command, "index")?;
    if desktop_num < 1 {
        return Err(CommandError(format!(
            "invalid desktop index: {desktop_num}"
        )));
    }
    Ok(desktop_num)
}

/// Run planned `BusCall`s in order.
///
/// `unloadScript` failures are ignored, matching the Python daemon's
/// `reloadScript` (`kde/bin/end4-kwin-bridge:359`): a stale or absent script
/// must not abort the `loadScript` + `start` pair that follows it. Every other
/// failure aborts the command, as the Python branch does.
pub fn run_bus_calls<F>(calls: Vec<BusCall>, mut call: F) -> Result<(), CommandError>
where
    F: FnMut(BusCall) -> Result<(), CommandError>,
{
    for planned in calls {
        let ignorable = matches!(planned, BusCall::UnloadScript { .. });
        match call(planned) {
            Ok(()) => {}
            Err(_) if ignorable => {}
            Err(err) => return Err(err),
        }
    }
    Ok(())
}

/// Plan one socket command. Mirrors the branch order of the Python `execute`.
pub fn plan(command: &Map<String, Value>, paths: &Paths) -> Result<Plan, CommandError> {
    let name = match command.get("cmd") {
        Some(value) => py_str(value),
        None => "None".to_string(),
    };
    match name.as_str() {
        "ping" => Ok(Plan {
            ack: Some(json!({"pong": true})),
            scripts: Vec::new(),
            bus_calls: Vec::new(),
            reset_move_shortcuts_ready: false,
        }),
        "switchDesktop" => {
            let index = int_field(command, "index")?;
            // `setCurrentDesktop` takes a D-Bus `i`; reject out-of-range values
            // instead of silently truncating them (`as i32` wraps).
            let desktop = i32::try_from(index)
                .map_err(|_| CommandError(format!("desktop index out of range: {index}")))?;
            Ok(Plan {
                ack: Some(json!({ "index": index })),
                scripts: Vec::new(),
                bus_calls: vec![BusCall::SetCurrentDesktop(desktop)],
                reset_move_shortcuts_ready: false,
            })
        }
        "desktopDelta" => {
            let delta = int_or(command, "delta", 1)?;
            let call = if delta > 0 {
                BusCall::NextDesktop
            } else {
                BusCall::PreviousDesktop
            };
            Ok(Plan {
                ack: Some(json!({ "delta": delta })),
                scripts: Vec::new(),
                bus_calls: vec![call],
                reset_move_shortcuts_ready: false,
            })
        }
        "focusWindow" => Ok(Plan::script(window_script(
            window_id(command)?,
            "  workspace.activeWindow = w;",
        ))),
        "closeWindow" => Ok(Plan::script(window_script(
            window_id(command)?,
            "  w.closeWindow();",
        ))),
        "minimizeWindow" => Ok(Plan::script(window_script(
            window_id(command)?,
            "  w.minimized = true;",
        ))),
        "maximizeWindow" => Ok(Plan::script(window_script(
            window_id(command)?,
            "  w.setMaximize(true, true);",
        ))),
        "toggleFullscreen" => Ok(Plan::script(window_script(
            window_id(command)?,
            "  w.fullScreen = !w.fullScreen;",
        ))),
        "moveWindowToDesktop" => {
            let desktop_num = desktop_number(command)?;
            Ok(Plan::script(window_script(
                window_id(command)?,
                &move_window_to_desktop_body(desktop_num),
            )))
        }
        "moveActiveWindowToDesktop" => {
            let desktop_num = desktop_number(command)?;
            Ok(Plan::script(move_active_window_script(desktop_num)))
        }
        "moveWindowToPosition" => {
            let x = int_field(command, "x")?;
            let y = int_field(command, "y")?;
            let body = [
                "  const g = w.frameGeometry;\n".to_string(),
                format!(
                    "  w.frameGeometry = {{ x: {x}, y: {y}, width: g.width, height: g.height }};"
                ),
            ]
            .concat();
            Ok(Plan::script(window_script(window_id(command)?, &body)))
        }
        "reloadScript" => {
            let path = paths.installed_script.clone();
            if !path.exists() {
                return Err(CommandError(format!(
                    "KWin script not installed at {}",
                    path.display()
                )));
            }
            let path = path.to_string_lossy().into_owned();
            Ok(Plan {
                ack: Some(json!({ "loaded": path.clone() })),
                scripts: Vec::new(),
                bus_calls: vec![
                    BusCall::UnloadScript {
                        name: SCRIPT_NAME.to_string(),
                    },
                    BusCall::LoadScript {
                        path,
                        name: SCRIPT_NAME.to_string(),
                    },
                    BusCall::Start,
                ],
                reset_move_shortcuts_ready: true,
            })
        }
        _ => Err(CommandError(format!("unknown command: {name}"))),
    }
}
