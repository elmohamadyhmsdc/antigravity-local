"""CPU-only WD14 anime attribute tagger (0 MB VRAM) for hair/eye veto and character name hints.

Uses the already-installed `models/wd14_tagger_model.onnx` + `models/wd14_tagger_tags.csv`
strictly on `CPUExecutionProvider` (4 threads) so it never touches the RTX 4050 6 GB VRAM budget.
"""

from __future__ import annotations

import csv
from pathlib import Path
from typing import Dict, Optional, Tuple

import cv2
import numpy as np

APP_DIR = Path(__file__).resolve().parent
MODEL_PATH = APP_DIR / "models" / "wd14_tagger_model.onnx"
TAGS_PATH = APP_DIR / "models" / "wd14_tagger_tags.csv"

HAIR_COLOR_TAGS = frozenset({
    "blonde_hair", "blue_hair", "red_hair", "pink_hair", "black_hair",
    "white_hair", "silver_hair", "brown_hair", "green_hair", "purple_hair",
    "orange_hair", "grey_hair", "aqua_hair",
})

EYE_COLOR_TAGS = frozenset({
    "blue_eyes", "red_eyes", "green_eyes", "yellow_eyes", "purple_eyes",
    "brown_eyes", "pink_eyes", "orange_eyes", "black_eyes", "aqua_eyes",
    "grey_eyes",
})

# Visually similar colors under dim/stylized lighting that should not hard-veto each other.
_COMPATIBLE_HAIR = (
    frozenset({"white_hair", "silver_hair", "grey_hair"}),
    frozenset({"black_hair", "brown_hair"}),
    frozenset({"blue_hair", "aqua_hair"}),
    frozenset({"blonde_hair", "orange_hair"}),
    frozenset({"pink_hair", "red_hair"}),
)

_COMPATIBLE_EYES = (
    frozenset({"blue_eyes", "aqua_eyes"}),
    frozenset({"yellow_eyes", "orange_eyes", "brown_eyes"}),
    frozenset({"black_eyes", "brown_eyes", "grey_eyes"}),
    frozenset({"pink_eyes", "red_eyes"}),
)


def _colors_compatible(a: str, b: str, groups: Tuple[frozenset, ...]) -> bool:
    if a == b:
        return True
    return any(a in g and b in g for g in groups)


def format_character_name(raw_tag: str) -> str:
    """Convert Danbooru character tag e.g. 'tifa_lockhart' -> 'Tifa Lockhart'."""
    base = raw_tag.split("(")[0].strip("_ ")
    return " ".join(part.capitalize() for part in base.split("_") if part)


def attributes_conflict(
    attrs_a: Optional[Dict],
    attrs_b: Optional[Dict],
    *,
    hair_thr: float = 0.65,
    eye_thr: float = 0.70,
) -> bool:
    """Return True when two characters have confident, mutually incompatible hair or eye colors."""
    if not attrs_a or not attrs_b:
        return False

    hair_a = attrs_a.get("hair_colors") or {}
    hair_b = attrs_b.get("hair_colors") or {}
    if hair_a and hair_b:
        top_a, score_a = max(hair_a.items(), key=lambda kv: kv[1])
        top_b, score_b = max(hair_b.items(), key=lambda kv: kv[1])
        if score_a >= hair_thr and score_b >= hair_thr and not _colors_compatible(top_a, top_b, _COMPATIBLE_HAIR):
            # Do not veto if either character is visibly multicolored (both colors present on one).
            if hair_a.get(top_b, 0.0) < 0.30 and hair_b.get(top_a, 0.0) < 0.30:
                return True

    eye_a = attrs_a.get("eye_colors") or {}
    eye_b = attrs_b.get("eye_colors") or {}
    if eye_a and eye_b:
        top_a, score_a = max(eye_a.items(), key=lambda kv: kv[1])
        top_b, score_b = max(eye_b.items(), key=lambda kv: kv[1])
        if score_a >= eye_thr and score_b >= eye_thr and not _colors_compatible(top_a, top_b, _COMPATIBLE_EYES):
            if eye_a.get(top_b, 0.0) < 0.30 and eye_b.get(top_a, 0.0) < 0.30:
                return True

    return False


