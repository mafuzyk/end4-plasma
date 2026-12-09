<p align="center">
  <img src=".github/assets/banner.svg" alt="end4-plasma: the end4 desktop for KWin on Wayland" width="100%">
</p>

# end4-plasma

Run the [end4-pC](https://github.com/pctrade/end4-pC) desktop in a KDE Plasma 6 Wayland session. Quickshell draws the bar, dock, overview, and widgets. KWin still manages your windows, shortcuts, and displays.

[Desktop preview](#desktop-preview) · [Install](#installation) · [Update or roll back](#updates-and-recovery) · [Shortcuts](#shortcuts)

## Desktop preview

![end4-plasma desktop with a terminal reporting KDE Plasma and KWin (Wayland)](.github/assets/screenshots/plasma-kwin-terminal.webp)

The terminal shows KDE Plasma and KWin (Wayland) running alongside the end4 desktop. The wallpaper comes from the **Ryuko** online preset and isn't bundled with the installation.

<details>
<summary>Desktop widgets without open windows</summary>

![Plasma desktop with the end4 bar, dock, and Material widgets](.github/assets/screenshots/material-desktop.webp)

</details>

<details>
<summary>Optional SDDM theme preview</summary>

![Dark SDDM theme in the test greeter](.github/assets/screenshots/sddm-preview.webp)

Preview with a test account. The standard installer does not activate the theme.

</details>

## Installation

Use a **Plasma Wayland session on an Arch-based distro**. Start with a preflight check and a dry run; neither applies the install plan.

```sh
git clone https://github.com/mafuzyk/end4-plasma.git
cd end4-plasma
python3 kde/bin/end4-installer --preflight
python3 kde/bin/end4-installer --dry-run
```

If preflight lists missing packages, run `python3 kde/bin/end4-installer --install-packages`, review the system authentication prompt, then run preflight again. It checks for Quickshell, KWin, `qdbus6`, `kscreen-doctor`, and the other tools the shell needs.

**What will change?** The installer stops `plasma-plasmashell.service` and starts end4 in your current session. You'll see the end4 bar in place of your Plasma panels. End4 also draws the wallpaper and notifications. An XDG autostart entry starts the shell on future logins. The normal install leaves SDDM alone; uninstalling brings the stock Plasma shell back.

When the plan looks right:

```sh
python3 kde/bin/end4-installer --install
```

Prefer the graphical wizard? Run `python3 kde/bin/end4-installer` without flags. It requires PyQt6.

<details>
<summary>Prebuilt bridge, source builds, and offline installs</summary>

Versioned releases ship a prebuilt Linux x86-64 Rust bridge. The installer checks its size and SHA-256 against the pin in the release source before it changes your installation. You don't need Cargo for this path. Already downloaded the matching binary? Add `--bridge-file PATH` to the install command.

For a source build, use `--build-from-source` with Cargo and Rust 1.87 or later. A development checkout without a release pin builds Rust when Cargo is available. To use the Python bridge instead, pass `--no-rust`; it needs `python-dbus` and `python-gobject`. See [packaging the release bridge](kde/bridge-rs/RELEASE.md).

The legacy `kde/install.sh` provides a dedicated login entry. Its changes aren't tracked by the transactional installer above.

</details>

## Updates and recovery

Open **Settings → About → Update Dots**, or use the same action on the dashboard. Both open the updater in Kitty. You can also run it from an interactive terminal:

```sh
python3 shell/scripts/end4-plasma-update.py
```

The updater needs a clean checkout installed with the transactional installer. It follows `main` or `master` at [mafuzyk/end4-plasma](https://github.com/mafuzyk/end4-plasma), stages the new revision separately, and shows both commit IDs before you confirm. It stops rather than overwrite local changes. On a Rust install, a new release pin lets it update the bridge without Cargo.

Log out and back in to use the new version. Updating doesn't change system packages or switch your display manager.

To undo one transaction, keep the checkouts and use the rollback ID printed by the installer or updater:

```sh
python3 kde/bin/end4-installer --rollback ID
```

To remove the managed installation and return to stock Plasma:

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

End4 has its own settings. Its **Plasma** page uses `kde/bin/end4-plasma-settings` for input, desktops, effects, Night Light, power, and other supported KDE options. A new display mode or scale reverts after 15 seconds unless you confirm it. The wallpaper picker changes end4's background, not Plasma's.

The [custom lockscreen preview](kde/lock-theme/README.md) and [SDDM theme](kde/login/sddm-theme/README.md) are optional. The normal install enables neither. KDE still handles lockscreen authentication.

## How the port works

A [KWin script](kde/kwin/end4-pc-bridge/) reports windows, desktops, and outputs over D-Bus. A bridge passes that state to Quickshell over a local socket and forwards window actions back to KWin. A small `hyprctl` shim handles the upstream calls that remain. The [API map](docs/HYPRLAND-API-MAP.md) has the details.

Hyprland-only effects and layer rules don't carry over. Dock and overview thumbnails are snapshots rather than live video. The installer was tested in CachyOS and EndeavourOS VMs; real-hardware multi-monitor coverage is still limited. Other Arch derivatives may satisfy the install checks without having been tested.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) has the test commands. For desktop bugs, include the Plasma, KWin, Qt, and Quickshell versions and what you were doing when the bug appeared.

## Credits and license

This port builds on [pctrade's end4-pC](https://github.com/pctrade/end4-pC), a fork of [end-4's illogical-impulse](https://github.com/end-4/dots-hyprland). End4-plasma uses [GPL-3.0-only](LICENSE), matching [end4-pC's license](https://github.com/pctrade/end4-pC/blob/main/LICENSE). The vendored shell keeps its [own copy](shell/LICENSE); third-party files retain their licenses. See [asset credits](ASSET-CREDITS.md).
