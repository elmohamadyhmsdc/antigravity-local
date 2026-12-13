# External Drive Media Backup (Option 2: People/Characters + Unassigned + Unreadable) Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Allow the user to back up **all media on their phone** (scanned, unscanned, and even unreadable/scan-failed files) from the Flutter app to any user-selected PC partition/external hard drive via the paired PC Mobile API server, organized by **People / Characters / Unassigned (Year/Month) / Unreadable_Media**, with durable per-file tracking, SHA-256 verification, chunked resume, move-without-reupload, and an explicit unreadable/failed report.

**Architecture:** The PC Mobile API (`the app/mobile_api/`) exposes a dedicated `/v1/backup/*` router that enumerates Windows drives/partitions, manages a per-drive SQLite WAL ledger (`<Drive>:\<Root>\_backup_meta\ledger.sqlite`), receives resumable chunked uploads directly into `<Drive>:\<Root>\_staging\` (never touching `the app/mobile_workspace/` or `C:\` scratch), verifies SHA-256, and atomically commits files to their organized destination. The Flutter app (`mobile/`) enumerates every MediaStore photo/video (not just scanned albums), computes Option 2 target paths using existing `FolderLayout` / `FolderRoutingPolicy` rules, persists per-item tracking in Drift schema v25 (`ExternalBackupRuns` & `ExternalBackupItems`), runs under `ForegroundServiceCoordinator`, and provides a dedicated External Drive Backup screen linked from `BackupScreen`.

**Tech Stack:** Python 3 (FastAPI, Pydantic, `sqlite3` WAL, `ctypes.windll.kernel32` + `shutil.disk_usage`, `hashlib`), Flutter / Dart (Riverpod, Drift SQLite v25, Dio streaming `binaryUploadBody`, `photo_manager`, `crypto` SHA-256, `ForegroundServiceCoordinator`).

---

## Target Folder Structure on the External Drive (Option 2)

```text
<Drive>:\AntigravityBackup\
├── _backup_meta\
│   ├── ledger.sqlite                   # Authoritative PC SQLite WAL ledger (runs, items, sha256, paths, errors)
│   ├── manifest.json                   # Human-readable summary updated on finalize
│   ├── unreadable_report.json          # Detailed report of scan-failed & device-unreadable files
│   └── db_backups\
│       └── library_YYYYMMDD_HHMMSS.agbackup  # Optional encrypted/plain library DB + crops archive
├── _staging\
│   └── <item_key>.part                 # In-flight resumable chunks; atomically moved on SHA-256 match
├── People\
│   ├── <GroupName>\<PersonName>\       # Named person inside an IdentityGroup
│   ├── <PersonName>\                   # Named person without group
│   └── Shared\
│       ├── <PersonA> & <PersonB>\      # Multi-person pair
│       └── Group\<GroupName>\          # Multi-person within same IdentityGroup
├── Characters\
│   ├── <CharacterName>\                # Named character (person.kind == 'character')
│   └── Shared\                         # Multi-character media
├── Unassigned\
│   ├── YYYY\YYYY-MM\                   # Readable media with no named person/character (by takenAt/modifiedAt)
│   └── Unknown_Date\                   # Readable media with invalid/missing timestamp
└── Unreadable_Media\
    ├── Scan_Failed\                    # AI scan failed (media.scan_status == 'failed'), raw bytes backed up
    │   └── <OriginalSubfolder>\
    └── Corrupted_Or_Raw\               # Missing dimensions / raw fallback / 0-byte files backed up
        └── <OriginalSubfolder>\
