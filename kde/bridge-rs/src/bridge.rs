//! Runtime bridge state: socket clients, state cache, and KWin/KGlobalAccel
//! calls. One instance per daemon, shared through an `Arc`.

use std::fs;
use std::io::Write;
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{sync_channel, SyncSender, TrySendError};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use zbus::blocking::{Connection, Proxy};

use end4_kwin_bridge::commands::{self, BusCall, CommandError};
use end4_kwin_bridge::normalize::{canonical, dump_compact, without_shell_windows};
use end4_kwin_bridge::Paths;

use crate::accelerator::{OwnerEvent, OwnerWatch};

pub const KWIN_BUS: &str = "org.kde.KWin";
pub const KGLOBALACCEL_BUS: &str = "org.kde.kglobalaccel";
pub const KGLOBALACCEL_PATH: &str = "/kglobalaccel";
pub const KGLOBALACCEL_IFACE: &str = "org.kde.KGlobalAccel";

pub const SCRIPT_CLEANUP_DELAY: Duration = Duration::from_millis(1500);
pub const LAUNCHER_DEDUPE: Duration = Duration::from_millis(350);

pub const LAUNCHER_ACTION_ID: [&str; 4] = ["end4", "launcher", "end4-pC", "Launcher"];
pub const LAUNCHER_KEYS: [i32; 2] = [268_435_488, 16_777_250];

pub const MOVE_DESKTOP_PRIMARY_KEYS: [i32; 9] = [
    0x1000_0021, // Meta+!
    0x1000_0040, // Meta+@
    0x1000_0023, // Meta+#
    0x1000_0024, // Meta+$
    0x1000_0025, // Meta+%
    0x1000_005E, // Meta+^
    0x1000_0026, // Meta+&
    0x1000_002A, // Meta+*
    0x1000_0028, // Meta+(
];

pub const QT_META: i32 = 0x1000_0000;
pub const QT_SHIFT: i32 = 0x0200_0000;
pub const QT_KEY_DEAD_DIAERESIS: i32 = 0x0100_1257;

/// Per-client queue depth. A client that falls 64 frames behind is dropped:
/// the alternative (blocking the broadcaster on a slow socket) stalls every
/// other client and the accept loop.
pub const CLIENT_QUEUE_DEPTH: usize = 64;
pub const CLIENT_WRITE_TIMEOUT: Duration = Duration::from_secs(2);

pub struct Client {
    /// Frames are queued, never written from the broadcasting thread, so a
    /// stalled client can never hold up `push_state`, `broadcast` or `accept`.
    sender: SyncSender<Arc<[u8]>>,
    /// Extra handle on the same socket, used only to unblock the reader and
    /// writer threads when the client is dropped.
    control: UnixStream,
    closed: Arc<AtomicBool>,
}

impl Client {
    fn new(writer: UnixStream) -> Option<Arc<Self>> {
        let control = writer.try_clone().ok()?;
        let (sender, receiver) = sync_channel::<Arc<[u8]>>(CLIENT_QUEUE_DEPTH);
        let closed = Arc::new(AtomicBool::new(false));
        let writer_flag = closed.clone();
        thread::spawn(move || {
            let mut writer = writer;
            // A peer that stops reading must not pin a thread (or a broadcast)
            // forever; the timeout turns the stall into a clean disconnect.
            let _ = writer.set_write_timeout(Some(CLIENT_WRITE_TIMEOUT));
            for frame in receiver {
                if writer.write_all(&frame).is_err() {
                    writer_flag.store(true, Ordering::SeqCst);
                    break;
                }
            }
            let _ = writer.flush();
            let _ = writer.shutdown(Shutdown::Both);
            writer_flag.store(true, Ordering::SeqCst);
        });
        Some(Arc::new(Self {
            sender,
            control,
            closed,
        }))
    }

    /// `false` means the client is full or gone and must be dropped.
    fn try_send(&self, frame: &Arc<[u8]>) -> bool {
        if self.closed.load(Ordering::SeqCst) {
            return false;
        }
        match self.sender.try_send(frame.clone()) {
            Ok(()) => true,
            Err(TrySendError::Full(_)) | Err(TrySendError::Disconnected(_)) => false,
        }
    }

    /// Idempotent: shuts the socket down so both the writer thread's
    /// `write_all` and the reader thread's `read` return immediately.
    fn close(&self) {
        if !self.closed.swap(true, Ordering::SeqCst) {
            let _ = self.control.shutdown(Shutdown::Both);
        }
    }
}

