"""Semantic body-pose and surface extractor backed by Florence-2 in venv_ai.

The model runs exclusively inside a persistent ``venv_ai`` subprocess so PyTorch
and transformers are never imported into the main ``venv`` process alongside
``onnxruntime-gpu`` (which triggers 0xc0000374 heap corruption on Windows).
"""

import base64
import io
import json
import os
import queue
import re
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

APP_DIR = Path(__file__).parent
MODEL_DIR = APP_DIR / "models" / "florence-2-base-nsfw-v2-ext"
WORKER_PYTHON = APP_DIR / "venv_ai" / "Scripts" / "python.exe"

POSE_SEMANTICS_VERSION = 1
MAX_POSE_CROPS = 16
DEFAULT_IDLE_TIMEOUT_S = 60.0
STARTUP_TIMEOUT_S = 240.0
PER_IMAGE_TIMEOUT_S = 90.0
RESULT_PREFIX = "@@pose_semantics "

# Canonical surface and AI posture tag rules aligned with mobile PoseTag constants.
_TAG_PATTERNS: Tuple[Tuple[str, Tuple[re.Pattern, ...]], ...] = (
    # 8 surfaces
    (
        "on_bed",
        (
            re.compile(r"\b(?:on|in|across|beside|atop)\s+(?:a|an|the)?\s*(?:\w+\s+)?bed\b", re.I),
            re.compile(r"\b(?:mattress|bedspread|duvet|bedding|bedsheet|headboard)\b", re.I),
            re.compile(r"(?<!flower)(?<!river)\bbed\b", re.I),
        ),
    ),
    (
        "on_couch",
        (
            re.compile(r"\b(?:couch|sofa|loveseat|settee|sectional|futon)\b", re.I),
        ),
    ),
    (
        "on_chair",
        (
            re.compile(r"\b(?:chair|armchair|stool|barstool|bench|recliner|throne)\b", re.I),
        ),
    ),
    (
        "on_floor",
        (
            re.compile(r"\b(?:on\s+(?:a|the)?\s*(?:\w+\s+)?floor|wooden\s+floor|tile\s+floor|flooring|carpet|rug|yoga\s+mat|tatami)\b", re.I),
        ),
    ),
    (
        "against_wall",
        (
            re.compile(r"\b(?:against|leaning\s+(?:on|against)|by)\s+(?:a|the)?\s*(?:\w+\s+)?wall\b", re.I),
        ),
    ),
    (
        "in_water",
        (
            re.compile(r"\b(?:in\s+(?:a|the)?\s*(?:\w+\s+)?(?:water|pool|swimming\s+pool|ocean|sea|lake|river|bathtub|tub|hot\s+tub|jacuzzi|shower)|submerged|wading|swimming)\b", re.I),
        ),
    ),
    (
        "mirror_selfie",
        (
            re.compile(r"\bmirror\s+selfie\b", re.I),
            re.compile(r"\b(?:in\s+front\s+of\s+(?:a|the)\s+mirror|mirror\s+reflection|reflection\s+in\s+(?:a|the)\s+mirror|bathroom\s+mirror)\b", re.I),
        ),
    ),
    (
        "outdoors",
        (
            re.compile(r"\b(?:outdoors?|outside|beach|sand|grass|lawn|meadow|forest|woods|trees|park|patio|balcony|rooftop|mountain|garden|backyard|sunlight)\b", re.I),
        ),
    ),
    # 12 AI postures
    (
        "ai_all_fours",
        (
            re.compile(r"\b(?:on\s+all\s+fours|on\s+(?:her|his|their)?\s*hands\s+and\s+knees|crawling)\b", re.I),
        ),
    ),
    (
        "ai_kneeling",
        (
            re.compile(r"\bkneel(?:s|ing)?\b", re.I),
            re.compile(r"(?<!hands and )\bon\s+(?:her|his|their|one|both)?\s*knees?\b", re.I),
        ),
    ),
    (
        "ai_squatting",
        (
            re.compile(r"\b(?:squat(?:s|ting)?|crouch(?:es|ing)?)\b", re.I),
        ),
    ),
    (
        "ai_lying_back",
        (
            re.compile(r"\b(?:lying\s+(?:flat\s+)?on\s+(?:her|his|their)?\s*back|supine|reclining\s+back|lying\s+back|face\s+up)\b", re.I),
        ),
    ),
    (
        "ai_lying_stomach",
        (
            re.compile(r"\b(?:lying\s+(?:flat\s+)?on\s+(?:her|his|their)?\s*(?:stomach|belly|front|chest)|prone|face\s+down)\b", re.I),
        ),
    ),
    (
        "ai_lying_side",
        (
            re.compile(r"\b(?:lying\s+on\s+(?:her|his|their)?\s*side|side[- ]lying|curled\s+on\s+(?:her|his|their)?\s*side)\b", re.I),
        ),
    ),
    (
        "ai_bending_over",
        (
            re.compile(r"\b(?:bend(?:s|ing)?\s+(?:over|forward)|bent\s+(?:over|forward)|leaning\s+(?:far\s+)?forward)\b", re.I),
        ),
    ),
    (
        "ai_sitting_floor",
        (
            re.compile(r"\b(?:sit(?:s|ting)?|seated)\s+(?:cross[- ]legged\s+)?on\s+(?:a|the)?\s*(?:\w+\s+)?(?:floor|ground|rug|carpet|mat|grass|sand)\b", re.I),
            re.compile(r"\bcross[- ]legged\b", re.I),
        ),
    ),
    (
        "ai_straddling",
        (
            re.compile(r"\b(?:straddl(?:e|es|ing)|mounted\s+on|sitting\s+astride|astride)\b", re.I),
        ),
    ),
    (
        "ai_stretching",
        (
            re.compile(r"\b(?:stretch(?:es|ing)?|arching\s+(?:her|his|their)?\s*back|arched\s+back|bridge\s+pose|backbend|splits?)\b", re.I),
        ),
    ),
    (
        "ai_embracing",
        (
            re.compile(r"\b(?:embrac(?:e|es|ing)|hugg(?:ing|ed)|hugs|cuddling|snuggling|holding\s+each\s+other|arms\s+around)\b", re.I),
        ),
    ),
    (
        "ai_looking_back",
        (
            re.compile(r"\b(?:looking\s+back|glancing\s+back|looking\s+over\s+(?:her|his|their)?\s*shoulder|turned\s+(?:her|his|their)?\s*head\s+back)\b", re.I),
        ),
    ),
)

