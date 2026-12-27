#!/usr/bin/env python3
"""Tests für den Root-Helferdienst deploy/habackup-ctl.py (ohne root/Systemänderungen).

Aufruf:  python3 harness/test_ctl.py
"""
from __future__ import annotations

import importlib.util
import json
import os
import socket
import subprocess
import sys
import tempfile
from dataclasses import replace
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parent.parent
HELPER_PATH = ROOT / "deploy" / "habackup-ctl.py"

spec = importlib.util.spec_from_file_location("habackup_ctl", HELPER_PATH)
assert spec is not None and spec.loader is not None
ctl = importlib.util.module_from_spec(spec)
sys.modules["habackup_ctl"] = ctl
spec.loader.exec_module(ctl)

CHECKS = 0
FAILED = 0


def check(name: str, condition: bool, detail: str = "") -> None:
    global CHECKS, FAILED
    CHECKS += 1
    if condition:
        print(f"PASS: {name}")
    else:
        FAILED += 1
        print(f"FAIL: {name}{(' – ' + detail) if detail else ''}")


def expect_error(name: str, fn) -> None:
    try:
        fn()
    except ctl.HelperError as exc:
        check(name, True)
        return
    except Exception as exc:  # noqa: BLE001
        check(name, False, f"falsche Exception: {exc!r}")
        return
    check(name, False, "kein Fehler geworfen")


def make_cfg(tmp: Path) -> ctl.Config:
    env_file = tmp / ".env.runtime"
    creds_file = tmp / "credentials.txt"
    smb_conf = tmp / "smb.conf"
    template = tmp / "smb.conf.template"
    template.write_text((ROOT / "deploy" / "smb.conf.template").read_text(encoding="utf-8"), encoding="utf-8")
    env_file.write_text(
        "# env\n"
        "HB_PORT=8080\n"
        "HB_DATA_DIR=/tmp/data\n"
        "HB_SHARE_NAME=habackup\n"
        "HB_SMB_USER=habackup\n"
        "HB_ALLOW=127.0.0.1 192.168.1.0/24\n"
        "HB_AUTH_USER=admin\n"
        "HB_AUTH_PASSWORD_HASH=pbkdf2_sha256$1000$00112233445566778899aabbccddeeff$" + "ab" * 32 + "\n"
        "HB_WARN_HOURS=36\n"
        "HB_ERROR_HOURS=168\n"
        "HB_FRONTEND_DIST=/opt/habackup/app/frontend/dist\n",
        encoding="utf-8",
    )
    creds_file.write_text(
        "# creds\n"
        "DASHBOARD_URL=http://192.168.1.50:8080/\n"
        "DASHBOARD_USER=admin\n"
        "DASHBOARD_PASSWORD=AuthPass123\n"
        "SMB_SERVER=192.168.1.50\n"
        "SMB_SHARE=habackup\n"
        "SMB_USER=habackup\n"
        "SMB_PASSWORD=SmbPass123\n",
        encoding="utf-8",
    )
    smb_conf.write_text("# old smb.conf\n", encoding="utf-8")
    return ctl.Config(
        app_dir=tmp,
        data_dir=tmp / "data",
        env_file=env_file,
        creds_file=creds_file,
        smb_conf=smb_conf,
        template=template,
        socket_path=tmp / "ctl.sock",
        restart_delay=0.01,
    )


