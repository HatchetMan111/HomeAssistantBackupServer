from __future__ import annotations

import os
import time
from pathlib import Path

import pytest

from habackup.auth import hash_password
from habackup.config import Settings


@pytest.fixture
def password() -> str:
    return "TestPasswort123"


@pytest.fixture
def data_dir(tmp_path: Path) -> Path:
    data = tmp_path / "ha-backup"
    data.mkdir()
    return data


@pytest.fixture
def frontend_dist(tmp_path: Path) -> Path:
    dist = tmp_path / "dist"
    dist.mkdir()
    (dist / "index.html").write_text("<!doctype html><title>HA Backup Server</title>", encoding="utf-8")
    (dist / "manifest.webmanifest").write_text('{"name":"HA Backup Server"}', encoding="utf-8")
    (dist / "sw.js").write_text("self.addEventListener('fetch', () => {});", encoding="utf-8")
    (dist / "assets").mkdir()
    (dist / "assets" / "app.js").write_text("console.log('ok')", encoding="utf-8")
    return dist


@pytest.fixture
def make_settings(data_dir: Path, frontend_dist: Path, password: str):
    def _make(**overrides) -> Settings:
        values = dict(
            port=8080,
            data_dir=data_dir,
            share_name="habackup",
            smb_user="habackup",
            auth_user="admin",
            auth_password_hash=hash_password(password, iterations=1000),
            frontend_dist=frontend_dist,
            server_ip="192.168.1.50",
            warn_hours=36.0,
            error_hours=168.0,
            max_backups=200,
        )
        values.update(overrides)
        return Settings(**values)

    return _make


@pytest.fixture
def settings(make_settings: Settings) -> Settings:
    return make_settings()


def touch_backup(data_dir: Path, name: str, size: int, age_seconds: float, now: float | None = None) -> Path:
    now = time.time() if now is None else now
    path = data_dir / name
    path.write_bytes(b"x" * size)
    mtime = now - age_seconds
    os.utime(path, (mtime, mtime))
    return path
