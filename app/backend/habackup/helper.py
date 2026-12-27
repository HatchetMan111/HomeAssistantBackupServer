"""Client für den Root-Helferdienst (Unix-Socket /run/habackup/ctl.sock)."""
from __future__ import annotations

import json
import os
import socket
from typing import Any

DEFAULT_SOCKET_PATH = "/run/habackup/ctl.sock"
MAX_RESPONSE_BYTES = 1_000_000


class HelperError(Exception):
    """Der Helferdienst hat die Aktion abgelehnt oder ist fehlgeschlagen."""


class HelperUnavailable(HelperError):
    """Der Helferdienst ist nicht erreichbar (Socket fehlt / Verbindung fehlgeschlagen)."""


def call_helper(
    action: str,
    payload: dict[str, Any] | None = None,
    *,
    socket_path: str | None = None,
    timeout: float = 75.0,
) -> dict[str, Any]:
    path = socket_path or os.environ.get("HABACKUP_CTL_SOCKET", DEFAULT_SOCKET_PATH)
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    try:
        sock.connect(path)
    except OSError as exc:
        sock.close()
        raise HelperUnavailable(
            "Der Einstellungsdienst (habackup-ctl) ist nicht erreichbar. Bitte im Container prüfen: "
            "systemctl status habackup-ctl"
        ) from exc
    try:
        request = json.dumps({"action": action, "payload": payload or {}}, ensure_ascii=False) + "\n"
        sock.sendall(request.encode("utf-8"))
        chunks: list[bytes] = []
        total = 0
        buffer = b""
        while b"\n" not in buffer:
            chunk = sock.recv(4096)
            if not chunk:
                break
            buffer += chunk
            total += len(chunk)
            if total > MAX_RESPONSE_BYTES:
                raise HelperError("Antwort des Helferdienstes ist zu groß.")
        if not buffer:
            raise HelperError("Leere Antwort vom Helferdienst.")
        raw = buffer.split(b"\n", 1)[0]
    except OSError as exc:
        raise HelperUnavailable(f"Verbindung zum Helferdienst fehlgeschlagen: {exc}") from exc
    finally:
        sock.close()

    try:
        response = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise HelperError("Ungültige Antwort vom Helferdienst.") from exc
    if not isinstance(response, dict):
        raise HelperError("Ungültige Antwort vom Helferdienst.")
    if not response.get("ok"):
        raise HelperError(str(response.get("error") or "Änderung fehlgeschlagen."))
    return response
