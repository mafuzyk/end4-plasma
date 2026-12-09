"""A confirmation-gated update from the official end4-plasma checkout."""
from dataclasses import dataclass, replace
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from . import backend

UPSTREAM = "https://github.com/mafuzyk/end4-plasma.git"
RELEASE_BRANCHES = frozenset({"main", "master"})


class UpdateError(RuntimeError):
    pass


@dataclass(frozen=True)
class StagedUpdate:
    path: Path
    old: str
    new: str
    branch: str


def _git(cwd: Path, *args: str) -> str:
    # Do not inherit worktree/config overrides or user URL rewrites.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
               GIT_TERMINAL_PROMPT="0", GIT_NO_REPLACE_OBJECTS="1",
               GIT_ALLOW_PROTOCOL="https" if UPSTREAM.startswith("https://") else "file")
    result = subprocess.run(
        ["git", "-c", "http.followRedirects=false", "-c", "core.hooksPath=" + os.devnull,
         "-C", str(cwd), *args], env=env, capture_output=True, text=True, timeout=120)
    if result.returncode:
        raise UpdateError(f"Git failed at {args[0]} (exit {result.returncode}).")
    return result.stdout.strip()


def _owned(env, path: str, b=backend) -> bool:
    b._verify_confined(env, path)
    entry = b._prior_managed_entry(env, path, "")
    return bool(entry) and b._target_matches_installed(path, entry)


def _source(env) -> tuple[Path, str, str]:
    current = Path(env.root)
    link = Path(env.config_home) / "quickshell" / "end4-pC"
    if (not link.is_symlink() or link.resolve() != current / "shell"
            or not _owned(env, str(link))):
        raise UpdateError("An installer-managed end4-plasma checkout is required.")
    if _git(current, "rev-parse", "--show-toplevel") != str(current):
        raise UpdateError("The installed source must be the root of a Git checkout.")
    try:
        official = (_git(current, "config", "--local", "--get-all", "remote.origin.url") == UPSTREAM)
    except UpdateError:
        official = False
    if not official:
        raise UpdateError(f"The checkout's origin must be {UPSTREAM}.")
    if _git(current, "status", "--porcelain=v1", "--untracked-files=normal", "--ignore-submodules=none"):
        raise UpdateError("The installed checkout has local changes; nothing was replaced.")
    branch = _git(current, "branch", "--show-current")
    if (branch not in RELEASE_BRANCHES
            or _git(current, "config", "--local", "--get", f"branch.{branch}.remote") != "origin"
            or _git(current, "config", "--local", "--get", f"branch.{branch}.merge") != f"refs/heads/{branch}"):
        raise UpdateError("The checkout must track the official main or master branch.")
    return current, branch, _git(current, "rev-parse", "HEAD")


def stage(env) -> StagedUpdate | None:
    _, branch, old = _source(env)
    versions = Path(env.data_home) / "end4-plasma" / "versions"
    backend._verify_confined(env, str(versions), include_final=True)
    versions.mkdir(parents=True, exist_ok=True)
    path = Path(tempfile.mkdtemp(prefix="candidate-", dir=versions))
    keep = False
    try:
        _git(path, "clone", "--quiet", "--no-tags", "--single-branch", "--branch", branch,
             "--", UPSTREAM, ".")
        new = _git(path, "rev-parse", "HEAD")
        if new == old:
            return None
        try:
            _git(path, "merge-base", "--is-ancestor", old, new)
        except UpdateError as exc:
            raise UpdateError("The official branch is not a fast-forward from this checkout.") from exc
        if not (path / "shell" / "shell.qml").is_file() or not (path / "kde/installer/backend.py").is_file():
            raise UpdateError("The official checkout does not contain the end4-plasma layout.")
        keep = True
        return StagedUpdate(path, old, new, branch)
    finally:
        if not keep:
            shutil.rmtree(path)


