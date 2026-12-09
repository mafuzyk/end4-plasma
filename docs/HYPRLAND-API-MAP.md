# Hyprland API → KWin mapping

What end4-pC uses from Hyprland, what the KDE port provides instead, and the
gaps that remain.

Status: `done` (implemented and exercised), `partial` (works with caveats),
`missing` (no equivalent yet).

## State

| Hyprland API | Where used | KWin port | Status |
| --- | --- | --- | --- |
| `Hyprland.monitorFor(screen)` | bar, overview, workspaces | `WM.monitorFor()` from `Quickshell.screens` | done |
| `Hyprland.focusedMonitor` | bar, overview, workspaces | `WM.focusedMonitor` from active output | done |
| `Hyprland.monitors` | settings, overview | `WM.monitors` (Quickshell screens + bridge outputs) | done |
| `Hyprland.workspaces` | bar, overview, corners | `WM.workspaces` (VirtualDesktopManager cross-product) | done |
| fullscreen test | bar, dock, corners | `WM.fullscreenOnMonitor(name)` → bridge `activeDesktopIndex` + window `output`; sticky windows ignore the desktop | done |
| `Hyprland.focusedWorkspace` | status | `WM.activeWorkspace` | done |
| `hyprctl clients -j` | `HyprlandData` | bridge `windows` (KWin `windowList()`) | done |
| `hyprctl monitors -j` | `HyprlandData` | bridge `outputs` + Quickshell screens | done |
| `hyprctl activeworkspace -j` | `HyprlandData` | bridge `activeDesktopIndex` | done |
| `hyprctl layers -j` | region selector | none — KWin does not expose layer surfaces to scripts | missing |
| `HyprlandWindow.toplevels` | overview | not exposed; window list is separate | partial |

## Commands

| Hyprland dispatch | KWin port | Status |
| --- | --- | --- |
| `workspace N` / `r±1` | `setCurrentDesktop(N)` / `nextDesktop` / `previousDesktop` | done |
| `hl.dsp.focus({window})` | injected KWin script sets `workspace.activeWindow` | done |
| `hl.dsp.window.close` | injected script `w.close()` | done |
| `hl.dsp.window.move({workspace})` | injected script sets `w.desktops` | done |
| `hl.dsp.window.move({x,y})` | injected script sets `w.frameGeometry` | done |
| window close | injected script `w.closeWindow()` | done |
| window minimize | injected script `w.minimized = true` | done |
| window maximize | injected script `w.setMaximize(true, true)` | done |
| window fullscreen | injected script toggles `w.fullScreen` | done |
| `hl.config(...)` | ignored (Hyprland-only tuning) | n/a |
| `hyprctl setcursor` | none (`plasma-apply-cursortheme` could be wired) | missing |
| `hyprctl output` | KScreen (`kscreen-doctor`) | missing |
| `hyprctl getoption animations` | KWin animation settings | missing |

The dispatcher lives in `shell/services/KWinBackend.qml::dispatch()` and parses
the subset of `hl.dsp.*` strings that end4-pC emits.

## Windows and focus

| Hyprland | KWin port | Status |
| --- | --- | --- |
| `HyprlandToplevel.address` | bridge window UUID; Quickshell `Toplevel` has no address, matched by title/appId | partial |
| sticky window (`onAllDesktops`) | bridge `sticky` field; fullscreen test treats it as desktop-independent | partial (no dispatch command yet) |
| `Hyprland.rawEvent` | not forwarded; `HyprlandData` is refreshed from bridge state | n/a |
| `HyprlandFocusGrab` | dismiss on application window activation + wallpaper click; Settings excluded | partial |

## System integration

| Hyprland | KWin port | Status |
| --- | --- | --- |
| Hyprland global shortcuts | KWin `registerShortcut` + D-Bus shortcut channel; `Meta` is a modifier-only tap (release, KGlobalAccel-gated) | done |
| hyprlock / `WlSessionLock` | KDE kscreenlocker (shell's lock is disabled on KWin) | done |
| hypridle | KDE Power Management (PowerDevil); idle settings linked from the Plasma group | done |
| hyprpaper / swww | end4 paints its own background; Plasma wallpaper untouched | partial |
| `exec-once` autostart | XDG autostart (end4's Hyprland autostart is skipped) | missing |
| window rules / blur / layer rules | KWin rules + Blur effect (manual) | missing by design |
| touchpad workspace swipe | KWin native gestures | n/a |

## Shell features that stay Hyprland-only

- `modules/ii/settings/pages/HyprlandConfig.qml` and the keybind editor.
- Hyprland shaders (`HyprlandAntiFlashbangShader`), glass/blur via Hyprland.
- `HyprlandData.layers` consumers (region selector overlay hints).
