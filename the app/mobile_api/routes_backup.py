"""Authenticated external-drive backup endpoints."""

import asyncio
import base64
import binascii
import hashlib
import os
import re
import sqlite3
import uuid
from contextlib import AsyncExitStack
from datetime import datetime, timezone
from pathlib import Path
from weakref import WeakValueDictionary

from fastapi import APIRouter, Depends, Request, Response
from pydantic import BaseModel, Field
from starlette.concurrency import run_in_threadpool
from starlette.requests import ClientDisconnect

from .backup_drives import DEFAULT_ROOT, list_drives, safe_resolve, sanitize_root_folder
from .backup_store import BackupLedger, check_space, io_error, item_key as backup_item_key
from .errors import ApiError, bad_request, not_found
from .routes_blobs import BODY_IDLE_SECONDS, _parse_content_range


class StartBackup(BaseModel):
    drive_letter: str = Field(pattern=r"^[A-Za-z]$")
    root_folder: str = DEFAULT_ROOT
    request_id: str | None = Field(None, pattern=r"^[0-9a-f]{32}$")


class BackupItem(BaseModel):
    asset_id: str = Field(min_length=1, max_length=512)
    bucket: str = Field(min_length=1, max_length=64)
    target_rel_path: str = Field(max_length=2048)
    original_rel_path: str | None = Field(None, max_length=4096)
    file_name: str | None = Field(None, max_length=1024)
    size_bytes: int = Field(ge=0, le=(1 << 63) - 1)
    modified_at: int = Field(ge=0, le=(1 << 63) - 1)
    scan_status: str | None = Field(None, max_length=64)
    scan_error: str | None = Field(None, max_length=4096)
    sha256: str | None = Field(None, pattern=r"^[0-9a-f]{64}$")


class PlanBackup(BaseModel):
    items: list[BackupItem] = Field(max_length=400)


class UnreadableBackup(BaseModel):
    item: BackupItem
    reason: str = Field(min_length=1, max_length=4096)


def _offset_error(status, code, message, offset):
    return ApiError(status, code, message, True, {"Upload-Offset": str(offset)})


async def _disk(function, *args):
    try:
        return await run_in_threadpool(function, *args)
    except (OSError, sqlite3.OperationalError) as error:
        raise io_error(error) from error
    except (ValueError, UnicodeError) as error:
        raise bad_request(str(error)) from error


async def _receive(request, path, offset, length, *, keep_partial):
    stream = request.stream().__aiter__()
    received = 0
    file = await _disk(path.open, "ab" if offset else "wb")
    try:
        while True:
            try:
                block = await asyncio.wait_for(anext(stream), BODY_IDLE_SECONDS)
            except StopAsyncIteration:
                break
            except (TimeoutError, ClientDisconnect) as error:
                raise _offset_error(408, "upload_stalled", "Upload body stalled.",
                                    offset + received if keep_partial else 0) from error
            if received + len(block) > length:
                await _disk(file.truncate, offset)
                raise bad_request("Body exceeds declared upload length.")
            if block:
                await _disk(file.write, block)
                received += len(block)
        if received != length:
            raise _offset_error(408, "upload_stalled", "Upload body ended early.",
                                offset + received if keep_partial else 0)
        await _disk(file.flush)
        await _disk(os.fsync, file.fileno())
    finally:
        await _disk(file.close)