/// State cache and client list share one mutex so a replay can be enqueued and
/// the client registered atomically: no broadcast can slip in between the
/// cached snapshot and the client joining the list, and ordering is stable.
pub struct Shared {
    pub last_state: Option<String>,
    pub clients: Vec<Arc<Client>>,
}

pub struct Bridge {
    pub paths: Paths,
    pub bus: Connection,
    pub shared: Mutex<Shared>,
    pub script_seq: AtomicU64,
    pub move_shortcuts_ready: AtomicBool,
    pub move_shortcuts_setup: AtomicBool,
    pub last_launcher: Mutex<Option<Instant>>,
    pub accelerator: Mutex<OwnerWatch>,
}

fn frame(message: &Value) -> Arc<[u8]> {
    let mut line = dump_compact(message);
    line.push('\n');
    Arc::from(line.into_bytes())
}

impl Bridge {
    pub fn new(paths: Paths, bus: Connection) -> Self {
        Self {
            paths,
            bus,
            shared: Mutex::new(Shared {
                last_state: None,
                clients: Vec::new(),
            }),
            script_seq: AtomicU64::new(0),
            move_shortcuts_ready: AtomicBool::new(false),
            move_shortcuts_setup: AtomicBool::new(false),
            last_launcher: Mutex::new(None),
            accelerator: Mutex::new(OwnerWatch::default()),
        }
    }

    // -- KGlobalAccel lifecycle ------------------------------------------

    /// Record the current `org.kde.kglobalaccel` owner and report whether it
    /// is a new owner. Duplicate signals for the same owner are ignored.
    pub fn observe_accelerator_owner(&self, owner: Option<String>) -> OwnerEvent {
        self.accelerator
            .lock()
            .expect("accelerator poisoned")
            .observe(owner)
    }

    /// True while `generation` still matches the owner the work was started
    /// for. A KWin restart bumps the generation and retires stale attempts.
    pub fn accelerator_is_current(&self, generation: u64) -> bool {
        self.accelerator
            .lock()
            .expect("accelerator poisoned")
            .generation()
            == generation
    }

    /// Allow the guarded move-desktop defaults to be re-evaluated for a new
    /// KGlobalAccel owner; user-customised bindings are still skipped.
    pub fn reset_move_shortcuts(&self) {
        self.move_shortcuts_ready.store(false, Ordering::SeqCst);
    }

    // -- socket plumbing -------------------------------------------------

    /// Queue a frame for one client. Returns `false` when it must be dropped.
    pub fn send(&self, client: &Client, message: &Value) -> bool {
        let payload = frame(message);
        if client.try_send(&payload) {
            return true;
        }
        client.close();
        false
    }

    /// Register a client and enqueue the cached snapshot under the same lock
    /// that `push_state` uses. No socket I/O happens here: the frames go into
    /// the client's bounded queue and the writer thread does the writing.
    ///
    /// `None` means the server is at `MAX_CLIENTS`; the caller drops the
    /// stream, which closes the connection cleanly.
    pub fn register_client(&self, writer: UnixStream) -> Option<Arc<Client>> {
        let client = Client::new(writer)?;
        let mut shared = self.shared.lock().expect("shared poisoned");
        if shared.clients.len() >= crate::socket::MAX_CLIENTS {
            drop(shared);
            client.close();
            return None;
        }
        if let Some(state) = shared.last_state.as_deref() {
            if let Ok(data) = serde_json::from_str::<Value>(state) {
                let _ = client.try_send(&frame(&json!({ "type": "state", "data": data })));
            }
        }
        shared.clients.push(client.clone());
        Some(client)
    }

    pub fn remove_client(&self, client: &Arc<Client>) {
        {
            let mut shared = self.shared.lock().expect("shared poisoned");
            shared.clients.retain(|other| !Arc::ptr_eq(other, client));
        }
        client.close();
    }

    pub fn broadcast(&self, message: &Value) {
        let payload = frame(message);
        let mut shared = self.shared.lock().expect("shared poisoned");
        let clients = std::mem::take(&mut shared.clients);
        for client in clients {
            if client.try_send(&payload) {
                shared.clients.push(client);
            } else {
                client.close();
            }
        }
    }

