import json
import os
import sqlite3
import tempfile
import unittest
from contextlib import closing
from unittest.mock import patch
from pathlib import Path

from mobile_api.backup_drives import (
    disambiguate_path, list_drives, sanitize_root_folder, safe_resolve,
    validate_relative_path,
)


class DriveTests(unittest.TestCase):
    @unittest.skipUnless(os.name == "nt", "Windows path casing")
    def test_windows_drive_discovery_with_existing_lowercase_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            meta = root / "antigravitybackup" / "_backup_meta"
            meta.mkdir(parents=True)
            (meta / "ledger.sqlite").touch()
            (root / "people" / "ahmed").mkdir(parents=True)
            (root / "people" / "ahmed" / "photo.jpg").touch()
            # Model a case-sensitive comparison of the requested and canonical spellings.
            # WindowsPath equality already case-folds on some Python versions.
            with patch.object(type(root), "__ne__", lambda left, right: str(left) != str(right)):
                drive, = list_drives(root_folder="AntigravityBackup", override_roots={"X": root})
                self.assertTrue(drive["has_existing_backup"])
                self.assertTrue(safe_resolve(root, "People/Ahmed/photo.jpg").is_file())

    def test_resolve_rejects_link_ancestors_and_parent_traversal(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "root"
            root.mkdir()
            target = root / "target"
            target.mkdir()
            link = root / "alias"
            if os.name == "nt":
                from _winapi import CreateJunction
                CreateJunction(str(target), str(link))
            else:
                link.symlink_to(target, target_is_directory=True)
            try:
                for relative in ("alias", "alias/photo.jpg", "target/../photo.jpg"):
                    with self.subTest(relative=relative), self.assertRaises(ValueError):
                        safe_resolve(root, relative)
            finally:
                if os.name == "nt":
                    link.rmdir()

    def test_paths(self):
        self.assertEqual(sanitize_root_folder("AntigravityBackup"), "AntigravityBackup")
        self.assertEqual(validate_relative_path("People/Ahmed/a.jpg"), Path("People/Ahmed/a.jpg"))
        for value in ("", "../evil", "a/../b", "/etc/passwd", "C:\\foo", "NUL.jpg",
                      "People/COM\u00b9.jpg", "People/a\0.jpg", "a. ", "a:b"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                validate_relative_path(value)
        with self.assertRaises(ValueError):
            sanitize_root_folder("a/b")

    def test_override_and_collision(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.assertEqual(list_drives(override_roots={"X": root})[0]["letter"], "X")
            (root / "a.jpg").touch()
            self.assertEqual(disambiguate_path(root, Path("a.jpg"), "12345678" * 8),
                             safe_resolve(root, "a__12345678.jpg"))


    def test_fat32_and_existing_backup(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            meta = root / "AntigravityBackup" / "_backup_meta"
            meta.mkdir(parents=True)
            (meta / "ledger.sqlite").touch()
            with patch("mobile_api.backup_drives._windows_volumes",
                       return_value=[("X", root, "Archive", "FAT32", "removable")]):
                drive, = list_drives()
            self.assertEqual(drive["max_file_bytes"], 4294967295)
            self.assertEqual(drive["label"], "Archive")
            self.assertTrue(drive["has_existing_backup"])


class LedgerTests(unittest.TestCase):
    def test_sqlite_busy_has_its_own_retryable_error(self):
        from mobile_api.backup_store import io_error

        for sqlite_code, message in ((None, "database is locked"), (None, "database is busy"),
                                     (sqlite3.SQLITE_BUSY, "contention"),
                                     (sqlite3.SQLITE_LOCKED | (1 << 8), "shared cache")):
            with self.subTest(sqlite_code=sqlite_code, message=message):
                error = sqlite3.OperationalError(message)
                if sqlite_code is not None:
                    error.sqlite_errorcode = sqlite_code
                result = io_error(error)
                self.assertEqual((result.status, result.code, result.retryable),
                                 (503, "backup_busy", True))
        full = sqlite3.OperationalError("database or disk is full")
        full.sqlite_errorcode = sqlite3.SQLITE_FULL
        self.assertEqual((io_error(full).status, io_error(full).code), (507, "insufficient_storage"))
        self.assertEqual(io_error(OSError("drive unavailable")).code, "drive_disconnected")

    def test_ledger_uses_sixty_second_busy_timeout(self):
        from mobile_api.backup_store import BackupLedger

        with tempfile.TemporaryDirectory() as directory:
            ledger = BackupLedger(Path(directory) / "Backup")
            ledger.start("run", "device", "Phone", "X", "Backup")
            with ledger.connect() as db:
                self.assertEqual(db.execute("PRAGMA busy_timeout").fetchone()[0], 60000)

    def test_finalize_writes_compact_manifest_and_readable_unreadable_report(self):
        from mobile_api.backup_store import BackupLedger

        with tempfile.TemporaryDirectory() as directory:
            ledger = BackupLedger(Path(directory) / "Backup")
            ledger.start("run", "device", "Phone", "X", "Backup")
            item = dict(asset_id="1", size_bytes=4, modified_at=1, bucket="people",
                        target_rel_path="People/Ahmed/a.jpg")
            ledger.record_unreadable("run", "device", item, "Missing file")
            ledger.write_reports("run")
            manifest = ledger.path("_backup_meta/manifest.json").read_text(encoding="utf-8")
            self.assertEqual(manifest, json.dumps(json.loads(manifest), separators=(",", ":")))
            self.assertEqual(json.loads(manifest)["items"][0]["asset_id"], "1")
            report = ledger.path("_backup_meta/unreadable_report.json").read_text(encoding="utf-8")
            self.assertIn('\n  "items":', report)

    def test_partial_commit_skip_and_rename(self):
        from hashlib import sha256
        from mobile_api.backup_store import BackupLedger
        with tempfile.TemporaryDirectory() as directory:
            ledger = BackupLedger(Path(directory) / "Backup")
            ledger.start("run", "device", "Phone", "X", "Backup")
            item = dict(asset_id="1", size_bytes=4, modified_at=1, bucket="people",
                        target_rel_path="People/Old/a.jpg")
            planned, = ledger.plan_batch("run", "device", [item])
            key = planned["item_key"]
            ledger.staging(key).write_bytes(b"test")
            partial, = ledger.plan_batch("run", "device", [item])
            self.assertEqual(partial["partial_offset"], 4)
            ledger.commit_staging("run", "device", key, sha256(b"test").hexdigest())
            self.assertEqual(ledger.plan_batch("run", "device", [item])[0]["status"],
                             "already_backed_up")
            item["target_rel_path"] = "People/New/a.jpg"
            self.assertEqual(ledger.plan_batch("run", "device", [item])[0]["status"],
                             "relocated")
            self.assertEqual((ledger.root / item["target_rel_path"]).read_bytes(), b"test")
            ledger.write_reports("run")
            self.assertTrue((ledger.root / "_backup_meta/manifest.json").is_file())

    def test_relocate_after_interrupted_move_and_reuse_known_hash(self):
        from hashlib import sha256
        from mobile_api.backup_store import BackupLedger
        with tempfile.TemporaryDirectory() as directory:
            ledger = BackupLedger(Path(directory) / "Backup")
            ledger.start("run", "device", "Phone", "X", "Backup")
            item = dict(asset_id="1", size_bytes=4, modified_at=1, bucket="people",
                        target_rel_path="People/Old/a.jpg")
            digest = sha256(b"test").hexdigest()
            planned, = ledger.plan_batch("run", "device", [item])
            key = planned["item_key"]
            ledger.staging(key).write_bytes(b"test")
            ledger.commit_staging("run", "device", key, digest)
            renamed = ledger.root / "People/New/a.jpg"
            renamed.parent.mkdir()
            (ledger.root / item["target_rel_path"]).rename(renamed)
            item["target_rel_path"] = "People/New/a.jpg"
            reconciled, = ledger.plan_batch("run", "device", [item])
            self.assertEqual(reconciled["status"], "relocated")
            def while_writes_are_available(function):
                def check(*args):
                    with closing(sqlite3.connect(ledger.path("_backup_meta/ledger.sqlite"), timeout=0)) as db, db:
                        db.execute("BEGIN IMMEDIATE")
                    return function(*args)
                return check

            from mobile_api.backup_store import file_hash
            with patch("mobile_api.backup_store.file_hash", side_effect=while_writes_are_available(file_hash)), \
                    patch.object(ledger, "_atomic_copy", side_effect=while_writes_are_available(ledger._atomic_copy)):
                copied, = ledger.plan_batch("run", "device", [
                    {**item, "asset_id": "2", "sha256": digest,
                     "target_rel_path": "People/Other/a.jpg"}])
            self.assertEqual(copied["status"], "relocated")
            self.assertEqual((ledger.root / copied["target_rel_path"]).read_bytes(), b"test")
            self.assertTrue(renamed.is_file())


class RouteTests(unittest.TestCase):
    def setUp(self):
        from fastapi.testclient import TestClient
        from mobile_api.app import create_app
        from mobile_api.testing import make_test_context
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.drive = Path(directory) / "drive"
        self.drive.mkdir()
        context = make_test_context(Path(directory) / "context")
        context.backup_drive_overrides = {"X": self.drive}
        self.client = TestClient(create_app(context))
        self.addCleanup(self.client.close)
        self.addCleanup(context.image_decoder.close)
        code = context.pairing.issue().code
        token = self.client.post("/v1/pair/complete", json=dict(
            code=code, device_name="Test")).json()["token"]
        self.auth = {"Authorization": f"Bearer {token}"}
        self.prefix = "/v1/backup"

    def call(self, method, path, **kwargs):
        return self.client.request(method, self.prefix + path, headers={
            **self.auth, **kwargs.pop("headers", {})}, **kwargs)

    def test_drives_and_unknown_drive(self):
        self.assertEqual(self.client.get(self.prefix + "/drives").status_code, 401)
        self.assertEqual(self.call("GET", "/drives").json()["drives"][0]["letter"], "X")
        self.assertEqual(self.call("POST", "/runs", json={"drive_letter": "Y"}).status_code, 404)

    def test_resumable_upload_finalize_and_archive(self):
        import hashlib
        result = self.call("POST", "/runs", json={"drive_letter": "X"})
        self.assertEqual(result.status_code, 201, result.text)
        run = "/runs/" + result.json()["run_id"]
        item = dict(asset_id="a", bucket="people", target_rel_path="People/A/a.jpg",
                    modified_at=1, size_bytes=8)
        planned = self.call("POST", run + "/plan", json={"items": [item]}).json()["items"][0]
        chunk = f'{run}/items/{planned["item_key"]}/chunk'
        sha = hashlib.sha256(b"abcdefgh").hexdigest()

        def send(start, end, content, digest=sha):
            return self.call("PUT", chunk, headers={"Content-Range": f"bytes {start}-{end}/8",
                             "X-Content-SHA256": digest}, content=content)

        self.assertEqual(send(4, 7, b"efgh").headers["Upload-Offset"], "0")
        partial = send(0, 3, b"abcd")
        self.assertEqual((partial.status_code, partial.headers["Upload-Offset"]), (202, "4"))
        self.assertEqual(send(4, 7, b"xxxx").status_code, 422)
        self.assertEqual(send(0, 7, b"abcdefgh").status_code, 201)
        self.assertEqual(send(0, 7, b"abcdefgh").status_code, 201)
        self.assertEqual(self.call("POST", run + "/plan", json={"items": [
            {**item, "target_rel_path": "../escape"}]}).status_code, 400)
        self.assertEqual(self.call("POST", run + "/unreadable", json={
            "item": {**item, "asset_id": "b"}, "reason": "Permission denied"}).status_code, 200)
        self.assertEqual(self.call("PUT", run + "/db-backup", content=b"archive").status_code, 201)
        self.assertEqual(self.call("POST", run + "/finalize").json()["status"], "completed_with_errors")
        root = self.drive / "AntigravityBackup"
        self.assertEqual((root / "People/A/a.jpg").read_bytes(), b"abcdefgh")
        self.assertIn("Permission denied", (root / "_backup_meta/unreadable_report.json").read_text())


    def test_short_body_resume_and_drive_faults(self):
        import hashlib
        from mobile_api.errors import ApiError

        started = self.call("POST", "/runs", json={"drive_letter": "X", "request_id": "1" * 32})
        repeated = self.call("POST", "/runs", json={"drive_letter": "X", "request_id": "1" * 32})
        self.assertEqual(started.json()["run_id"], repeated.json()["run_id"])
        run = "/runs/" + started.json()["run_id"]
        item = dict(asset_id="a", bucket="people", target_rel_path="People/A/a.jpg",
                    modified_at=0, size_bytes=4)
        plan, = self.call("POST", run + "/plan", json={"items": [item]}).json()["items"]
        chunk = f'{run}/items/{plan["item_key"]}/chunk'
        sha = hashlib.sha256(b"abcd").hexdigest()
        headers = {"Content-Range": "bytes 0-3/4", "X-Content-SHA256": sha}
        with patch("mobile_api.routes_backup.check_space",
                   side_effect=ApiError(507, "insufficient_storage", "Full")):
            full = self.call("PUT", chunk, headers=headers, content=b"abcd")
        self.assertEqual(full.status_code, 507)
        self.assertEqual(full.json()["error"]["code"], "insufficient_storage")
        partial = self.call("PUT", chunk, headers=headers, content=b"ab")
        self.assertEqual(partial.status_code, 408)
        self.assertEqual(partial.headers["Upload-Offset"], "2")
        resumed = self.call("PUT", chunk, headers={**headers, "Content-Range": "bytes 2-3/4"},
                            content=b"cd")
        self.assertEqual(resumed.status_code, 201)
        with patch("mobile_api.routes_backup.list_drives", return_value=[]):
            disconnected = self.call("GET", run)
        self.assertEqual(disconnected.status_code, 503)
        self.assertEqual(disconnected.json()["error"]["code"], "drive_disconnected")
