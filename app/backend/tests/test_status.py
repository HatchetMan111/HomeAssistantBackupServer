from __future__ import annotations

import os
import time
from pathlib import Path

from conftest import touch_backup

from habackup.status import build_health, build_status, disk_usage_for, list_backups


NOW = 1_800_000_000.0


def test_list_backups_sorts_newest_first_and_ignores_hidden(tmp_path: Path):
    data = tmp_path / "data"
    data.mkdir()
    touch_backup(data, "old.tar", 10, age_seconds=7200, now=NOW)
    touch_backup(data, "new.tar", 20, age_seconds=60, now=NOW)
    touch_backup(data, ".hidden.tar", 30, age_seconds=1, now=NOW)
    (data / "subdir").mkdir()
    (data / "subdir" / "nested.tar").write_bytes(b"nested")
    os.symlink(data / "new.tar", data / "link.tar")

    backups = list_backups(data)
    assert [item["name"] for item in backups] == ["new.tar", "old.tar"]
    assert backups[0]["size_bytes"] == 20
    assert backups[0]["modified_ts"] == NOW - 60


def test_list_backups_missing_dir_returns_empty(tmp_path: Path):
    assert list_backups(tmp_path / "missing") == []


def test_build_status_full(make_settings, data_dir: Path):
    touch_backup(data_dir, "auto-1.tar", 1000, age_seconds=3600, now=NOW)
    touch_backup(data_dir, "auto-2.tar", 2000, age_seconds=7200, now=NOW)
    settings = make_settings(max_backups=1)
    status = build_status(
        settings,
        now_ts=NOW,
        samba_state="active",
        disk={"exists": True, "total_bytes": 100, "used_bytes": 60, "free_bytes": 40, "percent_used": 60.0, "percent_free": 40.0},
        server_ip="192.168.1.50",
    )
    assert status["app"] == "habackup"
    assert status["share"] == {
        "name": "habackup",
        "smb_user": "habackup",
        "path": str(data_dir),
        "unc": "\\\\192.168.1.50\\habackup",
    }
    assert status["samba"] == {"service": "smbd", "state": "active", "active": True}
    assert status["storage"]["percent_free"] == 40.0
    assert status["backups"]["count"] == 2
    assert status["backups"]["total_bytes"] == 3000
    assert [item["name"] for item in status["backups"]["items"]] == ["auto-1.tar"]
    assert status["backups"]["items"][0]["age_seconds"] == 3600
    assert status["backups"]["newest"]["name"] == "auto-1.tar"
    assert status["health"]["state"] == "ok"
    assert status["health"]["latest_age_hours"] == 1.0
    assert status["thresholds"] == {"warn_hours": 36.0, "error_hours": 168.0}


def test_build_status_empty_share(make_settings, data_dir: Path):
    status = build_status(
        make_settings(),
        now_ts=NOW,
        samba_state="inactive",
        disk=None,
        server_ip="10.0.0.5",
    )
    assert status["backups"] == {"count": 0, "total_bytes": 0, "newest": None, "items": []}
    assert status["health"]["state"] == "empty"
    assert status["health"]["latest_age_hours"] is None
    assert status["samba"]["active"] is False


def test_health_thresholds():
    def backup(age_hours: float) -> dict:
        return {"name": "b.tar", "size_bytes": 1, "modified_at": "x", "modified_ts": NOW - age_hours * 3600}

    assert build_health([], NOW, 36, 168)["state"] == "empty"
    assert build_health([backup(0.5)], NOW, 36, 168)["state"] == "ok"
    assert build_health([backup(36)], NOW, 36, 168)["state"] == "ok"
    assert build_health([backup(36.1)], NOW, 36, 168)["state"] == "warn"
    assert build_health([backup(168)], NOW, 36, 168)["state"] == "warn"
    assert build_health([backup(168.1)], NOW, 36, 168)["state"] == "error"


def test_disk_usage_handles_missing_path(tmp_path: Path):
    usage = disk_usage_for(tmp_path / "missing")
    assert usage["exists"] is False
    assert usage["total_bytes"] == 0


def test_disk_usage_real_path(tmp_path: Path):
    usage = disk_usage_for(tmp_path)
    assert usage["exists"] is True
    assert usage["total_bytes"] > 0
    assert usage["free_bytes"] >= 0
    assert 0.0 <= usage["percent_used"] <= 100.0


def test_list_backups_ignores_unreadable_stat(monkeypatch, tmp_path: Path):
    data = tmp_path / "data"
    data.mkdir()
    path = data / "broken.tar"
    path.write_bytes(b"x")
    real_scandir = os.scandir

    class FakeEntry:
        name = "broken.tar"

        def is_file(self, follow_symlinks=False):
            return True

        def stat(self, follow_symlinks=False):
            raise OSError("boom")

    class FakeScan:
        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def __iter__(self):
            return iter([FakeEntry()])

    monkeypatch.setattr(os, "scandir", lambda _p: FakeScan())
    assert list_backups(data) == []
    monkeypatch.setattr(os, "scandir", real_scandir)
