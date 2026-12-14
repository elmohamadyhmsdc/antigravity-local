"""POST /v1/analyze/image - faces, bodies and face<->body pairs for one picture."""

import base64
import io
import json
import logging
import math
from typing import Callable

import cv2
from fastapi import APIRouter, Depends, File, Form, UploadFile
from fastapi.responses import JSONResponse
import numpy as np
from PIL import Image
from starlette.concurrency import run_in_threadpool


from .errors import ApiError, bad_request
from .schemas import (
    GLINT_FACE_MODEL_ID,
    analysis_to_response,
    encode_embedding,
    parse_analyze_options,
    sensitive_region_json,
)
from .media_decode import ImageTooLarge, MediaDecodeError

log = logging.getLogger("mobile_api")

OUT_OF_MEMORY_RETRY_SECONDS = 15


def _out_of_memory() -> ApiError:
    log.warning("analyze: the PC is out of memory; the phone will retry this photo")
    return ApiError(503, "resource_pressure",
                    "The PC is out of memory. Close other programs or restart the server; the scan will retry.",
                    retryable=True, headers={"Retry-After": str(OUT_OF_MEMORY_RETRY_SECONDS)})


def build_analyze_router(ctx, require_device: Callable) -> APIRouter:
    router = APIRouter()

    @router.post("/v1/analyze/image")
    async def analyze_image(image: UploadFile = File(...), options: str = Form(default=""),
                            _: dict = Depends(require_device)):
        opts = parse_analyze_options(options)
        if (opts.faces_only or not opts.detect_characters) and opts.model_id is not None and opts.model_id != ctx.engines.model_id:
            raise ApiError(409, "model_mismatch",
                           f"This server embeds with {ctx.engines.model_id}, not {opts.model_id}.")
        if not opts.faces_only and (opts.return_sensitive or opts.return_body_embeddings):
            _require_sensitive_model(ctx)
        if not opts.faces_only and opts.return_body_embeddings:
            _require_embedding_model(ctx)
        ctx.gpu.require_free()

        try:
            data = await image.read(ctx.max_image_upload_bytes + 1)
        finally:
            await image.close()  # remove any multipart spool before GPU work starts
        if len(data) > ctx.max_image_upload_bytes:
            raise ApiError(413, "too_large", "The image is larger than the server accepts.")
        engine_options = opts.engine_options()
        try:
            def compute():
                with ctx.compute_lock:
                    ctx.gpu.require_free()
                    # Decode under the same admission lock as inference: concurrent
                    # uploads must not allocate several full-resolution images at once.
                    img = ctx.image_decoder.image(data, ctx.max_image_px)
                    return img, ctx.engines.analyze(img, engine_options)
            img, result = await run_in_threadpool(compute)
            del data  # Release the encoded upload before allocating response crops.
        except ImageTooLarge as error:
            raise ApiError(413, 'too_large', str(error)) from error
        except MediaDecodeError as error:
            raise bad_request(str(error), code='bad_image') from error
        except ApiError:
            raise
        except MemoryError as error:
            # The PC ran out of RAM/page file (often big Studio models still loaded). The photo is fine:
            # answer like a busy PC so the phone waits and retries it, instead of marking it failed.
            raise _out_of_memory() from error
        except Exception:  # noqa: BLE001
            log.exception("analyze failed")
            raise ApiError(500, "internal", "Image analysis failed on the server.", retryable=True)
        try:
            body = await run_in_threadpool(analysis_to_response, result, img, opts, ctx.engines.model_id)
        except MemoryError as error:
            raise _out_of_memory() from error
        return JSONResponse(body)

    @router.post("/v1/analyze/outlines")
    async def analyze_outlines(
        image: UploadFile = File(...),
        targets: str = Form(...),
        _: dict = Depends(require_device),
    ):
        ctx.gpu.require_free()

        try:
            raw_targets = json.loads(targets)
        except Exception as error:
            raise bad_request("targets must be a valid JSON list", code="bad_request") from error

        if not isinstance(raw_targets, list):
            raise bad_request("targets must be a list", code="bad_request")
        if len(raw_targets) > 32:
            raise bad_request("At most 32 targets allowed", code="bad_request")

        for i, t in enumerate(raw_targets):
            if not isinstance(t, dict) or "kind" not in t or t["kind"] not in ("f", "b") or "bbox" not in t:
                raise bad_request(f"target {i} is invalid: must have kind ('f'|'b') and bbox", code="bad_request")
            bbox = t["bbox"]
            if not isinstance(bbox, dict) or not all(k in bbox for k in ("x", "y", "w", "h")):
                raise bad_request(f"target {i} bbox must have x, y, w, h", code="bad_request")

        try:
            data = await image.read(ctx.max_image_upload_bytes + 1)
        finally:
            await image.close()

        if len(data) > ctx.max_image_upload_bytes:
            raise ApiError(413, "too_large", "The image is larger than the server accepts.")

        try:
            def compute():
                with ctx.compute_lock:
                    ctx.gpu.require_free()
                    img = ctx.image_decoder.image(data, ctx.max_image_px)
                    return ctx.engines.compute_outlines(img, raw_targets)

            outlines = await run_in_threadpool(compute)
        except ImageTooLarge as error:
            raise ApiError(413, "too_large", str(error)) from error
        except MediaDecodeError as error:
            raise bad_request(str(error), code="bad_image") from error
        except ApiError:
            raise
        except MemoryError as error:
            raise _out_of_memory() from error
        except Exception:
            log.exception("analyze outlines failed")
            raise ApiError(500, "internal", "Outline computation failed on the server.", retryable=True)

        return JSONResponse({"outlines": outlines})

    @router.post("/v1/analyze/marks")
    async def analyze_marks(
        reference: UploadFile = File(...),
        candidates: list[UploadFile] = File(...),
        _: dict = Depends(require_device),
    ):
        """Roadmap 7.4 (Phase 6): OpenCV feature matching of a marked tattoo patch against candidate patches.
        No model, no GPU, nothing stored; the phone sends each candidate straight and on the opposite segment."""
        import mark_matching
        if not 1 <= len(candidates) <= mark_matching.MAX_CANDIDATES:
            raise bad_request(f"send between 1 and {mark_matching.MAX_CANDIDATES} candidate patches", code="bad_request")
        limit = min(ctx.max_image_upload_bytes, 4 * 1024 * 1024)

        async def read(upload: UploadFile) -> bytes:
            try:
                data = await upload.read(limit + 1)
            finally:
                await upload.close()
            if len(data) > limit:
                raise ApiError(413, "too_large", "A patch is larger than the server accepts.")
            return data

        raw_reference = await read(reference)
        raw_candidates = [await read(c) for c in candidates]

        def compute():
            ref = mark_matching.decode_patch(raw_reference)
            if ref is None:
                raise MediaDecodeError("The reference patch is not an image.")
            patches = [mark_matching.decode_patch(d) for d in raw_candidates]
            return mark_matching.match_patches(ref, patches)

        try:
            results = await run_in_threadpool(compute)
        except MediaDecodeError as error:
            raise bad_request(str(error), code="bad_image") from error
        except Exception:
            log.exception("analyze marks failed")
            raise ApiError(500, "internal", "Mark matching failed on the server.", retryable=True)
        return JSONResponse({"results": [dict(index=i, **r) for i, r in enumerate(results)]})

    @router.post("/v1/analyze/sensitive")
    async def analyze_sensitive(
        image: UploadFile = File(...),
        bodies: str = Form(default="[]"),
        embeddings: str = Form(default="false"),
        _: dict = Depends(require_device),
    ):
        """Roadmap section 8 backfill: the same regions as `return_sensitive`, for photos scanned before.
        With `embeddings=true` also the chest / lower-body embeddings and morphology per body (roadmap 7.5)."""
        want_embeddings = embeddings.strip().lower() == "true"
        if embeddings.strip().lower() not in ("true", "false"):
            raise bad_request("embeddings must be true or false", code="bad_request")
        _require_sensitive_model(ctx)
        if want_embeddings:
            _require_embedding_model(ctx)
        ctx.gpu.require_free()
        body_dicts = parse_sensitive_bodies(bodies)
        try:
            data = await image.read(ctx.max_image_upload_bytes + 1)
        finally:
            await image.close()
        if len(data) > ctx.max_image_upload_bytes:
            raise ApiError(413, "too_large", "The image is larger than the server accepts.")
        try:
            def compute():
                with ctx.compute_lock:
                    ctx.gpu.require_free()
                    img = ctx.image_decoder.image(data, ctx.max_image_px)
                    return ctx.engines.compute_sensitive(img, body_dicts, want_embeddings) if want_embeddings else ctx.engines.compute_sensitive(img, body_dicts)

            result = await run_in_threadpool(compute)
            regions = result["regions"] if want_embeddings else result
        except ImageTooLarge as error:
            raise ApiError(413, "too_large", str(error)) from error
        except MediaDecodeError as error:
            raise bad_request(str(error), code="bad_image") from error
        except ApiError:
            raise
        except MemoryError as error:
            raise _out_of_memory() from error
        except Exception:
            log.exception("analyze sensitive failed")
            raise ApiError(500, "internal", "Sensitive-region detection failed on the server.", retryable=True)
        import sensitive_detection
        payload = {"model_version": sensitive_detection.MODEL_VERSION,
                   "regions": [sensitive_region_json(r) for r in regions]}
        if want_embeddings:
            payload["bodies"] = [
                {"chest_embedding": b.get("chest_embedding"), "buttocks_embedding": b.get("buttocks_embedding"),
                 "morphology": b.get("morphology")} for b in result["bodies"]]
        return JSONResponse(payload)

    @router.post("/v1/analyze/garments")
    async def analyze_garments(
        image: UploadFile = File(...),
        bodies: str = Form(default="[]"),
        _: dict = Depends(require_device),
    ):
        """Roadmap Phase 7: raw WD14 garment scores for each given body. Nothing is stored; the phone keeps the
        tags for its own labelling and no tag is a filter yet."""
        _require_garment_model(ctx)
        ctx.gpu.require_free()
        body_dicts = parse_sensitive_bodies(bodies)
        try:
            data = await image.read(ctx.max_image_upload_bytes + 1)
        finally:
            await image.close()
        if len(data) > ctx.max_image_upload_bytes:
            raise ApiError(413, "too_large", "The image is larger than the server accepts.")
        try:
            def compute():
                with ctx.compute_lock:
                    ctx.gpu.require_free()
                    img = ctx.image_decoder.image(data, ctx.max_image_px)
                    return ctx.engines.compute_garments(img, body_dicts)

            tags = await run_in_threadpool(compute)
        except ImageTooLarge as error:
            raise ApiError(413, "too_large", str(error)) from error
        except MediaDecodeError as error:
            raise bad_request(str(error), code="bad_image") from error
        except ApiError:
            raise
        except MemoryError as error:
            raise _out_of_memory() from error
        except Exception:
            log.exception("analyze garments failed")
            raise ApiError(500, "internal", "Garment tagging failed on the server.", retryable=True)
        import garment_tags
        return JSONResponse({"model_version": garment_tags.GARMENT_VERSION,
                             "bodies": [{"tags": t} for t in tags]})

    @router.post("/v1/analyze/equipment")
    async def analyze_equipment(image: UploadFile = File(...), bodies: str = Form(default="[]"),
                                _: dict = Depends(require_device)):
        try:
            body_dicts = parse_sensitive_bodies(bodies)
            import math
            for body in body_dicts:
                if (not all(math.isfinite(v) for v in body['bbox']) or
                        body['bbox'][2] <= body['bbox'][0] or body['bbox'][3] <= body['bbox'][1] or
                        (body['kpts'] is not None and not all(math.isfinite(v) for point in body['kpts'] for v in point)) or
                        (body['kpt_scores'] is not None and not all(math.isfinite(v) for v in body['kpt_scores']))):
                    raise bad_request("Body coordinates must be finite with positive size", code="bad_request")
            data = await image.read(ctx.max_image_upload_bytes + 1)
        finally:
            await image.close()
        import equipment_detection
        ready = getattr(ctx.engines, "equipment_ready", None)
        if not (equipment_detection.model_available() if ready is None else ready):
            raise ApiError(409, "model_missing", "The equipment recognition model is not installed on this PC.")
        if len(data) > ctx.max_image_upload_bytes:
            raise ApiError(413, "too_large", "The image is larger than the server accepts.")
        try:
            def compute():
                with ctx.compute_lock:
                    ctx.gpu.require_free()
                    img = ctx.image_decoder.image(data, ctx.max_image_px)
                    return ctx.engines.compute_equipment(img, body_dicts)
            objects = await run_in_threadpool(compute)
        except ImageTooLarge as error:
            raise ApiError(413, "too_large", str(error)) from error
        except MediaDecodeError as error:
            raise bad_request(str(error), code="bad_image") from error
        except ApiError:
            raise
        except MemoryError as error:
            raise _out_of_memory() from error
        except Exception:
            log.exception("equipment recognition failed")
            raise ApiError(500, "internal", "Equipment recognition failed. Try again.", retryable=True)
        return JSONResponse({"model_version": equipment_detection.VERSION, "objects": objects})

    @router.post("/v1/analyze/targeted")
    async def analyze_targeted(
        image: UploadFile = File(...),
        target_kind: str = Form(...),
        roi: str = Form(default=""),
        prompt: str = Form(default=""),
        high_res: bool = Form(default=True),
        _: dict = Depends(require_device),
    ):
        valid_kinds = {"area", "body", "face", "anime_face", "object"}
        if target_kind not in valid_kinds:
            raise bad_request(f"target_kind must be one of {sorted(valid_kinds)}", code="bad_request")

        parsed_roi = None
        if roi and roi.strip():
            try:
                raw_roi = json.loads(roi)
                if not isinstance(raw_roi, dict) or not all(k in raw_roi for k in ("x", "y", "w", "h")):
                    raise ValueError()
                parsed_roi = {
                    "x": float(raw_roi["x"]),
                    "y": float(raw_roi["y"]),
                    "w": float(raw_roi["w"]),
                    "h": float(raw_roi["h"]),
                }
                if (not all(math.isfinite(v) for v in parsed_roi.values())
                        or parsed_roi["x"] < 0 or parsed_roi["y"] < 0
                        or parsed_roi["w"] <= 0 or parsed_roi["h"] <= 0
                        or parsed_roi["x"] + parsed_roi["w"] > 1.000001
                        or parsed_roi["y"] + parsed_roi["h"] > 1.000001):
                    raise ValueError()
            except Exception as e:
                raise bad_request("roi must be a finite normalized box within the image", code="bad_request") from e

        data = await image.read(ctx.max_image_upload_bytes + 1)
        await image.close()
        if len(data) > ctx.max_image_upload_bytes:
            raise ApiError(413, "too_large", "The image is larger than the server accepts.")

        try:
            def compute():
                with ctx.compute_lock:
                    ctx.gpu.require_free()
                    img = ctx.image_decoder.image(data, ctx.max_image_px)
                    if hasattr(ctx.engines, "compute_targeted"):
                        return ctx.engines.compute_targeted(img, target_kind, parsed_roi, prompt)
                    return ctx.engines.targeted_analyze(img, target_kind, parsed_roi, prompt, high_res)
            detections = await run_in_threadpool(compute)
        except ApiError:
            raise
        except MemoryError as error:
            raise _out_of_memory() from error
        except Exception:
            log.exception("targeted analyze failed")
            raise ApiError(500, "internal", "Targeted analysis failed.", retryable=True)

        if not detections and parsed_roi is not None and target_kind != "anime_face":
            detections = [
                {
                    "bbox": parsed_roi,
                    "score": 1.0,
                    "label": "custom",
                    "outline": None,
                    "keypoints": None,
                }
            ]

        return JSONResponse({
            "target_kind": target_kind,
            "detections": detections or [],
        })

    @router.post("/v1/analyze/face_embeddings_v2")
    async def analyze_face_embeddings_v2(
        crops: list[UploadFile] = File(...),
        kps: str = Form(default="[]"),
        _: dict = Depends(require_device),
    ):
        """Batched GlintR100 (glintr100@1) 512-d face embeddings from 1..64 face crop images."""
        if not 1 <= len(crops) <= MAX_GLINT_CROPS:
            for upload in crops:
                await upload.close()
            raise bad_request(f"send between 1 and {MAX_GLINT_CROPS} face crops", code="bad_request")
        try:
            parsed_kps = parse_glint_kps(kps, len(crops))
        except Exception:
            for upload in crops:
                await upload.close()
            raise
        _require_glint_model(ctx)
        ctx.gpu.require_free()
        per_crop_limit = min(ctx.max_image_upload_bytes, 4 * 1024 * 1024)
        raw_crops = []
        try:
            for upload in crops:
                try:
                    data = await upload.read(per_crop_limit + 1)
                finally:
                    await upload.close()
                if len(data) > per_crop_limit:
                    raise ApiError(413, "too_large", "A face crop is larger than the server accepts.")
                raw_crops.append(data)
        except Exception:
            for upload in crops:
                await upload.close()
            raise

        try:
            def compute():
                with ctx.compute_lock:
                    ctx.gpu.require_free()
                    decoded = []
                    for data, kp in zip(raw_crops, parsed_kps):
                        img = ctx.image_decoder.image(data, ctx.max_image_px)
                        h, w = img.shape[:2]
                        pixel_kps = (
                            None
                            if kp is None
                            else np.asarray([[pt[0] * w, pt[1] * h] for pt in kp], dtype=np.float32)
                        )
                        decoded.append((img, pixel_kps))
                    return ctx.engines.compute_face_embeddings_v2(decoded)

            vectors = await run_in_threadpool(compute)
        except ImageTooLarge as error:
            raise ApiError(413, "too_large", str(error)) from error
        except MediaDecodeError as error:
            raise bad_request(str(error), code="bad_image") from error
        except FileNotFoundError as error:
            raise ApiError(409, "model_missing", str(error)) from error
        except ApiError:
            raise
        except MemoryError as error:
            raise _out_of_memory() from error
        except Exception:
            log.exception("analyze face_embeddings_v2 failed")
            raise ApiError(500, "internal", "GlintR100 embedding computation failed on the server.", retryable=True)

        return JSONResponse({
            "model_v2_id": GLINT_FACE_MODEL_ID,
            "embeddings": [None if v is None else encode_embedding(v) for v in vectors],
        })

    @router.post("/v1/analyze/pose_semantics")
    async def analyze_pose_semantics(
        crops: list[UploadFile] = File(...),
        _: dict = Depends(require_device),
    ):
        """Batched Florence-2 semantic pose tags and short summaries from 1..16 body crops."""
        if not 1 <= len(crops) <= MAX_POSE_SEMANTICS_CROPS:
            for upload in crops:
                await upload.close()
            raise bad_request(
                f"send between 1 and {MAX_POSE_SEMANTICS_CROPS} body crops",
                code="bad_request",
            )
        _require_pose_semantics_model(ctx)
        ctx.gpu.require_free()
        per_crop_limit = min(ctx.max_image_upload_bytes, 4 * 1024 * 1024)
        raw_crops = []
        try:
            for upload in crops:
                try:
                    data = await upload.read(per_crop_limit + 1)
                finally:
                    await upload.close()
                if len(data) > per_crop_limit:
                    raise ApiError(413, "too_large", "A body crop is larger than the server accepts.")
                if not data:
                    raise bad_request("Empty crop upload.", code="bad_image")
                raw_crops.append(data)
        except Exception:
            for upload in crops:
                await upload.close()
            raise

        try:
            def compute():
                with ctx.compute_lock:
                    ctx.gpu.require_free()
                    return ctx.engines.compute_pose_semantics(raw_crops)

            bodies = await run_in_threadpool(compute)
        except MediaDecodeError as error:
            raise bad_request(str(error), code="bad_image") from error
        except FileNotFoundError as error:
            raise ApiError(409, "model_missing", str(error)) from error
        except ApiError:
            raise
        except MemoryError as error:
            raise _out_of_memory() from error
        except Exception:
            log.exception("analyze pose_semantics failed")
            raise ApiError(500, "internal", "Pose semantics analysis failed on the server.", retryable=True)

        return JSONResponse({
            "model_version": POSE_SEMANTICS_MODEL_VERSION,
            "bodies": [
                None
                if item is None
                else {
                    "tags": list(item.get("tags") or []),
                    "summary": str(item.get("summary") or ""),
                }
                for item in bodies
            ],
        })

    @router.post("/v1/analyze/photo_edit_mask")
    async def analyze_photo_edit_mask(
        image: UploadFile = File(...),
        options: str = Form(default="{}"),
        _: dict = Depends(require_device),
    ):
        """Generate a smart person or pixel-precise watermark stroke PNG mask."""
        opts = parse_photo_edit_mask_options(options)
        if opts["mode"] == "person_tap":
            ctx.gpu.require_free()

        try:
            data = await image.read(ctx.max_image_upload_bytes + 1)
        finally:
            await image.close()
        if len(data) > ctx.max_image_upload_bytes:
            raise ApiError(413, "too_large", "The image is larger than the server accepts.")

        try:
            def compute():
                import photo_edit_masks

                with ctx.compute_lock:
                    if opts["mode"] == "person_tap":
                        ctx.gpu.require_free()
                    img = ctx.image_decoder.image(data, ctx.max_image_px)
                    if opts["mode"] == "person_tap":
                        res = photo_edit_masks.segment_person_mask(img, point_norm=opts["point"])
                        matched = bool(res["matched"])
                    else:
                        roi = opts["roi"] if opts["mode"] == "watermark_roi" else None
                        res = photo_edit_masks.refine_watermark_mask(img, roi_norm=roi)
                        matched = bool(res["stroke_pixels"] > 0 or res["coverage"] > 0.0)

                    mask_arr = res["mask"]
                    mh, mw = mask_arr.shape[:2]
                    max_side = opts["max_mask_side"]
                    if max(mh, mw) > max_side:
                        scale = max_side / float(max(mh, mw))
                        tw = max(1, int(round(mw * scale)))
                        th = max(1, int(round(mh * scale)))
                        mask_out = cv2.resize(mask_arr, (tw, th), interpolation=cv2.INTER_NEAREST)
                        mask_out = ((mask_out >= 128).astype(np.uint8) * 255)
                    else:
                        mask_out = ((mask_arr >= 128).astype(np.uint8) * 255)

                    buf = io.BytesIO()
                    Image.fromarray(mask_out, mode="L").save(buf, format="PNG")
                    encoded = base64.b64encode(buf.getvalue()).decode("ascii")
                    out_h, out_w = mask_out.shape[:2]
                    return {
                        "mask_png_b64": encoded,
                        "width": int(out_w),
                        "height": int(out_h),
                        "coverage": float(res["coverage"]),
                        "matched": matched,
                    }

            payload = await run_in_threadpool(compute)
            del data
        except ImageTooLarge as error:
            raise ApiError(413, "too_large", str(error)) from error
        except MediaDecodeError as error:
            raise bad_request(str(error), code="bad_image") from error
        except ApiError:
            raise
        except MemoryError as error:
            raise _out_of_memory() from error
        except Exception:
            log.exception("analyze photo_edit_mask failed")
            raise ApiError(500, "internal", "Mask generation failed on the server.", retryable=True)

        return JSONResponse(payload)

    return router


