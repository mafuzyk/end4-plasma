<p align="center">
  <img src=".github/assets/banner.svg" alt="end4-plasma: the end4 desktop for KWin on Wayland" width="100%">
</p>

# end4-plasma

The [end4-pC](https://github.com/pctrade/end4-pC) desktop for KDE Plasma 6 on Wayland. Quickshell replaces the Plasma panels, wallpaper and notifications with end4's bar, dock and widgets. KWin still manages your windows, shortcuts and displays.

[Install](#installation) · [Update or roll back](#updates-and-recovery) · [Shortcuts](#shortcuts) · [How the port works](#how-the-port-works)

## Desktop preview

![The end4 desktop with a terminal identifying the session as KDE Plasma and KWin (Wayland)](.github/assets/screenshots/plasma-kwin-terminal.webp)

The desktop above uses the **Ryuko** online preset. Its wallpaper isn't bundled. A fresh install starts with **Plasma Material**: a single bottom panel with the launcher and tasks on the left, the tray and clock on the right, and [Scarlet Tree (dark) by axo1otl](ASSET-CREDITS.md) as the wallpaper.

<details>
<summary>See the desktop widgets and optional login screen</summary>

![Material widgets, the end4 bar and the dock with no windows open](.github/assets/screenshots/material-desktop.webp)

![The optional dark SDDM theme in a test greeter](.github/assets/screenshots/sddm-preview.webp)

The login preview uses a test account. The standard install doesn't change your login screen.

</details>

## Installation

Start in a **Plasma 6 Wayland session** on Arch or an Arch-based distro with pacman and systemd. The installer has been tested in CachyOS and EndeavourOS VMs. Other derivatives may pass the checks without having been tested.

First, check your dependencies and preview the changes:

```sh
git clone https://github.com/mafuzyk/end4-plasma.git
cd end4-plasma
python3 kde/bin/end4-installer --preflight
python3 kde/bin/end4-installer --dry-run
```

Neither check activates the shell. If preflight reports a missing tool such as `qs` (Quickshell), run `python3 kde/bin/end4-installer --install-packages`, review the system authentication prompt, then repeat the checks.

**Ready to switch?** The next command stops `plasma-plasmashell.service` and starts end4 in your current session. An autostart entry brings end4 back on future logins. Keep the checkout: the live shell links to it.

```sh
python3 kde/bin/end4-installer --install
```

For the graphical wizard, run `python3 kde/bin/end4-installer` without flags. It needs PyQt6 (`python-pyqt6` on Arch); the CLI doesn't. Existing profiles keep their layout and wallpaper. To try the default layout later without changing your wallpaper, choose **My presets → Plasma Material**.

<details>
<summary>Using a local bridge binary or building from source</summary>

The default x86-64 install downloads a prebuilt Rust bridge. It checks the binary's size and SHA-256 against the checkout before applying changes. Cargo isn't required. If you already have the matching binary, add `--bridge-file PATH` to the install command, replacing `PATH` with its location.

To compile the bridge, add `--build-from-source` (Cargo and Rust 1.87 or later). A development checkout without a release pin builds from source when Cargo is available. For the Python bridge, use `--no-rust` with `python-dbus` and `python-gobject`. See the [bridge packaging notes](kde/bridge-rs/RELEASE.md).

The legacy `kde/install.sh` creates a separate login entry. The standard installer doesn't track those changes.

</details>

## Updates and recovery

Open **Settings → About → Update Dots**, or choose **Update Dots** on the dashboard. **Update system** is for your distro packages.

![Dashboard with separate Update Dots and Update system actions](.github/assets/screenshots/update-dots-dashboard.webp)

**The shell follows Git; the Rust bridge follows a release pin.** A bar or settings change can ship on `main` without a new binary. When a build is needed, the checkout names the exact [bridge release](https://github.com/mafuzyk/end4-plasma/releases) it expects. The updater checks that binary instead of picking whichever release is newest.

Update Dots opens Kitty, stages the official checkout and shows the old and new commit IDs. Confirm to apply. **Log out and back in** to see the new shell. If you prefer a terminal, run this from the installed checkout as your desktop user:

```sh
python3 shell/scripts/end4-plasma-update.py
```

The updater won't overwrite local edits or unmanaged files. If you migrated from a manual install and it stops, inspect the file it names before retrying.

### Rollback and uninstall

Keep the checkouts and the backup ID printed after an install or update. To undo one transaction, replace `ID` with that backup ID:

```sh
python3 kde/bin/end4-installer --rollback ID
```

To remove the managed installation and bring back the stock Plasma shell:

```sh
python3 kde/bin/end4-installer --uninstall
```

## Shortcuts

Rebind these in **System Settings → Shortcuts → KWin**.

| Shortcut | Action |
| --- | --- |
| Tap Meta | Open the launcher on release |
| Meta+Tab | Open the overview |
| Meta+A / Meta+Shift+A | Open the left / right sidebar |
| Meta+, | Open end4 settings |
| Meta+V | Show clipboard history |
| Meta+Shift+S | Capture a screen region |
| Meta+L | Lock through KDE |
| Meta+Shift+1–9 | Move the active window to a virtual desktop |

## Settings and themes

Open **Plasma** in end4 settings for input, virtual desktops, effects, Night Light and power controls. When you change a display mode or scale, you have 15 seconds to confirm before it reverts. The wallpaper picker sets end4's background.

The [lockscreen preview](kde/lock-theme/README.md) and [SDDM login theme](kde/login/sddm-theme/README.md) are both optional. The regular install activates neither. KDE handles lockscreen authentication.

## How the port works

A [KWin script](kde/kwin/end4-pc-bridge/) reports windows, desktops and outputs over D-Bus. The bridge passes those changes to Quickshell through a local socket and sends window actions back to KWin. A small `hyprctl` shim handles calls left over from upstream; the [API map](docs/HYPRLAND-API-MAP.md) lists them.

Hyprland-specific effects and layer rules don't carry over. Dock and overview thumbnails are still snapshots, and testing on physical multi-monitor setups is limited.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the test commands. For a desktop bug, report what you were doing and include your Plasma, KWin, Qt and Quickshell versions.

## Credits and license

This port builds on [pctrade's end4-pC](https://github.com/pctrade/end4-pC), a fork of [end-4's illogical-impulse](https://github.com/end-4/dots-hyprland). The port uses [GPL-3.0-only](LICENSE), matching [end4-pC's license](https://github.com/pctrade/end4-pC/blob/main/LICENSE). The vendored shell keeps its [license](shell/LICENSE); third-party artwork and fonts retain their [own licenses and credits](ASSET-CREDITS.md).
