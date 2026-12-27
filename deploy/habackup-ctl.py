#!/usr/bin/env python3
"""Root-Helferdienst für den HA Backup Server.

Läuft als eigener systemd-Service (root) und ist ausschließlich über einen
Unix-Socket unter /run/habackup/ctl.sock erreichbar (Modus 0660, Gruppe des
Web-Dienstbenutzers). Das unprivilegierte FastAPI-Dashboard sendet JSON-Anfragen
und bekommt validierte Änderungen an Samba, Zugangsdaten, Schwellwerten und Port
angewendet.

Sicherheit:
- Es werden nur feste Aktionen akzeptiert; alle Eingaben werden hier erneut
  streng validiert (das Backend validiert ebenfalls).
- Keine Shell-Aufrufe mit Nutzereingaben; Kommandos laufen als Argumentlisten.
- Passwörter werden nur über den Socket (stdin-ähnlich) übertragen, nie über
  Prozessargumente oder Logs.
- Der Socket prüft die Peer-UID (nur root oder der Dienstbenutzer habackup).
"""
from __future__ import annotations

import grp
import hashlib
import json
import logging
import math
import os
import pwd
import re
import secrets
import signal
import socket
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

VERSION = "1.1.0"
SERVICE_USER = "habackup"
RESERVED_USERS = {"root"}

SHARE_RE = re.compile(r"^[A-Za-z0-9._-]{1,40}$")
SMB_USER_RE = re.compile(r"^[a-z_][a-z0-9_-]{0,30}$")
AUTH_USER_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
SECRET_RE = re.compile(r"^[A-Za-z0-9._@+=:,/\-]{4,128}$")
IPV4_RE = re.compile(r"^(?:[0-9]{1,3}\.){3}[0-9]{1,3}$")
IPV4_CIDR_RE = re.compile(r"^(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?:/[0-9]{1,2})?$")
HASH_RE = re.compile(r"^pbkdf2_sha256\$[0-9]{1,7}\$[0-9a-f]{32,64}\$[0-9a-f]{64}$")

CREDS_HEADER = "# HA Backup Server – Zugangsdaten (nur root; nach dem Notieren löschen)\n"
ENV_HEADER = "# HA Backup Server – Laufzeitkonfiguration (von habackup.sh erzeugt)\n"

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("habackup-ctl")


class HelperError(Exception):
    """Validierungs- oder Ausführungsfehler (wird als JSON-Fehler zurückgegeben)."""


@dataclass(frozen=True)
class Config:
    app_dir: Path = Path("/opt/habackup")
    data_dir: Path = Path("/srv/ha-backup")
    env_file: Path = Path("/opt/habackup/.env.runtime")
    creds_file: Path = Path("/root/ha-backup-credentials.txt")
    smb_conf: Path = Path("/etc/samba/smb.conf")
    template: Path = Path("/opt/habackup/deploy/smb.conf.template")
    socket_path: Path = Path("/run/habackup/ctl.sock")
    web_service: str = "habackup-web"
    smb_service: str = "smbd"
    service_user: str = "habackup"
    restart_delay: float = 3.0


DEFAULT_CONFIG = Config()


# ── Validierung ──────────────────────────────────────────────────────────────
def validate_share(value: Any) -> str:
    if not isinstance(value, str) or not SHARE_RE.fullmatch(value):
        raise HelperError("Ungültiger Share-Name (a–z, A–Z, 0–9, . _ -, max. 40 Zeichen).")
    return value


def validate_smb_user(value: Any) -> str:
    if not isinstance(value, str) or not SMB_USER_RE.fullmatch(value) or value in RESERVED_USERS:
        raise HelperError("Ungültiger SMB-Benutzer (a–z, 0–9, _ -, klein, max. 31 Zeichen, nicht root).")
    return value


def validate_auth_user(value: Any) -> str:
    if not isinstance(value, str) or not AUTH_USER_RE.fullmatch(value):
        raise HelperError("Ungültiger Dashboard-Benutzer (a–z, A–Z, 0–9, . _ -, max. 64 Zeichen).")
    return value


def validate_secret(value: Any, label: str = "Passwort") -> str:
    if not isinstance(value, str) or len(value) < 4 or len(value) > 128 or not SECRET_RE.fullmatch(value):
        raise HelperError(
            f"{label}: 4–128 Zeichen aus a–z, A–Z, 0–9 und . _ @ + = : , / - (keine Leerzeichen, Prozent- oder Anführungszeichen)."
        )
    return value


