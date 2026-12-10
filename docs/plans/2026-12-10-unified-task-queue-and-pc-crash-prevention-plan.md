# Unified Sequential Task Queue & PC Crash/BSOD Prevention Implementation Plan

> **For Executing Agent:** REQUIRED SUB-SKILL: Use `superpowers:executing-plans` (and `superpowers:test-driven-development` + `superpowers:verification-before-completion`) to implement this plan task-by-task on `main` (preserving all uncommitted/untracked work, Drift schema v24, and real `the app/data/` & `the app/mobile_workspace/`).

**Goal:** Eliminate Windows Black-Screen BSODs/reboots caused by the PC Mobile API on a 6 GB VRAM laptop GPU (RTX 4050), and replace all "refuse / disabled while busy" bottlenecks across PC and Mobile with a **Unified Sequential Task Queue** where users can trigger multiple PC-backed tasks (Scan, Face GlintR100 Upgrade, Body DINOv2 Upgrade, Body Positions Florence-2 Upgrade, Magic Organize, Video Analysis, and Studio Jobs) and have them execute cleanly one after another without crashing or colliding.

**Architecture:**
1. **PC Crash & BSOD Prevention (Phase 1):** Centralize all ONNX Runtime CUDA session creation behind a single WDDM-safe provider factory (`kSameAsRequested`, `cudnn_conv_algo_search: HEURISTIC`, `do_copy_in_default_stream: 1`, bounded `gpu_mem_limit`, `enable_cpu_mem_arena: False`, capped CPU threads), enforce strict single-profile GPU mutual exclusion (`scan_worker` ONNX vs `pose_semantics` Florence-2 PyTorch vs `studio`) with 60s idle auto-eviction, replace the 27 MB Base64-JSON raw pixel pipe in `scan_worker` with short-lived binary file IPC, replace the double `nvidia-smi.exe` 5s polling storm with direct `nvml.dll` (`ctypes`) + 15s polling, remove the unused `sklearn` import, and bind all spawned worker subprocesses to a Windows Job Object (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`) so crashed/restarted workers never leak orphaned CUDA contexts.
2. **PC Unified Job Queueing (Phase 2):** Upgrade `VideoJobs` from rejecting concurrent submissions (`503 gpu_busy`) to a proper FIFO queue coordinated with `StudioJobs` via a shared `GpuCoordinator`, and ensure `MemoryError` → `503 resource_pressure` handling is uniform across every `/v1/analyze/*` endpoint — with **zero breaking OpenAPI changes**.
3. **Mobile Unified Sequential Task Queue (Phase 3):** Introduce `PcTaskQueue` (`mobile/lib/domain/queue/pc_task_queue.dart`) persisted in the existing `settings` table (`pc.task_queue.v1`, **zero Drift schema bump — stays v24**). It serializes `scan`, `faceUpgrade`, `bodyUpgrade`, `poseSemantics`, and `magicOrganize`, deduplicates repeat taps, waits gracefully when a PC Studio/Video job holds the GPU (`ServerBusy` / `503 gpu_busy`) instead of failing, holds a single foreground keep-alive lease across transitions, and isolates per-task failures.
4. **Mobile Queue UI & Verification (Phase 4):** Unlock disabled buttons in `AiUpgradesSection`, `ControlCenterSheet`, and `MagicOrganize` entry points so tapping while busy **enqueues** the task (`"Add to queue"` / `"Queued (#N)"`), display an interactive **"Up next"** queue list in `ControlCenterSheet` (reorder/remove/pause/resume/clear), and verify with targeted Python + Flutter unit/widget/contract suites.

**Tech Stack:** Python 3.13 (`the app/venv`), `onnxruntime-gpu`, FastAPI/Uvicorn, `ctypes` (Win32 Job Objects & `nvml.dll`), Flutter/Dart (`mobile/`), Riverpod, Drift (SQLite v24), `flutter_test`, `unittest`.

---

## Non-Negotiable Rules & Constraints

1. **Read `D:\AndroidScan\gallary\docs\ANTIGRAVITY_HANDOFF.md` first** and update it at the end of execution with exact changed files, exact test counts, and untouched baselines.
2. **Work directly on `main` without resetting, cleaning, or formatting unrelated files.** Preserve all existing uncommitted/untracked work.
3. **Never touch real user data or live processes:** Do NOT read, modify, or delete `the app/data/`, `the app/mobile_workspace/`, `the app/models/`, APKs, or any live server/phone unless explicitly requested by the user. Run all Python tests from an empty temporary directory with `PYTHONPATH="D:\AndroidScan\gallary\the app"` so `database.py` never touches `the app/data/`.
4. **Zero Drift schema bump:** Keep `currentSchemaVersion = 24` in `mobile/lib/data/db/app_database.dart`. Persist mobile queue state in the existing `settings` key-value table (`pc.task_queue.v1`).
5. **Zero breaking OpenAPI contract changes:** Existing fixtures and `validate_contract.py` MUST stay green.
6. **Preserve `test_resource_monitor.py` monitoring-only default contract:** Do NOT break `LimitsTests.test_defaults_are_monitoring_only` or `LimitsTests.test_high_system_ram_never_pauses_scans_without_custom_limits`.
7. **Known pre-existing failures (do NOT hide or conflate):**
   - `the app/test_undress.py` (7 pre-existing CPU failures)
   - `mobile/test/domain/scan_engine_test.dart` (2 pre-existing timing failures)

---

## Verified Root-Cause Map (Why Both Bugs Happen Today)

### A. PC Windows 11 Black-Screen BSOD (0% → 100% Reboot) Root Causes
| # | Exact File & Lines | Defect | Why It Triggers BSOD on RTX 4050 6 GB |
|---|---|---|---|
| 1 | `the app/mobile_api/engines.py:46-47`, `face_embedder_v2.py:120`, `anime_detector.py:127`, `character_embedder.py:145`, `outlines.py:221`, `mask_utils.py:33`, `face_masking.py:104`, `face_restore.py:71`, `body_detector.py:109-116` | Bare `"CUDAExecutionProvider"` (or per-session 2 GB cap) with default `kNextPowerOfTwo` arena doubling, default `cudnn_conv_algo_search=EXHAUSTIVE`, `enable_cpu_mem_arena=True`, and `GlintR100Embedder.MAX_BATCH=64` | Multiple ONNX sessions exhaust 6 GB VRAM + spike cuDNN temp workspaces → WDDM spills to Shared System RAM + Pagefile → GPU kernels stall >2s → Windows TDR hits `nvlddmkm.sys` (`VIDEO_TDR_FAILURE` / `MEMORY_MANAGEMENT` BSOD) |
| 2 | `the app/mobile_api/engines.py:260` & `:320` (duplicate method!), `engines.py:94-131`, `scan_worker.py` | `compute_pose_semantics` (PyTorch Florence-2 in `venv_ai`) never unloads `_scan_worker` (ONNX CUDA), and `_scan_worker` never unloads `pose_semantics` and has no idle timeout | Both ONNX CUDA (~3–4 GB) and PyTorch Florence-2 (~2 GB) stay resident simultaneously on a 6 GB GPU |
| 3 | `the app/resource_monitor.py:97-140,254` & `the app/mobile_api/engines.py:496` | Spawns `nvidia-smi.exe` **2× every 5s** + `CapabilityProbe` spawns `nvidia-smi.exe` independently every 10s + `psutil.process_iter` every 5s | Constant `nvidia-smi.exe` driver queries on Windows Optimus/WDDM laptops under 99% CUDA saturation cause driver locks / `DPC_WATCHDOG_VIOLATION` / TDR resets |
| 4 | `the app/mobile_api/scan_worker.py:139-141,164-166,198-201,223-226,254-257` & `the app/mobile_api/__main__.py:18` | Every photo is raw-decoded, then Base64-encoded into a ~27 MB JSON string over Windows stdin pipe (3–4 RAM copies/photo); unused `import sklearn.cluster` bloats baseline RAM | Massive RAM/GC churn and pagefile pressure over 20k–46k scans |
| 5 | `the app/mobile_api/scan_worker.py`, `media_decode.py`, `pose_semantics.py` | Spawned child processes are not bound to a Windows Job Object | Abnormal parent termination leaves orphaned GPU workers holding VRAM handles |

### B. Mobile/PC "Refuses to Do Anything Else" Root Causes
| # | Exact File & Lines | Defect |
|---|---|---|
| 1 | `the app/mobile_api/video_jobs.py:102` | `VideoJobs.create()` calls `self.ctx.gpu.require_free()` and immediately returns `503 gpu_busy` instead of queueing behind active Video/Studio jobs |
| 2 | `mobile/lib/features/settings/sections/ai_upgrades_section.dart:64-69,235-240,409-414` | All 3 AI Upgrade cards disable their Start buttons whenever `scanning == true` OR `serverStatus is! ServerReady` (`ServerBusy`) |
| 3 | `mobile/lib/ui/chrome/control_center_sheet.dart:53,88,100` | `Scan now`, `Magic Organize`, and paused upgrade Resume buttons disable whenever another task is active or PC is `ServerBusy` |
| 4 | `mobile/lib/domain/scan/glint_backfill.dart`, `embedding_backfill.dart`, `pose_semantics_backfill.dart`, `scan_engine.dart` | No shared sequential queue orchestrator; hitting `503 gpu_busy` (e.g., when a Studio job starts) aborts backfills instead of waiting/resuming cleanly |

---

# Phase 1 — PC GPU Crash & BSOD Prevention

## Task 1.1: Create Centralized WDDM-Safe ONNX Provider Factory

**Files:**
- Create: `the app/onnx_providers.py`
- Modify:
  - `the app/body_detector.py:109-125`
  - `the app/mobile_api/engines.py:37-49`
  - `the app/face_embedder_v2.py:18,111-154`
  - `the app/anime_detector.py:123-137`
  - `the app/character_embedder.py:141-155`
  - `the app/outlines.py:213-260`
  - `the app/mask_utils.py:17-40`
  - `the app/face_masking.py:58-63,99-105`
  - `the app/face_restore.py:71-76`
  - `the app/lora_dataset.py` (where `WD14Tagger` constructs `ort.InferenceSession`)
- Test: Create `the app/test_onnx_providers.py`

**Step 1: Write the failing test (`the app/test_onnx_providers.py`)**

```python
"""CPU-only unit tests for WDDM-safe ONNX Runtime CUDA provider and session options."""

import os
import unittest
from unittest.mock import patch

import onnx_providers as op


class OnnxProvidersTests(unittest.TestCase):
    def test_cuda_options_enforce_wddm_safe_defaults(self):
        opts = op.cuda_provider_options(mem_limit_mb=768)
        self.assertEqual(opts["device_id"], 0)
        self.assertEqual(opts["arena_extend_strategy"], "kSameAsRequested")
        self.assertEqual(opts["cudnn_conv_algo_search"], "HEURISTIC")
        self.assertEqual(opts["do_copy_in_default_stream"], "1")
        self.assertEqual(opts["gpu_mem_limit"], 768 * 1024 * 1024)

    def test_env_override_caps_mem_limit(self):
        with patch.dict(os.environ, {"AG_ONNX_GPU_MEM_LIMIT_MB": "512"}):
            opts = op.cuda_provider_options(mem_limit_mb=1536)
            self.assertEqual(opts["gpu_mem_limit"], 512 * 1024 * 1024)

    def test_force_cpu_env_skips_cuda(self):
        with patch.dict(os.environ, {"AG_ONNX_FORCE_CPU": "1"}):
            self.assertEqual(op.safe_onnx_providers(available=["CUDAExecutionProvider", "CPUExecutionProvider"]),
                             ["CPUExecutionProvider"])

    def test_providers_include_cuda_tuple_and_cpu_fallback(self):
        provs = op.safe_onnx_providers(
            mem_limit_mb=1024,
            available=["CUDAExecutionProvider", "CPUExecutionProvider"],
        )
        self.assertEqual(len(provs), 2)
        self.assertEqual(provs[0][0], "CUDAExecutionProvider")
        self.assertEqual(provs[0][1]["gpu_mem_limit"], 1024 * 1024 * 1024)
        self.assertEqual(provs[1], "CPUExecutionProvider")

    def test_providers_cpu_only_when_cuda_unavailable(self):
        provs = op.safe_onnx_providers(available=["CPUExecutionProvider"])
        self.assertEqual(provs, ["CPUExecutionProvider"])

    def test_session_options_disable_unbounded_cpu_arena_and_cap_threads(self):
        so = op.safe_session_options(max_threads=3)
        self.assertFalse(so.enable_cpu_mem_arena)
        self.assertTrue(so.enable_mem_pattern)
        self.assertLessEqual(so.intra_op_num_threads, 3)
        self.assertEqual(so.inter_op_num_threads, 1)


if __name__ == "__main__":
    unittest.main()
```

**Step 2: Run test to verify it fails**
Run (from an empty temp dir):
```powershell
$env:PYTHONPATH = "D:\AndroidScan\gallary\the app"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" -m unittest test_onnx_providers -v
```
Expected: `ModuleNotFoundError: No module named 'onnx_providers'`

**Step 3: Implement `the app/onnx_providers.py`**

```python
"""Centralized WDDM-safe ONNX Runtime CUDA provider and SessionOptions factory.

Prevents Windows 11 RTX 4050 (6 GB VRAM) WDDM TDR / MEMORY_MANAGEMENT BSODs by:
1. Using kSameAsRequested arena growth (never doubling VRAM allocations).
2. Using HEURISTIC cuDNN algorithm search (avoiding EXHAUSTIVE temp workspace spikes and >2s TDR stalls).
3. Serializing host/device copies on the default CUDA stream (do_copy_in_default_stream=1).
4. Applying a strict per-session gpu_mem_limit (respecting AG_ONNX_GPU_MEM_LIMIT_MB).
5. Disabling unbounded CPU memory arenas and capping intra-op threads so Windows stays responsive.
"""

from __future__ import annotations

import os
from typing import Any, List, Optional, Sequence

MIB = 1024 * 1024
DEFAULT_GPU_MEM_LIMIT_MB = 1024
DEFAULT_MAX_CPU_THREADS = 4


def _env_int(name: str) -> Optional[int]:
    raw = os.environ.get(name, "").strip()
    if not raw:
        return None
    try:
        val = int(raw)
        return val if val > 0 else None
    except ValueError:
        return None


def _force_cpu() -> bool:
    return os.environ.get("AG_ONNX_FORCE_CPU", "").strip().lower() in ("1", "true", "yes", "on")


def cuda_provider_options(*, mem_limit_mb: int = DEFAULT_GPU_MEM_LIMIT_MB, device_id: int = 0) -> dict:
    """Return WDDM-safe CUDAExecutionProvider options dict."""
    cap_mb = _env_int("AG_ONNX_GPU_MEM_LIMIT_MB")
    effective_mb = min(int(mem_limit_mb), cap_mb) if cap_mb is not None else int(mem_limit_mb)
    effective_mb = max(128, effective_mb)
    return {
        "device_id": int(device_id),
        "arena_extend_strategy": "kSameAsRequested",
        "cudnn_conv_algo_search": "HEURISTIC",
        "do_copy_in_default_stream": "1",
        "gpu_mem_limit": effective_mb * MIB,
    }


def safe_onnx_providers(
    *,
    mem_limit_mb: int = DEFAULT_GPU_MEM_LIMIT_MB,
    available: Optional[Sequence[str]] = None,
    device_id: int = 0,
) -> List[Any]:
    """Return [CUDA tuple (if available), 'CPUExecutionProvider']."""
    if _force_cpu():
        return ["CPUExecutionProvider"]
    if available is None:
        import onnxruntime as ort
        available = ort.get_available_providers()
    if "CUDAExecutionProvider" in available:
        return [
            ("CUDAExecutionProvider", cuda_provider_options(mem_limit_mb=mem_limit_mb, device_id=device_id)),
            "CPUExecutionProvider",
        ]
    return ["CPUExecutionProvider"]


def safe_session_options(
    *,
    max_threads: int = DEFAULT_MAX_CPU_THREADS,
    log_severity_level: Optional[int] = None,
    enable_all_opt: bool = True,
):
    """Return an ort.SessionOptions tuned to avoid unbounded host RAM retention and CPU starvation."""
    import onnxruntime as ort

    so = ort.SessionOptions()
    so.enable_mem_pattern = True
    so.enable_cpu_mem_arena = False
    cpu_count = os.cpu_count() or 4
    so.intra_op_num_threads = max(1, min(int(max_threads), cpu_count))
    so.inter_op_num_threads = 1
    if enable_all_opt:
        so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    if log_severity_level is not None:
        so.log_severity_level = int(log_severity_level)
    return so


def create_inference_session(
    model_or_bytes,
    *,
    mem_limit_mb: int = DEFAULT_GPU_MEM_LIMIT_MB,
    providers: Optional[Sequence[Any]] = None,
    log_severity_level: Optional[int] = None,
):
    """Create an ort.InferenceSession with WDDM-safe CUDA options and automatic CPU fallback."""
    import onnxruntime as ort

    so = safe_session_options(log_severity_level=log_severity_level)
    chosen = list(providers) if providers is not None else safe_onnx_providers(mem_limit_mb=mem_limit_mb)
    try:
        return ort.InferenceSession(model_or_bytes, sess_options=so, providers=chosen)
    except Exception:
        if chosen == ["CPUExecutionProvider"]:
            raise
        return ort.InferenceSession(model_or_bytes, sess_options=so, providers=["CPUExecutionProvider"])
```

**Step 4: Wire `onnx_providers` into all ONNX model loaders**
1. `the app/body_detector.py`:
   - `default_providers()` delegates to `onnx_providers.safe_onnx_providers(mem_limit_mb=1024)`.
   - `_session(path, providers)` uses `safe_session_options()`.
2. `the app/mobile_api/engines.py:37-49` (`load_face_analyzer`):
   - Replace `providers=["CUDAExecutionProvider", "CPUExecutionProvider"]` with `providers=safe_onnx_providers(mem_limit_mb=1024)`.
3. `the app/face_embedder_v2.py`:
   - Add `GPU_MAX_BATCH = 16` (keep `MAX_BATCH = 64` for contract/API compatibility, chunk internal CUDA forward passes at `GPU_MAX_BATCH = 16` so peak VRAM is cut 4×!).
   - In `GlintR100Embedder.__init__` / `_ensure_session`: when `providers is None`, use `safe_onnx_providers(mem_limit_mb=768)` and `create_inference_session(..., log_severity_level=3)`. (When explicit `providers` are passed by CPU tests, preserve them!)
4. `the app/anime_detector.py:123-137`: Use `create_inference_session(model_path, mem_limit_mb=768)`.
5. `the app/character_embedder.py:141-155`: Use `create_inference_session(model_path, mem_limit_mb=768)`.
6. `the app/sensitive_detection.py:67-78` & `the app/body_embeddings.py:45-56`: Use `safe_session_options()` with `default_providers()` (already inherits 1024 MiB WDDM-safe options when `providers is None`).
7. `the app/outlines.py:213-260`, `the app/mask_utils.py:17-40`, `the app/face_masking.py:58-63,104`, `the app/face_restore.py:71-76`, and `WD14Tagger` in `the app/lora_dataset.py`:
   - Default `providers` (when caller passed `None`) to `safe_onnx_providers(mem_limit_mb=1024)` (use `1536` for `FaceRestorer` since GPEN-1024 / CodeFormer need slightly more headroom) and `safe_session_options()`.

**Step 5: Run tests to verify pass**
```powershell
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" -m unittest test_onnx_providers -v
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_face_embedder_v2.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_body_embeddings.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_mobile_sensitive.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_anime_detector.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_character_embedder.py"
```
Expected: All pass.

---

## Task 1.2: Strict Single-Profile GPU Lease, Idle Auto-Eviction & Duplicate Method Cleanup

**Files:**
- Modify: `the app/mobile_api/engines.py` (lines 52-448)
- Modify: `the app/mobile_api/scan_worker.py` (lines 103-333, 335-410)
- Modify: `the app/pose_semantics.py` (line 27: `DEFAULT_IDLE_TIMEOUT_S = 60.0`)
- Test: Create `the app/test_gpu_lifecycle.py`

**Exact Bugs Being Fixed:**
1. `InsightEngines` currently defines `compute_pose_semantics` **twice** (`engines.py:260-263` AND `engines.py:320-323`). Delete the duplicate at lines 260-263.
2. Calling `compute_pose_semantics` spawns PyTorch Florence-2 (`venv_ai`) **without closing `_scan_worker` (ONNX CUDA)** first.
3. Calling `analyze` / `compute_sensitive` / `compute_face_embeddings_v2` / `compute_outlines` / `targeted_analyze` starts `_scan_worker` **without unloading `pose_semantics` (`venv_ai`)** first.
4. `ScanWorker` has **no idle timer** — once a scan finishes, it holds 3–5 GB VRAM forever until a Studio job runs.
5. `ScanWorker` never calls `gc.collect()` during long 20k+ runs.

**Step 1: Write failing tests in `the app/test_gpu_lifecycle.py`**
Cover:
- `test_pose_semantics_unloads_scan_worker_before_running`: With a mock `_scan_worker`, calling `engines.compute_pose_semantics(...)` calls `scan_worker.close()` BEFORE `pose_semantics.compute_pose_semantics(...)`.
- `test_scan_analyze_unloads_pose_semantics_before_running`: With a running `pose_semantics` mock, calling `engines.analyze(...)` calls `pose_semantics.unload_worker()` BEFORE `scan_worker.analyze(...)`.
- `test_scan_worker_idle_timeout_unloads_process`: Instantiate `ScanWorker(..., idle_timeout_s=0.15)` with a dummy subprocess; after one request completes and 0.35s elapses, `worker.loaded` becomes `False`.
- `test_scan_worker_active_request_cancels_idle_timer`: Rapid requests keep the worker alive until idle.

**Step 2: Implement the changes**
1. In `the app/mobile_api/engines.py`:
   - Remove the duplicate `compute_pose_semantics` at lines 260-263.
   - Add helper `_unload_pose_semantics_locked(self)` (safely calls `sys.modules["pose_semantics"].unload_worker()` if loaded) and `_unload_scan_worker_locked(self)` (closes `self._scan_worker` and sets `self._scan_worker = None`).
   - In `_get_scan_worker(self)`: call `self._unload_pose_semantics_locked()` before spawning a fresh `ScanWorker` (or whenever returning a worker for scan/sensitive/glint/outlines/anime_face).
   - In `compute_pose_semantics(self, crops)`: under `self._lock`, call `self._unload_scan_worker_locked()`, plus clear in-process ONNX references if `not self._isolate_scans`, then call `pose_semantics.compute_pose_semantics(crops)`.
   - In `targeted_analyze`, `compute_equipment`, `compute_garments`: also call `self._unload_pose_semantics_locked()` before loading ONNX models.
2. In `the app/mobile_api/scan_worker.py`:
   - Add `idle_timeout_s: float = 60.0` parameter to `ScanWorker.__init__` (pass `idle_timeout_s=0` to disable in unit tests if needed).
   - Add `_cancel_idle_timer_locked()` and `_arm_idle_timer_locked()` (using `threading.Timer(self.idle_timeout_s, self.close)` with `daemon=True`), matching `PoseSemanticsWorker`'s tested timer pattern.
   - Cancel timer at the start of every worker call (`analyze`, `pose_faces`, `outlines`, `anime_face`, `sensitive`, `face_embeddings_v2`), arm timer in `finally` when the process is still alive, and cancel timer in `close()`.
   - In `scan_worker.main()`: track `processed = 0`; every 250 requests call `gc.collect()`, and explicitly `del image, request, response` at the end of every loop iteration.
3. In `the app/pose_semantics.py`:
   - Lower `DEFAULT_IDLE_TIMEOUT_S` from `120.0` to `60.0`.

**Step 3: Run tests**
```powershell
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" -m unittest test_gpu_lifecycle test_pose_semantics -v
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_mobile_scan_worker.py"
```
Expected: All pass.

---

## Task 1.3: Replace 27 MB Base64-JSON Raw Pixel Pipe with Zero-Base64 File IPC & Remove Unused `sklearn` Import

**Files:**
- Modify: `the app/mobile_api/scan_worker.py` (lines 136-275, 347-409)
- Modify: `the app/mobile_api/__main__.py` (line 18)
- Test: Extend `the app/test_gpu_lifecycle.py`

**Exact Problem:**
In `scan_worker.py:139-141`, every `analyze`, `pose_faces`, `outlines`, `anime_face`, and `sensitive` call runs `base64.b64encode(img)` into a single ~27 MB JSON string over stdin pipe, creating 3–4 full copies of every 2560px image in RAM. Meanwhile `media_decode.py:121-132` already uses a private `tempfile.TemporaryDirectory` with raw binary `pixels` files cleanly removed in `finally`.

**Step 1: Add failing test to `the app/test_gpu_lifecycle.py`**
- `test_scan_worker_ipc_accepts_pixels_path_and_cleans_up_temp_dir`: verifies `ScanWorker.analyze()` sends `pixels_path` (not inline `pixels` Base64), child worker reads `np.fromfile(pixels_path, np.uint8).reshape(shape)`, and the temp file is deleted immediately after the call (even on error).
- `test_scan_worker_backward_compat_accepts_inline_pixels`: verifies `scan_worker.main()` still accepts legacy `pixels` Base64 messages so existing tests/IPC never break.

**Step 2: Implement**
1. In `the app/mobile_api/scan_worker.py`:
   - Add context manager `_staged_pixels(img)`:
     ```python
     @contextmanager
     def _staged_pixels(img: np.ndarray):
         arr = np.ascontiguousarray(img, dtype=np.uint8)
         with tempfile.TemporaryDirectory(prefix="ag-scan-px-") as tmpdir:
             path = Path(tmpdir) / "pixels.bin"
             arr.tofile(path)
             yield str(path), list(arr.shape)
     ```
   - Update `ScanWorker.analyze`, `pose_faces`, `outlines`, `anime_face`, `sensitive` to use `with _staged_pixels(img) as (pixels_path, shape):` and send `{'shape': shape, 'pixels_path': pixels_path, ...}` (a tiny ~200-byte JSON message over the pipe!).
   - In `scan_worker.main()`:
     ```python
     if 'pixels_path' in request:
         p = Path(request['pixels_path'])
         if p.stat().st_size != math.prod(shape):
             raise ValueError('Invalid pixel buffer size')
         image = np.fromfile(p, dtype=np.uint8).reshape(shape)
     else:
         image = np.frombuffer(base64.b64decode(request['pixels'], validate=True), np.uint8).reshape(shape)
     ```
2. In `the app/mobile_api/__main__.py:14-18`:
   - Remove the unused `import sklearn.cluster` (keep `import scipy.optimize`, which `person_linking.py` uses; note in comment that `person_linking.py` removed sklearn on 2026-11-11).

**Step 3: Run tests**
```powershell
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" -m unittest test_gpu_lifecycle -v
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_mobile_scan_worker.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_grouping_core.py"
```
Expected: All pass.

---

## Task 1.4: Windows Job Objects (`process_guard.py`) + Direct `nvml.dll` Telemetry (Kill the `nvidia-smi.exe` Storm)

**Files:**
- Create: `the app/mobile_api/process_guard.py`
- Modify: `the app/mobile_api/scan_worker.py` (attach child process to Job Object)
- Modify: `the app/mobile_api/media_decode.py` (attach child process to Job Object)
- Modify: `the app/pose_semantics.py` (attach child process to Job Object)
- Modify: `the app/resource_monitor.py` (lines 97-140, 254, 297-355)
- Modify: `the app/mobile_api/app.py` (wire `ctx.probe.resources = ctx.resources`)
- Modify: `the app/mobile_api/engines.py` (`CapabilityProbe.gpu()` reuses `self.resources` snapshot when attached, avoiding duplicate `nvidia-smi.exe` calls!)
- Test: Extend `the app/test_gpu_lifecycle.py` and `the app/test_resource_monitor.py`

**Step 1: Write failing tests**
1. In `the app/test_gpu_lifecycle.py`:
   - `test_process_guard_assign_handles_real_subprocess_without_error`: spawns `[sys.executable, "-c", "import time; time.sleep(5)"]`, calls `process_guard.attach_child(proc)`, terminates proc cleanly.
2. In `the app/test_resource_monitor.py`:
   - `test_sample_gpus_prefers_nvml_without_spawning_nvidia_smi`: mocks `_sample_gpus_nvml` returning 1 GPU, asserts `runner` (`subprocess.run`) is called **0 times**!
   - `test_sample_gpus_falls_back_to_nvidia_smi_when_nvml_unavailable`: mocks `_sample_gpus_nvml` returning `None`, asserts existing `nvidia-smi` fallback still works identically.
   - `test_default_poll_interval_is_at_least_15_seconds`: asserts `ResourceMonitor().interval >= 15.0`.
   - `test_thermal_safety_alert_logged_at_90c`: verifies `alerts` includes a high-temperature warning when `temperature_c >= 90`.

**Step 2: Implement `the app/mobile_api/process_guard.py`**
```python
"""Windows Job Object guard so child GPU/media workers die automatically if the API exits or crashes."""

from __future__ import annotations

import logging
import os
import threading

log = logging.getLogger("mobile_api")

_lock = threading.Lock()
_job_handle = None
_init_failed = False


def _ensure_job_object():
    global _job_handle, _init_failed
    if os.name != "nt" or _init_failed:
        return None
    if _job_handle is not None:
        return _job_handle
    with _lock:
        if _job_handle is not None or _init_failed:
            return _job_handle
        try:
            import ctypes
            from ctypes import wintypes

            kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
            JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x2000
            JobObjectExtendedLimitInformation = 9

            class IO_COUNTERS(ctypes.Structure):
                _fields_ = [
                    ("ReadOperationCount", ctypes.c_uint64),
                    ("WriteOperationCount", ctypes.c_uint64),
                    ("OtherOperationCount", ctypes.c_uint64),
                    ("ReadTransferCount", ctypes.c_uint64),
                    ("WriteTransferCount", ctypes.c_uint64),
                    ("OtherTransferCount", ctypes.c_uint64),
                ]

            class JOBOBJECT_BASIC_LIMIT_INFORMATION(ctypes.Structure):
                _fields_ = [
                    ("PerProcessUserTimeLimit", ctypes.c_int64),
                    ("PerJobUserTimeLimit", ctypes.c_int64),
                    ("LimitFlags", wintypes.DWORD),
                    ("MinimumWorkingSetSize", ctypes.c_size_t),
                    ("MaximumWorkingSetSize", ctypes.c_size_t),
                    ("ActiveProcessLimit", wintypes.DWORD),
                    ("Affinity", ctypes.c_size_t),
                    ("PriorityClass", wintypes.DWORD),
                    ("SchedulingClass", wintypes.DWORD),
                ]

            class JOBOBJECT_EXTENDED_LIMIT_INFORMATION(ctypes.Structure):
                _fields_ = [
                    ("BasicLimitInformation", JOBOBJECT_BASIC_LIMIT_INFORMATION),
                    ("IoInfo", IO_COUNTERS),
                    ("ProcessMemoryLimit", ctypes.c_size_t),
                    ("JobMemoryLimit", ctypes.c_size_t),
                    ("PeakProcessMemoryUsed", ctypes.c_size_t),
                    ("PeakJobMemoryUsed", ctypes.c_size_t),
                ]

            kernel32.CreateJobObjectW.restype = wintypes.HANDLE
            kernel32.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
            handle = kernel32.CreateJobObjectW(None, None)
            if not handle:
                _init_failed = True
                return None

            info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            ok = kernel32.SetInformationJobObject(
                handle,
                JobObjectExtendedLimitInformation,
                ctypes.byref(info),
                ctypes.sizeof(info),
            )
            if not ok:
                kernel32.CloseHandle(handle)
                _init_failed = True
                return None
            _job_handle = handle
            return _job_handle
        except Exception:
            log.debug("Could not initialize Windows Job Object", exc_info=True)
            _init_failed = True
            return None


def attach_child(proc) -> bool:
    """Bind a subprocess.Popen child to the kill-on-close Job Object. Safe no-op on failure or non-Windows."""
    if os.name != "nt" or proc is None:
        return False
    job = _ensure_job_object()
    if not job:
        return False
    try:
        import ctypes
        from ctypes import wintypes

        handle = getattr(proc, "_handle", None)
        if not handle:
            return False
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
        kernel32.AssignProcessToJobObject.restype = wintypes.BOOL
        return bool(kernel32.AssignProcessToJobObject(job, int(handle)))
    except Exception:
        log.debug("Could not attach pid=%s to Job Object", getattr(proc, "pid", "?"), exc_info=True)
        return False
```

**Step 3: Implement direct `nvml.dll` fast path in `the app/resource_monitor.py`**
- Add `_NvmlClient` singleton (lazy `ctypes.CDLL(r"C:\Windows\System32\nvml.dll")` or `ctypes.CDLL("nvml.dll")`, calling `nvmlInit_v2`, `nvmlDeviceGetCount_v2`, `nvmlDeviceGetHandleByIndex_v2`, `nvmlDeviceGetName`, `nvmlDeviceGetUUID`, `nvmlDeviceGetMemoryInfo`, `nvmlDeviceGetUtilizationRates`, `nvmlDeviceGetTemperature(handle, 0)`). Never spawns a child process!
- In `sample_gpus(pids, runner=subprocess.run)`:
  - When `runner is subprocess.run` (production path, so unit tests injecting a mock `runner` continue to test the CLI parser identically!), try `_sample_gpus_nvml()` first. Only fall back to `nvidia-smi.exe` if NVML returns `None`.
- Change `ResourceMonitor.__init__` default `interval=15.0` (was `5.0`).
- Add GPU thermal alert (`temperature_c >= 90`) in `ResourceMonitor.snapshot()`.
- Wire `ctx.probe.resources = ctx.resources` in `the app/mobile_api/app.py`, and in `CapabilityProbe.gpu()` (`engines.py:488-504`), if `getattr(self, "resources", None) is not None`, read the cached GPU info from `self.resources._snapshot` (or `self.resources.snapshot()`) instead of spawning a separate `nvidia-smi.exe`!
- **Important:** Do NOT alter `ResourceMonitor.admission_reasons()` behavior when `limits.enabled is False` (keeps `test_resource_monitor.py` 100% green).

**Step 4: Run tests**
```powershell
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" -m unittest test_resource_monitor test_gpu_lifecycle -v
```
Expected: All pass.

---

# Phase 2 — PC Unified Job Queueing & Uniform Memory-Pressure Handling

## Task 2.1: Unified FIFO `GpuCoordinator` + Queueable `VideoJobs`

**Files:**
- Create: `the app/mobile_api/gpu_coordinator.py`
- Modify: `the app/mobile_api/app.py` (instantiate `ctx.gpu_coordinator = GpuCoordinator()`)
- Modify: `the app/mobile_api/video_jobs.py` (lines 35-152, 327-366)
- Modify: `the app/mobile_api/studio_jobs.py` (lines 387-426)
- Modify: `the app/mobile_api/routes_analyze.py` (add `MemoryError` → `_out_of_memory()` to `/v1/analyze/sensitive`, `/v1/analyze/outlines`, `/v1/analyze/garments`, `/v1/analyze/equipment`, `/v1/analyze/targeted`)
- Modify: `the app/test_mobile_video.py:364-388` (update `test_pause_resume_and_gpu_exclusion` for queued video acceptance)
- Test: Create `the app/test_unified_queue_pc.py`

**Exact Behavior Required:**
1. **`GpuCoordinator` (`the app/mobile_api/gpu_coordinator.py`):**
   - Lightweight thread-safe FIFO ticket queue (`enqueue(job_id) -> int`, `cancel(job_id)`, `position(job_id) -> int`, `is_head(job_id) -> bool`, `acquire_head(job_id) -> bool`, `release(job_id)`).
   - Shared by BOTH `VideoJobs` and `StudioJobs` so if the user submits `[Video 1, Reface 1, Video 2, LoRA 1]`, they execute strictly in submission order without starving either queue and without ever running two GPU jobs simultaneously!
2. **`VideoJobs` Queueing (`the app/mobile_api/video_jobs.py`):**
   - Remove the `self.ctx.gpu.require_free()` rejection in `VideoJobs.create()` (line 102) and `VideoJobs.control(..., resume=True)` (line 335).
   - Keep `self.threads[job_id]` populated whenever a video job actually starts running (so existing `test_mobile_video.py` calls like `self.ctx.video_jobs.threads[job_id].join(5)` keep working!).
   - Run a single lightweight dispatcher thread (`self._dispatch`) waking on `self.wake` (just like `StudioJobs._work()`) that updates `queue_position` on all `"queued"` video jobs, checks `ctx.gpu_coordinator.acquire_head(job_id)` + `ctx.gpu.dashboard_busy() is None` + `not ctx.gpu.resource_check()`, and then spawns the job's `_run` thread (releasing `ctx.gpu_coordinator.release(job_id)` in `_run`'s `finally` block and waking both `VideoJobs` and `StudioJobs`!).
   - Update `VideoJobs.busy()` to return `Busy(running_job)` if a video job is `"running"` or `"queued"` (preferring `"running"` first).
   - Update `VideoJobs.control(..., resume=False)`: if a job is `"queued"` (not yet started), immediately transition to `"paused"` and cancel its coordinator ticket; if `"running"`, set `job["_stop"]` as before.
3. **`StudioJobs` Integration (`the app/mobile_api/studio_jobs.py`):**
   - On `create()` and `control(..., resume=True)`: register ticket in `ctx.gpu_coordinator`.
   - In `_work()`: use `ctx.gpu_coordinator.acquire_head(job["job_id"])` instead of ad-hoc `if self.ctx.video_jobs.busy(): continue`, and `finally: ctx.gpu_coordinator.release(job["job_id"]); ctx.video_jobs.wake.set()`.
   - Also keep `queue_position` accurate across the combined queue via `ctx.gpu_coordinator.position(job_id)`.
4. **Uniform `MemoryError` Handling (`the app/mobile_api/routes_analyze.py`):**
   - Add `except MemoryError as error: raise _out_of_memory() from error` to `analyze_outlines`, `analyze_sensitive`, `analyze_garments`, `analyze_equipment`, and `analyze_targeted` (matching `analyze_image`, `analyze_face_embeddings_v2`, and `analyze_pose_semantics`).

**Step 1: Write failing tests in `the app/test_unified_queue_pc.py`**
- `test_multiple_video_jobs_queue_and_run_sequentially`: submits 2 video jobs while video 1 is gated in `analyze`; asserts video 2 returns `201` with `status == "queued"` (not `503`), waits until video 1 finishes, then asserts video 2 automatically runs and completes without overlapping!
- `test_video_and_studio_jobs_interleave_in_strict_fifo_order`: submits `[Video 1, Studio 1, Video 2]`; verifies execution log is strictly `['video1', 'studio1', 'video2']` with zero concurrency overlap.
- `test_pausing_queued_video_removes_it_from_queue_and_lets_next_run`: verifies pausing queued item lets the next item run immediately.
- `test_all_analyze_routes_map_memory_error_to_503_resource_pressure`: triggers `MemoryError` on `/v1/analyze/sensitive`, `/v1/analyze/outlines`, `/v1/analyze/targeted` and verifies HTTP `503` + `code == "resource_pressure"` + `Retry-After`.

**Step 2: Implement and update `test_mobile_video.py:364-388`**
- Update `test_pause_resume_and_gpu_exclusion` in `test_mobile_video.py` so the second video POST expects `201` + `status == "queued"` (and verify `/v1/analyze/image` still gets `503 gpu_busy` while a video job is active, preserving the GPU exclusion guarantee!).

**Step 3: Run full PC verification**
```powershell
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\mobile_api\contract\validate_contract.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" -m unittest test_unified_queue_pc test_gpu_lifecycle test_onnx_providers test_resource_monitor test_pose_semantics -v
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_mobile_video.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_mobile_studio.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_mobile_api_contract.py"
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_mobile_stateless.py"
```
Expected: All pass, 0 contract regressions.

---

# Phase 3 — Mobile Unified Sequential Task Queue (`PcTaskQueue`)

## Task 3.1: Build `PcTaskQueue` Domain Orchestrator (Zero Schema Bump)

**Files:**
- Create: `mobile/lib/domain/queue/pc_task_queue.dart`
- Modify: `mobile/lib/domain/scan/glint_backfill.dart` (ensure `503 gpu_busy` / `resource_pressure` surfaces a typed retryable status or `wasBusy` flag cleanly without marking faces unavailable)
- Modify: `mobile/lib/domain/sensitive/embedding_backfill.dart` (same for `runFullUpgrade()` — when hitting `gpu_busy` / `resource_pressure`, return gracefully with `wasGpuBusy` / retryable signal so `PcTaskQueue` waits and resumes automatically!)
- Modify: `mobile/lib/domain/pose/pose_semantics_backfill.dart` (same for `run()`)
- Modify: `mobile/lib/library_providers.dart` (register `pcTaskQueueKeepAliveProvider`, `pcTaskQueueProvider`, `pcTaskQueueStateProvider`)
- Modify: `mobile/lib/ui/activity/activity_state_provider.dart` (surface queued tasks alongside active task in `ActivityState`)
- Test: Create `mobile/test/domain/pc_task_queue_test.dart`

**Design Specification for `PcTaskQueue`:**

```dart
enum PcTaskKind {
  scan,
  faceUpgrade,
  bodyUpgrade,
  poseSemantics,
  magicOrganize,
}

enum PcTaskStatus {
  queued,
  running,
  waitingForPc,
  paused,
  completed,
  failed,
  cancelled,
}

class PcQueuedTask {
  const PcQueuedTask({
    required this.id,
    required this.kind,
    required this.status,
    required this.enqueuedAt,
    this.startedAt,
    this.finishedAt,
    this.error,
    this.enumerateScan = true,
    this.retrySkipped = false,
  });
  // JSON serialize/deserialize for persistence in settings['pc.task_queue.v1']
}

class PcTaskQueueState {
  const PcTaskQueueState({
    this.current,
    this.queued = const [],
    this.history = const [],
    this.pausedByUser = false,
    this.waitingReason,
  });

  final PcQueuedTask? current;
  final List<PcQueuedTask> queued; // strictly ordered FIFO
  final List<PcQueuedTask> history; // last 10 finished tasks
  final bool pausedByUser;
  final String? waitingReason; // e.g. "Waiting for PC Studio job…" or "Waiting for PC to reconnect…"

  bool get isRunning => current != null;
  int get queuedCount => queued.length;

  /// Returns 1-based queue position if [kind] is queued (0 if currently running, null if absent).
  int? positionOf(PcTaskKind kind);
  bool containsKind(PcTaskKind kind);
}
```

**Core Queue Execution Rules (MUST all be implemented & unit-tested):**
1. **Enqueue (`Future<PcQueuedTask> enqueue(PcTaskKind kind, {bool enumerateScan = true, bool retrySkipped = false})`):**
   - If `kind` is already `current` or in `queued`: return the existing task (deduplication — never duplicate the same singleton task!).
   - Otherwise append a new `PcQueuedTask(status: PcTaskStatus.queued)` to `queued`, persist to `settings['pc.task_queue.v1']`, emit state, and trigger `_pump()`.
2. **Sequential Pump Loop (`_pump()`):**
   - Runs strictly one task at a time (`_pumping` re-entrancy guard).
   - Holds ONE `ScanKeepAlive` lease (`channelName: 'antigravity_pc_task_queue'`) for the entire drain so Android does NOT suspend the process during the gap between Task #1 finishing and Task #2 starting!
   - **Pre-flight & Studio/Busy Wait:** Before executing the head task, checks `isPcAvailable()` / `isPcBusy()`:
     - If PC has an active Studio/Video job (`ServerBusy` / `activeStudioJobs > 0`), sets `waitingReason = 'Waiting for PC GPU job to finish…'`, sets current task status to `waitingForPc`, and polls/waits (using injectable `delay`, default 5s, waking immediately on `notifyPcStatusChanged()`) until PC becomes `ServerReady` (or user pauses/cancels). **Never fails or drops the queue!**
     - If PC is offline (`ServerOffline`), waits with capped backoff (up to 5 minutes) or pauses queue cleanly with `waitingReason = 'Waiting for PC…'`; auto-resumes when `notifyPcStatusChanged()` reports `ServerReady`.
   - **Mid-task `503 gpu_busy` / `resource_pressure` Handling:**
     - If a running task (`scan`, `faceUpgrade`, `bodyUpgrade`, `poseSemantics`) exits early because PC returned `gpu_busy` or `resource_pressure` (e.g., user just submitted a Studio Reface job while a Backfill was running!):
       - **Do NOT mark the task failed!**
       - Re-insert it at the **front** of the queue (`status: waitingForPc`), wait until PC is free again, and automatically resume right where it left off (since all 4 runners are already idempotent/resumable from SQLite!).
   - **Task Runners (injected callbacks for clean unit testing):**
     - `scan` → `scanEngine.start(enumerate: task.enumerateScan)` (and await `scanEngine.settled` / stream completion!)
     - `faceUpgrade` → if `task.retrySkipped`, call `glint.resetSkipped()` first; then `await glint.run()`
     - `bodyUpgrade` → if `task.retrySkipped`, call `body.resetSkipped()` first; then `await body.runFullUpgrade()`
     - `poseSemantics` → if `task.retrySkipped`, call `pose.resetSkipped()` first; then `await pose.run()`
     - `magicOrganize` → `await magicOrganize.run(onProgress: ...)`
   - **User Pause vs Cancel:**
     - `pauseCurrent()` pauses the currently running runner (`scan.pause()` / `glint.pause()` / `body.pause()` / `pose.pause()`) AND sets `pausedByUser = true` so the queue does **not** jump to Task #2 while the user explicitly paused!
     - `resumeQueue()` clears `pausedByUser` and calls `_pump()`.
     - `removeQueued(String taskId)` removes a waiting task from `queued` and persists.
     - `moveUp(String taskId)` swaps a waiting task one slot earlier in `queued` and persists.
     - `clearQueued()` cancels all waiting tasks (without killing the currently running one).
   - **Error Isolation:**
     - If a task throws a non-retryable, non-offline error (e.g., `model_missing` for Florence-2), record it in `history` with `status: failed` + `error`, and **automatically continue to the next queued task**!
   - **Persistence & Restore (`restore()`):**
     - Loads `settings['pc.task_queue.v1']` on startup. Any tasks persisted as `queued`/`running` from a killed app session are restored as `queued` with `pausedByUser = true` so the user sees them in Control Center and taps Resume (never unexpectedly hammers the PC on cold app launch!).

**Step 1: Write failing unit tests (`mobile/test/domain/pc_task_queue_test.dart`)**
Minimum 12 tests:
1. Enqueuing `[scan, faceUpgrade, bodyUpgrade, poseSemantics, magicOrganize]` executes them strictly one-by-one in FIFO order with zero overlap.
2. Deduplication: enqueuing `faceUpgrade` twice while running/queued keeps only 1 entry and returns same task ID.
3. `removeQueued` removes a pending task without affecting the running task.
4. `moveUp` reorders pending tasks and executes in the new order.
5. `pauseCurrent` pauses the active runner and stops the queue from starting the next task until `resumeQueue()`.
6. `ServerBusy` (Studio job active on PC): queue transitions to `waitingForPc` instead of failing, then auto-starts the moment `notifyPcStatusChanged()` reports ready.
7. Mid-task `gpu_busy` preemption: if `faceUpgrade` yields due to `gpu_busy`, it stays at the head of the queue, waits for PC ready, and automatically resumes to completion.
8. Non-offline error isolation: if `poseSemantics` throws `model_missing`, it records `failed` in history and automatically continues to `magicOrganize`.
9. Persistence across restart: queued items persist to `settings['pc.task_queue.v1']` and restore paused on a fresh `PcTaskQueue` instance.
10. `retrySkipped: true` passes through to `faceUpgrade`/`bodyUpgrade`/`poseSemantics` runner.
11. Keep-alive lease starts once at queue start and stops only after the last queued task finishes (no drop between tasks).
12. `clearQueued` clears waiting items while letting the active task finish.

**Step 2: Implement `PcTaskQueue` + backfill `gpu_busy` return semantics + Riverpod wiring**
- Wire `pcTaskQueueProvider` in `mobile/lib/library_providers.dart`, listening to `serverStatusProvider` (calling `queue.notifyPcStatusChanged()`) and overriding `pcTaskQueueKeepAliveProvider` with `NoKeepAlive()` in `mobile/test/support/fakes.dart` (so widget tests never leak foreground service timers, matching `glintKeepAliveProvider` / `poseSemanticsKeepAliveProvider`).
- Update `mobile/lib/ui/activity/activity_state_provider.dart`:
  - Include queued count from `pcTaskQueueStateProvider` so `ActivityMultiple` / `ActivityPill` shows e.g. `"Upgrading faces · +2 queued"` (and shows `"Waiting for PC…"` when `waitingReason != null`).

**Step 3: Run Flutter tests**
```powershell
cd D:\AndroidScan\gallary\mobile
flutter test --no-pub test/domain/pc_task_queue_test.dart test/domain/glint_backfill_test.dart test/domain/embedding_backfill_test.dart test/domain/pose_semantics_backfill_test.dart test/ui/activity_pill_test.dart
```
Expected: All pass.

---

# Phase 4 — Mobile UI Queue Controls, Localization & Final Verification

## Task 4.1: Unlock Action Buttons to Enqueue & Add "Up Next (Queue)" Section to Control Center

**Files:**
- Modify: `mobile/lib/features/settings/sections/ai_upgrades_section.dart`
- Modify: `mobile/lib/ui/chrome/control_center_sheet.dart`
- Modify: `mobile/lib/features/review/magic_organize_flow.dart`
- Modify: `mobile/lib/features/people/people_screen.dart` (Magic Organize button routes through `enqueueOrRunMagicOrganize`)
- Modify: `mobile/lib/features/review/review_screen.dart` & `quick_review_screen.dart` (Magic Wand routes through queue when busy)
- Modify: `mobile/lib/ui/activity/activity_presentation.dart` (labels for queued/waiting states)
- Modify: `mobile/lib/l10n/app_en.arb` + regenerate `app_localizations*.dart` via `flutter gen-l10n`
- Test: Create `mobile/test/features/queue_ui_test.dart`, update `mobile/test/features/scan_and_settings_test.dart` and `mobile/test/ui/control_center_sheet_test.dart`

**Exact UI Changes:**
1. **`AiUpgradesSection` (`mobile/lib/features/settings/sections/ai_upgrades_section.dart`):**
   - Watch `pcTaskQueueStateProvider`.
   - `serverReachable = serverStatus is ServerReady || serverStatus is ServerBusy` (only disable when PC is actually offline/unpaired or model is missing!).
   - Button states for each of the 3 cards (`_GlintUpgradeCard`, `_BodyFingerprintUpgradeCard`, `_PoseSemanticsUpgradeCard`):
     - If this card's worker is `running` → `OutlinedButton("Pause")` calling `pcTaskQueue.pauseCurrent()`.
     - Else if this card's `PcTaskKind` is already in `queueState.queued` at position `pos` → show `"Queued (#$pos)"` chip + `TextButton("Remove")` calling `pcTaskQueue.removeQueued(task.id)`.
     - Else if `pending > 0` and `serverReachable && hasModel`:
       - If ANY other task is running (`scanning || queueState.isRunning || serverStatus is ServerBusy`) → `FilledButton.tonal("Add to queue")` calling `pcTaskQueue.enqueue(kind)` + SnackBar `"Added to queue (#N)"`.
       - Otherwise → keep existing button label (`Start` / `Resume`) calling `pcTaskQueue.enqueue(kind)` (which starts immediately since the queue is idle!).
   - Also allow `"Retry skipped"` and `"Magic Organize now"` to enqueue when another task is running (instead of disabling when `scanning == true`).
2. **`ControlCenterSheet` (`mobile/lib/ui/chrome/control_center_sheet.dart`):**
   - `Scan now` button: if scan is not already running or queued, tapping calls `pcTaskQueue.enqueue(PcTaskKind.scan)` (label `"Queue scan"` when another task is active, `"Scan now"` when idle; disabled only if scan is already running/queued).
   - `Magic Organize` button: tapping calls `pcTaskQueue.enqueue(PcTaskKind.magicOrganize)` when busy (or `runMagicOrganize` via queue when idle), showing `"Queue Magic Organize"` when another task is active.
   - If `queueState.waitingReason != null`, display a compact status banner (e.g., `"Waiting for PC GPU job to finish…"`).
   - Add an **"Up next (N)"** section right below `Active work` whenever `queueState.queued.isNotEmpty`:
     - Each row (`Key('queue-item-${task.id}')`) shows `#position`, task title (`Scan photos`, `Upgrade face accuracy`, `Upgrade body fingerprints`, `Analyze body positions`, `Magic Organize`), a **Move up** `IconButton` (for index > 0), and a **Remove** `IconButton`.
     - If `queueState.pausedByUser` and queued/paused work exists, show a **"Resume queue"** button (`Key('control-center-resume-queue')`).
     - Header action **"Clear"** (`Key('control-center-clear-queue')`) to clear waiting items.
3. **Localization (`mobile/lib/l10n/app_en.arb`):**
   - Add English strings: `queueAdd`, `queuePositionChip(int position)`, `queueUpNext(int count)`, `queueRemove`, `queueMoveUp`, `queueClear`, `queueResume`, `queueAddedSnack(int position)`, `queueAlreadyQueuedSnack(int position)`, `queueScan`, `queueMagicOrganize`, `queueWaitingForPc`, `queueTaskScan`, `queueTaskFaceUpgrade`, `queueTaskBodyUpgrade`, `queueTaskPoseSemantics`, `queueTaskMagicOrganize`.
   - Run `flutter gen-l10n`.

**Step 1: Write failing widget tests (`mobile/test/features/queue_ui_test.dart`)**
- `test_ai_upgrades_allow_enqueuing_while_scan_is_active`: with active scan progress, verifies Face/Body/Pose upgrade buttons are ENABLED with `"Add to queue"` label, tapping enqueues them in order, and buttons switch to `"Queued (#1)"` / `"Queued (#2)"` with Remove action.
- `test_ai_upgrades_allow_enqueuing_while_pc_is_server_busy`: with `ServerBusy` (Studio job running), verifies upgrade buttons remain enabled and enqueue into `PcTaskQueue`.
- `test_control_center_displays_reorders_and_removes_queued_tasks`: verifies `"Up next"` list renders queued tasks, Move Up reorders them, Remove deletes one, and Clear empties the waiting queue.

**Step 2: Implement UI changes, regenerate `l10n`, and update any existing widget tests expecting disabled-during-scan behavior (`scan_and_settings_test.dart`, `control_center_sheet_test.dart`).**

**Step 3: Full Verification Gate**

Run ALL Python checks (from an empty temp dir with `PYTHONPATH="D:\AndroidScan\gallary\the app"`):
```powershell
$env:PYTHONPATH = "D:\AndroidScan\gallary\the app"
$py = "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe"
& $py -m py_compile "D:\AndroidScan\gallary\the app\onnx_providers.py" "D:\AndroidScan\gallary\the app\resource_monitor.py" "D:\AndroidScan\gallary\the app\pose_semantics.py" "D:\AndroidScan\gallary\the app\body_detector.py" "D:\AndroidScan\gallary\the app\face_embedder_v2.py" "D:\AndroidScan\gallary\the app\anime_detector.py" "D:\AndroidScan\gallary\the app\character_embedder.py" "D:\AndroidScan\gallary\the app\outlines.py" "D:\AndroidScan\gallary\the app\mask_utils.py" "D:\AndroidScan\gallary\the app\face_masking.py" "D:\AndroidScan\gallary\the app\face_restore.py" "D:\AndroidScan\gallary\the app\mobile_api\__main__.py" "D:\AndroidScan\gallary\the app\mobile_api\app.py" "D:\AndroidScan\gallary\the app\mobile_api\engines.py" "D:\AndroidScan\gallary\the app\mobile_api\scan_worker.py" "D:\AndroidScan\gallary\the app\mobile_api\media_decode.py" "D:\AndroidScan\gallary\the app\mobile_api\process_guard.py" "D:\AndroidScan\gallary\the app\mobile_api\gpu_coordinator.py" "D:\AndroidScan\gallary\the app\mobile_api\video_jobs.py" "D:\AndroidScan\gallary\the app\mobile_api\studio_jobs.py" "D:\AndroidScan\gallary\the app\mobile_api\routes_analyze.py"
& $py "D:\AndroidScan\gallary\the app\mobile_api\contract\validate_contract.py"
& $py -m unittest test_onnx_providers test_gpu_lifecycle test_resource_monitor test_unified_queue_pc test_pose_semantics -v
& $py "D:\AndroidScan\gallary\the app\test_mobile_api_contract.py"
& $py "D:\AndroidScan\gallary\the app\test_mobile_stateless.py"
& $py "D:\AndroidScan\gallary\the app\test_mobile_video.py"
& $py "D:\AndroidScan\gallary\the app\test_mobile_studio.py"
& $py "D:\AndroidScan\gallary\the app\test_mobile_scan_worker.py"
& $py "D:\AndroidScan\gallary\the app\test_face_embedder_v2.py"
& $py "D:\AndroidScan\gallary\the app\test_body_embeddings.py"
& $py "D:\AndroidScan\gallary\the app\test_mobile_sensitive.py"
```

Run ALL Flutter checks (from `D:\AndroidScan\gallary\mobile`):
```powershell
flutter gen-l10n
flutter analyze --no-pub
flutter test --no-pub -j 2 test/domain/pc_task_queue_test.dart test/features/queue_ui_test.dart test/domain/glint_backfill_test.dart test/domain/embedding_backfill_test.dart test/domain/pose_semantics_backfill_test.dart test/domain/magic_organize_test.dart test/features/scan_and_settings_test.dart test/ui/control_center_sheet_test.dart test/ui/activity_pill_test.dart test/features/people_test.dart test/features/review_test.dart
```
Expected: `flutter analyze --no-pub` → `No issues found!`, all suites **0 failed**.

---

## Live PC BSOD Diagnostic & Acceptance Checklist (For User After Implementation)

1. **Check the exact Windows BSOD stop code from the recent crashes (read-only PowerShell):**
   ```powershell
   Get-WinEvent -FilterHashtable @{LogName='System'; Id=1001; ProviderName='Microsoft-Windows-WER-SystemErrorReporting'} -MaxEvents 5 | Format-List TimeCreated, Message
   ```
   *(If the Stop Code is `0x00000116` `VIDEO_TDR_FAILURE` or `0x00000119` `VIDEO_SCHEDULER_INTERNAL_ERROR` or `0x0000001A` `MEMORY_MANAGEMENT` or `0x00000133` `DPC_WATCHDOG_VIOLATION`, Phase 1 directly targets all four! Also ensure NVIDIA Game Ready / Studio driver on the RTX 4050 laptop is up to date and Windows Virtual Memory / Pagefile is set to System Managed.)*
2. **Optional recommended `the app/resource_limits.json` on the 6 GB RTX 4050 PC** (can be enabled in PC Settings once desired):
   ```json
   {
     "enabled": true,
     "max_app_ram_mb": 0,
     "min_free_ram_mb": 1536,
     "min_free_vram_mb": 384,
     "min_free_disk_mb": 2048
   }
   ```
3. **Real-Device + Live-PC Acceptance:**
   - Restart Mobile API server on PC, rebuild & install APK on phone.
   - Queue **Face Upgrade + Body Upgrade + Body Positions + Magic Organize** in one go from the phone → verify Control Center shows active item + `"Up next"` queue and transitions automatically with VRAM dropping cleanly between ONNX (`scan_worker`) and PyTorch (`Florence-2`), with zero Windows freezes or reboots.
   - Submit a **Studio Reface** job mid-upgrade → verify the upgrade yields cleanly to `"Waiting for PC GPU job…"` and automatically resumes once Reface completes.
