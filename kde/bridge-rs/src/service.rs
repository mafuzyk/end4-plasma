//! `org.end4.KWinBridge` object at `/State`.
//!
//! `main.js` calls `PushState`, `WindowActivated` and `ShortcutPressed`. The
//! `Update`/`Shortcut` aliases are additive forward-compatibility names for
//! the Phase 4a brief; the shipped KWin script never emits them.

use std::sync::Arc;

use crate::bridge::Bridge;

pub struct StateService {
    pub bridge: Arc<Bridge>,
}

#[zbus::interface(name = "org.end4.KWinBridge")]
impl StateService {
    #[zbus(name = "PushState")]
    fn push_state(&self, payload: &str) -> zbus::fdo::Result<()> {
        // The Python daemon installs the move-desktop shortcuts before the
        // first state push. Doing it on a worker keeps the zbus executor free
        // of nested blocking calls.
        self.bridge.maybe_setup_move_shortcuts();
        self.bridge
            .push_state(payload)
            .map_err(zbus::fdo::Error::Failed)
    }

    #[zbus(name = "Update")]
    fn update(&self, payload: &str) -> zbus::fdo::Result<()> {
        self.push_state(payload)
    }

    #[zbus(name = "WindowActivated")]
    fn window_activated(&self, window_id: &str) {
        self.bridge.broadcast_window_activated(window_id);
    }

    #[zbus(name = "ShortcutPressed")]
    fn shortcut_pressed(&self, name: &str) {
        println!("shortcut pressed: {name}");
        self.bridge.broadcast_shortcut(name);
    }

    #[zbus(name = "Shortcut")]
    fn shortcut(&self, name: &str) {
        self.shortcut_pressed(name);
    }
}
