"""Transactional installer backend for the end4-pC KDE port.

The operations performed by ``kde/install.sh`` are modelled as a deterministic
list of typed :class:`PlanStep` items that can be previewed (``dry_run``),
executed atomically, rolled back, or uninstalled.

Design constraints:

* Pure standard library. No shell strings are ever executed; external commands
  are argv-only ``subprocess`` calls and only run when the caller explicitly
  asks for them.
* Arch Linux and Arch-based derivatives. Preflight accepts ``ID=arch`` or an
  exact ``arch`` token in ``ID_LIKE`` from os-release, and only together with a
  real ``pacman`` (absolute, executable file on ``PATH``). It maps every
  missing tool to its fixed Arch package name (:data:`TOOL_PACKAGES`, Rust
  included) and :func:`install_missing_packages` installs exactly that list
  with ``pkexec pacman -S --needed`` (system polkit dialog, no partial
  upgrade, no removals) before any takeover step runs. On a derivative those
  names resolve through that distro's own pacman repositories/sync databases;
  the installer never syncs, enables repositories or removes packages. This
  is not universal distribution support: derivatives without systemd (for
  example Artix) still fail the systemd-dependent activation steps and are
  not a supported scope (see ``docs/INSTALLER-MIGRATION.md``).
* Every path comes from :class:`InstallEnv`, so tests and sandboxes can point
  the installer at a throw-away tree and never touch the real ``$HOME``.
* Plain JSON manifests are untrusted input: the manifest path is always derived
  from a validated ``backup_id``, undo commands are regenerated in code from
  typed step records, manifests and backup files are opened ``O_NOFOLLOW`` and
  every path component is confined to the managed roots before it is touched.
* One exclusive ``flock`` serialises :func:`execute_plan`,
  :func:`rollback_backup` and :func:`uninstall` across processes.
* Nothing is mutated while planning. All mutations happen through
  :func:`execute_plan`, which first records a backup manifest and then applies
  each step with a temp file plus ``os.replace`` (or an atomic symlink swap).
* Any failure mid-plan reverts every executed step in reverse order from that
  manifest and reports the failed step plus the rollback result.
"""

from __future__ import annotations

import fcntl
import hashlib
import http.client
import importlib.util
import json
import os
import platform
import re
import shutil
import stat
import subprocess
import tempfile
import threading
import time
import uuid
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field, replace

__all__ = [
    "InstallEnv",
    "PlanStep",
    "ToolCheck",
    "PreflightResult",
    "ProgressUpdate",
    "ExecutionResult",
    "RollbackResult",
    "InstallerError",
    "StepFailed",
    "ExecutionError",
    "TOOL_PACKAGES",
    "DisplayManagerInfo",
    "display_manager_info",
    "sddm_theme_exists",
    "SDDM_THEME_ID",
    "SDDM_THEME_SOURCE_REL",
    "SDDM_DROPIN_NAME",
    "PackageInstallResult",
    "PackageInstallCancelled",
    "PackageInstallFailed",
    "build_package_install_argv",
    "install_missing_packages",
    "preflight",
    "build_plan",
    "plan_uninstall",
    "execute_plan",
    "rollback_backup",
    "uninstall",
    "list_backups",
    "load_manifest",
]

REQUIRED_TOOLS = ("qs", "kwin_wayland", "python3", "qdbus6", "kscreen-doctor", "jq")
OPTIONAL_TOOLS = ("cargo", "cliphist", "wl-copy", "PyQt6", "cava", "matugen")
# Fixed tool -> Arch package-name map (core/extra names, verified against
# ``pacman -Qo`` on a stock Arch guest). Preflight derives the missing-package
# list from this map alone; no caller can add packages to it. On an
# Arch-based derivative the same names are resolved by that distro's pacman
# repositories, which may differ in availability/version from Arch's.
TOOL_PACKAGES = {
    "qs": "quickshell",
    "kwin_wayland": "kwin",
    "python3": "python",
    "qdbus6": "qt6-tools",
    "kscreen-doctor": "libkscreen",
    "jq": "jq",
    "cargo": "rust",
    "cliphist": "cliphist",
    "wl-copy": "wl-clipboard",
    "PyQt6": "python-pyqt6",
    "cava": "cava",
    "matugen": "matugen",
    # Opt-in display-manager swap only; not part of the base tool set, so
    # preflight never maps it into ``missing_packages``. It is installed only
    # when the user explicitly asks to replace Plasma Login Manager.
    "sddm": "sddm",
}
_PACKAGE_NAME_RE = re.compile(r"^[a-z0-9][a-z0-9@._+-]*$")
BIN_SCRIPTS = (
    "hyprctl",
    "end4-color-pick",
    "end4-plasma-settings",
    "end4-window-capture",
    "end4-screenshot-capture",
    "end4-screenshot-action",
)
KWIN_SCRIPT_NAME = "end4-pc-bridge"
BRIDGE_UNIT = "end4-kwin-bridge.service"
CLIPBOARD_UNIT = "end4-clipboard-watch.service"
# systemd escapes the dash in "end4-pC" as the literal sequence \x2d, so the
# drop-in directory name has to carry those four characters verbatim.
AUTOSTART_DROPIN_DIR = "app-end4\\x2dpC@autostart.service.d"
PLASMASHELL_DROPIN_DIR = "plasma-plasmashell.service.d"
KWIN_PLUGIN_KEY = "end4-pc-bridgeEnabled"
PLASMASHELL_UNIT = "plasma-plasmashell.service"
QUICKSHELL_CONFIG = "end4-pC"
BACKUP_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]*$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")

# Typed undo specifications: the manifest stores the *kind* and *subject* of a
# reversible external action; the argv itself is regenerated in code below when
# a rollback/uninstall actually runs. Raw ``undo_argv`` from JSON is never used.
UNDO_NONE = "none"
UNDO_SYSTEMD_UNIT = "systemd_unit"
UNDO_KWIN_PLUGIN = "kwin_plugin"
UNDO_PLASMA_STOP = "plasma_stop"
UNDO_PLASMA_START = "plasma_start"
UNDO_SHELL_START = "shell_start"
UNDO_SHELL_STOP = "shell_stop"
UNDO_END4_SESSION_SET = "end4_session_set"
UNDO_DISPLAY_MANAGER_UNIT = "display_manager_unit"
ALLOWED_UNITS = frozenset({BRIDGE_UNIT, CLIPBOARD_UNIT})
ALLOWED_PLUGIN_KEYS = frozenset({KWIN_PLUGIN_KEY})

# Opt-in SDDM login swap (``--sddm-login``). The theme is bundled in this
# checkout under ``SDDM_THEME_SOURCE_REL``; the files may land after the
# installer step, so the swap fails closed while they are missing. The
# installed theme id and the drop-in name are fixed: the drop-in is the only
# configuration this installer owns, and SDDM reads ``*.conf`` drop-ins in
# lexical order, so ``90-`` wins over distro/vendor defaults without ever
# touching ``/etc/sddm.conf`` or unrelated keys in other drop-ins.
SDDM_THEME_ID = "end4-plasma"
SDDM_THEME_SOURCE_REL = "kde/login/sddm-theme/end4-plasma"
SDDM_DROPIN_NAME = "90-end4-plasma.conf"
SDDM_UNIT = "sddm.service"
PLASMALOGIN_UNIT = "plasmalogin.service"
ALLOWED_SYSTEM_UNITS = frozenset({SDDM_UNIT, PLASMALOGIN_UNIT})

_MANAGED_ROOTS = (
    "config_home",
    "data_home",
    "state_home",
    "bin_dir",
    # System roots for the opt-in SDDM swap. On a real host these are the
    # fixed /usr and /etc locations; InstallEnv lets sandboxes/tests point
    # them at a throw-away tree so confinement checks stay identical.
    "sddm_themes_dir",
    "sddm_conf_dir",
)

_KWIN_SCRIPT_UNIT = """[Unit]
Description=end4-pC KWin bridge for Quickshell
PartOf=graphical-session.target

[Service]
Type=simple
ExecStart=%h/.local/bin/end4-kwin-bridge daemon
Restart=on-failure
RestartSec=2

[Install]
WantedBy=graphical-session.target
"""

_CLIPBOARD_UNIT = """[Unit]
Description=end4-pC clipboard history watcher (cliphist)
PartOf=graphical-session.target
After=graphical-session.target

[Service]
Type=simple
ExecStart=/usr/bin/wl-paste --watch /usr/bin/cliphist store
Restart=always
RestartSec=2

[Install]
WantedBy=graphical-session.target
"""


class InstallerError(RuntimeError):
    """Raised when the installer refuses an unsafe or invalid operation."""


class StepFailed(InstallerError):
    """Raised when a single plan step fails to apply."""


class PackageInstallCancelled(InstallerError):
    """The system authentication dialog was cancelled or denied.

    Raised before any installer state is touched: cancelling the polkit
    dialog aborts package provisioning and the end4 takeover never starts.
    """


class PackageInstallFailed(InstallerError):
    """``pkexec pacman`` exited non-zero for a reason other than cancellation."""


# ---------------------------------------------------------------------------
# Environment
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class InstallEnv:
    """All filesystem roots and the tool search path the installer may use."""

    root: str
    home: str
    config_home: str
    data_home: str
    state_home: str
    bin_dir: str
    path: str = field(default_factory=lambda: os.environ.get("PATH", os.defpath))
    # Session context for external commands. Empty values mean "no graphical
    # session": commands then run without a display/bus instead of silently
    # inheriting the caller's live session (important for sandboxes/tests).
    cache_home: str = ""
    runtime_dir: str = ""
    wayland_display: str = ""
    session_bus: str = ""
    # Distribution gate: ID=arch, or an exact ``arch`` token in ID_LIKE, in
    # this file counts as Arch-family (a real pacman is also required by
    # ``preflight``). ``END4_INSTALLER_OS_RELEASE`` overrides it (tests).
    os_release_path: str = "/etc/os-release"
    # Opt-in SDDM swap targets. Real defaults are the fixed system paths;
    # ``END4_INSTALLER_SDDM_THEMES_DIR`` / ``END4_INSTALLER_SDDM_CONF_DIR`` /
    # ``END4_INSTALLER_DISPLAY_MANAGER_LINK`` / ``END4_INSTALLER_SDDM_THEME_SOURCE``
    # let sandboxes and tests redirect every one of them into a throw-away
    # tree, so tests never write the host /etc or /usr.
    sddm_themes_dir: str = "/usr/share/sddm/themes"
    sddm_conf_dir: str = "/etc/sddm.conf.d"
    display_manager_link: str = "/etc/systemd/system/display-manager.service"
    sddm_theme_source: str = ""

    @classmethod
    def from_environment(cls, root: str | None = None) -> "InstallEnv":
        home = os.environ.get("HOME") or os.path.expanduser("~")
        if root is None:
            root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        return cls(
            root=os.path.abspath(root),
            home=os.path.abspath(home),
            config_home=os.path.abspath(os.environ.get("XDG_CONFIG_HOME", os.path.join(home, ".config"))),
            data_home=os.path.abspath(os.environ.get("XDG_DATA_HOME", os.path.join(home, ".local", "share"))),
            state_home=os.path.abspath(os.environ.get("XDG_STATE_HOME", os.path.join(home, ".local", "state"))),
            bin_dir=os.path.abspath(os.path.join(home, ".local", "bin")),
            path=os.environ.get("PATH", os.defpath),
            cache_home=os.path.abspath(os.environ.get("XDG_CACHE_HOME", os.path.join(home, ".cache"))),
            runtime_dir=os.environ.get("XDG_RUNTIME_DIR", ""),
            wayland_display=os.environ.get("WAYLAND_DISPLAY", ""),
            session_bus=os.environ.get("DBUS_SESSION_BUS_ADDRESS", ""),
            os_release_path=os.environ.get("END4_INSTALLER_OS_RELEASE", "/etc/os-release"),
            sddm_themes_dir=os.environ.get("END4_INSTALLER_SDDM_THEMES_DIR", "/usr/share/sddm/themes"),
            sddm_conf_dir=os.environ.get("END4_INSTALLER_SDDM_CONF_DIR", "/etc/sddm.conf.d"),
            display_manager_link=os.environ.get(
                "END4_INSTALLER_DISPLAY_MANAGER_LINK",
                "/etc/systemd/system/display-manager.service",
            ),
            sddm_theme_source=os.environ.get("END4_INSTALLER_SDDM_THEME_SOURCE", ""),
        )

    # Convenience accessors used by several helpers.
    @property
    def shell_dir(self) -> str:
        return os.path.join(self.root, "shell")

    @property
    def installer_state(self) -> str:
        return os.path.join(self.state_home, "end4-installer")

    @property
    def backup_root(self) -> str:
        return os.path.join(self.installer_state, "backups")

    @property
    def lock_path(self) -> str:
        return os.path.join(self.installer_state, "installer.lock")

    @property
    def kwin_script_source(self) -> str:
        return os.path.join(self.root, "kde", "kwin", KWIN_SCRIPT_NAME)

    @property
    def sddm_theme_source_path(self) -> str:
        """Bundled end4-plasma SDDM theme in this checkout (or the override)."""

        if self.sddm_theme_source:
            return os.path.abspath(self.sddm_theme_source)
        return os.path.join(self.root, *SDDM_THEME_SOURCE_REL.split("/"))

    def which(self, name: str) -> str:
        return shutil.which(name, path=self.path) or ""


# ---------------------------------------------------------------------------
# Plan model
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class ReleaseBridge:
    """Version and digest pinned by the release checkout, not by the server."""

    tag: str
    sha256: str
    size: int

    @property
    def url(self) -> str:
        return f"https://github.com/mafuzyk/end4-plasma/releases/download/{self.tag}/end4-kwin-bridge-linux-x86_64"


def release_bridge(env: InstallEnv) -> ReleaseBridge | None:
    path = os.path.join(env.root, "kde", "bridge-rs", "release-binary.json")
    try:
        with open(path, "rb") as handle:
            raw = handle.read(4097)
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise InstallerError(f"cannot read bridge release manifest: {exc}") from exc
    try:
        data = json.loads(raw)
        if (len(raw) > 4096 or not isinstance(data, dict) or set(data) != {"tag", "sha256", "size"}
                or not isinstance(data["tag"], str)
                or not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9]+(?:[.-][A-Za-z0-9]+)*)?", data["tag"])
                or not isinstance(data["sha256"], str)
                or not re.fullmatch(r"[0-9a-f]{64}", data["sha256"])
                or type(data["size"]) is not int or not 20 <= data["size"] <= 16 * 1024 * 1024):
            raise ValueError("invalid version, SHA-256, or size")
    except (ValueError, UnicodeError) as exc:
        raise InstallerError(f"invalid bridge release manifest: {exc}") from exc
    return ReleaseBridge(**data)


def _allowed_bridge_url(url: str) -> bool:
    try:
        parsed = urllib.parse.urlsplit(url)
        return (parsed.scheme == "https"
                and parsed.hostname in {"github.com", "release-assets.githubusercontent.com",
                                        "objects.githubusercontent.com"}
                and parsed.port in (None, 443)
                and parsed.username is None and parsed.password is None)
    except ValueError:
        return False


