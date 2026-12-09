//! Protocol-compatible core of the end4-pC KWin bridge.
//!
//! The frozen contract lives in `kde/tests/fixtures/bridge-protocol.json`.
//! Everything in this crate that is observable over D-Bus, the unix socket or
//! the state file is produced here, so the fixture tests can drive it without
//! a compositor.

pub mod cli;
pub mod commands;
pub mod normalize;
pub mod paths;

pub use commands::{plan, run_bus_calls, BusCall, CommandError, Plan};
pub use normalize::{canonical, dump_compact, without_shell_windows, NormalizeError};
pub use paths::Paths;