    /// Collapse the press + modifier-release pair of the launcher tap.
    pub fn broadcast_shortcut(&self, name: &str) {
        if name == "launcher" {
            let mut last = self.last_launcher.lock().expect("launcher poisoned");
            let now = Instant::now();
            if let Some(previous) = *last {
                if now.duration_since(previous) < LAUNCHER_DEDUPE {
                    return;
                }
            }
            *last = Some(now);
        }
        self.broadcast(&json!({ "type": "shortcut", "name": name }));
    }

    pub fn broadcast_window_activated(&self, window_id: &str) {
        self.broadcast(&json!({
            "type": "event",
            "name": "windowActivated",
            "windowId": window_id,
        }));
    }

    // -- state -----------------------------------------------------------

    pub fn push_state(&self, payload: &str) -> Result<(), String> {
        let normalized = without_shell_windows(payload).map_err(|err| err.to_string())?;
        let canonical_state = canonical(&normalized);
        let mut shared = self.shared.lock().expect("shared poisoned");
        if shared.last_state.as_deref() == Some(canonical_state.as_str()) {
            return Ok(());
        }
        shared.last_state = Some(canonical_state.clone());
        // Ordering parity with the Python daemon: the state file is written
        // before the broadcast, so a client that sees the socket line can read
        // the matching snapshot. A local file write is not socket I/O, so the
        // mutex is still never held across a send.
        let _ = fs::write(&self.paths.state, &normalized);
        // Python parses the cached state for every broadcast; unparseable
        // payloads fail the D-Bus call instead of emitting a null snapshot.
        let data: Value =
            serde_json::from_str(&canonical_state).map_err(|err| format!("bad json: {err}"))?;
        let state_frame = frame(&json!({ "type": "state", "data": data }));
        let clients = std::mem::take(&mut shared.clients);
        for client in clients {
            if client.try_send(&state_frame) {
                shared.clients.push(client);
            } else {
                client.close();
            }
        }
        Ok(())
    }

    // -- commands --------------------------------------------------------

    pub fn execute(
        self: &Arc<Self>,
        command: &serde_json::Map<String, Value>,
    ) -> Result<Option<Value>, CommandError> {
        let plan = commands::plan(command, &self.paths)?;
        for source in &plan.scripts {
            self.run_kwin_script(source)?;
        }
        // `unloadScript` failures are swallowed: the Python daemon ignores
        // them (`kde/bin/end4-kwin-bridge:359`) so a stale or absent script
        // never blocks `loadScript` + `start` during a reload.
        commands::run_bus_calls(plan.bus_calls, |call| self.bus_call(call))?;
        if plan.reset_move_shortcuts_ready {
            self.move_shortcuts_ready.store(false, Ordering::SeqCst);
            self.setup_move_desktop_shortcuts();
        }
        Ok(plan.ack)
    }

    pub fn run_kwin_script(self: &Arc<Self>, source: &str) -> Result<(), CommandError> {
        let _ = fs::create_dir_all(&self.paths.script_dir);
        let seq = self.script_seq.fetch_add(1, Ordering::SeqCst) + 1;
        let name = format!("end4cmd{}{seq}", std::process::id());
        let path = self.paths.script_dir.join(format!("{name}.js"));
        fs::write(&path, source).map_err(|err| CommandError(err.to_string()))?;
        self.bus_call(BusCall::LoadScript {
            path: path.to_string_lossy().into_owned(),
            name: name.clone(),
        })?;
        self.bus_call(BusCall::Start)?;
        let bridge = self.clone();
        thread::spawn(move || {
            thread::sleep(SCRIPT_CLEANUP_DELAY);
            let _ = bridge.bus_call(BusCall::UnloadScript { name });
            let _ = fs::remove_file(path);
        });
        Ok(())
    }

    pub fn bus_call(&self, call: BusCall) -> Result<(), CommandError> {
        let result: zbus::Result<()> = match call {
            BusCall::SetCurrentDesktop(index) => self.call_root("setCurrentDesktop", &(index,)),
            BusCall::NextDesktop => self.call_root("nextDesktop", &()),
            BusCall::PreviousDesktop => self.call_root("previousDesktop", &()),
            BusCall::LoadScript { path, name } => {
                self.call_scripting("loadScript", &(path.as_str(), name.as_str()))
            }
            BusCall::UnloadScript { name } => {
                self.call_scripting("unloadScript", &(name.as_str(),))
            }
            BusCall::Start => self.call_scripting("start", &()),
        };
        result.map_err(|err| CommandError(err.to_string()))
    }

