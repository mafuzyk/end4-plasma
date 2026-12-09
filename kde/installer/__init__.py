"""Transactional installer for the end4-pC KDE port.

Public surface:

* :func:`kde.installer.backend.build_plan` / ``execute_plan`` / ``preflight``
* :func:`kde.installer.cli.main` (``kde/bin/end4-installer``)
* :func:`kde.installer.gui.launch` (PyQt6 wizard)
"""

from . import backend

__all__ = ["backend"]
