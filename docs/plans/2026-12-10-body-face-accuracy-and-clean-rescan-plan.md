# Body & Face Accuracy Upgrades + Full Clean Rescan (Preserve Named People) Implementation Plan

> **For Executing Agent:** Implement Phases 1–5 sequentially on `main` (do NOT create git worktrees unless explicitly instructed by the user). Follow TDD: write/extend failing tests first, verify failure, implement cleanly, verify pass, and never touch `the app/data/`, `the app/mobile_workspace/`, `the app/models/` existing weights, running PC servers, or connected phones unless explicitly authorized. Respect the repo's standing rules in `.agent/rules/project-context.md` and `the app/.agent/rules/r.md` (read `docs/ANTIGRAVITY_HANDOFF.md` in full first and update it at the end with exact verification outcomes).

**Goal:** Dramatically improve body detection, body contour/outline accuracy, unclothed/topless body matching, and face detection/embedding accuracy on RTX 4050 6 GB, AND add a crash-safe **Clean Rescan Library (Keep Named People)** flow on mobile that wipes all stale/noisy detections and rescans the entire library from scratch without losing named people, named characters, groups, LoRAs, datasets, tattoos, or confirmed identity anchors.

**Architecture:**
- **PC (`the app/`):** Pure ONNX Runtime upgrades inside the existing `venv` (zero PyTorch/CUDA changes to `venv`, zero breaking OpenAPI contract changes, transparent fallback to existing models when optional upgraded ONNX weights are absent):
  1. `YOLO11l-seg` (`models/body/yolo11l-seg.onnx`) for per-person bounding boxes + pixel-exact instance masks on real humans (retaining `yolox_m_humanart.onnx` for illustrated/character scans and fallback).
  2. `RTMPose-l` (`models/body/rtmpose_l_body7.onnx`, 384×288) auto-detected from ONNX input shape with fallback to `rtmpose_m_body7.onnx` (256×192).
  3. `DINOv2-with-registers-small` (`models/reid/dinov2_vits14_reg4.onnx`, 384-d, drop-in compatible with existing DB/OpenAPI `patchEmbeddingDim = 384`) fed **foreground-masked** crops (neutral gray background fill) so bedsheets/walls/lighting no longer dominate exposed-body comparisons.
  4. Anatomical verification gate (rejecting pillow/bedsheet/furniture false positives), multi-person close-up exposed-body synthesis, fixed `RMBG-1.4` min-max stretch bug + instance-mask-gated `OutlineEngine`, automatic suppression of clothing-only `OSNet` and HSV outfit histograms on topless/unclothed bodies, rotation-aware (`0°/90°/180°/270°`) face detection for lying-down poses, and horizontal-flip TTA for `w600k_r50` and `glintr100@1`.
- **Mobile (`mobile/`):** Zero Drift schema bump (stays **schema v24**). Tighter calibrated `VerifiedBodyMatcher` & `ExposedMatcher` thresholds, plus a new durable `CleanRescanService` persisted in `settings` (`clean_rescan.*`) and `FileStore` (`avatar_seed/`). Before wiping stale detections and resetting all non-AI `media` rows to `pending`, it snapshots Golden Seed embeddings (`buffalo_l` + `glintr100@1` / `ccip`), confirmed face/body box anchors, and cover thumbnails for every named person & character, bypasses stale `.json` sidecars during the clean rescan, immediately re-attaches confirmed anchors during `PhotoResultStore.store(...)`, injects seed models in `GroupingInputs.models()` until fresh faces accumulate, and cleanly retires seed data after the final grouping pass completes.

**Tech Stack:** Python (`the app/venv` ONNX Runtime CUDA/CPU, `the app/venv_ai` only for one-time CPU ONNX export of `dinov2_vits14_reg4` and optional `yolo11l-seg`), OpenCV, NumPy, SciPy; Flutter / Dart (`mobile/`), Drift SQLite (schema v24), Riverpod, `flutter gen-l10n`.

---

## Verified Baseline & Non-Negotiable Guardrails

1. **Drift schema stays v24.** Do NOT bump `currentSchemaVersion`. Persist all clean-rescan state in existing `settings` table (`clean_rescan.*`) and `FileStore` (`avatar_seed/<personId>.jpg`).
2. **OpenAPI contract stays 100% backward compatible.** Golden fixtures must pass `the app/mobile_api/contract/validate_contract.py` and `test_mobile_api_contract.py`. Keep `patchEmbeddingDim = 384`, `buffalo_l@1` (512-d), `glintr100@1` (512-d), `ccip-caformer24@1` (768-d) unchanged so **Reface** (`HyperSwap` / `InSwapper`) and existing named-person seeds remain 100% compatible.
3. **RTX 4050 6 GB WDDM safety:** Every new/upgraded ONNX session MUST be created via `the app/onnx_providers.py` (`safe_onnx_providers`, `safe_session_options`, `create_inference_session` with bounded `mem_limit_mb <= 1024`) — never raw unbounded CUDA sessions!
4. **Preserve real data:** Never touch `the app/data/`, `the app/mobile_workspace/`, existing models in `the app/models/`, or live server/phone processes. Always run Python tests from an isolated empty temp directory with `PYTHONPATH="D:\AndroidScan\gallary\the app"`.
5. **Known pre-existing failures (do not hide or break):** `the app/test_undress.py` (7 CPU failures), `mobile/test/domain/scan_engine_test.dart` (2 timing failures), and the 11 pre-existing unrelated Flutter UI copy/navigation drift failures recorded in `docs/ANTIGRAVITY_HANDOFF.md`.

---

