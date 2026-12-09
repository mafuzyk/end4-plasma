# end4-plasma SDDM theme

The regular installer leaves your display manager alone. The opt-in
`--sddm-login` step installs the bundled theme at
`/usr/share/sddm/themes/end4-plasma/` and selects it in
`/etc/sddm.conf.d/90-end4-plasma.conf`. It can replace Plasma Login with
SDDM, so review the plan before choosing that option.

The theme has been tested with a mock greeter. That does not verify a real
display-manager switch or login.

### Optional bundled wallpaper sync

The SDDM greeter can follow the **two images shipped in this theme**, not
arbitrary desktop wallpapers. This is off until an administrator provisions
the selector for a specific local desktop account:

```sh
sudo python3 kde/login/sddm-theme/configure-sddm-preset.py DESKTOP_USER
```

This creates only the root-owned selector directory under `/var/lib`. It
does not install SDDM, change the display manager, restart a session, or
enable a service. Use the installed bundled image as a preset's desktop
wallpaper (normally under `/usr/share/sddm/themes/end4-plasma/`). Quickshell
publishes changes from KWin. The next greeter uses the light asset only if
the selected wallpaper matches the bundled light file byte-for-byte; the
bundled dark asset is the fallback for dark, personal, imported/modified,
or unsupported images. SDDM never opens the source wallpaper or the user's
lockscreen snapshot.

The greeter only checks readability of a fixed empty marker in a directory
that desktop users cannot modify. The designated account can toggle that
file's mode, not provide image data, QML, paths, credentials, or metadata.
Remove the opt-in with the same setup script and `--disable`; ordinary
theme settings then take over again.
