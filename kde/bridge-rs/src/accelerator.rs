//! KGlobalAccel lifecycle.
//!
//! `org.kde.kglobalaccel` lives inside `kwin_wayland`, and at login the bridge
//! starts before KWin owns that name. `doRegister`/`setShortcut` then fail with
//! `org.freedesktop.DBus.Error.ServiceUnknown`, and a one-shot attempt never
//! recovers. This supervisor waits for the service, registers once per KWin
//! owner, and re-registers after an owner replacement (KWin restart) without
//! duplicating registration or socket signal subscriptions.
//!
//! Registration keeps `KGlobalAccel`'s `IsDefault` flag (2): user overrides in
//! System Settings win over the built-in Meta launcher binding.

use std::sync::Arc;
use std::thread;
use std::time::Duration;

use zbus::blocking::{Connection, MessageIterator, Proxy};
use zbus::message::Type;
use zbus::MatchRule;

use crate::bridge::{Bridge, KGLOBALACCEL_BUS};

const INITIAL_RETRY: Duration = Duration::from_millis(200);
const MAX_RETRY: Duration = Duration::from_secs(5);

/// What the observed owner changed to, or `Ignored` when the owner is the same
/// one already handled.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OwnerEvent {
    Ignored,
    Appeared { generation: u64, owner: String },
    Lost { generation: u64 },
}

/// Tracks the KGlobalAccel name owner across `NameOwnerChanged` signals.
///
/// A generation is bumped on every real transition so an in-flight
/// registration attempt for an owner that is already gone can stop instead of
/// duplicating work on the new owner.
#[derive(Debug, Default)]
pub struct OwnerWatch {
    owner: Option<String>,
    generation: u64,
    initialized: bool,
}

impl OwnerWatch {
    /// Generation of the last real owner transition.
    pub fn generation(&self) -> u64 {
        self.generation
    }

    /// Feed the current/new owner. The first observation only seeds the state:
    /// an absent service at login is not a "lost" transition.
    pub fn observe(&mut self, owner: Option<String>) -> OwnerEvent {
        if !self.initialized {
            self.initialized = true;
            self.owner = owner.clone();
            return match owner {
                Some(owner) => {
                    self.generation = 1;
                    OwnerEvent::Appeared {
                        generation: self.generation,
                        owner,
                    }
                }
                None => OwnerEvent::Ignored,
            };
        }

        if self.owner == owner {
            return OwnerEvent::Ignored;
        }

        self.owner = owner;
        self.generation += 1;
        match self.owner.clone() {
            Some(owner) => OwnerEvent::Appeared {
                generation: self.generation,
                owner,
            },
            None => OwnerEvent::Lost {
                generation: self.generation,
            },
        }
    }
}

fn watch_owner_changes(connection: &Connection) -> zbus::Result<MessageIterator> {
    let rule = MatchRule::builder()
        .msg_type(Type::Signal)
        .sender("org.freedesktop.DBus")?
        .path("/org/freedesktop/DBus")?
        .interface("org.freedesktop.DBus")?
        .member("NameOwnerChanged")?
        .add_arg(KGLOBALACCEL_BUS)?
        .build();
    MessageIterator::for_match_rule(rule, connection, Some(64))
}

fn current_owner(connection: &Connection) -> Option<String> {
    let proxy = Proxy::new(
        connection,
        "org.freedesktop.DBus",
        "/org/freedesktop/DBus",
        "org.freedesktop.DBus",
    )
    .ok()?;
    let owner: String = proxy
        .call("GetNameOwner", &(KGLOBALACCEL_BUS.to_string(),))
        .ok()?;
    Some(owner)
}

fn name_owner_changed(message: &zbus::Message) -> Option<(String, String, String)> {
    message
        .body()
        .deserialize::<(String, String, String)>()
        .ok()
}

fn handle_owner(bridge: &Arc<Bridge>, owner: Option<String>) {
    match bridge.observe_accelerator_owner(owner) {
        OwnerEvent::Appeared { generation, owner } => {
            // A fresh owner means a fresh KGlobalAccel process (KWin restart):
            // let the move-desktop setup re-evaluate its guarded defaults.
            bridge.reset_move_shortcuts();
            let bridge = bridge.clone();
            thread::spawn(move || register(bridge, generation, owner));
        }
        OwnerEvent::Lost { .. } => bridge.reset_move_shortcuts(),
        OwnerEvent::Ignored => {}
    }
}