def test_validation() -> None:
    check("share ok", ctl.validate_share("My-Shared_1") == "My-Shared_1")
    expect_error("share leer", lambda: ctl.validate_share(""))
    expect_error("share slash", lambda: ctl.validate_share("a/b"))
    check("smb user ok", ctl.validate_smb_user("backup_user-1") == "backup_user-1")
    expect_error("smb user root", lambda: ctl.validate_smb_user("root"))
    expect_error("smb user upper", lambda: ctl.validate_smb_user("Backup"))
    check("auth user ok", ctl.validate_auth_user("Chef.1") == "Chef.1")
    expect_error("auth user space", lambda: ctl.validate_auth_user("a b"))
    check("secret ok", ctl.validate_secret("Abcd1234._@+=:,/-") == "Abcd1234._@+=:,/-")
    expect_error("secret kurz", lambda: ctl.validate_secret("abc"))
    expect_error("secret lehrzeichen", lambda: ctl.validate_secret("abcd efgh"))
    check("allow normalisiert", ctl.normalize_allow("192.168.1.20, 192.168.1.0/24") == "127.0.0.1 192.168.1.20 192.168.1.0/24")
    check("allow loopback bleibt", ctl.normalize_allow("127.0.0.1 10.0.0.5") == "127.0.0.1 10.0.0.5")
    expect_error("allow leer", lambda: ctl.normalize_allow("  "))
    expect_error("allow ungültig", lambda: ctl.normalize_allow("192.168.1.999"))
    expect_error("allow cidr 33", lambda: ctl.normalize_allow("10.0.0.0/33"))
    check("port ok", ctl.validate_port(8080) == 8080)
    expect_error("port zu klein", lambda: ctl.validate_port(80))
    expect_error("port zu groß", lambda: ctl.validate_port(70000))
    expect_error("port bool", lambda: ctl.validate_port(True))
    check("limits ok", ctl.validate_limits(24, 96) == (24.0, 96.0))
    expect_error("limits warn 0", lambda: ctl.validate_limits(0, 24))
    expect_error("limits error < warn", lambda: ctl.validate_limits(100, 50))
    expect_error("limits error > jahr", lambda: ctl.validate_limits(10, 9000))


def test_cli_check() -> None:
    good = ["apply-samba", json.dumps({"share_name": "backup", "smb_user": "user1", "allow": "192.168.1.20"})]
    bad = ["apply-samba", json.dumps({"share_name": "bad name", "smb_user": "user1", "allow": "192.168.1.20"})]
    proc = subprocess.run([sys.executable, str(HELPER_PATH), "check", *good], capture_output=True, text=True)
    check("CLI check gültig", proc.returncode == 0 and proc.stdout.strip() == "OK", proc.stdout + proc.stderr)
    proc = subprocess.run([sys.executable, str(HELPER_PATH), "check", *bad], capture_output=True, text=True)
    check("CLI check ungültig", proc.returncode == 1 and "FEHLER" in proc.stderr, proc.stdout + proc.stderr)
    proc = subprocess.run([sys.executable, str(HELPER_PATH), "--version"], capture_output=True, text=True)
    check("CLI version", proc.returncode == 0 and "habackup-ctl" in proc.stdout, proc.stdout)


