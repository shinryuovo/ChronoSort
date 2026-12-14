"""CLI for auditing, aligning, and triggering iCloud Photos addedDate sync on macOS."""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, List

from .photos_db import (
    DEFAULT_LIBRARY_PATH,
    AssetRow,
    align_added_dates,
    cloud_db_path,
    connect_readonly,
    core_data_to_local_str,
    dates_close,
    is_process_running,
    load_active_assets,
    load_baseline,
    load_cloud_cache,
    photos_sqlite_path,
    quick_check,
    read_last_sync_local,
    read_sync_queues,
    save_baseline,
)

JXA_DIR = Path(__file__).resolve().parent / "jxa"
DEFAULT_STATE_DIR = Path(".state")


def _log(*args: object) -> None:
    print(time.strftime("[%H:%M:%S]"), *args, flush=True)


def _baseline_file(state_dir: Path) -> Path:
    return state_dir / "baseline.json"


def _pending_file(state_dir: Path) -> Path:
    return state_dir / "pending.json"


def _lock_file(state_dir: Path) -> Path:
    return state_dir / "sync.lock"


def cmd_inspect(args: argparse.Namespace) -> int:
    library = Path(args.library).expanduser()
    state_dir = Path(args.state_dir)
    baseline_path = _baseline_file(state_dir)
    pending_path = _pending_file(state_dir)
    lock_path = _lock_file(state_dir)

    if lock_path.exists():
        with lock_path.open("r") as f:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                print("Sync lock: idle (not running)")
            except BlockingIOError:
                print("Sync lock: ACTIVE (a sync process is currently running!)")

    if pending_path.exists():
        pending_ids = json.loads(pending_path.read_text(encoding="utf-8"))
        print(f"Pending recovery batch: {len(pending_ids)} item(s)")

    p_conn = connect_readonly(photos_sqlite_path(library))
    c_conn = connect_readonly(cloud_db_path(library))
    try:
        local = load_active_assets(p_conn)
        guids = {row.cloud_guid for row in local.values() if row.cloud_guid}
        cache = load_cloud_cache(c_conn, guids)
        queues = read_sync_queues(c_conn)
        last_sync = read_last_sync_local(library)
        integrity = quick_check(p_conn)

        local_aligned = sum(
            dates_close(r.date_added, r.date_created, tol=1e-9) for r in local.values()
        )
        local_mismatched = len(local) - local_aligned
        cache_matched = sum(
            r.cloud_guid in cache
            and dates_close(cache[r.cloud_guid].date_added, r.date_created, tol=0.001)
            for r in local.values()
        )
        cache_mismatched = sum(
            r.cloud_guid in cache
            and not dates_close(cache[r.cloud_guid].date_added, r.date_created, tol=0.001)
            for r in local.values()
        )

        print(f"Library: {library}")
        print(f"Active visible assets (with creationDate): {len(local)}")
        print(f"Local ZADDEDDATE == ZDATECREATED: {local_aligned} (mismatched: {local_mismatched})")
        print(
            f"iCloud local cache (confirmed=1): {len(cache)} | "
            f"matched (<1ms): {cache_matched} | mismatched (>1ms): {cache_mismatched}"
        )

        if baseline_path.exists():
            base = load_baseline(baseline_path)
            cap_changed = sum(
                u in local and not dates_close(local[u].date_created, b.date_created, tol=1e-9)
                for u, b in base.items()
            )
            fav_changed = sum(
                u in local and local[u].favorite != b.favorite for u, b in base.items()
            )
            cache_fav_restored = sum(
                b.cloud_guid in cache and cache[b.cloud_guid].favorite == b.favorite
                for b in base.values()
            )
            print(
                f"Baseline ({len(base)} items): "
                f"local capture changed={cap_changed}, "
                f"local favorite diff={fav_changed}, "
                f"cache favorite matched={cache_fav_restored}/{len(base)}"
            )
        else:
            print(f"Baseline: not recorded yet ({baseline_path})")

        print(
            "Sync queues: "
            + ", ".join(f"{name}={count}" for name, count in queues.items())
        )
        print(f"Last Mac iCloud sync: {last_sync or 'unknown'}")
        print(f"Photos.sqlite quick_check: {integrity}")
        return 0
    finally:
        p_conn.close()
        c_conn.close()


