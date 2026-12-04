# Master 4-Phase Plan: Reface 2.0 Mobile-First Rebuild (Photo Diffusion LoRA, 2-Pass Video Engine with GlintR100 Tracking & Automated Per-Person `.dfm` Pipeline)

> **For Implementer:** Execute sequentially Phase 1 -> Phase 2 -> Phase 3 -> Phase 4 on `main` (`Workspace: "inherit"`). Follow TDD, verify every phase with real unit/contract/widget tests before handing back, and preserve every existing backward-compatible contract and user dataset.

**Date:** 2026-12-04  
**Target Branch:** `main` (direct workspace execution, no separate git worktrees)  
**Target Hardware:** NVIDIA GeForce RTX 4050 Laptop GPU (6 GB VRAM), Windows 11, paired with Flutter Android Mobile App (`mobile/`)

**Goal:** Rebuild Reface end-to-end for the Flutter mobile app and stateless PC Mobile API so that Photos achieve photorealistic likeness/lighting/face-shape adaptation via Face-Only LoRA Diffusion Inpainting, Videos achieve zero-flicker, zero-skip continuity and natural color/edges via a 2-Pass GlintR100-locked Video Engine + DFL-MKL/RCT Compositor, and users can train reusable per-person `.dfm` (DeepFaceLab) video models directly from their mobile gallery.

**Architecture:** Dual specialized pipelines sharing stateless content-addressed blob I/O (`/v1/blobs/{sha256}`), capability negotiation (`GET /v1/capabilities`), and device-owned private results (commit-before-ACK):
1. **Photos (`reface_photo_lora`)**: Face-Only LoRA (`sd-scripts` / `venv_lora`) + generous-context `Realistic_Vision_V6.0-inpainting` (`venv_ai`) with jawline-inclusive BiSeNet mask + XSeg occluder preservation + optional Stage-1 hybrid expression anchor — zero GPEN/CodeFormer plastic artifacts.
2. **Videos (`reface_video` with `pipeline_version: "v2"`)**: 2-Pass architecture — Pass 1 full-trim detection, Kalman+IoU tracklets, **GlintR100** track-level identity locking, bidirectional 1–4 frame gap interpolation, and Zero-Phase Savitzky-Golay landmark smoothing; Pass 2 clean compositor using Monge-Kantorovich Linear (`mkl`) / Reinhard (`rct`) color transfer + XSeg occluder, without destructive BiSeNet intersection, `identity_boost=0.5`, `focus_match` blur, or `reface_3d_geometry`.
3. **Per-Person Video Models (`build_dfm_faceset` + `train_dfm` + `inputs.dfm` blob)**: Curates high-res DFL-aligned `whole_face` datasets purified by GlintR100/ArcFace, trains resumable 6 GB-safe DeepFaceLab AMP/SAEHD models, exports `.dfm` back to the phone privately, and uploads `.dfm` blobs on demand for `reface_video`.

---

## 0. Execution Orchestration & Mandatory Safety Rules

1. **Work directly on `main`** — no git worktrees or branched workspaces (`Workspace: "inherit"`).
2. **Subagent Role**:
   - **Hydrogen (`hydrogen_implementer`, `Model: "flash"`)**: Executes one phase at a time, writes production code + tests + OpenAPI/codegen updates, runs focused verification, and reports exact pass/fail counts.
3. **Workspace Safety Invariants**:
   - **NEVER** read, modify, or touch real user media, `the app/data/`, `the app/mobile_workspace/`, running PC servers, or connected phones/APKs.
   - **NEVER** install new Python or Dart packages, change CUDA/PyTorch/ONNX installations, or run `download_models.py`.
   - **ALWAYS** run Python tests from an empty temp/scratch directory (never from `the app/` directly) with `PYTHONPATH=D:\AndroidScan\gallary\the app` using `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe`.
   - **ALWAYS** preserve all existing Reface `v1` / `v2` / `v3` / `dfm_model` contracts, golden fixtures, and desktop gallery compatibility.
   - **NEVER** commit, reset, clean, or discard unrelated uncommitted changes in the workspace.
   - Keep `the app/mobile_api/contract/validate_contract.py` passing at the end of every backend phase (Phases 1, 2, 3).
   - Keep `flutter analyze --no-pub` at 0 errors / 0 warnings on touched Dart files and all new/affected Flutter tests green in Phase 4.

---

## Phase 1: Photo Reface 2.0 — Face-Only LoRA Dataset Mode & Diffusion Photo Reface (PC + Mobile API + Contract)

### Objective
Deliver a photorealistic Diffusion-based photo Reface engine (`reface_photo_lora`) powered by the user's already-installed `Realistic_Vision_V6.0-inpainting` (`venv_ai`) and per-person Face-Only LoRA (`venv_lora` / `sd-scripts`), eliminating plastic GPEN restoration, mismatched face shapes, and color/seam artifacts on still photos.

