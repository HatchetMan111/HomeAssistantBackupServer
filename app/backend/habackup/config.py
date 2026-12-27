"""Laufzeitkonfiguration – wird über Umgebungsvariablen (systemd EnvironmentFile) gesetzt."""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping

from . import VERSION

DEFAULT_FRONTEND_DIST = "/opt/habackup/app/frontend/dist"


def _int(value: str | None, default: int) -> int:
    try:
        parsed = int(str(value).strip())
    except (TypeError, ValueError):
        return default
    return parsed


def _float(value: str | None, default: float) -> float:
    try:
        parsed = float(str(value).strip())
    except (TypeError, ValueError):
        return default
    return parsed


@dataclass(frozen=True)
class Settings:
    port: int = 8080
    data_dir: Path = Path("/srv/ha-backup")
    share_name: str = "habackup"
    smb_user: str = "habackup"
    allow: str = ""
    auth_user: str = "admin"
    auth_password_hash: str = ""
    frontend_dist: Path = Path(DEFAULT_FRONTEND_DIST)
    server_ip: str = ""
    warn_hours: float = 36.0
    error_hours: float = 168.0
    max_backups: int = 200
    app_version: str = VERSION


def _unquote(value: str | None) -> str:
    text = str(value or "")
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        return text[1:-1]
    return text


def load_settings(env: Mapping[str, str] | None = None) -> Settings:
    """Liest die Einstellungen aus der Umgebung (oder einem übergebenen Mapping)."""
    source = os.environ if env is None else env
    warn_hours = max(1.0, _float(source.get("HB_WARN_HOURS"), 36.0))
    error_hours = max(warn_hours, _float(source.get("HB_ERROR_HOURS"), 168.0))
    max_backups = _int(source.get("HB_MAX_BACKUPS"), 200)
    if max_backups < 1:
        max_backups = 200
    return Settings(
        port=max(1, min(65535, _int(source.get("HB_PORT"), 8080))),
        data_dir=Path(_unquote(source.get("HB_DATA_DIR", "/srv/ha-backup")) or "/srv/ha-backup"),
        share_name=_unquote(source.get("HB_SHARE_NAME", "habackup")) or "habackup",
        smb_user=_unquote(source.get("HB_SMB_USER", "habackup")) or "habackup",
        allow=_unquote(source.get("HB_ALLOW", "")),
        auth_user=_unquote(source.get("HB_AUTH_USER", "admin")) or "admin",
        auth_password_hash=_unquote(source.get("HB_AUTH_PASSWORD_HASH", "")),
        frontend_dist=Path(_unquote(source.get("HB_FRONTEND_DIST", DEFAULT_FRONTEND_DIST)) or DEFAULT_FRONTEND_DIST),
        server_ip=_unquote(source.get("HB_SERVER_IP", "")),
        warn_hours=warn_hours,
        error_hours=error_hours,
        max_backups=max_backups,
        app_version=VERSION,
    )
