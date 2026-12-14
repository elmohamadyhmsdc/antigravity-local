# Pro AI Photo Editing & Safe Media Deletion Implementation Plan

> **For Claude / Executing Subagent:** Implement this plan phase-by-phase, task-by-task. Preserve all existing uncommitted/untracked work, real library/queue/checkpoint data, and Drift schema version (stays v25 — zero schema bump). Follow the standing terminal policy: do NOT run shell commands unless explicitly authorized in the active session; verify by careful static code review and provide exact verification commands.

**Goal:** Upgrade the mobile app's Photo Editor to professional quality (high-res Object/Person Removal with one-tap person masking, Smart Circle/Box & Auto-Detect Watermark Removal, and 2×/4× AI Upscaling with optional GPEN face enhancement — all RTX 4050 6 GB VRAM-safe) AND add safe Android Trash / Permanent Delete across the Gallery, Viewer, Multiselect, and a new Manage & Clean Up Media screen.

**Architecture:**
- **PC Backend (`the app/`):** Extend the existing `edit_image` Studio pipeline (`photo_edit.py`, `photo_edit_worker.py`, `mobile_api/photo_edit.py`) with 4 operations (`remove`, `watermark`, `upscale`, `replace`), a new fast on-demand mask endpoint `POST /v1/analyze/photo_edit_mask` (`routes_analyze.py`), pure-PyTorch tiled RRDBNet upscaling (`photo_edit_upscale.py`, Real-ESRGAN `4x-UltraSharp` / `RealESRGAN_x4plus` + `RealESRGAN_x4plus_anime_6B` + optional GPEN-512 face enhancement), and a verified model downloader (`download_photo_edit_upscale.py`). Fix `protect_face_cores` so `remove` and `watermark` never leave faces behind.
- **Mobile App (`mobile/`):** Upgrade `PhotoEditScreen` + `SelectionModel` + `MaskBuilder` to support the 4 modes, one-tap person masking, smart box/circle watermark stroke refinement, auto-detect watermark, upscale controls, interactive before/after split slider, and result chaining. Add `MediaDeleteBridge.kt` (`MediaStore.createTrashRequest` + `createDeleteRequest` + batch `MediaStore` file-size query), `MediaDeleteService` (atomic DB/index/crop purge + gallery refresh), direct Delete actions in `MediaViewerScreen` & `mediaCollectionActions`, and `MediaCleanupScreen`.

**Tech Stack:** Python 3 (FastAPI, PyTorch FP16, OpenCV, ONNX Runtime, Big-LaMa, SDXL Inpaint, RRDBNet/Real-ESRGAN, GPEN-512), Flutter / Dart (Riverpod, Drift, GoRouter, photo_manager), Android Kotlin (`MediaStore.createTrashRequest` / `createDeleteRequest`).

---

## Phase 1: PC Backend — Pro Photo Editing (Remove, Watermark, Upscale & Smart Masks)

### Task 1.1: Verified Upscaler Model Downloader (`the app/download_photo_edit_upscale.py`)
**Files:**
- Create: `the app/download_photo_edit_upscale.py`

**Requirements:**
- Download into `the app/models/photo_edit/upscale/`:
  - `RealESRGAN_x4plus.pth` (real photos, ~64 MB) from verified official GitHub/HuggingFace release mirror.
  - `RealESRGAN_x4plus_anime_6B.pth` (anime/illustrations, ~17 MB).
- Support `--status` (read-only inventory showing `[INSTALLED]` / `[MISSING]` and file sizes), `--all`, `--photo`, `--anime`.
- Resumable atomic `.part` download with SHA-256 verification and safe file-size checks. Never disable TLS verification.

### Task 1.2: Tiled FP16 AI Upscaler + Optional GPEN Face Enhance (`the app/photo_edit_upscale.py`)
**Files:**
- Create: `the app/photo_edit_upscale.py`