def _require_garment_model(ctx=None) -> None:
    ready = getattr(getattr(ctx, "engines", None), "garments_ready", None)   # the test fakes set it
    if ready is None:
        import garment_tags
        ready = garment_tags.model_available()
    if not ready:
        raise ApiError(409, "model_missing", "The garment tagger model is not installed on this PC.")


def _require_sensitive_model(ctx=None) -> None:
    ready = getattr(getattr(ctx, "engines", None), "sensitive_ready", None)   # the test fakes set it
    if ready is None:
        import sensitive_detection
        ready = sensitive_detection.model_available(sensitive_detection.env_model_path())
    if not ready:
        raise ApiError(409, "model_missing", "The sensitive-region model is not installed on this PC.")


def _require_embedding_model(ctx=None) -> None:
    ready = getattr(getattr(ctx, "engines", None), "embeddings_ready", None)   # the test fakes set it
    if ready is None:
        import body_embeddings
        ready = body_embeddings.model_available()
    if not ready:
        raise ApiError(409, "model_missing", "The body-embedding model is not installed on this PC.")


def _require_glint_model(ctx=None) -> None:
    ready = getattr(getattr(ctx, "engines", None), "glint_ready", None)   # the test fakes set it
    if ready is None:
        import face_embedder_v2
        ready = face_embedder_v2.available()
    if not ready:
        raise ApiError(409, "model_missing", "The GlintR100 face model is not installed on this PC.")


