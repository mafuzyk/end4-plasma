"""Headless command-line interface for the end4-pC installer.

``kde/bin/end4-installer`` calls :func:`main`. Without an action flag the
PyQt6 wizard from :mod:`kde.installer.gui` is launched.
"""

from __future__ import annotations

import argparse
import json
import os
import sys

from . import backend

EXIT_OK = 0
EXIT_FAILED = 1
EXIT_PREFLIGHT = 2
EXIT_NO_GUI = 3


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="end4-installer",
        description="Transactional installer for the end4-pC KDE port (Qt/PyQt6 wizard by default).",
    )
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--preflight", action="store_true", help="report required/optional tools and installed state")
    actions.add_argument("--install-packages", action="store_true", help="install missing Arch packages via the system authentication dialog (pkexec pacman -S --needed); works without the GUI")
    actions.add_argument("--dry-run", action="store_true", help="print the install plan; writes nothing")
    actions.add_argument("--install", action="store_true", help="apply the install plan transactionally")
    actions.add_argument("--repair", action="store_true", help="re-apply every install step, even when unchanged")
    actions.add_argument("--uninstall", action="store_true", help="remove manifest-tracked artifacts")
    actions.add_argument("--rollback", metavar="ID", help="revert one recorded transaction by backup id")
    parser.add_argument("--json", action="store_true", help="machine-readable output on stdout")
    bridge = parser.add_mutually_exclusive_group()
    bridge.add_argument("--no-rust", action="store_true", help="install the Python bridge")
    bridge.add_argument("--build-from-source", action="store_true", help="compile the Rust bridge with Cargo")
    bridge.add_argument("--bridge-file", metavar="PATH", help="use a local copy of the pinned release binary")
    parser.add_argument(
        "--sddm-login",
        "--replace-plasmalogin-with-sddm",
        action=argparse.BooleanOptionalAction,
        default=False,
        help=(
            "opt-in: replace Plasma Login Manager with SDDM and install the end4-plasma "
            "theme (answer to the wizard question 'Replace Plasma Login Manager with SDDM "
            "and install the end4-plasma theme?'; default No, use --no-sddm-login to say so "
            "explicitly). Risk: if SDDM fails, the graphical login can be unreachable."
        ),
    )
    parser.add_argument("--root", metavar="PATH", help="checkout root to install from (default: this checkout)")
    parser.add_argument(
        "--smoke-test",
        metavar="FILE",
        help=argparse.SUPPRESS,
    )
    return parser


def _emit(payload: dict) -> None:
    print(json.dumps(payload, indent=2, sort_keys=True))


def _human_preflight(report: backend.PreflightResult) -> None:
    print("end4-pC installer preflight")
    for check in report.tools:
        kind = "required" if check.required else "optional"
        state = "found   " if check.found else "MISSING "
        print(f"  [{state}] {check.name:<16} {kind:<8} {check.path}")
    distro = report.distro_id or "unknown"
    if report.id_like:
        distro += f" (ID_LIKE={' '.join(report.id_like)})"
    if report.pacman:
        distro += f", pacman: {report.pacman}"
    print(
        "  distribution: "
        + (f"Arch-based, supported [{distro}]" if report.arch else f"unsupported [{distro}]")
    )
    if report.missing_packages:
        print("  missing Arch packages: " + ", ".join(report.missing_packages))
        print("  install them with: end4-installer --install-packages")
        print("    (system authentication dialog; or manually: sudo pacman -S --needed " + " ".join(report.missing_packages) + ")")
    print(
        "  display manager: "
        + report.display_manager
        + (f" ({report.display_manager_unit})" if report.display_manager_unit else "")
    )
    print(f"  sddm swap possible: {'yes' if report.sddm_swap_possible else 'no'}")
    print(
        "  sddm theme end4-plasma: "
        + (f"found at {report.sddm_theme_source}" if report.sddm_theme_exists else f"MISSING at {report.sddm_theme_source}")
    )
    print(f"  installed: {'yes' if report.installed else 'no'}")
    if report.config_link:
        print(f"  config symlink -> {report.config_link}")
    if report.latest_backup:
        print(f"  latest backup: {report.latest_backup}")
    for issue in report.issues:
        print(f"  ! {issue}")
    if report.ok:
        print("  status: ready")
    elif not report.arch:
        print("  status: blocked (unsupported distribution)")
    else:
        print("  status: blocked (missing required tools)")


