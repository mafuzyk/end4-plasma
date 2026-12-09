//! KGlobalAccel signal listeners.
//!
//! KWin's `registerShortcut` callback only fires on press; the launcher opens
//! on release (tap semantics), so the release signal comes from KGlobalAccel.
//!
//! The match rules deliberately filter only interface/member (and path where
//! applicable), not the sender name. `org.kde.kglobalaccel` lives inside
//! `kwin_wayland` and may not exist yet when the bridge starts; a sender-bound
//! proxy subscription fails at construction and never recovers. These rules
//! are registered once on the bus and keep working across late starts and
//! KWin owner replacement, so there is nothing to re-subscribe (and duplicate).

use std::sync::Arc;
use std::thread;

use zbus::blocking::{Connection, MessageIterator};
use zbus::message::Type;
use zbus::MatchRule;

use crate::bridge::Bridge;

const COMPONENT_IFACE: &str = "org.kde.kglobalaccel.Component";

fn signal_pair(message: &zbus::Message) -> Option<(String, String)> {
    let body = message.body();
    if let Ok((component, shortcut, _)) = body.deserialize::<(String, String, i64)>() {
        return Some((component, shortcut));
    }
    if let Ok((component, shortcut, _)) = body.deserialize::<(String, String, u32)>() {
        return Some((component, shortcut));
    }
    if let Ok((component, shortcut, _)) = body.deserialize::<(String, String, i32)>() {
        return Some((component, shortcut));
    }
    if let Ok((component, shortcut)) = body.deserialize::<(String, String)>() {
        return Some((component, shortcut));
    }
    None
}

fn message_path(message: &zbus::Message) -> Option<String> {
    message
        .header()
        .path()
        .map(|path| path.as_str().to_string())
}

fn listen<F>(member: &'static str, handler: F)
where
    F: Fn(&zbus::Message, String, String) + Send + 'static,
{
    thread::spawn(move || {
        let connection = match Connection::session() {
            Ok(connection) => connection,
            Err(_) => return,
        };
        let rule = match MatchRule::builder()
            .msg_type(Type::Signal)
            .interface(COMPONENT_IFACE)
            .and_then(|rule| rule.member(member))
        {
            Ok(rule) => rule.build(),
            Err(_) => return,
        };
        let messages = match MessageIterator::for_match_rule(rule, &connection, Some(64)) {
            Ok(messages) => messages,
            Err(_) => return,
        };
        for message in messages {
            let Ok(message) = message else { continue };
            if let Some((component, shortcut)) = signal_pair(&message) {
                handler(&message, component, shortcut);
            }
        }
    });
}

pub fn spawn_listeners(bridge: Arc<Bridge>) {
    let pressed = bridge.clone();
    listen(
        "globalShortcutPressed",
        move |message, component, shortcut| {
            if message_path(message).as_deref() != Some("/component/end4") {
                return;
            }
            if component == "end4" && shortcut == "launcher" {
                println!("launcher pressed");
                pressed.broadcast_shortcut("launcher");
            }
        },
    );

    let released = bridge.clone();
    listen(
        "globalShortcutReleased",
        move |message, component, shortcut| {
            let path = message_path(message);
            if path.as_deref() != Some("/component/kwin")
                && path.as_deref() != Some("/component/end4")
            {
                return;
            }
            let names = (component.as_str(), shortcut.as_str());
            if names == ("kwin", "end4-launcher") || names == ("end4", "launcher") {
                println!("shortcut released: {}/{}", names.0, names.1);
                released.broadcast_shortcut("launcher");
            }
        },
    );
}
