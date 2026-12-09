//! Drop-in Rust replacement for the Python `end4-kwin-bridge` daemon.
//!
//! Protocol contract: `kde/tests/fixtures/bridge-protocol.json`.

mod accelerator;
mod bridge;
mod service;
mod shortcuts;
mod socket;

use std::fs;
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use serde_json::{Map, Value};
use zbus::fdo::RequestNameFlags;

use end4_kwin_bridge::{cli, Paths};

use crate::bridge::Bridge;
use crate::service::StateService;

const BUS_NAME: &str = "org.end4.KWinBridge";
const OBJECT_PATH: &str = "/State";
const CLIENT_TIMEOUT: Duration = Duration::from_secs(2);

static SHUTDOWN: AtomicBool = AtomicBool::new(false);

extern "C" fn on_signal(_signal: libc::c_int) {
    SHUTDOWN.store(true, Ordering::SeqCst);
}

fn install_signal_handlers() {
    unsafe {
        libc::signal(libc::SIGINT, on_signal as *const () as libc::sighandler_t);
        libc::signal(libc::SIGTERM, on_signal as *const () as libc::sighandler_t);
        libc::signal(libc::SIGHUP, on_signal as *const () as libc::sighandler_t);
    }
}

fn run_daemon() -> i32 {
    let paths = Paths::from_env();

    let connection = match zbus::blocking::Connection::session() {
        Ok(connection) => connection,
        Err(err) => {
            eprintln!("end4-kwin-bridge: session bus unavailable: {err}");
            return 1;
        }
    };
    if let Err(err) =
        connection.request_name_with_flags(BUS_NAME, RequestNameFlags::DoNotQueue.into())
    {
        eprintln!("end4-kwin-bridge: cannot own {BUS_NAME}: {err}");
        return 1;
    }

    let bridge = Arc::new(Bridge::new(paths.clone(), connection.clone()));
    let service = StateService {
        bridge: bridge.clone(),
    };
    if let Err(err) = connection.object_server().at(OBJECT_PATH, service) {
        eprintln!("end4-kwin-bridge: cannot export {OBJECT_PATH}: {err}");
        return 1;
    }

    let socket_bridge = bridge.clone();
    thread::spawn(move || socket::serve(socket_bridge));

    // Subscriptions are owner-independent; registration waits for KWin's
    // KGlobalAccel owner and re-runs on every new one (login ordering and
    // KWin restarts).
    shortcuts::spawn_listeners(bridge.clone());
    accelerator::spawn_supervisor(bridge.clone());

    let _ = fs::write(&paths.pid, std::process::id().to_string());
    println!("end4-kwin-bridge: listening on {}", paths.socket.display());

    install_signal_handlers();
    while !SHUTDOWN.load(Ordering::SeqCst) {
        thread::sleep(Duration::from_millis(200));
    }

    let _ = connection.release_name(BUS_NAME);
    let _ = fs::remove_file(&paths.socket);
    let _ = fs::remove_file(&paths.pid);
    0
}

fn build_payload(command: &str, payload: Option<&str>) -> Result<Value, String> {
    let mut map = Map::new();
    map.insert("cmd".to_string(), Value::String(command.to_string()));
    if let Some(raw) = payload {
        match serde_json::from_str::<Value>(raw) {
            Ok(Value::Object(extra)) => {
                for (key, value) in extra {
                    map.insert(key, value);
                }
            }
            Ok(other) => {
                return Err(format!(
                    "payload must be a JSON object, got {}",
                    match other {
                        Value::Array(_) => "array",
                        Value::String(_) => "string",
                        Value::Number(_) => "number",
                        Value::Bool(_) => "boolean",
                        Value::Null => "null",
                        Value::Object(_) => "object",
                    }
                ))
            }
            Err(err) => return Err(err.to_string()),
        }
    }
    Ok(Value::Object(map))
}

fn run_client(command: &str, payload: Option<&str>, paths: &Paths) -> i32 {
    if !paths.socket.exists() {
        eprintln!("bridge socket missing: {}", paths.socket.display());
        return 1;
    }
    let message = match build_payload(command, payload) {
        Ok(message) => message,
        Err(err) => {
            eprintln!("{err}");
            return 1;
        }
    };

    let mut stream = match UnixStream::connect(&paths.socket) {
        Ok(stream) => stream,
        Err(err) => {
            eprintln!("bridge socket connect failed: {err}");
            return 1;
        }
    };
    let mut line = serde_json::to_string(&message).expect("payload serializes");
    line.push('\n');
    if stream.write_all(line.as_bytes()).is_err() {
        return 1;
    }
    let _ = stream.set_read_timeout(Some(CLIENT_TIMEOUT));

    let mut buffer = [0u8; 65536];
    let mut pending: Vec<u8> = Vec::new();
    loop {
        let read = match stream.read(&mut buffer) {
            Ok(0) => break,
            Ok(count) => count,
            Err(err)
                if matches!(
                    err.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                break;
            }
            Err(_) => break,
        };
        pending.extend_from_slice(&buffer[..read]);
        // One forward-only scan: N response lines cost O(N), and a peer that
        // never sends a newline cannot grow the buffer past one frame.
        let mut cursor = 0usize;
        loop {
            let offset = match pending[cursor..].iter().position(|byte| *byte == b'\n') {
                Some(offset) => offset,
                None => break,
            };
            let end = cursor + offset;
            if end - cursor > socket::MAX_FRAME_BYTES {
                eprintln!("bridge response frame too large ({} bytes)", end - cursor);
                return 1;
            }
            let text = String::from_utf8_lossy(&pending[cursor..end]).into_owned();
            cursor = end + 1;
            println!("{text}");
            if text.contains("\"state\"") {
                return 0;
            }
        }
        pending.drain(..cursor);
        if pending.len() > socket::MAX_FRAME_BYTES {
            eprintln!("bridge response frame too large ({} bytes)", pending.len());
            return 1;
        }
    }
    0
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let code = match cli::parse(&args) {
        cli::ParseOutcome::Help => {
            print!("{}", cli::help_text());
            0
        }
        cli::ParseOutcome::Error(message) => {
            eprintln!("{}", cli::USAGE_LINE);
            eprintln!("{}: error: {message}", cli::PROG);
            2
        }
        cli::ParseOutcome::Run(cli::Action::Daemon) => run_daemon(),
        cli::ParseOutcome::Run(cli::Action::Client { command, payload }) => {
            let paths = Paths::from_env();
            run_client(&command, payload.as_deref(), &paths)
        }
    };
    std::process::exit(code);
}