def _human_plan(plan: list[backend.PlanStep]) -> None:
    print(f"dry run: {len(plan)} step(s), nothing is written")
    for index, step in enumerate(plan, start=1):
        target = f" -> {step.target}" if step.target else ""
        command = f" $ {' '.join(step.argv)}" if step.argv else ""
        print(f"  {index:02d} [{step.kind:<10}] {step.description}{target}{command}")


def _human_result(result: backend.ExecutionResult) -> None:
    for line in result.log:
        print(line)
    if result.backup_id:
        print(f"backup id: {result.backup_id}")
        print(f"manifest:  {result.manifest_path}")


def _human_rollback(result: backend.RollbackResult) -> None:
    for line in result.details:
        print(f"  {line}")
    for error in result.errors:
        print(f"  ! {error}", file=sys.stderr)
    print(
        f"rollback {result.backup_id}: restored {result.restored}, removed {result.removed}, "
        f"kept {result.kept} -> {'ok' if result.ok else 'incomplete'}"
    )


def _needs_plan(args: argparse.Namespace) -> list[backend.PlanStep]:
    mode = "repair" if args.repair else "install"
    return backend.build_plan(
        backend.InstallEnv.from_environment(root=args.root),
        mode=mode,
        build_rust=not args.no_rust,
        build_from_source=args.build_from_source,
        bridge_file=args.bridge_file or "",
        sddm_login=bool(getattr(args, "sddm_login", False)),
    )


def main(argv: list[str] | None = None) -> int:
    parser = _parser()
    args = parser.parse_args(argv)
    if args.bridge_file and not (args.install or args.repair or args.dry_run):
        parser.error("--bridge-file requires --install, --repair or --dry-run")
    if args.build_from_source and not (args.install or args.repair or args.dry_run or args.preflight or args.install_packages):
        parser.error("--build-from-source requires a CLI action")
    try:
        env = backend.InstallEnv.from_environment(root=args.root)
        return _dispatch(args, env)
    except backend.ExecutionError as exc:
        action = _action_name(args)
        if args.json:
            _emit({"action": action, **exc.to_dict()})
        else:
            print(f"error: {exc}", file=sys.stderr)
            _human_rollback(exc.rollback)
        return EXIT_FAILED
    except (backend.InstallerError, OSError, ValueError) as exc:
        action = _action_name(args)
        message = f"{type(exc).__name__}: {exc}" if not isinstance(exc, backend.InstallerError) else str(exc)
        if args.json:
            _emit({"action": action, "ok": False, "error": message})
        else:
            print(f"error: {message}", file=sys.stderr)
        return EXIT_FAILED
    except Exception as exc:  # noqa: BLE001 - JSON mode must never emit a traceback
        action = _action_name(args)
        message = f"{type(exc).__name__}: {exc}"
        if args.json:
            _emit({"action": action, "ok": False, "error": message})
        else:
            print(f"error: {message}", file=sys.stderr)
        return EXIT_FAILED


def _action_name(args: argparse.Namespace) -> str:
    if args.install_packages:
        return "install-packages"
    if args.rollback:
        return "rollback"
    if args.uninstall:
        return "uninstall"
    if args.repair:
        return "repair"
    if args.install:
        return "install"
    if args.dry_run:
        return "dry-run"
    return "preflight"


def _install_packages(args: argparse.Namespace, env: backend.InstallEnv) -> int:
    """Bootstrap path for hosts where the GUI cannot start yet (no PyQt6).

    Authentication happens in the system polkit dialog; a cancel aborts here,
    before any installer state or takeover step exists.
    """

    try:
        result = backend.install_missing_packages(
            env, progress_cb=None if args.json else (lambda message: print(message)),
            build_from_source=args.build_from_source
        )
    except backend.PackageInstallCancelled as exc:
        payload = {"action": "install-packages", "ok": False, "cancelled": True, "error": str(exc)}
        if args.json:
            _emit(payload)
        else:
            print(f"error: {exc}", file=sys.stderr)
        return EXIT_PREFLIGHT
    except backend.PackageInstallFailed as exc:
        payload = {"action": "install-packages", "ok": False, "cancelled": False, "error": str(exc)}
        if args.json:
            _emit(payload)
        else:
            print(f"error: {exc}", file=sys.stderr)
        return EXIT_FAILED
    except backend.InstallerError as exc:
        payload = {"action": "install-packages", "ok": False, "cancelled": False, "error": str(exc)}
        if args.json:
            _emit(payload)
        else:
            print(f"error: {exc}", file=sys.stderr)
        return EXIT_PREFLIGHT
    payload = {
        "action": "install-packages",
        "ok": True,
        "cancelled": False,
        "packages": list(result.packages),
        "returncode": result.returncode,
    }
    if args.json:
        _emit(payload)
    elif result.packages:
        print("installed Arch packages: " + ", ".join(result.packages))
    else:
        print("nothing to install: all official dependencies are present")
    return EXIT_OK


