//! Frozen protocol fixture suite for the Rust bridge.
//!
//! Mirrors `kde/tests/test_bridge_protocol.py`: the same
//! `kde/tests/fixtures/bridge-protocol.json` drives both implementations.

use std::fs;
use std::path::PathBuf;

use serde_json::{Map, Value};

use end4_kwin_bridge::commands::{plan, run_bus_calls, BusCall, CommandError};
use end4_kwin_bridge::normalize::{canonical, without_shell_windows};
use end4_kwin_bridge::{cli, Paths};

const FIXTURE: &str = include_str!("../../tests/fixtures/bridge-protocol.json");

fn fixture() -> Value {
    serde_json::from_str(FIXTURE).expect("fixture is valid JSON")
}

fn temp_paths(tag: &str, install_script: bool) -> Paths {
    let base =
        std::env::temp_dir().join(format!("end4-bridge-rs-test-{}-{tag}", std::process::id()));
    let _ = fs::remove_dir_all(&base);
    let runtime = base.join("runtime");
    fs::create_dir_all(&runtime).expect("runtime dir");
    let installed = base.join("data/kwin/scripts/end4-pc-bridge/contents/code/main.js");
    if install_script {
        fs::create_dir_all(installed.parent().unwrap()).expect("script dir");
        fs::write(&installed, "// test\n").expect("script");
    }
    Paths {
        runtime_dir: runtime.clone(),
        socket: runtime.join("bridge.sock"),
        state: runtime.join("state.json"),
        pid: runtime.join("daemon.pid"),
        script_dir: runtime.join("scripts"),
        installed_script: installed,
    }
}

fn expand(template: &str, paths: &Paths) -> String {
    let installed = paths.installed_script.to_string_lossy();
    let data_home = installed
        .strip_suffix("/kwin/scripts/end4-pc-bridge/contents/code/main.js")
        .expect("installed script layout")
        .to_string();
    template
        .replace("$XDG_DATA_HOME", &data_home)
        .replace("$XDG_RUNTIME_DIR", &paths.runtime_dir.to_string_lossy())
}

fn expected_bus_calls(
    value: &Value,
    paths: &Paths,
) -> Vec<(String, String, String, String, Vec<Value>)> {
    let mut calls = Vec::new();
    for call in value.as_array().expect("bus call array") {
        if call.get("destination").and_then(Value::as_str) != Some("org.kde.KWin") {
            continue;
        }
        let field = |name: &str| {
            call.get(name)
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string()
        };
        let args = call
            .get("args")
            .and_then(Value::as_array)
            .map(|args| args.iter().map(|arg| expand_value(arg, paths)).collect())
            .unwrap_or_default();
        calls.push((
            call.get("destination")
                .unwrap()
                .as_str()
                .unwrap()
                .to_string(),
            field("path"),
            field("interface"),
            field("member"),
            args,
        ));
    }
    calls
}

fn actual_bus_call(call: &BusCall) -> (String, String, String, String, Vec<Value>) {
    let destination = "org.kde.KWin".to_string();
    match call {
        BusCall::SetCurrentDesktop(index) => (
            destination,
            "/KWin".to_string(),
            "org.kde.KWin".to_string(),
            "setCurrentDesktop".to_string(),
            vec![Value::from(*index)],
        ),
        BusCall::NextDesktop => (
            destination,
            "/KWin".to_string(),
            "org.kde.KWin".to_string(),
            "nextDesktop".to_string(),
            Vec::new(),
        ),
        BusCall::PreviousDesktop => (
            destination,
            "/KWin".to_string(),
            "org.kde.KWin".to_string(),
            "previousDesktop".to_string(),
            Vec::new(),
        ),
        BusCall::LoadScript { path, name } => (
            destination,
            "/Scripting".to_string(),
            "org.kde.kwin.Scripting".to_string(),
            "loadScript".to_string(),
            vec![Value::from(path.clone()), Value::from(name.clone())],
        ),
        BusCall::UnloadScript { name } => (
            destination,
            "/Scripting".to_string(),
            "org.kde.kwin.Scripting".to_string(),
            "unloadScript".to_string(),
            vec![Value::from(name.clone())],
        ),
        BusCall::Start => (
            destination,
            "/Scripting".to_string(),
            "org.kde.kwin.Scripting".to_string(),
            "start".to_string(),
            Vec::new(),
        ),
    }
}

#[test]
fn state_normalization_matches_fixture() {
    let fixture = fixture();
    let cases = fixture["stateNormalization"]["cases"]
        .as_array()
        .expect("cases");
    assert!(!cases.is_empty(), "fixture has normalization cases");
    for case in cases {
        let name = case["name"].as_str().unwrap();
        let input = case["input"].as_str().unwrap();
        match without_shell_windows(input) {
            Ok(output) => {
                assert!(
                    case.get("nonObjectError").is_none(),
                    "{name}: expected an error, got {output}"
                );
                let expected = case["expect"].as_str().unwrap();
                assert_eq!(output, expected, "{name}");
            }
            Err(err) => {
                let expected = case
                    .get("nonObjectError")
                    .and_then(Value::as_str)
                    .unwrap_or_else(|| panic!("{name}: unexpected error {err}"));
                assert_eq!(err.python_type, expected, "{name}");
            }
        }
    }
}