_MIRROR_WORD = re.compile(r"\bmirror\b", re.I)
_SELFIE_WORD = re.compile(r"\b(?:selfie|phone|smartphone|camera|reflection)\b", re.I)


def model_available(
    model_dir: Path = MODEL_DIR,
    worker_python: Path = WORKER_PYTHON,
) -> bool:
    """Return True when Florence-2 weights and the isolated ``venv_ai`` python exist."""
    enabled = os.environ.get("AG_FLORENCE_CAPTIONS", "1").strip().lower() not in (
        "0",
        "false",
        "no",
        "off",
    )
    if not enabled:
        return False
    return (Path(model_dir) / "model.safetensors").is_file() and Path(worker_python).is_file()


def extract_pose_tags(caption: str) -> List[str]:
    """Deterministically extract canonical surface and AI posture tags from a caption."""
    text = (caption or "").strip()
    if not text:
        return []
    tags: List[str] = []
    for tag, patterns in _TAG_PATTERNS:
        if tag == "mirror_selfie":
            if any(p.search(text) for p in patterns) or (
                _MIRROR_WORD.search(text) and _SELFIE_WORD.search(text)
            ):
                tags.append(tag)
            continue
        if any(p.search(text) for p in patterns):
            tags.append(tag)
    return tags


def _normalize_summary(text: str) -> str:
    cleaned = re.sub(r"<[^>]+>", " ", text or "")
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    return cleaned.rstrip(" .!?,")


def _normalize_result(raw_item: Any) -> Optional[Dict[str, Any]]:
    if raw_item is None:
        return None
    if isinstance(raw_item, dict):
        summary = _normalize_summary(str(raw_item.get("summary") or raw_item.get("caption") or ""))
        raw_tags = raw_item.get("tags")
        if isinstance(raw_tags, list):
            seen = set()
            tags: List[str] = []
            for t in raw_tags:
                s = str(t or "").strip()
                if s and s not in seen:
                    seen.add(s)
                    tags.append(s)
        else:
            tags = extract_pose_tags(summary)
        if not summary and not tags:
            return None
        return {"tags": tags, "summary": summary}
    return None