**Requirements:**
- Self-contained PyTorch `RRDBNet` implementation (supports both 23-block `RealESRGAN_x4plus` and 6-block `RealESRGAN_x4plus_anime_6B` without needing the unmaintained `basicsr` package which breaks on newer `torchvision`!).
- `upscale_models_available(app_dir)` returning `{'photo': bool, 'anime': bool}`.
- `upscale_image(image_rgb: np.ndarray, *, scale: int = 2, preset: str = 'photo', face_enhance: str = 'natural', app_dir=APP, device=None, tile_size: int = 512, tile_pad: int = 32, max_output_pixels: int = 32_000_000) -> np.ndarray`:
  - Strict VRAM guard: runs FP16 on CUDA with `torch.inference_mode()`, processes `512×512` tiles with `32px` overlap feathering (stays < 2.5 GB VRAM on RTX 4050 6 GB).
  - If `scale == 2`, runs 4× RRDBNet and high-quality Lanczos downscale to exact 2× dimensions (sharper & cleaner than 2× networks!).
  - Enforces `max_output_pixels` cap (scales output proportionally if 4× would exceed 32 MP so mobile & PC never OOM).
  - When `face_enhance in ('natural', 'strong')` and `models/gpen_bfr_512.onnx` + InsightFace `buffalo_l` are available, enhances detected faces via `face_restore.FaceRestorer('gpen_bfr_512')` and blends with feathered oval mask (`natural` = 0.55 weight, `strong` = 0.85 weight) so faces look crisp and realistic, never plastic.

### Task 1.3: Smart Person & Watermark Stroke Masking (`the app/photo_edit_masks.py`)
**Files:**
- Create: `the app/photo_edit_masks.py`

**Requirements:**
- `segment_person_mask(image_bgr: np.ndarray, point_norm: tuple[float, float] | None = None, *, app_dir=APP) -> dict`:
  - Runs `BodyAnalyzer` (`prefer_seg=True`, using `YOLO11l-seg` when installed, falling back to `yolox_m_humanart` + `OutlineEngine` RMBG-1.4).
  - If `point_norm=(x, y)` is provided, selects the person whose mask/bbox contains `(x*w, y*h)` (or closest within 8% of image diagonal); if `None`, merges all detected people.
  - Refines mask with `OutlineEngine` if `YOLO11l-seg` mask is absent, then applies clean 6–10 px elliptical dilation to cover hair fringes & contact shadows.
  - Returns `{'mask': uint8(H,W) 0/255, 'matched': bool, 'coverage': float, 'people_count': int}`.
- `refine_watermark_mask(image_bgr: np.ndarray, roi_norm: tuple[float, float, float, float] | None = None, *, stroke_margin_px: int = 3) -> dict`:
  - **ROI Smart Circle/Box Mode (`roi_norm = (x1, y1, x2, y2)`):**
    - Crops the ROI from the full-res image.
    - Extracts pixel-precise text/logo strokes inside the ROI without erasing the background between letters:
      1. Computes morphological top-hat (bright text/logos) and black-hat (dark text/logos) residuals across multi-scale structuring elements (`7×7` and `15×15`) on LAB luminance + chroma channels.
      2. Combines adaptive Otsu/percentile thresholding with Sobel/Canny high-contrast stroke edges and connected-component filtering (removes single-pixel sensor noise while keeping coherent text strokes, thin fonts, and semi-transparent logos).
      3. Dilates strictly by `stroke_margin_px` (default 3 px) so inter-letter background pixels stay 100% intact.
      4. Safety fallback: if stroke detector finds < 0.5% of the ROI (e.g. solid opaque sticker/box), falls back gracefully to a feathered inner ROI mask so the user never gets an empty mask.
  - **Whole-Image Auto-Detect Mode (`roi_norm is None`):**
    - Scans common watermark zones (4 corners + bottom/top margins + repeating semi-transparent overlay patterns) using the same multi-scale top-hat/black-hat text/logo stroke detector + aspect-ratio/density heuristics to avoid false positives on natural textures, returning a clean editable mask.
  - Returns `{'mask': uint8(H,W) 0/255, 'coverage': float, 'stroke_pixels': int}`.

### Task 1.4: Upgrade `photo_edit.py` & `photo_edit_worker.py`
**Files:**
- Modify: `the app/photo_edit.py`
- Modify: `the app/photo_edit_worker.py`

**Requirements:**
1. **`validate_options(params, *, guided=False)`:**
   - Accept `operation` in `('remove', 'replace', 'watermark', 'upscale')`.
   - Accept optional additive fields:
     - `remove_quality`: `'clean' | 'pro'` (default `'clean'`, valid for `'remove'`).
     - `upscale_factor`: `2 | 4` (default `2`, valid for `'upscale'`).
     - `upscale_preset`: `'photo' | 'anime'` (default `'photo'`, valid for `'upscale'`).
     - `face_enhance`: `'off' | 'natural' | 'strong'` (default `'natural'`, valid for `'upscale'`).