def _candidate_backend(path: Path):
    # Only load code from the selected official commit after the person confirms.
    name = "_end4_staged_installer"
    spec = importlib.util.spec_from_file_location(name, path / "kde/installer/backend.py")
    if spec is None or spec.loader is None:
        raise UpdateError("No installer backend in the staged checkout.")
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def apply(env, candidate: StagedUpdate, *, bridge_file: str = ""):
    current, branch, old = _source(env)
    if (old != candidate.old or branch != candidate.branch
            or _git(candidate.path, "rev-parse", "HEAD") != candidate.new
            or _git(candidate.path, "status", "--porcelain=v1", "--untracked-files=normal")):
        raise UpdateError("The installation or candidate changed after the update was staged.")
    b = _candidate_backend(candidate.path)
    staged_env = b.InstallEnv(**{
        name: getattr(env, name)
        for name in b.InstallEnv.__dataclass_fields__
        if hasattr(env, name)
    })
    staged_env = replace(staged_env, root=str(candidate.path), wayland_display="", session_bus="")
    try:
        return _apply_locked(env, staged_env, current, branch, old, b, bridge_file)
    except b.InstallerError as exc:
        raise UpdateError(str(exc)) from exc


def _apply_locked(env, staged_env, current, branch, old, b, bridge_file):
    with b._InstallLock(staged_env):
        if _source(env) != (current, branch, old):
            raise UpdateError("The active installation changed; run the updater again.")
        if not b.preflight(staged_env).ok:
            raise UpdateError("Installer preflight failed; check the supported distro and missing dependencies.")
        bridge = Path(env.bin_dir) / "end4-kwin-bridge"
        if not _owned(env, str(bridge), b):
            raise UpdateError(f"Refusing to replace a modified or unmanaged file: {bridge}")
        with bridge.open("rb") as fh:
            rust = fh.read(4) == b"\x7fELF"
        release = rust and getattr(b, "release_bridge", lambda _env: None)(staged_env)
        if rust and not release and not staged_env.which("cargo"):
            raise UpdateError("No prebuilt bridge in this candidate; Cargo is required for a source update.")
        options = {"bridge_file": bridge_file} if bridge_file else {}
        plan = [step for step in b.build_plan(staged_env, build_rust=rust, **options)
                if step.kind != "run" or step.tool == "cargo"]
        if rust:
            # Do not silently switch an existing Rust install to Python.
            plan = [replace(step, fallback_source="") if step.target == str(bridge) else step
                    for step in plan]
        for step in plan:
            if step.kind in {"write_file", "copy_file", "symlink"} and os.path.lexists(step.target):
                if not _owned(staged_env, step.target, b):
                    raise UpdateError(f"Refusing to replace a modified or unmanaged file: {step.target}")
        return b.execute_plan(staged_env, plan, run_commands=rust)


def main(root: Path) -> int:
    if os.geteuid() == 0 or not sys.stdin.isatty():
        print("Run the updater as your desktop user in an interactive terminal.", file=sys.stderr)
        return 2
    env = backend.InstallEnv.from_environment(root=str(root))
    try:
        candidate = stage(env)
        if candidate is None:
            print("end4-plasma is already up to date.")
            return 0
        print(f"Official end4-plasma {candidate.branch}: {candidate.old[:12]} → {candidate.new[:12]}")
        print("Keeps the old checkout for rollback. The running desktop will not be restarted.")
        try:
            yes = input("Install the staged update now? [y/N] ").strip().casefold() in {"y", "yes", "s", "sim"}
        except (EOFError, KeyboardInterrupt):
            yes = False
        if not yes:
            shutil.rmtree(candidate.path)
            print("Cancelled. The active installation has not changed.")
            return 0
        result = apply(env, candidate)
        print("Update installed. Log out and back in to start the new version.")
        print(f"Rollback ID: {result.backup_id}")
        return 0
    except (UpdateError, backend.InstallerError, OSError, subprocess.SubprocessError) as exc:
        print(f"Update not completed: {exc}", file=sys.stderr)
        return 1