class PoseSemanticsWorker:
    """Persistent subprocess client managing the ``venv_ai`` Florence-2 worker."""

    def __init__(
        self,
        worker_python: Path = WORKER_PYTHON,
        model_dir: Path = MODEL_DIR,
        worker_command: Optional[List[str]] = None,
        idle_timeout_s: float = DEFAULT_IDLE_TIMEOUT_S,
        startup_timeout_s: float = STARTUP_TIMEOUT_S,
        per_image_timeout_s: float = PER_IMAGE_TIMEOUT_S,
    ) -> None:
        self.worker_python = Path(worker_python)
        self.model_dir = Path(model_dir)
        self.worker_command = worker_command
        self.idle_timeout_s = float(idle_timeout_s)
        self.startup_timeout_s = float(startup_timeout_s)
        self.per_image_timeout_s = float(per_image_timeout_s)

        self._lock = threading.RLock()
        self._proc: Optional[subprocess.Popen] = None
        self._lines: Optional["queue.Queue[Optional[str]]"] = None
        self._idle_timer: Optional[threading.Timer] = None
        self._warm = False

    def is_running(self) -> bool:
        with self._lock:
            return self._proc is not None and self._proc.poll() is None

    def available(self) -> bool:
        if self.worker_command is not None:
            return True
        return model_available(self.model_dir, self.worker_python)

    def _cancel_timer_locked(self) -> None:
        if self._idle_timer is not None:
            self._idle_timer.cancel()
            self._idle_timer = None

    def _arm_timer_locked(self) -> None:
        self._cancel_timer_locked()
        if self.idle_timeout_s > 0:
            timer = threading.Timer(self.idle_timeout_s, self.unload)
            timer.daemon = True
            timer.start()
            self._idle_timer = timer

    def _spawn_locked(self) -> bool:
        if self._proc is not None and self._proc.poll() is None:
            return True
        if self.worker_command is not None:
            cmd = list(self.worker_command)
        else:
            if not model_available(self.model_dir, self.worker_python):
                return False
            cmd = [str(self.worker_python), "-u", str(Path(__file__).resolve()), "--worker"]

        try:
            proc = subprocess.Popen(
                cmd,
                cwd=str(APP_DIR),
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                env=dict(
                    os.environ,
                    PYTHONIOENCODING="utf-8",
                    HF_HUB_OFFLINE="1",
                    TRANSFORMERS_OFFLINE="1",
                ),
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
        except Exception as exc:
            print(f"[POSE_SEMANTICS] Worker failed to start: {exc}")
            self._proc = None
            self._lines = None
            return False

        line_queue: "queue.Queue[Optional[str]]" = queue.Queue()

        def _reader() -> None:
            try:
                assert proc.stdout is not None
                for raw in proc.stdout:
                    line_queue.put(raw.decode("utf-8", errors="replace"))
            except Exception:
                pass
            finally:
                line_queue.put(None)

        threading.Thread(target=_reader, daemon=True).start()
        self._proc = proc
        try:
            from mobile_api import process_guard
            process_guard.attach_child(proc)
        except Exception:
            pass
        self._lines = line_queue
        self._warm = False
        return True

    def unload(self) -> None:
        """Terminate the persistent worker and cancel its idle timer."""
        with self._lock:
            self._cancel_timer_locked()
            proc = self._proc
            self._proc = None
            self._lines = None
            self._warm = False
        if proc is None:
            return
        try:
            if proc.poll() is None and proc.stdin is not None:
                try:
                    proc.stdin.write(b'{"cmd":"quit"}\n')
                    proc.stdin.flush()
                    proc.stdin.close()
                except Exception:
                    pass
            if proc.poll() is None:
                try:
                    proc.wait(timeout=2.0)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5.0)
        except Exception:
            try:
                if proc.poll() is None:
                    proc.kill()
            except Exception:
                pass
        finally:
            if proc.stdout is not None:
                try:
                    proc.stdout.close()
                except Exception:
                    pass

    def _send_and_read_locked(self, payload: bytes, count: int) -> Optional[List[Optional[Dict[str, Any]]]]:
        if not self._spawn_locked():
            return None
        proc = self._proc
        lines = self._lines
        assert proc is not None and lines is not None and proc.stdin is not None
        try:
            proc.stdin.write(payload)
            proc.stdin.flush()
        except Exception:
            return None

        timeout = (
            (self.per_image_timeout_s * max(1, count))
            if self._warm
            else (self.startup_timeout_s + self.per_image_timeout_s * max(0, count - 1))
        )
        deadline = time.monotonic() + timeout
        while True:
            remaining = max(0.05, deadline - time.monotonic())
            try:
                line = lines.get(timeout=remaining)
            except queue.Empty:
                print("[POSE_SEMANTICS] Worker timed out waiting for batch response")
                return None
            if line is None:
                return None
            if not line.startswith(RESULT_PREFIX):
                continue
            try:
                data = json.loads(line[len(RESULT_PREFIX) :])
            except ValueError:
                continue
            raw_results = data.get("results")
            if isinstance(raw_results, list):
                self._warm = True
                out: List[Optional[Dict[str, Any]]] = []
                for idx in range(count):
                    item = raw_results[idx] if idx < len(raw_results) else None
                    out.append(_normalize_result(item))
                return out

    def analyze_crops(self, crops: Sequence[bytes]) -> List[Optional[Dict[str, Any]]]:
        """Run Florence-2 semantic pose extraction on 1..MAX_POSE_CROPS image byte blobs."""
        if not crops:
            return []
        if len(crops) > MAX_POSE_CROPS:
            raise ValueError(f"Expected at most {MAX_POSE_CROPS} crops, got {len(crops)}")
        encoded = [base64.b64encode(bytes(c)).decode("ascii") for c in crops]
        payload = (json.dumps({"cmd": "caption_batch", "crops": encoded}) + "\n").encode("utf-8")

        with self._lock:
            self._cancel_timer_locked()
            was_running = self.is_running()
            result = self._send_and_read_locked(payload, len(crops))
            if result is None:
                self.unload()
                # Retry once if a stale idle worker crashed before answering.
                if was_running:
                    result = self._send_and_read_locked(payload, len(crops))
                    if result is None:
                        self.unload()
            if result is not None:
                self._arm_timer_locked()
                return result
            raise RuntimeError("Florence-2 pose-semantics worker failed or timed out.")


