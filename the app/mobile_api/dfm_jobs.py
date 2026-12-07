"""Stateless Mobile API adapters for DeepFaceLab faceset curation and model training."""

import math
import re
from typing import Any, Dict, Optional

import numpy as np

from .artifact_jobs import bounded
from .errors import ApiError, bad_request
from .schemas import decode_embedding

DFM_JOB_TYPES = frozenset(("build_dfm_faceset", "train_dfm"))

_MODEL_NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")


def _validate_embedding_param(value: Any, name: str) -> None:
    if not isinstance(value, str):
        raise bad_request(f"{name} must be a base64 float32 embedding.")
    try:
        vec = decode_embedding(value)
    except Exception:
        raise bad_request(f"{name} must be a valid 512-d float32 embedding.")
    norm = float(np.linalg.norm(vec))
    if not np.isfinite(vec).all() or not math.isfinite(norm) or norm < 1e-8:
        raise bad_request(f"{name} must be a finite non-zero embedding.")


def validate_dfm_job(body: Dict[str, Any], capabilities: Dict[str, Any]) -> None:
    """Validate build_dfm_faceset and train_dfm Studio job requests."""
    kind, params, inputs = body.get("type"), body.get("params"), body.get("inputs")
    if kind not in DFM_JOB_TYPES or not isinstance(params, dict) or not isinstance(inputs, dict):
        raise bad_request("A supported DFM job type, params and inputs are required.")

    if kind == "build_dfm_faceset":
        if set(inputs) != {"images"}:
            raise bad_request("build_dfm_faceset requires only the images input slot.")
        images = inputs.get("images")
        if not isinstance(images, list) or not 1 <= len(images) <= 128 or any(not isinstance(v, str) for v in images):
            raise bad_request("images must contain 1 to 128 blob references.")

        allowed_params = {"anchor_embedding", "anchor_embedding_v2", "label", "min_quality", "max_faces"}
        if set(params) - allowed_params:
            raise bad_request("An unsupported build_dfm_faceset option was supplied.")
        if "anchor_embedding" not in params:
            raise bad_request("anchor_embedding is required.")
        _validate_embedding_param(params["anchor_embedding"], "anchor_embedding")
        if params.get("anchor_embedding_v2") is not None:
            _validate_embedding_param(params["anchor_embedding_v2"], "anchor_embedding_v2")
        if "label" in params and (not isinstance(params["label"], str) or len(params["label"]) > 64):
            raise bad_request("label must be text of at most 64 characters.")
        bounded(params, "min_quality", 0.35, 0.0, 1.0)
        bounded(params, "max_faces", 96, 8, 128, integer=True)
        return

    # train_dfm
    if "faceset" not in inputs or set(inputs) - {"faceset", "target_video"}:
        raise bad_request("train_dfm requires faceset (and optional target_video for SAEHD).")
    if any(not isinstance(value, str) for value in inputs.values()):
        raise bad_request("train_dfm inputs must reference single blobs.")

    allowed_params = {"model_name", "architecture", "resolution", "target_iterations", "batch_size"}
    if set(params) - allowed_params:
        raise bad_request("An unsupported train_dfm option was supplied.")

    model_name = params.get("model_name")
    if not isinstance(model_name, str) or _MODEL_NAME_RE.fullmatch(model_name) is None:
        raise bad_request("model_name must be 1 to 64 letters, digits, underscores or hyphens.")

    architecture = params.get("architecture", "amp")
    if architecture not in ("amp", "saehd"):
        raise bad_request("architecture must be 'amp' or 'saehd'.")
    if architecture == "saehd" and "target_video" not in inputs:
        raise bad_request("SAEHD training requires a target_video input.")

    resolution = params.get("resolution", 192)
    if type(resolution) is not int or resolution not in (128, 192, 224):
        raise bad_request("resolution must be 128, 192 or 224.")

    bounded(params, "target_iterations", 50000, 1000, 300000, integer=True)
    bounded(params, "batch_size", 4, 2, 16, integer=True)

    if not capabilities.get("engines", {}).get("dfm_train", False):
        raise ApiError(409, "engine_unavailable", "DeepFaceLab training is unavailable on this PC.")


def run_dfm_job(job: Dict[str, Any], directory, report, stopped, ctx) -> Optional[Dict[str, Any]]:
    """Execute build_dfm_faceset or train_dfm inside a Studio job directory."""
    import dfm_trainer

    if hasattr(ctx.engines, "unload"):
        ctx.engines.unload()

    kind = job["type"]
    params = dict(job["params"])

    if kind == "build_dfm_faceset":
        inputs = sorted(directory.glob("input.images.*"))
        if not inputs:
            raise ValueError("No input images provided for DFM faceset.")
        anchor_v1 = decode_embedding(params["anchor_embedding"])
        anchor_v2 = (
            decode_embedding(params["anchor_embedding_v2"])
            if params.get("anchor_embedding_v2") is not None
            else None
        )
        result = dfm_trainer.build_dfm_faceset(
            inputs,
            directory / "dfm_faceset.zip",
            anchor_v1,
            anchor_embedding_v2=anchor_v2,
            min_quality=params.get("min_quality", 0.35),
            max_faces=params.get("max_faces", 96),
            report=report,
            stopped=stopped,
        )
        if result is None or stopped():
            return None
        return {
            "faces_kept": result["faces_kept"],
            "faces_rejected": result["faces_rejected"],
            "pose_buckets": result["pose_buckets"],
            "glint_filtered": result["glint_filtered"],
        }

    # train_dfm
    faceset_zip = directory / "input.faceset"
    target_video = directory / "input.target_video"
    output_dfm = directory / "model.dfm"
    result = dfm_trainer.run_dfm_training(
        faceset_zip,
        output_dfm,
        params,
        target_video_path=target_video if target_video.exists() else None,
        work_dir=directory / "dfl_work",
        report=report,
        stopped=stopped,
    )
    if result is None or stopped():
        return None
    meta = {
        "model_name": result["model_name"],
        "architecture": result["architecture"],
        "resolution": result["resolution"],
        "iterations": result["iterations"],
        "used_generic_dst": bool(result.get("used_generic_dst", False)),
        "generic_dst_count": int(result.get("generic_dst_count", 0)),
    }
    if result.get("warnings"):
        meta["warnings"] = list(result["warnings"])
    return meta