def _require_pose_semantics_model(ctx=None) -> None:
    ready = getattr(getattr(ctx, "engines", None), "pose_semantics_ready", None)   # the test fakes set it
    if ready is None:
        import pose_semantics
        ready = pose_semantics.model_available()
    if not ready:
        raise ApiError(409, "model_missing", "The Florence-2 pose-semantics model is not installed on this PC.")


MAX_POSE_SEMANTICS_CROPS = 16
POSE_SEMANTICS_MODEL_VERSION = 1


MAX_GLINT_CROPS = 64


def parse_glint_kps(raw: str, count: int) -> list:
    """`kps` form field: [] or a list of `count` entries, each null or 5 [x, y] normalized crop points."""
    try:
        items = json.loads(raw or "[]")
    except ValueError as error:
        raise bad_request("kps must be valid JSON", code="bad_request") from error
    if not isinstance(items, list):
        raise bad_request("kps must be a JSON list", code="bad_request")
    if len(items) == 0:
        return [None] * count
    if len(items) != count:
        raise bad_request("kps length must match crops count or be empty", code="bad_request")
    out = []
    for i, item in enumerate(items):
        if item is None:
            out.append(None)
            continue
        if not isinstance(item, list) or len(item) != 5:
            raise bad_request(f"kps[{i}] must be null or 5 [x, y] points", code="bad_request")
        pts = []
        for j, pt in enumerate(item):
            if (not isinstance(pt, list) or len(pt) != 2
                    or any(isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(float(v))
                           for v in pt)):
                raise bad_request(f"kps[{i}][{j}] must be finite [x, y]", code="bad_request")
            pts.append([float(pt[0]), float(pt[1])])
        out.append(pts)
    return out


