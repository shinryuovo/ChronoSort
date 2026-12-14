"""Unit tests using synthetic temporary SQLite databases (never touches real Photos Library)."""

from __future__ import annotations

import datetime
import io
import plistlib
import sqlite3
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

from src.cli import main as cli_main
from src.photos_db import (
    align_added_dates,
    cloud_db_path,
    connect_readonly,
    load_active_assets,
    load_baseline,
    load_cloud_cache,
    photos_sqlite_path,
    read_last_sync_local,
    read_sync_queues,
    sync_status_plist_path,
)


def create_mock_library(root: Path) -> Path:
    lib = root / "Mock.photoslibrary"
    p_path = photos_sqlite_path(lib)
    c_path = cloud_db_path(lib)
    s_path = sync_status_plist_path(lib)
    p_path.parent.mkdir(parents=True, exist_ok=True)
    c_path.parent.mkdir(parents=True, exist_ok=True)

    # Create mock Photos.sqlite
    with sqlite3.connect(p_path) as conn:
        conn.execute(
            """
            CREATE TABLE ZASSET (
                Z_PK INTEGER PRIMARY KEY,
                ZUUID TEXT,
                ZCLOUDASSETGUID TEXT,
                ZFAVORITE INTEGER,
                ZDATECREATED REAL,
                ZADDEDDATE REAL,
                ZHIDDEN INTEGER,
                ZTRASHEDSTATE INTEGER
            )
            """
        )
        conn.executemany(
            "INSERT INTO ZASSET VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            [
                # Mismatched non-favorite (old capture, newer added)
                (1, "UUID-1", "GUID-1", 0, 700000000.0, 780000000.0, 0, 0),
                # Mismatched favorite
                (2, "UUID-2", "GUID-2", 1, 710000000.0, 780000000.0, 0, 0),
                # Already aligned
                (3, "UUID-3", "GUID-3", 0, 750000000.0, 750000000.0, 0, 0),
                # Hidden item (must be ignored)
                (4, "UUID-4", "GUID-4", 0, 690000000.0, 780000000.0, 1, 0),
                # Trashed item (must be ignored)
                (5, "UUID-5", "GUID-5", 0, 680000000.0, 780000000.0, 0, 1),
            ],
        )

    # Create mock store.cloudphotodb
    with sqlite3.connect(c_path) as conn:
        conn.execute(
            """
            CREATE TABLE cloudCache (
                identifier TEXT PRIMARY KEY,
                class TEXT,
                confirmed INTEGER,
                serializedRecord BLOB
            )
            """
        )
        for t in (
            "pushRepository",
            "pullQueue",
            "recordComputeStatePushQueue",
            "quarantinedRecords",
        ):
            conn.execute(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY)")

        records = [
            ("GUID-1", "CPLAssetChange", 1, {"p": {"fav": False, "add": 780000000.0, "asdt": 700000000.0}}),
            ("GUID-2", "CPLAssetChange", 1, {"p": {"fav": True, "add": 780000000.0, "asdt": 710000000.0}}),
            ("GUID-3", "CPLAssetChange", 1, {"p": {"fav": False, "add": 750000000.0004, "asdt": 750000000.0}}),
        ]
        conn.executemany(
            "INSERT INTO cloudCache VALUES (?, ?, ?, ?)",
            [
                (ident, cls, conf, plistlib.dumps(obj, fmt=plistlib.FMT_BINARY))
                for ident, cls, conf, obj in records
            ],
        )

    # Create mock syncstatus.plist
    with s_path.open("wb") as f:
        plistlib.dump(
            {"lastSyncDate": datetime.datetime(2025, 1, 15, 12, 0, 0)},
            f,
            fmt=plistlib.FMT_BINARY,
        )

    return lib


class TestPhotosDbAndCli(unittest.TestCase):
    def test_readonly_inspect_and_cloud_cache(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            lib = create_mock_library(Path(td))
            state = Path(td) / ".state"

            p_conn = connect_readonly(photos_sqlite_path(lib))
            c_conn = connect_readonly(cloud_db_path(lib))
            try:
                assets = load_active_assets(p_conn)
                self.assertEqual(set(assets.keys()), {"UUID-1", "UUID-2", "UUID-3"})
                cc = load_cloud_cache(c_conn)
                self.assertEqual(len(cc), 3)
                self.assertEqual(cc["GUID-2"].favorite, 1)
                self.assertEqual(read_sync_queues(c_conn)["pushRepository"], 0)
                self.assertIsNotNone(read_last_sync_local(lib))
            finally:
                p_conn.close()
                c_conn.close()

            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = cli_main(["--library", str(lib), "--state-dir", str(state), "inspect"])
            self.assertEqual(rc, 0)
            out = buf.getvalue()
            self.assertIn("Active visible assets (with creationDate): 3", out)
            self.assertIn("Local ZADDEDDATE == ZDATECREATED: 1 (mismatched: 2)", out)
            self.assertIn("matched (<1ms): 1 | mismatched (>1ms): 2", out)

    def test_align_dry_run_does_not_modify_db(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            lib = create_mock_library(Path(td))
            count, samples = align_added_dates(photos_sqlite_path(lib), apply=False)
            self.assertEqual(count, 2)
            self.assertEqual(len(samples), 2)

            p_conn = connect_readonly(photos_sqlite_path(lib))
            try:
                assets = load_active_assets(p_conn)
                self.assertEqual(assets["UUID-1"].date_added, 780000000.0)
            finally:
                p_conn.close()

    def test_align_probe_and_sync_dry_run(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            lib = create_mock_library(Path(td))
            state = Path(td) / ".state"

            # Apply to single probe UUID-1 via CLI
            buf = io.StringIO()
            with patch("src.cli.is_process_running", return_value=False), redirect_stdout(buf):
                rc = cli_main(
                    [
                        "--library",
                        str(lib),
                        "--state-dir",
                        str(state),
                        "align",
                        "--uuid",
                        "UUID-1",
                        "--apply",
                        "--backup-confirmed",
                        "--i-understand-risks",
                    ]
                )
            self.assertEqual(rc, 0)

            # Verify baseline saved and only UUID-1 changed
            base = load_baseline(state / "baseline.json")
            self.assertEqual(base["UUID-1"].date_added, 780000000.0)
            self.assertEqual(base["UUID-2"].favorite, 1)

            p_conn = connect_readonly(photos_sqlite_path(lib))
            try:
                assets = load_active_assets(p_conn)
                self.assertEqual(assets["UUID-1"].date_added, 700000000.0)
                self.assertEqual(assets["UUID-2"].date_added, 780000000.0)
            finally:
                p_conn.close()

            # Sync dry-run should select only UUID-1 (aligned locally, stale in cloudCache)
            buf2 = io.StringIO()
            with redirect_stdout(buf2):
                rc2 = cli_main(
                    [
                        "--library",
                        str(lib),
                        "--state-dir",
                        str(state),
                        "sync",
                        "--limit",
                        "1",
                        "--dry-run",
                    ]
                )
            self.assertEqual(rc2, 0)
            self.assertIn("Eligible items needing iCloud sync trigger: 1", buf2.getvalue())
            self.assertIn("UUID-1", buf2.getvalue())

    def test_align_apply_requires_safety_flags(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            lib = create_mock_library(Path(td))
            rc = cli_main(["--library", str(lib), "align", "--all", "--apply"])
            self.assertEqual(rc, 2)


if __name__ == "__main__":
    unittest.main()