2. **Fix Person Removal Bug (`edit_photo`):**
   - Only run `protect_face_cores()` when `options['operation'] == 'replace'`! When `operation in ('remove', 'watermark')`, NEVER unmask faces — deleting a person must remove their entire face, hair, and body cleanly.
   - Skip `protected_people()` entirely for `operation == 'upscale'` and `operation == 'watermark'` (faster & avoids unnecessary CPU detector overhead).
3. **High-Resolution Tiled LaMa (`lama_tiled`) & Seamless Edge Blending:**
   - In `photo_edit_worker.py`, for `operation == 'watermark'` and `operation == 'remove'` (`remove_quality == 'clean'`):
     - Support arbitrary full-res crops up to 1536px (padded to multiple of 8 for LaMa FFC) or 768×768 overlapping tiles when the masked bounding box exceeds 1024px, so fine textures around watermarks and removed people never get downscaled to blurry 768px!
     - Use tight 3px dilation for `watermark` and 7px dilation for `remove` (eliminates dark/bright halo rings around removed people).
   - In `photo_edit_worker.py`, for `operation == 'remove'` with `remove_quality == 'pro'`:
     - Run local **SDXL Inpainting** (`SDXL_MODEL`, 1024×1024, FP16 with attention/VAE slicing) with a clean background-only prompt (`"clean empty natural background, seamless continuation of surrounding scenery, matching lighting, texture and depth of field, photorealistic"`) and strong negative prompt (`"person, human, face, body, silhouette, shadow of person, limbs, text, watermark, artifacts, blurry, distorted"`), with graceful fallback to LaMa-HD if SDXL weights are absent.
   - In `photo_edit.py` (`composite`), keep the strict invariant `np.array_equal(result[mask == 0], photo[mask == 0])` for all masked operations (`remove`, `watermark`, `replace`), and add subtle local noise/grain matching inside the filled region for `remove`/`watermark` so filled patches match camera sensor grain!
4. **Upscale Path (`operation == 'upscale'`):**
   - Reads original photo (no mask needed), invokes `photo_edit_worker.py` with `task: 'upscale'`, saves native PNG with preserved ICC profile, and returns metadata `{operation: 'upscale', width, height, scale, preset, face_enhance}`.

### Task 1.5: Mobile API Routes, Capabilities & OpenAPI Contract
**Files:**
- Modify: `the app/mobile_api/photo_edit.py`
- Modify: `the app/mobile_api/routes_analyze.py`
- Modify: `the app/mobile_api/engines.py`
- Modify: `the app/mobile_api/contract/openapi.yaml`

**Requirements:**
- `mobile_api/photo_edit.py`: allow `inputs == {'image'}` (no mask) when `options['operation'] == 'upscale'`; check `engines['photo_edit_upscale']` for upscale jobs; keep all existing `remove`/`replace` validations backward-compatible.
- `mobile_api/routes_analyze.py`: add `POST /v1/analyze/photo_edit_mask` accepting multipart `image` + JSON `options` (`mode`: `'person_tap' | 'watermark_roi' | 'watermark_auto'`, optional `point: [x, y]`, optional `roi: [x1, y1, x2, y2]`, optional `max_mask_side: int = 1024`), running under `ctx.compute_lock` and returning `{mask_png_b64, width, height, coverage, matched}`.
- `mobile_api/engines.py`: add additive capability flags in `CapabilityProbe.engines()`:
  - `"photo_edit_upscale"`: `venv_ai and any(upscale_models_available(self.app_dir).values())`
  - `"photo_edit_watermark"`: `photo_edit_ready(self.app_dir)`
  - `"photo_edit_person_mask"`: `self._has('models', 'body', 'yolox_m_humanart.onnx') or self._has('models', 'body', 'yolo11l-seg.onnx')`
  - `"photo_edit_pro_remove"`: `photo_edit_ready(self.app_dir) and (self.app_dir / 'models/undress/diffusers--stable-diffusion-xl-1.0-inpainting-0.1/model_index.json').is_file()`
- `openapi.yaml`: document `/v1/analyze/photo_edit_mask` and additive `edit_image` params/capabilities cleanly so `validate_contract.py` and `test_mobile_api_contract.py` pass 100%.