class _BridgeRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not _allowed_bridge_url(newurl):
            raise urllib.error.URLError("bridge download redirected outside the allowed GitHub HTTPS hosts")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _open_release_asset(url: str):
    if not _allowed_bridge_url(url):
        raise urllib.error.URLError("invalid bridge release URL")
    return urllib.request.build_opener(_BridgeRedirect()).open(url, timeout=20)


def _bridge_bytes(asset: ReleaseBridge, local_file: str = "") -> bytes:
    try:
        if local_file:
            flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
            with os.fdopen(os.open(local_file, flags), "rb") as handle:
                if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                    raise OSError("local bridge asset is not a regular file")
                data = handle.read(asset.size + 1)
        else:
            with _open_release_asset(asset.url) as handle:
                data = handle.read(asset.size + 1)
    except (OSError, urllib.error.URLError, http.client.HTTPException) as exc:
        detail = "read local" if local_file else "download"
        raise InstallerError(f"failed to {detail} release bridge {asset.tag}; no bridge was replaced ({type(exc).__name__})") from exc
    if len(data) != asset.size:
        raise InstallerError("release bridge size does not match the pin")
    if hashlib.sha256(data).hexdigest() != asset.sha256:
        raise InstallerError("release bridge SHA-256 does not match the pin")
    if data[:6] != b"\x7fELF\x02\x01" or data[18:20] != b"\x3e\x00":
        raise InstallerError("release bridge is not a little-endian x86-64 ELF")
    return data


@dataclass(frozen=True)
class PlanStep:
    """One typed, self-describing installation action."""

    step_id: str
    kind: str  # mkdir | write_file | copy_file | symlink | remove | restore | rmdir | run
    description: str
    target: str = ""
    source: str = ""
    content: bytes = b""
    mode: int = 0o644
    argv: tuple[str, ...] = ()
    environ: tuple[tuple[str, str], ...] = ()
    # Typed, code-generated undo descriptor (never a raw argv from JSON).
    undo_kind: str = UNDO_NONE
    undo_subject: str = ""
    tool: str = ""
    force: bool = False
    optional: bool = False
    fallback_source: str = ""
    release_bridge: ReleaseBridge | None = None
    # Safety data for removal/restore steps derived from a manifest.
    expected_sha256: str = ""
    expected_link: str = ""
    original_mode: int = 0o644
    original_symlink: str = ""

    def to_dict(self) -> dict:
        data = {
            "step_id": self.step_id,
            "kind": self.kind,
            "description": self.description,
            "target": self.target,
            "source": self.source,
            "mode": oct(self.mode),
        }
        if self.argv:
            data["argv"] = list(self.argv)
        if self.release_bridge:
            data["release_tag"] = self.release_bridge.tag
            data["release_sha256"] = self.release_bridge.sha256
            data["release_url"] = self.release_bridge.url
        if self.tool:
            data["tool"] = self.tool
        if self.optional:
            data["optional"] = True
        return data


def _step_factory():
    counter = {"n": 0}

    def make(kind: str, description: str, **kwargs) -> PlanStep:
        counter["n"] += 1
        numeric = f"{counter['n']:02d}"
        return PlanStep(step_id=f"{numeric}-{kind}", kind=kind, description=description, **kwargs)

    return make


# ---------------------------------------------------------------------------
# Path confinement
# ---------------------------------------------------------------------------


def _managed_root_for(env: InstallEnv, path: str) -> tuple[str, str] | None:
    """Return ``(root_name, root_path)`` for the deepest managed root containing ``path``."""

    absolute = os.path.abspath(path)
    best: tuple[str, str] | None = None
    for name in _MANAGED_ROOTS:
        root = os.path.abspath(getattr(env, name))
        if absolute == root or absolute.startswith(root + os.sep):
            if best is None or len(root) > len(best[1]):
                best = (name, root)
    return best


def _verify_confined(env: InstallEnv, path: str, *, include_final: bool = False) -> None:
    """Reject a path outside the managed roots or reached through an escaping symlink.

    Every component strictly below the containing root is checked. When
    ``include_final`` is true the final component is checked too (used for
    directories, where following a symlink would let later writes escape).
    """

    if not path:
        return
    absolute = os.path.abspath(path)
    located = _managed_root_for(env, absolute)
    if located is None:
        raise InstallerError(f"refusing to touch a path outside the managed roots: {path}")
    _name, root = located
    real_root = os.path.realpath(root)
    relative = os.path.relpath(absolute, root)
    if relative == ".":
        return
    parts = relative.split(os.sep)
    if any(part in {"", ".", ".."} for part in parts):
        raise InstallerError(f"refusing to touch a path with a suspicious component: {path}")
    checked = parts if include_final else parts[:-1]
    current = root
    for part in checked:
        current = os.path.join(current, part)
        if os.path.islink(current):
            target = os.path.realpath(current)
            if not (target == real_root or target.startswith(real_root + os.sep)):
                raise InstallerError(
                    f"refusing to follow symlink {current} -> {target} outside {root}"
                )


def _verify_planned_dirs(env: InstallEnv, directories: list[str]) -> None:
    for directory in directories:
        # Ancestors above a managed root (e.g. ``~/.local`` for ``~/.local/bin``)
        # are created as-is; only components *under* a root are symlink-checked.
        if _managed_root_for(env, directory) is None:
            continue
        _verify_confined(env, directory, include_final=True)


# ---------------------------------------------------------------------------
# Interprocess lock
# ---------------------------------------------------------------------------

_LOCK_GUARD = threading.Lock()
_LOCK_STATE: dict[str, list] = {}  # path -> [fd, depth]


class _InstallLock:
    """Exclusive, reentrant-within-process ``flock`` on the installer state."""

    def __init__(self, env: InstallEnv):
        self.env = env
        self.path = env.lock_path
        self._entered = False

    def __enter__(self) -> "_InstallLock":
        _ensure_state_dirs(self.env)
        _verify_confined(self.env, self.path)
        with _LOCK_GUARD:
            held = _LOCK_STATE.get(self.path)
            if held is not None:
                held[1] += 1
                self._entered = True
                return self
        fd = os.open(self.path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
        except BaseException:
            os.close(fd)
            raise
        with _LOCK_GUARD:
            _LOCK_STATE[self.path] = [fd, 1]
        self._entered = True
        return self

    def __exit__(self, *_exc) -> bool:
        if not self._entered:
            return False
        with _LOCK_GUARD:
            held = _LOCK_STATE.get(self.path)
            if held is None:
                return False
            held[1] -= 1
            if held[1] > 0:
                return False
            fd = held[0]
            del _LOCK_STATE[self.path]
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)
        return False


# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class ToolCheck:
    name: str
    required: bool
    found: bool
    path: str = ""

    def to_dict(self) -> dict:
        return {"name": self.name, "required": self.required, "found": self.found, "path": self.path}


@dataclass(frozen=True)
class PreflightResult:
    tools: tuple[ToolCheck, ...]
    installed: bool
    config_link: str
    artifacts: tuple[str, ...]
    latest_backup: str
    issues: tuple[str, ...]
    # ``arch`` is kept as the historical JSON/GUI field name; it now means
    # "supported Arch family": ID=arch or arch in ID_LIKE, plus a real pacman.
    arch: bool = False
    missing_packages: tuple[str, ...] = ()
    distro_id: str = ""
    id_like: tuple[str, ...] = ()
    pacman: str = ""
    # Display-manager report for the opt-in SDDM swap. ``display_manager``
    # is one of plasmalogin|sddm|other|none|unknown; the swap fields never
    # block the ordinary install (``ok`` above ignores them).
    display_manager: str = ""
    display_manager_unit: str = ""
    sddm_swap_possible: bool = False
    sddm_found: bool = False
    sddm_theme_exists: bool = False
    sddm_theme_source: str = ""

    @property
    def ok(self) -> bool:
        # Supported Arch family only: an unsupported host blocks
        # install/repair even when every tool happens to be present.
        # Uninstall stays available.
        return self.arch and not self.missing_required

    @property
    def missing_required(self) -> tuple[str, ...]:
        return tuple(t.name for t in self.tools if t.required and not t.found)

    @property
    def missing_optional(self) -> tuple[str, ...]:
        return tuple(t.name for t in self.tools if not t.required and not t.found)

    def to_dict(self) -> dict:
        return {
            "ok": self.ok,
            "installed": self.installed,
            "config_link": self.config_link,
            "artifacts": list(self.artifacts),
            "latest_backup": self.latest_backup,
            "missing_required": list(self.missing_required),
            "missing_optional": list(self.missing_optional),
            "arch": self.arch,
            "distro_id": self.distro_id,
            "id_like": list(self.id_like),
            "pacman": self.pacman,
            "display_manager": self.display_manager,
            "display_manager_unit": self.display_manager_unit,
            "sddm_swap_possible": self.sddm_swap_possible,
            "sddm_found": self.sddm_found,
            "sddm_theme_exists": self.sddm_theme_exists,
            "sddm_theme_source": self.sddm_theme_source,
            "missing_packages": list(self.missing_packages),
            "tools": [t.to_dict() for t in self.tools],
            "issues": list(self.issues),
        }


def _tool_check(env: InstallEnv, name: str, required: bool) -> ToolCheck:
    if name == "PyQt6":
        found = importlib.util.find_spec("PyQt6") is not None
        return ToolCheck(name=name, required=required, found=found, path="python:PyQt6")
    path = env.which(name)
    return ToolCheck(name=name, required=required, found=bool(path), path=path)


def _os_release_fields(env: InstallEnv) -> dict[str, str]:
    """Return the ``ID``/``ID_LIKE`` values from os-release (``{}`` if unreadable).

    ``/etc/os-release`` is normally a symlink to ``/usr/lib/os-release``
    (stock Arch and the Arch VM both use ``/etc/os-release ->
    ../usr/lib/os-release``); only that canonical target is followed,
    everything else stays unread (``""`` fields) rather than following an
    arbitrary symlink. Derivatives also ship a regular ``/etc/os-release``
    file (verified on this CachyOS host: regular file with ``ID=cachyos``
    and ``ID_LIKE=arch``, while ``/usr/lib/os-release`` still says
    ``ID=arch``), so a regular file is read directly with ``O_NOFOLLOW``.
    Values may be quoted (``ID_LIKE="arch"``); quotes are stripped and the
    first occurrence of each key wins, matching the previous ``ID`` reader.
    """

    path = env.os_release_path
    if os.path.islink(path):
        target = os.path.realpath(path)
        if target != "/usr/lib/os-release":
            return {}
        path = target
    fields: dict[str, str] = {}
    for line in _read_regular_text(path).splitlines():
        for key in ("ID", "ID_LIKE"):
            prefix = key + "="
            if line.startswith(prefix) and key not in fields:
                fields[key] = line[len(prefix):].strip().strip('"').strip("'")
    return fields


def _os_release_id(env: InstallEnv) -> str:
    """Return the ``ID=`` value from os-release (``""`` when unreadable)."""

    return _os_release_fields(env).get("ID", "")


def _os_release_id_like(env: InstallEnv) -> tuple[str, ...]:
    """Return the whitespace-separated ``ID_LIKE=`` tokens (``()`` if absent)."""

    return tuple(_os_release_fields(env).get("ID_LIKE", "").split())


def _real_pacman(env: InstallEnv) -> str:
    """Return the absolute executable ``pacman`` path, or ``""``.

    ``ID_LIKE=arch`` alone is not enough: provisioning must invoke a real
    pacman binary, never a bare name or a non-executable file on ``PATH``.
    """

    path = env.which("pacman")
    if path and os.path.isabs(path) and os.path.isfile(path) and os.access(path, os.X_OK):
        return path
    return ""


def _arch_family(distro_id: str, id_like: tuple[str, ...]) -> bool:
    """True for ``ID=arch`` or an exact ``arch`` token in ``ID_LIKE``.

    Token (not substring) matching: ``ID_LIKE=archlinux`` or
    ``ID_LIKE="my arch-based"`` must not pass.
    """

    if distro_id.strip().lower() == "arch":
        return True
    return any(token.strip().lower() == "arch" for token in id_like)


def _sddm_theme_files(env: InstallEnv) -> list[str]:
    """Relative files of the bundled theme; fail closed while it is absent.

    The theme payload lands separately from this installer step, so a checkout
    without ``metadata.desktop`` + ``main.qml`` at
    :data:`SDDM_THEME_SOURCE_REL` must refuse the swap instead of installing
    an empty or half theme over the working login.
    """

    source = env.sddm_theme_source_path
    files = _walk_script_files(source) if os.path.isdir(source) else []
    missing = [
        name
        for name in ("metadata.desktop", "main.qml")
        if not os.path.isfile(os.path.join(source, name))
    ]
    if missing or not files:
        raise InstallerError(
            f"bundled SDDM theme {SDDM_THEME_ID!r} is missing at {source} "
            f"(expected metadata.desktop and main.qml"
            + (f"; missing: {', '.join(missing)}" if missing else "")
            + "); refusing to swap the display manager (fail closed)"
        )
    return files


def sddm_theme_exists(env: InstallEnv) -> bool:
    """True when the bundled end4-plasma theme is complete enough to install."""

    try:
        _sddm_theme_files(env)
    except InstallerError:
        return False
    return True


def _systemctl_unit_state(env: InstallEnv, unit: str) -> tuple[bool | None, bool | None]:
    """(enabled, active) for a *system* unit; ``None`` when undecidable."""

    systemctl = env.which("systemctl") or "systemctl"
    enabled: bool | None = None
    active: bool | None = None
    try:
        completed = subprocess.run(
            (systemctl, "is-enabled", unit),
            capture_output=True, text=True, check=False, timeout=30,
            env=_command_environ(env),
        )
        state = (completed.stdout or "").strip()
        if completed.returncode == 0 and state.startswith("enabled"):
            enabled = True
        elif completed.returncode != 0:
            enabled = False
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        completed = subprocess.run(
            (systemctl, "is-active", unit),
            capture_output=True, text=True, check=False, timeout=30,
            env=_command_environ(env),
        )
        if completed.returncode == 0 and (completed.stdout or "").strip() == "active":
            active = True
        elif completed.returncode == 3:
            active = False
    except (OSError, subprocess.SubprocessError):
        pass
    return enabled, active


def _nearest_existing_dir(path: str) -> str:
    current = os.path.abspath(path)
    while current and not os.path.isdir(current):
        parent = os.path.dirname(current)
        if parent == current:
            break
        current = parent
    return current


def _system_paths_writable(env: InstallEnv) -> bool:
    """True when the SDDM system directories can be written by this process.

    Root always can. Anyone else can only when the nearest existing ancestor
    of both target roots is writable (a sandbox tree); on a real host an
    unprivileged wizard therefore refuses the swap at plan time instead of
    failing halfway through ``/usr`` writes.
    """

    if hasattr(os, "geteuid") and os.geteuid() == 0:
        return True
    return all(
        os.access(_nearest_existing_dir(path), os.W_OK)
        for path in (env.sddm_themes_dir, env.sddm_conf_dir)
    )


