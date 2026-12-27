from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from habackup import helper
from habackup.auth import encode_basic_auth, hash_password, verify_password
from habackup.main import create_app

AUTH = encode_basic_auth("admin", "TestPasswort123")
CSRF = {"X-HABACKUP-ACTION": "1"}
PASSWORD = "TestPasswort123"


@pytest.fixture
def fake_helper(monkeypatch):
    calls: list[tuple[str, dict]] = []
    state = {
        "auth_password_hash": hash_password(PASSWORD, iterations=1000),
    }

    def _call(action: str, payload: dict | None = None, **kwargs):
        payload = payload or {}
        calls.append((action, payload))
        if action == "apply-samba":
            return {
                "ok": True,
                "share_name": payload["share_name"],
                "smb_user": payload["smb_user"],
                "allow": payload["allow"],
                "password_changed": bool(payload.get("smb_password")),
            }
        if action == "set-auth":
            if payload.get("auth_password"):
                state["auth_password_hash"] = hash_password(payload["auth_password"], iterations=1000)
            return {
                "ok": True,
                "auth_user": payload["auth_user"],
                "auth_password_hash": state["auth_password_hash"],
                "password_changed": bool(payload.get("auth_password")),
            }
        if action == "set-limits":
            return {"ok": True, "warn_hours": payload["warn_hours"], "error_hours": payload["error_hours"]}
        if action == "set-port":
            return {"ok": True, "port": payload["port"], "restart_scheduled": True, "restart_in": 3.0}
        if action == "get-credentials":
            return {
                "ok": True,
                "credentials": {
                    "dashboard_url": "http://192.168.1.50:8080/",
                    "dashboard_user": "admin",
                    "dashboard_password": PASSWORD,
                    "smb_server": "192.168.1.50",
                    "smb_share": "habackup",
                    "smb_user": "habackup",
                    "smb_password": "SmbPasswort123",
                },
            }
        raise AssertionError(f"unerwartete Aktion: {action}")

    monkeypatch.setattr(helper, "call_helper", _call)
    return calls


def client_for(make_settings):
    return TestClient(create_app(make_settings()))


def test_settings_requires_auth(make_settings, fake_helper):
    client = client_for(make_settings)
    assert client.get("/api/settings").status_code == 401
    assert client.get("/api/credentials").status_code == 401


def test_get_settings_returns_non_secret_values(make_settings, fake_helper):
    client = client_for(make_settings)
    response = client.get("/api/settings", headers={"Authorization": AUTH})
    assert response.status_code == 200
    result = response.json()["settings"]
    assert result["share_name"] == "habackup"
    assert result["smb_user"] == "habackup"
    assert result["auth_user"] == "admin"
    assert result["port"] == 8080
    assert "smb_password" not in result
    assert "auth_password" not in result
    assert response.headers["cache-control"] == "no-store"


def test_mutations_require_csrf_header(make_settings, fake_helper):
    client = client_for(make_settings)
    response = client.put(
        "/api/settings/limits",
        headers={"Authorization": AUTH},
        json={"warn_hours": 24, "error_hours": 72},
    )
    assert response.status_code == 403
    assert "CSRF" in response.json()["detail"]
    assert response.headers["x-content-type-options"] == "nosniff"
    response = client.put(
        "/api/settings/limits",
        headers={"Authorization": AUTH, "X-HABACKUP-ACTION": "1", "Origin": "http://evil.example"},
        json={"warn_hours": 24, "error_hours": 72},
    )
    assert response.status_code == 403
    assert "Herkunft" in response.json()["detail"]
    assert not fake_helper


def test_update_samba_normalizes_allow_and_requires_password_for_new_user(make_settings, fake_helper):
    client = client_for(make_settings)
    headers = {"Authorization": AUTH, **CSRF}
    bad = client.put(
        "/api/settings/samba",
        headers=headers,
        json={"share_name": "backup", "smb_user": "neueruser", "allow": "192.168.1.20"},
    )
    assert bad.status_code == 400
    assert "Passwort" in bad.json()["detail"]
    assert not fake_helper

    ok = client.put(
        "/api/settings/samba",
        headers=headers,
        json={
            "share_name": "backup",
            "smb_user": "neueruser",
            "allow": "192.168.1.20, 192.168.1.0/24",
            "smb_password": "NeuesPasswort123",
        },
    )
    assert ok.status_code == 200
    assert fake_helper == [
        (
            "apply-samba",
            {
                "share_name": "backup",
                "smb_user": "neueruser",
                "allow": "127.0.0.1 192.168.1.20 192.168.1.0/24",
                "smb_password": "NeuesPasswort123",
            },
        )
    ]
    settings = ok.json()["settings"]
    assert settings["share_name"] == "backup"
    assert settings["smb_user"] == "neueruser"
    assert settings["allow"] == "127.0.0.1 192.168.1.20 192.168.1.0/24"
    assert ok.json()["password_changed"] is True
    assert ok.headers["cache-control"] == "no-store"

    status = client.get("/api/status", headers={"Authorization": AUTH}).json()
    assert status["share"]["name"] == "backup"
    assert status["share"]["smb_user"] == "neueruser"


