# ChronoSort (`icloud-photos-sort-fix`)

[中文说明](README.md) · [Download macOS App (Releases)](https://github.com/shinryuovo/ChronoSort/releases) · [Changelog](CHANGELOG.md)

Fix out-of-order iPhone photo libraries after bulk imports or device migrations so that **iOS Photos ("Date Added")** and **third-party default photo pickers (WeChat, Douyin/TikTok, etc. "Recents")** naturally sort by true capture time — **without** relying on custom albums, re-importing photos, losing metadata, or clearing app caches.

Available in two zero-dependency, 100% local forms:
- **Native macOS SwiftUI App (`ChronoSort.app`)** — streamlined 5-step GUI with safety gates, hardware-bound local encrypted archives, and safe pause. Download from [Releases](https://github.com/shinryuovo/ChronoSort/releases) or build from [`macos-app/`](macos-app/README.md).
- **Python CLI** — lightweight terminal workflow documented below.

> **Platform Note**: Requires a **Mac** with **iCloud Photos** enabled (macOS 14+ for the native app). Windows is not supported because iCloud for Windows has neither `Photos.sqlite` nor Apple's PhotoKit framework.

---

> [!CAUTION]
> **Important Risk Disclaimer — Read Before Running**
>
> 1. Step 1 (`align`) modifies `ZASSET.ZADDEDDATE` directly in macOS `Photos.sqlite`. **This is NOT supported by Apple** and carries risks of database corruption, sync conflicts, or cloud overwrites. **Use strictly at your own risk.**
> 2. **Make a complete offline backup first** (e.g., Time Machine or a full copy of `Photos Library.photoslibrary` and original media). Copying `.sqlite` alone is **not** a photo backup and cannot roll back iCloud state.
> 3. **Never write to `store.cloudphotodb`** (this tool opens it strictly read-only). Never write to `Photos.sqlite` while `Photos.app` is running.
> 4. Internal Apple database schemas and `CPLAssetChange` binary plist fields may change across macOS/iOS versions. Always run a **1-photo probe** end-to-end and verify on iPhone before processing batches.

---

## Why Naive Fixes Fail & How This Works

1. **The Root Cause**: iOS assets have both `creationDate` and `addedDate`. The system Library "Date Added" view and many third-party default pickers ("Recents" / `SmartAlbumUserLibrary`) sort by `addedDate`. Bulk imports stamp years-old photos with the import date, scattering them into the wrong position.
2. **Why Editing `Photos.sqlite` Alone Doesn't Sync**: Updating `ZASSET.ZADDEDDATE = ZDATECREATED` in macOS `Photos.sqlite` immediately fixes local Mac ordering, **but raw SQLite writes do not enqueue CloudKit uploads in `cloudphotod`** — so iCloud and your iPhone never receive the updated `addedDate`.
3. **The Two-Step Breakthrough**:
   - **Step 1 (`align`)**: Quit `Photos.app`, save a local metadata baseline (`.state/baseline.json`, `0600`), and align `ZASSET.ZADDEDDATE = ZDATECREATED` inside an atomic SQLite transaction (leaving `ZDATECREATED` and original files untouched).
   - **Step 2 (`sync`)**: Reopen `Photos.app` and use Apple's official **PhotoKit** (`PHAssetChangeRequest`) to briefly toggle `favorite` in small batches. This causes macOS to emit legitimate `CPLAssetChange` records that carry the updated `addedDate` to iCloud. After verifying `confirmed=1` in local `store.cloudphotodb` (strictly **read-only**), the tool restores every asset's exact original `favorite` state.

---

## Requirements

- A **Mac** signed into the same Apple Account with **iCloud Photos** enabled
- Python 3.9+ (built-in `python3`, **zero external dependencies**)
- macOS Privacy permissions for your terminal:
  - **Full Disk Access** (to access `~/Pictures/Photos Library.photoslibrary`)
  - **Photos** permission (for `osascript` / PhotoKit favorite toggling)
- Full offline backup of your Photos Library

---

## Recommended Workflow

Local runtime files (`baseline.json`, `sync.lock`, `pending.json`) are kept in `.state/` (gitignored, `0600`).

### 0. Read-Only Audit

```bash
# Inspect Photos.sqlite, read-only local cloudCache, and the 4 sync queues
python3 scripts/icloud_photos_sort.py inspect

# Count adjacent creationDate inversions in macOS PhotoKit User Library (subtype 209)
python3 scripts/icloud_photos_sort.py order
```

### 1. Dry-Run Preview (Read-Only)

```bash
python3 scripts/icloud_photos_sort.py align
```

Pick one clearly misplaced older photo UUID as your **single-photo probe**.

### 2. Single-Photo Probe End-to-End

1. Quit `Photos.app` completely (`Cmd+Q`).
2. Align only the probe UUID:

```bash
python3 scripts/icloud_photos_sort.py align \
  --uuid <PROBE_UUID> \
  --apply \
  --backup-confirmed \
  --i-understand-risks
```

3. Reopen `Photos.app`, then trigger sync for that single probe and restore its favorite state:

```bash
python3 scripts/icloud_photos_sort.py sync --uuid <PROBE_UUID> --limit 1 --dry-run
python3 scripts/icloud_photos_sort.py sync --uuid <PROBE_UUID> --limit 1
```

4. Check `python3 scripts/icloud_photos_sort.py inspect` and verify on your iPhone before continuing.

### 3. Pilot Batch → Full Batch Run

1. Quit `Photos.app` and align all remaining mismatched assets:

```bash
python3 scripts/icloud_photos_sort.py align \
  --all \
  --apply \
  --backup-confirmed \
  --i-understand-risks
```

2. Reopen `Photos.app`, run a 20-item pilot batch, then run the rest (`--limit 0` = all remaining):

```bash
python3 scripts/icloud_photos_sort.py sync --limit 20 --batch-size 20
python3 scripts/icloud_photos_sort.py sync --limit 0 --batch-size 20
```

> Crash-safe recovery: if interrupted mid-batch, the next `sync` invocation automatically restores any pending batch recorded in `.state/pending.json` back to its original `favorite` state before proceeding.

---

## iPhone Verification & Important UI Refresh Gotcha

> [!IMPORTANT]
> **If iPhone shows "Just Synced" yet "Date Added" still looks unsorted:**
>
> Give iOS a few minutes after initial sync completion, then **force-quit and reopen the iOS Photos app**. Do **not** re-run Mac batches or toggle iCloud Photos off/on. In testing, relaunching the iOS Photos app immediately refreshed the updated `addedDate` order across system Library and third-party pickers.

Verify across all surfaces (do not equate Mac `cloudCache` confirmation with iPhone completion):
1. **Mac**: `inspect` reports all local dates aligned, original capture dates unchanged, favorites restored, all 4 sync queues at `0`, and `PRAGMA quick_check == ok`.
2. **iPhone Photos Library**: Open the sort menu and confirm **Date Added + All Items** is selected (checking "Date Captured" alone does not prove `addedDate` updated). Compare neighbors around the former import-date clump and your probe photo against "Date Captured".
3. **Third-party default pickers** (WeChat / Douyin / etc.): Check the default "Recents" picker directly without switching to custom albums.

---

## Running Unit Tests

Tests use synthetic temporary SQLite databases and **never** touch your real Photos Library:

```bash
python3 -m unittest discover -s tests -v
```

## License

[MIT License](LICENSE)