## Phase 1 — Upgraded ONNX Model Downloader/Exporter & Loaders (`the app/`)

### Task 1.1: Create `the app/download_accuracy_models.py`

**Files:**
- Create: `the app/download_accuracy_models.py`
- Test: `the app/test_body_accuracy_upgrades.py`

**Design details:**
Provide a standalone, resumable, hash/size-verified CLI helper following the proven two-step pattern in `the app/export_dinov2.py` and `the app/download_upgrades.py`:
- `--rtmpose-l`: Downloads OpenMMLab official ONNX SDK archive:
  - URL: `https://download.openmmlab.com/mmpose/v1/projects/rtmposev1/onnx_sdk/rtmpose-l_simcc-body7_pt-body7_700e-384x288-71d7b7e9_20230629.zip`
  - Extracts `*end2end.onnx` atomically via `.part` -> `the app/models/body/rtmpose_l_body7.onnx`.
  - Verifies with `onnxruntime` (input shape `[*, 3, 384, 288]` or `[1, 3, 384, 288]`).
- `--yolo11-seg`: Downloads pre-exported `yolo11l-seg.onnx` (static 640×640 COCO 80-class instance segmentation, ~105 MB) from Hugging Face (`unileon-robotics/YOLO11-ONNX` or `MikeLud/ObjectDetectionYOLO11-ONNX` with `--url` override and optional `--export-ultralytics` fallback if user wants local export via `venv_ai`) atomically via `.part` -> `the app/models/body/yolo11l-seg.onnx`.
  - Verifies with `onnxruntime` that outputs match Ultralytics segmentation layout (`output0` `(1, 116, 8400)` and `output1` `(1, 32, 160, 160)`).
- `--dinov2-reg`: Mirrors `the app/export_dinov2.py` exactly for `facebook/dinov2-with-registers-small` (384-d):
  - Step 1 (`venv_ai\Scripts\python.exe download_accuracy_models.py --dinov2-reg`): CPU-only download via `transformers.AutoModel.from_pretrained("facebook/dinov2-with-registers-small")` -> exports pooled CLS `(batch, 384)` to `models/reid/dinov2_vits14_reg4.onnx.part` + `.probe.npz`.
  - Step 2 (`venv\Scripts\python.exe download_accuracy_models.py --dinov2-reg --verify`): verifies max diff vs PyTorch `< 1e-2` and dynamic batch `(1, 384)` & `(2, 384)` in `onnxruntime`, then atomically `os.replace` to `models/reid/dinov2_vits14_reg4.onnx`.
- `--status`: Read-only inventory print showing which upgraded vs baseline models are installed on disk (never downloads).

### Task 1.2: Upgrade `the app/body_detector.py` (YOLO11-seg Instance Detector + Dynamic RTMPose-l)

**Files:**
- Modify: `the app/body_detector.py`
- Test: `the app/test_body_accuracy_upgrades.py`