@dataclass(frozen=True)
class DisplayManagerInfo:
    """Classified seat owner plus whether the opt-in SDDM swap may run."""

    current: str  # plasmalogin | sddm | other | none | unknown
    unit: str = ""
    sddm_found: bool = False
    sddm_installable: bool = False
    swap_possible: bool = False
    reasons: tuple[str, ...] = ()

    def to_dict(self) -> dict:
        return {
            "display_manager": self.current,
            "display_manager_unit": self.unit,
            "sddm_found": self.sddm_found,
            "sddm_installable": self.sddm_installable,
            "sddm_swap_possible": self.swap_possible,
            "sddm_reasons": list(self.reasons),
        }


def _classify_display_manager(env: InstallEnv) -> tuple[str, str]:
    """(current, unit) from the display-manager link, systemctl as fallback.

    The link is authoritative: ``systemctl enable <dm>`` maintains it, and
    reading it needs no privilege and no subprocess. Only when it is absent
    do we fall back to ``is-enabled`` on the two known units; both enabled
    (or a non-symlink/non-unit link target) is ``unknown`` on purpose.
    """

    link = env.display_manager_link
    if os.path.islink(link):
        unit = os.path.basename(os.readlink(link))
        if unit == PLASMALOGIN_UNIT:
            return "plasmalogin", unit
        if unit == SDDM_UNIT:
            return "sddm", unit
        if unit.endswith(".service"):
            return "other", unit
        return "unknown", unit
    if os.path.lexists(link):
        return "unknown", ""
    if not env.which("systemctl"):
        return "unknown", ""
    plasma_enabled, _ = _systemctl_unit_state(env, PLASMALOGIN_UNIT)
    sddm_enabled, _ = _systemctl_unit_state(env, SDDM_UNIT)
    if plasma_enabled and sddm_enabled:
        return "unknown", ""
    if plasma_enabled:
        return "plasmalogin", PLASMALOGIN_UNIT
    if sddm_enabled:
        return "sddm", SDDM_UNIT
    return "none", ""


def display_manager_info(env: InstallEnv) -> DisplayManagerInfo:
    """Report the current display manager and whether an SDDM swap is possible."""

    fields = _os_release_fields(env)
    arch = _arch_family(fields.get("ID", ""), tuple(fields.get("ID_LIKE", "").split())) and bool(
        _real_pacman(env)
    )
    current, unit = _classify_display_manager(env)
    sddm_found = bool(env.which("sddm"))
    sddm_installable = bool(_real_pacman(env) and env.which("pkexec"))
    reasons: list[str] = []
    if not arch:
        reasons.append(
            "unsupported distribution (requires Arch Linux or an Arch-based "
            "derivative with a real pacman on PATH)"
        )
    if current == "other":
        reasons.append(f"another display manager owns the seat ({unit}); refusing to guess")
    elif current == "unknown":
        reasons.append("current display manager cannot be classified; refusing to swap")
    if not env.which("systemctl"):
        reasons.append("systemctl not found; cannot swap the display manager")
    if not sddm_found and not sddm_installable:
        reasons.append("sddm is unavailable (no sddm binary and no pacman/pkexec to install it)")
    if not _system_paths_writable(env):
        reasons.append(
            "SDDM system directories are not writable by this process "
            f"({env.sddm_themes_dir}, {env.sddm_conf_dir}); run the installer as root for this step"
        )
    return DisplayManagerInfo(
        current=current,
        unit=unit,
        sddm_found=sddm_found,
        sddm_installable=sddm_installable,
        swap_possible=not reasons,
        reasons=tuple(reasons),
    )


def _missing_packages(tools: list[ToolCheck]) -> tuple[str, ...]:
    """Fixed Arch package names providing the missing tools, in tool order."""

    packages: list[str] = []
    for check in tools:
        if check.found:
            continue
        package = TOOL_PACKAGES.get(check.name, "")
        if package and package not in packages:
            packages.append(package)
    return tuple(packages)


@dataclass(frozen=True)
class PackageInstallResult:
    packages: tuple[str, ...]
    returncode: int
    output: str = ""

    @property
    def ok(self) -> bool:
        return self.returncode == 0


def build_package_install_argv(
    env: InstallEnv, packages: tuple[str, ...] | None = None
) -> tuple[str, ...]:
    """Build the fixed ``pkexec pacman -S --needed`` argv for ``packages``.

    The list is validated against :data:`TOOL_PACKAGES` and the package-name
    pattern; callers cannot inject flags or arbitrary packages. ``-S`` without
    ``-y``/``-u`` installs only the listed packages from the existing sync
    databases (no partial system upgrade) and nothing is ever removed.
    Authentication is delegated to the system polkit dialog via ``pkexec``;
    the installer itself never collects a password.
    """

    if packages is None:
        packages = preflight(env).missing_packages
    validated: list[str] = []
    allowed = set(TOOL_PACKAGES.values())
    for package in packages:
        if not _PACKAGE_NAME_RE.fullmatch(package) or package not in allowed:
            raise InstallerError(f"refusing package outside the fixed Arch map or malformed name: {package!r}")
        if package not in validated:
            validated.append(package)
    if not validated:
        raise InstallerError("no missing Arch packages to install")
    pacman = env.which("pacman")
    pkexec = env.which("pkexec")
    for label, path in (("pacman", pacman), ("pkexec", pkexec)):
        if not path or not os.path.isabs(path) or not os.path.isfile(path):
            raise InstallerError(f"{label} not found as an absolute path on PATH; refusing to install packages")
    return (pkexec, pacman, "-S", "--needed", "--noconfirm", *validated)


def install_missing_packages(env: InstallEnv, progress_cb=None, *, build_from_source: bool = False) -> PackageInstallResult:
    """Install every missing Arch package through the polkit dialog.

    Runs before the transactional takeover and touches no installer state, so
    a cancelled authentication (pkexec exit 126/127) raises
    :class:`PackageInstallCancelled` with the host exactly as it was.
    """

    report = preflight(env, build_from_source=build_from_source)
    if not report.arch:
        raise InstallerError(
            "unsupported distribution: package provisioning requires Arch Linux or an "
            "Arch-based derivative (ID=arch or arch in ID_LIKE) with a real pacman on PATH"
        )
    packages = report.missing_packages
    if not packages:
        return PackageInstallResult(packages=(), returncode=0, output="nothing to install")
    argv = build_package_install_argv(env, packages)
    if progress_cb is not None:
        progress_cb(
            "Installing Arch packages via the system authentication dialog: "
            + " ".join(packages)
        )
    completed = subprocess.run(
        argv, env=_command_environ(env), capture_output=True, text=True, check=False
    )
    output = f"{completed.stdout or ''}{completed.stderr or ''}".strip()
    if completed.returncode == 0:
        return PackageInstallResult(packages=packages, returncode=0, output=output[-4000:])
    if completed.returncode in (126, 127):
        raise PackageInstallCancelled(
            "system authentication was cancelled or denied; no packages were installed "
            "and the end4-pC takeover has not started"
        )
    raise PackageInstallFailed(
        f"pacman exited {completed.returncode} while installing: {output[-1000:] or '(no output)'}"
    )


def _read_regular_text(path: str, limit: int = 65536) -> str:
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        return ""
    try:
        with os.fdopen(fd, "rb") as handle:
            return handle.read(limit).decode("utf-8", "replace")
    except OSError:
        return ""


def _managed_targets(env: InstallEnv) -> set[str]:
    """Targets a completed install transaction actually created or replaced.

    Only manifest provenance counts: paths that merely matched a planned file
    (``unchanged``) may be legacy host artifacts and are deliberately excluded.
    """

    targets: set[str] = set()
    for backup_id in list_backups(env):
        manifest = load_manifest(env, backup_id)
        if not manifest or not manifest.get("completed") or manifest.get("rolled_back"):
            continue
        if manifest.get("mode") != "install":
            continue
        for entry in _manifest_entries(manifest):
            target = entry.get("target")
            if not isinstance(target, str) or not target:
                continue
            if entry.get("kind") not in {"write_file", "copy_file", "symlink"}:
                continue
            if entry.get("action") in {"created", "replaced"}:
                targets.add(target)
    return targets


def preflight(env: InstallEnv, *, build_from_source: bool = False) -> PreflightResult:
    """Inspect the host for required/optional tools and installation state."""

    tools = [_tool_check(env, name, True) for name in REQUIRED_TOOLS]
    tools += [_tool_check(env, name, False) for name in OPTIONAL_TOOLS]

    config_link = os.path.join(env.config_home, "quickshell", "end4-pC")
    link_target = os.readlink(config_link) if os.path.islink(config_link) else ""
    installed = bool(link_target) and os.path.realpath(config_link) == os.path.realpath(env.shell_dir)

    systemd_user = os.path.join(env.config_home, "systemd", "user")
    killmode = os.path.join(systemd_user, AUTOSTART_DROPIN_DIR, "killmode.conf")
    legacy_session = os.path.join(env.data_home, "wayland-sessions", "end4-pC.desktop")
    legacy_plasmashell = os.path.join(systemd_user, PLASMASHELL_DROPIN_DIR, "end4-session.conf")

    artifacts: list[str] = []
    for name in BIN_SCRIPTS + ("end4-kwin-bridge", "end4-session"):
        path = os.path.join(env.bin_dir, name)
        if os.path.exists(path) or os.path.islink(path):
            artifacts.append(path)
    for path in (
        os.path.join(systemd_user, BRIDGE_UNIT),
        os.path.join(env.config_home, "autostart", "end4-pC.desktop"),
        legacy_session,
        os.path.join(env.data_home, "kwin", "scripts", KWIN_SCRIPT_NAME),
        killmode,
        legacy_plasmashell,
    ):
        if os.path.exists(path):
            artifacts.append(path)

    backups = list_backups(env)
    issues: list[str] = []
    fields = _os_release_fields(env)
    distro_id = fields.get("ID", "")
    id_like = tuple(fields.get("ID_LIKE", "").split())
    pacman = _real_pacman(env)
    arch_family = _arch_family(distro_id, id_like)
    arch = arch_family and bool(pacman)
    missing_packages = _missing_packages(tools) if arch else ()
    if not build_from_source and release_bridge(env) is not None:
        missing_packages = tuple(p for p in missing_packages if p != "rust")
    if not arch_family:
        issues.append(
            f"unsupported distribution (ID={distro_id or 'unknown'}"
            + (f", ID_LIKE={' '.join(id_like)}" if id_like else "")
            + "): requires Arch Linux or an Arch-based derivative "
            "(ID=arch or an exact arch token in ID_LIKE) with pacman"
        )
    elif not pacman:
        issues.append(
            f"unsupported distribution (ID={distro_id or 'unknown'}, "
            f"ID_LIKE={' '.join(id_like) or '-'}): Arch-based but no real pacman "
            "(absolute executable file) found on PATH; package provisioning unavailable"
        )
    elif missing_packages:
        issues.append("missing Arch packages: " + ", ".join(missing_packages))
        if not env.which("pacman") or not env.which("pkexec"):
            issues.append("pacman/pkexec not found; install the missing packages manually")
    missing = [t.name for t in tools if t.required and not t.found]
    if missing:
        issues.append("missing required tools: " + ", ".join(missing))
    if os.path.islink(config_link) and not installed:
        issues.append(f"config symlink points elsewhere: {link_target}")
    if os.path.exists(config_link) and not os.path.islink(config_link):
        issues.append("config path exists and is not a symlink")

    # Required plan artifacts must exist in this checkout before a plan can be
    # applied: the KWin script and the KillMode=process drop-in.
    required_sources = (
        env.kwin_script_source,
        os.path.join(env.root, "kde", "systemd", "user", AUTOSTART_DROPIN_DIR, "killmode.conf"),
    )
    missing_sources = [path for path in required_sources if not os.path.exists(path)]
    if missing_sources:
        issues.append("checkout is missing required installer artifacts: " + ", ".join(missing_sources))

    # Required plan artifacts: the session is only complete with the
    # KillMode=process drop-in.
    if installed:
        killmode_text = _read_regular_text(killmode)
        if not killmode_text:
            issues.append(f"installed session is missing {killmode}")
        elif "KillMode=process" not in killmode_text:
            issues.append(f"{killmode} does not set KillMode=process")

    # Paths created by older installers (or install.sh) that this installer
    # does not manage. They are reported, never deleted: without manifest
    # provenance the installer refuses to guess whether they belong to the user.
    managed = _managed_targets(env)
    legacy_paths = (
        (
            os.path.join(env.config_home, "autostart", "end4-pC.desktop"),
            "autostart entry",
            "it still starts end4-pC after uninstall; remove it manually if unwanted",
        ),
        (
            legacy_session,
            "dedicated login session entry",
            "it points at the end4-session binary that uninstall removes; remove it if the login screen should not offer a broken session",
        ),
        (
            legacy_plasmashell,
            "plasmashell suppression drop-in",
            "it only affects sessions that export END4_SESSION=1",
        ),
    )
    for path, label, detail in legacy_paths:
        if os.path.exists(path) and path not in managed:
            issues.append(f"legacy {label} left untouched: {path} ({detail})")

    dm_info = display_manager_info(env)

    return PreflightResult(
        tools=tuple(tools),
        installed=installed,
        config_link=link_target,
        artifacts=tuple(artifacts),
        latest_backup=backups[0] if backups else "",
        issues=tuple(issues),
        arch=arch,
        missing_packages=missing_packages,
        distro_id=distro_id,
        id_like=id_like,
        pacman=pacman,
        display_manager=dm_info.current,
        display_manager_unit=dm_info.unit,
        sddm_swap_possible=dm_info.swap_possible,
        sddm_found=dm_info.sddm_found,
        sddm_theme_exists=sddm_theme_exists(env),
        sddm_theme_source=env.sddm_theme_source_path,
    )


# ---------------------------------------------------------------------------
# Planning
# ---------------------------------------------------------------------------


def _desktop_autostart(env: InstallEnv) -> str:
    return (
        "[Desktop Entry]\n"
        "Type=Application\n"
        "Name=end4-pC shell\n"
        "Comment=Replace plasmashell with the end4-pC Quickshell\n"
        f"Exec={env.bin_dir}/end4-session --shell-only\n"
        "OnlyShowIn=KDE;\n"
        "X-GNOME-Autostart-enabled=true\n"
    )


def _walk_script_files(source: str) -> list[str]:
    """Relative paths of every regular file in the KWin script package."""

    found: list[str] = []
    for dirpath, dirnames, filenames in os.walk(source):
        dirnames.sort()
        for name in sorted(filenames):
            absolute = os.path.join(dirpath, name)
            if os.path.isfile(absolute):
                found.append(os.path.relpath(absolute, source))
    return found


def _validate_sources(env: InstallEnv) -> None:
    """Fail loudly if this checkout is missing a file the plan would install."""

    required = [
        env.kwin_script_source,
        os.path.join(env.root, "kde", "bin", "end4-kwin-bridge"),
        os.path.join(env.root, "kde", "bin", "end4-session"),
        os.path.join(env.root, "kde", "systemd", "user", AUTOSTART_DROPIN_DIR, "killmode.conf"),
        env.shell_dir,
    ]
    required += [os.path.join(env.root, "kde", "bin", name) for name in BIN_SCRIPTS]
    missing = [path for path in required if not os.path.exists(path)]
    if missing:
        raise InstallerError("checkout is missing installer sources: " + ", ".join(missing))