class AnimeAttributeTagger:
    """CPU-only WD14 tagger for hair/eye attributes and top character name hint (0 MB VRAM)."""

    def __init__(self, model_path: Path = MODEL_PATH, tags_path: Path = TAGS_PATH):
        self.model_path = Path(model_path)
        self.tags_path = Path(tags_path)
        self._session = None
        self._input_name: Optional[str] = None
        self._size = 448
        self._tags: list = []  # (name, category)

    @classmethod
    def available(cls, model_path: Path = MODEL_PATH, tags_path: Path = TAGS_PATH) -> bool:
        return Path(model_path).is_file() and Path(tags_path).is_file()

    def _ensure_loaded(self) -> None:
        if self._session is not None:
            return
        if not self.model_path.is_file() or not self.tags_path.is_file():
            raise FileNotFoundError("WD14 tagger model or tags CSV missing")
        import onnxruntime as ort
        from onnx_providers import safe_session_options

        opts = safe_session_options(intra_threads=4)
        # Strictly CPUExecutionProvider: 0 MB GPU VRAM!
        self._session = ort.InferenceSession(
            str(self.model_path), sess_options=opts, providers=["CPUExecutionProvider"]
        )
        inp = self._session.get_inputs()[0]
        self._input_name = inp.name
        shape = getattr(inp, "shape", None) or ()
        if len(shape) >= 3 and isinstance(shape[1], int):
            self._size = int(shape[1])

        tags = []
        with open(self.tags_path, "r", encoding="utf-8") as f:
            reader = csv.DictReader(f)
            for row in reader:
                tags.append((row["name"], int(row.get("category", 0))))
        self._tags = tags

    def _preprocess(self, crop_bgr: np.ndarray) -> np.ndarray:
        h, w = crop_bgr.shape[:2]
        side = max(h, w)
        pad_t = (side - h) // 2
        pad_b = side - h - pad_t
        pad_l = (side - w) // 2
        pad_r = side - w - pad_l
        square = cv2.copyMakeBorder(
            crop_bgr, pad_t, pad_b, pad_l, pad_r, cv2.BORDER_CONSTANT, value=(255, 255, 255)
        )
        resized = cv2.resize(square, (self._size, self._size), interpolation=cv2.INTER_AREA)
        # WD14 expects NHWC float32 BGR in [0, 255].
        return resized.astype(np.float32)[None]

    def tag_crop(
        self,
        crop_bgr: np.ndarray,
        *,
        attr_thr: float = 0.35,
        name_thr: float = 0.70,
    ) -> Dict:
        self._ensure_loaded()
        assert self._session is not None
        probs = self._session.run(None, {self._input_name: self._preprocess(crop_bgr)})[0].reshape(-1)

        hair_colors: Dict[str, float] = {}
        eye_colors: Dict[str, float] = {}
        best_char: Optional[Tuple[str, float]] = None

        limit = min(len(probs), len(self._tags))
        for i in range(limit):
            score = float(probs[i])
            if score < attr_thr:
                continue
            name, cat = self._tags[i]
            if name in HAIR_COLOR_TAGS:
                hair_colors[name] = round(score, 4)
            elif name in EYE_COLOR_TAGS:
                eye_colors[name] = round(score, 4)
            elif cat == 4 and score >= name_thr:
                if best_char is None or score > best_char[1]:
                    best_char = (name, score)

        return {
            "hair_colors": hair_colors,
            "eye_colors": eye_colors,
            "character_name": format_character_name(best_char[0]) if best_char else None,
            "character_name_score": round(best_char[1], 4) if best_char else None,
        }