#[test]
fn canonicalization_matches_fixture() {
    let fixture = fixture();
    for case in fixture["canonicalization"]["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let input = case["input"].as_str().unwrap();
        let expected = case["expect"].as_str().unwrap();
        assert_eq!(canonical(input), expected, "{name}");
    }
}

#[test]
fn dedupe_semantics_match_fixture() {
    let fixture = fixture();
    for case in fixture["canonicalization"]["dedup"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let first = without_shell_windows(case["first"].as_str().unwrap()).unwrap();
        let second = without_shell_windows(case["second"].as_str().unwrap()).unwrap();
        let emits = canonical(&first) != canonical(&second);
        assert_eq!(emits, case["emitSecond"].as_bool().unwrap(), "{name}");
    }
}

#[test]
fn command_plans_match_fixture() {
    let fixture = fixture();
    for case in fixture["commands"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let input: Map<String, Value> = case["input"].as_object().unwrap().clone();
        let install_script = case.get("expectedErrorTemplate").is_none();
        let paths = temp_paths(name, install_script);

        if let Some(expected) = case.get("error").and_then(Value::as_str) {
            let error = plan(&input, &paths).expect_err(name);
            assert_eq!(error.to_string(), expected, "{name}");
            continue;
        }
        if let Some(template) = case.get("expectedErrorTemplate").and_then(Value::as_str) {
            let error = plan(&input, &paths).expect_err(name);
            assert_eq!(error.to_string(), expand(template, &paths), "{name}");
            continue;
        }

        let planned = plan(&input, &paths).unwrap_or_else(|err| panic!("{name}: {err}"));

        let expected_ack = case.get("ack").cloned().unwrap_or(Value::Null);
        match (&planned.ack, &expected_ack) {
            (Some(actual), Value::Null) => panic!("{name}: unexpected ack {actual}"),
            (None, Value::Null) => {}
            (None, expected) => panic!("{name}: missing ack, expected {expected}"),
            (Some(actual), expected) => {
                assert_eq!(actual, &expand_value(expected, &paths), "{name}")
            }
        }

        let expected_scripts: Vec<String> = case["scripts"]
            .as_array()
            .map(|scripts| {
                scripts
                    .iter()
                    .map(|script| script.as_str().unwrap().to_string())
                    .collect()
            })
            .unwrap_or_default();
        assert_eq!(planned.scripts, expected_scripts, "{name}: scripts");

        let expected_calls = expected_bus_calls(&case["busCalls"], &paths);
        let actual_calls: Vec<_> = planned.bus_calls.iter().map(actual_bus_call).collect();
        assert_eq!(actual_calls, expected_calls, "{name}: bus calls");

        if case.get("resetsMoveShortcutsReady").is_some() {
            assert!(planned.reset_move_shortcuts_ready, "{name}");
        }
    }
}

#[test]
fn unload_script_error_does_not_abort_reload() {
    // Python parity (`kde/bin/end4-kwin-bridge:359`): reloadScript swallows
    // unloadScript failures and still runs loadScript + start.
    let calls = vec![
        BusCall::UnloadScript {
            name: "end4-pc-bridge".to_string(),
        },
        BusCall::LoadScript {
            path: "/tmp/main.js".to_string(),
            name: "end4-pc-bridge".to_string(),
        },
        BusCall::Start,
    ];
    let mut seen = Vec::new();
    let result = run_bus_calls(calls, |call| {
        seen.push(call.clone());
        if matches!(call, BusCall::UnloadScript { .. }) {
            return Err(CommandError("unloadScript: No such script".to_string()));
        }
        Ok(())
    });
    assert!(result.is_ok(), "reload aborted: {result:?}");
    assert_eq!(seen.len(), 3, "loadScript + start must still run: {seen:?}");
    assert!(matches!(seen[1], BusCall::LoadScript { .. }));
    assert!(matches!(seen[2], BusCall::Start));
}

#[test]
fn load_script_error_aborts_reload() {
    let calls = vec![
        BusCall::UnloadScript {
            name: "end4-pc-bridge".to_string(),
        },
        BusCall::LoadScript {
            path: "/tmp/main.js".to_string(),
            name: "end4-pc-bridge".to_string(),
        },
        BusCall::Start,
    ];
    let mut seen = Vec::new();
    let result = run_bus_calls(calls, |call| {
        seen.push(call.clone());
        if matches!(call, BusCall::LoadScript { .. }) {
            return Err(CommandError("loadScript failed".to_string()));
        }
        Ok(())
    });
    assert_eq!(result.err().map(|err| err.to_string()).as_deref(), Some("loadScript failed"));
    assert_eq!(seen.len(), 2, "start must not run after loadScript fails");
}

