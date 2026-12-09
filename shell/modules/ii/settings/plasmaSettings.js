.pragma library

/**
 * KDE System Settings deep links shown in the Plasma group on KWin.
 *
 * KWin owns these functions, so the dashboard links to the real KCM instead
 * of leaving the Hyprland-only controls as dead ends. IDs are the module
 * names accepted by `systemsettings <id>` (and `kcmshell6`).
 *
 * KWin has no standalone tiling KCM. The tiling areas live in the Tiling
 * Editor effect under Desktop Effects, so that card opens
 * `kcm_kwin_effects` and says where to continue. Do not replace it with a
 * generic window-behaviour link or an invented module ID.
 *
 * Idle lock and screen off/suspend are owned by KScreenLocker and PowerDevil.
 * Their cards are native, typed controls backed by `end4-plasma-settings`; the
 * System Settings deep link stays as the fallback for everything else.
 * Display configuration is read-only until a tested auto-rollback exists.
 */

function cards(tr) {
    return [
        {
            type: "plasma",
            domain: "desktops",
            key: "plasma:virtualdesktops",
            rows: 2,
            title: tr("Virtual desktops"),
            subtitle: tr("Count, grid rows and names"),
            kcm: "kcm_kwin_virtualdesktops",
            icon: "workspaces",
            kw: "virtual desktop workspace pager grid kwin plasma"
        },
        {
            type: "kde",
            key: "kde:kcm_kwin_effects:tileseditor",
            title: tr("Tiling areas"),
            subtitle: tr("Desktop Effects → Tiling Editor"),
            kcm: "kcm_kwin_effects",
            icon: "grid_view",
            kw: "tiling tile areas layout editor snap kwin plasma"
        },
        {
            type: "plasma",
            domain: "keyboard",
            key: "plasma:keyboard",
            rows: 2,
            title: tr("Keyboard"),
            subtitle: tr("Repeat delay and rate, NumLock, layout"),
            kcm: "kcm_keyboard",
            icon: "keyboard",
            kw: "keyboard layout variant repeat numlock input plasma"
        },
        {
            type: "plasma",
            domain: "pointer",
            key: "plasma:pointer",
            rows: 3,
            title: tr("Mouse & touchpad"),
            subtitle: tr("Speed, scrolling, tap and palm detection"),
            kcm: "kcm_mouse",
            icon: "mouse",
            kw: "mouse touchpad pointer speed acceleration natural scroll tap palm input plasma"
        },
        {
            type: "kde",
            key: "kde:kcm_touchpad",
            title: tr("Touchpad"),
            subtitle: tr("Tap, scroll and palm detection"),
            kcm: "kcm_touchpad",
            icon: "touchpad_mouse",
            kw: "touchpad tap scroll natural palm input plasma"
        },
        {
            type: "kde",
            key: "kde:kcm_keys",
            title: tr("Shortcuts"),
            subtitle: tr("Global shortcuts, including KWin"),
            kcm: "kcm_keys",
            icon: "keyboard_command_key",
            kw: "shortcuts hotkeys keybindings keys kwin plasma"
        }
    ];
}

function kcmIds() {
    return cards(function(s) { return s; }).map(function(card) { return card.kcm; });
}

function powerCards(tr) {
    return [
        {
            type: "plasma",
            domain: "idleLock",
            key: "plasma:idlelock",
            rows: 2,
            title: tr("Idle lock"),
            subtitle: tr("Autolock, lock on resume and timeout"),
            kcm: "kcm_screenlocker",
            icon: "lock_clock",
            kw: "idle lock screen locking timeout grace period autolock kscreenlocker plasma"
        },
        {
            type: "plasma",
            domain: "power",
            key: "plasma:power",
            rows: 2,
            title: tr("Power & suspend"),
            subtitle: tr("Profile, AC suspend action and timeout"),
            kcm: "kcm_powerdevilprofilesconfig",
            icon: "power_settings_new",
            kw: "screen off turn display suspend sleep hibernate shutdown idle power profile powerdevil plasma"
        }
    ];
}

function powerKcmIds() {
    return powerCards(function(s) { return s; }).map(function(card) { return card.kcm; });
}

function windowCards(tr) {
    return [
        {
            type: "kde",
            key: "kde:kcm_kwindecoration",
            title: tr("Window decorations"),
            subtitle: tr("Window borders, title bars and buttons"),
            kcm: "kcm_kwindecoration",
            icon: "web_asset",
            kw: "decoration titlebar border frame kwin plasma"
        },
        {
            type: "plasma",
            domain: "effects",
            key: "plasma:effects",
            rows: 2,
            title: tr("Effects & borders"),
            subtitle: tr("Blur, animation speed and border size"),
            kcm: "kcm_kwin_effects",
            icon: "auto_awesome",
            kw: "effects blur animation speed border decoration kwin plasma"
        },
        {
            type: "kde",
            key: "kde:kcm_kwinrules",
            title: tr("Window rules"),
            subtitle: tr("Size, position and behavior of individual windows"),
            kcm: "kcm_kwinrules",
            icon: "rule",
            kw: "window rules app placement size position kwin plasma"
        },
        {
            type: "plasma",
            domain: "cursor",
            key: "plasma:cursor",
            rows: 2,
            title: tr("Pointers"),
            subtitle: tr("Pointer theme and size"),
            kcm: "kcm_cursortheme",
            icon: "near_me",
            kw: "pointer cursor theme size plasma"
        },
        {
            type: "plasma",
            domain: "displays",
            key: "plasma:displays",
            rows: 2,
            title: tr("Displays"),
            subtitle: tr("Mode and scale with 15 s auto-rollback"),
            kcm: "kcm_kscreen",
            icon: "monitor",
            kw: "display monitor resolution scaling refresh rate outputs kscreen plasma"
        },
        {
            type: "plasma",
            domain: "nightLight",
            key: "plasma:nightlight",
            rows: 3,
            title: tr("Night Light"),
            subtitle: tr("Warmth schedule and colour temperature"),
            kcm: "kcm_nightlight",
            icon: "nightlight",
            kw: "night light nightlight warmth temperature blue light schedule kwin plasma"
        }
    ];
}
