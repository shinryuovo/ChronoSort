"""Core read-only and guarded SQLite / iCloud Photos cache helpers.

Notes:
- `store.cloudphotodb` is ALWAYS opened read-only (`mode=ro`). Never write to it.
- Core Data timestamps are seconds since 2001-01-01 00:00:00 UTC.
"""

from __future__ import annotations

import datetime
import json
import os
import plistlib
import sqlite3
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

CORE_DATA_EPOCH_OFFSET = 978307200  # 2001-01-01T00:00:00Z in Unix epoch seconds
DEFAULT_LIBRARY_PATH = Path.home() / "Pictures" / "Photos Library.photoslibrary"
QUEUE_TABLES = (
    "pushRepository",
    "pullQueue",
    "recordComputeStatePushQueue",
    "quarantinedRecords",
)

ACTIVE_ASSET_SQL = """
SELECT ZUUID, ZCLOUDASSETGUID, ZFAVORITE, ZDATECREATED, ZADDEDDATE
FROM ZASSET
WHERE ZHIDDEN = 0
  AND ZTRASHEDSTATE = 0
  AND ZDATECREATED IS NOT NULL
"""


@dataclass(frozen=True)
class AssetRow:
    uuid: str
    cloud_guid: Optional[str]
    favorite: int
    date_created: float
    date_added: Optional[float]


@dataclass(frozen=True)
class CloudCacheEntry:
    favorite: int
    date_added: Optional[float]
    asset_date: Optional[float]


def core_data_to_local_str(ts: Optional[float]) -> str:
    """Format a Core Data timestamp (since 2001-01-01 UTC) in local timezone."""
    if ts is None:
        return "None"
    dt_utc = datetime.datetime.fromtimestamp(
        ts + CORE_DATA_EPOCH_OFFSET, tz=datetime.timezone.utc
    )
    return dt_utc.astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")


def photos_sqlite_path(library: Path) -> Path:
    return library / "database" / "Photos.sqlite"


def cloud_sync_dir(library: Path) -> Path:
    return library / "resources" / "cpl" / "cloudsync.noindex"


def cloud_db_path(library: Path) -> Path:
    return cloud_sync_dir(library) / "storage" / "store.cloudphotodb"


def sync_status_plist_path(library: Path) -> Path:
    return cloud_sync_dir(library) / "syncstatus.plist"


def connect_readonly(path: Path) -> sqlite3.Connection:
    if not path.exists():
        raise FileNotFoundError(f"Database not found: {path}")
    return sqlite3.connect(f"{path.resolve().as_uri()}?mode=ro", uri=True)


def connect_readwrite(path: Path) -> sqlite3.Connection:
    if not path.exists():
        raise FileNotFoundError(f"Database not found: {path}")
    return sqlite3.connect(str(path.resolve()), timeout=30.0)


def load_active_assets(conn: sqlite3.Connection) -> Dict[str, AssetRow]:
    rows: Dict[str, AssetRow] = {}
    for uuid, guid, fav, created, added in conn.execute(ACTIVE_ASSET_SQL):
        rows[uuid] = AssetRow(
            uuid=uuid,
            cloud_guid=guid,
            favorite=int(bool(fav)),
            date_created=float(created),
            date_added=None if added is None else float(added),
        )
    return rows


def load_cloud_cache(
    cloud_conn: sqlite3.Connection, guids: Optional[Iterable[str]] = None
) -> Dict[str, CloudCacheEntry]:
    """Read confirmed CPLAssetChange records from store.cloudphotodb (read-only)."""
    target_set = set(guids) if guids is not None else None
    result: Dict[str, CloudCacheEntry] = {}
    query = (
        "SELECT identifier, serializedRecord FROM cloudCache "
        "WHERE class = 'CPLAssetChange' AND confirmed = 1"
    )
    for identifier, blob in cloud_conn.execute(query):
        if target_set is not None and identifier not in target_set:
            continue
        payload = plistlib.loads(blob).get("p", {})
        add_val = payload.get("add")
        asdt_val = payload.get("asdt")
        result[identifier] = CloudCacheEntry(
            favorite=int(bool(payload.get("fav"))),
            date_added=None if add_val is None else float(add_val),
            asset_date=None if asdt_val is None else float(asdt_val),
        )
    return result