def valid_ipv4(value: str) -> bool:
    if not IPV4_RE.fullmatch(value):
        return False
    return all(0 <= int(part) <= 255 for part in value.split("."))


def valid_ipv4_or_cidr(value: str) -> bool:
    if not IPV4_CIDR_RE.fullmatch(value):
        return False
    ip, _, prefix = value.partition("/")
    if not valid_ipv4(ip):
        return False
    if prefix and (not prefix.isdigit() or int(prefix) > 32):
        return False
    return True


def normalize_allow(raw: Any) -> str:
    if not isinstance(raw, str):
        raise HelperError("Allowlist muss eine IP/CIDR-Liste sein.")
    tokens = [token for token in re.split(r"[\s,;]+", raw.strip()) if token]
    if not tokens:
        raise HelperError("Bitte mindestens eine erlaubte HA-IP oder ein Subnetz angeben.")
    if len(tokens) > 32:
        raise HelperError("Zu viele Einträge in der Allowlist (max. 32).")
    out: list[str] = []
    for token in tokens:
        if not valid_ipv4_or_cidr(token):
            raise HelperError(f"Ungültige IP/CIDR: {token} (Beispiel: 192.168.1.20 oder 192.168.1.0/24).")
        if token not in out:
            out.append(token)
    if "127.0.0.1" not in out:
        out.insert(0, "127.0.0.1")
    return " ".join(out)


def validate_port(value: Any) -> int:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise HelperError("Ungültiger Port.")
    if isinstance(value, float) and not value.is_integer():
        raise HelperError("Ungültiger Port.")
    port = int(value)
    if port < 1024 or port > 65535:
        raise HelperError("Port muss zwischen 1024 und 65535 liegen.")
    return port


def _number(value: Any, label: str) -> float:
    if isinstance(value, bool):
        raise HelperError(f"{label}: Zahl erwartet.")
    try:
        parsed = float(value)
    except (TypeError, ValueError):
        raise HelperError(f"{label}: Zahl erwartet.") from None
    if not math.isfinite(parsed):
        raise HelperError(f"{label}: endliche Zahl erwartet.")
    return parsed


def validate_limits(warn_raw: Any, error_raw: Any) -> tuple[float, float]:
    warn = _number(warn_raw, "Warnschwelle")
    error = _number(error_raw, "Fehlerschwelle")
    if warn < 1 or warn > 8760:
        raise HelperError("Warnschwelle muss zwischen 1 und 8760 Stunden liegen.")
    if error < warn or error > 8760:
        raise HelperError("Fehlerschwelle muss zwischen Warnschwelle und 8760 Stunden liegen.")
    return warn, error


# ── Datei-Helfer ─────────────────────────────────────────────────────────────
def _service_gid(cfg: Config) -> int:
    try:
        return grp.getgrnam(cfg.service_user).gr_gid
    except KeyError:
        return 0


def read_kv(path: Path) -> dict[str, str]:
    result: dict[str, str] = {}
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except FileNotFoundError:
        return result
    except OSError as exc:
        raise HelperError(f"Datei nicht lesbar: {path} ({exc.strerror})") from None
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        key, value = stripped.split("=", 1)
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        result[key.strip()] = value
    return result


def atomic_write(path: Path, content: str, mode: int, uid: int, gid: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp-{secrets.token_hex(6)}")
    try:
        with open(tmp, "w", encoding="utf-8") as handle:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, mode)
        os.chown(tmp, uid, gid)
        os.replace(tmp, path)
    finally:
        try:
            if tmp.exists():
                tmp.unlink()
        except OSError:
            pass


def update_kv_file(path: Path, updates: dict[str, str], *, header: str, mode: int, uid: int, gid: int) -> None:
    """Ersetzt/ergänzt KEY=VALUE-Zeilen und bewahrt Kommentare sowie Reihenfolge."""
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except FileNotFoundError:
        lines = [header.rstrip("\n")]
    seen: set[str] = set()
    out: list[str] = []
    for line in lines:
        stripped = line.strip()
        if stripped and not stripped.startswith("#") and "=" in stripped:
            key = stripped.split("=", 1)[0].strip()
            if key in updates:
                out.append(f"{key}={updates[key]}")
                seen.add(key)
                continue
        out.append(line)
    for key, value in updates.items():
        if key not in seen:
            out.append(f"{key}={value}")
    atomic_write(path, "\n".join(out) + "\n", mode, uid, gid)


