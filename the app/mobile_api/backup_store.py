"""Drive-local ledger. Only verified originals are published to the media tree."""

import errno
import hashlib
import json
import os
import shutil
import sqlite3
import tempfile
import time
from collections import Counter
from contextlib import closing, contextmanager
from pathlib import Path
from threading import Lock
from weakref import WeakValueDictionary

from .backup_drives import disambiguate_path, safe_resolve, validate_relative_path
from .errors import ApiError, bad_request, not_found

DRIVE_FREE_RESERVE_BYTES = 256 * 1024 * 1024
_BUSY_TIMEOUT_SECONDS = 60.0
_publish_locks = WeakValueDictionary()
_publish_locks_guard = Lock()


def now():
    return int(time.time())


def item_key(device_id, asset_id):
    return hashlib.sha256(f"{device_id}:{asset_id}".encode()).hexdigest()[:32]


def file_hash(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def check_space(root, remaining):
    if shutil.disk_usage(root).free < remaining + DRIVE_FREE_RESERVE_BYTES:
        raise ApiError(507, "insufficient_storage", "The backup drive has insufficient free space.")


def io_error(error):
    if getattr(error, "errno", None) in (errno.ENOSPC, errno.EDQUOT) or getattr(error, "winerror", None) == 112:
        return ApiError(507, "insufficient_storage", "The backup drive is full.")
    if isinstance(error, sqlite3.OperationalError):
        code = (getattr(error, "sqlite_errorcode", 0) or 0) & 0xff
        if code == sqlite3.SQLITE_FULL:
            return ApiError(507, "insufficient_storage", "The backup drive is full.")
        message = str(error).lower()
        if code in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED) or (
                not code and ("locked" in message or "busy" in message)):
            return ApiError(503, "backup_busy", "The backup ledger is busy. Try again shortly.", True)
    return ApiError(503, "drive_disconnected", "The backup drive is unavailable.", True)


_SCHEMA = """
CREATE TABLE IF NOT EXISTS runs (
    run_id TEXT PRIMARY KEY, device_id TEXT NOT NULL, device_name TEXT NOT NULL,
    drive_letter TEXT NOT NULL, root_folder TEXT NOT NULL, status TEXT NOT NULL,
    created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, finished_at INTEGER
);
CREATE TABLE IF NOT EXISTS backed_up_files (
    device_id TEXT NOT NULL, asset_id TEXT NOT NULL, sha256 TEXT NOT NULL,
    size_bytes INTEGER NOT NULL, modified_at INTEGER NOT NULL,
    target_rel_path TEXT NOT NULL, desired_path TEXT NOT NULL,
    original_rel_path TEXT, file_name TEXT, bucket TEXT NOT NULL,
    scan_status TEXT, scan_error TEXT, verified_at INTEGER NOT NULL,
    PRIMARY KEY (device_id, asset_id)
);
CREATE INDEX IF NOT EXISTS files_sha ON backed_up_files(sha256, size_bytes);
CREATE INDEX IF NOT EXISTS files_path ON backed_up_files(target_rel_path);
CREATE TABLE IF NOT EXISTS run_items (
    run_id TEXT NOT NULL, item_key TEXT NOT NULL, asset_id TEXT NOT NULL,
    bucket TEXT NOT NULL, target_rel_path TEXT NOT NULL, original_rel_path TEXT,
    file_name TEXT, size_bytes INTEGER NOT NULL, modified_at INTEGER NOT NULL,
    scan_status TEXT, scan_error TEXT, sha256 TEXT, status TEXT NOT NULL,
    error_code TEXT, error_message TEXT, updated_at INTEGER NOT NULL,
    PRIMARY KEY (run_id, item_key)
);
CREATE TABLE IF NOT EXISTS staging (
    item_key TEXT PRIMARY KEY, size_bytes INTEGER NOT NULL,
    modified_at INTEGER NOT NULL, sha256 TEXT
);
"""