def cmd_order(args: argparse.Namespace) -> int:
    script = JXA_DIR / "check_order.js"
    proc = subprocess.run(
        ["osascript", "-l", "JavaScript", str(script)],
        capture_output=True,
        text=True,
        timeout=120,
    )
    if proc.returncode != 0:
        print(f"Error running PhotoKit order check:\n{proc.stderr}", file=sys.stderr)
        return proc.returncode

    lines = [ln for ln in proc.stdout.splitlines() if ln.strip()]
    inversions = 0
    prev_created = None
    for ln in lines:
        parts = ln.split("\t")
        if not parts[0]:
            continue
        cur_created = float(parts[0])
        if prev_created is not None and prev_created > cur_created:
            inversions += 1
        prev_created = cur_created

    print(f"PhotoKit SmartAlbumUserLibrary (209) assets: {len(lines)}")
    print(f"Adjacent creationDate inversions: {inversions}")
    return 0


def cmd_align(args: argparse.Namespace) -> int:
    library = Path(args.library).expanduser()
    state_dir = Path(args.state_dir)
    db_path = photos_sqlite_path(library)
    uuids = args.uuid if args.uuid else None

    if args.apply:
        if not args.i_understand_risks or not args.backup_confirmed:
            print(
                "Refusing to modify Photos.sqlite without BOTH "
                "--backup-confirmed and --i-understand-risks.\n"
                "Run without --apply first for a safe read-only dry-run.",
                file=sys.stderr,
            )
            return 2

        if is_process_running("Photos"):
            print(
                "Refusing to write while Photos.app is running. "
                "Please quit Photos completely (Cmd+Q) and try again.",
                file=sys.stderr,
            )
            return 2

        if not uuids and not args.all:
            print(
                "Specify either --uuid <UUID> (recommended for 1-photo probe) or --all.",
                file=sys.stderr,
            )
            return 2

        baseline_path = _baseline_file(state_dir)
        if not baseline_path.exists():
            ro_conn = connect_readonly(db_path)
            try:
                assets = load_active_assets(ro_conn)
            finally:
                ro_conn.close()
            save_baseline(baseline_path, assets)
            print(f"Saved pre-change metadata baseline ({len(assets)} items) to {baseline_path}")

    count, samples = align_added_dates(db_path, uuids=uuids, apply=args.apply)
    mode = "APPLIED" if args.apply else "DRY-RUN (no changes written)"
    print(f"[{mode}] Target mismatched assets: {count}")
    for row in samples:
        print(
            f"  UUID={row.uuid} | "
            f"created={core_data_to_local_str(row.date_created)} | "
            f"added={core_data_to_local_str(row.date_added)}"
        )
    if not args.apply and count > 0:
        print(
            "\nNext step (probe 1 photo first): pick one UUID above, quit Photos.app, "
            "back up your full Photos Library, then re-run with:\n"
            "  --uuid <UUID> --apply --backup-confirmed --i-understand-risks"
        )
    return 0


def _toggle_favorites(uuids: List[str], target_fav: int, library: Path) -> None:
    script = JXA_DIR / "toggle_favorite.js"
    db_path = photos_sqlite_path(library)
    for _ in range(3):
        conn = connect_readonly(db_path)
        try:
            local = load_active_assets(conn)
        finally:
            conn.close()
        todo = [u for u in uuids if local[u].favorite != target_fav]
        if not todo:
            return
        proc = subprocess.run(
            ["osascript", "-l", "JavaScript", str(script), str(target_fav), *todo],
            capture_output=True,
            text=True,
            timeout=120,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"toggle_favorite.js failed: {proc.stderr.strip()[:300]}")
        time.sleep(1.0)

    conn = connect_readonly(db_path)
    try:
        local = load_active_assets(conn)
    finally:
        conn.close()
    remaining = [u for u in uuids if local[u].favorite != target_fav]
    if remaining:
        raise RuntimeError(f"Local favorite state failed to settle for {len(remaining)} item(s)")