def hash_password(password: str, iterations: int = 260_000) -> str:
    salt = secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations)
    return f"pbkdf2_sha256${iterations}${salt.hex()}${digest.hex()}"


# ── Kommando-Helfer ──────────────────────────────────────────────────────────
def run(cmd: list[str], *, input_text: str | None = None, timeout: float = 30.0, check: bool = True, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    try:
        proc = subprocess.run(
            cmd,
            input=input_text,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
            env=env,
        )
    except FileNotFoundError:
        raise HelperError(f"Benötigtes Programm fehlt: {cmd[0]}") from None
    except subprocess.TimeoutExpired:
        raise HelperError(f"Zeitüberschreitung bei: {' '.join(cmd[:2])}") from None
    if check and proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip().splitlines()
        tail = " ".join(detail[-3:])[:400] if detail else f"Exit-Code {proc.returncode}"
        raise HelperError(f"Befehl fehlgeschlagen ({' '.join(cmd[:2])}): {tail}")
    return proc


def ensure_smb_user(cfg: Config, username: str) -> None:
    """Legt für einen SMB-Login-Benutzer bei Bedarf einen Systembenutzer an."""
    try:
        pwd.getpwnam(username)
        return
    except KeyError:
        pass
    try:
        grp.getgrnam(username)
    except KeyError:
        run(["groupadd", "--system", username])
    run(
        [
            "useradd",
            "--system",
            "--gid",
            username,
            "--home-dir",
            str(cfg.data_dir),
            "--no-create-home",
            "--shell",
            "/usr/sbin/nologin",
            username,
        ]
    )


def set_smb_password(username: str, password: str) -> None:
    payload = f"{password}\n{password}\n"
    proc = run(["smbpasswd", "-s", username], input_text=payload, check=False)
    if proc.returncode != 0:
        proc = run(["smbpasswd", "-a", "-s", username], input_text=payload, check=False)
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip().replace("\n", " ")
        raise HelperError(f"SMB-Passwort konnte nicht gesetzt werden: {detail[:300]}")


def render_smb_conf(cfg: Config, *, share: str, smb_user: str, allow: str) -> str:
    try:
        template = cfg.template.read_text(encoding="utf-8")
    except OSError as exc:
        raise HelperError(f"Samba-Vorlage nicht lesbar: {cfg.template} ({exc.strerror})") from None
    replacements = {
        "__HB_ALLOW__": allow,
        "__HB_SHARE__": share,
        "__HB_SMB_USER__": smb_user,
        "__HB_SERVICE_USER__": cfg.service_user,
        "__HB_DATA_DIR__": str(cfg.data_dir),
    }
    for key, value in replacements.items():
        template = template.replace(key, value)
    if "__HB_" in template:
        raise HelperError("Samba-Vorlage enthält nicht ersetzte Platzhalter.")
    return template


def restart_samba(cfg: Config) -> None:
    # systemd begrenzt Startvorgänge (Default 5 in 10 s). Bei mehreren
    # Einstellungsänderungen kurz hintereinander kann smbd sonst in
    # "start-limit-hit" laufen; reset-failed setzt den Zähler zurück.
    run(["systemctl", "reset-failed", cfg.smb_service], check=False, timeout=10)
    proc = run(["systemctl", "restart", cfg.smb_service], check=False, timeout=30)
    if proc.returncode != 0:
        time.sleep(1)
        run(["systemctl", "reset-failed", cfg.smb_service], check=False, timeout=10)
        proc = run(["systemctl", "restart", cfg.smb_service], check=False, timeout=30)
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip().replace("\n", " ")[:300]
        raise HelperError(f"smbd konnte nicht neu gestartet werden: {detail or 'unbekannter Fehler'}")
    for _ in range(30):
        check = run(["systemctl", "is-active", cfg.smb_service], check=False, timeout=5)
        if check.stdout.strip() == "active":
            return
        time.sleep(0.5)
    raise HelperError("smbd ist nach dem Neustart nicht aktiv.")


def smb_selftest(cfg: Config, *, share: str, smb_user: str, password: str) -> None:
    """Schreibt/liest/löscht eine Testdatei über Samba (mit Retry nach Neustart)."""
    src_fd, src_path = tempfile.mkstemp(prefix="habackup-src-", dir="/tmp")
    auth_fd, auth_path = tempfile.mkstemp(prefix="habackup-smb-", dir="/tmp")
    os.close(src_fd)
    os.close(auth_fd)
    last_error = ""
    try:
        Path(src_path).write_text(f"selftest-{int(time.time())}\n", encoding="utf-8")
        Path(auth_path).write_text(
            f"username = {smb_user}\npassword = {password}\ndomain = WORKGROUP\n", encoding="utf-8"
        )
        os.chmod(auth_path, 0o600)
        for _ in range(8):
            proc = run(
                [
                    "smbclient",
                    f"//127.0.0.1/{share}",
                    "-A",
                    auth_path,
                    "-c",
                    f"put {src_path} .habackup-selftest; ls .habackup-selftest; rm .habackup-selftest",
                ],
                check=False,
                timeout=20,
            )
            if proc.returncode == 0:
                return
            last_error = (proc.stderr or proc.stdout or "").strip().replace("\n", " ")[:300]
            time.sleep(1)
        raise HelperError(f"SMB-Selbsttest fehlgeschlagen (Freigabe {share}, Benutzer {smb_user}): {last_error}")
    finally:
        for path in (src_path, auth_path):
            try:
                os.unlink(path)
            except OSError:
                pass
        try:
            (cfg.data_dir / ".habackup-selftest").unlink()
        except OSError:
            pass


# ── Aktionen ─────────────────────────────────────────────────────────────────
def _effective(cfg: Config, env: dict[str, str], creds: dict[str, str], env_key: str, creds_key: str, default: str = "") -> str:
    return env.get(env_key) or creds.get(creds_key) or default


def apply_samba(cfg: Config, payload: dict[str, Any]) -> dict[str, Any]:
    share = validate_share(payload.get("share_name"))
    smb_user = validate_smb_user(payload.get("smb_user"))
    allow = normalize_allow(payload.get("allow"))
    new_password_raw = payload.get("smb_password") or ""
    new_password = validate_secret(new_password_raw, "SMB-Passwort") if new_password_raw else ""

    env = read_kv(cfg.env_file)
    creds = read_kv(cfg.creds_file)
    old_smb_user = _effective(cfg, env, creds, "HB_SMB_USER", "SMB_USER", "habackup")
    old_password = creds.get("SMB_PASSWORD", "")
    if smb_user != old_smb_user and not new_password:
        raise HelperError("Für einen neuen SMB-Benutzer ist ein neues SMB-Passwort erforderlich.")
    if not new_password and not old_password:
        raise HelperError("Kein SMB-Passwort gespeichert – bitte ein neues SMB-Passwort setzen.")
    test_password = new_password or old_password

    try:
        old_conf = cfg.smb_conf.read_text(encoding="utf-8")
    except FileNotFoundError:
        old_conf = None
    except OSError as exc:
        raise HelperError(f"smb.conf nicht lesbar: {exc.strerror}") from None

    conf_text = render_smb_conf(cfg, share=share, smb_user=smb_user, allow=allow)
    tmp_conf_fd, tmp_conf_path = tempfile.mkstemp(prefix="habackup-smbconf-", dir="/tmp")
    try:
        os.close(tmp_conf_fd)
        Path(tmp_conf_path).write_text(conf_text, encoding="utf-8")
        proc = run(["testparm", "-s", tmp_conf_path], check=False, timeout=20)
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout or "").strip().replace("\n", " ")[:300]
            raise HelperError(f"Samba-Konfiguration ungültig: {detail}")
    finally:
        try:
            os.unlink(tmp_conf_path)
        except OSError:
            pass

    ensure_smb_user(cfg, smb_user)

    try:
        atomic_write(cfg.smb_conf, conf_text, 0o644, 0, 0)
        if new_password or smb_user != old_smb_user:
            set_smb_password(smb_user, test_password)
        restart_samba(cfg)
        smb_selftest(cfg, share=share, smb_user=smb_user, password=test_password)
    except Exception:
        # Rollback: alte Samba-Konfiguration und altes Passwort wiederherstellen.
        try:
            if old_conf is not None:
                atomic_write(cfg.smb_conf, old_conf, 0o644, 0, 0)
            if old_password:
                try:
                    set_smb_password(old_smb_user, old_password)
                except HelperError:
                    pass
            restart_samba(cfg)
        except Exception:  # pragma: no cover - letzte Rettung
            log.exception("Rollback nach Samba-Fehler fehlgeschlagen")
        raise

    gid = _service_gid(cfg)
    update_kv_file(
        cfg.env_file,
        {"HB_SHARE_NAME": share, "HB_SMB_USER": smb_user, "HB_ALLOW": allow},
        header=ENV_HEADER,
        mode=0o640,
        uid=0,
        gid=gid,
    )
    creds_updates = {"SMB_SHARE": share, "SMB_USER": smb_user}
    if new_password:
        creds_updates["SMB_PASSWORD"] = new_password
    update_kv_file(cfg.creds_file, creds_updates, header=CREDS_HEADER, mode=0o600, uid=0, gid=0)

    if old_smb_user and old_smb_user != smb_user:
        run(["smbpasswd", "-x", old_smb_user], check=False, timeout=15)

    log.info("Samba-Einstellungen aktualisiert (Share=%s, Benutzer=%s, Passwort geändert=%s)", share, smb_user, bool(new_password))
    return {
        "ok": True,
        "share_name": share,
        "smb_user": smb_user,
        "allow": allow,
        "password_changed": bool(new_password),
    }