_FIELDS = ("asset_id", "bucket", "target_rel_path", "original_rel_path",
           "file_name", "size_bytes", "modified_at", "scan_status", "scan_error")


class BackupLedger:
    def __init__(self, root: Path):
        self.root = root

    def path(self, relative):
        return safe_resolve(self.root, relative)

    def _publish_lock(self):
        # Plans and chunk commits must agree on ownership of paths on the same drive.
        # Keep this independent of SQLite so other items can advance their staging offsets.
        root = self.root.resolve()
        with _publish_locks_guard:
            lock = _publish_locks.get(root)
            if lock is None:
                lock = _publish_locks[root] = Lock()
            return lock

    @contextmanager
    def _open_database(self, path):
        with closing(sqlite3.connect(str(path), timeout=_BUSY_TIMEOUT_SECONDS)) as db, db:
            db.row_factory = sqlite3.Row
            db.execute(f"PRAGMA busy_timeout={int(_BUSY_TIMEOUT_SECONDS * 1000)}")
            db.execute("PRAGMA synchronous=NORMAL")
            yield db

    @contextmanager
    def connect(self, write=False):
        path = self._database_path()
        if not path.is_file():
            raise not_found("Backup ledger not found.")
        with self._open_database(path) as db:
            if write:
                db.execute("BEGIN IMMEDIATE")
            yield db

    def _database_path(self):
        for suffix in ("-wal", "-shm", "-journal"):
            self.path(f"_backup_meta/ledger.sqlite{suffix}")
        return self.path("_backup_meta/ledger.sqlite")

    def start(self, run_id, device_id, device_name, drive_letter, root_folder):
        meta = self.path("_backup_meta")
        meta.mkdir(parents=True, exist_ok=True)
        self.path("_staging").mkdir(exist_ok=True)
        with self._open_database(self._database_path()) as db:
            db.execute("PRAGMA journal_mode=WAL")
            db.executescript(_SCHEMA)
            db.execute("INSERT OR IGNORE INTO runs VALUES (?, ?, ?, ?, ?, 'running', ?, ?, NULL)",
                       (run_id, device_id, device_name, drive_letter, root_folder, now(), now()))
        return self.summary(run_id, device_id)

    def staging(self, key):
        return self.path(f"_staging/{key}.part")

    def get_item(self, run_id, key):
        with self.connect() as db:
            row = db.execute("SELECT * FROM run_items WHERE run_id=? AND item_key=?",
                             (run_id, key)).fetchone()
        if row is None:
            raise not_found("Backup item not found. Plan it before uploading.")
        return dict(row)

    def _save_item(self, db, run_id, key, item, status, error_code=None, message=None):
        db.execute("""INSERT OR REPLACE INTO run_items VALUES
                   (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                   (run_id, key, *(item.get(field) for field in _FIELDS), item.get("sha256"),
                    status, error_code, message, now()))
        db.execute("""UPDATE runs SET status='running', updated_at=?, finished_at=NULL
                      WHERE run_id=?""", (now(), run_id))

    def _save_file(self, db, device_id, item, sha, destination):
        db.execute("INSERT OR REPLACE INTO backed_up_files VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                   (device_id, item["asset_id"], sha, item["size_bytes"], item["modified_at"],
                    destination.relative_to(self.root.resolve()).as_posix(), item["target_rel_path"],
                    item.get("original_rel_path"), item.get("file_name"), item["bucket"],
                    item.get("scan_status"), item.get("scan_error"), now()))

    def _destination(self, item, sha):
        relative = validate_relative_path(item["target_rel_path"])

        def matches(path):
            return (path.is_file() and path.stat().st_size == item["size_bytes"]
                    and file_hash(path) == sha)

        return disambiguate_path(self.root, relative, sha, matches=matches)

    def _atomic_copy(self, source, destination, size):
        check_space(self.root, size)
        with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as stream:
            temporary = Path(stream.name)
        try:
            shutil.copyfile(source, temporary)
            with temporary.open("rb+") as stream:
                os.fsync(stream.fileno())
            os.replace(temporary, destination)
        finally:
            temporary.unlink(missing_ok=True)

    def _partial(self, db, key, item):
        part = self.staging(key)
        staged = db.execute("SELECT * FROM staging WHERE item_key=?", (key,)).fetchone()
        version = (item["size_bytes"], item["modified_at"])
        if (staged is None or (staged["size_bytes"], staged["modified_at"]) != version
                or (item.get("sha256") and staged["sha256"] not in (None, item["sha256"]))
                or (part.exists() and part.stat().st_size > version[0])):
            part.unlink(missing_ok=True)
            staged = None
        sha = item.get("sha256") or (staged["sha256"] if staged else None)
        db.execute("INSERT OR REPLACE INTO staging VALUES (?, ?, ?, ?)", (key, *version, sha))
        return part.stat().st_size if part.exists() else 0

    def plan_batch(self, run_id, device_id, items):
        normalized = []
        for item in items:
            path = validate_relative_path(item["target_rel_path"])
            if len(path.parts) < 2 or path.parts[0] not in (
                    "People", "Characters", "Unassigned", "Unreadable_Media"):
                raise ValueError("Path must start with a backup media folder")
            self.path(path.as_posix())
            normalized.append({**item, "target_rel_path": path.as_posix()})
        plans = []
        with self._publish_lock(), self.connect() as db:
            for item in normalized:
                key = item_key(device_id, item["asset_id"])
                prior = db.execute(
                    "SELECT * FROM backed_up_files WHERE device_id=? AND asset_id=?",
                    (device_id, item["asset_id"])).fetchone()
                status, offset, actual = "need_upload", 0, None
                same_asset = (prior and prior["size_bytes"] == item["size_bytes"]
                              and (prior["sha256"] == item.get("sha256")
                                   or (item.get("sha256") is None
                                       and prior["modified_at"] == item["modified_at"])))
                if same_asset:
                    previous = self.path(prior["target_rel_path"])
                    present = previous.is_file() and previous.stat().st_size == prior["size_bytes"]
                    if present and prior["desired_path"] == item["target_rel_path"]:
                        destination = previous
                        status = "already_backed_up"
                    else:
                        destination = self._destination(item, prior["sha256"])
                        if destination.is_file():
                            # A prior relocation may have reached disk before SQLite committed.
                            status = "relocated"
                        elif present:
                            owner_count = db.execute(
                                "SELECT count(*) FROM backed_up_files WHERE target_rel_path=?",
                                (prior["target_rel_path"],)).fetchone()[0]
                            destination.parent.mkdir(parents=True, exist_ok=True)
                            if owner_count == 1:
                                os.replace(previous, destination)
                            else:
                                self._atomic_copy(previous, destination, item["size_bytes"])
                            status = "relocated"
                    if status != "need_upload":
                        item["sha256"] = prior["sha256"]
                if status == "need_upload" and item.get("sha256"):
                    copies = db.execute(
                        """SELECT target_rel_path FROM backed_up_files
                           WHERE sha256=? AND size_bytes=? AND device_id=?""",
                        (item["sha256"], item["size_bytes"], device_id)).fetchall()
                    for copy in copies:
                        existing = self.path(copy["target_rel_path"])
                        if not existing.is_file() or file_hash(existing) != item["sha256"]:
                            continue
                        destination = self._destination(item, item["sha256"])
                        if not destination.exists():
                            destination.parent.mkdir(parents=True, exist_ok=True)
                            self._atomic_copy(existing, destination, item["size_bytes"])
                        status = "relocated"
                        break
                with db:
                    db.execute("BEGIN IMMEDIATE")
                    if status == "need_upload":
                        offset = self._partial(db, key, item)
                    else:
                        self._save_file(db, device_id, item, item["sha256"], destination)
                        actual = destination.relative_to(self.root.resolve()).as_posix()
                    self._save_item(db, run_id, key, item, status)
                plans.append(dict(item_key=key, asset_id=item["asset_id"], status=status,
                                  partial_offset=offset, target_rel_path=actual or item["target_rel_path"]))
        return plans

    def prepare_chunk(self, item, key, sha):
        with self.connect(write=True) as db:
            return self._partial(db, key, {**item, "sha256": sha})

    def commit_staging(self, run_id, device_id, key, sha):
        item = self.get_item(run_id, key)
        part = self.staging(key)
        if part.stat().st_size != item["size_bytes"] or file_hash(part) != sha:
            part.unlink()
            message = "The uploaded file did not match its SHA-256."
            self.record_failure(run_id, key, item, "hash_mismatch", message)
            raise ApiError(422, "hash_mismatch", message)
        with self._publish_lock():
            destination = self._destination(item, sha)
            with self.connect(write=True) as db:
                destination.parent.mkdir(parents=True, exist_ok=True)
                if destination.exists():
                    part.unlink()
                else:
                    os.replace(part, destination)
                self._save_file(db, device_id, item, sha, destination)
                self._save_item(db, run_id, key, {**item, "sha256": sha}, "verified")
                db.execute("DELETE FROM staging WHERE item_key=?", (key,))
        return destination.relative_to(self.root.resolve()).as_posix()

    def record_failure(self, run_id, key, item, code, message):
        with self.connect(write=True) as db:
            self._save_item(db, run_id, key, item, "failed", code, message)

    def record_unreadable(self, run_id, device_id, item, message):
        key = item_key(device_id, item["asset_id"])
        with self.connect(write=True) as db:
            self._save_item(db, run_id, key, item, "unreadable_device", "unreadable_device", message)
        return {"item_key": key, "status": "unreadable_device"}

    def summary(self, run_id, device_id=None):
        with self.connect() as db:
            row = db.execute("SELECT * FROM runs WHERE run_id=?", (run_id,)).fetchone()
            if row is None or (device_id is not None and row["device_id"] != device_id):
                raise not_found("Backup run not found.")
            counts = db.execute("""SELECT status, count(*) FROM run_items
                                WHERE run_id=? GROUP BY status""", (run_id,))
            return {**dict(row), "counts": dict(counts)}

    def write_reports(self, run_id):
        with self.connect(write=True) as db:
            items = [dict(row) for row in db.execute("""
                SELECT i.*, f.target_rel_path AS verified_rel_path
                FROM run_items i JOIN runs r ON r.run_id=i.run_id
                LEFT JOIN backed_up_files f ON f.device_id=r.device_id AND f.asset_id=i.asset_id
                WHERE i.run_id=? ORDER BY i.asset_id""", (run_id,))]
            counts = Counter(item["status"] for item in items)
            self._write_json("_backup_meta/manifest.json", {
                "run_id": run_id, "counts": counts, "items": items,
            }, separators=(",", ":"))
            self._write_json("_backup_meta/unreadable_report.json", {
                "run_id": run_id,
                "items": [item for item in items if item["status"] == "unreadable_device"
                          or item["bucket"] in {"scan_failed", "corrupted_or_raw"}],
            }, indent=2)
            state = "completed_with_errors" if any(
                counts[status] for status in ("need_upload", "failed", "unreadable_device")
            ) else "completed"
            db.execute("UPDATE runs SET status=?, updated_at=?, finished_at=? WHERE run_id=?",
                       (state, now(), now(), run_id))
        return self.summary(run_id)

    def _write_json(self, relative, data, **format_options):
        destination = self.path(relative)
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=destination.parent,
                                         delete=False) as stream:
            temporary = Path(stream.name)
        try:
            with temporary.open("w", encoding="utf-8") as stream:
                json.dump(data, stream, ensure_ascii=False, **format_options)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, destination)
        finally:
            temporary.unlink(missing_ok=True)