_default_worker_lock = threading.Lock()
_default_worker: Optional[PoseSemanticsWorker] = None


def get_worker() -> PoseSemanticsWorker:
    global _default_worker
    with _default_worker_lock:
        if _default_worker is None:
            _default_worker = PoseSemanticsWorker()
        return _default_worker


def compute_pose_semantics(crops: Sequence[bytes]) -> List[Optional[Dict[str, Any]]]:
    """Analyze up to 16 body crop blobs using the persistent worker."""
    return get_worker().analyze_crops(crops)


def unload_worker() -> None:
    """Unload the persistent ``venv_ai`` pose-semantics worker."""
    with _default_worker_lock:
        worker = _default_worker
    if worker is not None:
        worker.unload()


def _worker_main() -> None:
    """``venv_ai`` entrypoint reading JSON-lines commands from stdin."""
    from PIL import Image
    from florence_captioner import FlorenceCaptioner, clean_caption

    captioner = FlorenceCaptioner()
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except ValueError:
            continue
        cmd = req.get("cmd")
        if cmd == "quit":
            break
        if cmd == "ping":
            print(RESULT_PREFIX + json.dumps({"ok": True}), flush=True)
            continue
        if cmd != "caption_batch":
            print(RESULT_PREFIX + json.dumps({"results": []}), flush=True)
            continue

        encoded_crops = req.get("crops") or []
        results: List[Optional[Dict[str, Any]]] = []
        for b64 in encoded_crops:
            try:
                blob = base64.b64decode(b64, validate=True)
                with Image.open(io.BytesIO(blob)) as img:
                    rgb = img.convert("RGB")
                raw_caption = captioner.caption(
                    rgb,
                    task="<DETAILED_CAPTION>",
                    max_new_tokens=56,
                    num_beams=1,
                )
                summary = clean_caption(raw_caption, max_words=25)
                tags = extract_pose_tags(summary or raw_caption)
                results.append({"tags": tags, "summary": summary})
            except Exception as exc:
                print(f"[POSE_SEMANTICS] crop error: {exc}", file=sys.stderr)
                results.append(None)
        print(RESULT_PREFIX + json.dumps({"results": results}), flush=True)


if __name__ == "__main__":
    if "--worker" in sys.argv:
        _worker_main()