def _wait_cloud_cache(
    uuids: List[str],
    base: Dict[str, AssetRow],
    target_fav: int,
    stage: str,
    library: Path,
    timeout_sec: int,
) -> int:
    targets = {
        base[u].cloud_guid: base[u].date_created
        for u in uuids
        if base[u].cloud_guid is not None
    }
    if len(targets) != len(uuids):
        raise RuntimeError("Some selected assets have no ZCLOUDASSETGUID (not synced to iCloud).")

    start = time.monotonic()
    last_log = -100.0
    c_path = cloud_db_path(library)

    while True:
        c_conn = connect_readonly(c_path)
        try:
            cc = load_cloud_cache(c_conn, targets.keys())
            got_fav = sum(v.favorite == target_fav for v in cc.values())
            got_dates = sum(
                dates_close(v.date_added, targets[guid], tol=0.001)
                for guid, v in cc.items()
            )
            push_q = int(c_conn.execute("SELECT COUNT(*) FROM pushRepository").fetchone()[0])
        finally:
            c_conn.close()

        elapsed = time.monotonic() - start
        if got_fav == len(uuids) or elapsed - last_log >= 30.0:
            _log(
                f"{stage}: batch={len(uuids)} fav_confirmed={got_fav}/{len(uuids)} "
                f"dates_matched={got_dates}/{len(uuids)} pushRepository={push_q}"
            )
            last_log = elapsed

        if got_fav == len(uuids):
            return got_dates
        if elapsed > timeout_sec:
            raise TimeoutError(
                f"Timed out after {timeout_sec}s waiting for iCloud local cache confirmation "
                f"(stage={stage}, confirmed={got_fav}/{len(uuids)})."
            )
        time.sleep(4.0)


def _recover_pending(
    pending_path: Path,
    base: Dict[str, AssetRow],
    library: Path,
    timeout_sec: int,
) -> None:
    if not pending_path.exists():
        return
    uuids: List[str] = json.loads(pending_path.read_text(encoding="utf-8"))
    if not uuids:
        pending_path.unlink(missing_ok=True)
        return

    orig_fav = base[uuids[0]].favorite
    if not all(base[u].favorite == orig_fav for u in uuids):
        raise RuntimeError("Mixed favorite states inside pending recovery batch.")

    _log(f"Restoring original favorite={orig_fav} for {len(uuids)} item(s)...")
    _toggle_favorites(uuids, orig_fav, library)
    dates_matched = _wait_cloud_cache(uuids, base, orig_fav, "restore", library, timeout_sec)
    pending_path.replace(pending_path.with_name("last-restored.json"))
    if dates_matched != len(uuids):
        raise RuntimeError(
            f"Date mismatch in cloudCache after restore: {dates_matched}/{len(uuids)} matched."
        )