### Task 1.6: PC Unit Tests (`the app/test_photo_edit_pro.py`)
**Files:**
- Create: `the app/test_photo_edit_pro.py`

**Tests (CPU-only, synthetic images, zero user data):**
1. `test_remove_operation_does_not_protect_face_core`: painting over a person+face removes the face pixels too (does NOT unmask face).
2. `test_replace_operation_still_protects_face_core`: existing face protection in `replace` remains intact.
3. `test_watermark_roi_refinement_preserves_inter_letter_background`: synthetic white text drawn over textured gradient -> `refine_watermark_mask` selects the text strokes while leaving >50% of background pixels between letters unselected.
4. `test_watermark_auto_detect_finds_corner_logo`: synthetic corner text watermark -> detected with non-zero coverage.
5. `test_upscale_options_validation_and_maskless_job`: `validate_options` & `validate_photo_edit` accept maskless `upscale` with `upscale_factor` (2/4), `upscale_preset` (photo/anime), `face_enhance` (off/natural/strong) and reject invalid values.
6. `test_rrdbnet_tiled_upscale_forward_pass`: tiny synthetic RRDBNet weight test confirming exact 2×/4× output shape and seamless tiling with zero NaN/border seams.
7. `test_photo_edit_mask_endpoint_contract`: FastAPI `TestClient` hitting `POST /v1/analyze/photo_edit_mask` for `watermark_roi` and `watermark_auto`.

---

## Phase 2: Mobile Flutter — Upgraded Pro Photo Editor UI

### Task 2.1: API Client & Selection Model Extensions
**Files:**
- Modify: `mobile/lib/data/api/mobile_api.dart`
- Modify: `mobile/lib/features/photo_edit/selection_model.dart`
- Modify: `mobile/lib/features/photo_edit/mask_builder.dart`

**Requirements:**
- `MobileApi.photoEditMask(Uint8List imageBytes, {required String mode, Offset? point, Rect? roi})`: calls `POST /v1/analyze/photo_edit_mask` and returns decoded `PhotoEditMaskResult(maskPngBytes, width, height, coverage, matched)`.
- `SelectionModel`:
  - Expand `PhotoEditOperation` to `{ remove, watermark, upscale, replace }`.
  - Expand `SelectionTool` to `{ brush, eraser, smartTap, personTap, watermarkBox, move }`.
  - Add enums: `RemoveQuality { clean, pro }`, `UpscaleFactor { x2, x4 }`, `UpscalePreset { photo, anime }`, `FaceEnhanceLevel { off, natural, strong }`.
  - Add support in `SelectionStroke` for `Uint8List? maskPng` (an imported pixel-precise mask from PC `personTap`, `watermarkBox`, or `watermarkAuto`) so it integrates seamlessly with Undo, Redo, Clear, and Eraser/Brush touch-ups!
- `MaskBuilder`: composite `maskPng` strokes (drawn via `ui.Image` on canvas) together with brush/eraser/rect strokes into the final binary PNG mask.

### Task 2.2: Pro Photo Editor Screen (`mobile/lib/features/photo_edit/photo_edit_screen.dart`)
**Files:**
- Modify: `mobile/lib/features/photo_edit/photo_edit_screen.dart`

**Requirements:**
- 4-mode top/bottom segmented selector: **Remove** | **Watermark** | **Upscale** | **Replace**.
- **Remove mode:**
  - Tools: **Tap Person** (calls `photoEditMask(mode: 'person_tap', point: ...)` -> overlays exact person silhouette mask, undoable & editable!), **Brush**, **Smart Tap**, **Eraser**, **Pan/Zoom**.
  - Quality toggle: **Clean (LaMa-HD)** vs **Pro (SDXL)** (shows Pro badge when server advertises `photo_edit_pro_remove`).
- **Watermark mode:**
  - Tools: **Smart Box** (drag rectangle/circle around text/logo -> calls `photoEditMask(mode: 'watermark_roi', roi: ...)` -> overlays exact letter-stroke mask!), **Auto-Detect** action button (calls `photoEditMask(mode: 'watermark_auto')`), **Brush**, **Eraser**, **Pan/Zoom**.
- **Upscale mode:**
  - Clean mask-free view (hides brush toolbar).
  - Controls: Scale (`2×` / `4×`), Style (`Real Photo` / `Anime`), Face Enhance (`Off` / `Natural` / `Strong`).
  - Submits `edit_image` job with `operation: 'upscale'` and image blob only (no mask blob!).