### 1A. Face-Only LoRA Dataset Mode (`the app/lora_dataset.py`, `the app/mobile_api/artifact_jobs.py`)
1. **`the app/lora_dataset.py`**:
   - Add optional `dataset_mode: str = "full"` (`"full"` | `"face_only"`) support in dataset building helpers (`build_dataset` / captioning helpers).
   - When `dataset_mode == "face_only"`:
     - Filter strictly to face/portrait crops (square 512x512 face crops with 1.6x margin).
     - Generate face-focused captions (`f"close-up candid portrait photo of {trigger_word} person, natural skin texture, sharp facial features"`) without full-body/clothing filler tokens.
     - Default `enable_face_detailer=False` when not explicitly set so GPEN never washes out real skin texture in training images.
2. **`the app/mobile_api/artifact_jobs.py`**:
   - Accept optional `dataset_mode` (`"full"` | `"face_only"`, default `"full"`) in `validate_artifact` for `build_lora_dataset`.
   - Forward `dataset_mode` when invoking dataset construction; when `dataset_mode == "face_only"` and `enable_face_detailer` was omitted, default `enable_face_detailer` to `False`.

### 1B. Photo Diffusion Reface Engine & Worker (`the app/reface_photo_diffusion.py`, `the app/reface_photo_worker.py`)
1. **Create `the app/reface_photo_diffusion.py`** (main `venv`, no torch import at module top):
   - Constants:
     - `WORK_SIZE = 768`
     - `DEFAULT_STRENGTH = 0.62` (range `0.30..0.95`)
     - `DEFAULT_STEPS = 28` (range `12..50`)
     - `DEFAULT_LORA_SCALE = 0.85` (range `0.20..1.30`)
     - `DEFAULT_GUIDANCE = 5.5` (range `1.5..12.0`)
     - `DEFAULT_MASK_EXPAND = 0.22` (range `0.0..0.50`)
     - `INIT_MODES = ("target", "hybrid_swap")`
     - `PREFIX = "@@reface_photo_lora "`
   - `photo_lora_inpaint_model(app_dir)` -> resolves local `Realistic_Vision_V6.0-inpainting` first, falling back to `Uminosachi--realisticVisionV51_v51VAE-inpainting`; returns `None` if neither is complete on disk.
   - `ready(app_dir)` -> returns `True` iff `venv_ai/Scripts/python.exe`, an inpaint model dir, and `buffalo_l` (`det_10g.onnx`, `w600k_r50.onnx`) exist on disk.
   - `build_jawline_face_mask(crop_bgr, masker=None, mask_expand=0.22, use_occluder=True)`:
     - When `masker` (BiSeNet + XSeg) is available: starts from `DEFAULT_REGIONS` (skin, eyebrows, eyes, nose, mouth, lips), dilates outward by `int(round(face_span * mask_expand))` to include the jawline/chin/cheek contour so diffusion can reshape the face naturally, excludes hair/hat/clothes outside the face contour where sensible while keeping chin/jaw freedom, and multiplies by `harden_occlusion(occ)` when `use_occluder=True` so hands/glasses/foreground hair stay intact.
     - Fallback when `masker` is `None`: smooth elliptical mask centered on the face crop expanded by `mask_expand`.
     - Returns `(inpaint_mask_u8, blend_alpha_f32)` where `blend_alpha_f32` is strictly `0.0` outside the dilated mask region (guaranteeing unselected background pixels remain bit-identical).
   - `prepare_face_inpaint_crop(image_bgr, face_bbox, work_size=768, context_scale=2.4)`:
     - Computes a clamped square crop centered on `face_bbox` with side `max(bw, bh) * context_scale`, minimum `256` px, clamped to image bounds with `BORDER_REPLICATE` padding only if needed.
     - Returns `(crop_768_bgr, crop_rect_xyxy, pad_ltrb)`.
   - `composite_inpaint_result(original_bgr, generated_768_bgr, blend_alpha_768, crop_rect_xyxy, pad_ltrb)`:
     - Unpads, resizes `generated` and `blend_alpha` back to exact crop rectangle size (`INTER_LANCZOS4` / `INTER_LINEAR`), applies boundary-safe feathered alpha blend onto a copy of `original_bgr`.
     - Guarantees every pixel where `blend_alpha == 0` is bit-identical to `original_bgr`.
   - `run_reface_photo_lora(target_path, lora_path, output_path, params, *, worker_runner=None, face_detector=None, masker=None, swapper_init=None, report=None, stopped=None)`:
     - Detects target faces (matches `target_faces` boxes by IoU via `match_boxes`, or processes all detected faces when omitted).
     - Optional `init_mode == "hybrid_swap"`: if `source_faces` or `identity_bundle` is supplied, runs a raw fast swap (no GPEN, no relight) inside the crop first to anchor exact expression/eye gaze, then passes that as the inpainting init image at slightly lower effective strength (capped at `min(strength, 0.58)`).
     - Invokes `reface_photo_worker.py` in `venv_ai` with `HF_HUB_OFFLINE=1` & `TRANSFORMERS_OFFLINE=1` (with `worker_runner` injection seam for fast CPU unit tests!).
     - Composites each face back seamlessly and saves lossless PNG to `output_path`.
     - Returns metadata dict: `{"engine": "reface_photo_lora", "faces_swapped": N, "init_mode": ..., "strength": ..., "steps": ..., "lora_scale": ...}`.
