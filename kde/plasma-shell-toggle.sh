#!/usr/bin/env bash
# Enable or disable the Plasma desktop shell (panels, wallpaper, notifications).
# end4-pC draws its own bar/background, so both shells running at once means
# double panels and a notification-server conflict.
set -euo pipefail

case "${1:-}" in
    off)
        systemctl --user stop plasma-plasmashell.service
        echo "plasmashell stopped"
        ;;
    on)
        systemctl --user start plasma-plasmashell.service
        echo "plasmashell started"
        ;;
    *)
        echo "usage: $0 on|off" >&2
        exit 2
        ;;
esac
