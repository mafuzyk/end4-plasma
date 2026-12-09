"""PyQt6 desktop wizard for the end4-pC installer.

Pages: preflight -> options & dry-run plan -> transactional progress ->
summary with a one-click rollback. All filesystem work happens in a worker
``QThread`` (or an equivalent thread for rollback), never on the Qt event
loop.

The window supports a self-check mode used by the virtual-monitor smoke test:
set ``END4_INSTALLER_SMOKE_FILE`` (or pass ``--smoke-test FILE``) and the
wizard renders its pages, writes a JSON report, and quits.
"""

from __future__ import annotations

import json
import os
import sys
import traceback

try:  # pragma: no cover - exercised only without PyQt6
    from PyQt6.QtCore import Qt, QThread, QTimer, pyqtSignal
    from PyQt6.QtGui import QFont
    from PyQt6.QtWidgets import (
        QAbstractItemView,
        QApplication,
        QButtonGroup,
        QCheckBox,
        QGroupBox,
        QHBoxLayout,
        QHeaderView,
        QLabel,
        QMainWindow,
        QMessageBox,
        QPlainTextEdit,
        QProgressBar,
        QPushButton,
        QRadioButton,
        QStackedWidget,
        QTableWidget,
        QTableWidgetItem,
        QVBoxLayout,
        QWidget,
    )
except ImportError as exc:  # pragma: no cover
    raise ImportError(
        "PyQt6 is required for the graphical installer; run --install-packages first (system authentication dialog), or use --preflight/--dry-run/--install instead"
    ) from exc

from . import backend

PAGE_PREFLIGHT = 0
PAGE_OPTIONS = 1
PAGE_PROGRESS = 2
PAGE_SUMMARY = 3

MODE_INSTALL = 0
MODE_REPAIR = 1
MODE_UNINSTALL = 2

_PLAN_MODES = {MODE_INSTALL: "install", MODE_REPAIR: "repair", MODE_UNINSTALL: "uninstall"}

# Opt-in only, safe default No. Wording is the exact decision the user is
# asked; the CLI answers the same question with --sddm-login/--no-sddm-login.
SDDM_LOGIN_QUESTION = "Replace Plasma Login Manager with SDDM and install the end4-plasma theme?"
SDDM_LOGIN_RISK = (
    "Risk: this swaps the display manager that owns the graphical login. If SDDM "
    "fails to start, the graphical login can be unreachable and you will need the "
    "recovery console (a tty) or another bootable session to restore Plasma Login "
    "Manager. Leaving this unchecked (the default) keeps the current display manager."
)


class _PlanWorker(QThread):
    """Applies a plan off the GUI thread and reports progress."""

    progress = pyqtSignal(object)
    succeeded = pyqtSignal(object)
    failed = pyqtSignal(object)

    def __init__(self, env: backend.InstallEnv, mode: str, build_rust: bool, sddm_login: bool = False, parent=None):
        super().__init__(parent)
        self.env = env
        self.mode = mode
        self.build_rust = build_rust
        self.sddm_login = sddm_login

    def run(self) -> None:  # noqa: D102 - QThread entry point
        try:
            if self.mode == "uninstall":
                plan = backend.plan_uninstall(self.env)
            else:
                plan = backend.build_plan(
                    self.env,
                    mode=self.mode,
                    build_rust=self.build_rust,
                    sddm_login=self.sddm_login,
                )
            result = backend.execute_plan(
                self.env,
                plan,
                progress_cb=self.progress.emit,
                run_commands=True,
            )
        except backend.ExecutionError as exc:
            self.failed.emit(exc)
            return
        except BaseException as exc:  # noqa: BLE001 - surface every failure to the UI
            exc._end4_traceback = traceback.format_exc()  # type: ignore[attr-defined]
            self.failed.emit(exc)
            return
        self.succeeded.emit(result)


class _RollbackWorker(QThread):
    succeeded = pyqtSignal(object)
    failed = pyqtSignal(object)

    def __init__(self, env: backend.InstallEnv, backup_id: str, parent=None):
        super().__init__(parent)
        self.env = env
        self.backup_id = backup_id

    def run(self) -> None:  # noqa: D102 - QThread entry point
        try:
            result = backend.rollback_backup(self.env, self.backup_id, run_commands=True)
        except BaseException as exc:  # noqa: BLE001
            self.failed.emit(exc)
            return
        self.succeeded.emit(result)