- **Interactive Before/After Split Slider & Result Chaining:**
  - Replace simple toggle with an interactive draggable split-screen divider (plus tap toggle) to inspect fine details before vs after.
  - Add **"Edit Result"** button next to **"Save Copy"** so the user can chain operations (e.g., Remove Watermark → Upscale 2×) directly on the edited image!

### Task 2.3: Mobile Photo Edit Tests (`mobile/test/features/photo_edit_pro_test.dart`)
**Files:**
- Create: `mobile/test/features/photo_edit_pro_test.dart`

**Tests:**
- Mode switching across all 4 modes (`remove`, `watermark`, `upscale`, `replace`).
- Upscale submits maskless `edit_image` payload with `upscale_factor`, `upscale_preset`, `face_enhance`.
- Remove submits `remove_quality` (`clean`/`pro`) and `personTap` integrates PC-returned mask into `SelectionModel` with Undo/Redo support.
- Watermark `watermarkBox` & `Auto-Detect` integrate stroke mask into `SelectionModel`.

---

## Phase 3: Mobile Android + Flutter — Safe Media Deletion & Cleanup Screen

### Task 3.1: Android Native Media Delete & Size Bridge
**Files:**
- Create: `mobile/android/app/src/main/kotlin/com/antigravity/antigravity_mobile/MediaDeleteBridge.kt`
- Modify: `mobile/android/app/src/main/kotlin/com/antigravity/antigravity_mobile/MainActivity.kt`

**Requirements:**
- Channel name: `antigravity/media_delete`.
- `trashMedia(ids: List<String>, kinds: List<String>)`:
  - Resolves each `(id, kind)` to `ContentUris.withAppendedId(Images.Media.EXTERNAL_CONTENT_URI or Video.Media.EXTERNAL_CONTENT_URI, id.toLong())`.
  - On API 30+ (Android 11+): calls `MediaStore.createTrashRequest(contentResolver, uris, true)` and launches `startIntentSenderForResult(..., REQUEST_CODE_TRASH, ...)`.
  - On `onActivityResult`: if `RESULT_OK`, returns `{deletedIds: ids, cancelled: false}`; if cancelled, returns `{deletedIds: [], cancelled: true}`.
  - On API < 30: falls back gracefully to `contentResolver.delete` or returns unsupported error.
- `deleteMediaPermanently(ids: List<String>, kinds: List<String>)`:
  - On API 30+: calls `MediaStore.createDeleteRequest(contentResolver, uris)` and launches `startIntentSenderForResult(..., REQUEST_CODE_DELETE, ...)`.
  - Returns `{deletedIds: ids, cancelled: false}` on `RESULT_OK`, or `{deletedIds: [], cancelled: true}` on cancel.
- `queryMediaSizes(ids: List<String>, kinds: List<String>)`:
  - Queries `MediaStore.Files` / `Images` / `Video` in chunks of 400 for `_ID` and `_SIZE`, returning `Map<String, Long>` (`id -> sizeBytes`) on a background executor so UI stays 60fps.
- Wire `MediaDeleteBridge` into `MainActivity.kt` (`configureFlutterEngine`, `onDestroy`, and `onActivityResult`).

### Task 3.2: Dart Platform Channel & `MediaDeleteService`
**Files:**
- Create: `mobile/lib/data/platform/media_delete_channel.dart`
- Create: `mobile/lib/domain/media/media_delete_service.dart`
- Modify: `mobile/lib/library_providers.dart`

**Requirements:**
- `MediaDeleteTarget(assetId, kind, mediaId?)` & `MediaDeleteResult(deletedAssetIds, cancelled, error)`.
- `MediaDeleteService`:
  - `deleteTargets(List<MediaDeleteTarget> targets, {bool permanent = false})`:
    1. Calls `bridge.trashMedia(...)` (default) or `bridge.deleteMediaPermanently(...)`.
    2. If `cancelled` or `deletedAssetIds.isEmpty`, returns immediately without touching the local DB.
    3. Otherwise, purges all deleted `assetIds` from the local SQLite database inside a single transaction (removing `media` rows + cascading `faces`, `bodies`, `media_detections`, `review_matches`, `review_doubtful`, `body_garment_tags`, `sensitive_regions`, `equipment_objects`, `body_marks`, and updating any `persons.avatar_face_id` pointing to deleted faces), removes their embeddings from `EmbeddingIndex`, deletes their cached crop files, and refreshes `NativeGalleryNotifier`.
    4. Coordinates with `ScanEngine.runLibraryAction` when a scan is active so it never races with an in-flight scan write.
  - `querySizes(List<MediaDeleteTarget> targets)` -> `Future<Map<String, int>>`.

