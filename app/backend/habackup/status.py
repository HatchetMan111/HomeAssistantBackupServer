"""Status-Erfassung für das HA-Backup-Server-Dashboard (nur lesend)."""
from __future__ import annotations

import os
import shutil
import socket
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .config import Settings

SMB_SERVICE = "smbd"


def _iso_utc(ts: float) -> str:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat().replace("+00:00", "Z")


def _looks_like_ipv4(value: str) -> bool:
    parts = value.split(".")
    if len(parts) != 4:
        return False
    for part in parts:
        if not part.isdigit():
            return False
        if not 0 <= int(part) <= 255:
            return False
    return True


def detect_server_ip() -> str:
    """Ermittelt die erste nicht-Loopback-IPv4 des Containers."""
    try:
        result = subprocess.run(
            ["hostname", "-I"], capture_output=True, text=True, timeout=2, check=False
        )
        for token in result.stdout.split():
            if _looks_like_ipv4(token) and not token.startswith("127."):
                return token
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        returns = socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)
        for item in returns:
            ip = item[4][0]
            if _looks_like_ipv4(ip) and not ip.startswith("127."):
                return ip
    except OSError:
        pass
    return ""


def get_samba_state(service: str = SMB_SERVICE) -> str:
    """Fragt systemd nach dem Zustand von smbd (active/inactive/failed/unknown)."""
    try:
        result = subprocess.run(
            ["systemctl", "is-active", service],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return "unknown"
    state = (result.stdout or "").strip().splitlines()
    if state:
        return state[0].strip() or "unknown"
    return "unknown"


def list_backups(data_dir: Path) -> list[dict[str, Any]]:
    """Listet alle regulären, nicht versteckten Dateien im Share (neueste zuerst)."""
    try:
        entries = list(os.scandir(data_dir))
    except (FileNotFoundError, NotADirectoryError, PermissionError):
        return []
    items: list[dict[str, Any]] = []
    for entry in entries:
        if entry.name.startswith("."):
            continue
        try:
            if not entry.is_file(follow_symlinks=False):
                continue
            stat = entry.stat(follow_symlinks=False)
        except OSError:
            continue
        items.append(
            {
                "name": entry.name,
                "size_bytes": stat.st_size,
                "modified_at": _iso_utc(stat.st_mtime),
                "modified_ts": stat.st_mtime,
            }
        )
    items.sort(key=lambda item: (-item["modified_ts"], item["name"].lower()))
    return items


def disk_usage_for(data_dir: Path) -> dict[str, Any]:
    try:
        usage = shutil.disk_usage(str(data_dir))
    except OSError:
        return {
            "exists": False,
            "total_bytes": 0,
            "used_bytes": 0,
            "free_bytes": 0,
            "percent_used": 0.0,
            "percent_free": 0.0,
        }
    total = int(usage.total)
    used = int(usage.used)
    free = int(usage.free)
    percent_used = round((used / total) * 100, 1) if total > 0 else 0.0
    return {
        "exists": True,
        "total_bytes": total,
        "used_bytes": used,
        "free_bytes": free,
        "percent_used": percent_used,
        "percent_free": round(max(0.0, 100.0 - percent_used), 1),
    }


def build_health(backups: list[dict[str, Any]], now_ts: float, warn_hours: float, error_hours: float) -> dict[str, Any]:
    if not backups:
        return {
            "state": "empty",
            "label": "Noch kein Backup",
            "latest_age_hours": None,
            "message": "Es liegt noch kein Backup auf dem Share. In Home Assistant als Backup-Ziel einrichten und ein Backup starten.",
        }
    newest = backups[0]
    age_seconds = max(0, int(now_ts - newest["modified_ts"]))
    age_hours = round(age_seconds / 3600.0, 1)
    if age_hours <= warn_hours:
        return {
            "state": "ok",
            "label": "Aktuell",
            "latest_age_hours": age_hours,
            "message": f"Das letzte Backup ({newest['name']}) ist {age_hours} Stunden alt.",
        }
    if age_hours <= error_hours:
        return {
            "state": "warn",
            "label": "Backup wird älter",
            "latest_age_hours": age_hours,
            "message": f"Das letzte Backup ist {age_hours} Stunden alt – bitte Zeitplan und Ziel in Home Assistant prüfen.",
        }
    return {
        "state": "error",
        "label": "Backup veraltet",
        "latest_age_hours": age_hours,
        "message": f"Das letzte Backup ist {age_hours} Stunden alt. Zeitplan und Backup-Ziel in Home Assistant prüfen!",
    }


def build_status(
    settings: Settings,
    *,
    now_ts: float | None = None,
    samba_state: str | None = None,
    disk: dict[str, Any] | None = None,
    server_ip: str | None = None,
) -> dict[str, Any]:
    """Sammelt alles, was das Dashboard anzeigt. Keine Schreibzugriffe, keine Pfadeingaben."""
    now = float(now_ts) if now_ts is not None else datetime.now(tz=timezone.utc).timestamp()
    smb = (samba_state if samba_state is not None else get_samba_state()).strip() or "unknown"
    ip = server_ip if server_ip is not None else (settings.server_ip or detect_server_ip())
    usage = disk if disk is not None else disk_usage_for(settings.data_dir)

    raw_backups = list_backups(settings.data_dir)
    count = len(raw_backups)
    total_bytes = sum(item["size_bytes"] for item in raw_backups)
    health = build_health(raw_backups, now, settings.warn_hours, settings.error_hours)

    items: list[dict[str, Any]] = []
    for item in raw_backups[: settings.max_backups]:
        age_seconds = max(0, int(now - item["modified_ts"]))
        items.append(
            {
                "name": item["name"],
                "size_bytes": item["size_bytes"],
                "modified_at": item["modified_at"],
                "age_seconds": age_seconds,
            }
        )
    newest_public = items[0] if items else None
    share_unc = f"\\\\{ip or '<CT-IP>'}\\{settings.share_name}"

    return {
        "app": "habackup",
        "version": settings.app_version,
        "generated_at": _iso_utc(now),
        "hostname": socket.gethostname(),
        "server_ip": ip,
        "share": {
            "name": settings.share_name,
            "smb_user": settings.smb_user,
            "path": str(settings.data_dir),
            "unc": share_unc,
        },
        "samba": {
            "service": SMB_SERVICE,
            "state": smb,
            "active": smb == "active",
        },
        "storage": usage,
        "backups": {
            "count": count,
            "total_bytes": total_bytes,
            "newest": newest_public,
            "items": items,
        },
        "health": health,
        "thresholds": {
            "warn_hours": settings.warn_hours,
            "error_hours": settings.error_hours,
        },
    }