MAX_SENSITIVE_BODIES = 64


def parse_sensitive_bodies(raw: str) -> list:
    """`bodies` form field: [{bbox: {x, y, w, h} pixels, kpts: [[x, y, score] x17] | null}] -> engine dicts."""
    try:
        items = json.loads(raw or "[]")
    except ValueError as error:
        raise bad_request("bodies must be valid JSON", code="bad_request") from error
    if not isinstance(items, list) or len(items) > MAX_SENSITIVE_BODIES:
        raise bad_request(f"bodies must be a list of at most {MAX_SENSITIVE_BODIES} bodies", code="bad_request")
    out = []
    for i, item in enumerate(items):
        box = item.get("bbox") if isinstance(item, dict) else None
        if not isinstance(box, dict) or not all(isinstance(box.get(k), (int, float)) and not isinstance(box.get(k), bool)
                                                for k in ("x", "y", "w", "h")):
            raise bad_request(f"bodies[{i}].bbox must have numeric x, y, w, h", code="bad_request")
        kpts = item.get("kpts")
        points = scores = None
        if kpts is not None:
            if (not isinstance(kpts, list) or len(kpts) != 17
                    or any(not isinstance(k, list) or len(k) != 3 for k in kpts)):
                raise bad_request(f"bodies[{i}].kpts must be 17 [x, y, score] triples or null", code="bad_request")
            try:
                points = [[float(k[0]), float(k[1])] for k in kpts]
                scores = [float(k[2]) for k in kpts]
            except (TypeError, ValueError) as error:
                raise bad_request(f"bodies[{i}].kpts must be numeric", code="bad_request") from error
        out.append({"bbox": [float(box["x"]), float(box["y"]),
                             float(box["x"]) + float(box["w"]), float(box["y"]) + float(box["h"])],
                    "kpts": points, "kpt_scores": scores})
    return out