def build_backup_router(ctx, require_device):
    router = APIRouter(prefix="/v1/backup")
    locks = WeakValueDictionary()

    def lock_for(root, key):
        identifier = (root.resolve(), key)
        lock = locks.get(identifier)
        if lock is None:
            lock = asyncio.Lock()
            locks[identifier] = lock
        return lock

    def drives(root, letter=None):
        return list_drives(root, ctx.backup_drive_overrides, only_letter=letter)

    async def locate(run_id, device):
        try:
            letter, encoded, nonce = run_id.split(".", 2)
            if not re.fullmatch(r"[A-Z]", letter) or not re.fullmatch(r"[0-9a-f]{32}", nonce):
                raise ValueError
            root = sanitize_root_folder(base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4)).decode())
        except (ValueError, binascii.Error):
            raise not_found("Backup run not found.") from None
        drive = next(iter(await _disk(drives, root, letter)), None)
        if drive is None:
            raise ApiError(503, "drive_disconnected", "The selected drive is unavailable.", True)
        ledger = BackupLedger(await _disk(safe_resolve, Path(drive["root_path"]), root))
        summary = await _disk(ledger.summary, run_id, device["id"])
        return ledger, drive, summary

    @router.get("/drives")
    async def get_drives(root_folder: str = DEFAULT_ROOT, _=Depends(require_device)):
        return {"drives": await _disk(drives, root_folder)}

    @router.post("/runs", status_code=201)
    async def start_run(body: StartBackup, device=Depends(require_device)):
        root = await _disk(sanitize_root_folder, body.root_folder)
        letter = body.drive_letter.upper()
        drive = next(iter(await _disk(drives, root, letter)), None)
        if drive is None:
            raise ApiError(404, "drive_not_found", "The selected drive was not found.")
        encoded = base64.urlsafe_b64encode(root.encode()).decode().rstrip("=")
        nonce = uuid.uuid4().hex if body.request_id is None else backup_item_key(device["id"], body.request_id)
        run_id = f"{letter}.{encoded}.{nonce}"
        destination = await _disk(safe_resolve, Path(drive["root_path"]), root)
        await _disk(check_space, Path(drive["root_path"]), 0)
        return await _disk(BackupLedger(destination).start, run_id, device["id"], device["name"], letter, root)

    @router.get("/runs/{run_id}")
    async def get_run(run_id: str, device=Depends(require_device)):
        return (await locate(run_id, device))[2]

    @router.post("/runs/{run_id}/plan")
    async def plan(run_id: str, body: PlanBackup, device=Depends(require_device)):
        ledger, _, _ = await locate(run_id, device)
        keys = sorted({backup_item_key(device["id"], item.asset_id) for item in body.items})
        async with AsyncExitStack() as stack:
            for key in keys:
                await stack.enter_async_context(lock_for(ledger.root, key))
            return {"items": await _disk(ledger.plan_batch, run_id, device["id"],
                                         [item.model_dump() for item in body.items])}

    @router.put("/runs/{run_id}/items/{item_key}/chunk")
    async def upload(run_id: str, item_key: str, request: Request, device=Depends(require_device)):
        key = item_key
        if not re.fullmatch(r"[0-9a-f]{32}", key):
            raise not_found("Backup item not found.")
        ledger, drive, _ = await locate(run_id, device)
        async with lock_for(ledger.root, key):
            item = await _disk(ledger.get_item, run_id, key)
            total = item["size_bytes"]
            sha = request.headers.get("X-Content-SHA256") or item["sha256"]
            if not sha or not re.fullmatch(r"[0-9a-f]{64}", sha):
                raise bad_request("Supply a lowercase SHA-256 digest in X-Content-SHA256.")
            if item["status"] in ("verified", "already_backed_up", "relocated"):
                if sha != item["sha256"]:
                    raise ApiError(422, "hash_mismatch", "Item already has a different digest.")
                return Response(status_code=201, headers={"Upload-Offset": str(total)})
            max_file = drive["max_file_bytes"]
            if max_file is not None and total > max_file:
                code = "file_too_large_for_drive"
                message = "This file exceeds the FAT32 file size limit."
                await _disk(ledger.record_failure, run_id, key, item, code, message)
                raise ApiError(422, code, message)
            start, end = 0, total - 1
            header = request.headers.get("Content-Range")
            if header:
                start, end, declared = _parse_content_range(header)
                if declared != total:
                    raise bad_request("Content-Range total does not match the planned size.")
            offset = await _disk(ledger.prepare_chunk, item, key, sha)
            if offset == total and total > 0:
                await _disk(ledger.commit_staging, run_id, device["id"], key, sha)
                return Response(status_code=201, headers={"Upload-Offset": str(total)})
            if offset != start:
                raise _offset_error(409, "offset_mismatch", "Resume from the provided offset.", offset)
            await _disk(check_space, ledger.root, total - offset)
            part = await _disk(ledger.staging, key)
            await _receive(request, part, offset, end - start + 1, keep_partial=True)
            offset = end + 1
            if offset == total:
                await _disk(ledger.commit_staging, run_id, device["id"], key, sha)
            return Response(status_code=201 if offset == total else 202,
                            headers={"Upload-Offset": str(offset)})

    @router.post("/runs/{run_id}/unreadable")
    async def unreadable(run_id: str, body: UnreadableBackup, device=Depends(require_device)):
        ledger, _, _ = await locate(run_id, device)
        key = backup_item_key(device["id"], body.item.asset_id)
        async with lock_for(ledger.root, key):
            await _disk(ledger.path, body.item.target_rel_path)
            return await _disk(ledger.record_unreadable, run_id, device["id"],
                               body.item.model_dump(), body.reason)

    @router.post("/runs/{run_id}/finalize")
    async def finalize(run_id: str, device=Depends(require_device)):
        ledger, _, _ = await locate(run_id, device)
        return await _disk(ledger.write_reports, run_id)

    @router.put("/runs/{run_id}/db-backup", status_code=201)
    async def database_backup(run_id: str, request: Request, device=Depends(require_device)):
        ledger, drive, run = await locate(run_id, device)
        declared = request.headers.get("Content-Length", "")
        if not re.fullmatch(r"[0-9]{1,19}", declared):
            raise bad_request("Database backup requires Content-Length.")
        length = int(declared)
        if drive["max_file_bytes"] is not None and length > drive["max_file_bytes"]:
            raise ApiError(422, "file_too_large_for_drive", "The archive exceeds the FAT32 file size limit.")
        archive_key = hashlib.sha256(run_id.encode()).hexdigest()[:32]
        async with lock_for(ledger.root, f"archive:{archive_key}"):
            await _disk(check_space, ledger.root, length)
            directory = await _disk(ledger.path, "_backup_meta/db_backups")
            await _disk(directory.mkdir, 0o777, False, True)
            stamp = datetime.fromtimestamp(run["created_at"], timezone.utc).strftime("%Y%m%d_%H%M%S")
            filename = f"library_{stamp}_{archive_key[:8]}.agbackup"
            destination = await _disk(ledger.path, f"_backup_meta/db_backups/{filename}")
            part = await _disk(ledger.path, f"_backup_meta/db_backups/{filename}.part")
            try:
                await _receive(request, part, 0, length, keep_partial=False)
                await _disk(os.replace, part, destination)
            finally:
                await _disk(part.unlink, True)
            return {"file_name": filename}

    return router