2. **Create `the app/reface_photo_worker.py`** (runs inside `venv_ai`, PyTorch CUDA, 6 GB VRAM safe):
   - Reads one JSON payload from stdin (`crop_png_b64`, `mask_png_b64`, `lora_path`, `trigger_word`, `model_dir`, `strength`, `steps`, `lora_scale`, `guidance_scale`, `seed`, `prompt`, `negative_prompt`).
   - Loads `StableDiffusionInpaintPipeline.from_pretrained(model_dir, torch_dtype=dtype, local_files_only=True, safety_checker=None, requires_safety_checker=False)`.
   - Configures `DPMSolverMultistepScheduler.from_config(..., use_karras_sigmas=True)`.
   - Calls `pipe.load_lora_weights(lora_path)` and `pipe.enable_model_cpu_offload()` (on CUDA) to stay well under 6 GB VRAM.
   - Prompt defaults to photorealistic portrait matching surrounding lighting:
     `"raw candid photograph of {trigger} person, natural lighting matching the scene, realistic skin pores and micro-texture, natural eyes and expression, sharp DSLR focus, 35mm photography"`
     Negative: `"plastic skin, airbrushed, CGI, 3d render, wax figure, doll, over-smoothed, deformed, asymmetric eyes, blurry, cartoon, anime, painting, watermark"`.
   - Emits `PREFIX + json.dumps({"ok": True, "image_png_b64": ...})` on stdout.

### 1C. Mobile API & Contract Integration (`studio_jobs.py`, `engines.py`, `openapi.yaml`, `validate_contract.py`)
1. **`the app/mobile_api/engines.py`**:
   - Add `"reface_photo_lora": reface_photo_diffusion.ready(self.app_dir)` and `"lora_face_only": True` to `CapabilityProbe.engines()`.
2. **`the app/mobile_api/studio_jobs.py`**:
   - Add `"reface_photo_lora"` to `REFACE_TYPES` (or dedicated dispatch in `create()` and `_run_engine()`).
   - Add `validate_reface_photo_lora(body, capabilities)`:
     - Requires `inputs`: `target` (sha256), `lora` (sha256), optional `identity_bundle` (sha256).
     - Requires `params.trigger_word` (`^[A-Za-z][A-Za-z0-9_]{2,63}$`).
     - Validates optional `target_faces`, `strength` (`0.30..0.95`), `steps` (`12..50`), `lora_scale` (`0.20..1.30`), `guidance_scale` (`1.5..12.0`), `mask_expand` (`0.0..0.50`), `use_occluder` (`bool`), `seed` (`-1..2^31-1`), `init_mode` (`target` | `hybrid_swap`), `source_faces` (optional, validated same as Reface when provided).
     - Returns `409 engine_unavailable` if `capabilities["engines"]["reface_photo_lora"]` is false.
   - Ensure `_release_scan_engines()` runs before `reface_photo_lora`, and result detection picks up `result.png`.
3. **`the app/mobile_api/contract/openapi.yaml` & `make_fixtures.py`**:
   - Add `reface_photo_lora` to `JobType`, `RefacePhotoLoraParams` schema, `JobCreate.allOf` branch, `dataset_mode` to `BuildLoraDatasetParams`, and new engine booleans to `Capabilities`.
   - Run `validate_contract.py` and verify 100% pass.

### 1D. Phase 1 Tests & Verification
- Create `the app/test_reface_photo_lora.py`:
  - Crop geometry, padding & bit-identical preservation outside mask.
  - Jawline expansion + XSeg occluder subtraction keeps occluded pixels unchanged.
  - `validate_reface_photo_lora` valid/invalid cases (missing lora, bad trigger word, out-of-range strength, unavailable engine 409).
  - Full `StudioJobs` queue round-trip with stubbed worker runner producing `result.png`.
  - `build_lora_dataset` with `dataset_mode: "face_only"`.
- Run from empty temp dir:
  - `validate_contract.py`, `test_reface_photo_lora.py`, `test_mobile_studio.py`, `test_mobile_api_contract.py`, `test_mobile_stateless.py`, `test_reface_unified.py`.

---

## Phase 2: Video Reface 2.0 — 2-Pass GlintR100 Video Tracker & Clean MKL/RCT Compositor (PC + Mobile API + Contract)

### Objective
Eliminate video frame skipping, flickering, landmark lag, plastic skin, color mismatch, and original-face mixing by building a clean 2-Pass Video Engine with GlintR100 track-level identity locking, bidirectional gap interpolation, zero-phase Savitzky-Golay smoothing, and Monge-Kantorovich Linear (`mkl`) / Reinhard (`rct`) color transfer.

### 2A. Proven Color Transfer Math (`the app/reface_color_transfer.py`)
- Create `the app/reface_color_transfer.py` (pure NumPy/OpenCV, zero GPU/model imports):
  - `color_transfer_mkl(source_bgr, target_bgr, mask=None)`:
    - Monge-Kantorovich Linear color transfer in float32 RGB/BGR space computed over `mask > 0.5` (with eigenvalue floor `1e-5` for numerical stability on low-variance crops), matching exact mean & covariance of target lighting/skin tone without spatial blotchiness.
  - `color_transfer_rct(source_bgr, target_bgr, mask=None)`:
    - Reinhard LAB mean/std transfer over `mask > 0.5`.
  - `apply_color_transfer(swapped_bgr, target_bgr, mask, mode="mkl", stats_ema=None)`:
    - Supports `"mkl"`, `"rct"`, `"none"`.
    - Optional temporal smoothing on the target mean/covariance statistics per track (`alpha=0.35`) so lighting transitions across video frames never flicker!

