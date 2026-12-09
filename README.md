<p align="center">
  <img src=".github/assets/banner.svg" alt="end4-plasma: Quickshell for KDE Plasma 6 and KWin" width="100%">
</p>

# end4-plasma

The [end4-pC](https://github.com/pctrade/end4-pC) desktop, brought to KDE
Plasma 6 on Wayland. You get the end4 bar, dock, overview and widgets while
KWin keeps managing your windows and displays.

[Install](#installation) · [Update or roll back](#updates-and-recovery) ·
[Shortcuts](#shortcuts) · [Contributing](CONTRIBUTING.md)

## What changes in Plasma?

The installer starts Quickshell in your current Plasma session and stops
`plasma-plasmashell.service`. End4 draws the panels, wallpaper and
notifications while it's running. Uninstall brings the stock Plasma shell
back. The default install leaves the display manager alone.

## Installation

Start in a **Plasma Wayland** session on an Arch-based distro. The installer
checks for Arch or an `arch` entry in `ID_LIKE`, and for `pacman`.
That's the installer's gate, not a claim that every Arch derivative has
been tested.

From a checkout of this repo:

```sh
python3 kde/bin/end4-installer --preflight
python3 kde/bin/end4-installer --dry-run
python3 kde/bin/end4-installer --install
```

Preflight checks for Quickshell, KWin, `qdbus6`, `kscreen-doctor` and
other dependencies. If packages are missing, run
`python3 kde/bin/end4-installer --install-packages` and review the system
authentication prompt, then run preflight again. The dry run shows the plan
without applying it.

A versioned release uses its prebuilt Linux x86-64 Rust bridge. It checks the
version pin, file size and SHA-256 before changing your installation. You
don't need Cargo for that route. If you already have the pinned file, add
`--bridge-file PATH` to `--install` to install it offline.

For development, use `--build-from-source` with Cargo and Rust 1.87 or later.
An ordinary source checkout without a release pin keeps the development
default: build Rust when Cargo is available. Use `--no-rust` to select
the Python bridge instead; it needs `python-dbus` and `python-gobject`.
Run the installer without flags for the graphical wizard (requires PyQt6).
See [packaging the release bridge](kde/bridge-rs/RELEASE.md).

The shell is ready when your end4 bar appears. The installer adds an XDG
autostart entry so the shell starts at future Plasma logins. The legacy
`kde/install.sh` provides a dedicated login entry, but its changes aren't
tracked by the transactional installer.

## Updates and recovery

In Plasma, **Settings → About → Update Dots** opens the updater in Kitty.
The dashboard has the same action. From an interactive terminal you can
also run:

```sh
python3 shell/scripts/end4-plasma-update.py
```

The updater works on a clean checkout installed with the transactional
installer. It follows `main` or `master` at
[mafuzyk/end4-plasma](https://github.com/mafuzyk/end4-plasma). It stages the
new revision separately, shows the old and new commits, and asks before
applying them. For a Rust install, it uses a new release's pinned binary
without Cargo when a release pin is present. It stops if it finds changes it would overwrite. Log out
and back in to start the new version. The updater doesn't change system
packages or switch the display manager.

Use the rollback ID printed by the updater or installer to undo one
transaction. Keep the checkouts it refers to.

```sh
python3 kde/bin/end4-installer --rollback ID
```

Replace `ID` with the ID from that run. To remove the managed installation
and return to stock Plasma:

```sh
python3 kde/bin/end4-installer --uninstall
```

Run `python3 kde/bin/end4-installer --help` for the complete command list.

## Shortcuts

You can rebind these in **System Settings → Shortcuts → KWin**.

| Shortcut | Action |
| --- | --- |
| Tap Meta | Open the launcher on release |
| Meta+Tab | Overview |
| Meta+A / Meta+Shift+A | Left / right sidebar |
| Meta+, | Settings |
| Meta+V | Clipboard history |
| Meta+Shift+S | Region screenshot |
| Meta+L | Lock through KDE |
| Meta+Shift+1–9 | Move the active window to a virtual desktop |

## Settings and themes

End4 has its own settings. The Plasma page uses
`kde/bin/end4-plasma-settings` to change supported KDE options, including
input, desktops, effects, Night Light and power. Display mode and scale
changes revert if you don't confirm within 15 seconds. End4's wallpaper
setting changes its own desktop, not Plasma's.

The [custom lockscreen](kde/lock-theme/README.md) is a separate KDE theme
preview. KDE still handles authentication. There is also an
[optional SDDM theme](kde/login/sddm-theme/README.md). The normal install
doesn't enable either greeter theme.

## How it fits together

A [KWin script](kde/kwin/end4-pc-bridge/) sends windows, desktops and
outputs over D-Bus. The bridge passes that state to Quickshell over a
local socket and forwards window actions back to KWin. A small
`hyprctl` shim covers the upstream calls that still exist in the shell.
The [API map](docs/HYPRLAND-API-MAP.md) goes into detail.

Hyprland-only effects and layer rules don't carry over. Dock and overview
thumbnails are snapshots, not a live feed. Real-hardware multi-monitor
coverage is still limited.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for test commands. When reporting a
desktop bug, include the versions of Plasma, KWin, Qt and Quickshell and
what you were doing when it happened.

## Credits and license

End4-plasma builds on [pctrade's end4-pC](https://github.com/pctrade/end4-pC),
a fork of [end-4's illogical-impulse](https://github.com/end-4/dots-hyprland).

The project uses [GPL-3.0-only](LICENSE), the same GNU GPL v3 as
[pctrade/end4-pC](https://github.com/pctrade/end4-pC/blob/main/LICENSE).
See [shell/LICENSE](shell/LICENSE) for the vendored shell's copy. Third-party
notices and licenses still apply to their respective files. See [asset credits](ASSET-CREDITS.md).