### Task 3.3: Direct Delete Actions in Viewer & Multiselect
**Files:**
- Create: `mobile/lib/ui/selection/delete_media_dialog.dart`
- Modify: `mobile/lib/ui/selection/collection_actions.dart`
- Modify: `mobile/lib/features/media/media_viewer_screen.dart`

**Requirements:**
- `confirmAndDeleteMedia(BuildContext context, WidgetRef ref, List<MediaDeleteTarget> targets)`:
  - Shows a clear Material 3 confirmation dialog:
    - Shows count (e.g. `Delete 5 items?` / `3 photos, 2 videos`) and total size if known.
    - Default action: **Move to Trash** (explains 30-day Android Trash recovery).
    - Explicit opt-in switch/checkbox: **"Delete permanently (skip Trash)"** which changes the confirm button to red **Delete permanently**.
  - Runs `mediaDeleteServiceProvider.deleteTargets(...)`, shows SnackBar feedback (`Moved 5 items to Trash` / `Deleted 5 items permanently`), and returns `MediaDeleteResult`.
- Add `delete` `CollectionAction` to `mediaCollectionActions` in `collection_actions.dart`.
- Add Delete icon/menu action to `MediaViewerScreen` (advances or pops cleanly after deleting the currently viewed photo/video).

### Task 3.4: Dedicated Manage & Clean Up Media Screen
**Files:**
- Create: `mobile/lib/features/library/media_cleanup_screen.dart`
- Modify: `mobile/lib/core/router.dart`
- Modify: `mobile/lib/features/library/library_screen.dart`
- Modify: `mobile/lib/features/storage/storage_screen.dart`

**Requirements:**
- Route: `Routes.mediaCleanup = '/library/cleanup'`.
- Entry points:
  - Action button ("Clean up" / trash-sweep icon) in `LibraryScreen` AppBar.
  - Card/row ("Manage & delete photos and videos") in `StorageScreen`.
- Features of `MediaCleanupScreen`:
  - Loads all phone photos & videos directly from `MediaLibrary` (all albums or selected album) in paginated batches, enriching each batch with exact file sizes via `MediaDeleteService.querySizes(...)`.
  - Filter chips: **All** | **Photos** | **Videos** | **Album picker**.
  - Sort selector: **Newest first** | **Oldest first** | **Largest first**.
  - 3-column responsive grid showing thumbnail, video duration badge, formatted file size (`24.8 MB`), tap to toggle selection, and expand icon for quick full preview.
  - Select All (loaded) / Clear selection controls.
  - Sticky bottom bar showing **`N selected · Free X.X MB`** + **Move to Trash** button + **Permanent** option.
  - Immediately removes deleted items from the grid and updates totals after deletion.

### Task 3.5: Mobile Deletion & Cleanup Tests
**Files:**
- Create: `mobile/test/domain/media_delete_service_test.dart`
- Create: `mobile/test/features/media_cleanup_screen_test.dart`

**Tests:**
- Trash calls `bridge.trashMedia` and purges `media`, `faces`, `bodies`, `media_detections`, and stale `avatar_face_id` from DB.
- Cancelled Android prompt leaves DB 100% untouched.
- Permanent delete calls `bridge.deleteMediaPermanently`.
- `MediaCleanupScreen` filters Photos vs Videos, sorts Largest first, computes exact freed MB across selected items, and removes deleted items from grid.

---

## Phase 4: Verification Commands & Handoff Update

After implementation and code review, update `D:\AndroidScan\gallary\docs\ANTIGRAVITY_HANDOFF.md` and provide the user with exact commands for:
1. Downloading the 2 lightweight Real-ESRGAN upscaler models (`download_photo_edit_upscale.py --all`).
2. Running PC Python `py_compile`, `unittest` (`test_photo_edit_pro`, `test_photo_edit`, `test_mobile_api_contract`), and `validate_contract.py`.
3. Running Flutter `flutter analyze --no-pub`, `flutter test --no-pub`, and `flutter build apk --release`.