def _activation_steps(env: InstallEnv, make) -> list[PlanStep]:
    """Give the current Plasma session to end4-pC without a re-login.

    This is the runtime half of the install transaction. It is only planned
    when the caller has a Wayland display and a systemd user manager: a
    headless ``--install`` touches files only. Each step records the previous
    runtime state so a failed transaction puts the desktop back exactly as it
    was (and skips the undo when the shell was already active).
    """

    systemctl = env.which("systemctl")
    if not env.wayland_display or not systemctl or not env.which("qs"):
        return []
    session = os.path.join(env.bin_dir, "end4-session")
    return [
        make(
            "run",
            "stop the Plasma desktop shell so end4-pC can take over",
            argv=(systemctl, "--user", "stop", PLASMASHELL_UNIT),
            undo_kind=UNDO_PLASMA_STOP,
            undo_subject=PLASMASHELL_UNIT,
        ),
        make(
            "run",
            "mark the session so a legacy plasmashell drop-in stays dormant",
            argv=(systemctl, "--user", "set-environment", "END4_SESSION=1"),
            undo_kind=UNDO_END4_SESSION_SET,
            undo_subject="END4_SESSION",
        ),
        make(
            "run",
            "start the end4-pC shell in the current Plasma session",
            argv=(session, "--shell-only"),
            environ=(("END4_INSTALLER_ACTIVATION", "1"),),
            undo_kind=UNDO_SHELL_START,
            undo_subject=QUICKSHELL_CONFIG,
        ),
    ]


def _safe_config_value(value) -> bool:
    """True when a recorded KConfig value is safe to pass back as one argv item."""
    return (
        isinstance(value, str)
        and value == value.strip()
        and not value.startswith("-")
        and not any(char.isspace() for char in value)
    )


def _deactivation_steps(env: InstallEnv, make, kwin_prior=None) -> list[PlanStep]:
    """Stop the managed end4 runtime before its files are removed.

    Mirrors :func:`_activation_steps`: services first, then the shell, so the
    Plasma desktop can be started again once the file steps have run. The undo
    actions of these steps are the activation counterparts; rolling back an
    uninstall therefore restores the end4 session.

    ``kwin_prior`` is ``(present, value)``: the KWin plugin key state recorded
    before the first completed install enabled it. Uninstall restores that
    presence/value instead of inventing a ``false`` line; ``None`` (no recorded
    prior) keeps the historical disable-to-``false`` behaviour.
    """

    systemd_user = os.path.join(env.config_home, "systemd", "user")
    systemctl = env.which("systemctl")
    steps: list[PlanStep] = []
    if systemctl:
        for unit, description in (
            (BRIDGE_UNIT, "stop and disable the end4-kwin-bridge service"),
            (CLIPBOARD_UNIT, "stop and disable the clipboard watcher service"),
        ):
            if not os.path.exists(os.path.join(systemd_user, unit)):
                continue
            steps.append(
                make(
                    "run",
                    description,
                    argv=(systemctl, "--user", "disable", "--now", unit),
                    undo_kind=UNDO_SYSTEMD_UNIT,
                    undo_subject=unit,
                )
            )

    writer = env.which("kwriteconfig6")
    if writer:
        if kwin_prior is None:
            kwin_argv_tail = ("false",)
            kwin_description = "disable the end4-pc-bridge KWin script"
        else:
            present, prior_value = kwin_prior
            kwin_argv_tail = (prior_value,) if present and _safe_config_value(prior_value) else ("--delete",)
            kwin_description = "restore the end4-pc-bridge KWin plugin key to its pre-install state"
        steps.append(
            make(
                "run",
                kwin_description,
                argv=(writer, "--file", "kwinrc", "--group", "Plugins", "--key", KWIN_PLUGIN_KEY, *kwin_argv_tail),
                tool="kwriteconfig6",
                undo_kind=UNDO_KWIN_PLUGIN,
                undo_subject=KWIN_PLUGIN_KEY,
            )
        )
        qdbus = env.which("qdbus6")
        if qdbus:
            steps.append(
                make(
                    "run",
                    "ask the running KWin instance to unload its scripts",
                    argv=(qdbus, "org.kde.KWin", "/KWin", "reconfigure"),
                    tool="qdbus6",
                    optional=True,
                )
            )

    qs = env.which("qs")
    if qs:
        steps.append(
            make(
                "run",
                "stop the end4-pC shell",
                argv=(qs, "kill", "--any-display", "-c", QUICKSHELL_CONFIG),
                tool="qs",
                undo_kind=UNDO_SHELL_STOP,
                undo_subject=QUICKSHELL_CONFIG,
                optional=True,
            )
        )
    if systemctl:
        steps.append(
            make(
                "run",
                "drop the END4_SESSION marker set by the legacy dedicated session",
                argv=(systemctl, "--user", "unset-environment", "END4_SESSION"),
                optional=True,
            )
        )
    return steps


def _plasma_restore_step(env: InstallEnv, make) -> PlanStep | None:
    """Restart plasmashell after the uninstall file steps; undo stops it again."""

    systemctl = env.which("systemctl")
    if not systemctl:
        return None
    return make(
        "run",
        "restart the Plasma desktop shell",
        argv=(systemctl, "--user", "start", PLASMASHELL_UNIT),
        undo_kind=UNDO_PLASMA_START,
        undo_subject=PLASMASHELL_UNIT,
    )


def _validate_sddm_swap(env: InstallEnv) -> DisplayManagerInfo:
    """Refuse the SDDM swap unless every precondition is classifiable.

    Raises :class:`InstallerError` (failing closed, before any step exists)
    for a missing theme, a non-Arch host, an unclassifiable/other display
    manager, an unavailable ``sddm``, a missing ``systemctl`` or unwritable
    system directories.
    """

    _sddm_theme_files(env)  # specific fail-closed message for the theme
    info = display_manager_info(env)
    if not info.swap_possible:
        raise InstallerError(
            "refusing to replace Plasma Login Manager with SDDM: " + "; ".join(info.reasons)
        )
    return info


def _sddm_dropin_content(env: InstallEnv) -> bytes:
    """Drop-in content setting only ``Theme/Current``, preserving other keys.

    An existing ``90-end4-plasma.conf`` (ours from an earlier run, or a
    hand-edited one) keeps every section, key and comment verbatim; only the
    first ``Current=`` under ``[Theme]`` is replaced. No other SDDM
    configuration file is ever read or written by this step.
    """

    target = os.path.join(env.sddm_conf_dir, SDDM_DROPIN_NAME)
    if os.path.islink(target):
        raise InstallerError(f"refusing to follow symlinked SDDM drop-in: {target}")
    if os.path.isdir(target):
        raise InstallerError(f"refusing to replace directory with SDDM drop-in: {target}")
    existing = _read_regular_text(target) if os.path.isfile(target) else ""
    out: list[str] = []
    section = ""
    inserted = False
    for line in existing.splitlines():
        stripped = line.strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            section = stripped[1:-1].strip().lower()
            out.append(line)
            if section == "theme" and not inserted:
                out.append(f"Current={SDDM_THEME_ID}")
                inserted = True
            continue
        if section == "theme" and "=" in stripped and stripped.split("=", 1)[0].strip().lower() == "current":
            continue  # replaced by the single Current= inserted above
        out.append(line)
    if not inserted:
        if out and out[-1].strip():
            out.append("")
        out.append("[Theme]")
        out.append(f"Current={SDDM_THEME_ID}")
    return ("\n".join(out) + "\n").encode()


def _sddm_steps(env: InstallEnv, make, info: DisplayManagerInfo, force: bool) -> list[PlanStep]:
    """Theme + drop-in file steps, then the display-manager swap steps last.

    The ``systemctl`` steps are planned after every file step in the whole
    plan, so a file failure aborts (and rolls back) before the seat owner is
    touched. ``disable`` (no ``--now``) only drops the plasmalogin symlink;
    a running greeter is not stopped out from under a user at the login
    screen. ``enable --now sddm`` then activates SDDM.
    """

    systemctl = env.which("systemctl") or "systemctl"
    source = env.sddm_theme_source_path
    theme_root = os.path.join(env.sddm_themes_dir, SDDM_THEME_ID)
    steps: list[PlanStep] = [
        make("mkdir", f"create SDDM theme directory {theme_root}", target=theme_root, mode=0o755),
        make("mkdir", f"create SDDM config drop-in directory {env.sddm_conf_dir}", target=env.sddm_conf_dir, mode=0o755),
    ]
    for rel in _sddm_theme_files(env):
        src = os.path.join(source, rel)
        mode = 0o755 if os.stat(src).st_mode & 0o111 else 0o644
        steps.append(
            make(
                "copy_file",
                f"install SDDM theme file {rel}",
                source=src,
                target=os.path.join(theme_root, rel),
                mode=mode,
                force=force,
            )
        )
    steps.append(
        make(
            "write_file",
            f"select the {SDDM_THEME_ID} SDDM theme via {SDDM_DROPIN_NAME}",
            target=os.path.join(env.sddm_conf_dir, SDDM_DROPIN_NAME),
            content=_sddm_dropin_content(env),
            mode=0o644,
            force=force,
        )
    )
    if info.current == "plasmalogin":
        steps.append(
            make(
                "run",
                "disable Plasma Login Manager as the display manager",
                argv=(systemctl, "disable", PLASMALOGIN_UNIT),
                undo_kind=UNDO_DISPLAY_MANAGER_UNIT,
                undo_subject=PLASMALOGIN_UNIT,
            )
        )
    steps.append(
        make(
            "run",
            "enable and start SDDM as the display manager",
            argv=(systemctl, "enable", "--now", SDDM_UNIT),
            undo_kind=UNDO_DISPLAY_MANAGER_UNIT,
            undo_subject=SDDM_UNIT,
        )
    )
    return steps


def _sddm_package_step(env: InstallEnv, make) -> PlanStep | None:
    """``pkexec pacman`` step for SDDM, only when the binary is absent.

    Planned first, before any file step: cancelling the polkit dialog (or a
    pacman failure) aborts the transaction with the host untouched, and the
    package is ``--needed`` so a re-run after a later failure is a no-op.
    Packages are never removed on rollback, matching the base installer.
    """

    if env.which("sddm"):
        return None
    return make(
        "run",
        "install the sddm package (system authentication dialog)",
        argv=build_package_install_argv(env, ("sddm",)),
    )


def build_plan(
    env: InstallEnv,
    mode: str = "install",
    build_rust: bool = True,
    sddm_login: bool = False,
    build_from_source: bool = False,
    bridge_file: str = "",
) -> list[PlanStep]:
    """Return a deterministic plan; never touches the filesystem's content."""

    if mode not in {"install", "repair", "uninstall"}:
        raise InstallerError(f"unknown plan mode: {mode!r}")
    if mode == "uninstall":
        return plan_uninstall(env)

    # Fail closed before any step is planned: a refused swap touches nothing,
    # not even the ordinary end4-pC files.
    sddm_info = _validate_sddm_swap(env) if sddm_login else None
    _validate_sources(env)
    force = mode == "repair"
    make = _step_factory()
    plan: list[PlanStep] = []
    if sddm_info is not None:
        package_step = _sddm_package_step(env, make)
        if package_step is not None:
            plan.append(package_step)

    kwin_target = os.path.join(env.data_home, "kwin", "scripts", KWIN_SCRIPT_NAME)
    plan.append(
        make(
            "mkdir",
            f"create KWin script package directory {kwin_target}",
            target=kwin_target,
            mode=0o755,
        )
    )
    for rel in _walk_script_files(env.kwin_script_source):
        source = os.path.join(env.kwin_script_source, rel)
        plan.append(
            make(
                "copy_file",
                f"install KWin script {rel}",
                source=source,
                target=os.path.join(kwin_target, rel),
                mode=0o644,
                force=force,
            )
        )

    bridge_rs = os.path.join(env.root, "kde", "bridge-rs")
    rust_binary = os.path.join(bridge_rs, "target", "release", "end4-kwin-bridge")
    python_bridge = os.path.join(env.root, "kde", "bin", "end4-kwin-bridge")
    cargo = env.which("cargo")
    asset = release_bridge(env) if build_rust and not build_from_source else None
    if bridge_file and asset is None:
        raise InstallerError("--bridge-file requires a pinned release manifest and the Rust bridge")
    if build_from_source and (not build_rust or not cargo):
        raise InstallerError("Cargo is required when --build-from-source is selected")
    if asset is not None:
        if platform.system() != "Linux" or platform.machine() != "x86_64":
            raise InstallerError("the release bridge is Linux x86-64 only; use --build-from-source or --no-rust")
        plan.append(make(
            "copy_file", f"install verified release bridge {asset.tag}",
            source=os.path.abspath(bridge_file) if bridge_file else "",
            release_bridge=asset, target=os.path.join(env.bin_dir, "end4-kwin-bridge"),
            mode=0o755, force=force,
        ))
    elif build_rust and cargo:
        plan.append(
            make(
                "run",
                "build the Rust bridge daemon (release)",
                argv=(cargo, "build", "--release", "--locked", "--manifest-path", os.path.join(bridge_rs, "Cargo.toml")),
                environ=(("CARGO_TARGET_DIR", os.path.join(bridge_rs, "target")),),
                tool="cargo",
            )
        )
        plan.append(
            make(
                "copy_file",
                "install the Rust bridge daemon into the user bin directory",
                source=rust_binary,
                fallback_source="" if build_from_source else python_bridge,
                target=os.path.join(env.bin_dir, "end4-kwin-bridge"),
                mode=0o755,
                force=force,
            )
        )
    elif build_rust:
        plan.append(
            make(
                "copy_file",
                "install the Python bridge daemon (cargo not available)",
                source=python_bridge,
                target=os.path.join(env.bin_dir, "end4-kwin-bridge"),
                mode=0o755,
                force=force,
            )
        )
    else:
        plan.append(
            make(
                "copy_file",
                "install the Python bridge daemon (Rust build disabled)",
                source=python_bridge,
                target=os.path.join(env.bin_dir, "end4-kwin-bridge"),
                mode=0o755,
                force=force,
            )
        )

    plan.append(make("mkdir", f"create user bin directory {env.bin_dir}", target=env.bin_dir, mode=0o755))
    for name in BIN_SCRIPTS:
        plan.append(
            make(
                "copy_file",
                f"install {name} helper",
                source=os.path.join(env.root, "kde", "bin", name),
                target=os.path.join(env.bin_dir, name),
                mode=0o755,
                force=force,
            )
        )

    kwriteconfig = env.which("kwriteconfig6")
    if kwriteconfig:
        plan.append(
            make(
                "run",
                "enable the end4-pc-bridge KWin script",
                argv=(kwriteconfig, "--file", "kwinrc", "--group", "Plugins", "--key", KWIN_PLUGIN_KEY, "true"),
                tool="kwriteconfig6",
                undo_kind=UNDO_KWIN_PLUGIN,
                undo_subject=KWIN_PLUGIN_KEY,
            )
        )
    qdbus = env.which("qdbus6")
    if qdbus:
        plan.append(
            make(
                "run",
                "ask the running KWin instance to reload its scripts",
                argv=(qdbus, "org.kde.KWin", "/KWin", "reconfigure"),
                tool="qdbus6",
                # kde/install.sh:50 ignores a failed reconfigure; match that.
                optional=True,
            )
        )

    systemd_user = os.path.join(env.config_home, "systemd", "user")
    plan.append(make("mkdir", f"create systemd user unit directory {systemd_user}", target=systemd_user, mode=0o755))
    plan.append(
        make(
            "write_file",
            "install the end4-kwin-bridge user service",
            target=os.path.join(systemd_user, BRIDGE_UNIT),
            content=_KWIN_SCRIPT_UNIT.encode(),
            mode=0o644,
            force=force,
        )
    )
    if shutil.which("systemctl", path=env.path):
        plan.append(make("run", "reload the systemd user manager", argv=("systemctl", "--user", "daemon-reload")))
        plan.append(
            make(
                "run",
                "enable and start the end4-kwin-bridge service",
                argv=("systemctl", "--user", "enable", "--now", BRIDGE_UNIT),
                undo_kind=UNDO_SYSTEMD_UNIT,
                undo_subject=BRIDGE_UNIT,
            )
        )

    if shutil.which("cliphist", path=env.path) and shutil.which("wl-paste", path=env.path):
        plan.append(
            make(
                "write_file",
                "install the cliphist clipboard watcher service",
                target=os.path.join(systemd_user, CLIPBOARD_UNIT),
                content=_CLIPBOARD_UNIT.encode(),
                mode=0o644,
                force=force,
            )
        )
        if shutil.which("systemctl", path=env.path):
            plan.append(
                make(
                    "run",
                    "enable and start the clipboard watcher service",
                    argv=("systemctl", "--user", "enable", "--now", CLIPBOARD_UNIT),
                    undo_kind=UNDO_SYSTEMD_UNIT,
                    undo_subject=CLIPBOARD_UNIT,
                )
            )

    autostart_dropin = os.path.join(systemd_user, AUTOSTART_DROPIN_DIR)
    plan.append(
        make(
            "mkdir",
            "create the autostart unit drop-in directory",
            target=autostart_dropin,
            mode=0o755,
        )
    )
    plan.append(
        make(
            "copy_file",
            "keep launched apps alive across shell restarts",
            source=os.path.join(env.root, "kde", "systemd", "user", AUTOSTART_DROPIN_DIR, "killmode.conf"),
            target=os.path.join(autostart_dropin, "killmode.conf"),
            mode=0o644,
            force=force,
        )
    )
    if shutil.which("systemctl", path=env.path):
        plan.append(make("run", "reload the systemd user manager", argv=("systemctl", "--user", "daemon-reload")))

    plan.append(
        make(
            "copy_file",
            "install the end4 session entrypoint",
            source=os.path.join(env.root, "kde", "bin", "end4-session"),
            target=os.path.join(env.bin_dir, "end4-session"),
            mode=0o755,
            force=force,
        )
    )

    autostart = os.path.join(env.config_home, "autostart")
    plan.append(make("mkdir", "create the autostart directory", target=autostart, mode=0o755))
    plan.append(
        make(
            "write_file",
            "install the login autostart entry",
            target=os.path.join(autostart, "end4-pC.desktop"),
            content=_desktop_autostart(env).encode(),
            mode=0o644,
            force=force,
        )
    )

    quickshell = os.path.join(env.config_home, "quickshell")
    plan.append(make("mkdir", "create the Quickshell config directory", target=quickshell, mode=0o755))
    plan.append(
        make(
            "symlink",
            "link the Quickshell config to this checkout",
            source=env.shell_dir,
            target=os.path.join(quickshell, "end4-pC"),
            force=force,
        )
    )
    plan.extend(_activation_steps(env, make))
    if sddm_info is not None:
        plan.extend(_sddm_steps(env, make, sddm_info, force))
    return plan


