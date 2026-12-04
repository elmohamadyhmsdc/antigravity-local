"""Embedding-only adapter over the existing Reface engines; no saved facesets."""

import shutil
import subprocess
import gc
from pathlib import Path

import cv2
import numpy as np

from .schemas import decode_embedding


def match_boxes(boxes, faces, minimum=0.35):
    """Match each selected preview box to one detection, refusing ambiguous/missing picks."""
    selected = []
    for box in boxes:
        x, y, w, h = (box[k] for k in ("x", "y", "w", "h"))
        scores = []
        for face in faces:
            x1, y1, x2, y2 = face.bbox[:4]
            intersection = max(0, min(x + w, x2) - max(x, x1)) * max(0, min(y + h, y2) - max(y, y1))
            union = w * h + (x2 - x1) * (y2 - y1) - intersection
            scores.append(float(intersection / union) if union > 0 else 0)
        if not scores or max(scores) < minimum:
            raise ValueError("A selected face was not found. Detect the target again.")
        if len(scores) > 1 and sorted(scores)[-1] - sorted(scores)[-2] < .05:
            raise ValueError("A selected face is ambiguous. Detect the target again.")
        index = int(np.argmax(scores))
        if index in selected:
            raise ValueError("Two selected boxes matched the same face. Detect the target again.")
        selected.append(index)
    return selected


def run_reface(job, directory, report, stopped):
    try:
        return _run_reface(job, directory, report, stopped)
    finally:
        # A paused video must release its ONNX sessions before the next queued job.
        engine = job.pop("_engine", None)
        if engine is not None and hasattr(engine, "unload"):
            try:
                engine.unload()
            except Exception:
                pass
        compositor = getattr(engine, "compositor", None)
        pool = getattr(compositor, "_pool", None)
        if pool is not None:
            pool.shutdown(wait=True)
        del pool, compositor, engine
        gc.collect()


def _resolve_dfm_path(directory: Path, params: dict, has_uploaded_dfm: bool, dfm: bool):
    if has_uploaded_dfm:
        return str(directory / "input.dfm")
    if dfm:
        from .engines import available_dfm_models
        dfm_path = next((m.path for m in available_dfm_models()
                         if m.name == params["dfm_model"]), None)
        if dfm_path is None:
            raise ValueError("The selected DFM model is no longer available.")
        return dfm_path
    return None