def test_update_samba_validates_fields(make_settings, fake_helper):
    client = client_for(make_settings)
    headers = {"Authorization": AUTH, **CSRF}
    cases = [
        {"share_name": "bad share", "smb_user": "habackup", "allow": "192.168.1.20"},
        {"share_name": "backup", "smb_user": "Root", "allow": "192.168.1.20"},
        {"share_name": "backup", "smb_user": "root", "allow": "192.168.1.20"},
        {"share_name": "backup", "smb_user": "habackup", "allow": ""},
        {"share_name": "backup", "smb_user": "habackup", "allow": "192.168.1.999"},
        {"share_name": "backup", "smb_user": "habackup", "allow": "192.168.1.20", "smb_password": "zu kurz"},
        {"share_name": "backup", "smb_user": "habackup", "allow": "192.168.1.20", "smb_password": "bad pass"},
    ]
    for payload in cases:
        response = client.put("/api/settings/samba", headers=headers, json=payload)
        assert response.status_code == 400, payload
        assert response.headers["x-frame-options"] == "DENY"
    assert not fake_helper


def test_update_samba_helper_errors(make_settings, fake_helper, monkeypatch):
    client = client_for(make_settings)
    headers = {"Authorization": AUTH, **CSRF}

    def _deny(action, payload=None, **kwargs):
        raise helper.HelperError("smbpasswd fehlgeschlagen")

    monkeypatch.setattr(helper, "call_helper", _deny)
    response = client.put(
        "/api/settings/samba",
        headers=headers,
        json={"share_name": "backup", "smb_user": "habackup", "allow": "192.168.1.20"},
    )
    assert response.status_code == 400
    assert "smbpasswd" in response.json()["detail"]

    def _down(action, payload=None, **kwargs):
        raise helper.HelperUnavailable("Socket fehlt")

    monkeypatch.setattr(helper, "call_helper", _down)
    response = client.put(
        "/api/settings/samba",
        headers=headers,
        json={"share_name": "backup", "smb_user": "habackup", "allow": "192.168.1.20"},
    )
    assert response.status_code == 503
    assert "Socket fehlt" in response.json()["detail"]


def test_update_dashboard_requires_current_password_and_updates_auth(make_settings, fake_helper):
    client = client_for(make_settings)
    headers = {"Authorization": AUTH, **CSRF}
    wrong = client.put(
        "/api/settings/dashboard",
        headers=headers,
        json={"auth_user": "admin", "current_password": "falsch", "new_password": "Neu12345"},
    )
    assert wrong.status_code == 400
    assert "Aktuelles Passwort" in wrong.json()["detail"]
    assert not fake_helper

    ok = client.put(
        "/api/settings/dashboard",
        headers=headers,
        json={"auth_user": "chef", "current_password": PASSWORD, "new_password": "Neu12345"},
    )
    assert ok.status_code == 200
    body = ok.json()
    assert body["auth_user"] == "chef"
    assert body["password_changed"] is True
    assert fake_helper == [("set-auth", {"auth_user": "chef", "auth_password": "Neu12345"})]

    # Alte Zugangsdaten funktionieren nicht mehr, neue schon.
    assert client.get("/api/status", headers={"Authorization": AUTH}).status_code == 401
    new_auth = encode_basic_auth("chef", "Neu12345")
    assert client.get("/api/status", headers={"Authorization": new_auth}).status_code == 200

    # Benutzername ändern, Passwort behalten.
    ok2 = client.put(
        "/api/settings/dashboard",
        headers={**headers, "Authorization": new_auth},
        json={"auth_user": "admin", "current_password": "Neu12345"},
    )
    assert ok2.status_code == 200
    assert fake_helper[-1] == ("set-auth", {"auth_user": "admin", "auth_password": ""})
    assert client.get("/api/status", headers={"Authorization": encode_basic_auth("admin", "Neu12345")}).status_code == 200
    assert verify_password(PASSWORD, make_settings().auth_password_hash)


