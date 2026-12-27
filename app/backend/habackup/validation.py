"""Eingabevalidierung für die Einstellungs-API (Spiegel der Helfer-Regeln)."""
from __future__ import annotations

import math
import re

SHARE_RE = re.compile(r"^[A-Za-z0-9._-]{1,40}$")
SMB_USER_RE = re.compile(r"^[a-z_][a-z0-9_-]{0,30}$")
AUTH_USER_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
SECRET_RE = re.compile(r"^[A-Za-z0-9._@+=:,/\-]{4,128}$")
IPV4_RE = re.compile(r"^(?:[0-9]{1,3}\.){3}[0-9]{1,3}$")
IPV4_CIDR_RE = re.compile(r"^(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?:/[0-9]{1,2})?$")
RESERVED_USERS = {"root"}


class ValidationError(ValueError):
    """Eingabe ungültig – wird als HTTP 400 mit verständlicher Meldung ausgegeben."""


def validate_share(value: str) -> str:
    if not isinstance(value, str) or not SHARE_RE.fullmatch(value):
        raise ValidationError("Ungültiger Share-Name (a–z, A–Z, 0–9, . _ -, max. 40 Zeichen).")
    return value


def validate_smb_user(value: str) -> str:
    if not isinstance(value, str) or not SMB_USER_RE.fullmatch(value) or value in RESERVED_USERS:
        raise ValidationError("Ungültiger SMB-Benutzer (a–z, 0–9, _ -, klein, max. 31 Zeichen, nicht root).")
    return value


def validate_auth_user(value: str) -> str:
    if not isinstance(value, str) or not AUTH_USER_RE.fullmatch(value):
        raise ValidationError("Ungültiger Dashboard-Benutzer (a–z, A–Z, 0–9, . _ -, max. 64 Zeichen).")
    return value


def validate_secret(value: str, label: str = "Passwort") -> str:
    if not isinstance(value, str) or len(value) < 4 or len(value) > 128 or not SECRET_RE.fullmatch(value):
        raise ValidationError(
            f"{label}: 4–128 Zeichen aus a–z, A–Z, 0–9 und . _ @ + = : , / - (keine Leerzeichen, Prozent- oder Anführungszeichen)."
        )
    return value


def _valid_ipv4(value: str) -> bool:
    if not IPV4_RE.fullmatch(value):
        return False
    return all(0 <= int(part) <= 255 for part in value.split("."))


def _valid_ipv4_or_cidr(value: str) -> bool:
    if not IPV4_CIDR_RE.fullmatch(value):
        return False
    ip, _, prefix = value.partition("/")
    if not _valid_ipv4(ip):
        return False
    if prefix and (not prefix.isdigit() or int(prefix) > 32):
        return False
    return True


def normalize_allow(raw: str) -> str:
    if not isinstance(raw, str):
        raise ValidationError("Allowlist muss eine IP/CIDR-Liste sein.")
    tokens = [token for token in re.split(r"[\s,;]+", raw.strip()) if token]
    if not tokens:
        raise ValidationError("Bitte mindestens eine erlaubte HA-IP oder ein Subnetz angeben.")
    if len(tokens) > 32:
        raise ValidationError("Zu viele Einträge in der Allowlist (max. 32).")
    out: list[str] = []
    for token in tokens:
        if not _valid_ipv4_or_cidr(token):
            raise ValidationError(f"Ungültige IP/CIDR: {token} (Beispiel: 192.168.1.20 oder 192.168.1.0/24).")
        if token not in out:
            out.append(token)
    if "127.0.0.1" not in out:
        out.insert(0, "127.0.0.1")
    return " ".join(out)


def validate_port(value: int) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValidationError("Ungültiger Port.")
    if value < 1024 or value > 65535:
        raise ValidationError("Port muss zwischen 1024 und 65535 liegen.")
    return value


def _number(value: float, label: str) -> float:
    if isinstance(value, bool):
        raise ValidationError(f"{label}: Zahl erwartet.")
    try:
        parsed = float(value)
    except (TypeError, ValueError):
        raise ValidationError(f"{label}: Zahl erwartet.") from None
    if not math.isfinite(parsed):
        raise ValidationError(f"{label}: endliche Zahl erwartet.")
    return parsed


def validate_limits(warn_hours: float, error_hours: float) -> tuple[float, float]:
    warn = _number(warn_hours, "Warnschwelle")
    error = _number(error_hours, "Fehlerschwelle")
    if warn < 1 or warn > 8760:
        raise ValidationError("Warnschwelle muss zwischen 1 und 8760 Stunden liegen.")
    if error < warn or error > 8760:
        raise ValidationError("Fehlerschwelle muss zwischen Warnschwelle und 8760 Stunden liegen.")
    return warn, error