def _dispatch(args: argparse.Namespace, env: backend.InstallEnv) -> int:
    if args.install_packages:
        return _install_packages(args, env)

    if args.preflight:
        report = backend.preflight(env, build_from_source=args.build_from_source)
        if args.json:
            _emit({"action": "preflight", **report.to_dict()})
        else:
            _human_preflight(report)
        return EXIT_OK if report.ok else EXIT_PREFLIGHT

    if args.dry_run:
        plan = _needs_plan(args)
        if args.json:
            _emit(
                {
                    "action": "dry-run",
                    "ok": True,
                    "dry_run": True,
                    "root": env.root,
                    "count": len(plan),
                    "steps": [step.to_dict() for step in plan],
                }
            )
        else:
            _human_plan(plan)
        return EXIT_OK

    if args.install or args.repair or args.uninstall:
        report = backend.preflight(env, build_from_source=args.build_from_source)
        action = "uninstall" if args.uninstall else ("repair" if args.repair else "install")
        if action != "uninstall" and not report.ok:
            payload = {
                "action": action,
                "ok": False,
                "error": "preflight blocked: "
                + (", ".join(report.missing_required) or "unsupported distribution (requires Arch Linux or an Arch-based derivative with pacman)"),
                "missing_required": list(report.missing_required),
                "arch": report.arch,
                "distro_id": report.distro_id,
                "id_like": list(report.id_like),
                "pacman": report.pacman,
                "missing_packages": list(report.missing_packages),
                "display_manager": report.display_manager,
                "sddm_swap_possible": report.sddm_swap_possible,
                "sddm_theme_exists": report.sddm_theme_exists,
            }
            if args.json:
                _emit(payload)
            else:
                print(f"error: {payload['error']}", file=sys.stderr)
            return EXIT_PREFLIGHT
        if action != "uninstall" and args.sddm_login:
            info = backend.display_manager_info(env)
            reasons = list(info.reasons)
            if not backend.sddm_theme_exists(env):
                reasons.append(f"bundled SDDM theme is missing at {env.sddm_theme_source_path}")
            if reasons:
                payload = {
                    "action": action,
                    "ok": False,
                    "error": "SDDM login swap refused: " + "; ".join(reasons),
                    "display_manager": info.current,
                    "display_manager_unit": info.unit,
                    "sddm_swap_possible": info.swap_possible,
                    "sddm_theme_exists": backend.sddm_theme_exists(env),
                    "sddm_theme_source": env.sddm_theme_source_path,
                    "sddm_reasons": reasons,
                }
                if args.json:
                    _emit(payload)
                else:
                    print(f"error: {payload['error']}", file=sys.stderr)
                return EXIT_PREFLIGHT
        if action == "uninstall":
            result = backend.uninstall(env, run_commands=True, progress_cb=None if args.json else _print_progress)
        else:
            plan = _needs_plan(args)
            if not args.json:
                _human_plan(plan)
            result = backend.execute_plan(
                env,
                plan,
                run_commands=True,
                progress_cb=None if args.json else _print_progress,
            )
        if args.json:
            _emit({"action": action, **result.to_dict()})
        else:
            _human_result(result)
        return EXIT_OK

    if args.rollback:
        rollback = backend.rollback_backup(env, args.rollback, run_commands=True)
        if args.json:
            _emit({"action": "rollback", **rollback.to_dict()})
        else:
            _human_rollback(rollback)
        return EXIT_OK if rollback.ok else EXIT_FAILED

    return _launch_gui(env, args)


def _print_progress(update: backend.ProgressUpdate) -> None:
    print(f"{update.percent:3d}%  {update.message}", flush=True)


def _launch_gui(env: backend.InstallEnv, args: argparse.Namespace) -> int:
    try:
        from . import gui
    except ImportError as exc:
        print(
            f"error: PyQt6 is required for the graphical installer ({exc}).\n"
            "Run --install-packages to install python-pyqt6 (and every other missing Arch package) "
            "through the system authentication dialog, or use --preflight / --dry-run / --install.",
            file=sys.stderr,
        )
        return EXIT_NO_GUI
    if args.smoke_test:
        os.environ["END4_INSTALLER_SMOKE_FILE"] = os.path.abspath(args.smoke_test)
    return gui.launch(env, sddm_login=bool(args.sddm_login))


if __name__ == "__main__":  # pragma: no cover - console entry point
    raise SystemExit(main())