def set_auth(cfg: Config, payload: dict[str, Any]) -> dict[str, Any]:
    auth_user = validate_auth_user(payload.get("auth_user"))
    new_password_raw = payload.get("auth_password") or ""
    env = read_kv(cfg.env_file)
    creds = read_kv(cfg.creds_file)
    current_hash = env.get("HB_AUTH_PASSWORD_HASH", "")
    if new_password_raw:
        new_password = validate_secret(new_password_raw, "Dashboard-Passwort")
        new_hash = hash_password(new_password)
        password_changed = True
        creds_password_update = new_password
    else:
        if not current_hash or not HASH_RE.fullmatch(current_hash):
            raise HelperError("Kein gültiger Dashboard-Passwort-Hash vorhanden – bitte neues Passwort setzen.")
        if not creds.get("DASHBOARD_PASSWORD"):
            raise HelperError("Kein gespeichertes Dashboard-Passwort vorhanden – bitte neues Passwort setzen.")
        new_hash = current_hash
        password_changed = False
        creds_password_update = ""

    updates = {"HB_AUTH_USER": auth_user, "HB_AUTH_PASSWORD_HASH": new_hash}
    update_kv_file(cfg.env_file, updates, header=ENV_HEADER, mode=0o640, uid=0, gid=_service_gid(cfg))
    creds_updates = {"DASHBOARD_USER": auth_user}
    if creds_password_update:
        creds_updates["DASHBOARD_PASSWORD"] = creds_password_update
    update_kv_file(cfg.creds_file, creds_updates, header=CREDS_HEADER, mode=0o600, uid=0, gid=0)
    log.info("Dashboard-Zugang aktualisiert (Benutzer=%s, Passwort geändert=%s)", auth_user, password_changed)
    return {
        "ok": True,
        "auth_user": auth_user,
        "auth_password_hash": new_hash,
        "password_changed": password_changed,
    }