/// Register the launcher and move-desktop shortcuts against one owner.
///
/// KWin may own the bus name before KGlobalAccel finished loading its config,
/// so failures are retried while that owner is still current. A later owner
/// bumps the generation and makes this loop exit without touching the new one.
fn register(bridge: Arc<Bridge>, generation: u64, owner: String) {
    let mut delay = INITIAL_RETRY;
    let mut reported = false;
    loop {
        if !bridge.accelerator_is_current(generation) {
            return;
        }
        match bridge.setup_launcher_shortcut() {
            Ok(()) => {
                println!("launcher shortcut registered on Super");
                bridge.setup_move_desktop_shortcuts();
                return;
            }
            Err(err) => {
                if !reported {
                    println!("launcher shortcut registration pending for {owner}: {err}");
                    reported = true;
                }
            }
        }
        thread::sleep(delay);
        delay = (delay * 2).min(MAX_RETRY);
    }
}

/// Start the KGlobalAccel supervisor. Signals are subscribed once and are
/// independent of the name owner, so owner replacement never duplicates them.
pub fn spawn_supervisor(bridge: Arc<Bridge>) {
    thread::spawn(move || {
        let connection = match Connection::session() {
            Ok(connection) => connection,
            Err(err) => {
                eprintln!("end4-kwin-bridge: KGlobalAccel supervisor unavailable: {err}");
                return;
            }
        };
        // Subscribe first, then read the current owner: a start that lands in
        // between the two is delivered by the queued signal instead of missed.
        let changes = match watch_owner_changes(&connection) {
            Ok(changes) => changes,
            Err(err) => {
                eprintln!("end4-kwin-bridge: cannot watch NameOwnerChanged: {err}");
                return;
            }
        };
        handle_owner(&bridge, current_owner(&connection));
        for message in changes {
            let Ok(message) = message else { continue };
            let Some((name, _old, new_owner)) = name_owner_changed(&message) else {
                continue;
            };
            if name != KGLOBALACCEL_BUS {
                continue;
            }
            let new_owner = if new_owner.is_empty() {
                None
            } else {
                Some(new_owner)
            };
            handle_owner(&bridge, new_owner);
        }
    });
}

#[cfg(test)]
mod tests {
    use super::{OwnerEvent, OwnerWatch};

    #[test]
    fn absent_service_at_login_is_not_a_loss() {
        let mut watch = OwnerWatch::default();
        assert_eq!(watch.observe(None), OwnerEvent::Ignored);
        assert_eq!(watch.observe(None), OwnerEvent::Ignored);
    }

    #[test]
    fn late_owner_appears_once() {
        let mut watch = OwnerWatch::default();
        assert_eq!(watch.observe(None), OwnerEvent::Ignored);
        assert_eq!(
            watch.observe(Some(":1.7".into())),
            OwnerEvent::Appeared {
                generation: 1,
                owner: ":1.7".into()
            }
        );
        // Duplicate NameOwnerChanged deliveries for the same owner must not
        // register again.
        assert_eq!(watch.observe(Some(":1.7".into())), OwnerEvent::Ignored);
    }

    #[test]
    fn owner_replacement_bumps_generation_after_loss() {
        let mut watch = OwnerWatch::default();
        watch.observe(Some(":1.7".into()));
        assert_eq!(watch.observe(None), OwnerEvent::Lost { generation: 2 });
        assert_eq!(
            watch.observe(Some(":1.9".into())),
            OwnerEvent::Appeared {
                generation: 3,
                owner: ":1.9".into()
            }
        );
    }

    #[test]
    fn direct_replacement_bumps_generation() {
        let mut watch = OwnerWatch::default();
        watch.observe(Some(":1.7".into()));
        assert_eq!(
            watch.observe(Some(":1.9".into())),
            OwnerEvent::Appeared {
                generation: 2,
                owner: ":1.9".into()
            }
        );
    }
}
