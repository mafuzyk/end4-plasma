# Contributing

Issues and pull requests are welcome. This repository is a KDE Plasma 6 and KWin port of the end4-pC Quickshell shell: `shell/` is the vendored upstream shell adapted for Plasma, and `kde/` holds the KWin script, bridge daemons, helpers and installer.

## Before you change the shell

Develop in a separate worktree or branch, not in a checkout that is linked live as `~/.config/quickshell/end4-pC`. Runtime-facing changes (QML, the KWin script, the bridge, `end4-session`) need a real check in an isolated nested KWin session before they land. The automated tests below are necessary but not sufficient for those changes: run the shell, exercise the surface you touched, and look for QML errors in the log.

Keep Hyprland behaviour intact where the code already gates it. KDE-specific behaviour belongs behind the `WM.compositor === "kwin"` checks, and Plasma settings go through the typed actions in `kde/bin/end4-plasma-settings`, never through a generic KConfig writer.

## Tests

```sh
python3 -m unittest discover -s kde/tests
node --test shell/tests
```

The Rust bridge has its own suite:

```sh
CARGO_TARGET_DIR="$PWD/kde/bridge-rs/target" cargo test --offline --manifest-path kde/bridge-rs/Cargo.toml
```

A few manual probe scripts under `kde/tests/` (for example `virtual_monitor_matrix.sh` and `bridge_login_order.sh`) default `QS_BIN` to the maintainer's machine. Set `QS_BIN` to your own `qs` binary before running them:

```sh
QS_BIN=/path/to/qs kde/tests/virtual_monitor_matrix.sh
```

## Installer changes

If you touch `kde/bin/end4-installer` or `kde/installer/`, check the flag list against `python3 kde/bin/end4-installer --help` before documenting it. The installer only accepts Arch-based systems (`ID=arch` or an exact `arch` token in `ID_LIKE`, with a real `pacman`), and the unit tests above must pass. `kde/install.sh` is the legacy installer and still needs to keep working as described in the README.

## Proposing changes

Small, scoped pull requests are easiest to review. Say what you ran, including the Plasma, KWin, Qt and Quickshell versions when the change touches the shell or the bridge. If a change only makes sense on your machine, say so in the pull request instead of hiding it behind a default path.

## License

This repository is licensed under the GNU General Public License v3.0. The full text is in the root `LICENSE` file, taken from upstream [pctrade/end4-pC](https://github.com/pctrade/end4-pC). `shell/LICENSE` carries the same GPL-3.0 text for the vendored shell. Keep changes in the tree they belong to (`shell/` for upstream shell work, `kde/` for Plasma and KWin work).