### 2B. 2-Pass Video Tracker (`the app/reface_track_pass.py`)
- Create `the app/reface_track_pass.py`:
  - Data structures: `FrameDetection(frame_idx, bbox, kps, det_score, embedding, embedding_v2=None)`, `TrackObservation(frame_idx, bbox, kps, det_score, embedding, embedding_v2=None, interpolated=False)`, `FaceTrack(track_id, observations, selected=False, score=0.0, glint_verified=False)`.
  - **Scene-cut detection**: cheap 32x18 downsampled L1 mean diff (`> 55.0`) splits tracks cleanly so smoothing & interpolation never bleed across cuts.
  - **Continuous Track Linking (`link_detections_to_tracks`)**:
    - Greedy Hungarian/optimal frame-to-frame matching combining predicted bbox IoU (constant-velocity Kalman/linear predictor) + cosine embedding affinity (`w600k_r50` and/or `glintr100`).
    - Tolerates brief gaps up to `max_gap_frames = 4` within the same scene.
  - **Track-Level Identity Locking (`select_tracks_by_identity`)**:
    - When `target_embeddings` + `target_indices` are supplied (selected-person mode):
      - Evaluates every track as a whole using its top-quality frames (up to 16 clearest frames per track).
      - Uses consensus similarity (`w600k_r50`, and when `glint_embedder` is available and target reference `embedding_v2` can be matched/bootstrapped from the selected track's anchor frames, cross-verifies with `glintr100@1` to prevent bystander bleed!).
      - Enforces strict bystander margin: if an unselected reference scores higher than the best selected reference, the track is rejected.
      - Once a track is selected, **every observation in that track (including steep side turns)** stays selected — eliminating mid-turn unswapped frame flashes!
    - When no selection is supplied (all-faces mode): selects all tracks.
  - **Bidirectional Gap Interpolation (`interpolate_track_gaps`)**:
    - For any internal gap of `1..max_gap_frames` (default `4`) frames inside a selected track (with no scene cut inside the gap and bounded center displacement `<= 1.5 * face_size`): linearly interpolates `bbox` and `kps` between the confirmed observation immediately before and immediately after, marking `interpolated=True`.
  - **Zero-Phase Landmark Smoothing (`smooth_track_landmarks`)**:
    - Applies a centered symmetric **Savitzky-Golay filter** (window `7`, polyorder `2`, falling back to symmetric weighted kernel on shorter tracks `3..6` frames) to `(T, 5, 2)` landmarks and `(T, 4)` bboxes across each continuous shot segment.
    - **Mathematically zero phase lag** on constant-velocity turns and sharp elimination of frame-to-frame detector jitter!

### 2C. Clean Video & Image V2 Renderer (`the app/reface_video_v2_engine.py`)
- Create `the app/reface_video_v2_engine.py`:
  - `CleanFaceCompositor`:
    - Single-resample placement (`compose_affine` / direct crop warp).
    - **Clean Masking (NO destructive BiSeNet intersection!)**:
      - For `.dfm` models: uses the DFM's own learned `celeb_mask * face_mask` (with gentle `0.03` feather) multiplied by XSeg occluder (preserving hands/glasses/hair).
      - For zero-shot swappers (`hyperswap_1b_256` / `inswapper_128`): uses BiSeNet `region_orig` dilated slightly (`+3%`) with smooth feather (`0.035`), multiplied by XSeg occluder — NEVER intersects `region_res * region_orig` (which was cutting away the swapped cheeks/jaw!) and NEVER applies `reface_3d_geometry` or `focus_match` Gaussian blur.
    - Applies `apply_color_transfer(..., mode=color_transfer)` (`mkl` / `rct` / `none`) with per-track temporal smoothing.
    - Restorer is **OFF by default** for `.dfm` and configurable (`none` default in `v2` clean mode or gentle blend if user opts in).
  - `RefaceVideoV2Engine`:
    - **Pass 1**: Decodes trim frames (respecting `start_time`, `end_time`, `resume_from_frame`), runs detector + `w600k_r50` + optional `GlintR100Embedder` (`face_embedder_v2.py`, unloaded immediately after Pass 1 to free VRAM before swapper loads!). Builds tracks, locks identities, interpolates gaps, smooths landmarks. Reports progress `0.0 -> 0.25` ("Analyzing video tracks").
    - **Pass 2**: Unloads Pass-1 GlintR100, loads swapper (or `.dfm` from either `dfm_path` or uploaded `input.dfm`), renders every frame chronologically with `CleanFaceCompositor`, pipes raw frames to FFmpeg H.264 (`crf=14, preset=medium`), supports `stopped()` pause/resume cleanly! Reports progress `0.25 -> 0.98` ("Rendering video").
    - Returns rich `RefaceResult` with diagnostics: `pipeline_version: "v2"`, `tracks_total`, `tracks_selected`, `frames_interpolated`, `frames_swapped`, `longest_gap_frames`, `color_transfer`, `glint_tracking_used`.

### 2D. Mobile API & Contract Integration (`studio_jobs.py`, `reface_runner.py`, `engines.py`, `openapi.yaml`)
1. **`the app/mobile_api/engines.py`**:
   - Add `"reface_video_v2": has_swapper or bool(self.dfm_models())` to `CapabilityProbe.engines()`.
2. **`the app/mobile_api/studio_jobs.py`**:
   - Add optional `pipeline_version` (`"v1"` | `"v2"`, default `"v1"`), `color_transfer` (`"mkl"` | `"rct"` | `"none"`, default `"mkl"`), `use_glint_tracking` (`bool`, default `True`), `landmark_smoothing` (`"zero_phase"` | `"ema"` | `"none"`, default `"zero_phase"`) to `validate_reface` allowed params for `reface_video` / `reface_image`.
   - Allow `identity_boost` and `swapper` validation cleanly (note: when `pipeline_version == "v2"` and `identity_boost` is omitted, default to `0.0` instead of `0.5`!).
3. **`the app/mobile_api/reface_runner.py`**:
   - When `unified` and `params.get("pipeline_version") == "v2"` and `is_video`: dispatch to `RefaceVideoV2Engine` while preserving the exact same `validate_video`, multi-part pause/resume concat, audio muxing, and result manifest format!
   - When `unified` and `params.get("pipeline_version") == "v2"` and `not is_video` (still photo non-LoRA swap): apply `CleanFaceCompositor` (MKL color transfer, no BiSeNet intersection shrinkage, `identity_boost=0.0` default).
4. **`the app/mobile_api/contract/openapi.yaml`**:
   - Add optional `pipeline_version`, `color_transfer`, `use_glint_tracking`, `landmark_smoothing` to `RefaceParams` and `reface_video_v2` to `Capabilities.engines`.
   - Validate with `validate_contract.py`.

### 2E. Phase 2 Tests & Verification
- Create `the app/test_reface_video_v2.py`:
  - `color_transfer_mkl` and `color_transfer_rct` move source skin distribution toward target skin distribution without NaNs or out-of-range values, even on constant-color masks.
  - `link_detections_to_tracks` links moving faces across 30 frames, splits cleanly on scene cut.
  - `select_tracks_by_identity` locks a track across a simulated profile-turn similarity dip while rejecting a bystander track.
  - `interpolate_track_gaps` fills a 3-frame detector dropout accurately and refuses to bridge across a scene cut.
  - `smooth_track_landmarks` reduces high-frequency jitter >60% while having ~0.0 px lag on a constant-velocity pan (compare against EMA lag!).
  - Full `RefaceVideoV2Engine` synthetic video render + pause/resume + API contract tests.
- Run from empty temp dir:
  - `validate_contract.py`, `test_reface_video_v2.py`, `test_reface_unified.py`, `test_reface_quality.py`, `test_reface_video_continuity.py`, `test_mobile_studio.py`, `test_mobile_api_contract.py`.

---

## Phase 3: Automated Per-Person `.dfm` (DeepFaceLab) Training & Private Phone `.dfm` Blob Support (PC + Mobile API + Contract)

### Objective
Enable mobile users to curate a person's gallery faces, train a reusable per-person `.dfm` model (AMP universal or SAEHD target-specific) on the PC with 6 GB VRAM-safe settings and pause/resume support, download the finished `.dfm` privately to the phone, and upload it on demand for any `reface_video` / `reface_image` job.

### 3A. DeepFaceLab Environment Probe & Trainer (`the app/dfm_trainer.py`)
- Create `the app/dfm_trainer.py`:
  - `DFL_ROOT = Path(__file__).resolve().parent.parent / "DeepFaceLab_NVIDIA_RTX3000_series"`
  - `DflEnvironment(ready: bool, python_exe: Optional[Path], main_py: Optional[Path], reason: str)`:
    - `probe_dfl_environment(dfl_root=DFL_ROOT)` -> inspects `_internal/python-*/python.exe` and `_internal/DeepFaceLab/main.py` safely (read-only, never launches GPU processes during probe).
  - **6 GB VRAM-safe training presets (`DFL_PRESETS`)**:
    - `amp_128` (`resolution=128, batch_size=8, ae_dims=192, e_dims=64, d_dims=64, d_mask_dims=22`)
    - `amp_192` (`resolution=192, batch_size=4, ae_dims=224, e_dims=64, d_dims=64, d_mask_dims=22`) — default balanced for RTX 4050 6 GB
    - `amp_224` (`resolution=224, batch_size=2, ae_dims=224, e_dims=64, d_dims=64, d_mask_dims=22`)
    - `saehd_192` / `saehd_224` (same 6 GB-safe dims for target-specific training)
  - `build_dfm_faceset(image_paths, output_zip, anchor_embedding, *, anchor_embedding_v2=None, min_quality=0.35, min_face_px=96, output_size=512, max_faces=128, detector=None, glint_embedder=None, report=None, stopped=None)`:
    - Detects faces in each uploaded photo/crop, aligns to `DFL_WHOLE_FACE` at `output_size=512` (using `dfm_engine.align_face`).
    - Filters intruders using `anchor_embedding` (`w600k_r50` cosine `>= 0.35`) AND optional `anchor_embedding_v2` (`glintr100@1` cosine `>= 0.35` when available — dual-model purity!).
    - Deduplicates near-identical frames (`cosine >= 0.965`), keeps up to `max_faces` pose-diverse high-sharpness crops.
    - Packs aligned JPEGs + `manifest.json` (pose coverage, purity stats, count) into `output_zip`. Requires at least 8 valid faces.
  - `build_dfl_train_command(env, model_dir, src_dir, dst_dir, *, architecture="amp", resolution=192, target_iterations=50000, batch_size=4, model_name="person")`:
    - Builds non-interactive DeepFaceLab CLI invocation (`train`, `--training-data-src-dir`, `--training-data-dst-dir`, `--model-dir`, `--model`, `--no-preview`, `--silent-start`, etc.) plus writes DFL model config cleanly.
  - `build_dfl_export_command(env, model_dir, *, architecture="amp", model_name="person")`:
    - Builds `exportdfm` CLI invocation producing `<model_name>.dfm`.
  - `parse_dfl_progress_line(line: str) -> Optional[dict]`:
    - Parses DFL training stdout lines (`[iter][time][src_loss][dst_loss]`) into structured progress dicts for live mobile progress updates.
  - `run_dfm_training(faceset_zip, output_dfm_path, params, *, target_video_path=None, env=None, work_dir=None, runner=None, report=None, stopped=None)`:
    - Extracts faceset safely (zip-slip & size bounded, same security discipline as `artifact_jobs.extract_dataset`).
    - Prepares `data_src/aligned` (and `data_dst/aligned` from `target_video_path` for `SAEHD`, or generic diverse dst / self-regularized dst directory for `AMP`).
    - Runs training subprocess with graceful Stop/Pause signal (`stopped()` sends clean interrupt so DFL saves model checkpoint before exit; resuming reuses `model_dir` in job workspace!).
    - On reaching `target_iterations`, runs `exportdfm` and copies the resulting `.dfm` to `output_dfm_path`.

### 3B. Private Phone `.dfm` Blob Support & Studio Job Wiring (`dfm_jobs.py`, `studio_jobs.py`, `reface_runner.py`, `engines.py`, `openapi.yaml`)
1. **Create `the app/mobile_api/dfm_jobs.py`**:
   - `DFM_JOB_TYPES = frozenset(("build_dfm_faceset", "train_dfm"))`
   - `validate_dfm_job(body, capabilities)`:
     - `build_dfm_faceset`: `inputs.images` (1..128 blobs); `params`: `anchor_embedding` (required 512-d `buffalo_l@1`), optional `anchor_embedding_v2` (512-d `glintr100@1`), `label` (optional string <= 64), `min_quality` (`0.0..1.0`, default `0.35`), `max_faces` (`8..128`, default `96`).
     - `train_dfm`: `inputs.faceset` (1 zip blob), optional `inputs.target_video` (required iff `architecture == "saehd"`); `params`: `model_name` (`^[A-Za-z0-9_-]{1,64}$`), `architecture` (`amp` | `saehd`, default `amp`), `resolution` (`128` | `192` | `224`, default `192`), `target_iterations` (`1000..300000`, default `50000`), `batch_size` (`2..16`, default `4`). Checks `capabilities["engines"]["dfm_train"]` -> `409 engine_unavailable` if false.
   - `run_dfm_job(job, directory, report, stopped, ctx)`:
     - Calls `ctx.engines.unload()` before GPU work.
     - For `build_dfm_faceset`: outputs `dfm_faceset.zip` + metadata (`faces_kept`, `faces_rejected`, `pose_buckets`, `glint_filtered`).
     - For `train_dfm`: outputs `model.dfm` + metadata (`model_name`, `architecture`, `resolution`, `iterations`).
2. **Extend `reface_video` / `reface_image` for phone-owned `.dfm` blob (`studio_jobs.py`, `reface_runner.py`)**:
   - Allow optional `inputs.dfm` (SHA-256 blob of a `.dfm` file uploaded from the phone) alongside existing `params.dfm_model` (PC-hosted name), mutually exclusive (`cannot supply both inputs.dfm and params.dfm_model`).
   - When `inputs.dfm` is present: `source_faces` may be empty, `reface_runner.py` loads `DFMEngine` from `directory / "input.dfm"` (and uses `RefaceVideoV2Engine` when `pipeline_version == "v2"`!), and cleans up automatically on job ACK!
3. **Update `engines.py`, `studio_jobs.py` result detection, and `openapi.yaml`**:
   - Add `"dfm_train": probe_dfl_environment().ready`, `"dfm_blob_upload": True` to `CapabilityProbe.engines()`.
   - Register `('dfm_faceset.zip', 'application/zip')` and `('model.dfm', 'application/octet-stream')` in `StudioJobs` result manifest detection.
   - Update `openapi.yaml` (`BuildDfmFacesetParams`, `TrainDfmParams`, `JobType`, `JobCreate.allOf`, `inputs.dfm` in Reface branch, `Capabilities.engines`) and verify with `validate_contract.py`.

### 3C. Phase 3 Tests & Verification
- Create `the app/test_dfm_training.py`:
  - `probe_dfl_environment` on missing vs mock DFL directory.
  - `build_dfm_faceset` alignment, intruder rejection (with both `buffalo_l@1` and `glintr100@1`), deduplication, minimum face count error.
  - `build_dfl_train_command` & `build_dfl_export_command` for AMP and SAEHD presets.
  - `parse_dfl_progress_line` parsing iteration & losses.
  - `validate_dfm_job` + `StudioJobs` queue lifecycle with stubbed trainer (including pause/resume & `model.dfm` manifest).
  - `validate_reface` accepting `inputs.dfm` blob (and rejecting both `inputs.dfm` + `params.dfm_model`).
- Run from empty temp dir:
  - `validate_contract.py`, `test_dfm_training.py`, `test_mobile_studio.py`, `test_mobile_api_contract.py`, `test_mobile_stateless.py`.

---

## Phase 4: Mobile Flutter App (`mobile/`) — Reface 2.0 UI, Face-Only LoRA Curation, DFM Training & Private Model Storage

### Objective
Wire every Phase 1–3 backend capability cleanly into the Flutter mobile app so the user gets an effortless, mobile-first Reface 2.0 workflow for Photos (Face LoRA Diffusion) and Videos (2-Pass GlintR100 Video Engine + trained `.dfm` models), with full local ownership, backup safety, and tests.

### 4A. Capabilities DTOs & Private `.dfm` Model Repository
1. **`mobile/lib/data/api/dtos/system.dart`**:
   - Add `refacePhotoLora`, `refaceVideoV2`, `loraFaceOnly`, `dfmTrain`, `dfmBlobUpload` (all `bool`, default `false`) to `Engines` & `Engines.fromJson`.
2. **Create `mobile/lib/data/repositories/dfm_repository.dart`**:
   - Manages phone-owned trained `.dfm` models (`DfmModelRecord`: `id`, `personId`, `name`, `path`, `architecture`, `resolution`, `iterations`, `createdAt`, `sha256`, `sizeBytes`) persisted in backed-up `settings` under prefix `dfm.model.v1.` and files stored privately in `FileStore` at `dfms/<id>.dfm`.
   - Methods: `watchAll()`, `watchForPerson(int personId)`, `listForPerson(int personId)`, `save(DfmModelRecord)`, `delete(String id)` (removes setting + private `.dfm` file), `referencedPaths()`.
   - Register `dfmRepositoryProvider` and `dfmModelsProvider` in `studio_providers.dart`.
3. **Update `mobile/lib/domain/storage/storage_sweeper.dart` & `mobile/lib/domain/jobs/artifact_store.dart` & `mobile/lib/data/repositories/studio_repository.dart`**:
   - `StorageSweeper`: protect all `dfms/` and `dfm_facesets/` files referenced by `DfmRepository` / active jobs so cleanup never deletes trained `.dfm` models!
   - `ArtifactStore.stage(...)`:
     - Handle `build_dfm_faceset`: saves verified `dfm_facesets/<job.id>.zip` and records context setting `dfm.faceset.v1.<job.id>`.
     - Handle `train_dfm`: saves verified `dfms/<job.id>.dfm` and registers `DfmModelRecord` in `DfmRepository` linked to `job.personId`.
     - Handle `reface_photo_lora`: preserves result provenance (`ArtifactContext` with `executionEngine: 'reface_photo_lora'`).
   - `StudioRepository`:
     - Update `enqueue(...)` / `enqueueInputs(...)` to support `lora`, `dfm`, `faceset`, `target_video` slots cleanly (never misclassified as AI-generated original media).
     - Add `enqueueRefacePhotoLora(...)`, `enqueueBuildDfmFaceset(...)`, `enqueueTrainDfm(...)`.
4. **Update `mobile/lib/features/jobs/jobs_screen.dart`**:
   - Add human-readable labels in `jobTypeLabel` for `'reface_photo_lora'`, `'build_dfm_faceset'`, and `'train_dfm'`.

### 4B. Face-Only LoRA Curation Mode (`mobile/lib/features/lora/`)
1. **`mobile/lib/domain/curation/auto_dataset_curator.dart` & `mobile/lib/features/lora/curation_controller.dart` & `curation_review_screen.dart`**:
   - Add `enum CurationDatasetMode { fullCharacter, faceOnly }`.
   - In `faceOnly` mode:
     - Curates up to 40 pose-diverse, sharp face crops (`faces` only, zero upper/body clutter) for high-accuracy Photo Reface LoRA training!
     - Disables `faceDetailerEnabled` by default (`false`) so real skin texture is preserved.
     - Sends `'dataset_mode': 'face_only'` when PC advertises `caps.engines.loraFaceOnly`.
   - Add segmented mode toggle in `CurationReviewScreen` (and support query param `?mode=face_only` on `/studio/curation/:id` so Reface screen can deep-link straight into Face-Only LoRA curation!).

### 4C. Mobile Video `.dfm` Training Screen (`mobile/lib/features/reface/dfm_train_screen.dart`)
1. **Create `mobile/lib/features/reface/dfm_train_screen.dart`**:
   - Route `/studio/reface/train-dfm` (optional `?personId=`) registered in `mobile/lib/core/router.dart`.
   - Clean 3-section mobile flow:
     1. **Choose Person**: picks from People (or pre-filled via `personId`), automatically shows how many sharp, diverse face observations exist (and whether GlintR100 embeddings are present for extra purity).
     2. **Training Mode**:
        - **Universal (`AMP`)** — train once, swap onto any target video (recommended).
        - **Target-Specific (`SAEHD`)** — pick a specific target video for maximum cinema likeness.
        - **Resolution**: `128px (Fast)`, `192px (Balanced · Recommended for 6GB)`, `224px (High detail)`.
        - **Iterations**: slider/presets (`25k Quick test`, `50k Balanced`, `100k Overnight Pro`).
     3. **Build & Train**:
        - Extracts high-res face crops from originals via `CropSource` (up to 96 diverse faces, fallback to `viewerImage`/crops), queues `build_dfm_faceset`, and once a faceset is ready (or directly from saved facesets list) queues `train_dfm` — showing live status and linking directly to Activity!
   - Also lists already-trained `.dfm` models for that person with delete / "Use in Reface" actions.
2. **Entry Points**:
   - Add "Train Video Model (.dfm)" action in `PersonDetailScreen` (Models/Studio menu) and directly inside `RefaceScreen`.

### 4D. Redesigned Mobile `RefaceScreen` (`mobile/lib/features/reface/reface_screen.dart`)
- Upgrade `RefaceScreen` cleanly while preserving existing test keys and legacy compatibility:
  1. **Photo Target + Trained LoRA (`reface_photo_lora`)**:
     - When target is a photo and `caps.engines.refacePhotoLora` is true:
       - Lists the selected person's trained LoRA models from `lorasProvider` (prioritizing Face LoRAs).
       - Adds mode selector: **"Photorealistic (Face LoRA · Recommended)"** vs **"Instant (Fast Swapper)"** vs **"Trained Video Model (.dfm)"**.
       - When Photorealistic LoRA mode is active: shows `Likeness / Strength` slider (`0.40..0.85`, default `0.62`), `LoRA weight` slider (`0.4..1.2`, default `0.85`), `Anchor expression with quick swap` toggle (`hybrid_swap` vs `target`), and `Protect hands & glasses` (XSeg). Submits `type: 'reface_photo_lora'` with `inputs: {'target': photo, 'lora': loraFile}`!
       - If selected person has no LoRA yet: shows a helpful card with a 1-tap **"Train Face LoRA (~20 min)"** button navigating to `/studio/curation/$personId?mode=face_only`.
  2. **Video Target + Engine 2.0 (`reface_video` with `pipeline_version: "v2"`)**:
     - When target is a video and `caps.engines.refaceVideoV2` is true:
       - Automatically sends `'pipeline_version': 'v2'`, `'color_transfer': _colorTransfer` (default `'mkl'`), `'use_glint_tracking': caps.engines.faceGlintV2`, `'landmark_smoothing': 'zero_phase'`.
       - Defaults `_identityBoost` to `0.0` (instead of distorting `0.5`) and `_use3dGeometry` to `false` when `refaceVideoV2` is active.
       - Supports picking EITHER a **phone-owned private `.dfm`** (from `DfmRepository`, uploaded via `inputs.dfm` when `caps.engines.dfmBlobUpload` is true) OR a **PC-hosted `.dfm`** (`params.dfm_model`).
       - If selected person has no `.dfm` yet: shows an inline card **"Best video quality: Train a `.dfm` model once"** with a 1-tap **"Train Video Model (.dfm)"** button navigating to `/studio/reface/train-dfm?personId=$_person`.
       - Exposes clean **Color Matching** selector (`MKL Natural`, `RCT Fast`, `Off`) in Step 3 options.
3. **Localization (`mobile/lib/l10n/app_en.arb`)**:
   - Add clean English UI strings for all new Reface 2.0 labels/hints and regenerate with `flutter gen-l10n`.

### 4E. Phase 4 Tests & Verification
- Create / update Flutter tests:
  - `mobile/test/data/dfm_repository_test.dart` (save, watch, filter by person, delete, sweeper protection).
  - `mobile/test/features/reface_v2_photo_lora_test.dart` (Photorealistic LoRA mode selection, `reface_photo_lora` payload & blob staging, fallback CTA when no LoRA exists).
  - `mobile/test/features/reface_v2_video_test.dart` (`pipeline_version: "v2"`, `color_transfer: "mkl"`, `use_glint_tracking`, `identity_boost: 0.0`, phone-owned `.dfm` blob upload via `inputs.dfm`).
  - `mobile/test/features/dfm_train_screen_test.dart` (AMP vs SAEHD UI, faceset/train enqueue).
  - `mobile/test/features/curation_face_only_test.dart` (Face-Only mode curating only faces, `dataset_mode: 'face_only'`).
- Run `flutter gen-l10n`, `flutter analyze --no-pub` on all modified/created Dart files (0 errors, 0 warnings), and `flutter test --no-pub` across all new + existing Reface/LoRA/Studio/Job/Storage test suites!