    fn call_root<B>(&self, member: &str, body: &B) -> zbus::Result<()>
    where
        B: serde::Serialize + zbus::zvariant::Type,
    {
        let proxy = Proxy::new(&self.bus, KWIN_BUS, "/KWin", "org.kde.KWin")?;
        // KWin methods may return a bool/int body; Python ignores it.
        proxy.call_method(member, body).map(|_| ())
    }

    fn call_scripting<B>(&self, member: &str, body: &B) -> zbus::Result<()>
    where
        B: serde::Serialize + zbus::zvariant::Type,
    {
        let proxy = Proxy::new(&self.bus, KWIN_BUS, "/Scripting", "org.kde.kwin.Scripting")?;
        proxy.call_method(member, body).map(|_| ())
    }

    // -- shortcuts -------------------------------------------------------

    fn kg_proxy(&self) -> zbus::Result<Proxy<'static>> {
        Proxy::new(
            &self.bus,
            KGLOBALACCEL_BUS,
            KGLOBALACCEL_PATH,
            KGLOBALACCEL_IFACE,
        )
    }

    /// Register the Super launcher action with the current KGlobalAccel owner.
    ///
    /// Flag `2` is `KGlobalAccel::SetShortcutFlag::IsDefault`: it records the
    /// built-in binding without overriding one the user set in System
    /// Settings. Callers retry; `doRegister` is safe to repeat only for a new
    /// owner, and the lifecycle supervisor guarantees that.
    pub fn setup_launcher_shortcut(&self) -> zbus::Result<()> {
        let proxy = self.kg_proxy()?;
        let action_id: Vec<String> = LAUNCHER_ACTION_ID.iter().map(|s| s.to_string()).collect();
        proxy.call_method("doRegister", &(action_id.clone(),))?;
        proxy.call_method("setShortcut", &(action_id, LAUNCHER_KEYS.to_vec(), 2u32))?;
        Ok(())
    }

    /// Kick off the move-desktop shortcut setup off the zbus executor thread.
    pub fn maybe_setup_move_shortcuts(self: &Arc<Self>) {
        if self.move_shortcuts_ready.load(Ordering::SeqCst) {
            return;
        }
        if self.move_shortcuts_setup.swap(true, Ordering::SeqCst) {
            return;
        }
        let bridge = self.clone();
        thread::spawn(move || {
            bridge.setup_move_desktop_shortcuts();
            bridge.move_shortcuts_setup.store(false, Ordering::SeqCst);
        });
    }

    /// Augment end4-move-desktop-1..9 with dead-key and Meta+Shift+Digit keys.
    ///
    /// Only untouched single-key defaults are rewritten, so bindings a user
    /// changed in System Settings survive (same rule as the Python daemon).
    pub fn setup_move_desktop_shortcuts(&self) {
        let proxy = match self.kg_proxy() {
            Ok(proxy) => proxy,
            Err(_) => return,
        };

        let mut updated_any = false;
        for (offset, primary) in MOVE_DESKTOP_PRIMARY_KEYS.iter().enumerate() {
            let index = offset as i32 + 1;
            let action = format!("end4-move-desktop-{index}");
            let lookup = vec!["kwin".to_string(), action, String::new(), String::new()];
            let current: Vec<(Vec<i32>,)> = match proxy.call("shortcutKeys", &(lookup,)) {
                Ok(current) => current,
                Err(_) => continue,
            };
            let is_default = current.len() == 1 && current[0].0 == vec![*primary, 0, 0, 0];
            if !is_default {
                if !current.is_empty() {
                    updated_any = true;
                }
                continue;
            }

            let mut keys = vec![*primary];
            if index == 6 {
                // br(abnt2): Shift+6 is Dead_Diaeresis on this layout.
                keys.push(QT_META | QT_KEY_DEAD_DIAERESIS);
            }
            keys.push(QT_META | QT_SHIFT | (0x30 + index));

            let payload: Vec<(Vec<i32>,)> = keys.iter().map(|key| (vec![*key, 0, 0, 0],)).collect();
            let set_id = vec![
                "kwin".to_string(),
                format!("end4-move-desktop-{index}"),
                "KWin".to_string(),
                format!("end4-pC: Move window to desktop {index}"),
            ];
            match proxy.call_method("setShortcutKeys", &(set_id, payload, 4u32)) {
                Ok(_) => updated_any = true,
                Err(err) => println!("move desktop shortcut {index} setup failed: {err}"),
            }
        }

        if updated_any {
            self.move_shortcuts_ready.store(true, Ordering::SeqCst);
        }
    }
}