```

### Key Design Invariants & Safety Guarantees
1. **Zero Scratch Pollution:** Media bytes stream directly to `<Drive>:\<Root>\_staging\` on the chosen external drive. `the app/mobile_workspace/`, `the app/data/`, and `C:\` temp folders are never used for media backup payloads.
2. **Strict Path & Drive Sandboxing:** Mobile sends only a single drive letter (`A`–`Z`) and a sanitized root folder name (default `AntigravityBackup`). Every `target_rel_path` is validated on the PC (no `..`, no drive prefix, no reserved Windows device names `CON`/`PRN`/`AUX`/`NUL`/`COM1..9`/`LPT1..9`, resolved path verified via `is_relative_to(backup_root)`).
3. **No Overwrites, Smart Relocation (Solves Option 2 Rename/Merge Drift):**
   - Same `(device_id, asset_id)` + matching `(size_bytes, modified_at)` already verified on disk -> **instant skip** (no re-hash on phone, 0 bytes uploaded). If `target_rel_path` changed (person renamed/merged), PC **atomically moves** the file locally on the drive (`status = 'relocated'`, 0 bytes uploaded).
   - Different file (`sha256` differs) colliding with an existing filename -> deterministic suffix `<stem>__<sha8>.<ext>`.
4. **Everything Is Accounted For (Including Unreadable Media):**
   - Phone enumerates **all** MediaStore photos & videos (`isAll` album, `RequestType.common`), not only albums enabled for AI scan.
   - Raw byte extraction fallback chain on Android: `originFile` -> `file` -> `originBytes` -> if Android itself cannot open the bytes, report `POST /v1/backup/runs/{run_id}/unreadable` so it appears in `unreadable_report.json` and the UI's Failed/Unreadable tab.
5. **Graceful Hardware & Network Fault Handling:**
   - `408 upload_stalled` / `409 offset_mismatch` -> auto-resume from server `Upload-Offset`.
   - `507 insufficient_storage` (free space < file size + 256 MiB reserve) -> pauses run cleanly with drive-full banner.
   - `503 drive_disconnected` (USB drive unplugged mid-run) -> pauses run cleanly without corrupting `ledger.sqlite`; user replugs and taps **Resume**.
   - FAT32 detection -> warns user in drive picker if selected drive is FAT32 (4 GiB single-file limit) and flags >4 GiB videos explicitly instead of failing obscurely.

---

## Phase 1: PC Drive Discovery & SQLite Backup Ledger (`the app/mobile_api/`)

### Task 1: Windows Drive / Partition Enumerator & Path Sanitizer

**Files:**
- Create: `the app/mobile_api/backup_drives.py`
- Test: `the app/test_external_backup.py`

**Step 1: Write failing tests for drive listing, FAT32 detection, and path validation**

Create `the app/test_external_backup.py` with unit tests covering:
- `sanitize_root_folder("AntigravityBackup")` -> `"AntigravityBackup"`; rejects `"../evil"`, `"a/b"`, `""`.
- `validate_relative_path("People/Ahmed/IMG_01.jpg")` -> normalized `Path("People/Ahmed/IMG_01.jpg")`.
- `validate_relative_path` rejects `..`, absolute paths `/etc/passwd`, `C:\foo`, Windows reserved names (`People/CON/a.jpg`, `People/NUL.jpg`), and null bytes.
- `disambiguate_path(base_dir, rel_path, sha256)` appends `__<sha8>` when a different file already occupies `rel_path`.
- `list_drives()` returns structured dicts (`letter`, `root_path`, `label`, `fs_type`, `drive_type`, `total_bytes`, `free_bytes`, `is_system`, `has_existing_backup`, `max_file_bytes`) and sets `max_file_bytes = 4294967295` for `FAT32`.

**Step 2: Run test to verify it fails**
Run: `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe -m unittest -v test_external_backup` (with `PYTHONPATH="D:\AndroidScan\gallary\the app"`)
Expected: `ModuleNotFoundError: No module named 'mobile_api.backup_drives'`

**Step 3: Implement `the app/mobile_api/backup_drives.py`**
- Implement `list_drives(root_folder="AntigravityBackup", override_roots=None)`:
  - On Windows (`os.name == "nt"`), use `ctypes.windll.kernel32.GetLogicalDrives()`, `GetDriveTypeW()` (`2=removable`, `3=fixed`, `4=network`; skip `0/1/5/6` unknown/no-root/cdrom/ramdisk), `GetVolumeInformationW()` for volume label + filesystem (`NTFS`, `exFAT`, `FAT32`), and `shutil.disk_usage()`.
  - Identify system drive via `os.environ.get("SystemDrive", "C:")[0].upper()`.
  - Check `(Path(root) / root_folder / "_backup_meta" / "ledger.sqlite").exists()` for `has_existing_backup`.
  - Support `override_roots` (dict of `letter -> Path`) so tests and `ServerContext` can inject isolated temp directories without touching real drives!
- Implement `sanitize_root_folder(name: str) -> str` and `validate_relative_path(rel_path: str) -> Path` and `safe_resolve(backup_root: Path, rel_path: str) -> Path`.
- Implement `disambiguate_path(backup_root: Path, rel_path: Path, sha256: str) -> Path`.

**Step 4: Run test to verify it passes**
Run: `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe -m unittest -v test_external_backup`
Expected: PASS.

---

### Task 2: Authoritative PC Backup Ledger & Staging Store (`backup_store.py`)

**Files:**
- Create: `the app/mobile_api/backup_store.py`
- Test: `the app/test_external_backup.py`

**Step 1: Write failing tests for `BackupLedger`**
Add tests to `the app/test_external_backup.py`:
- Creating a run initializes `_backup_meta/ledger.sqlite`, `_staging/`, and records run metadata.
- `plan_batch(...)` returns:
  - `already_backed_up` when `(device_id, asset_id)` matches `(size_bytes, modified_at)` and the file exists on disk with that size.
  - `relocated` (and moves file on disk!) when `(device_id, asset_id)` or `sha256` matches an existing verified file whose `target_rel_path` changed (e.g. `People/Unknown/` -> `People/Ahmed/`).
  - `need_upload` with `partial_offset` when a `.part` file exists in `_staging/`.
- `commit_staging(...)` verifies SHA-256, handles filename collisions via `disambiguate_path`, atomically moves `.part` -> final path, and marks `status='verified'` in `ledger.sqlite`.
- `record_unreadable(...)` records device-unreadable items and `write_reports(...)` atomically writes `manifest.json` and `unreadable_report.json`.

**Step 2: Run test to verify it fails**
Run: `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe -m unittest -v test_external_backup`
Expected: FAIL (`ModuleNotFoundError`).

**Step 3: Implement `the app/mobile_api/backup_store.py`**
- SQLite schema in `<Drive>:\<Root>\_backup_meta\ledger.sqlite` (`PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;`):
  - `runs (run_id TEXT PRIMARY KEY, device_id TEXT, device_name TEXT, drive_letter TEXT, root_folder TEXT, status TEXT, created_at INTEGER, updated_at INTEGER, finished_at INTEGER)`
  - `backed_up_files (id INTEGER PRIMARY KEY AUTOINCREMENT, device_id TEXT NOT NULL, asset_id TEXT NOT NULL, sha256 TEXT NOT NULL, size_bytes INTEGER NOT NULL, modified_at INTEGER NOT NULL, target_rel_path TEXT NOT NULL, original_rel_path TEXT, file_name TEXT, bucket TEXT NOT NULL, scan_status TEXT, scan_error TEXT, verified_at INTEGER NOT NULL, UNIQUE(device_id, asset_id))`
  - Indexes on `backed_up_files(sha256, size_bytes)` and `backed_up_files(target_rel_path)`.
  - `run_items (run_id TEXT NOT NULL, item_key TEXT NOT NULL, asset_id TEXT NOT NULL, bucket TEXT NOT NULL, target_rel_path TEXT NOT NULL, original_rel_path TEXT, file_name TEXT, size_bytes INTEGER NOT NULL, modified_at INTEGER NOT NULL, sha256 TEXT, status TEXT NOT NULL, error_code TEXT, error_message TEXT, updated_at INTEGER NOT NULL, PRIMARY KEY(run_id, item_key))`
- Deterministic `item_key = hashlib.sha256(f"{device_id}:{asset_id}".encode()).hexdigest()[:32]` so `_staging/<item_key>.part` is always path-safe and resumable across runs.
- `DRIVE_FREE_RESERVE_BYTES = 256 * 1024 * 1024` (256 MiB safety buffer).
- Atomic JSON writers (`write_reports`) using temp file + `os.replace`.

**Step 4: Run test to verify it passes**
Run: `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe -m unittest -v test_external_backup`
Expected: PASS.

---

### Task 3: PC FastAPI Backup Router (`/v1/backup/*`) & OpenAPI Contract

**Files:**
- Create: `the app/mobile_api/routes_backup.py`
- Modify: `the app/mobile_api/app.py` (register `build_backup_router`, add optional `backup_drive_overrides: Optional[Dict[str, Path]] = None` on `ServerContext`)
- Modify: `the app/mobile_api/contract/openapi.yaml` (document all `/v1/backup/*` endpoints & schemas)
- Test: `the app/test_external_backup.py`

**Step 1: Write failing FastAPI TestClient integration tests**
Add tests to `the app/test_external_backup.py` using `create_app(ctx)` + `TestClient`:
- `GET /v1/backup/drives` requires auth (`401` without token, `200` with token, lists injected test drive).
- `POST /v1/backup/runs` creates run on test drive; returns `404 drive_not_found` for unknown drive.
- `POST /v1/backup/runs/{run_id}/plan` returns `need_upload` for new files, `already_backed_up` for already-verified files, and `relocated` when a person was renamed.
- `PUT /v1/backup/runs/{run_id}/items/{item_key}/chunk` supports:
  - Single-shot upload (`201`),
  - Multi-chunk upload (`Content-Range: bytes 0-3/8` -> `202` + `Upload-Offset: 4`, then `4-7/8` -> `201`),
  - Offset mismatch (`409 offset_mismatch` + `Upload-Offset`),
  - Hash mismatch (`422 hash_mismatch`, discards `.part`),
  - Path traversal rejection (`400 bad_request`).
- `POST /v1/backup/runs/{run_id}/unreadable` records device-unreadable item.
- `POST /v1/backup/runs/{run_id}/finalize` writes `manifest.json` & `unreadable_report.json` and returns run summary.
- `PUT /v1/backup/runs/{run_id}/db-backup` saves `.agbackup` file into `_backup_meta/db_backups/`.

**Step 2: Run test to verify it fails**
Run: `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe -m unittest -v test_external_backup`
Expected: FAIL (`404 Not Found` on `/v1/backup/drives`).

**Step 3: Implement `the app/mobile_api/routes_backup.py`, wire into `app.py`, and update `openapi.yaml`**
- Reuse `BODY_IDLE_SECONDS = 30.0`, per-item `asyncio.Lock`, and running `hashlib.sha256` state pattern from `routes_blobs.py`.
- Catch `OSError` / `PermissionError` / missing drive root -> return `503 drive_disconnected` (`retryable=True`) or `507 insufficient_storage` (`retryable=False`) cleanly.
- Run disk/SQLite operations in `run_in_threadpool` so the FastAPI event loop stays responsive to health checks and UI polling.
- Update `the app/mobile_api/contract/openapi.yaml`.

**Step 4: Run tests & OpenAPI contract validator**
Run:
- `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe -m unittest -v test_external_backup`
- `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe "D:\AndroidScan\gallary\the app\mobile_api\contract\validate_contract.py"`
- `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe "D:\AndroidScan\gallary\the app\test_mobile_api_contract.py"`
Expected: All PASS.

---

## Phase 2: Mobile Database Schema (v25) & Option 2 Folder Router (`mobile/`)

### Task 4: Drift Schema v25 (`ExternalBackupRuns` & `ExternalBackupItems`)

**Files:**
- Modify: `mobile/lib/data/db/tables.dart` (add `ExternalBackupRuns` & `ExternalBackupItems`)
- Modify: `mobile/lib/data/db/app_database.dart` (bump `currentSchemaVersion` 24 -> 25, add `if (from < 25)` migration + indexes)
- Regenerate: `mobile/lib/data/db/app_database.g.dart` (`dart run build_runner build --delete-conflicting-outputs`)
- Verify: `mobile/lib/domain/backup/backup_service.dart` (confirm new transport tables are NOT added to `backupTables` so `.agbackup` remains lean and portable)
- Test: `mobile/test/data/app_database_test.dart`

**Step 1: Write failing migration test in `mobile/test/data/app_database_test.dart`**
- Verify fresh DB v25 creates `external_backup_runs` and `external_backup_items` with indexes.
- Verify upgrading from v24 -> v25 creates both tables non-destructively while preserving existing `media`/`persons` rows.

**Step 2: Run test to verify it fails**
Run: `flutter test --no-pub test/data/app_database_test.dart`
Expected: FAIL.

**Step 3: Add tables, migration, and run `build_runner`**
- `ExternalBackupRuns`: `id`, `serverId`, `pcRunId`, `driveLetter`, `driveLabel`, `rootFolder`, `status`, `includeDbBackup`, `totalItems`, `totalBytes`, `startedAt`, `updatedAt`, `finishedAt`, `lastError`.
- `ExternalBackupItems`: `id`, `runId` (FK cascade), `assetId`, `mediaId` (nullable), `kind`, `bucket`, `targetRelPath`, `originalRelPath`, `fileName`, `sizeBytes`, `modifiedAt`, `sha256` (nullable), `bytesUploaded`, `status`, `attempts`, `lastError`, `updatedAt`.
- Indexes: `(runId, status)`, `UNIQUE(runId, assetId)`.

**Step 4: Run test & analyzer**
Run: `flutter test --no-pub test/data/app_database_test.dart` and `flutter analyze --no-pub lib/data/db/`
Expected: PASS, 0 issues.

---

### Task 5: Option 2 Backup Folder Router (`BackupFolderRouter`)

**Files:**
- Create: `mobile/lib/domain/backup/backup_folder_router.dart`
- Test: `mobile/test/domain/backup_folder_router_test.dart`

**Step 1: Write failing unit tests for every routing bucket**
Test cases:
1. Single named person (no group) -> `People/<Name>/<filename>`.
2. Single named person in `IdentityGroup("Family")` -> `People/Family/<Name>/<filename>`.
3. Two named people in same photo -> `People/Shared/<PersonA> & <PersonB>/<filename>` (sorted deterministically); or `People/Shared/Group/<GroupName>/<filename>` when all owners share one group.
4. Named character (`kind == 'character'`) -> `Characters/<CharName>/<filename>`; multi-character -> `Characters/Shared/<CharA> & <CharB>/<filename>`.
5. Unnamed cluster / no faces / unscanned album asset (readable) -> `Unassigned/2026/2026-12/<filename>` (from `takenAt` fallback `modifiedAt`), or `Unassigned/Unknown_Date/<filename>` if timestamp <= 0.
6. `scanStatus == 'failed'` -> `Unreadable_Media/Scan_Failed/<sanitizedOriginalRelPath>/<filename>` (still backed up as raw bytes!).
7. Missing/invalid dimensions (`width <= 0 || height <= 0`) & unscanned -> `Unreadable_Media/Corrupted_Or_Raw/<sanitizedOriginalRelPath>/<filename>`.
8. Character/person name with illegal Windows characters (`:*?"<>|/\\`) -> sanitized cleanly via `organizationSegment(...)`.

**Step 2: Run test to verify it fails**
Run: `flutter test --no-pub test/domain/backup_folder_router_test.dart`
Expected: FAIL.

**Step 3: Implement `mobile/lib/domain/backup/backup_folder_router.dart`**
- Reuse `organizationSegment`, `FolderLayout`, and `resolveMediaExtension` from `mobile/lib/domain/organization/folder_routing_policy.dart` (DRY — zero duplicated sanitization logic!).
- Resolve owners from `faces` + `bodies` (excluding hidden/rejected) joined with `persons` (`name != null && name.trim().isNotEmpty`).
- Preserve original filename (sanitized) when valid; fall back to `asset_<id>.<ext>` when missing.

**Step 4: Run test to verify it passes**
Run: `flutter test --no-pub test/domain/backup_folder_router_test.dart`
Expected: PASS.

---

## Phase 3: Mobile Backup API Client & Durable Resumable Backup Engine (`mobile/`)

### Task 6: Raw Media Enumeration & Fallback Byte Reader (`MediaLibrary` extension)

**Files:**
- Modify: `mobile/lib/data/media/media_library.dart`
- Test: `mobile/test/domain/external_backup_engine_test.dart`

**Step 1: Define `BackupMediaSource` interface & implement on `PhotoManagerMediaLibrary`**
- `Stream<List<BackupAssetDescriptor>> allDeviceMedia({int pageSize = 400})`:
  - Uses `PhotoManager.getAssetPathList(onlyAll: true, type: RequestType.common)` so it captures **every** photo and video on the phone (including albums excluded from AI scan and failed-scan assets).
  - Yields `BackupAssetDescriptor(assetId, kind, fileName, relativePath, width, height, takenAt, modifiedAt, durationMs)`.
- `Future<BackupReadableFile?> openRawForBackup(String assetId)`:
  - Fallback chain:
    1. `entity.originFile` (preferred: streams directly from disk with zero RAM spike, works for multi-GB videos).
    2. `entity.file` (fallback when `originFile` is null on Scoped Storage / Secure Folder).
    3. `entity.originBytes` written to a bounded temp file (fallback for content URIs without a direct file path).
    4. Returns `null` with structured error reason if Android itself denies/fails all three -> caller logs `unreadable_device` to PC ledger & `unreadable_report.json`.

---

### Task 7: Mobile API Client for `/v1/backup/*` (`ExternalBackupApi`)

**Files:**
- Create: `mobile/lib/data/api/dtos/external_backup.dart`
- Create: `mobile/lib/data/api/external_backup_api.dart`
- Modify: `mobile/lib/data/api/mobile_api.dart` (expose `ExternalBackupApi` or methods on `HttpMobileApi` using existing pinned TLS `Dio` + `binaryUploadBody`)
- Test: `mobile/test/data/external_backup_api_test.dart`

**Step 1: Write failing tests for DTO parsing & chunked upload retry/offset recovery**
- Test `listDrives()`, `startOrResumeRun()`, `planBatch()`, `uploadFileResumable()` (verifying 4 MiB chunks, `Content-Range`, handling `202` -> next chunk, handling `409 offset_mismatch` by seeking to server's `Upload-Offset`, handling `408 upload_stalled` by retrying from `Upload-Offset`, and surfacing `507 insufficient_storage` / `503 drive_disconnected`).

**Step 2: Run test to verify it fails**
Run: `flutter test --no-pub test/data/external_backup_api_test.dart`
Expected: FAIL.

**Step 3: Implement DTOs and `ExternalBackupApi`**
- Stream file chunks from `RandomAccessFile` in 4 MiB slices through `binaryUploadBody(chunk)` (from `mobile/lib/data/api/bulk_transfer.dart`) so RAM usage stays bounded (< 16 MiB even on 5 GB 4K videos).
- Compute streaming SHA-256 on a background isolate / chunked reader before uploading.

**Step 4: Run test to verify it passes**
Run: `flutter test --no-pub test/data/external_backup_api_test.dart`
Expected: PASS.

---

### Task 8: Durable `ExternalBackupEngine` (Tracking, Resume, Pause, Retry, Keep-Alive)

**Files:**
- Create: `mobile/lib/domain/backup/external_backup_engine.dart`
- Modify: `mobile/lib/library_providers.dart` (register `externalBackupKeepAliveProvider`, `externalBackupEngineProvider`)
- Modify: `mobile/lib/app.dart` (on startup, mark any interrupted `'running'` `ExternalBackupRuns` row as `'paused'` so UI offers 1-tap Resume)
- Modify: `mobile/test/support/fakes.dart` (override `externalBackupKeepAliveProvider` with `NoKeepAlive()`)
- Test: `mobile/test/domain/external_backup_engine_test.dart`

**Step 1: Write failing unit tests for the engine**
Test cases:
1. Full run: enumerates all media (named person, character, unassigned, scan-failed, device-unreadable), calls `planBatch`, uploads needed files, reports device-unreadable, finalizes run, updates DB counts.
2. Resume after interruption: simulate crash/pause mid-run -> restarting `resumeRun(runId)` skips already `verified`/`skipped` items and resumes only `pending`/`uploading`/`failed` items from their `Upload-Offset`.
3. Person renamed between runs: `planBatch` returns `relocated`, engine marks item `relocated` with 0 bytes uploaded.
4. Drive disconnected (`503 drive_disconnected`) or drive full (`507 insufficient_storage`): pauses run cleanly with explicit `lastError` without marking remaining items as permanently failed.
5. `retryFailed(runId)` resets only `failed` items to `pending` and re-runs them.
6. Optional `includeDbBackup`: exports `.agbackup` via existing `BackupService` and uploads it to `/v1/backup/runs/{run_id}/db-backup`.

**Step 2: Run test to verify it fails**
Run: `flutter test --no-pub test/domain/external_backup_engine_test.dart`
Expected: FAIL.

**Step 3: Implement `ExternalBackupEngine`**
- Acquires `ForegroundServiceKeepAlive` (`externalBackupKeepAliveProvider`) with throttled notification updates (every ~2s or 10 items) to avoid notification spam.
- Uses bounded worker pool: max 2 concurrent uploads for files <= 50 MiB, serialized (1 at a time) for > 50 MiB videos to avoid USB HDD thrashing and OOM.
- Supports `startNewRun(...)`, `resumeRun(runId)`, `pause()`, `retryFailed(runId)`, and exposes a `ValueListenable<ExternalBackupSnapshot>` for reactive UI.

**Step 4: Run test to verify it passes**
Run: `flutter test --no-pub test/domain/external_backup_engine_test.dart`
Expected: PASS.

---

## Phase 4: Flutter UI, Localization & Navigation (`mobile/`)

### Task 9: External Drive Backup Screen & Entry Point from `BackupScreen`

**Files:**
- Create: `mobile/lib/features/backup/external_backup_screen.dart`
- Modify: `mobile/lib/features/backup/backup_screen.dart` (add prominent card **"Back up all media to PC / External Drive"** navigating to `ExternalBackupScreen`)
- Modify: `mobile/lib/l10n/app_en.arb` + regenerate via `flutter gen-l10n`
- Test: `mobile/test/features/external_backup_screen_test.dart`

**Step 1: Write failing widget tests**
Test cases:
1. Drive picker loads drives from PC, displays label, drive letter, free/total space, system-drive badge, existing-backup badge, and FAT32 warning when applicable.
2. Selecting a drive and tapping **Start backup** kicks off `ExternalBackupEngine` and displays live progress (verified / skipped / relocated / failed / unreadable counts + bytes + speed).
3. Offline PC disables Start/Resume with clear status message.
4. Interrupted run shows **Resume backup** banner; failed/unreadable items expand into a filterable list with **Retry failed (N)** button.

**Step 2: Run test to verify it fails**
Run: `flutter test --no-pub test/features/external_backup_screen_test.dart`
Expected: FAIL.

**Step 3: Implement `ExternalBackupScreen`, wire into `BackupScreen`, and add l10n strings**
- Clean sections:
  1. **Active / Interrupted Run Banner** (Progress bar, current file, bytes transferred, Pause / Resume / Retry Failed buttons).
  2. **PC Drive / Partition Picker** (Refresh button, radio list of PC partitions with free space bar, label, filesystem badge, "Existing backup found" chip, optional custom root folder name, toggle: "Also save library database (.agbackup)").
  3. **Backup Breakdown & Tracking Log** (Counts per status: Backed up, Already on drive, Moved/Relocated, Failed, Unreadable — tapping Failed or Unreadable opens a detail sheet showing filename, original path, and exact reason).

**Step 4: Run localization, analyzer, and widget tests**
Run:
- `flutter gen-l10n`
- `flutter analyze --no-pub`
- `flutter test --no-pub test/features/external_backup_screen_test.dart test/domain/backup_folder_router_test.dart test/domain/external_backup_engine_test.dart test/data/external_backup_api_test.dart test/data/app_database_test.dart`
Expected: 0 analyzer issues, all tests PASS.

---

## Phase 5: End-to-End Verification Checklist

1. **PC Python Verification:**
   - `py_compile` on all new/modified `.py` files.
   - `validate_contract.py` passes (all `$refs`, schemas, fixtures).
   - `unittest -v test_external_backup` passes.
   - Existing `test_mobile_api_contract.py` passes with zero regressions.
2. **Mobile Flutter Verification:**
   - `flutter analyze --no-pub` passes with 0 errors/warnings.
   - All new unit/widget/DB tests pass + existing `backup_test` / `app_database_test` pass.
3. **Real Hardware Smoke Test (User on PC + Phone):**
   - Restart PC Mobile API server & install updated release APK.
   - Connect external HDD to PC, open **Backup -> Back up all media to PC / External Drive**, pick external partition.
   - Start backup -> toggle Airplane mode mid-upload -> reconnect Wi-Fi -> tap **Resume** -> verify 0 duplicate files and exact byte/SHA-256 integrity.
   - Rename 1 person on phone -> run backup again -> verify PC relocates that person's files locally in milliseconds without re-uploading.
   - Verify `unreadable_report.json` and `manifest.json` inside `<Drive>:\AntigravityBackup\_backup_meta\`.