def _run_reface(job, directory, report, stopped):
    # Lazy imports: importing the API never loads a model or changes the GPU environment.
    from reface_engine import Faceset, FaceData
    from ffmpeg_utils import build_concat_command, mux_audio, _ffmpeg_exe

    from reface_video_io import validate_video
    params = dict(job["params"])
    if params.get("preview") and job["type"].startswith("reface_video"):
        start = params.get("start_time", 0)
        params["end_time"] = min(params.get("end_time") or start + 3, start + 3)
    faceset = Faceset("mobile")
    bundle = None
    bundle_path = directory / "input.identity_bundle"
    if bundle_path.exists():
        from identity_bundle import IdentityBundle
        bundle = IdentityBundle.from_json(bundle_path.read_text(encoding="utf-8"))
    elif "identity_bundle" in params:
        from identity_bundle import IdentityBundle
        bundle = IdentityBundle.from_dict(params["identity_bundle"])
    if bundle is not None:
        from reface import faceset_from_bundle
        faceset = faceset_from_bundle(bundle, name="mobile")
    else:
        for face in params.get("source_faces", []):
            pose = face.get("pose") or {}
            fd = FaceData("", decode_embedding(face["embedding"]),
                          tuple(pose.get(k, 0) or 0 for k in ("yaw", "pitch", "roll")), [], face["quality"])
            fd.generated = face.get("generated", False)
            faceset.add_face(fd)
    legacy = job["type"].endswith("_v2")
    unified = job["type"] in ("reface_image", "reface_video")
    use_v2_pipeline = unified and params.get("pipeline_version", "v1") == "v2"
    has_uploaded_dfm = unified and (directory / "input.dfm").exists()
    dfm = job["type"].endswith("_dfm") or (unified and ("dfm_model" in params or has_uploaded_dfm))
    if legacy:
        from reface_engine_v2 import RefaceEngineV2, EnhancementConfig, OcclusionConfig, VideoConfig
        engine = RefaceEngineV2(output_dir=str(directory / "render"),
                                enhancement_config=EnhancementConfig(enhancer_type="none" if params.get("restorer") == "none" else "opencv"),
                                occlusion_config=OcclusionConfig(enabled=params.get("use_occluder", True)),
                                video_config=VideoConfig(temporal_smoothing=False))
    elif use_v2_pipeline:
        from reface_video_v2_engine import RefaceVideoV2Engine
        dfm_path = _resolve_dfm_path(directory, params, has_uploaded_dfm, dfm)
        restorer_req = params.get("restorer", "auto")
        engine = RefaceVideoV2Engine(
            output_dir=str(directory / "render"),
            dfm_path=dfm_path,
            swapper=params.get("swapper", "auto"),
            restorer="none" if restorer_req in ("auto", "none") else restorer_req,
            restorer_weight=params.get("restorer_weight", 0.5),
            use_parser=params.get("use_parser", True),
            use_occluder=params.get("use_occluder", True),
            color_transfer=params.get("color_transfer", "mkl"),
            use_glint_tracking=params.get("use_glint_tracking", True),
            landmark_smoothing=params.get("landmark_smoothing", "zero_phase"),
            identity_boost=params.get("identity_boost", 0.0),
        )
    else:
        if unified:
            from reface import RefaceEngine as Engine
        else:
            from reface_engine_v3 import RefaceEngineV3 as Engine
        dfm_path = _resolve_dfm_path(directory, params, has_uploaded_dfm, dfm)
        engine = Engine(
            output_dir=str(directory / "render"), dfm_path=dfm_path,
            restorer=None if params.get("restorer", "auto") == "auto" else params["restorer"],
            restorer_weight=params.get("restorer_weight", 0.5),
            use_parser=params.get("use_parser", None if unified else True), use_occluder=params.get("use_occluder", True),
            realism_preset=params.get("realism_preset", "natural"),
            realism_overrides={"use_3d_geometry": params.get("use_3d_geometry", False)},
            swapper=params.get("swapper", "auto"), identity_boost=params.get("identity_boost", .5),
            **({"quality_profile": params.get("quality_profile", "balanced")} if unified else {}))
        if dfm_path and engine.dfm is None:
            raise ValueError("The DFM model could not be loaded.")
    job["_engine"] = engine
    if stopped():
        return None
    target = directory / "input.target"
    is_video = job["type"].startswith("reface_video")
    selected = references = None
    if params.get("target_embeddings"):
        references = [decode_embedding(v) for v in params["target_embeddings"]]
        selected = params["target_indices"]
    if params.get("target_faces"):
        img = cv2.imread(str(target))
        if img is None:
            raise ValueError("The target photo could not be opened.")
        detected = engine.app.get(img) if legacy else engine._detect(img, embeddings=True)
        selected = match_boxes(params["target_faces"], detected)
        references = [f.normed_embedding for f in detected]
    if not is_video:
        report(0.1, "Swapping selected faces")
        if legacy:
            result = engine.reface_with_faceset_v2(str(target), faceset, selected)
        elif use_v2_pipeline:
            result = engine.reface_image_v2(str(target), faceset, selected, references)
        elif unified:
            result = engine.reface_image(str(target), faceset, selected, references)
        else:
            result = engine.reface_image_v3(str(target), faceset, selected, references)
        if not result.success or not result.output_path:
            raise ValueError(result.message)
        # V2 writes JPEG: encode the decoded output so the public filename and MIME are true.
        output = cv2.imread(result.output_path)
        if output is None or not cv2.imwrite(str(directory / "result.png"), output):
            raise ValueError("The result photo could not be saved.")
        return {"faces_swapped": result.faces_swapped, **getattr(result, "details", {}), "preview": params.get("preview", False)}

    cap = cv2.VideoCapture(str(target))
    try:
        fps = cap.get(cv2.CAP_PROP_FPS)
        total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
        if not np.isfinite(fps) or fps <= 0 or total <= 0:
            raise ValueError("The target video has no readable duration.")
        rounding = int if legacy else round
        first = rounding(params.get("start_time", 0) * fps)
        end = min(total, rounding(params["end_time"] * fps)) if params.get("end_time") else total
        if first >= end:
            raise ValueError("The trim range is outside this video.")
        length = end - first
    finally:
        cap.release()
    base = job.get("_frames_done", 0)
    done = 0

    def progress(count, _total):
        nonlocal done
        done = count
        fraction = (base + count) / length
        if use_v2_pipeline:
            fraction = 0.25 + 0.73 * fraction
        report(min(0.98, fraction), "Rendering video",
               frames_done=base + count, last_frame=first + base + count - 1)
        return not stopped()

    kwargs = dict(progress_callback=progress, start_time=params.get("start_time", 0),
                  end_time=params.get("end_time"), resume_from_frame=base, finalize=False)
    kwargs.update(target_face_indices=selected, target_face_embeddings=references)
    if use_v2_pipeline:
        kwargs["status_callback"] = lambda p, msg: report(
            min(0.98, p), msg, frames_done=base + done, last_frame=first + base + done - 1
        )
        kwargs["stop_callback"] = stopped
    if not legacy:
        kwargs["enable_diagnostics"] = True
    if legacy:
        result = engine.reface_video_with_faceset_v2(str(target), faceset, **kwargs)
    elif unified:
        result = engine.reface_video(str(target), faceset, **kwargs)
    else:
        result = engine.reface_video_v3(str(target), faceset, **kwargs)
    if use_v2_pipeline and result.success and not result.output_path and stopped():
        return None
    if not result.success or not result.output_path:
        raise ValueError(result.message)
    if legacy:
        # V2 returns its AVI part before its final progress callback. Read the
        # actual frame count, including clips shorter than its five-frame tick.
        part = cv2.VideoCapture(result.output_path)
        try:
            done = int(part.get(cv2.CAP_PROP_FRAME_COUNT))
        finally:
            part.release()
        if done <= 0:
            raise ValueError('The video part has no readable frames.')
        report(min(.98,(base+done)/length),'Rendering video',frames_done=base+done,last_frame=first+base+done-1)
    validate_video(result.output_path, done, fps)
    details = getattr(result, "details", {})
    diagnostics = details.pop("diagnostics", None)
    if diagnostics:
        from reface import merge_video_diagnostics
        job["_diagnostics"] = merge_video_diagnostics(job.get("_diagnostics"), diagnostics)
    job["_frames_recovered"] = job.get("_frames_recovered", 0) + details.get("frames_recovered", 0)
    totals = job.setdefault("_face_totals", dict(faces_swapped=0, faces_failed=0, faces_skipped=0, faces_degraded=0))
    for key in totals:
        totals[key] += details.get(key, getattr(result, "faces_swapped", 0) if key == "faces_swapped" else 0)
    if details:
        job["_effective_details"] = details
    job.setdefault("_parts", []).append(result.output_path)
    job["_frames_done"] = base + done
    if stopped() and job["_frames_done"] < length:
        return None
    # A truncated decode must not be reported as a complete video.
    if job["_frames_done"] != length:
        raise ValueError("The video ended before all requested frames were rendered.")
    parts = [Path(p) for p in job["_parts"]]
    output = directory / "result.mp4"
    joined = directory/'joined.avi' if legacy else output
    if len(parts) == 1:
        if legacy:
            joined=parts[0]
        else:
            shutil.copyfile(parts[0], output)
    else:
        command = build_concat_command(parts, directory / "parts.txt", joined,
                                       durations=[validate_video(part)["duration"] for part in parts])
        subprocess.run(command, capture_output=True, check=True, timeout=600)
    if legacy:
        subprocess.run([_ffmpeg_exe(),'-y','-loglevel','error','-i',str(joined),'-c:v','libx264',
                        '-preset','medium','-crf','16','-pix_fmt','yuv420p','-an',str(output)],
                       capture_output=True,check=True,timeout=600)
    validate_video(output, length, fps)
    if job["_face_totals"]["faces_swapped"] == 0:
        raise ValueError("No faces were swapped in this video.")
    audio = mux_audio(output, str(target), params.get("start_time", 0), params.get("end_time"))
    validate_video(output, length, fps)
    effective = dict(job.get("_effective_details", {}))
    if summary := job.get("_diagnostics"):
        effective["diagnostics"] = summary
        if summary["gap_count"]:
            warning = "Some video frames may contain an unchanged face. Review the result."
            effective["warnings"] = list(dict.fromkeys([warning, *effective.get("warnings", [])]))
    return {**effective, **job["_face_totals"],
            "frames_done": job["_frames_done"], "frames_recovered": job["_frames_recovered"], "fps": fps, "audio_preserved": audio,
            "preview": params.get("preview", False),
            "engine": "reface" if unified else "v2" if legacy else "dfm" if dfm else "v3"}
