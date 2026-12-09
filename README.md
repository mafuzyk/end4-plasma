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

New profiles start with **Plasma Material**: a full-width bottom panel with the launcher and tasks on the left, the tray and clock on the right, a Material clock with the date, and colors from the [Scarlet Tree artwork](ASSET-CREDITS.md). Existing profiles keep their layout and wallpaper. Pick another preset whenever you like, or choose **Plasma Material** in **My presets** to bring the default layout back without replacing your wallpaper.

<details>
<summary>Prebuilt bridge, source builds, and offline installs</summary>

Versioned releases ship a prebuilt Linux x86-64 Rust bridge. The installer checks its size and SHA-256 against the pin in the release source before it changes your installation. You don't need Cargo for this path. Already downloaded the matching binary? Add `--bridge-file PATH` to the install command.

For a source build, use `--build-from-source` with Cargo and Rust 1.87 or later. A development checkout without a release pin builds Rust when Cargo is available. To use the Python bridge instead, pass `--no-rust`; it needs `python-dbus` and `python-gobject`. See [packaging the release bridge](kde/bridge-rs/RELEASE.md).

The legacy `kde/install.sh` provides a dedicated login entry. Its changes aren't tracked by the transactional installer above.

</details>

## Updates and recovery

### How releases work

- **The shell comes from Git.** The bar, dock, settings, and other Quickshell changes land on `main`. They don't need a new tag or a compiled download.
- **GitHub Releases ship the Rust bridge.** The bridge lets the shell talk to KWin. When the Rust binary changes, we publish a new version of it in [Releases](https://github.com/mafuzyk/end4-plasma/releases). The shell's checkout tells the installer exactly which bridge release to use, so a shell-only change can keep using the same binary.

### Update from inside end4-plasma

Once you've installed end4-plasma with the standard installer, open **Settings → About → Update Dots** or click **Update Dots** on the dashboard. This is separate from **Update system**, which updates your distro packages.

![The end4-plasma dashboard showing Update Dots beside Update system](.github/assets/screenshots/update-dots-dashboard.webp)

The updater opens in Kitty. It fetches the official Git branch, stages the new checkout separately, and shows you both commit IDs before asking you to confirm. If you use the prebuilt Rust bridge, it fetches the binary from the release pinned by that checkout and checks the file size and SHA-256. It doesn't just grab the newest release, and you don't need Cargo.

Log out and back in to load the new shell. The updater refuses to overwrite local changes and leaves your system packages and display manager alone.

If you migrated from an older manual installation, the updater may stop when it finds files the transactional installer doesn't own. Don't bypass that check; check which old files it reports before proceeding.

You can also run it from an interactive terminal in the installed checkout:

```sh
python3 shell/scripts/end4-plasma-update.py
```

### Rollback and uninstall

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
