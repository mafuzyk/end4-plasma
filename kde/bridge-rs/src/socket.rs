//! Unix-socket NDJSON server. Framing: one JSON object per line, no
//! trailing padding, compact separators.

use std::io::{Read, Write};
use std::net::Shutdown;
use std::os::fd::AsRawFd;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::Arc;
use std::thread;

use serde_json::{json, Value};

use crate::bridge::{Bridge, Client};

const READ_BUFFER: usize = 65536;
const LISTEN_BACKLOG: i32 = 8;

/// Hard cap on concurrent clients. Excess connections are closed immediately
/// so a misbehaving peer cannot exhaust fds or writer threads.
pub const MAX_CLIENTS: usize = 32;
/// Hard cap on one NDJSON frame (a newline-terminated line). Anything larger is
/// an error, not a bigger buffer.
pub const MAX_FRAME_BYTES: usize = 1024 * 1024;

pub fn serve(bridge: Arc<Bridge>) {
    let path = bridge.paths.socket.clone();
    if path.exists() {
        let _ = std::fs::remove_file(&path);
    }
    let listener = match UnixListener::bind(&path) {
        Ok(listener) => listener,
        Err(err) => {
            eprintln!("end4-kwin-bridge: cannot bind {}: {err}", path.display());
            return;
        }
    };
    let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
    // UnixListener::bind uses the platform default backlog; the frozen
    // protocol documents 8.
    unsafe {
        libc::listen(listener.as_raw_fd(), LISTEN_BACKLOG);
    }

    for stream in listener.incoming() {
        match stream {
            Ok(stream) => {
                // Reads and writes get independent fds so a broadcast never
                // waits on the reader thread sitting in `read()`.
                let writer = match stream.try_clone() {
                    Ok(writer) => writer,
                    Err(_) => continue,
                };
                let client = match bridge.register_client(writer) {
                    Some(client) => client,
                    // At capacity: close the excess connection cleanly instead
                    // of blocking `accept` or growing unbounded.
                    None => {
                        eprintln!("end4-kwin-bridge: dropping client, {MAX_CLIENTS} already active");
                        let _ = stream.shutdown(Shutdown::Both);
                        continue;
                    }
                };
                let bridge = bridge.clone();
                thread::spawn(move || client_loop(bridge, client, stream));
            }
            Err(_) => continue,
        }
    }
}

fn client_loop(bridge: Arc<Bridge>, client: Arc<Client>, mut stream: UnixStream) {
    let mut pending: Vec<u8> = Vec::new();
    let mut buffer = [0u8; READ_BUFFER];
    'reader: loop {
        let read = stream.read(&mut buffer);
        match read {
            Ok(0) => break,
            Ok(count) => {
                pending.extend_from_slice(&buffer[..count]);
                // One linear pass over the buffered bytes: `cursor` only moves
                // forward, so N frames cost O(N) total instead of O(N²).
                let mut cursor = 0usize;
                loop {
                    let offset = match pending[cursor..].iter().position(|byte| *byte == b'\n') {
                        Some(offset) => offset,
                        None => break,
                    };
                    let end = cursor + offset;
                    if end - cursor > MAX_FRAME_BYTES {
                        let _ = bridge.send(
                            &client,
                            &json!({ "type": "error", "error": "frame too large" }),
                        );
                        break 'reader;
                    }
                    let text = String::from_utf8_lossy(&pending[cursor..end]).into_owned();
                    cursor = end + 1;
                    if text.trim().is_empty() {
                        continue;
                    }
                    if !handle_line(&bridge, &client, &text) {
                        break 'reader;
                    }
                }
                pending.drain(..cursor);
                // A frame that never ends must not grow the buffer forever.
                if pending.len() > MAX_FRAME_BYTES {
                    let _ = bridge.send(
                        &client,
                        &json!({ "type": "error", "error": "frame too large" }),
                    );
                    break 'reader;
                }
            }
            Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => break,
        }
    }
    bridge.remove_client(&client);
    let _ = stream.flush();
}

/// Returns false when the peer must be dropped (non-object command, matching
/// the Python `_handle_line` crash-on-AttributeError behaviour, or a client
/// whose write queue is full/failed).
fn handle_line(bridge: &Arc<Bridge>, client: &Client, line: &str) -> bool {
    let command: Value = match serde_json::from_str(line) {
        Ok(value) => value,
        Err(err) => {
            return bridge.send(
                client,
                &json!({ "type": "error", "error": format!("bad json: {err}") }),
            );
        }
    };
    let map = match command.as_object() {
        Some(map) => map,
        // Python: execute() calls command.get("cmd") -> AttributeError, and
        // the error handler repeats the same call, so the client is dropped.
        None => return false,
    };

    match bridge.execute(map) {
        Ok(Some(ack)) => bridge.send(
            client,
            &json!({
                "type": "ack",
                "cmd": map.get("cmd").cloned().unwrap_or(Value::Null),
                "data": ack,
            }),
        ),
        Ok(None) => true,
        Err(err) => bridge.send(
            client,
            &json!({
                "type": "error",
                "cmd": map.get("cmd").cloned().unwrap_or(Value::Null),
                "error": err.to_string(),
            }),
        ),
    }
}