**Exact changes:**
1. Extend `Body` dataclass:
   ```python
   @dataclass
   class Body:
       bbox: np.ndarray                         # x1, y1, x2, y2 (float32, image pixels)
       score: float
       kpts: Optional[np.ndarray] = None        # (17, 2)
       kpt_scores: Optional[np.ndarray] = None  # (17,)
       mask: Optional[np.ndarray] = None        # optional uint8 (bh, bw) binary mask inside integer bbox [x1:x2, y1:y2]
       mask_origin: Optional[Tuple[int, int]] = None  # (x1, y1) pixel origin of `mask`
   ```
   *(Store `mask` cropped tightly to the body's integer bbox `[x1:x2, y1:y2]` instead of full-image `(H, W)` so memory stays tiny even on 4K images with 10 people!)*
2. Add `YoloSegPersonDetector`:
   - Path constant: `YOLO_SEG_FILE = "yolo11l-seg.onnx"` inside `MODELS_DIR` (`the app/models/body/yolo11l-seg.onnx`).
   - Uses `default_providers()` (`safe_onnx_providers(mem_limit_mb=1024)`) + `safe_session_options()`.
   - Pure NumPy/OpenCV preprocessing: 640×640 letterbox (pad bottom/right or centered with `114`, RGB `/ 255.0`, NCHW float32).
   - Pure NumPy/OpenCV postprocessing for Ultralytics YOLOv8/YOLO11-seg:
     - `output0`: `(1, 4 + nc + 32, num_anchors)` where `nc = 80` (person = class `0`).
     - Filter `person_score >= score_thr`, convert `cx, cy, bw, bh` -> `x1, y1, x2, y2`, run `cv2.dnn.NMSBoxes(..., nms_iou=0.50)`.
     - For each kept person, compute instance mask: `sigmoid(mask_coeffs @ protos.reshape(32, -1)).reshape(mh, mw)`, crop proto region corresponding to unpadded image area, resize to bbox `(bw, bh)` in original image pixels, threshold `>= 0.50` -> tight uint8 `(bh, bw)` mask + `mask_origin=(ix1, iy1)`.
   - Implement `detect_with_masks(img_bgr, score_thr=0.5, min_height=48)` returning `(dets_Nx5, masks_list)` AND `detect_multiscale_with_masks(...)` (full frame + optional 1024 tiles for large images, dropping edge-cut tile boxes and preserving the winning mask through `merge_person_boxes`).
3. Upgrade `PoseEstimator` to auto-adapt to `rtmpose_l_body7.onnx` (`384x288`) OR `rtmpose_m_body7.onnx` (`256x192`):
   - Inspect `self.session.get_inputs()[0].shape`: read `(H, W)` from indices `(2, 3)` when integer (defaulting to `(256, 192)` if dynamic/unknown).
   - Set `self.H`, `self.W` per instance instead of class constants so both `rtmpose-m` (256×192) and `rtmpose-l` (384×288) work seamlessly!
   - In `BodyAnalyzer.load()`: prefer `rtmpose_l_body7.onnx` if present and valid (`> 40 MB`), else fall back to `rtmpose_m_body7.onnx`.
   - In `BodyAnalyzer`: keep `self.detector` (`yolox_m_humanart.onnx`) AND load optional `self.seg_detector = YoloSegPersonDetector(...)` when `yolo11l-seg.onnx` exists.
   - Add `analyze(img_bgr, score_thr=0.5, *, prefer_seg=True)`:
     - When `prefer_seg` is True and `self.seg_detector is not None`: run `seg_detector` to get high-precision boxes + per-person `mask` + `RTMPose` keypoints.
     - When `prefer_seg` is False (e.g., explicitly illustrated/anime sources) or `seg_detector is None`: use `yolox_m_humanart.onnx` as before.
   - Preserve `recover_for_faces(...)`: uses `seg_detector` when available (carrying recovered `mask` too!), else falls back to `self.detector._raw`.

### Task 1.3: Upgrade `the app/body_embeddings.py` Model Preference (`dinov2_vits14_reg4.onnx`)

**Files:**
- Modify: `the app/body_embeddings.py`
- Test: `the app/test_body_embeddings.py`

**Exact changes:**
- Add `REG4_MODEL_PATH = APP_DIR / "models" / "reid" / "dinov2_vits14_reg4.onnx"`.
- Add helper `resolve_model_path(path=None) -> Path`: returns `REG4_MODEL_PATH` if `path is None and REG4_MODEL_PATH.is_file()`, else `MODEL_PATH`.
- Update `model_available(path=None)` and `DinoEmbedder.__init__(model_path=None, ...)` to use `resolve_model_path`.
- Existing tests passing explicit `model_path` or mocking `MODEL_PATH` keep passing identically.

---

## Phase 2 — PC Body Detection Filtering, Exact Outlines & Unclothed-Safe Body Matching (`the app/`)

### Task 2.1: Anatomical Verification Gate (Eliminate Pillow / Bedsheet / Furniture False Positives)

**Files:**
- Modify: `the app/body_detector.py` (add pure helper `is_plausible_human_body`)
- Modify: `the app/analysis.py` (wire gate after `body.analyze` + `recover_for_faces`)
- Modify: `the app/mobile_api/engines.py` (apply NudeNet confirmation rescue before dropping borderline faceless bodies)
- Test: `the app/test_body_accuracy_upgrades.py`, `the app/test_analysis.py`

**Exact rules for `is_plausible_human_body(body, img_shape, *, has_face=False, has_exposed_region=False, is_forced=False) -> bool`:**
1. Always accept if `is_forced` or `has_face` or `has_exposed_region`.
2. If `body.kpts is None or body.kpt_scores is None`: require `body.score >= 0.72` (never accept weak 0.50 pose-less boxes on furniture!).
3. With `kpts` & `kpt_scores`:
   - Count reliable keypoints `vis = (kpt_scores >= 0.45)` inside/near `bbox` (10% bbox margin).
   - Reject if `vis.sum() < 3` (a pillow/shadow/blanket with 0–2 stray noisy points is dropped!).
   - Also compute bounding spread of reliable keypoints `(kw, kh)`: reject if `max(kw, kh) < 0.12 * max(bw, bh)` (all keypoints collapsed to a tiny dot inside a huge box = hallucinated background box!).
   - Also reject degenerate extreme boxes: `bw < 24 or bh < 32` or (`body.score < 0.60` and `vis.sum() < 5` and no torso/shoulder/hip pair visible).
4. **Order in `engines.py` / `analysis.py`:**
   - Do NOT drop a faceless unclothed close-up that `RTMPose` missed before `NudeNet 640m` runs!
   - Specifically: tag borderline bodies (`not has_face and not kpt_valid`) or filter them cleanly:
     - In `analysis.analyze_frame`: if `not options.sensitive and not options.body_embeddings`, apply `is_plausible_human_body` immediately (respecting `kind == "person"` overrides and `has_face` from `associate_faces_bodies`).
     - When `options.sensitive` or `options.body_embeddings` is True: run `NudeNet 640m` FIRST in `engines.py._sensitive_for`, check which bodies contain a confident exposed region (`score >= 0.55`), then drop any faceless body failing `is_plausible_human_body(..., has_exposed_region=...)` and re-index `pairs`, `appearances`, `osnet_v1`, `body_outlines`, `sensitive` cleanly!
     - *(Alternative simpler & even cleaner flow: keep `is_plausible_human_body` inside `analysis.py` for non-exposed bodies, AND let `_sensitive_for` synthesize a clean `partial` body for ANY uncovered exposed region from `NudeNet 640m`! That way false-positive furniture boxes are ALWAYS dropped early, AND real unclothed close-ups without keypoints are ALWAYS cleanly captured by `NudeNet 640m`!)*
     - **Choose this cleaner 2-step flow:**
       1. `analysis.py`: filter out faceless bodies that fail `is_plausible_human_body` (preserving any body with a paired face, or `>= 3` spread keypoints, or forced by `kind_overrides`).
       2. `engines.py._sensitive_for`: synthesize a clean `partial` body box for **any** unassigned exposed chest/lower `NudeNet` regions (`score >= 0.55`, clustered by spatial proximity if multiple separate close-ups exist) — **NOT gated on `if not people and not figures`!** That way even if person A is in the background, an unclothed close-up of person B (or a close-up after a fake box was filtered) still gets a clean `partial` body + DINOv2 embedding + outline!

### Task 2.2: Fix `the app/outlines.py` (RMBG Bug + YOLO11-seg Instance Mask Precision)

**Files:**
- Modify: `the app/outlines.py`
- Modify: `the app/mobile_api/engines.py` (compute outline for synthesized `partial` bodies too!)
- Test: `the app/test_outlines.py`, `the app/test_body_accuracy_upgrades.py`

**Exact changes in `the app/outlines.py`:**
1. **Fix RMBG empty-crop min-max bug (lines 438–443):**
   ```python
   raw_mask = out[i, 0] if out.ndim == 4 else out[i]
   mi, ma = float(raw_mask.min()), float(raw_mask.max())
   # Never stretch a flat/background-only response into a fake foreground blob.
   if ma < 0.35 or (ma - mi) < 0.15:
       continue
   norm_mask = (raw_mask - mi) / (ma - mi + 1e-8)
   ```
2. **Use `Body.mask` (from `YOLO11l-seg`) when present:**
   - Inside `body_outlines(img, bodies)`:
     - Check if `b` carries `mask` (`uint8` bbox-local binary mask) and `mask_origin = (mx0, my0)`.
     - Place `b.mask` into the padded crop coordinate frame `(ch, cw)` as `inst_mask`.
     - If RMBG succeeds AND `inst_mask` is present:
       - Dilate `inst_mask` by ~4% of `max(cw, ch)` (`inst_dilated`) so fine hair/fingers at edges are preserved, then compute `refined = cv2.bitwise_and(bin_mask, inst_dilated)`.
       - If `refined` covers at least 25% of `inst_mask` area, pass `refined` to `mask_to_polygon(..., prefer=pref or inst_mask)` — giving sub-pixel hair/skin edges from RMBG **strictly trapped inside THIS person's instance mask** (impossible to jump onto bedsheets, pillows, or a second person!).
       - Otherwise fall back directly to `inst_mask` -> `mask_to_polygon(inst_mask, prefer=pref)`!
     - If `inst_mask` is absent (e.g., `YOLOX` fallback or `partial` synthetic body): use fixed RMBG + `prefer=pref` (or central region preference when `pref is None`, never grabbing a corner background blob!).
3. **Outline for synthesized `partial` bodies in `engines.py._sensitive_for`:**
   - When `options.outlines` is True and `_sensitive_for` appends a synthesized `partial` body, run `self._outline_engine.body_outlines(img, [synth_body])` (using `OutlineEngine` lazily) and store the polygon instead of `None`.

### Task 2.3: Foreground-Masked DINOv2 Body Embeddings (`the app/body_embeddings.py`)

**Files:**
- Modify: `the app/body_embeddings.py`
- Modify: `the app/mobile_api/engines.py` (pass `body_mask` / `body_outline` into `_bodies_as_dicts`)
- Test: `the app/test_body_embeddings.py`, `the app/test_body_accuracy_upgrades.py`

**Exact changes:**
1. Add helper `apply_foreground_mask(patch_bgr: np.ndarray, patch_box, *, body_mask=None, mask_origin=None, outline_poly=None) -> np.ndarray`:
   - If `body_mask` is provided (from `YOLO11l-seg`) or `outline_poly` (image-pixel polygon from `OutlineEngine`):
     - Build a binary mask aligned to `patch_box = [x1, y1, x2, y2]`.
     - Only apply the mask if foreground occupies at least **15%** of `patch_box` (guard against misaligned/empty masks destroying the patch).
     - Replace background pixels (`mask == 0`) with neutral ImageNet mean BGR `(104, 116, 124)` (which maps to `0.0` after ImageNet normalization!).
     - Smooth mask edge slightly (3×3 Gaussian) to avoid sharp artificial edges that ViT attention locks onto.
2. Update `analyse_body(img_bgr, body, regions, embedder)`:
   - Apply `apply_foreground_mask(...)` to BOTH `chest_patch` and `lower_patch` BEFORE `embedder.embed(patches)`!
   - Also compute `skin_tone_lab` and `micro_marks` strictly inside `foreground_mask & skin_mask` so beige sheets/wooden walls never corrupt `skin_tone_lab` or generate fake moles!
3. Update `_bodies_as_dicts(bodies, outlines=None)` in `the app/mobile_api/engines.py` to include optional `"mask"`, `"mask_origin"`, and `"outline"` so `analyse_bodies` uses them automatically during scans (and when `/v1/analyze/sensitive?embeddings=true` runs backfill, fall back gracefully when mask is absent).

### Task 2.4: Suppress Clothing-Only `OSNet` & HSV Outfit Linking on Unclothed/Topless Bodies

**Files:**
- Modify: `the app/body_reid.py`
- Modify: `the app/mobile_api/engines.py`
- Modify: `the app/person_linking.py`
- Test: `the app/test_body_accuracy_upgrades.py`, `the app/test_event_linking.py`, `the app/test_body_association.py`

**Exact changes:**
1. **`the app/body_reid.py` (`BodyReid.describe`):**
   - Add helper `_bare_skin_share(crop_bgr) -> float` using YCrCb skin range `(0, 133, 77)..(255, 173, 127)` on the central torso/body crop `[15%:85% height, 20%:80% width]`.
   - Accept optional `exposed_body_indices: Optional[set] = None` in `describe(image, bodies, exposed_body_indices=None)`.
   - Skip `OSNet` (leave `result[i] = None`) when `i in exposed_body_indices` OR `_bare_skin_share(crop) >= 0.45`!
   - In `the app/mobile_api/engines.py`: run `_sensitive_for` (or pass exposed body indices) before `BodyReid.describe` (or null out `res.osnet_v1[i] = None` for any body with an exposed chest/lower `NudeNet` region `score >= 0.50`). That guarantees unclothed/topless bodies NEVER get noisy street-clothing OSNet embeddings!
2. **`the app/person_linking.py`:**
   - Strengthen `skin_dominated(descriptor, share=0.55)` and add `bare_skin_ratio` protection:
     - In `appearance_descriptor(img_bgr, bbox, kpts, kpt_scores)`: keep the 80-float format 100% compatible, AND check YCrCb bare-skin share on the torso box — if `torso_skin_share >= 0.45`, zero out the torso histogram (or return `None` when legs are also bare/absent) so `appearance` and `event_outfit` NEVER link two topless/unclothed people by skin color!
     - Verify `test_event_linking.py` and `test_grouping_core.py` remain 100% passing (update/add targeted unclothed regression tests).

---

## Phase 3 — PC Face Detection & Embedding Accuracy (`the app/`)

### Task 3.1: Rotation-Aware Face Detection (`0° / 90° / 180° / 270°`) for Lying / Tilted Poses

**Files:**
- Modify: `the app/analysis.py`
- Test: `the app/test_face_accuracy_upgrades.py`, `the app/test_analysis.py`

**Exact changes in `the app/analysis.py`:**
1. Add pure coordinate-mapping helpers:
   - `_rotate_image(img, angle)` for `angle in (90, 180, 270)` using `cv2.ROTATE_90_CLOCKWISE`, `cv2.ROTATE_180`, `cv2.ROTATE_90_COUNTERCLOCKWISE`.
   - `_unrotate_points(pts, angle, orig_w, orig_h)` mapping `(x, y)` from rotated image back to original image pixels (exact inverse transform, unit-tested for all 3 angles!).
   - `_unrotate_bbox(bbox, angle, orig_w, orig_h)` mapping the 4 corners and taking `[min_x, min_y, max_x, max_y]`.
2. Add `detect_faces_with_rotation(face_app, img, *, sizes=None)`:
   - First run standard upright `detect_faces(face_app, img, sizes=sizes)`.
   - Only trigger rotated fallback when upright finds **0 passing faces** (avoiding unnecessary latency on normal upright photos!):
     - Try `90°`, `270°`, `180°` (stop as soon as a rotation yields at least one face with `det_score >= face_quality.MIN_DET_SCORE` and `_box_px >= face_quality.MIN_FACE_PX`).
     - Compute `face.embedding` / `face.normed_embedding` / `face.pose` on the **upright-rotated image** (where InsightFace's 5-point alignment & pose estimator work accurately!), then map `face.bbox` and `face.kps` back into original image coordinates!
     - Deduplicate against any weak upright detections via `box_iou >= 0.45` (preferring higher `det_score`).
   - Also: after body detection runs (`body.analyze`), if a body has visible head keypoints (`nose` + `l_eye` + `r_eye` at `>= 0.50`) whose eye-axis tilt is `> 50°` (lying/upside-down person in a multi-person photo where someone else WAS upright!), crop a generous head ROI around the head keypoints, rotate that small ROI to upright based on the eye vector, run `detect_faces`, extract embedding upright, and map `bbox` & `kps` back!
3. Keep `detect_faces(face_app, img)` backward compatible for tests that inject a custom `detect` callable.

### Task 3.2: Horizontal-Flip Test-Time Augmentation (Flip-TTA) for `w600k_r50` and `glintr100@1`

**Files:**
- Modify: `the app/analysis.py` (in `detect_faces` recognition step when `rec_model` is present)
- Modify: `the app/face_embedder_v2.py` (`GlintR100Embedder.embed_batch`)
- Test: `the app/test_face_accuracy_upgrades.py`, `the app/test_face_embedder_v2.py`

**Exact changes:**
1. In `the app/face_embedder_v2.py`:
   - In `GlintR100Embedder.embed_batch(crops_with_kps, *, flip_tta: bool = True)`:
     - When `flip_tta=True`: align each face to `(3, 112, 112)` -> also build `aligned[:, :, ::-1]` (horizontal flip along width axis `axis=2`), run both (respecting `GPU_MAX_BATCH = 16` chunk cap so VRAM never spikes!), sum `orig_vec + flip_vec`, and L2-normalize!
     - Verify output stays unit-length `(N, 512)` `<f4` and `cosine(orig, tta) > 0.95` on frontal faces while improving stability on 3/4 and uneven-lighting faces.
2. In `the app/analysis.py`:
   - For InsightFace's `recognition` model (`w600k_r50`): when `face.kps is not None` and `model.session` / `get_feat` is available, align `norm_crop(img, face.kps, 112)`, run `get_feat([aligned, cv2.flip(aligned, 1)])`, average and L2-normalize into `face.embedding` (preserving `face.embedding_norm` from the original forward pass so `face_quality.components` norm score is never inflated by 2x!).
   - Wrap safely in `getattr(model, "get_feat", None)` so fake models in unit tests fall back cleanly to `model.get(img, face)`.

---

## Phase 4 — Mobile Body Matching Calibration & Clean Rescan Engine (`mobile/`)

### Task 4.1: Tighten `VerifiedBodyMatcher` & `ExposedMatcher` Thresholds

**Files:**
- Modify: `mobile/lib/domain/grouping/verified_body_matcher.dart`
- Modify: `mobile/lib/domain/pose/exposed_matching.dart`
- Test: `mobile/test/domain/verified_body_matcher_test.dart`, `mobile/test/domain/exposed_matching_test.dart`

**Exact changes:**
- In `verified_body_matcher.dart`:
  - Tighten cross-session matching & margin bars so two different unclothed people are NOT mixed:
    - `visualAutoOk` (sole person in session/video): `vBest >= 0.78 && vMargin >= 0.08` (was `0.72 / 0.06`), dual chest+buttocks `>= 0.72 / 0.72` with `vMargin >= 0.06`, OSNet `>= 0.82 && osnetMargin >= 0.08` (only triggers on clothed bodies since Phase 2 suppresses OSNet on exposed bodies).
    - `isStrong` (cross-session Strong Match): `vBest >= 0.82 && vMargin >= 0.06` (was `0.76 / 0.04`), dual `>= 0.74 / 0.74` with `vMargin >= 0.05`, moles+visual `>= 0.68`, OSNet `>= 0.84 && osnetMargin >= 0.06`.
    - `possible`: `vBest >= 0.72 && vMargin >= 0.04` (was `0.64` with zero rival margin check!), or `sOsnet >= 0.78 && osnetMargin >= 0.04`.
    - `sameSession`: `vBest >= 0.65 || sOsnet >= 0.72` (was `0.58 / 0.68`).
- In `exposed_matching.dart`:
  - Tighten `ExposedClusters.defaultEps = 0.12` (was `0.15`) and `ExposedMatcher.findSimilar` default `minimum = 0.88` (was `0.85`).
- Update affected unit test fixtures in `verified_body_matcher_test.dart` and `exposed_matching_test.dart` (and add a negative regression proving two similar-looking unclothed bodies with small rival margin `0.02` are NOT linked or surfaced as strong matches).

### Task 4.2: Implement `CleanRescanService` (Full Clean Rescan From Scratch Preserving Named People)

**Files:**
- Create: `mobile/lib/domain/scan/clean_rescan_service.dart`
- Modify: `mobile/lib/data/repositories/library_repository.dart`
- Modify: `mobile/lib/domain/scan/photo_result_store.dart`
- Modify: `mobile/lib/domain/grouping/grouping_inputs.dart`
- Modify: `mobile/lib/data/repositories/people_repository.dart`
- Modify: `mobile/lib/domain/storage/storage_sweeper.dart`
- Modify: `mobile/lib/data/repositories/app_settings.dart`
- Modify: `mobile/lib/domain/scan/scan_engine.dart`
- Test: `mobile/test/domain/clean_rescan_service_test.dart`

**Data structures & keys (Zero Drift schema bump — stays v24):**
- `settings['clean_rescan.active']` = `'true'` | `''`
- `settings['clean_rescan.seeds.v1']` = JSON map of `{ "<personId>": { "kind": "person"|"character", "proto": "<b64 f32>", "members": ["<b64 f32>", ...], "proto_v2": "<b64 f32>?", "members_v2": ["<b64 f32>", ...]?, "count": N } }`
- `settings['clean_rescan.anchors.v1']` = JSON map keyed by `assetId`: `{ "<assetId>": [ { "personId": int, "kind": "person"|"character", "part": "face"|"body", "frame": int?, "ts": int?, "x": double, "y": double, "w": double, "h": double } ] }`
- `settings['clean_rescan.avatar.<personId>']` = `'avatar_seed/<personId>.jpg'`
- `FileStore` folder `avatar_seed/<personId>.jpg`: byte copy of each named person/character's best cover crop before old `faces/` crops are purged.

**Step-by-step behavior of `CleanRescanService`:**
1. **`preview()` -> `CleanRescanPreview`:**
   - Returns `{ namedPeople, namedCharacters, confirmedAnchors, totalMedia, hasRunningWork }`.
2. **`prepareCleanRescan()` (crash-safe, transactional):**
   - Step A: Snapshot named identities (`TRIM(COALESCE(name, '')) != ''` for BOTH `kind = 'person'` and `kind = 'character'`, PLUS any unnamed person referenced by `datasets`, `loras`, `results`, `body_marks`, or `outfit_categories` so user-created AI assets never lose their owner!).
   - Step B: For each preserved identity:
     - Build Golden Seed model via `robustPersonModel(..., cap: 32, trimFloor: 0.22)` over their valid faces (`face_px >= minPx`, `hidden = 0`, not `ownership = 'none'`, not `review_doubtful`), prioritizing `face_confirmations` as `trusted`, for BOTH `embedding` (`buffalo_l` / `ccip`) and `glint_embedding` (`glintr100@1`).
     - Copy their current avatar crop file (from `avatar_face_id`, else highest-quality face `crop_path`) into `files.write('avatar_seed/$pid.jpg', bytes)` if readable on disk.
   - Step C: Collect all confirmed face anchors (`face_confirmations` joined with `faces` + `media`) AND manual body anchors (`bodies WHERE link_method = 'manual' AND person_id IN preserved`) keyed by `media.asset_id`.
   - Step D: Execute ONE atomic `db.transaction(...)`:
     - Store `clean_rescan.seeds.v1`, `clean_rescan.anchors.v1`, `clean_rescan.avatar.<pid>`, and `clean_rescan.active = 'true'`.
     - Clear `persons.avatar_face_id = NULL` for preserved persons (so FK/dangling refs never exist after deleting faces).
     - Delete all derived/detection tables cleanly in FK-safe order:
       - `review_matches`, `review_groups`, `review_duplicates`, `review_body_links`, `review_snoozes`, `review_doubtful`
       - `body_pose_matches`, `body_outfit_matches`, `body_pose_features`, `body_pose_tags`, `pose_auto_cluster_members`, `pose_auto_clusters`, `body_pose_semantics`, `body_garment_tags`
       - `sensitive_regions`, `equipment_photos`, `equipment_objects WHERE state = 'suggested'`
       - `face_confirmations`, `face_rejections`, `body_rejections`, `body_distinct`, `identity_set_faces`
       - `media_detections`, `bodies`, `body_clusters`, `faces`, `character_samples`, `character_identities`
       - Delete unpreserved `persons` (`id NOT IN preservedIds`).
     - Delete stale scan/video/upgrade settings:
       - `video.job.%`, `video.local.%`, `video.coverage.%`, `video.detail.%`, `action.frame.%`, `scan.identity_rescan.%`, `scan.face_refresh.%`, `pose.clusters.version`, `pose.index.version`, `organize.pending_sync.v1`.
     - Reset ALL non-AI media rows (`ai_origin IS NULL`):
       ```sql
       UPDATE media
       SET scan_status = 'pending',
           scan_version = 0,
           last_scanned_frame = 0,
           scanned_at = NULL,
           scan_attempts = 0,
           scan_error = NULL,
           sensitive_version = 0,
           is_sensitive = 0,
           body_embedding_version = 0,
           garment_version = 0
       WHERE ai_origin IS NULL
       ```
   - Step E (after transaction commits):
     - Clear in-memory `EmbeddingIndex` (`index.clear()` — add `clear()` if not already present on `EmbeddingIndex`).
     - Invalidate `PersonCollectorService` & `VerifiedBodyMatcher` caches.
     - Delete old crop files inside `FileStore` folders `faces/` and `bodies/` ONLY (strictly preserving `avatar_seed/`, `marks/`, `results/`, `datasets/`, `loras/`, `dfms/`, `work/`!).
3. **Wire Clean Rescan hooks across the pipeline:**
   - **`LibraryRepository.syncAssets` (`library_repository.dart:300`):**
     - Check `final cleanRescanActive = await _db.setting(CleanRescanService.activeKey) == 'true';`.
     - When `cleanRescanActive` is true, **skip** `sidecarStorage.readSidecar` / `ingestionService.ingest` so old `.json` sidecars on disk NEVER short-circuit the clean rescan or re-import old detections!
   - **`PhotoResultStore.store` (`photo_result_store.dart`):**
     - Right after `KindOverrideStore(_db).applyTargets(...)`, call `await CleanRescanService.applyAnchorsForMedia(_db, media, frameNumber: frameNumber, timestampMs: timestampMs, now: now)`.
     - Matches newly inserted faces/bodies in this photo/frame against saved anchors for `media.assetId` via `sameDetectionBox` (and `timestampMs` proximity `<= 500 ms` for videos). On match: assigns `person_id`, inserts `face_confirmations` (for faces) or sets `link_method = 'manual'` (for bodies), and removes the consumed anchor (or keeps for video until finished) — ensuring confirmed identities snap back immediately!
   - **`GroupingInputs.models` (`grouping_inputs.dart`):**
     - Load `clean_rescan.seeds.v1` when `clean_rescan.active == 'true'`.
     - For every preserved person/character of `this.kind` in the seed map:
       - If they have **0 fresh faces** yet: emit their Golden Seed `GroupingModel` directly (`verified: true`, `proto`, `members`, `protoV2`, `membersV2`, `count`).
       - If they have **1..4 fresh faces**: blend fresh faces + seed members (so early rescan rounds still cover all angles!) until they accumulate `>= 5` fresh faces (then pure fresh faces take over!).
       - Include seed signature in `_modelCache` key so cache stays coherent.
   - **`PeopleRepository._personSql` (`people_repository.dart:148-153`):**
     - Add third `COALESCE` fallback: `(SELECT value FROM settings WHERE key = 'clean_rescan.avatar.' || p.id)` and add `_db.settings` to `readsFrom` in `watchIdentities` / `identities` / `watchPeople` / `people` / `personById`.
   - **`StorageSweeper.referencedPaths` (`storage_sweeper.dart:116-149`):**
     - Protect `SELECT patch_path FROM body_marks WHERE patch_path IS NOT NULL` AND `SELECT value FROM settings WHERE key LIKE 'clean_rescan.avatar.%'`.
   - **`AppSettings` (`app_settings.dart`):**
     - Add `key.startsWith('clean_rescan.')` to `SettingKeys.isBackedUp` so even a backup taken mid-clean-rescan preserves the seeds and avatars cleanly.
   - **`ScanEngine` (`scan_engine.dart`):**
     - At the end of `_run(...)` when scan completes cleanly (`phase == ScanPhase.completed`, 0 remaining pending/failed media) AND `await CleanRescanService.isActive(_repo.db)`:
       - Run `await _grouping.rebuild()` (so all fresh faces + bodies get a final clean dual-model pass),
       - Call `await CleanRescanService.complete(_repo.db, _files)` to delete `clean_rescan.active`, `clean_rescan.seeds.v1`, `clean_rescan.anchors.v1`, `clean_rescan.avatar.*`, and `avatar_seed/` files,
       - Enqueue updated sidecars/folder sync if auto-organize is enabled!
     - If the scan is paused or interrupted before all media finish, `clean_rescan.active` and the seeds stay intact so `Resume` finishes seamlessly across restarts!

---

## Phase 5 — Mobile UI, Localization & Full Verification (`mobile/`)

### Task 5.1: Providers & Settings UI Entry Point

**Files:**
- Modify: `mobile/lib/library_providers.dart` (add `cleanRescanServiceProvider`, `cleanRescanActiveProvider`)
- Modify: `mobile/lib/features/settings/sections/maintenance_section.dart`
- Modify: `mobile/lib/l10n/app_en.arb` + run `flutter gen-l10n`
- Test: `mobile/test/features/clean_rescan_ui_test.dart`, `mobile/test/features/scan_and_settings_test.dart`

**UX Details:**
1. In `MaintenanceSection._chooseGroupingRepair()` (`maintenance_section.dart`):
   - Add a third option `_GroupingRepairAction.cleanRescan`:
     - Key: `Key('settings-clean-rescan-library')`
     - Icon: `Icons.cleaning_services_outlined`
     - Title: `Clean rescan from scratch` (or `Continue clean rescan` when `cleanRescanActive` is already true!)
     - Subtitle: `Re-detect all faces and bodies with upgraded accuracy while keeping all named people, characters, groups, LoRAs, and tattoos.`
2. Confirmation dialog (`_confirmAndStartCleanRescan`):
   - Calls `cleanRescanService.preview()` to display exact numbers:
     - e.g. `"Will preserve 18 named people, 4 named characters, and 412 confirmed anchors, then clear old boxes/groups and rescan 16,420 items from scratch."`
   - Includes a secondary `"Back up first"` action navigating to `Routes.settingsBackup` AND primary `"Clean & rescan"` destructive-styled button (disabled if PC is offline or `totalMedia == 0` with clear explanation).
   - On confirm: pauses any active scan/queue, runs `cleanRescanService.prepareCleanRescan()`, then enqueues `PcTaskKind.scan` (`enumerateScan: true`) via `pcTaskQueueProvider` (or `scanEngineProvider.start(enumerate: true)`), and shows a SnackBar confirming the clean rescan started.
3. Active status indicator:
   - While `cleanRescanActiveProvider` is true, show a clear info banner/subtitle under `Repair grouping` so the user knows clean rescan is in progress and named-person seeds are active until completion.

---

## Exact Verification Gates (Execute After Each Phase & At Final Completion)

### 1. Python Verification (run from an empty temp dir with `PYTHONPATH="D:\AndroidScan\gallary\the app"`)
```powershell
$py = 'D:\AndroidScan\gallary\the app\venv\Scripts\python.exe'
$env:PYTHONPATH = 'D:\AndroidScan\gallary\the app'
New-Item -ItemType Directory -Force "$env:TEMP\ag_acc_verify" | Out-Null
Set-Location "$env:TEMP\ag_acc_verify"

& $py -m py_compile `
  "D:\AndroidScan\gallary\the app\download_accuracy_models.py" `
  "D:\AndroidScan\gallary\the app\body_detector.py" `
  "D:\AndroidScan\gallary\the app\body_embeddings.py" `
  "D:\AndroidScan\gallary\the app\body_reid.py" `
  "D:\AndroidScan\gallary\the app\outlines.py" `
  "D:\AndroidScan\gallary\the app\analysis.py" `
  "D:\AndroidScan\gallary\the app\face_embedder_v2.py" `
  "D:\AndroidScan\gallary\the app\person_linking.py" `
  "D:\AndroidScan\gallary\the app\mobile_api\engines.py" `
  "D:\AndroidScan\gallary\the app\mobile_api\scan_worker.py"

& $py "D:\AndroidScan\gallary\the app\mobile_api\contract\validate_contract.py"
& $py -m unittest -v `
  test_body_accuracy_upgrades `
  test_face_accuracy_upgrades `
  test_outlines `
  test_body_embeddings `
  test_face_embedder_v2 `
  test_analysis `
  test_body_association `
  test_event_linking `
  test_grouping_core `
  test_mobile_api_contract `
  test_mobile_stateless `
  test_mobile_scan_worker `
  test_mobile_sensitive `
  test_onnx_providers
```

### 2. Optional Model Download & Verification (User-Approved RTX 4050 6 GB Upgrades)
```powershell
$pyMain = 'D:\AndroidScan\gallary\the app\venv\Scripts\python.exe'
$pyAi = 'D:\AndroidScan\gallary\the app\venv_ai\Scripts\python.exe'
Set-Location 'D:\AndroidScan\gallary\the app'

& $pyMain download_accuracy_models.py --rtmpose-l --yolo11-seg
& $pyAi   download_accuracy_models.py --dinov2-reg
& $pyMain download_accuracy_models.py --dinov2-reg --verify
& $pyMain download_accuracy_models.py --status
```

### 3. Flutter Verification (`D:\AndroidScan\gallary\mobile`)
```powershell
Set-Location 'D:\AndroidScan\gallary\mobile'
flutter gen-l10n
flutter analyze --no-pub
flutter test --no-pub -j 2 `
  test/domain/clean_rescan_service_test.dart `
  test/features/clean_rescan_ui_test.dart `
  test/domain/verified_body_matcher_test.dart `
  test/domain/exposed_matching_test.dart `
  test/domain/photo_result_store_test.dart `
  test/domain/grouping_runner_test.dart `
  test/domain/storage_sweeper_test.dart `
  test/data/library_repository_test.dart `
  test/features/scan_and_settings_test.dart `
  test/features/people_test.dart `
  test/features/smart_collect_screen_test.dart `
  test/domain/pc_task_queue_test.dart
```

### 4. Final Handoff Requirements
- Update `D:\AndroidScan\gallary\docs\ANTIGRAVITY_HANDOFF.md` with:
  - All created/modified files across Phases 1–5,
  - Exact executed verification commands & pass/fail counts,
  - Whether the 3 upgraded ONNX models were downloaded & verified on disk (or left for user),
  - Exact post-implementation steps for the user: restart PC Mobile API server, rebuild & install release APK (`flutter build apk --release`), make an encrypted backup, and tap **Clean rescan from scratch**.