class _PackagesWorker(QThread):
    """Installs missing Arch packages off the GUI thread.

    Authentication is handled by the system polkit dialog (pkexec); this
    worker never sees or asks for a password. A cancel surfaces as
    ``backend.PackageInstallCancelled`` before any takeover step exists.
    """

    progress = pyqtSignal(str)
    succeeded = pyqtSignal(object)
    failed = pyqtSignal(object)

    def __init__(self, env: backend.InstallEnv, parent=None):
        super().__init__(parent)
        self.env = env

    def run(self) -> None:  # noqa: D102 - QThread entry point
        try:
            result = backend.install_missing_packages(self.env, progress_cb=self.progress.emit)
        except BaseException as exc:  # noqa: BLE001 - surface every failure to the UI
            self.failed.emit(exc)
            return
        self.succeeded.emit(result)


class InstallerWindow(QMainWindow):
    """Four-page installer wizard."""

    def __init__(self, env: backend.InstallEnv, sddm_login: bool = False, parent=None):
        super().__init__(parent)
        self.env = env
        self._initial_sddm_login = bool(sddm_login)
        self.plan: list[backend.PlanStep] = []
        self.worker: _PlanWorker | None = None
        self.rollback_worker: _RollbackWorker | None = None
        self.packages_worker: _PackagesWorker | None = None
        self.last_backup_id = ""
        self.last_result: backend.ExecutionResult | None = None
        self.busy = False
        self._rollback_allowed = False

        self.setWindowTitle("end4-pC installer")
        self.resize(1000, 700)
        self.stack = QStackedWidget()
        self.setCentralWidget(self.stack)
        self.stack.addWidget(self._build_preflight_page())
        self.stack.addWidget(self._build_options_page())
        self.stack.addWidget(self._build_progress_page())
        self.stack.addWidget(self._build_summary_page())
        self.goto_page(PAGE_PREFLIGHT)
        self.refresh_preflight()
        self.refresh_plan()

    # -- construction -----------------------------------------------------

    def _title(self, text: str) -> QLabel:
        label = QLabel(text)
        font = label.font()
        font.setPointSize(max(font.pointSize() + 6, 15))
        font.setBold(True)
        label.setFont(font)
        label.setWordWrap(True)
        return label

    def _table(self, headers: list[str]) -> QTableWidget:
        table = QTableWidget(0, len(headers))
        table.setHorizontalHeaderLabels(headers)
        table.verticalHeader().setVisible(False)
        table.setEditTriggers(QAbstractItemView.EditTrigger.NoEditTriggers)
        table.setSelectionBehavior(QAbstractItemView.SelectionBehavior.SelectRows)
        table.setWordWrap(False)
        header = table.horizontalHeader()
        for column in range(len(headers) - 1):
            header.setSectionResizeMode(column, QHeaderView.ResizeMode.ResizeToContents)
        header.setSectionResizeMode(len(headers) - 1, QHeaderView.ResizeMode.Stretch)
        return table

    def _build_preflight_page(self) -> QWidget:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.addWidget(self._title("1 · Dependency check"))
        self.preflight_summary = QLabel("Checking the host…")
        self.preflight_summary.setWordWrap(True)
        layout.addWidget(self.preflight_summary)
        self.preflight_table = self._table(["Tool", "Kind", "Status", "Path"])
        layout.addWidget(self.preflight_table, 1)
        self.preflight_issues = QLabel("")
        self.preflight_issues.setWordWrap(True)
        layout.addWidget(self.preflight_issues)
        self.packages_label = QLabel("")
        self.packages_label.setWordWrap(True)
        layout.addWidget(self.packages_label)
        self.packages_button = QPushButton("Install missing Arch packages…")
        self.packages_button.setToolTip(
            "Installs the fixed missing-package list with pacman through the "
            "system authentication dialog. The installer never asks for your password."
        )
        self.packages_button.clicked.connect(self._install_packages)
        self.packages_button.setVisible(False)
        layout.addWidget(self.packages_button)
        buttons = QHBoxLayout()
        buttons.addStretch(1)
        self.preflight_refresh = QPushButton("Re-check")
        self.preflight_refresh.clicked.connect(self.refresh_preflight)
        buttons.addWidget(self.preflight_refresh)
        self.continue_button = QPushButton("Continue →")
        self.continue_button.setDefault(True)
        self.continue_button.clicked.connect(self._continue_to_options)
        buttons.addWidget(self.continue_button)
        layout.addLayout(buttons)
        return page

    def _build_options_page(self) -> QWidget:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.addWidget(self._title("2 · Options and dry-run plan"))

        mode_box = QGroupBox("Action")
        mode_layout = QVBoxLayout(mode_box)
        self.mode_group = QButtonGroup(self)
        self.install_radio = QRadioButton("Install (activate now and on every Plasma login)")
        self.repair_radio = QRadioButton("Repair (rewrite every step)")
        self.uninstall_radio = QRadioButton("Uninstall (restore Plasma and remove installed artifacts)")
        for index, radio in enumerate((self.install_radio, self.repair_radio, self.uninstall_radio)):
            self.mode_group.addButton(radio, index)
            mode_layout.addWidget(radio)
        self.install_radio.setChecked(True)
        self.mode_group.buttonToggled.connect(self._on_mode_changed)
        layout.addWidget(mode_box)

        options_box = QGroupBox("Options")
        options_layout = QVBoxLayout(options_box)
        self.rust_check = QCheckBox("Use the Rust bridge (release binary when available)")
        self.rust_check.setChecked(True)
        self.rust_check.toggled.connect(self.refresh_plan)
        options_layout.addWidget(self.rust_check)
        self.sddm_check = QCheckBox(SDDM_LOGIN_QUESTION)
        # Safe default: No, unless the caller passed --sddm-login explicitly.
        self.sddm_check.setChecked(self._initial_sddm_login)
        self.sddm_check.toggled.connect(self.refresh_plan)
        options_layout.addWidget(self.sddm_check)
        self.sddm_risk_label = QLabel(SDDM_LOGIN_RISK)
        self.sddm_risk_label.setWordWrap(True)
        options_layout.addWidget(self.sddm_risk_label)
        self.behavior_label = QLabel(
            "Install replaces plasmashell immediately in this Plasma session and adds an "
            "autostart entry so end4-pC returns on every normal Plasma login. Uninstall stops "
            "end4-pC, restarts plasmashell and restores the files this installer replaced."
        )
        self.behavior_label.setWordWrap(True)
        options_layout.addWidget(self.behavior_label)
        layout.addWidget(options_box)

        self.plan_summary = QLabel("")
        self.plan_summary.setWordWrap(True)
        layout.addWidget(self.plan_summary)
        self.plan_table = self._table(["#", "Action", "Target"])
        layout.addWidget(self.plan_table, 1)

        hint = QLabel("This is a dry run: nothing has been written yet.")
        hint.setEnabled(False)
        layout.addWidget(hint)

        buttons = QHBoxLayout()
        self.options_back = QPushButton("← Back")
        self.options_back.clicked.connect(lambda: self.goto_page(PAGE_PREFLIGHT))
        buttons.addWidget(self.options_back)
        buttons.addStretch(1)
        self.preview_button = QPushButton("Refresh plan")
        self.preview_button.clicked.connect(self.refresh_plan)
        buttons.addWidget(self.preview_button)
        self.start_button = QPushButton("Start")
        self.start_button.setDefault(True)
        self.start_button.clicked.connect(self.start)
        buttons.addWidget(self.start_button)
        layout.addLayout(buttons)
        return page

    def _build_progress_page(self) -> QWidget:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.addWidget(self._title("3 · Applying changes"))
        self.progress_status = QLabel("Waiting…")
        self.progress_status.setWordWrap(True)
        layout.addWidget(self.progress_status)
        self.progress_bar = QProgressBar()
        self.progress_bar.setRange(0, 100)
        self.progress_bar.setValue(0)
        layout.addWidget(self.progress_bar)
        self.log_view = QPlainTextEdit()
        self.log_view.setReadOnly(True)
        self.log_view.setMaximumBlockCount(5000)
        font = QFont("monospace")
        font.setStyleHint(QFont.StyleHint.Monospace)
        self.log_view.setFont(font)
        layout.addWidget(self.log_view, 1)
        return page

    def _build_summary_page(self) -> QWidget:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.addWidget(self._title("4 · Summary"))
        self.summary_label = QLabel("Nothing has been done yet.")
        self.summary_label.setWordWrap(True)
        self.summary_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        layout.addWidget(self.summary_label, 1)
        self.backup_label = QLabel("")
        self.backup_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        layout.addWidget(self.backup_label)
        self.rollback_status = QLabel("")
        self.rollback_status.setWordWrap(True)
        layout.addWidget(self.rollback_status)
        buttons = QHBoxLayout()
        self.rollback_button = QPushButton("Rollback this transaction")
        self.rollback_button.setEnabled(False)
        self.rollback_button.clicked.connect(self.rollback_last)
        buttons.addWidget(self.rollback_button)
        buttons.addStretch(1)
        self.summary_back = QPushButton("← Back to options")
        self.summary_back.clicked.connect(lambda: self.goto_page(PAGE_OPTIONS))
        buttons.addWidget(self.summary_back)
        close = QPushButton("Close")
        close.clicked.connect(self.close)
        buttons.addWidget(close)
        layout.addLayout(buttons)
        return page

    # -- helpers ----------------------------------------------------------

    def goto_page(self, index: int) -> None:
        self.stack.setCurrentIndex(index)

    def mode(self) -> str:
        return _PLAN_MODES.get(self.mode_group.checkedId(), "install")

    def _on_mode_changed(self, _button, checked: bool) -> None:
        if not checked or not hasattr(self, "plan_table"):
            return
        uninstall = self.mode() == "uninstall"
        self.rust_check.setEnabled(not uninstall)
        # Uninstall always restores the recorded display manager; the swap
        # question only applies to install/repair.
        self.sddm_check.setEnabled(not uninstall)
        self.refresh_plan()

    def _continue_to_options(self) -> None:
        if self.mode() != "uninstall" and not self._preflight_ok():
            report = getattr(self, "_preflight_result", None)
            packages = ", ".join(report.missing_packages) if report else ""
            answer = QMessageBox.warning(
                self,
                "Missing dependencies",
                "Required tools are missing, so the end4-pC takeover cannot start yet.\n\n"
                + (
                    f"Missing Arch packages: {packages}. Use “Install missing Arch packages…” "
                    "on this page (system authentication dialog), then continue.\n\n"
                    if packages
                    else "This installer supports Arch Linux and Arch-based derivatives (ID=arch or arch in ID_LIKE, with pacman) only.\n\n"
                )
                + "Continue anyway? Only the Uninstall option will be available; "
                "install and repair stay blocked until preflight passes.",
                QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
                QMessageBox.StandardButton.No,
            )
            if answer != QMessageBox.StandardButton.Yes:
                return
        self.refresh_plan()
        self.goto_page(PAGE_OPTIONS)

    def _install_packages(self) -> None:
        if self.busy:
            return
        report = self.refresh_preflight()
        if not report.missing_packages:
            return
        self._set_busy(True)
        self.packages_button.setEnabled(False)
        self.continue_button.setEnabled(False)
        self.preflight_refresh.setEnabled(False)
        self.packages_label.setText(
            "Waiting for the system authentication dialog… pacman runs as root via pkexec. "
            "Cancelling the dialog aborts safely: nothing has been installed by end4-pC yet."
        )
        self.packages_worker = _PackagesWorker(self.env, parent=self)
        self.packages_worker.progress.connect(self._on_packages_progress)
        self.packages_worker.succeeded.connect(self._on_packages_success)
        self.packages_worker.failed.connect(self._on_packages_failure)
        self.packages_worker.finished.connect(self._on_packages_finished)
        self.packages_worker.start()

    def _on_packages_progress(self, message: str) -> None:
        self.packages_label.setText(message)

    def _on_packages_success(self, result: backend.PackageInstallResult) -> None:
        report = self.refresh_preflight()
        self.refresh_plan()
        if report.ok:
            self.packages_label.setText(
                "Arch packages installed: " + ", ".join(result.packages) + ". Dependency check passed."
            )
        else:
            detail = ", ".join(report.missing_required) or "unsupported distribution"
            self.packages_label.setText(
                "Packages installed, but the dependency check still blocks: " + detail + "."
            )

    def _on_packages_failure(self, exc: BaseException) -> None:
        if isinstance(exc, backend.PackageInstallCancelled):
            QMessageBox.warning(
                self,
                "Package installation cancelled",
                "The system authentication dialog was cancelled or denied.\n\n"
                "No packages were installed and the end4-pC takeover has not started. "
                "You can retry from this page.",
            )
        else:
            QMessageBox.critical(
                self,
                "Package installation failed",
                f"{type(exc).__name__}: {exc}\n\nNothing was taken over; fix the problem and retry.",
            )
        self.refresh_preflight()

    def _on_packages_finished(self) -> None:
        self._set_busy(False)
        self.continue_button.setEnabled(True)
        self.preflight_refresh.setEnabled(True)
        report = getattr(self, "_preflight_result", None)
        self.packages_button.setEnabled(bool(report and report.missing_packages))

    def _preflight_ok(self) -> bool:
        return getattr(self, "_preflight_result", None) is not None and self._preflight_result.ok

    def refresh_preflight(self) -> backend.PreflightResult:
        report = backend.preflight(self.env)
        self._preflight_result = report
        self.preflight_table.setRowCount(len(report.tools))
        for row, check in enumerate(report.tools):
            kind = "required" if check.required else "optional"
            status = "found" if check.found else "MISSING"
            for column, text in enumerate((check.name, kind, status, check.path)):
                self.preflight_table.setItem(row, column, QTableWidgetItem(text))
            if not check.found and check.required:
                self.preflight_table.item(row, 2).setToolTip("Required tool not found on PATH")
        state = "ready to install" if report.ok else "blocked: " + ", ".join(report.missing_required)
        installed = "installed" if report.installed else "not installed"
        self.preflight_summary.setText(
            f"Host {state}. Current state: {installed}."
            + f" Display manager: {report.display_manager or 'unknown'};"
            + f" SDDM swap {'possible' if report.sddm_swap_possible else 'not possible'};"
            + f" end4-plasma theme {'found' if report.sddm_theme_exists else 'missing'}."
            + (f" Latest backup: {report.latest_backup}." if report.latest_backup else "")
        )
        self.preflight_issues.setText("\n".join(report.issues))
        if report.missing_packages:
            self.packages_label.setText(
                "Missing Arch packages: "
                + ", ".join(report.missing_packages)
                + ". Installing them uses the system authentication dialog; "
                "cancelling it aborts before the end4-pC takeover starts."
            )
        elif not report.arch:
            self.packages_label.setText(
                "Unsupported distribution: the transactional installer supports Arch Linux and Arch-based derivatives (ID=arch or arch in ID_LIKE, with a real pacman) only."
            )
        else:
            self.packages_label.setText("")
        self.packages_button.setVisible(bool(report.missing_packages))
        self.packages_button.setEnabled(bool(report.missing_packages) and not self.busy)
        return report

    def refresh_plan(self) -> list[backend.PlanStep]:
        try:
            if self.mode() == "uninstall":
                self.plan = backend.plan_uninstall(self.env)
            else:
                self.plan = backend.build_plan(
                    self.env,
                    mode=self.mode(),
                    build_rust=self.rust_check.isChecked(),
                    sddm_login=self.sddm_check.isChecked(),
                )
            error = ""
        except backend.InstallerError as exc:
            self.plan = []
            error = str(exc)
        self.plan_table.setRowCount(len(self.plan))
        for row, step in enumerate(self.plan):
            target = step.target or (" ".join(step.argv) if step.argv else "—")
            for column, text in enumerate((f"{row + 1:02d}", f"{step.kind}: {step.description}", target)):
                self.plan_table.setItem(row, column, QTableWidgetItem(text))
        if error:
            self.plan_summary.setText(f"Cannot build a plan: {error}")
            self.start_button.setEnabled(False)
        else:
            verb = "will be removed" if self.mode() == "uninstall" else "will be applied"
            self.plan_summary.setText(f"{len(self.plan)} step(s) {verb}. Dry run: nothing written.")
            self.start_button.setEnabled((not self.busy) and bool(self.plan))
        return self.plan

    # -- execution --------------------------------------------------------

    def _set_busy(self, busy: bool) -> None:
        self.busy = busy
        self.start_button.setEnabled((not busy) and bool(self.plan))
        self.rollback_button.setEnabled((not busy) and self._rollback_allowed)
        self.summary_back.setEnabled(not busy)
        self.options_back.setEnabled(not busy)
        self.preview_button.setEnabled(not busy)

    def _on_worker_finished(self) -> None:
        self._set_busy(False)

    def start(self) -> None:
        if self.busy:
            return
        if self.mode() != "uninstall":
            # Hard gate before any takeover step: re-run preflight so a
            # cancelled/failed package install can never slip through.
            report = self.refresh_preflight()
            if not report.ok:
                detail = ", ".join(report.missing_packages) or ", ".join(report.missing_required)
                QMessageBox.warning(
                    self,
                    "Missing dependencies",
                    "Cannot start: preflight is blocked"
                    + (f" ({detail})" if detail else "")
                    + ". Install the missing Arch packages from the dependency check page first.",
                )
                self.goto_page(PAGE_PREFLIGHT)
                return
            if self.sddm_check.isChecked():
                info = backend.display_manager_info(self.env)
                reasons = list(info.reasons)
                if not backend.sddm_theme_exists(self.env):
                    reasons.append(f"bundled SDDM theme is missing at {self.env.sddm_theme_source_path}")
                if reasons:
                    QMessageBox.warning(
                        self,
                        "SDDM login swap refused",
                        "Cannot start: " + "; ".join(reasons) + ".\n\n" + SDDM_LOGIN_RISK,
                    )
                    return
        if not self.plan:
            QMessageBox.information(self, "Nothing to do", "The current plan is empty.")
            return
        self.log_view.clear()
        self.progress_bar.setValue(0)
        self.progress_status.setText(f"Applying {len(self.plan)} step(s)…")
        self.summary_label.setText("…")
        self.backup_label.setText("")
        self.rollback_status.setText("")
        self._rollback_allowed = False
        self.last_result = None
        self.last_backup_id = ""
        self.goto_page(PAGE_PROGRESS)
        self._set_busy(True)
        self.worker = _PlanWorker(
            self.env,
            mode=self.mode(),
            build_rust=self.rust_check.isChecked(),
            sddm_login=self.sddm_check.isChecked() and self.mode() != "uninstall",
            parent=self,
        )
        self.worker.progress.connect(self._on_progress)
        self.worker.succeeded.connect(self._on_success)
        self.worker.failed.connect(self._on_failure)
        self.worker.finished.connect(self._on_worker_finished)
        self.worker.start()

    def _on_progress(self, update: backend.ProgressUpdate) -> None:
        self.progress_bar.setValue(update.percent)
        self.progress_status.setText(update.message)
        self.log_view.appendPlainText(f"{update.percent:3d}%  {update.message}")

    def _on_success(self, result: backend.ExecutionResult) -> None:
        self.last_result = result
        self.last_backup_id = result.backup_id
        self.progress_bar.setValue(100)
        summary = self.mode()
        if not result.ok:
            self.summary_label.setText(
                f"{summary.capitalize()} did not complete. The installer reported problems; "
                "review the details below before continuing."
            )
            self.rollback_status.setText("\n".join(result.log[-20:]) or "no further detail")
            self.backup_label.setText(
                f"Backup id: {result.backup_id}\nManifest: {result.manifest_path}" if result.backup_id else ""
            )
            self._rollback_allowed = bool(result.backup_id)
        else:
            self.summary_label.setText(
                f"{summary.capitalize()} completed: {result.executed} step(s) applied, "
                f"{result.unchanged} already up to date, {result.skipped} skipped."
            )
            self.backup_label.setText(f"Backup id: {result.backup_id}\nManifest: {result.manifest_path}")
            self._rollback_allowed = bool(result.backup_id)
            self.rollback_status.setText("Rollback restores the previous files from the manifest above.")
        self.goto_page(PAGE_SUMMARY)
        self._set_busy(False)

    def _on_failure(self, exc: BaseException) -> None:
        self.last_result = None
        self.last_backup_id = ""
        self._rollback_allowed = False
        if isinstance(exc, backend.ExecutionError):
            self.last_backup_id = exc.backup_id
            self.backup_label.setText(f"Failed backup id: {exc.backup_id}")
            rollback = exc.rollback
            details = list(rollback.errors) + [d for d in rollback.details if d.startswith("conflict")]
            self.summary_label.setText(
                f"Install failed at {exc.step.step_id}: {exc.step.description}\n"
                f"{type(exc.cause).__name__}: {exc.cause}\n\n"
                f"Automatic rollback: {'succeeded' if rollback.ok else 'INCOMPLETE'} "
                f"({rollback.restored} restored, {rollback.removed} removed, {rollback.kept} kept)."
            )
            self.rollback_status.setText("\n".join(details))
            self._rollback_allowed = not rollback.ok and bool(exc.backup_id)
        else:
            detail = getattr(exc, "_end4_traceback", f"{type(exc).__name__}: {exc}")
            self.summary_label.setText(f"The installer stopped before changing anything.\n\n{detail}")
            self.rollback_status.setText("")
            self._rollback_allowed = False
        self.goto_page(PAGE_SUMMARY)
        self._set_busy(False)

    def rollback_last(self) -> None:
        if not self.last_backup_id or self.busy:
            return
        self._rollback_allowed = False
        self._set_busy(True)
        self.rollback_status.setText("Rolling back…")
        self.rollback_worker = _RollbackWorker(self.env, self.last_backup_id, parent=self)
        self.rollback_worker.succeeded.connect(self._on_rollback_success)
        self.rollback_worker.failed.connect(self._on_rollback_failure)
        self.rollback_worker.finished.connect(self._on_worker_finished)
        self.rollback_worker.start()

    def _on_rollback_success(self, result: backend.RollbackResult) -> None:
        self.rollback_status.setText(
            f"Rollback {'complete' if result.ok else 'incomplete'}: {result.restored} restored, "
            f"{result.removed} removed, {result.kept} kept."
            + ("\n" + "\n".join(result.errors) if result.errors else "")
        )
        if result.ok:
            self.summary_label.setText("Transaction reverted. The previous installation state is restored.")
        else:
            self.summary_label.setText(
                "Rollback is incomplete; the recorded progress was saved so a retry is safe. "
                "Resolve the errors below and roll back again."
            )
        self._rollback_allowed = not result.ok and bool(self.last_backup_id)
        self._set_busy(False)

    def _on_rollback_failure(self, exc: BaseException) -> None:
        self.rollback_status.setText(f"Rollback failed: {type(exc).__name__}: {exc}")
        self._rollback_allowed = bool(self.last_backup_id)
        self._set_busy(False)

    # -- window lifecycle -------------------------------------------------

    def closeEvent(self, event) -> None:  # noqa: N802 - Qt override
        if self.busy:
            QMessageBox.warning(self, "Still running", "Wait for the current operation to finish.")
            event.ignore()
            return
        event.accept()

    # -- virtual-monitor self check ---------------------------------------

    def schedule_smoke_test(self) -> bool:
        path = os.environ.get("END4_INSTALLER_SMOKE_FILE", "")
        if not path:
            return False
        QTimer.singleShot(400, self._smoke)
        return True

    def _smoke(self) -> None:
        path = os.environ["END4_INSTALLER_SMOKE_FILE"]
        payload: dict = {"ok": False, "pages": [], "plan_steps": 0, "preflight_ok": False}
        try:
            self.refresh_preflight()
            self.goto_page(PAGE_PREFLIGHT)
            QApplication.processEvents()
            payload["pages"].append("preflight")
            payload["preflight_ok"] = self._preflight_ok()
            payload["preflight_tools"] = self.preflight_table.rowCount()
            _report = getattr(self, "_preflight_result", None)
            payload["arch"] = bool(_report and _report.arch)
            payload["missing_packages"] = list(_report.missing_packages) if _report else []
            payload["packages_button_visible"] = self.packages_button.isVisible()
            self.goto_page(PAGE_OPTIONS)
            self.refresh_plan()
            payload["pages"].append("options")
            payload["plan_steps"] = self.plan_table.rowCount()
            payload["mode"] = self.mode()
            self.goto_page(PAGE_PROGRESS)
            payload["pages"].append("progress")
            self.goto_page(PAGE_SUMMARY)
            payload["pages"].append("summary")
            self.repaint()
            QApplication.processEvents()
            payload["visible"] = self.isVisible()
            payload["ok"] = payload["plan_steps"] > 0 and self.stack.count() == 4
            payload["window"] = [self.width(), self.height()]
        except BaseException:  # noqa: BLE001 - the report must survive any failure
            payload["traceback"] = traceback.format_exc()
        try:
            with open(path, "w", encoding="utf-8") as handle:
                json.dump(payload, handle, indent=2, sort_keys=True)
                handle.write("\n")
        finally:
            QTimer.singleShot(150, QApplication.instance().quit)


def launch(env: backend.InstallEnv, sddm_login: bool = False) -> int:
    """Create the application and run the wizard until the user closes it."""

    app = QApplication.instance() or QApplication(sys.argv[:1])
    app.setApplicationName("end4-installer")
    app.setApplicationDisplayName("end4-pC installer")
    window = InstallerWindow(env, sddm_login=sddm_login)
    window.show()
    window.schedule_smoke_test()
    return app.exec()
