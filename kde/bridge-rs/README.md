# end4-kwin-bridge (Rust)

Drop-in replacement for `kde/bin/end4-kwin-bridge`, keeping the frozen
JSON/D-Bus/socket contract in
`kde/tests/fixtures/bridge-protocol.json`.

- D-Bus `org.end4.KWinBridge` at `/State` (`PushState`, `WindowActivated`,
  `ShortcutPressed`, plus the additive `Update`/`Shortcut` aliases).
- Unix socket `$XDG_RUNTIME_DIR/end4-kde/bridge.sock` (NDJSON, mode 0600,
  same envelopes as `KWinBridge.qml`).
- Same `execute()` command set, KWin script injection, and KGlobalAccel
  registration (Meta launcher, Meta+Shift+1..9 including the br(abnt2)
  dead-diaeresis key).

## Runtime limits

- Each client gets a bounded 64-frame queue drained by its own writer thread
  (2 s write timeout); a client that falls behind is dropped so a stalled peer
  never blocks broadcasts or `accept`.
- At most 32 concurrent clients and 1 MiB per NDJSON frame; excess connections
  and oversized frames are closed with an error line.
- MSRV: Rust 1.87.

## Build

```sh
CARGO_TARGET_DIR="$PWD/kde/bridge-rs/target" \
  cargo build --release --manifest-path kde/bridge-rs/Cargo.toml
```

## Test

```sh
CARGO_TARGET_DIR="$PWD/kde/bridge-rs/target" cargo test --offline --manifest-path kde/bridge-rs/Cargo.toml
python3 -m unittest kde.tests.test_bridge_protocol -v
kde/tests/bridge_rust_integration.sh
```

`end4-kwin-bridge daemon` is the service entry point; any other first argument
is a one-shot socket command (`ping`, `reloadScript`, `exec '<json>'`, ...).
