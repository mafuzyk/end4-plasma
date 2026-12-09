"""Isolated GUI probe used by ``test_installer.GuiTests`` and the virtual run.

Run as a subprocess with ``QT_QPA_PLATFORM`` (offscreen or wayland) and a
throw-away ``HOME``/``XDG_*`` so no Qt or installer state can leak into the real
host. The configuration arrives as JSON on stdin; a JSON report is written to
stdout.

``action`` selects the scripted flow:

* ``preview`` (default) walks the four pages without writing anything.
* ``install`` clicks Start with the Rust build disabled and waits for the
  transaction to finish.
* ``uninstall`` selects Uninstall, clicks Start and waits.
"""

from __future__ import annotations

import json
import os
import sys
import time
import traceback
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from kde.installer import backend  # noqa: E402


def _first(*values: str) -> str:
    for value in values:
        if value:
            return value
    return ""


def _wait_for(window, app, timeout: float) -> bool:
    deadline = time.monotonic() + timeout
    while window.busy and time.monotonic() < deadline:
        app.processEvents()
        time.sleep(0.05)
    app.processEvents()
    return not window.busy


def _result_payload(window) -> dict:
    result = window.last_result
    payload: dict = {
        "summary": window.summary_label.text(),
        "rollback_allowed": window.rollback_button.isEnabled(),
        "progress": window.progress_bar.value(),
        "page": window.stack.currentIndex(),
    }
    if result is not None:
        payload.update(result.to_dict())
        payload["executed"] = result.executed
        payload["unchanged"] = result.unchanged
        payload["skipped"] = result.skipped
        payload["backup_id"] = result.backup_id
    else:
        payload["failed"] = True
    return payload


def main() -> int:
    config = json.load(sys.stdin)
    report: dict = {"ok": False, "action": config.get("action", "preview")}
    try:
        from PyQt6.QtWidgets import QApplication
    except ImportError as exc:  # pragma: no cover - depends on the host
        report["error"] = f"PyQt6 unavailable: {exc}"
        json.dump(report, sys.stdout)
        return 2

    from kde.installer import gui

    env = backend.InstallEnv(
        root=config["root"],
        home=config["home"],
        config_home=config["config_home"],
        data_home=config["data_home"],
        state_home=config["state_home"],
        bin_dir=config["bin_dir"],
        path=config["path"],
        cache_home=_first(config.get("cache_home", ""), os.environ.get("XDG_CACHE_HOME", "")),
        runtime_dir=_first(config.get("runtime_dir", ""), os.environ.get("XDG_RUNTIME_DIR", "")),
        wayland_display=_first(
            config.get("wayland_display", ""), os.environ.get("WAYLAND_DISPLAY", "")
        ),
        session_bus=_first(
            config.get("session_bus", ""), os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
        ),
        os_release_path=config.get("os_release") or "/etc/os-release",
    )
    app = QApplication.instance() or QApplication([])
    window = None
    try:
        window = gui.InstallerWindow(env)
        window.show()
        report["pages"] = window.stack.count()
        report["initial_page"] = window.stack.currentIndex()
        report["preflight_rows"] = window.preflight_table.rowCount()
        report["start_enabled"] = window.start_button.isEnabled()

        window.refresh_preflight()
        window.continue_button.click()
        report["page_after_continue"] = window.stack.currentIndex()
        report["mode"] = window.mode()
        report["plan_rows"] = window.plan_table.rowCount()
        report["expected_plan_rows"] = len(
            backend.build_plan(
                env,
                mode="install",
                build_rust=window.rust_check.isChecked(),
            )
        )

        report["sddm_checked_default"] = window.sddm_check.isChecked()
        report["sddm_question"] = window.sddm_check.text()
        report["sddm_risk"] = window.sddm_risk_label.text()

        window.uninstall_radio.setChecked(True)
        report["uninstall_rows"] = window.plan_table.rowCount()
        report["rust_enabled_uninstall"] = window.rust_check.isEnabled()
        report["sddm_enabled_uninstall"] = window.sddm_check.isEnabled()
        window.install_radio.setChecked(True)
        report["plan_rows_restored"] = window.plan_table.rowCount()
        report["rollback_enabled"] = window.rollback_button.isEnabled()

        window.goto_page(gui.PAGE_PROGRESS)
        report["progress"] = window.progress_bar.value()
        window.goto_page(gui.PAGE_SUMMARY)
        report["summary_page"] = window.stack.currentIndex()

        action = report["action"]
        if action in {"install", "uninstall"}:
            # The wizard is scripted from the options page, exactly like a
            # person clicking the Start button.
            window.goto_page(gui.PAGE_OPTIONS)
            window.rust_check.setChecked(False)
            if action == "install":
                window.install_radio.setChecked(True)
            else:
                window.uninstall_radio.setChecked(True)
            window.refresh_plan()
            report[f"{action}_plan_rows"] = window.plan_table.rowCount()
            window.start()
            completed = _wait_for(window, app, float(config.get("timeout", 240)))
            result = window.last_result
            report[f"{action}_completed"] = completed
            report[action] = _result_payload(window)
            report["ok"] = bool(completed and result is not None and result.ok)
            report["final_page"] = window.stack.currentIndex()
        else:
            smoke = config["smoke_path"]
            os.environ["END4_INSTALLER_SMOKE_FILE"] = smoke
            window.schedule_smoke_test()
            window._smoke()
            with open(smoke, "r", encoding="utf-8") as handle:
                report["smoke"] = json.load(handle)
            report["ok"] = True
    except BaseException:  # noqa: BLE001 - the report must survive any failure
        report["traceback"] = traceback.format_exc()
    finally:
        json.dump(report, sys.stdout)
        if window is not None:
            window.close()
        app.quit()
    return 0 if report.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