def _manifest_entries(manifest: dict) -> list[dict]:
    entries = manifest.get("entries", [])
    return [e for e in entries if isinstance(e, dict)]


def plan_uninstall(env: InstallEnv) -> list[PlanStep]:
    """Removal plan derived strictly from completed install manifests.

    There is deliberately no fallback that guesses artifact targets: without a
    valid manifest the installer manages nothing and refuses to delete files.
    For each target the newest record supplies the checksum/link that proves the
    path still holds the installed artifact, while the newest record that
    actually created or replaced it supplies the pre-install provenance. Without
    that second lookup a repeat install records the target as merely
    ``unchanged`` and uninstall would delete the user's original file instead of
    restoring it.
    """

    make = _step_factory()
    records: dict[str, dict] = {}
    provenance: dict[str, dict] = {}
    managed: set[str] = set()
    created_dirs: set[str] = set()

    # KWin plugin provenance: the prior recorded before the first install of
    # the current segment. Repeat installs capture the "true" an earlier
    # install wrote, so within a segment the oldest prior wins; a completed
    # uninstall ends the segment (anything before it was already restored,
    # and a value the user set afterwards is the prior that counts).
    kwin_prior = None  # (present, value); overwritten newest->oldest, so oldest in segment wins
    # Display-manager provenance, same segment rule: the oldest recorded
    # prior_dm in the segment is the seat owner uninstall must restore.
    # A re-run captures the sddm it installed, so newest-wins would wrongly
    # "restore" sddm over the user's plasmalogin.
    dm_seen = False
    dm_acted_sddm = False
    dm_prior_unit = ""
    for backup_id in list_backups(env):
        manifest = load_manifest(env, backup_id)
        if not manifest or not manifest.get("completed") or manifest.get("rolled_back"):
            continue
        if manifest.get("mode") == "uninstall":
            break
        if manifest.get("mode") != "install":
            continue
        for command in manifest.get("commands") or []:
            if not isinstance(command, dict) or command.get("skipped"):
                continue
            if command.get("kind") == UNDO_DISPLAY_MANAGER_UNIT:
                dm_seen = True
                if command.get("subject") == SDDM_UNIT:
                    dm_acted_sddm = True
                prior_dm = command.get("prior_dm")
                if prior_dm == "plasmalogin":
                    dm_prior_unit = PLASMALOGIN_UNIT
                elif prior_dm == "sddm":
                    dm_prior_unit = SDDM_UNIT
                elif prior_dm == "none":
                    dm_prior_unit = ""
                continue
            if command.get("kind") != UNDO_KWIN_PLUGIN or command.get("subject") != KWIN_PLUGIN_KEY:
                continue
            value = command.get("prior_value")
            if not isinstance(value, str):
                continue
            # Manifests recorded before presence was tracked infer it from the
            # value: kreadconfig6 prints nothing for an absent key.
            present = bool(command["prior_present"]) if "prior_present" in command else value != ""
            kwin_prior = (present, value)

    for backup_id in list_backups(env):
        manifest = load_manifest(env, backup_id)
        if not manifest or not manifest.get("completed") or manifest.get("rolled_back"):
            continue
        if manifest.get("mode") != "install":
            continue
        for entry in _manifest_entries(manifest):
            for directory in entry.get("created_dirs") or []:
                if isinstance(directory, str) and directory:
                    created_dirs.add(directory)
        for entry in reversed(_manifest_entries(manifest)):
            target = entry.get("target")
            if not isinstance(target, str) or not target:
                continue
            if entry.get("kind") not in {"write_file", "copy_file", "symlink"}:
                continue
            action = entry.get("action")
            if action not in {"created", "replaced", "unchanged"}:
                continue
            if target not in records:
                record = dict(entry)
                record["_backup_id"] = backup_id
                records[target] = record
            if action in {"created", "replaced"}:
                managed.add(target)
                if target not in provenance:
                    origin = dict(entry)
                    origin["_backup_id"] = backup_id
                    provenance[target] = origin

    files: list[PlanStep] = []
    for target, entry in records.items():
        if target not in managed:
            continue  # pre-existed byte-for-byte; never created by the installer
        installed_sha = _coerce_sha(entry.get("installed_sha256"))
        installed_link = _coerce_link(entry.get("installed_link"))
        origin_entry = provenance.get(target, entry)
        origin = origin_entry.get("origin")
        original_symlink = _coerce_link(origin_entry.get("original_symlink"))
        if origin == "absent":
            if not os.path.lexists(target):
                continue
            files.append(
                make(
                    "remove",
                    f"remove {target}",
                    target=target,
                    expected_sha256=installed_sha,
                    expected_link=installed_link,
                )
            )
            continue
        if original_symlink:
            files.append(
                make(
                    "restore",
                    f"restore the previous {os.path.basename(target)}",
                    target=target,
                    original_symlink=original_symlink,
                    expected_sha256=installed_sha,
                    expected_link=installed_link,
                )
            )
            continue
        backup_path = _validated_backup_file(env, origin_entry.get("backup_path"))
        if not backup_path:
            raise InstallerError(
                f"manifest {origin_entry.get('_backup_id')} references an invalid backup for {target}"
            )
        files.append(
            make(
                "restore",
                f"restore the previous {os.path.basename(target)}",
                target=target,
                source=backup_path,
                original_mode=_coerce_mode(origin_entry.get("original_mode")),
                expected_sha256=installed_sha,
                expected_link=installed_link,
            )
        )

    if not records and not dm_seen:
        return []
    # Directories the installer itself created (recorded as created_dirs in
    # completed install manifests) are removed only when empty, deepest
    # first, after the files inside them have been restored/removed. The
    # managed roots themselves are never candidates, and a directory the
    # user has since populated is kept by the empty-only check at apply time.
    managed_roots = {
        os.path.abspath(env.config_home),
        os.path.abspath(env.data_home),
        os.path.abspath(env.state_home),
        os.path.abspath(env.bin_dir),
    }
    rmdir_candidates = [
        directory
        for directory in sorted(created_dirs, key=lambda p: (-p.count(os.sep), p))
        if os.path.abspath(directory) not in managed_roots
    ]
    dir_steps: list[PlanStep] = []
    for directory in rmdir_candidates:
        try:
            _verify_confined(env, directory, include_final=True)
        except InstallerError:
            continue  # a tampered/escaping recorded path is never touched
        dir_steps.append(
            make(
                "rmdir",
                f"remove installer-created directory {directory} if empty",
                target=directory,
            )
        )
    # A second uninstall after a clean one has no file work and no runtime
    # markers left; return the old no-op instead of writing an empty
    # deactivation transaction.
    runtime_markers = (
        os.path.join(env.config_home, "autostart", "end4-pC.desktop"),
        os.path.join(env.config_home, "systemd", "user", BRIDGE_UNIT),
        os.path.join(env.config_home, "systemd", "user", CLIPBOARD_UNIT),
        os.path.join(env.config_home, "quickshell", QUICKSHELL_CONFIG),
        os.path.join(env.bin_dir, "end4-session"),
    )
    def _dir_has_no_files(directory: str) -> bool:
        for dirpath, dirnames, filenames in os.walk(directory):
            if filenames or any(os.path.islink(os.path.join(dirpath, n)) for n in dirnames):
                return False
        return True

    dirs_left = any(
        os.path.isdir(d) and not os.path.islink(d) and _dir_has_no_files(d) for d in rmdir_candidates
    )
    # Restore the pre-install display manager first: a completed SDDM swap
    # must never be left pointing at theme files this same transaction is
    # about to remove. When the prior owner was already sddm the installer
    # never displaced it, so only its theme/config files are restored below.
    dm_steps: list[PlanStep] = []
    systemctl_dm = env.which("systemctl")
    if dm_seen and systemctl_dm:
        if dm_acted_sddm and dm_prior_unit != SDDM_UNIT:
            dm_steps.append(
                make(
                    "run",
                    "stop and disable SDDM, installed by the login swap",
                    argv=(systemctl_dm, "disable", "--now", SDDM_UNIT),
                    undo_kind=UNDO_DISPLAY_MANAGER_UNIT,
                    undo_subject=SDDM_UNIT,
                )
            )
        if dm_prior_unit == PLASMALOGIN_UNIT:
            dm_steps.append(
                make(
                    "run",
                    "restore Plasma Login Manager as the display manager",
                    argv=(systemctl_dm, "enable", PLASMALOGIN_UNIT),
                    undo_kind=UNDO_DISPLAY_MANAGER_UNIT,
                    undo_subject=PLASMALOGIN_UNIT,
                )
            )
    if not files and not dirs_left and not dm_steps and not any(os.path.lexists(path) for path in runtime_markers):
        return []
    # Deactivate the runtime first, restore files, then give the desktop back
    # to plasmashell. Rolling this transaction back runs the activation side.
    plan = dm_steps + _deactivation_steps(env, make, kwin_prior=kwin_prior)
    plan.extend(files)
    plan.extend(dir_steps)
    plasma = _plasma_restore_step(env, make)
    if plasma is not None:
        plan.append(plasma)
    return plan


# ---------------------------------------------------------------------------
# Progress and results
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class ProgressUpdate:
    index: int
    total: int
    step: PlanStep | None
    message: str

    @property
    def percent(self) -> int:
        if self.total <= 0:
            return 100
        return min(100, int(round(self.index * 100 / self.total)))


@dataclass(frozen=True)
class ExecutionResult:
    backup_id: str
    manifest_path: str
    executed: int
    skipped: int
    unchanged: int
    log: tuple[str, ...]
    ok: bool = True

    def to_dict(self) -> dict:
        return {
            "ok": self.ok,
            "backup_id": self.backup_id,
            "manifest": self.manifest_path,
            "executed": self.executed,
            "skipped": self.skipped,
            "unchanged": self.unchanged,
            "log": list(self.log),
        }


@dataclass(frozen=True)
class RollbackResult:
    backup_id: str
    restored: int
    removed: int
    kept: int
    errors: tuple[str, ...]
    details: tuple[str, ...]

    @property
    def ok(self) -> bool:
        return not self.errors

    def to_dict(self) -> dict:
        return {
            "ok": self.ok,
            "backup_id": self.backup_id,
            "restored": self.restored,
            "removed": self.removed,
            "kept": self.kept,
            "errors": list(self.errors),
            "details": list(self.details),
        }


class ExecutionError(InstallerError):
    """A plan step failed; every earlier step was rolled back."""

    def __init__(self, step: PlanStep, cause: BaseException, rollback: RollbackResult, backup_id: str):
        self.step = step
        self.cause = cause
        self.rollback = rollback
        self.backup_id = backup_id
        super().__init__(
            f"step {step.step_id} ({step.description}) failed: {cause}; "
            f"rollback {'succeeded' if rollback.ok else 'FAILED'} "
            f"({rollback.restored} restored, {rollback.removed} removed, {rollback.kept} kept)"
        )

    def to_dict(self) -> dict:
        return {
            "ok": False,
            "failed_step": self.step.step_id,
            "failed_description": self.step.description,
            "failed_target": self.step.target,
            "error": f"{type(self.cause).__name__}: {self.cause}",
            "backup_id": self.backup_id,
            "rollback": self.rollback.to_dict(),
        }


# ---------------------------------------------------------------------------
# Filesystem primitives
# ---------------------------------------------------------------------------


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _sha256_file(path: str) -> str:
    digest = hashlib.sha256()
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _read_bytes_nofollow(path: str) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as handle:
        return handle.read()


def _read_json_nofollow(path: str) -> dict:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as handle:
        if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
            return {}
        data = json.loads(handle.read().decode("utf-8"))
    return data if isinstance(data, dict) else {}