def test_files_and_actions() -> None:
    # Keine echten chown/Systemaufrufe in Tests.
    original_chown = ctl.os.chown
    ctl.os.chown = lambda *args, **kwargs: None  # type: ignore[assignment]
    try:
        with tempfile.TemporaryDirectory(prefix="hb-ctl-test-") as raw:
            tmp = Path(raw)
            cfg = make_cfg(tmp)
            real_service_gid = ctl._service_gid
            ctl._service_gid = lambda _cfg: os.getgid()  # type: ignore[assignment]
            calls: list[tuple] = []
            original_ensure = ctl.ensure_smb_user
            original_setpw = ctl.set_smb_password
            original_restart = ctl.restart_samba
            original_selftest = ctl.smb_selftest
            original_run = ctl.run

            def fake_ensure(_cfg, username):
                calls.append(("ensure_user", username))

            def fake_setpw(username, password):
                calls.append(("set_pw", username, password))

            def fake_restart(_cfg):
                calls.append(("restart_samba",))

            def fake_selftest(_cfg, *, share, smb_user, password):
                calls.append(("selftest", share, smb_user, password))

            def fake_run(cmd, **kwargs):
                calls.append(("run", tuple(cmd)))
                return SimpleNamespace(returncode=0, stdout="", stderr="")

            ctl.ensure_smb_user = fake_ensure  # type: ignore[assignment]
            ctl.set_smb_password = fake_setpw  # type: ignore[assignment]
            ctl.restart_samba = fake_restart  # type: ignore[assignment]
            ctl.smb_selftest = fake_selftest  # type: ignore[assignment]
            ctl.run = fake_run  # type: ignore[assignment]

            # 1) Samba ändern: Share, Allowlist, Benutzer + Passwort
            result = ctl.apply_samba(
                cfg,
                {
                    "share_name": "backup",
                    "smb_user": "user1",
                    "allow": "192.168.1.20, 10.0.0.0/8",
                    "smb_password": "NewSmbPass123",
                },
            )
            conf = cfg.smb_conf.read_text(encoding="utf-8")
            check("apply-samba ok", result["ok"] and result["password_changed"] is True)
            check("smb.conf Share ersetzt", "[backup]" in conf and "__HB_" not in conf, conf[:200])
            check("smb.conf valid users neu", "valid users = user1" in conf)
            check("smb.conf force user Dienstbenutzer", "force user = habackup" in conf and "force group = habackup" in conf)
            check("smb.conf allow normalisiert", "hosts allow = 127.0.0.1 192.168.1.20 10.0.0.0/8" in conf)
            env = ctl.read_kv(cfg.env_file)
            creds = ctl.read_kv(cfg.creds_file)
            check("env Share/Benutzer/Allow", env["HB_SHARE_NAME"] == "backup" and env["HB_SMB_USER"] == "user1" and env["HB_ALLOW"] == "127.0.0.1 192.168.1.20 10.0.0.0/8")
            check("env Kommentar erhalten", "# env" in cfg.env_file.read_text(encoding="utf-8"))
            check("creds Share/Benutzer/Passwort", creds["SMB_SHARE"] == "backup" and creds["SMB_USER"] == "user1" and creds["SMB_PASSWORD"] == "NewSmbPass123")
            check("creds Kommentar erhalten", "# creds" in cfg.creds_file.read_text(encoding="utf-8"))
            check("neues Passwort gesetzt", ("set_pw", "user1", "NewSmbPass123") in calls)
            check("Selbsttest mit neuem Passwort", ("selftest", "backup", "user1", "NewSmbPass123") in calls)
            check("alter Samba-Benutzer entfernt", ("run", ("smbpasswd", "-x", "habackup")) in calls)
            check("ensure_user aufgerufen", ("ensure_user", "user1") in calls)

            # 2) Neuer Benutzer ohne Passwort wird abgelehnt
            expect_error(
                "apply-samba neuer Benutzer braucht Passwort",
                lambda: ctl.apply_samba(cfg, {"share_name": "backup", "smb_user": "user2", "allow": "192.168.1.20"}),
            )

            # 3) Passwort behalten (ohne neues Passwort)
            calls.clear()
            result = ctl.apply_samba(cfg, {"share_name": "backup2", "smb_user": "user1", "allow": "192.168.1.20"})
            check("apply-samba ohne neues PW ok", result["password_changed"] is False)
            calls_flat = [c for c in calls]
            check("kein smbpasswd bei unverändertem PW", not any(c[0] == "set_pw" for c in calls_flat))
            check("Selbsttest mit bestehendem PW", ("selftest", "backup2", "user1", "NewSmbPass123") in calls_flat)
            check("creds PW bleibt", ctl.read_kv(cfg.creds_file)["SMB_PASSWORD"] == "NewSmbPass123")

            # 4) Rollback bei Selbsttest-Fehler
            old_conf = cfg.smb_conf.read_text(encoding="utf-8")
            calls.clear()

            def failing_selftest(_cfg, *, share, smb_user, password):
                raise ctl.HelperError("Selbsttest absichtlich fehlgeschlagen")

            ctl.smb_selftest = failing_selftest  # type: ignore[assignment]
            expect_error(
                "apply-samba Rollback bei Selbsttest-Fehler",
                lambda: ctl.apply_samba(cfg, {"share_name": "broken", "smb_user": "user1", "allow": "192.168.1.20", "smb_password": "AnderesPW123"}),
            )
            check("Rollback smb.conf wiederhergestellt", cfg.smb_conf.read_text(encoding="utf-8") == old_conf)
            check("Rollback altes Passwort gesetzt", ("set_pw", "user1", "NewSmbPass123") in calls)
            check("Rollback creds unverändert", ctl.read_kv(cfg.creds_file)["SMB_SHARE"] == "backup2")
            check("Rollback env unverändert", ctl.read_kv(cfg.env_file)["HB_SHARE_NAME"] == "backup2")
            ctl.smb_selftest = fake_selftest  # type: ignore[assignment]

            # 5) Dashboard-Zugang
            result = ctl.set_auth(cfg, {"auth_user": "chef", "auth_password": "NeuesAuth123"})
            env = ctl.read_kv(cfg.env_file)
            creds = ctl.read_kv(cfg.creds_file)
            check("set-auth neu ok", result["ok"] and result["password_changed"] is True and result["auth_user"] == "chef")
            check("set-auth Hash neu", env["HB_AUTH_PASSWORD_HASH"].startswith("pbkdf2_sha256$260000$"))
            import hashlib

            algo, iterations, salt_hex, digest_hex = env["HB_AUTH_PASSWORD_HASH"].split("$", 3)
            computed = hashlib.pbkdf2_hmac("sha256", b"NeuesAuth123", bytes.fromhex(salt_hex), int(iterations)).hex()
            check("set-auth Hash verifiziert", algo == "pbkdf2_sha256" and computed == digest_hex)
            check("set-auth creds neu", creds["DASHBOARD_USER"] == "chef" and creds["DASHBOARD_PASSWORD"] == "NeuesAuth123")
            first_hash = env["HB_AUTH_PASSWORD_HASH"]
            result = ctl.set_auth(cfg, {"auth_user": "admin", "auth_password": ""})
            env = ctl.read_kv(cfg.env_file)
            creds = ctl.read_kv(cfg.creds_file)
            check("set-auth Benutzerwechsel behält PW", result["password_changed"] is False and env["HB_AUTH_PASSWORD_HASH"] == first_hash)
            check("set-auth creds PW bleibt", creds["DASHBOARD_USER"] == "admin" and creds["DASHBOARD_PASSWORD"] == "NeuesAuth123")
            expect_error("set-auth ohne PW bei fehlendem creds-PW", lambda: ctl.set_auth(
                replace(cfg, creds_file=tmp / "missing-creds.txt"), {"auth_user": "admin", "auth_password": ""}
            ))

            # 6) Limits
            result = ctl.set_limits(cfg, {"warn_hours": 24.5, "error_hours": 96})
            env = ctl.read_kv(cfg.env_file)
            check("set-limits ok", result["ok"] and env["HB_WARN_HOURS"] == "24.5" and env["HB_ERROR_HOURS"] == "96")
            expect_error("set-limits ungültig", lambda: ctl.set_limits(cfg, {"warn_hours": 100, "error_hours": 10}))

            # 7) Port
            scheduled: list[tuple] = []
            original_schedule = ctl._schedule_web_restart
            ctl._schedule_web_restart = lambda _cfg, delay: scheduled.append(delay)  # type: ignore[assignment]
            probe = socket.socket()
            probe.bind(("127.0.0.1", 0))
            free_port = probe.getsockname()[1]
            probe.close()
            result = ctl.set_dashboard_port(cfg, {"port": free_port})
            env = ctl.read_kv(cfg.env_file)
            creds = ctl.read_kv(cfg.creds_file)
            check("set-port ok", result["ok"] and result["restart_scheduled"] is True and env["HB_PORT"] == str(free_port))
            check("set-port URL in creds", creds["DASHBOARD_URL"] == f"http://192.168.1.50:{free_port}/")
            check("set-port Neustart geplant", len(scheduled) == 1)
            same = ctl.set_dashboard_port(cfg, {"port": free_port})
            check("set-port gleicher Port ohne Neustart", same["restart_scheduled"] is False and len(scheduled) == 1)
            expect_error("set-port ungültig", lambda: ctl.set_dashboard_port(cfg, {"port": 80}))
            ctl._schedule_web_restart = original_schedule  # type: ignore[assignment]

            # 8) Credentials lesen
            creds_result = ctl.get_credentials(cfg, {})
            got = creds_result["credentials"]
            check("get-credentials", got["dashboard_user"] == "admin" and got["dashboard_password"] == "NeuesAuth123" and got["smb_share"] == "backup2" and got["smb_password"] == "NewSmbPass123")

            # 9) unbekannte Aktion
            expect_error("dispatch unbekannt", lambda: ctl.dispatch("quatsch", {}, cfg))
            expect_error("dispatch falscher Payload", lambda: ctl.dispatch("set-limits", "x", cfg))

            # Restore monkeypatches
            ctl.ensure_smb_user = original_ensure  # type: ignore[assignment]
            ctl.set_smb_password = original_setpw  # type: ignore[assignment]
            ctl.restart_samba = original_restart  # type: ignore[assignment]
            ctl.smb_selftest = original_selftest  # type: ignore[assignment]
            ctl.run = original_run  # type: ignore[assignment]
            ctl._service_gid = real_service_gid  # type: ignore[assignment]
    finally:
        ctl.os.chown = original_chown  # type: ignore[assignment]