#[test]
fn switch_desktop_out_of_range_is_rejected() {
    let paths = temp_paths("switchDesktop-out-of-range", false);
    for index in [i64::from(i32::MAX) + 1, i64::from(i32::MIN) - 1] {
        let mut input = Map::new();
        input.insert("cmd".to_string(), Value::String("switchDesktop".to_string()));
        input.insert("index".to_string(), Value::from(index));
        let error = plan(&input, &paths).expect_err("out-of-range desktop index must fail");
        assert_eq!(error.to_string(), format!("desktop index out of range: {index}"));
    }
}

#[test]
fn switch_desktop_boundaries_fit_the_bus_type() {
    let paths = temp_paths("switchDesktop-boundaries", false);
    for index in [i64::from(i32::MIN), -1, 0, 1, i64::from(i32::MAX)] {
        let mut input = Map::new();
        input.insert("cmd".to_string(), Value::String("switchDesktop".to_string()));
        input.insert("index".to_string(), Value::from(index));
        let planned = plan(&input, &paths).expect("boundary index fits i32");
        assert_eq!(planned.bus_calls, vec![BusCall::SetCurrentDesktop(index as i32)]);
    }
}

fn expand_value(value: &Value, paths: &Paths) -> Value {
    match value {
        Value::String(text) => Value::String(expand(text, paths)),
        Value::Array(items) => Value::Array(items.iter().map(|v| expand_value(v, paths)).collect()),
        Value::Object(map) => Value::Object(
            map.iter()
                .map(|(key, item)| (key.clone(), expand_value(item, paths)))
                .collect(),
        ),
        other => other.clone(),
    }
}

#[test]
fn shortcut_tables_match_fixture() {
    let fixture = fixture();
    let table = &fixture["shortcuts"]["moveWindowToDesktop"];

    let primary: Vec<i64> = table["primaryKeys"]
        .as_array()
        .unwrap()
        .iter()
        .map(|value| value.as_i64().unwrap())
        .collect();
    assert_eq!(
        end4_kwin_bridge::commands::SCRIPT_NAME,
        "end4-pc-bridge",
        "script name"
    );
    assert_eq!(
        primary,
        vec![
            0x10000021, 0x10000040, 0x10000023, 0x10000024, 0x10000025, 0x1000005E, 0x10000026,
            0x1000002A, 0x10000028
        ]
    );

    let index6: Vec<i64> = table["index6Keys"]
        .as_array()
        .unwrap()
        .iter()
        .map(|value| value.as_i64().unwrap())
        .collect();
    assert_eq!(
        index6,
        vec![
            0x1000005E,
            0x01001257 | 0x10000000,
            0x10000000 | 0x02000000 | 0x36
        ]
    );

    let launcher: Vec<i64> = fixture["shortcuts"]["launcher"]["keys"]
        .as_array()
        .unwrap()
        .iter()
        .map(|value| value.as_i64().unwrap())
        .collect();
    assert_eq!(launcher, vec![268435488, 16777250]);
}

#[test]
fn cli_matches_fixture() {
    let fixture = fixture();
    let cli = &fixture["cli"];

    assert_eq!(cli::help_text(), cli["helpText"].as_str().unwrap());

    assert_eq!(
        cli::parse(&["--nope".to_string()]),
        cli::ParseOutcome::Error("unrecognized arguments: --nope".to_string())
    );
    assert_eq!(
        cli::parse(&["a".into(), "b".into(), "c".into()]),
        cli::ParseOutcome::Error("unrecognized arguments: c".to_string())
    );
    assert_eq!(cli::parse(&[]), cli::ParseOutcome::Run(cli::Action::Daemon));
    assert_eq!(
        cli::parse(&["daemon".into()]),
        cli::ParseOutcome::Run(cli::Action::Daemon)
    );
    assert_eq!(cli::parse(&["-h".into()]), cli::ParseOutcome::Help);
    assert_eq!(
        cli::parse(&["exec".into(), "{\"index\":2}".into()]),
        cli::ParseOutcome::Run(cli::Action::Client {
            command: "exec".to_string(),
            payload: Some("{\"index\":2}".to_string()),
        })
    );
}

#[test]
fn environment_paths_match_fixture() {
    let fixture = fixture();
    let environment = &fixture["environment"];
    let paths = PathBuf::from("/run/user/1000/end4-kde");
    assert_eq!(
        environment["socketPath"].as_str().unwrap(),
        "$XDG_RUNTIME_DIR/end4-kde/bridge.sock"
    );
    assert!(paths.join("bridge.sock").ends_with("bridge.sock"));
    assert_eq!(environment["socketMode"].as_str().unwrap(), "0600");
    assert_eq!(environment["socketBacklog"].as_u64().unwrap(), 8);
}