def _coerce_sha(value) -> str:
    return value if isinstance(value, str) and SHA256_RE.match(value) else ""


def _coerce_link(value) -> str:
    if isinstance(value, str) and value and "\n" not in value and "\x00" not in value:
        return value
    return ""


def _coerce_mode(value, default: int = 0o644) -> int:
    try:
        mode = int(value)
    except (TypeError, ValueError):
        return default
    if 0 <= mode <= 0o7777:
        return mode
    return default


def _ensure_dir_0700(path: str) -> None:
    os.makedirs(path, mode=0o700, exist_ok=True)
    os.chmod(path, 0o700)


def _ensure_state_dirs(env: InstallEnv) -> None:
    _ensure_dir_0700(env.installer_state)
    _ensure_dir_0700(env.backup_root)


def _planned_dirs(path: str) -> list[str]:
    """Directories that ``path``'s parent needs, deepest last."""

    missing: list[str] = []
    parent = os.path.dirname(path)
    while parent and parent != "/" and not os.path.isdir(parent):
        missing.append(parent)
        parent = os.path.dirname(parent)
    return list(reversed(missing))


def _mkdirs(planned: list[str]) -> None:
    for directory in planned:
        try:
            os.makedirs(directory, mode=0o755, exist_ok=True)
        except OSError as exc:
            raise StepFailed(f"cannot create directory {directory}: {exc}") from exc


def _atomic_write(path: str, data: bytes, mode: int) -> None:
    parent = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".end4-installer-", dir=parent)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _atomic_symlink(link: str, path: str) -> None:
    parent = os.path.dirname(path)
    tmp = os.path.join(parent, f".end4-installer-link-{os.getpid()}-{uuid.uuid4().hex[:8]}")
    try:
        os.symlink(link, tmp)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _desired_bytes(step: PlanStep) -> bytes:
    if step.kind == "write_file":
        return step.content
    if step.kind == "copy_file":
        source = step.source
        if step.fallback_source and not os.path.isfile(source):
            source = step.fallback_source
        try:
            with open(source, "rb") as handle:
                return handle.read()
        except OSError as exc:
            raise StepFailed(f"cannot read source {source}: {exc}") from exc
    raise StepFailed(f"{step.kind} has no desired bytes")


def _file_matches(path: str, data: bytes, mode: int) -> bool:
    try:
        st = os.lstat(path)
    except OSError:
        return False
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        return False
    if stat.S_IMODE(st.st_mode) != mode:
        return False
    try:
        return _sha256_file(path) == _sha256_bytes(data)
    except OSError:
        return False


# ---------------------------------------------------------------------------
# Manifest handling
# ---------------------------------------------------------------------------


def _validate_backup_id(backup_id) -> str:
    if (
        not isinstance(backup_id, str)
        or not BACKUP_ID_RE.match(backup_id)
        or "/" in backup_id
        or "\\" in backup_id
        or ".." in backup_id
    ):
        raise InstallerError(f"invalid backup id: {backup_id!r}")
    return backup_id


def _backup_dir(env: InstallEnv, backup_id: str) -> str:
    return os.path.join(env.backup_root, _validate_backup_id(backup_id))


def _manifest_path(env: InstallEnv, backup_id: str) -> str:
    return os.path.join(_backup_dir(env, backup_id), "manifest.json")


def _new_backup_id() -> str:
    stamp = time.strftime("%Y%m%dT%H%M%S", time.gmtime())
    nanos = time.time_ns() % 1_000_000_000
    return f"{stamp}-{nanos:09d}-{uuid.uuid4().hex[:8]}"


def _save_manifest(env: InstallEnv, manifest: dict) -> None:
    backup_id = _validate_backup_id(manifest.get("id"))
    path = _manifest_path(env, backup_id)
    _ensure_state_dirs(env)
    _verify_confined(env, path)
    payload = json.dumps(manifest, indent=2, sort_keys=True).encode() + b"\n"
    _atomic_write(path, payload, 0o600)


def list_backups(env: InstallEnv) -> list[str]:
    """Backup ids, newest first."""

    try:
        names = os.listdir(env.backup_root)
    except OSError:
        return []
    ids: list[str] = []
    for name in names:
        if not BACKUP_ID_RE.match(name) or ".." in name:
            continue
        manifest = os.path.join(env.backup_root, name, "manifest.json")
        try:
            if os.path.islink(manifest) or not os.path.isfile(manifest):
                continue
        except OSError:
            continue
        ids.append(name)
    return sorted(ids, reverse=True)


def load_manifest(env: InstallEnv, backup_id: str) -> dict:
    """Read a manifest by validated id; never trusts a stored manifest path."""

    try:
        path = _manifest_path(env, backup_id)
        _verify_confined(env, path)
        data = _read_json_nofollow(path)
    except (OSError, InstallerError, ValueError):
        return {}
    if data.get("id") != backup_id:
        return {}
    data["manifest_path"] = path
    return data


def _validated_backup_file(env: InstallEnv, path) -> str:
    if not isinstance(path, str) or not path:
        return ""
    absolute = os.path.abspath(path)
    root = os.path.abspath(env.backup_root)
    if not (absolute == root or absolute.startswith(root + os.sep)):
        return ""
    try:
        _verify_confined(env, absolute, include_final=True)
        if os.path.islink(absolute) or not os.path.isfile(absolute):
            return ""
    except (OSError, InstallerError):
        return ""
    return absolute


def _prior_artifacts(env: InstallEnv, target: str, current_id: str = ""):
    """Install records for this exact path, newest first within this lifecycle."""
    for backup_id in list_backups(env):
        if backup_id == current_id:
            continue
        manifest = load_manifest(env, backup_id)
        if not manifest or manifest.get("completed") is not True or manifest.get("rolled_back"):
            continue
        if manifest.get("mode") == "uninstall":
            break
        if manifest.get("mode") != "install":
            continue
        for entry in reversed(_manifest_entries(manifest)):
            if (entry.get("target") == target
                    and entry.get("kind") in {"write_file", "copy_file", "symlink"}
                    and entry.get("action") in {"created", "replaced", "unchanged"}):
                yield dict(entry, _backup_id=backup_id)


def _legacy_verified_mode(env: InstallEnv, target: str) -> int | None:
    """Modes actually checked (but not persisted) by the v0.1.0 user installer.

    Deliberately closed list. Do not infer a missing mode from the current
    filesystem, a candidate's desired mode, or the basename alone.
    """
    if target in {os.path.join(env.bin_dir, name) for name in (
            "hyprctl", "end4-color-pick", "end4-plasma-settings", "end4-window-capture",
            "end4-screenshot-capture", "end4-screenshot-action", "end4-session", "end4-kwin-bridge")}:
        return 0o755
    if target in {
        os.path.join(env.data_home, "kwin/scripts/end4-pc-bridge", rel)
        for rel in ("metadata.json", "contents/code/main.js")
    } | {
        os.path.join(env.config_home, rel) for rel in (
            "systemd/user/end4-kwin-bridge.service", "systemd/user/end4-clipboard-watch.service",
            r"systemd/user/app-end4\x2dpC@autostart.service.d/killmode.conf", "autostart/end4-pC.desktop")
    }:
        return 0o644
    return None


def _prior_update_entry(env: InstallEnv, target: str) -> dict:
    """Evidence to update, not authority to delete a pre-existing artifact."""
    record = next(_prior_artifacts(env, target), {})
    if not record:
        return {}
    state = record.get("result_state")
    if record["kind"] == "symlink":
        return record if state in (None, "symlink") and _coerce_link(record.get("installed_link")) else {}
    if state not in (None, "file") or record.get("installed_link") or not _coerce_sha(record.get("installed_sha256")):
        return {}
    if "installed_mode" not in record and record["action"] == "unchanged":
        if record.get("note") != "content and mode already match":
            return {}
        record["installed_mode"] = _legacy_verified_mode(env, target)
    mode = record.get("installed_mode")
    if type(mode) is not int or not 0 <= mode <= 0o7777:
        return {}
    return record


def _prior_managed_entry(env: InstallEnv, target: str, current_id: str) -> dict:
    # A v0.1.0 updater calls the staged backend with an empty transaction ID
    # for its _owned() admission check. Keep that first upgrade working.
    if not current_id:
        return _prior_update_entry(env, target)
    # Only actual writes establish provenance for uninstall. An unchanged
    # record's origin="absent" is a placeholder, not permission to delete.
    return next((entry for entry in _prior_artifacts(env, target, current_id)
                 if entry["action"] in {"created", "replaced"}), {})


def _target_matches_installed(target: str, entry: dict) -> bool:
    """True when the path still holds the artifact the manifest installed."""

    if entry.get("result_state") == "absent":
        return not os.path.lexists(target)
    link = _coerce_link(entry.get("installed_link"))
    if link:
        return os.path.islink(target) and os.readlink(target) == link
    sha = _coerce_sha(entry.get("installed_sha256"))
    if sha:
        if os.path.islink(target) or not os.path.isfile(target):
            return False
        try:
            mode = entry.get("installed_mode")
            return (mode is None or stat.S_IMODE(os.lstat(target).st_mode) == mode) and _sha256_file(target) == sha
        except OSError:
            return False
    # Nothing recorded: only accept an absent path, never clobber unknown state.
    return not os.path.lexists(target)


def _inherit_prior_provenance(env: InstallEnv, entry: dict, prior: dict, target: str) -> bool:
    """Carry a previous install's pre-existing provenance onto ``entry``.

    Returns True when ``prior`` still owns ``target`` and its origin was copied.
    A repeat/upgrade install must never treat the artifact it installed earlier
    as the user's original state, so the newest manifest stores the oldest
    known pre-install origin (file, symlink or absent) instead.
    """

    if not prior or not _target_matches_installed(target, prior):
        return False
    if prior.get("origin") == "absent" or prior.get("action") == "created":
        entry["provenance"] = prior.get("_backup_id") or ""
        entry["origin"] = "absent"
        entry["backup_path"] = None
        entry["original_mode"] = None
        entry["original_symlink"] = None
        return True
    prior_link = _coerce_link(prior.get("original_symlink"))
    if prior_link:
        entry["provenance"] = prior.get("_backup_id") or ""
        entry["origin"] = "symlink"
        entry["backup_path"] = None
        entry["original_mode"] = None
        entry["original_symlink"] = prior_link
        return True
    prior_backup = _validated_backup_file(env, prior.get("backup_path"))
    if not prior_backup:
        return False
    entry["provenance"] = prior.get("_backup_id") or ""
    entry["origin"] = "file"
    entry["backup_path"] = prior_backup
    entry["original_mode"] = _coerce_mode(prior.get("original_mode"))
    entry["original_symlink"] = None
    return True


