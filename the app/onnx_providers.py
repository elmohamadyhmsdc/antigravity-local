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
    enable_all_opt: bool = True,
    enable_mem_pattern: Optional[bool] = None,
):
    """Create an ort.InferenceSession with WDDM-safe CUDA options and automatic CPU fallback."""
    import onnxruntime as ort

    so = safe_session_options(log_severity_level=log_severity_level, enable_all_opt=enable_all_opt)
    if enable_mem_pattern is not None:
        so.enable_mem_pattern = bool(enable_mem_pattern)
    chosen = list(providers) if providers is not None else safe_onnx_providers(mem_limit_mb=mem_limit_mb)
    try:
        return ort.InferenceSession(model_or_bytes, sess_options=so, providers=chosen)
    except Exception:
        if chosen == ["CPUExecutionProvider"]:
            raise
        return ort.InferenceSession(model_or_bytes, sess_options=so, providers=["CPUExecutionProvider"])
