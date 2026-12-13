"""Discovery and path validation for external media destinations."""

import ctypes
import os
import re
import shutil
import stat
from pathlib import Path

DEFAULT_ROOT = "AntigravityBackup"
FAT32_MAX_FILE_BYTES = (1 << 32) - 1
_RESERVED = re.compile(r"(?i)^(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[1-9\u00b9\u00b2\u00b3])$")
_ILLEGAL = re.compile(r'[\x00-\x1f<>:"|?*]')


def validate_relative_path(rel_path: str) -> Path:
    parts = rel_path.replace("\\", "/").split("/")
    for segment in parts:
        if (not segment or segment in (".", "..") or segment.endswith((".", " "))
                or _ILLEGAL.search(segment) or len(segment.encode("utf-16-le")) > 510
                or _RESERVED.fullmatch(segment.split(".")[0].rstrip())):
            raise ValueError("Invalid Windows path component")
    return Path(*parts)


def sanitize_root_folder(name: str) -> str:
    path = validate_relative_path(name)
    if len(path.parts) != 1:
        raise ValueError("Backup root must be a single folder name")
    return path.name


def safe_resolve(backup_root: Path, rel_path: str) -> Path:
    relative = validate_relative_path(rel_path)
    root = backup_root.resolve()
    path = root / relative
    resolved = path.resolve()
    if (not resolved.is_relative_to(root)
            or os.path.normcase(str(resolved)) != os.path.normcase(str(path))):
        raise ValueError("Backup path crosses a symbolic link or junction")
    if os.name == "nt":
        # A reparse point can resolve to a spelling that differs only in case.
        ancestor = root
        for part in relative.parts:
            ancestor /= part
            try:
                attributes = ancestor.lstat().st_file_attributes
            except FileNotFoundError:
                break
            if attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                raise ValueError("Backup path crosses a symbolic link or junction")
    return path


def disambiguate_path(backup_root: Path, rel_path: Path, sha256: str, *, matches=None) -> Path:
    path = safe_resolve(backup_root, str(rel_path))
    if not path.exists() or (matches is not None and matches(path)):
        return path
    for index in range(1, 10001):
        suffix = f"__{sha256[:8]}" + (f"_{index}" if index > 1 else "")
        stem = path.stem
        while len((stem + suffix + path.suffix).encode("utf-16-le")) > 510:
            if not stem:
                return disambiguate_path(backup_root, rel_path.with_suffix(""), sha256, matches=matches)
            stem = stem[:-1]
        candidate = safe_resolve(
            backup_root, str(rel_path.with_name(f"{stem}{suffix}{path.suffix}")))
        if not candidate.exists() or (matches is not None and matches(candidate)):
            return candidate
    raise OSError("Too many backup filename collisions")


def _windows_volumes(only_letter):
    if os.name != "nt":
        return
    kernel = ctypes.windll.kernel32
    mask = kernel.GetLogicalDrives()
    for index in range(26):
        if not mask & (1 << index):
            continue
        letter = chr(ord("A") + index)
        if only_letter is not None and letter != only_letter:
            continue
        root = f"{letter}:\\"
        kind = {2: "removable", 3: "fixed", 4: "network"}.get(kernel.GetDriveTypeW(root))
        if not kind:
            continue
        label, fs_type = ctypes.create_unicode_buffer(261), ctypes.create_unicode_buffer(261)
        kernel.GetVolumeInformationW(root, label, len(label), None, None, None,
                                     fs_type, len(fs_type))
        yield letter, Path(root), label.value, fs_type.value, kind


def list_drives(root_folder=DEFAULT_ROOT, override_roots=None, *, only_letter=None):
    root_folder = sanitize_root_folder(root_folder)
    volumes = _windows_volumes(only_letter) if override_roots is None else (
        (letter.upper(), Path(root), "", "", "fixed")
        for letter, root in override_roots.items()
        if only_letter is None or only_letter == letter.upper()
    )
    system = os.environ.get("SystemDrive", "C:").upper().rstrip(":")
    drives = []
    for letter, root, label, fs_type, kind in volumes:
        try:
            usage = shutil.disk_usage(root)
            existing = safe_resolve(root, f"{root_folder}/_backup_meta/ledger.sqlite").is_file()
        except (OSError, ValueError):
            continue
        drives.append(dict(letter=letter, root_path=str(root), label=label, fs_type=fs_type,
                           drive_type=kind, total_bytes=usage.total, free_bytes=usage.free,
                           is_system=letter == system, has_existing_backup=existing,
                           max_file_bytes=FAT32_MAX_FILE_BYTES if fs_type.upper() == "FAT32" else None))
    return drives