def test_update_dashboard_validates_password_rules(make_settings, fake_helper):
    client = client_for(make_settings)
    headers = {"Authorization": AUTH, **CSRF}
    for payload in (
        {"auth_user": "bad user", "current_password": PASSWORD},
        {"auth_user": "admin", "current_password": PASSWORD, "new_password": "abc"},
        {"auth_user": "admin", "current_password": PASSWORD, "new_password": "mit leer"},
    ):
        response = client.put("/api/settings/dashboard", headers=headers, json=payload)
        assert response.status_code == 400, payload
    assert not fake_helper


def test_update_limits(make_settings, fake_helper):
    client = client_for(make_settings)
    headers = {"Authorization": AUTH, **CSRF}
    response = client.put("/api/settings/limits", headers=headers, json={"warn_hours": 24, "error_hours": 96})
    assert response.status_code == 200
    assert fake_helper == [("set-limits", {"warn_hours": 24.0, "error_hours": 96.0})]
    assert response.json()["settings"]["warn_hours"] == 24
    status = client.get("/api/status", headers={"Authorization": AUTH}).json()
    assert status["thresholds"] == {"warn_hours": 24.0, "error_hours": 96.0}

    for payload in (
        {"warn_hours": 0, "error_hours": 24},
        {"warn_hours": 100, "error_hours": 50},
        {"warn_hours": 10, "error_hours": 9000},
    ):
        response = client.put("/api/settings/limits", headers=headers, json=payload)
        assert response.status_code == 400, payload


def test_update_port(make_settings, fake_helper):
    client = client_for(make_settings)
    headers = {"Authorization": AUTH, **CSRF}
    response = client.put("/api/settings/port", headers=headers, json={"port": 8099})
    assert response.status_code == 200
    body = response.json()
    assert body["port"] == 8099
    assert body["restart_scheduled"] is True
    assert body["restart_in"] == 3.0
    assert fake_helper == [("set-port", {"port": 8099})]
    assert response.json()["settings"]["port"] == 8099
    for port in (0, 80, 70000):
        response = client.put("/api/settings/port", headers=headers, json={"port": port})
        assert response.status_code == 400, port


def test_get_credentials(make_settings, fake_helper):
    client = client_for(make_settings)
    response = client.get("/api/credentials", headers={"Authorization": AUTH})
    assert response.status_code == 200
    creds = response.json()["credentials"]
    assert creds["dashboard_user"] == "admin"
    assert creds["smb_password"] == "SmbPasswort123"
    assert response.headers["cache-control"] == "no-store"
    assert fake_helper == [("get-credentials", {})]


def test_validation_module_rules():
    from habackup.validation import (
        ValidationError,
        normalize_allow,
        validate_limits,
        validate_port,
        validate_secret,
        validate_share,
        validate_smb_user,
    )

    assert normalize_allow("127.0.0.1 192.168.1.20") == "127.0.0.1 192.168.1.20"
    assert normalize_allow("192.168.1.20") == "127.0.0.1 192.168.1.20"
    assert normalize_allow("192.168.1.0/24, 192.168.1.20 192.168.1.20") == "127.0.0.1 192.168.1.0/24 192.168.1.20"
    for bad in ("", "   ", "192.168.1.0/33", "host.example", "10.0.0"):
        with pytest.raises(ValidationError):
            normalize_allow(bad)
    assert validate_share("My-Share_1.0") == "My-Share_1.0"
    assert validate_smb_user("backup_user-1") == "backup_user-1"
    assert validate_secret("Abcd1234._-") == "Abcd1234._-"
    assert validate_port(8080) == 8080
    assert validate_limits(1, 1) == (1.0, 1.0)
    for call in (
        lambda: validate_share("bad/name"),
        lambda: validate_share("x" * 41),
        lambda: validate_smb_user("root"),
        lambda: validate_smb_user("Upper"),
        lambda: validate_secret("abc"),
        lambda: validate_secret("abc def"),
        lambda: validate_port(1023),
        lambda: validate_limits(10, 5),
    ):
        with pytest.raises(ValidationError):
            call()