def parse_photo_edit_mask_options(raw: str) -> dict:
    try:
        obj = json.loads(raw or "{}")
    except ValueError as error:
        raise bad_request("options must be valid JSON", code="bad_request") from error
    if not isinstance(obj, dict):
        raise bad_request("options must be a JSON object", code="bad_request")

    mode = obj.get("mode")
    if mode not in ("person_tap", "watermark_roi", "watermark_auto"):
        raise bad_request(
            "mode must be 'person_tap', 'watermark_roi', or 'watermark_auto'",
            code="bad_request",
        )

    point = obj.get("point")
    parsed_point = None
    if point is not None:
        if (
            not isinstance(point, list)
            or len(point) != 2
            or any(isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(float(v)) for v in point)
        ):
            raise bad_request("point must be [x, y] normalized floats", code="bad_request")
        px, py = float(point[0]), float(point[1])
        if not (0.0 <= px <= 1.0 and 0.0 <= py <= 1.0):
            raise bad_request("point coordinates must be between 0 and 1", code="bad_request")
        parsed_point = (px, py)

    roi = obj.get("roi")
    parsed_roi = None
    if mode == "watermark_roi" and roi is None:
        raise bad_request("roi is required for watermark_roi mode", code="bad_request")
    if roi is not None:
        if (
            not isinstance(roi, list)
            or len(roi) != 4
            or any(isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(float(v)) for v in roi)
        ):
            raise bad_request("roi must be [x1, y1, x2, y2] normalized floats", code="bad_request")
        x1, y1, x2, y2 = [float(v) for v in roi]
        if not (0.0 <= x1 < x2 <= 1.0 and 0.0 <= y1 < y2 <= 1.0):
            raise bad_request("roi must satisfy 0 <= x1 < x2 <= 1 and 0 <= y1 < y2 <= 1", code="bad_request")
        parsed_roi = (x1, y1, x2, y2)

    max_mask_side = obj.get("max_mask_side", 1024)
    if type(max_mask_side) is not int or not (64 <= max_mask_side <= 4096):
        raise bad_request("max_mask_side must be an integer between 64 and 4096", code="bad_request")

    return {
        "mode": mode,
        "point": parsed_point,
        "roi": parsed_roi,
        "max_mask_side": max_mask_side,
    }