def read_sync_queues(cloud_conn: sqlite3.Connection) -> Dict[str, int]:
    counts: Dict[str, int] = {}
    for table in QUEUE_TABLES:
        counts[table] = int(cloud_conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0])
    return counts


def read_last_sync_local(library: Path) -> Optional[str]:
    plist_path = sync_status_plist_path(library)
    if not plist_path.exists():
        return None
    with plist_path.open("rb") as f:
        data = plistlib.load(f)
    last_sync = data.get("lastSyncDate")
    if isinstance(last_sync, datetime.datetime):
        if last_sync.tzinfo is None:
            last_sync = last_sync.replace(tzinfo=datetime.timezone.utc)
        return last_sync.astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")
    return None


def quick_check(conn: sqlite3.Connection) -> str:
    row = conn.execute("PRAGMA quick_check").fetchone()
    return str(row[0]) if row else "unknown"


def is_process_running(name: str) -> bool:
    proc = subprocess.run(["pgrep", "-x", name], capture_output=True, text=True)
    return proc.returncode == 0


def dates_close(a: Optional[float], b: Optional[float], tol: float = 0.001) -> bool:
    if a is None or b is None:
        return False
    return abs(a - b) < tol


def save_baseline(baseline_path: Path, assets: Dict[str, AssetRow]) -> None:
    baseline_path.parent.mkdir(parents=True, exist_ok=True)
    os.umask(0o077)
    data = {
        uuid: {
            "cloud_guid": row.cloud_guid,
            "favorite": row.favorite,
            "date_created": row.date_created,
            "old_date_added": row.date_added,
        }
        for uuid, row in assets.items()
    }
    tmp = baseline_path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(baseline_path)


def load_baseline(baseline_path: Path) -> Dict[str, AssetRow]:
    raw = json.loads(baseline_path.read_text(encoding="utf-8"))
    out: Dict[str, AssetRow] = {}
    for uuid, item in raw.items():
        old_added = item.get("old_date_added")
        out[uuid] = AssetRow(
            uuid=uuid,
            cloud_guid=item.get("cloud_guid"),
            favorite=int(item["favorite"]),
            date_created=float(item["date_created"]),
            date_added=None if old_added is None else float(old_added),
        )
    return out


def align_added_dates(
    db_path: Path,
    uuids: Optional[List[str]] = None,
    apply: bool = False,
) -> Tuple[int, List[AssetRow]]:
    """Preview or update ZASSET.ZADDEDDATE = ZDATECREATED in a single transaction.

    Returns (updated_or_candidate_count, sample_rows).
    """
    conn = connect_readwrite(db_path) if apply else connect_readonly(db_path)
    try:
        assets = load_active_assets(conn)
        if uuids is not None:
            missing = [u for u in uuids if u not in assets]
            if missing:
                raise ValueError(f"UUID(s) not found in active assets: {missing[:5]}")
            candidates = [
                assets[u]
                for u in uuids
                if not dates_close(assets[u].date_added, assets[u].date_created, tol=1e-9)
            ]
        else:
            candidates = [
                row
                for row in assets.values()
                if not dates_close(row.date_added, row.date_created, tol=1e-9)
            ]

        if not apply or not candidates:
            return len(candidates), candidates[:5]

        check_before = quick_check(conn)
        if check_before != "ok":
            raise RuntimeError(f"Pre-write PRAGMA quick_check failed: {check_before}")

        with conn:
            conn.execute("BEGIN IMMEDIATE")
            if uuids is not None:
                conn.executemany(
                    "UPDATE ZASSET SET ZADDEDDATE = ZDATECREATED "
                    "WHERE ZUUID = ? AND ZHIDDEN = 0 AND ZTRASHEDSTATE = 0 "
                    "AND ZDATECREATED IS NOT NULL",
                    [(row.uuid,) for row in candidates],
                )
            else:
                conn.execute(
                    "UPDATE ZASSET SET ZADDEDDATE = ZDATECREATED "
                    "WHERE ZHIDDEN = 0 AND ZTRASHEDSTATE = 0 "
                    "AND ZDATECREATED IS NOT NULL "
                    "AND (ZADDEDDATE IS NULL OR ZADDEDDATE != ZDATECREATED)"
                )

        check_after = quick_check(conn)
        if check_after != "ok":
            raise RuntimeError(f"Post-write PRAGMA quick_check failed: {check_after}")

        return len(candidates), candidates[:5]
    finally:
        conn.close()