def cmd_sync(args: argparse.Namespace) -> int:
    library = Path(args.library).expanduser()
    state_dir = Path(args.state_dir)
    state_dir.mkdir(parents=True, exist_ok=True)
    os.umask(0o077)

    baseline_path = _baseline_file(state_dir)
    if not baseline_path.exists():
        print(
            f"Baseline file not found at {baseline_path}. "
            "Run `align` (or create a baseline before modifying Photos.sqlite) first.",
            file=sys.stderr,
        )
        return 2

    with _lock_file(state_dir).open("w") as lock_f:
        try:
            fcntl.flock(lock_f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Another sync process is already running. Aborting.", file=sys.stderr)
            return 2

        return _run_sync_locked(args, library, state_dir, baseline_path)


def _run_sync_locked(
    args: argparse.Namespace,
    library: Path,
    state_dir: Path,
    baseline_path: Path,
) -> int:
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))

    base = load_baseline(baseline_path)
    pending_path = _pending_file(state_dir)

    if not args.dry_run:
        _recover_pending(pending_path, base, library, args.timeout)

    p_conn = connect_readonly(photos_sqlite_path(library))
    c_conn = connect_readonly(cloud_db_path(library))
    try:
        cur = load_active_assets(p_conn)
        guids = {r.cloud_guid for r in base.values() if r.cloud_guid}
        cc = load_cloud_cache(c_conn, guids)
    finally:
        p_conn.close()
        c_conn.close()

    # Only pick assets whose local ZADDEDDATE already equals ZDATECREATED,
    # whose local favorite equals baseline, and whose cloudCache date still lags.
    todo: List[str] = []
    for u, b in base.items():
        if u not in cur or not b.cloud_guid or b.cloud_guid not in cc:
            continue
        if not dates_close(cur[u].date_added, b.date_created, tol=1e-9):
            continue
        if cur[u].favorite != b.favorite or cc[b.cloud_guid].favorite != b.favorite:
            continue
        if not dates_close(cc[b.cloud_guid].date_added, b.date_created, tol=0.001):
            todo.append(u)

    if args.uuid:
        requested = set(args.uuid)
        todo = [u for u in todo if u in requested]

    _log(f"Eligible items needing iCloud sync trigger: {len(todo)}")
    if args.dry_run:
        limit = len(todo) if args.limit == 0 else min(args.limit, len(todo))
        _log(f"[DRY-RUN] Would process up to {limit} item(s) in batches of {args.batch_size}.")
        for u in todo[:5]:
            _log(
                f"  sample UUID={u} fav={base[u].favorite} "
                f"target={core_data_to_local_str(base[u].date_created)}"
            )
        return 0

    if not todo:
        _log("Nothing to do — all aligned items already match in local cloudCache.")
        return 0

    remaining_quota = len(todo) if args.limit == 0 else args.limit
    processed = 0

    for orig_fav in (0, 1):
        group = [u for u in todo if base[u].favorite == orig_fav]
        while group and remaining_quota > 0:
            n = min(remaining_quota, args.batch_size, len(group))
            batch = group[:n]
            group = group[n:]
            remaining_quota -= n

            tmp = pending_path.with_suffix(".tmp")
            tmp.write_text(json.dumps(batch), encoding="utf-8")
            os.chmod(tmp, 0o600)
            tmp.replace(pending_path)

            try:
                _log(f"Toggling batch of {n} item(s): favorite {orig_fav} -> {1 - orig_fav}")
                _toggle_favorites(batch, 1 - orig_fav, library)
                _wait_cloud_cache(batch, base, 1 - orig_fav, "trigger", library, args.timeout)
            finally:
                _recover_pending(pending_path, base, library, args.timeout)

            processed += n
            _log(f"Batch complete. Total processed this run: {processed}")

    _log("All requested batches completed and restored cleanly.")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="icloud-photos-sort",
        description=(
            "Audit, align, and trigger iCloud Photos sync for addedDate == creationDate "
            "on macOS. Unofficial tool — ALWAYS back up your Photos Library first."
        ),
    )
    parser.add_argument(
        "--library",
        default=str(DEFAULT_LIBRARY_PATH),
        help="Path to Photos Library.photoslibrary (default: ~/Pictures/Photos Library.photoslibrary)",
    )
    parser.add_argument(
        "--state-dir",
        default=str(DEFAULT_STATE_DIR),
        help="Directory for local baseline/lock/recovery metadata (default: ./.state)",
    )

    sub = parser.add_subparsers(dest="command", required=True)

    p_inspect = sub.add_parser(
        "inspect",
        help="Read-only audit of Photos.sqlite, local cloudCache, and sync queues.",
    )
    p_inspect.set_defaults(func=cmd_inspect)

    p_order = sub.add_parser(
        "order",
        help="Read-only PhotoKit check for adjacent creationDate inversions in User Library.",
    )
    p_order.set_defaults(func=cmd_order)

    p_align = sub.add_parser(
        "align",
        help="Step 1: Preview or align ZASSET.ZADDEDDATE = ZDATECREATED in Photos.sqlite (dry-run by default).",
    )
    p_align.add_argument(
        "--uuid",
        action="append",
        help="Target specific asset UUID(s) (recommended for 1-photo probe first).",
    )
    p_align.add_argument(
        "--all",
        action="store_true",
        help="Target all active mismatched assets (only after probe succeeds).",
    )
    p_align.add_argument(
        "--apply",
        action="store_true",
        help="Actually write changes to Photos.sqlite (omit for safe dry-run).",
    )
    p_align.add_argument(
        "--backup-confirmed",
        action="store_true",
        help="Confirm you have a complete offline backup of your Photos Library.",
    )
    p_align.add_argument(
        "--i-understand-risks",
        action="store_true",
        help="Confirm you understand writing Photos.sqlite is unsupported by Apple.",
    )
    p_align.set_defaults(func=cmd_align)

    p_sync = sub.add_parser(
        "sync",
        help="Step 2: Trigger iCloud sync via PhotoKit favorite toggles in small batches and restore.",
    )
    p_sync.add_argument(
        "--limit",
        type=int,
        default=1,
        help="Max items to process in this run (default: 1 for single-photo probe; 0 = all remaining).",
    )
    p_sync.add_argument(
        "--batch-size",
        type=int,
        default=20,
        help="Items per favorite-toggle batch (default: 20).",
    )
    p_sync.add_argument(
        "--uuid",
        action="append",
        help="Restrict sync trigger to specific asset UUID(s).",
    )
    p_sync.add_argument(
        "--timeout",
        type=int,
        default=360,
        help="Seconds to wait for cloudCache confirmation per batch (default: 360).",
    )
    p_sync.add_argument(
        "--dry-run",
        action="store_true",
        help="Preview eligible items without modifying anything.",
    )
    p_sync.set_defaults(func=cmd_sync)

    return parser


def main(argv: List[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
