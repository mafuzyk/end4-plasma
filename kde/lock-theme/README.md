# end4-plasma lockscreen preview

This is a KDE `Plasma/Shell` package. It draws the lock screen while
KScreenLocker keeps its own authentication. The regular end4-plasma
installer doesn't choose this package for your real lock screen.

The preview uses the end4 wallpaper and accent when it finds
the [local greeter snapshot](../../docs/greeter-snapshot.md). It uses a
pre-blurred image if available, otherwise the sharp image with a scrim.
Without either image it uses KDE's wallpaper. Weather and other small
widgets need fresh data. The media controls use the session's active
MPRIS player.

## Test the preview

```sh
bash kde/tests/lockscreen_greeter_virtual.sh
```

The test runs KScreenLocker in testing mode on a nested KWin compositor.
It installs the package into an isolated user directory and uses fake
widget data and media. It doesn't lock the real session or submit a
password. This validates what the theme draws, not real authentication,
suspend/resume, or fingerprint and smartcard input.