def set_limits(cfg: Config, payload: dict[str, Any]) -> dict[str, Any]:
    warn, error = validate_limits(payload.get("warn_hours", 36), payload.get("error_hours", 168))

    def fmt(value: float) -> str:
        return str(int(value)) if float(value).is_integer() else str(value)

    update_kv_file(
        cfg.env_file,
        {"HB_WARN_HOURS": fmt(warn), "HB_ERROR_HOURS": fmt(error)},
        header=ENV_HEADER,
        mode=0o640,
        uid=0,
        gid=_service_gid(cfg),
    )
    log.info("Ampelschwellen aktualisiert (warn=%s h, error=%s h)", warn, error)
    return {"ok": True, "warn_hours": warn, "error_hours": error}


def _schedule_web_restart(cfg: Config, delay: float) -> None:
    def worker() -> None:
        time.sleep(delay)
        try:
            proc = subprocess.run(
                ["systemctl", "restart", cfg.web_service],
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            if proc.returncode != 0:
                log.error("Neustart von %s fehlgeschlagen: %s", cfg.web_service, (proc.stderr or proc.stdout).strip()[:300])
        except Exception:
            log.exception("Neustart von %s fehlgeschlagen", cfg.web_service)

    threading.Thread(target=worker, name="habackup-web-restart", daemon=True).start()


def set_dashboard_port(cfg: Config, payload: dict[str, Any]) -> dict[str, Any]:
    port = validate_port(payload.get("port"))
    env = read_kv(cfg.env_file)
    creds = read_kv(cfg.creds_file)
    current = env.get("HB_PORT", "8080").strip()
    if current == str(port):
        return {"ok": True, "port": port, "restart_scheduled": False, "restart_in": 0}

    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        probe.bind(("0.0.0.0", port))
    except OSError:
        raise HelperError(f"Port {port} ist bereits belegt – bitte einen anderen Port wählen.") from None
    finally:
        probe.close()

    updates: dict[str, str] = {"HB_PORT": str(port)}
    update_kv_file(cfg.env_file, updates, header=ENV_HEADER, mode=0o640, uid=0, gid=_service_gid(cfg))
    server = creds.get("SMB_SERVER", "")
    if server:
        update_kv_file(
            cfg.creds_file,
            {"DASHBOARD_URL": f"http://{server}:{port}/"},
            header=CREDS_HEADER,
            mode=0o600,
            uid=0,
            gid=0,
        )
    _schedule_web_restart(cfg, cfg.restart_delay)
    log.info("Dashboard-Port auf %s geändert – Neustart in %.0f s", port, cfg.restart_delay)
    return {"ok": True, "port": port, "restart_scheduled": True, "restart_in": cfg.restart_delay}


def get_credentials(cfg: Config, payload: dict[str, Any] | None = None) -> dict[str, Any]:
    env = read_kv(cfg.env_file)
    creds = read_kv(cfg.creds_file)
    server = creds.get("SMB_SERVER", "") or env.get("HB_SERVER_IP", "")
    port = env.get("HB_PORT", "8080")
    share = creds.get("SMB_SHARE") or env.get("HB_SHARE_NAME", "")
    smb_user = creds.get("SMB_USER") or env.get("HB_SMB_USER", "")
    return {
        "ok": True,
        "credentials": {
            "dashboard_url": creds.get("DASHBOARD_URL") or (f"http://{server}:{port}/" if server else ""),
            "dashboard_user": creds.get("DASHBOARD_USER") or env.get("HB_AUTH_USER", ""),
            "dashboard_password": creds.get("DASHBOARD_PASSWORD", ""),
            "smb_server": server,
            "smb_share": share,
            "smb_user": smb_user,
            "smb_password": creds.get("SMB_PASSWORD", ""),
        },
    }


ACTIONS = {
    "apply-samba": apply_samba,
    "set-auth": set_auth,
    "set-limits": set_limits,
    "set-port": set_dashboard_port,
    "get-credentials": get_credentials,
}


def dispatch(action: Any, payload: Any, cfg: Config) -> dict[str, Any]:
    handler = ACTIONS.get(action) if isinstance(action, str) else None
    if handler is None:
        raise HelperError("Unbekannte Aktion.")
    if payload is None:
        payload = {}
    if not isinstance(payload, dict):
        raise HelperError("Ungültige Anfrage.")
    return handler(cfg, payload)


# ── Unix-Socket-Server ───────────────────────────────────────────────────────
def _peer_allowed(conn: socket.socket, cfg: Config) -> bool:
    try:
        raw = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
        _pid, uid, _gid = struct.unpack("3i", raw)
    except OSError:
        return False
    if uid == 0:
        return True
    try:
        return uid == pwd.getpwnam(cfg.service_user).pw_uid
    except KeyError:
        return False


class _Handler(socketserver.BaseRequestHandler):
    def handle(self) -> None:  # noqa: D401
        cfg: Config = self.server.cfg  # type: ignore[attr-defined]
        conn: socket.socket = self.request
        conn.settimeout(10)
        if not _peer_allowed(conn, cfg):
            self._send(conn, {"ok": False, "error": "Zugriff verweigert."})
            return
        data = b""
        try:
            while b"\n" not in data and len(data) < 65536:
                chunk = conn.recv(4096)
                if not chunk:
                    break
                data += chunk
        except OSError:
            return
        try:
            if len(data) >= 65536:
                raise HelperError("Anfrage zu groß.")
            request = json.loads(data.decode("utf-8"))
            if not isinstance(request, dict):
                raise HelperError("Ungültige Anfrage.")
            result = dispatch(request.get("action"), request.get("payload"), cfg)
            self._send(conn, result)
        except HelperError as exc:
            self._send(conn, {"ok": False, "error": str(exc)})
        except (json.JSONDecodeError, UnicodeDecodeError):
            self._send(conn, {"ok": False, "error": "Ungültiges JSON."})
        except Exception as exc:  # pragma: no cover - unerwartet
            log.exception("Unerwarteter Fehler bei Aktion %r", locals().get("request", {}).get("action") if isinstance(locals().get("request"), dict) else None)
            self._send(conn, {"ok": False, "error": f"Interner Fehler: {exc}"})

    @staticmethod
    def _send(conn: socket.socket, payload: dict[str, Any]) -> None:
        try:
            conn.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
        except OSError:
            pass


class _Server(socketserver.ThreadingUnixStreamServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, cfg: Config):
        self.cfg = cfg
        super().__init__(str(cfg.socket_path), _Handler)


def serve(cfg: Config = DEFAULT_CONFIG) -> int:
    socket_path = cfg.socket_path
    socket_path.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(socket_path.parent, 0o755)
    except OSError:
        pass
    try:
        if socket_path.exists() or socket_path.is_symlink():
            socket_path.unlink()
    except OSError as exc:
        raise SystemExit(f"Socket {socket_path} kann nicht entfernt werden: {exc}") from None

    server = _Server(cfg)
    try:
        gid = _service_gid(cfg)
        os.chown(socket_path, 0, gid)
        os.chmod(socket_path, 0o660)
    except OSError as exc:
        log.warning("Socket-Rechte konnten nicht gesetzt werden: %s", exc)

    stop = threading.Event()

    def _stop(_signum: int, _frame: Any) -> None:
        stop.set()

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.25}, daemon=True)
    thread.start()
    log.info("habackup-ctl %s läuft auf %s", VERSION, socket_path)
    try:
        while not stop.wait(0.5):
            pass
    finally:
        server.shutdown()
        server.server_close()
        try:
            socket_path.unlink()
        except OSError:
            pass
        log.info("habackup-ctl beendet")
    return 0


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv and argv[0] in ("--version", "-V", "version"):
        print(f"habackup-ctl {VERSION}")
        return 0
    if argv and argv[0] == "check":
        # Akademischer Schnellcheck der Validierung (ohne Systemänderung), z. B. für Tests:
        #   habackup-ctl check apply-samba '{"share_name":"x",...}'
        if len(argv) != 3:
            print("Aufruf: habackup-ctl check <aktion> <json>", file=sys.stderr)
            return 2
        action, raw = argv[1], argv[2]
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError as exc:
            print(f"Ungültiges JSON: {exc}", file=sys.stderr)
            return 2
        try:
            if action == "apply-samba":
                validate_share(payload.get("share_name"))
                validate_smb_user(payload.get("smb_user"))
                normalize_allow(payload.get("allow"))
                if payload.get("smb_password"):
                    validate_secret(payload.get("smb_password"), "SMB-Passwort")
            elif action == "set-auth":
                validate_auth_user(payload.get("auth_user"))
                if payload.get("auth_password"):
                    validate_secret(payload.get("auth_password"), "Dashboard-Passwort")
            elif action == "set-limits":
                validate_limits(payload.get("warn_hours"), payload.get("error_hours"))
            elif action == "set-port":
                validate_port(payload.get("port"))
            else:
                raise HelperError("Unbekannte Aktion.")
        except HelperError as exc:
            print(f"FEHLER: {exc}", file=sys.stderr)
            return 1
        print("OK")
        return 0
    if argv and argv[0] not in ("serve",):
        print("Aufruf: habackup-ctl serve | --version | check <aktion> <json>", file=sys.stderr)
        return 2
    return serve()


if __name__ == "__main__":
    sys.exit(main())