def _copy_backup(env: InstallEnv, target: str, backup: str, index: int, name: str) -> str:
    files = os.path.join(backup, "files")
    _ensure_dir_0700(files)
    _verify_confined(env, files, include_final=True)
    safe = re.sub(r"[^A-Za-z0-9_.-]", "_", name) or "backup"
    destination = os.path.join(files, f"{index:03d}-{safe}")
    try:
        source_fd = os.open(target, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError as exc:
        raise StepFailed(f"cannot back up {target}: {exc}") from exc
    try:
        if not stat.S_ISREG(os.fstat(source_fd).st_mode):
            raise StepFailed(f"cannot back up {target}: not a regular file")
        destination_fd = os.open(
            destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600
        )
        with os.fdopen(source_fd, "rb") as src, os.fdopen(destination_fd, "wb") as dst:
            source_fd = -1
            shutil.copyfileobj(src, dst, 1 << 20)
            dst.flush()
            os.fsync(dst.fileno())
    except OSError as exc:
        raise StepFailed(f"cannot back up {target}: {exc}") from exc
    finally:
        if source_fd >= 0:
            os.close(source_fd)
    os.chmod(destination, 0o600)
    return destination


def _prepare_step(
    env: InstallEnv,
    step: PlanStep,
    backup_id: str,
    backup: str,
    index: int,
) -> dict:
    """Record the pre-existing state of a step's target before mutating it."""

    entry: dict = {
        "step_id": step.step_id,
        "kind": step.kind,
        "target": step.target,
        "action": "created",
        "origin": "absent",
        "backup_path": None,
        "original_mode": None,
        "original_symlink": None,
        "created_dirs": [],
        "installed_sha256": None,
        "installed_link": None,
        "note": "",
    }
    if step.kind == "run":
        return entry

    if step.target:
        _verify_confined(env, step.target, include_final=step.kind in {"mkdir", "rmdir"})

    if step.kind == "mkdir":
        if os.path.isdir(step.target):
            entry["action"] = "unchanged"
        else:
            entry["created_dirs"] = _planned_dirs(step.target) + [step.target]
            _verify_planned_dirs(env, entry["created_dirs"])
        return entry

    if step.kind == "rmdir":
        if os.path.isdir(step.target) and not os.path.islink(step.target):
            entry["action"] = "replaced"
        else:
            entry["action"] = "unchanged"
            entry["note"] = "nothing to remove" if not os.path.lexists(step.target) else "not a directory"
        return entry

    if step.kind in {"remove", "restore"}:
        entry["action"] = "replaced"
        entry["created_dirs"] = _planned_dirs(step.target)
        _verify_planned_dirs(env, entry["created_dirs"])
        if os.path.islink(step.target):
            entry["origin"] = "symlink"
            entry["original_symlink"] = os.readlink(step.target)
        elif os.path.isdir(step.target) and not os.path.islink(step.target):
            raise StepFailed(f"refusing to remove directory {step.target} as a tracked artifact")
        elif os.path.isfile(step.target):
            entry["origin"] = "file"
            entry["original_mode"] = stat.S_IMODE(os.lstat(step.target).st_mode)
            entry["backup_path"] = _copy_backup(
                env, step.target, backup, index, os.path.basename(step.target)
            )
        return entry

    target = step.target
    if step.kind == "symlink":
        if os.path.islink(target) and os.readlink(target) == step.source:
            entry.update(action="unchanged", installed_link=step.source)
            return entry
    else:
        desired = _desired_bytes(step)
        if _file_matches(target, desired, step.mode):
            entry.update(action="unchanged", installed_sha256=_sha256_bytes(desired), installed_mode=step.mode)
            return entry

    entry["created_dirs"] = _planned_dirs(target)
    _verify_planned_dirs(env, entry["created_dirs"])
    if not os.path.lexists(target):
        return entry

    entry["action"] = "replaced"
    if os.path.islink(target):
        entry.update(origin="symlink", original_symlink=os.readlink(target))
    elif os.path.isfile(target):
        entry.update(
            origin="file",
            original_mode=stat.S_IMODE(os.lstat(target).st_mode),
            backup_path=_copy_backup(env, target, backup, index, os.path.basename(target)),
        )
    else:
        raise StepFailed(f"refusing to replace non-file {target}")

    # Rollback of B must put A back; uninstall of B must put the user's
    # original back. Store one copy of A and never substitute the older
    # uninstall provenance for this transaction's snapshot.
    snapshot = {k: entry[k] for k in ("origin", "original_mode", "original_symlink", "backup_path")}
    prior = _prior_managed_entry(env, target, backup_id)
    if _inherit_prior_provenance(env, entry, prior, target):
        entry["rollback_snapshot"] = snapshot
    return entry


def _parse_kwinrc_plugin_key(env: InstallEnv, key: str):
    """(present, value) for a [Plugins] key read straight from kwinrc.

    Returns ``None`` when the file cannot decide the question (missing,
    symlinked, unreadable or empty) so the caller can fall back to
    kreadconfig6; a readable non-empty kwinrc without the key is a definite
    absent.
    """
    text = _read_regular_text(os.path.join(env.config_home, "kwinrc"))
    if not text:
        return None
    group = ""
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("[") and line.endswith("]"):
            group = line[1:-1].strip()
        elif group == "Plugins" and "=" in line:
            name, _, value = line.partition("=")
            if name.strip() == key:
                return {"prior_present": True, "prior_value": value.strip()}
    return {"prior_present": False, "prior_value": ""}


def _capture_prior(env: InstallEnv, step: PlanStep) -> dict:
    """Snapshot the state an external command is about to change."""

    if step.undo_kind == UNDO_SYSTEMD_UNIT:
        systemctl = env.which("systemctl") or "systemctl"
        try:
            completed = subprocess.run(
                (systemctl, "--user", "is-enabled", step.undo_subject),
                capture_output=True,
                text=True,
                check=False,
                timeout=30,
                env=_command_environ(env),
            )
            state = (completed.stdout or "").strip()
            return {"prior_enabled": completed.returncode == 0 and state.startswith("enabled")}
        except (OSError, subprocess.SubprocessError):
            return {"prior_enabled": False}
    if step.undo_kind == UNDO_KWIN_PLUGIN:
        # Presence matters, not just the value: an absent key must be deleted
        # again on undo/uninstall, while a present-but-empty one must not.
        # kreadconfig6 prints nothing for both, so parse kwinrc directly when
        # it is a readable regular file and fall back to kreadconfig6 for the
        # cases it cannot decide (symlinked or unreadable kwinrc).
        parsed = _parse_kwinrc_plugin_key(env, step.undo_subject)
        reader = env.which("kreadconfig6")
        if reader:
            try:
                completed = subprocess.run(
                    (reader, "--file", "kwinrc", "--group", "Plugins", "--key", step.undo_subject),
                    capture_output=True,
                    text=True,
                    check=False,
                    timeout=30,
                    env=_command_environ(env),
                )
                if completed.returncode == 0:
                    value = (completed.stdout or "").strip()
                    if value:
                        return {"prior_present": True, "prior_value": value}
            except (OSError, subprocess.SubprocessError):
                pass
        if parsed is not None:
            return parsed
        return {"prior_present": False, "prior_value": ""}
    if step.undo_kind in {UNDO_PLASMA_STOP, UNDO_PLASMA_START}:
        systemctl = env.which("systemctl") or "systemctl"
        try:
            completed = subprocess.run(
                (systemctl, "--user", "is-active", PLASMASHELL_UNIT),
                capture_output=True,
                text=True,
                check=False,
                timeout=30,
                env=_command_environ(env),
            )
        except (OSError, subprocess.SubprocessError):
            return {"prior_active": None}
        if completed.returncode not in {0, 3}:
            return {"prior_active": None}
        state = (completed.stdout or "").strip()
        return {"prior_active": True if state == "active" else
                False if completed.returncode == 3 and state in {"", "inactive", "failed"} else None}
    if step.undo_kind == UNDO_END4_SESSION_SET:
        systemctl = env.which("systemctl") or "systemctl"
        try:
            completed = subprocess.run(
                (systemctl, "--user", "show-environment"),
                capture_output=True,
                text=True,
                check=False,
                timeout=30,
                env=_command_environ(env),
            )
        except (OSError, subprocess.SubprocessError):
            return {"prior_set": None}
        if completed.returncode != 0:
            return {"prior_set": None}
        for line in (completed.stdout or "").splitlines():
            if line.strip() == "END4_SESSION=1":
                return {"prior_set": True}
            if line.startswith("END4_SESSION="):
                return {"prior_set": None}  # Don't overwrite the user's other value.
        return {"prior_set": False}
    if step.undo_kind in {UNDO_SHELL_START, UNDO_SHELL_STOP}:
        qs = env.which("qs")
        if not qs:
            return {"prior_running": None}
        try:
            completed = subprocess.run(
                (qs, "list", "-c", QUICKSHELL_CONFIG),
                capture_output=True,
                text=True,
                check=False,
                timeout=30,
                env=_command_environ(env),
            )
        except (OSError, subprocess.SubprocessError):
            return {"prior_running": None}
        if completed.returncode != 0:
            return {"prior_running": None}
        return {"prior_running": "Instance" in (completed.stdout or "")}
    if step.undo_kind == UNDO_DISPLAY_MANAGER_UNIT:
        # Record both enabled-ness and active-ness of the *system* unit plus
        # the classified seat owner, so rollback/uninstall can restore the
        # exact prior display manager (oldest record in a segment wins when
        # uninstall scans manifests) instead of assuming plasmalogin.
        enabled, active = _systemctl_unit_state(env, step.undo_subject)
        current, unit = _classify_display_manager(env)
        return {
            "prior_enabled": enabled,
            "prior_active": active,
            "prior_dm": current,
            "prior_unit": unit,
            "prior_action": "enable" if "enable" in step.argv else ("disable" if "disable" in step.argv else ""),
            "prior_now": "--now" in step.argv,
        }
    return {}


def _live_shell_identity(env: InstallEnv, pid) -> str:
    """Distinguish this launch from a later process reusing its PID."""
    if type(pid) is not int or not 1 < pid <= 2**31 - 1:
        return ""
    proc = f"/proc/{pid}"
    try:
        if os.stat(proc).st_uid != os.getuid():
            return ""
        with open(proc + "/cmdline", "rb") as handle:
            argv = handle.read(8192).split(b"\0")
        if not any(argv[i:i + 2] == [b"-c", QUICKSHELL_CONFIG.encode()] for i in range(len(argv))):
            return ""
        with open(proc + "/environ", "rb") as handle:
            if os.fsencode("WAYLAND_DISPLAY=" + env.wayland_display) not in handle.read().split(b"\0"):
                return ""
        with open(proc + "/stat", encoding="ascii", errors="replace") as handle:
            ticks = handle.read().rsplit(")", 1)[1].split()[19]
        with open("/proc/sys/kernel/random/boot_id", encoding="ascii") as handle:
            return handle.read().strip() + ":" + ticks
    except (OSError, IndexError):
        return ""


def _apply_step(env: InstallEnv, step: PlanStep, entry: dict, run_commands: bool) -> dict:
    """Mutate the filesystem for one prepared step; returns post-state fields."""

    target = step.target
    result: dict = {}
    if step.kind == "mkdir":
        if entry.get("action") == "unchanged":
            return {"note": "directory already present"}
        _mkdirs(entry.get("created_dirs") or [])
        os.makedirs(target, mode=step.mode, exist_ok=True)
        result["note"] = "directory ready"
        return result

    if step.kind in {"write_file", "copy_file"}:
        if entry.get("action") == "unchanged":
            return {"note": "content and mode already match"}
        _verify_confined(env, target)
        _mkdirs(entry.get("created_dirs") or [])
        data = _desired_bytes(step)
        _atomic_write(target, data, step.mode)
        result["installed_sha256"] = _sha256_bytes(data)
        result["installed_mode"] = step.mode
        result["result_state"] = "file"
        return result

    if step.kind == "symlink":
        if entry.get("action") == "unchanged":
            return {"note": "symlink already points at the checkout"}
        _verify_confined(env, target)
        _mkdirs(entry.get("created_dirs") or [])
        _atomic_symlink(step.source, target)
        result["installed_link"] = step.source
        result["result_state"] = "symlink"
        return result

    if step.kind == "rmdir":
        _verify_confined(env, target, include_final=True)
        if entry.get("action") == "unchanged":
            result["note"] = entry.get("note") or "directory already absent"
            return result
        try:
            os.rmdir(target)
        except OSError as exc:
            # Empty-only cleanup is best-effort: a directory the user has
            # since populated (ENOTEMPTY) or cannot be removed stays, noted
            # in the manifest, without failing the whole uninstall.
            result["note"] = f"kept: {exc}"
            result["result_state"] = "kept"
            return result
        result["note"] = "removed empty directory"
        result["result_state"] = "absent"
        return result

    if step.kind == "remove":
        _verify_confined(env, target)
        _remove_expected(target, step.expected_sha256, step.expected_link, result)
        result["result_state"] = "absent"
        return result

    if step.kind == "restore":
        _verify_confined(env, target)
        conflict = _unexpected_state(target, step.expected_sha256, step.expected_link)
        if conflict:
            result["conflict"] = True
            result["note"] = conflict
            result["result_state"] = "conflict"
            return result
        if step.original_symlink:
            _mkdirs(_planned_dirs(target))
            _atomic_symlink(step.original_symlink, target)
            result["installed_link"] = step.original_symlink
            result["result_state"] = "symlink"
            return result
        source = _validated_backup_file(env, step.source)
        if not source:
            raise StepFailed(f"backup file missing or unsafe for restore of {target}: {step.source!r}")
        _mkdirs(_planned_dirs(target))
        data = _read_bytes_nofollow(source)
        _atomic_write(target, data, _coerce_mode(step.original_mode))
        result["installed_sha256"] = _sha256_bytes(data)
        result["result_state"] = "file"
        return result

    if step.kind == "run":
        if not run_commands:
            entry["action"] = "skipped"
            entry["note"] = "external command not executed (run_commands=False)"
            return {"note": entry["note"]}
        entry["prior"] = _capture_prior(env, step)
        if step.undo_kind == UNDO_PLASMA_STOP and entry["prior"].get("prior_active") is None:
            raise StepFailed("cannot establish Plasma's prior state; refusing desktop takeover")
        if step.undo_kind == UNDO_END4_SESSION_SET and entry["prior"].get("prior_set") is None:
            raise StepFailed("cannot establish the prior session marker; refusing desktop takeover")
        environ = _command_environ(env)
        environ.update(dict(step.environ))
        try:
            completed = subprocess.run(
                list(step.argv),
                env=environ,
                capture_output=True,
                text=True,
                check=False,
                timeout=900,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            raise StepFailed(f"cannot run {' '.join(step.argv)}: {exc}") from exc
        result["returncode"] = completed.returncode
        output = (completed.stdout or "") + (completed.stderr or "")
        result["output"] = output.strip()[-2000:]
        if completed.returncode != 0:
            if step.optional:
                result["warning"] = True
                result["note"] = (
                    f"warning: {' '.join(step.argv)} exited {completed.returncode} "
                    f"(ignored, matching kde/install.sh)"
                )
                return result
            raise StepFailed(
                f"command {' '.join(step.argv)} exited {completed.returncode}: {result['output']}"
            )
        if step.undo_kind == UNDO_SHELL_START:
            receipt = re.fullmatch(r"end4-ready (started|existing) ([1-9][0-9]{0,9})", completed.stdout.strip())
            if not receipt:
                raise StepFailed("launcher did not confirm the selected shell's startup IPC")
            pid = int(receipt[2])
            identity = _live_shell_identity(env, pid)
            if not identity:
                raise StepFailed("ready shell exited or changed identity during handoff")
            entry["prior"].update(
                prior_running=receipt[1] == "existing", shell_pid=pid, shell_identity=identity
            )
        return result

    raise StepFailed(f"unsupported step kind: {step.kind}")


def _unexpected_state(target: str, expected_sha: str, expected_link: str) -> str:
    """Return a conflict note when ``target`` is not the recorded artifact."""

    if not os.path.lexists(target):
        return ""
    if os.path.islink(target):
        expected = _coerce_link(expected_link)
        if expected and os.readlink(target) == expected:
            return ""
        return f"kept: symlink points to {os.readlink(target)}"
    if os.path.isdir(target):
        return "kept: directory, not a tracked artifact"
    expected = _coerce_sha(expected_sha)
    if not expected:
        return "kept: no recorded artifact checksum"
    try:
        if _sha256_file(target) != expected:
            return "kept: file content differs from the installed artifact"
    except OSError as exc:
        return f"kept: {exc}"
    return ""


def _remove_expected(target: str, expected_sha: str, expected_link: str, result: dict) -> None:
    if not os.path.lexists(target):
        result["note"] = "already absent"
        return
    conflict = _unexpected_state(target, expected_sha, expected_link)
    if conflict:
        result["conflict"] = True
        result["note"] = conflict
        return
    was_link = os.path.islink(target)
    os.unlink(target)
    result["note"] = "removed symlink" if was_link else "removed"


def _command_environ(env: InstallEnv) -> dict[str, str]:
    """Environment for external commands, pinned to this :class:`InstallEnv`.

    The installer may be pointed at a throw-away tree (tests, sandboxes); a
    command must then never inherit the caller's live HOME, session bus or
    runtime dir. Empty session fields scrub the variable instead, which also
    guarantees that a sandboxed ``systemctl --user``/``dbus-send`` cannot reach
    the real user manager or compositor.
    """

    environ = dict(os.environ)
    environ["PATH"] = env.path
    environ["HOME"] = env.home
    environ["XDG_CONFIG_HOME"] = env.config_home
    environ["XDG_DATA_HOME"] = env.data_home
    environ["XDG_STATE_HOME"] = env.state_home
    for key, value in (
        ("XDG_CACHE_HOME", env.cache_home),
        ("XDG_RUNTIME_DIR", env.runtime_dir),
        ("WAYLAND_DISPLAY", env.wayland_display),
    ):
        if value:
            environ[key] = value
        else:
            environ.pop(key, None)
    environ["DBUS_SESSION_BUS_ADDRESS"] = env.session_bus or "unix:path=/nonexistent"
    return environ


def _undo_argv(env: InstallEnv, command: dict) -> tuple[str, ...]:
    """Regenerate a reversible command from its typed record (never raw JSON argv)."""

    kind = command.get("kind")
    subject = command.get("subject") or ""
    if kind == UNDO_SYSTEMD_UNIT:
        if subject not in ALLOWED_UNITS:
            return ()
        systemctl = env.which("systemctl") or "systemctl"
        if command.get("prior_enabled"):
            return (systemctl, "--user", "enable", "--now", subject)
        return (systemctl, "--user", "disable", "--now", subject)
    if kind == UNDO_KWIN_PLUGIN:
        if subject not in ALLOWED_PLUGIN_KEYS:
            return ()
        writer = env.which("kwriteconfig6") or "kwriteconfig6"
        value = command.get("prior_value") or ""
        present = bool(command["prior_present"]) if "prior_present" in command else value != ""
        if present and _safe_config_value(value):
            return (writer, "--file", "kwinrc", "--group", "Plugins", "--key", subject, value)
        return (writer, "--file", "kwinrc", "--group", "Plugins", "--key", subject, "--delete")
    if kind in {UNDO_PLASMA_STOP, UNDO_PLASMA_START}:
        if subject != PLASMASHELL_UNIT:
            return ()
        prior = command.get("prior_active")
        systemctl = env.which("systemctl") or "systemctl"
        if kind == UNDO_PLASMA_STOP:
            # The transaction stopped plasmashell; start it again only when it
            # was active before, so a rollback never resurrects a stopped one.
            return (systemctl, "--user", "start", PLASMASHELL_UNIT) if prior is True else ()
        # The transaction started plasmashell; stop it only when it was not
        # active before. Unknown prior state is left alone.
        return (systemctl, "--user", "stop", PLASMASHELL_UNIT) if prior is False else ()
    if kind == UNDO_END4_SESSION_SET:
        if subject != "END4_SESSION":
            return ()
        if command.get("prior_set") is False:
            systemctl = env.which("systemctl") or "systemctl"
            return (systemctl, "--user", "unset-environment", "END4_SESSION")
        return ()
    if kind in {UNDO_SHELL_START, UNDO_SHELL_STOP}:
        if subject != QUICKSHELL_CONFIG:
            return ()
        prior = command.get("prior_running")
        if kind == UNDO_SHELL_START:
            # Kill the shell only when the transaction is known to have started
            # it; an already-running shell belongs to the user's session.
            qs = env.which("qs") or "qs"
            if "shell_pid" in command:
                pid = command["shell_pid"]
                identity = command.get("shell_identity")
                if prior is False and identity and _live_shell_identity(env, pid) == identity:
                    return (qs, "kill", "--pid", str(pid))
                return ()
            # Legacy manifests predate the per-instance receipt.
            return (qs, "kill", "-c", QUICKSHELL_CONFIG) if prior is False else ()
        if prior is False:
            return ()
        return (os.path.join(env.bin_dir, "end4-session"), "--shell-only")
    if kind == UNDO_DISPLAY_MANAGER_UNIT:
        if subject not in ALLOWED_SYSTEM_UNITS:
            return ()
        prior_enabled = command.get("prior_enabled")
        if prior_enabled is not True and prior_enabled is not False:
            return ()  # unknown prior state: leave the seat owner alone
        systemctl = env.which("systemctl") or "systemctl"
        if prior_enabled:
            argv = [systemctl, "enable"]
            if command.get("prior_active") is True:
                argv.append("--now")
            argv.append(subject)
            return tuple(argv)
        # The unit was disabled before this step. Only undo a start this
        # step actually performed; an already-disabled unit stays untouched.
        if command.get("prior_action") == "enable":
            if command.get("prior_now"):
                return (systemctl, "disable", "--now", subject)
            return (systemctl, "disable", subject)
        return ()
    return ()


# ---------------------------------------------------------------------------
# Execution
# ---------------------------------------------------------------------------


def execute_plan(
    env: InstallEnv,
    plan: list[PlanStep],
    progress_cb=None,
    run_commands: bool = False,
    force: bool = False,
) -> ExecutionResult:
    """Apply ``plan`` atomically, rolling back every prior step on failure."""

    if not plan:
        return ExecutionResult(
            backup_id="",
            manifest_path="",
            executed=0,
            skipped=0,
            unchanged=0,
            log=("nothing to do: plan is empty",),
        )
    # Resolve verified bytes before taking a lock or writing the journal.
    # The installed file is the usual atomic write, so rollback is unchanged.
    plan = [
        replace(step, kind="write_file", content=_bridge_bytes(step.release_bridge, step.source))
        if step.release_bridge else step
        for step in plan
    ]
    with _InstallLock(env):
        return _execute_plan_locked(env, plan, progress_cb, run_commands)


def _execute_plan_locked(
    env: InstallEnv,
    plan: list[PlanStep],
    progress_cb,
    run_commands: bool,
) -> ExecutionResult:
    total = len(plan)
    if not plan:
        return ExecutionResult(
            backup_id="",
            manifest_path="",
            executed=0,
            skipped=0,
            unchanged=0,
            log=("nothing to do: plan is empty",),
        )
    backup_id = _new_backup_id()
    backup = _backup_dir(env, backup_id)
    _ensure_state_dirs(env)
    _ensure_dir_0700(backup)
    _ensure_dir_0700(os.path.join(backup, "files"))
    manifest_path = _manifest_path(env, backup_id)
    manifest = {
        "id": backup_id,
        "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "root": env.root,
        "home": env.home,
        "config_home": env.config_home,
        "data_home": env.data_home,
        "state_home": env.state_home,
        "bin_dir": env.bin_dir,
        "mode": "uninstall" if any(s.kind in {"remove", "restore", "rmdir"} for s in plan) else "install",
        "completed": False,
        "rolled_back": False,
        "manifest_path": manifest_path,
        "entries": [],
        "commands": [],
    }
    _save_manifest(env, manifest)

    log: list[str] = []
    executed = skipped = unchanged = 0

    def emit(index: int, message: str, step: PlanStep | None = None) -> None:
        log.append(message)
        if progress_cb is not None:
            try:
                progress_cb(ProgressUpdate(index=index, total=total, step=step, message=message))
            except Exception:  # a broken UI callback must not abort the install
                pass

    emit(0, f"backup manifest: {manifest_path}")

    current_step: PlanStep = plan[0]
    last_index = 0
    try:
        for index, step in enumerate(plan, start=1):
            current_step = step
            last_index = index
            entry = _prepare_step(env, step, backup_id, backup, index)
            manifest["entries"].append(entry)
            _save_manifest(env, manifest)
            emit(index, f"[{index}/{total}] {step.description}", step)
            result = _apply_step(env, step, entry, run_commands)
            entry.update(result)
            if step.kind == "run":
                record = {
                    "step_id": step.step_id,
                    "kind": step.undo_kind,
                    "subject": step.undo_subject,
                    "argv": list(step.argv),
                    "returncode": entry.get("returncode"),
                    "skipped": entry.get("action") == "skipped",
                    "warning": bool(entry.get("warning")),
                }
                record.update(entry.get("prior") or {})
                manifest["commands"].append(record)
            _save_manifest(env, manifest)
            if entry.get("action") == "unchanged":
                unchanged += 1
                emit(index, f"    unchanged: {step.target or step.description}", step)
            elif entry.get("action") == "skipped":
                skipped += 1
                emit(index, f"    skipped: {entry.get('note', '')}", step)
            else:
                executed += 1
                if entry.get("note"):
                    emit(index, f"    {entry['note']}", step)

        # The final status write is part of the transaction: if it fails, the
        # already-applied steps are rolled back like any other failure.
        manifest["completed"] = True
        manifest["completed_at"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        _save_manifest(env, manifest)
    except BaseException as exc:
        emit(last_index, f"FAILED: {current_step.step_id} {current_step.description}: {exc}", current_step)
        rollback = _revert_manifest(env, manifest, backup_id, run_commands=run_commands)
        manifest["completed"] = False
        manifest["rolled_back"] = rollback.ok
        manifest["rolled_back_at"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        manifest["rollback_incomplete"] = not rollback.ok
        manifest["failed_step"] = current_step.step_id
        manifest["failed_target"] = current_step.target
        manifest["failed_error"] = f"{type(exc).__name__}: {exc}"
        manifest["rollback"] = rollback.to_dict()
        try:
            _save_manifest(env, manifest)
        except Exception:
            pass
        error = ExecutionError(current_step, exc, rollback, backup_id)
        error.log = tuple(log)  # type: ignore[attr-defined]
        raise error from exc

    emit(total, f"done: {executed} applied, {unchanged} unchanged, {skipped} skipped")
    return ExecutionResult(
        backup_id=backup_id,
        manifest_path=manifest_path,
        executed=executed,
        skipped=skipped,
        unchanged=unchanged,
        log=tuple(log),
    )


def _revert_manifest(
    env: InstallEnv,
    manifest: dict,
    backup_id: str,
    run_commands: bool = False,
) -> RollbackResult:
    entries = _manifest_entries(manifest)
    restored = removed = kept = 0
    errors: list[str] = []
    details: list[str] = []
    progress = manifest.setdefault("rollback_progress", {})

    def persist() -> None:
        try:
            _save_manifest(env, manifest)
        except Exception:
            pass

    for entry in reversed(entries):
        target = entry.get("target")
        if not isinstance(target, str) or not target:
            continue
        key = str(entry.get("step_id") or target)
        if progress.get(key) in {"done", "conflict"}:
            continue
        action = entry.get("action")
        if action in {"skipped", "unchanged"}:
            progress[key] = "done"
            continue
        if entry.get("kind") in {"mkdir", "rmdir"}:
            # mkdir is undone by the created_dirs sweep below; an uninstall
            # rmdir needs no undo because restoring the files inside it
            # recreates the directory.
            progress[key] = "done"
            continue
        try:
            _verify_confined(env, target)
            if action == "replaced":
                if not _target_matches_installed(target, entry):
                    if not os.path.lexists(target):
                        details.append(f"{target}: already absent")
                        progress[key] = "done"
                        continue
                    kept += 1
                    progress[key] = "conflict"
                    details.append(f"conflict on {target}: current file differs from the installed artifact")
                    persist()
                    continue
                snapshot = entry
                if entry.get("provenance"):
                    snapshot = entry.get("rollback_snapshot")
                    if not isinstance(snapshot, dict) or snapshot.get("origin") not in {"file", "symlink"}:
                        # Older inherited manifests never captured version A.
                        # Don't delete version B or restore an unrelated original.
                        raise OSError("no immediate rollback snapshot; current artifact left intact")
                origin = snapshot.get("origin") or (
                    "symlink"
                    if snapshot.get("original_symlink")
                    else ("file" if snapshot.get("original_mode") is not None else "absent")
                )
                if origin == "absent":
                    if os.path.isdir(target) and not os.path.islink(target):
                        kept += 1
                        progress[key] = "conflict"
                        details.append(f"conflict on {target}: directory appeared")
                        persist()
                        continue
                    if os.path.lexists(target):
                        os.unlink(target)
                    removed += 1
                    details.append(f"removed {target} (did not exist before)")
                elif origin == "symlink":
                    original_link = _coerce_link(snapshot.get("original_symlink"))
                    if not original_link:
                        raise OSError("manifest lost the original symlink")
                    if os.path.isdir(target) and not os.path.islink(target):
                        raise OSError(f"refusing to remove directory {target}")
                    _mkdirs(_planned_dirs(target))
                    _atomic_symlink(original_link, target)
                    restored += 1
                    details.append(f"restored symlink {target} -> {original_link}")
                else:
                    backup_path = _validated_backup_file(env, snapshot.get("backup_path"))
                    if not backup_path:
                        raise OSError(f"backup missing for {target}")
                    data = _read_bytes_nofollow(backup_path)
                    if os.path.isdir(target) and not os.path.islink(target):
                        raise OSError(f"refusing to replace directory {target}")
                    _mkdirs(_planned_dirs(target))
                    _atomic_write(target, data, _coerce_mode(snapshot.get("original_mode")))
                    restored += 1
                    details.append(f"restored {target}")
                progress[key] = "done"
                persist()
                continue

            # action == "created": the path did not exist before this plan.
            if not os.path.lexists(target):
                progress[key] = "done"
                continue
            if not _target_matches_installed(target, entry):
                kept += 1
                progress[key] = "conflict"
                details.append(f"conflict on {target}: file changed since install")
                persist()
                continue
            if os.path.islink(target):
                os.unlink(target)
                removed += 1
                details.append(f"removed symlink {target}")
            elif os.path.isdir(target):
                kept += 1
                progress[key] = "conflict"
                details.append(f"conflict on {target}: directory, not a tracked artifact")
                persist()
                continue
            else:
                os.unlink(target)
                removed += 1
                details.append(f"removed {target}")
            progress[key] = "done"
            persist()
        except Exception as exc:
            errors.append(f"{target}: {exc}")
            details.append(f"error on {target}: {exc}")
            persist()

    for entry in reversed(entries):
        for directory in reversed(entry.get("created_dirs") or []):
            if not isinstance(directory, str):
                continue
            try:
                _verify_confined(env, directory, include_final=True)
                os.rmdir(directory)
            except OSError:
                pass
            except InstallerError as exc:
                details.append(f"skipped directory {directory}: {exc}")

    if run_commands:
        for command in reversed(manifest.get("commands", [])):
            if not isinstance(command, dict) or command.get("skipped"):
                continue
            undo = _undo_argv(env, command)
            if not undo:
                continue
            key = "cmd:" + str(command.get("step_id"))
            if progress.get(key) == "done":
                continue
            try:
                completed = subprocess.run(
                    list(undo),
                    capture_output=True,
                    text=True,
                    check=False,
                    timeout=120,
                    env=_command_environ(env),
                )
                if (
                    completed.returncode == 0
                    and command.get("kind") == UNDO_PLASMA_STOP
                    and command.get("prior_active") is True
                ):
                    check = subprocess.run(
                        [undo[0], "--user", "is-active", PLASMASHELL_UNIT],
                        capture_output=True, text=True, check=False, timeout=10,
                        env=_command_environ(env),
                    )
                    if check.returncode or check.stdout.strip() != "active":
                        raise OSError("Plasma did not return to its prior active state")
            except (OSError, subprocess.SubprocessError) as exc:
                errors.append(f"cannot revert {' '.join(undo)}: {exc}")
                progress[key] = "error"
                persist()
                continue
            if completed.returncode != 0:
                output = ((completed.stdout or "") + (completed.stderr or "")).strip()[-1000:]
                if command.get("kind") == UNDO_SHELL_START:
                    # Stopping Quickshell is best-effort: the transaction may
                    # have failed before the shell started, and ``qs kill``
                    # exits non-zero when no instance owns the config.
                    details.append(f"ignored {' '.join(undo)} (no running shell)")
                    progress[key] = "done"
                else:
                    errors.append(f"{' '.join(undo)} exited {completed.returncode}: {output}")
                    progress[key] = "error"
            else:
                details.append(f"reverted command: {' '.join(undo)}")
                progress[key] = "done"
            persist()

    return RollbackResult(
        backup_id=backup_id,
        restored=restored,
        removed=removed,
        kept=kept,
        errors=tuple(errors),
        details=tuple(details),
    )


# ---------------------------------------------------------------------------
# Public operations
# ---------------------------------------------------------------------------


def rollback_backup(env: InstallEnv, backup_id: str, run_commands: bool = False) -> RollbackResult:
    """Revert one recorded transaction; never touches untracked paths."""

    with _InstallLock(env):
        manifest = load_manifest(env, backup_id)
        if not manifest:
            raise InstallerError(f"unknown or corrupt backup id: {backup_id!r}")
        if manifest.get("rolled_back"):
            raise InstallerError(f"backup {backup_id!r} was already rolled back")
        result = _revert_manifest(env, manifest, backup_id, run_commands=run_commands)
        manifest["rollback"] = result.to_dict()
        manifest["rolled_back"] = result.ok
        manifest["rollback_incomplete"] = not result.ok
        if result.ok:
            manifest["rolled_back_at"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        _save_manifest(env, manifest)
        return result


def uninstall(env: InstallEnv, run_commands: bool = False, progress_cb=None) -> ExecutionResult:
    """Remove only manifest-tracked artifacts, restoring anything displaced."""

    with _InstallLock(env):
        plan = plan_uninstall(env)
        if not plan:
            return ExecutionResult(
                backup_id="",
                manifest_path="",
                executed=0,
                skipped=0,
                unchanged=0,
                log=("nothing managed to uninstall: no completed install manifest found",),
            )
        return _execute_plan_locked(env, plan, progress_cb, run_commands)