def test_restart_samba_resets_limit() -> None:
    cfg = ctl.Config()
    original_run = ctl.run
    original_sleep = ctl.time.sleep
    calls: list[tuple] = []

    def fake_run(cmd, **kwargs):
        calls.append(tuple(cmd))
        if tuple(cmd[:2]) == ("systemctl", "reset-failed"):
            return SimpleNamespace(returncode=0, stdout="", stderr="")
        if tuple(cmd[:2]) == ("systemctl", "restart"):
            # Erster Restart scheitert (simuliertes start-limit-hit), zweiter klappt.
            failed = sum(1 for c in calls if c[:2] == ("systemctl", "restart")) == 1
            return SimpleNamespace(returncode=1 if failed else 0, stdout="", stderr="start-limit-hit" if failed else "")
        if tuple(cmd[:2]) == ("systemctl", "is-active"):
            return SimpleNamespace(returncode=0, stdout="active\n", stderr="")
        return SimpleNamespace(returncode=0, stdout="", stderr="")

    ctl.run = fake_run  # type: ignore[assignment]
    ctl.time.sleep = lambda _s: None  # type: ignore[assignment]
    try:
        ctl.restart_samba(cfg)
        check("restart_samba reset-failed + Retry", calls.count(("systemctl", "reset-failed", "smbd")) == 2 and calls.count(("systemctl", "restart", "smbd")) == 2)
        check("restart_samba Start neu versucht nach reset-failed", calls[:3] == [("systemctl", "reset-failed", "smbd"), ("systemctl", "restart", "smbd"), ("systemctl", "reset-failed", "smbd")], str(calls[:4]))

        def always_fail(cmd, **kwargs):
            if tuple(cmd[:2]) == ("systemctl", "restart"):
                return SimpleNamespace(returncode=1, stdout="", stderr="immer kaputt")
            return SimpleNamespace(returncode=0, stdout="active\n", stderr="")

        ctl.run = always_fail  # type: ignore[assignment]
        expect_error("restart_samba Fehler wird gemeldet", lambda: ctl.restart_samba(cfg))
    finally:
        ctl.run = original_run  # type: ignore[assignment]
        ctl.time.sleep = original_sleep  # type: ignore[assignment]


def main() -> int:
    test_validation()
    test_cli_check()
    test_files_and_actions()
    test_restart_samba_resets_limit()
    print("\n==============================================")
    print(f"Helfer-Checks: {CHECKS} bestanden, {FAILED} Fehler")
    print("==============================================")
    return 1 if FAILED else 0


if __name__ == "__main__":
    sys.exit(main())
