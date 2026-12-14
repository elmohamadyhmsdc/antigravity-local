"""Resumable, SHA-256 verified downloader for Photo Edit Real-ESRGAN upscalers.

Downloads weights into `the app/models/photo_edit/upscale/`:
  - RealESRGAN_x4plus.pth          (real photos, ~67 MB)
  - RealESRGAN_x4plus_anime_6B.pth (anime/illustrations, ~18 MB)

Usage:
  venv\\Scripts\\python.exe download_photo_edit_upscale.py --status
  venv\\Scripts\\python.exe download_photo_edit_upscale.py --all
  venv\\Scripts\\python.exe download_photo_edit_upscale.py --photo --anime
"""

import argparse
import hashlib
import os
import sys
import time
import urllib.request
from pathlib import Path
from typing import Dict, Iterable, Optional

APP_DIR = Path(__file__).resolve().parent
UPSCALE_DIR = APP_DIR / "models" / "photo_edit" / "upscale"

MODELS: Dict[str, Dict[str, object]] = {
    "photo": {
        "label": "Real-ESRGAN x4plus (Photo)",
        "filename": "RealESRGAN_x4plus.pth",
        "urls": (
            "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth",
            "https://huggingface.co/lllyasviel/Annotators/resolve/main/RealESRGAN_x4plus.pth",
        ),
        "sha256": "4fa0d38905f75ac06eb49a7951b426670021be3018265fd191d2125df9d682f1",
        "min_bytes": 50 * 1024 * 1024,
    },
    "anime": {
        "label": "Real-ESRGAN x4plus Anime 6B",
        "filename": "RealESRGAN_x4plus_anime_6B.pth",
        "urls": (
            "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth",
        ),
        "sha256": "f872d837d3c90ed2e05227bed711af5671a6fd1c9f7d7e91c911a61f155e99da",
        "min_bytes": 10 * 1024 * 1024,
    },
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as src:
        while True:
            chunk = src.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def is_verified(path: Path, expected_sha256: str, min_bytes: int) -> bool:
    if not path.is_file():
        return False
    if path.stat().st_size < min_bytes:
        return False
    return sha256_file(path) == expected_sha256


def _download_with_resume(
    urls: Iterable[str],
    dest: Path,
    expected_sha256: str,
    min_bytes: int,
    label: str,
) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    last_error: Optional[Exception] = None

    for url in urls:
        for attempt in range(4):
            try:
                offset = part.stat().st_size if part.exists() else 0
                req = urllib.request.Request(
                    url,
                    headers={"User-Agent": "FaceGallery-local-model-setup/1.0"},
                )
                if offset > 0:
                    req.add_header("Range", f"bytes={offset}-")

                with urllib.request.urlopen(req, timeout=60) as resp:
                    content_range = resp.headers.get("Content-Range", "")
                    append = (
                        resp.status == 206
                        and offset > 0
                        and content_range.startswith(f"bytes {offset}-")
                    )
                    mode = "ab" if append else "wb"
                    done = offset if append else 0
                    total_hdr = resp.headers.get("Content-Length")
                    total = (done + int(total_hdr)) if total_hdr and total_hdr.isdigit() else 0
                    next_report = 0.1

                    with part.open(mode) as out:
                        while True:
                            chunk = resp.read(1024 * 1024)
                            if not chunk:
                                break
                            out.write(chunk)
                            done += len(chunk)
                            if total and done / total >= next_report:
                                print(
                                    f"[{label}] {done / 1e6:.1f}/{total / 1e6:.1f} MB",
                                    flush=True,
                                )
                                next_report += 0.1

                size = part.stat().st_size if part.exists() else 0
                if size < min_bytes:
                    part.unlink(missing_ok=True)
                    raise IOError(f"{dest.name}: downloaded file too small ({size} bytes)")

                digest = sha256_file(part)
                if digest != expected_sha256:
                    invalid = part.with_name(part.name + ".invalid")
                    os.replace(part, invalid)
                    raise ValueError(
                        f"{dest.name}: SHA-256 mismatch (got {digest}, expected {expected_sha256})"
                    )

                os.replace(part, dest)
                print(
                    f"[{label}] verified & ready: {dest.name} ({dest.stat().st_size / 1e6:.1f} MB)",
                    flush=True,
                )
                return dest
            except Exception as exc:  # noqa: BLE001
                last_error = exc
                print(f"[{label}] attempt {attempt + 1} failed ({url}): {exc}", flush=True)
                if attempt < 3:
                    time.sleep(min(2 ** attempt, 4))

    raise RuntimeError(f"Failed to download {dest.name}: {last_error}")


def download_model(key: str, *, upscale_dir: Path = UPSCALE_DIR) -> Path:
    spec = MODELS[key]
    dest = upscale_dir / str(spec["filename"])
    expected_sha256 = str(spec["sha256"])
    min_bytes = int(spec["min_bytes"])  # type: ignore[arg-type]
    label = str(spec["label"])

    if is_verified(dest, expected_sha256, min_bytes):
        print(
            f"[{label}] already installed & verified: {dest.name} ({dest.stat().st_size / 1e6:.1f} MB)",
            flush=True,
        )
        return dest

    return _download_with_resume(
        spec["urls"],  # type: ignore[arg-type]
        dest,
        expected_sha256,
        min_bytes,
        label,
    )


def print_status(*, upscale_dir: Path = UPSCALE_DIR, verify_hash: bool = False) -> None:
    print(f"Upscale models directory: {upscale_dir}")
    for key in ("photo", "anime"):
        spec = MODELS[key]
        path = upscale_dir / str(spec["filename"])
        label = str(spec["label"])
        if path.is_file() and path.stat().st_size > 0:
            size_mb = path.stat().st_size / 1e6
            if verify_hash:
                ok = is_verified(path, str(spec["sha256"]), int(spec["min_bytes"]))  # type: ignore[arg-type]
                tag = "[INSTALLED]" if ok else "[CORRUPT]  "
            else:
                tag = "[INSTALLED]"
            print(f"  {tag} {label:32s} {path.name} ({size_mb:.1f} MB)")
        else:
            print(f"  [MISSING]   {label:32s} {path.name}")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Download verified Real-ESRGAN photo edit upscalers.")
    parser.add_argument("--status", action="store_true", help="Print installed vs missing models (read-only).")
    parser.add_argument("--all", action="store_true", help="Download and verify all upscaler models.")
    parser.add_argument("--photo", action="store_true", help="Download RealESRGAN_x4plus.pth.")
    parser.add_argument("--anime", action="store_true", help="Download RealESRGAN_x4plus_anime_6B.pth.")
    args = parser.parse_args(argv)

    if args.status or not (args.all or args.photo or args.anime):
        print_status()
        return 0

    if args.all or args.photo:
        download_model("photo")
    if args.all or args.anime:
        download_model("anime")
    return 0


if __name__ == "__main__":
    sys.exit(main())
