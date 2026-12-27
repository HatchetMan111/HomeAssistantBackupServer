from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient

from habackup import VERSION as APP_VERSION
from habackup.auth import encode_basic_auth
from habackup.main import create_app


AUTH = encode_basic_auth("admin", "TestPasswort123")


def test_health_is_public(make_settings):
    client = TestClient(create_app(make_settings()))
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok", "app": "habackup", "version": APP_VERSION}
    assert response.headers["x-content-type-options"] == "nosniff"
    assert "default-src 'self'" in response.headers["content-security-policy"]


def test_status_requires_auth(make_settings):
    client = TestClient(create_app(make_settings()))
    response = client.get("/api/status")
    assert response.status_code == 401
    assert response.headers["www-authenticate"].startswith('Basic realm="HA Backup Server"')
    assert response.json()["detail"] == "Anmeldung erforderlich"

    response = client.get("/api/status", headers={"Authorization": encode_basic_auth("admin", "falsch")})
    assert response.status_code == 401

    response = client.get("/api/status", headers={"Authorization": encode_basic_auth("root", "TestPasswort123")})
    assert response.status_code == 401

    response = client.get("/api/status", headers={"Authorization": "Bearer xyz"})
    assert response.status_code == 401


def test_status_with_auth_returns_metadata(make_settings, data_dir: Path):
    (data_dir / "backup.tar").write_bytes(b"data")
    client = TestClient(create_app(make_settings(max_backups=1)))
    response = client.get("/api/status", headers={"Authorization": AUTH})
    assert response.status_code == 200
    assert response.headers["cache-control"] == "no-store"
    body = response.json()
    assert body["app"] == "habackup"
    assert body["share"]["name"] == "habackup"
    assert body["share"]["unc"] == "\\\\192.168.1.50\\habackup"
    assert body["backups"]["count"] == 1
    assert body["backups"]["items"][0]["name"] == "backup.tar"
    assert "version" in body


def test_status_ignores_query_params_for_paths(make_settings):
    client = TestClient(create_app(make_settings()))
    response = client.get("/api/status?path=/etc", headers={"Authorization": AUTH})
    assert response.status_code == 200
    assert response.json()["share"]["path"] == str(make_settings().data_dir)


def test_frontend_and_pwa_assets_are_served(make_settings):
    client = TestClient(create_app(make_settings()))
    root = client.get("/")
    assert root.status_code == 200
    assert "HA Backup Server" in root.text
    assert root.headers["x-frame-options"] == "DENY"
    assert client.get("/manifest.webmanifest").status_code == 200
    assert client.get("/sw.js").status_code == 200
    assert client.get("/assets/app.js").status_code == 200


def test_api_docs_are_disabled(make_settings):
    client = TestClient(create_app(make_settings()))
    assert client.get("/docs").status_code == 404
    assert client.get("/openapi.json").status_code == 404


def test_missing_frontend_returns_503(make_settings, tmp_path: Path):
    client = TestClient(create_app(make_settings(frontend_dist=tmp_path / "missing")))
    assert client.get("/").status_code == 503
    assert client.get("/api/status", headers={"Authorization": AUTH}).status_code == 200


def test_env_loading():
    from habackup.config import load_settings

    settings = load_settings({
        "HB_PORT": "9001",
        "HB_DATA_DIR": "/tmp/x",
        "HB_SHARE_NAME": "backup",
        "HB_SMB_USER": "user1",
        "HB_AUTH_USER": "boss",
        "HB_AUTH_PASSWORD_HASH": "hash",
        "HB_WARN_HOURS": "12",
        "HB_ERROR_HOURS": "24",
        "HB_MAX_BACKUPS": "5",
        "HB_SERVER_IP": "10.0.0.1",
    })
    assert settings.port == 9001
    assert str(settings.data_dir) == "/tmp/x"
    assert settings.share_name == "backup"
    assert settings.smb_user == "user1"
    assert settings.auth_user == "boss"
    assert settings.auth_password_hash == "hash"
    assert settings.warn_hours == 12
    assert settings.error_hours == 24
    assert settings.max_backups == 5
    assert settings.server_ip == "10.0.0.1"


def test_env_loading_defaults_and_invalid_values():
    from habackup.config import load_settings

    settings = load_settings({"HB_PORT": "quatsch", "HB_MAX_BACKUPS": "0", "HB_ERROR_HOURS": "1"})
    assert settings.port == 8080
    assert settings.max_backups == 200
    assert settings.error_hours == settings.warn_hours
    assert settings.share_name == "habackup"
