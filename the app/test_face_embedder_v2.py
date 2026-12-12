"""Tests for face_embedder_v2 (GlintR100 alignment, unit-norm, batching, unload, and real ONNX CPU smoke test)."""

import sys
import traceback
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import numpy as np

import face_embedder_v2 as fe2
from analysis import FrameAnalysis
from mobile_api.scan_worker import decode_result, encode_result

_TESTS = []


def test(fn):
    _TESTS.append(fn)
    return fn


def check(cond, msg):
    if not cond:
        raise AssertionError(msg)


def _synthetic_face_image(seed: int, size: int = 160) -> tuple[np.ndarray, np.ndarray]:
    rng = np.random.default_rng(seed)
    img = rng.integers(30, 225, (size, size, 3), dtype=np.uint8)
    # Paint structured facial features so embeddings differ stably across seeds
    img[45:60, 45:65] = [20, 40, 200]
    img[45:60, 95:115] = [20, 40, 200]
    img[72:90, 72:88] = [180, 120, 80]
    img[108:122, 55:105] = [60, 50, 190]
    kps = np.array(
        [[55.0, 52.0], [105.0, 52.0], [80.0, 80.0], [60.0, 114.0], [100.0, 114.0]],
        dtype=np.float32,
    )
    return img, kps


@test
def test_align_face_112_with_kps_and_fallback():
    img, kps = _synthetic_face_image(1)
    aligned = fe2.align_face_112(img, kps)
    check(aligned.shape == (3, 112, 112) and aligned.dtype == np.float32, f"shape/dtype: {aligned.shape} {aligned.dtype}")
    check(float(aligned.min()) >= -1.001 and float(aligned.max()) <= 1.001, f"range: {aligned.min()}..{aligned.max()}")
    check(np.isfinite(aligned).all(), "aligned tensor must be finite")

    # Fallback when kps is None or degenerate
    resized = fe2.align_face_112(img, None)
    check(resized.shape == (3, 112, 112) and np.isfinite(resized).all(), "fallback resize shape")
    degen = fe2.align_face_112(img, np.zeros((5, 2), dtype=np.float32))
    check(np.allclose(resized, degen), "degenerate landmarks should fall back to resize")


@test
def test_embedder_batch_chunking_unit_norm_and_unload():
    class FakeSession:
        def __init__(self):
            self.batch_sizes = []

        def get_inputs(self):
            return [SimpleNamespace(name="input.1")]

        def get_outputs(self):
            return [SimpleNamespace(name="1333")]

        def run(self, outputs, feed):
            x = feed["input.1"]
            self.batch_sizes.append(x.shape[0])
            rng = np.random.default_rng(123)
            # Emit unnormalized non-unit rows to verify L2 normalization
            vecs = rng.standard_normal((x.shape[0], 512)).astype(np.float32) * 17.0
            return [vecs]

    fake_sess = FakeSession()
    embedder = fe2.GlintR100Embedder(providers=["CPUExecutionProvider"])
    check(embedder.loaded is False, "lazy load must not initialize session in __init__")

    with patch("onnxruntime.InferenceSession", return_value=fake_sess):
        img, kps = _synthetic_face_image(7)
        items = [(img, kps)] * 70  # flip_tta=True -> 140 forward passes chunked at 64 -> [64, 64, 12]
        out = embedder.embed_batch(items)
        check(fake_sess.batch_sizes == [64, 64, 12], f"expected [64, 64, 12] TTA chunks, got {fake_sess.batch_sizes}")
        fake_sess.batch_sizes.clear()
        out_no_tta = embedder.embed_batch(items, flip_tta=False)
        check(fake_sess.batch_sizes == [64, 6], f"expected [64, 6] non-TTA chunks, got {fake_sess.batch_sizes}")
    check(embedder.loaded is True, "session should be loaded after embed_batch")
    check(out.shape == (70, 512) and out.dtype == np.float32, f"output shape: {out.shape}")
    check(out_no_tta.shape == (70, 512) and out_no_tta.dtype == np.float32, f"non-TTA output shape: {out_no_tta.shape}")
    norms = np.linalg.norm(out, axis=1)
    check(np.allclose(norms, 1.0, atol=1e-5), f"norms not unit: {norms[:5]}")

    embedder.unload()
    check(embedder.loaded is False, "unload() must clear session")


@test
def test_embed_frame_faces_handles_kps_and_bbox_fallback():
    embedder = fe2.GlintR100Embedder(providers=["CPUExecutionProvider"])
    img, kps = _synthetic_face_image(9, size=200)
    faces = [
        SimpleNamespace(bbox=np.array([30, 30, 140, 150], np.float32), kps=kps),
        SimpleNamespace(bbox=np.array([20, 20, 120, 120], np.float32), kps=None),
    ]
    with patch.object(embedder, "embed_batch", return_value=np.ones((2, 512), np.float32) / np.sqrt(512.0)):
        out = embedder.embed_frame_faces(img, faces)
    check(len(out) == 2 and all(v is not None and v.shape == (512,) for v in out), f"unexpected out: {out}")


@test
def test_scan_worker_encode_decode_preserves_face_embeddings_v2():
    vec = np.ones(512, dtype=np.float32) / np.sqrt(512.0)
    face = SimpleNamespace(
        bbox=np.array([10, 10, 80, 90], np.float32),
        kps=np.zeros((5, 2), np.float32),
        det_score=0.9,
        normed_embedding=vec,
    )
    fa = FrameAnalysis(
        faces=[face],
        quality=[{"quality_score": 0.9}],
        passes_gate=[True],
        bodies=[],
        appearances=[],
        pairs=[],
        image_w=100,
        image_h=100,
        face_embeddings_v2=[vec],
    )
    payload = encode_result(fa)
    check("face_embeddings_v2" in payload, "encode_result should emit face_embeddings_v2 when non-None")
    decoded = decode_result(payload)
    check(decoded.face_embeddings_v2 is not None and len(decoded.face_embeddings_v2) == 1, "decoded length")
    check(np.allclose(decoded.face_embeddings_v2[0], vec, atol=1e-5), "decoded vector mismatch")

    fa_none = FrameAnalysis(
        faces=[face], quality=[{"quality_score": 0.9}], passes_gate=[True],
        bodies=[], appearances=[], pairs=[], image_w=100, image_h=100,
    )
    check("face_embeddings_v2" not in encode_result(fa_none), "omit face_embeddings_v2 when None")


@test
def test_real_glintr100_onnx_cpu_inference_smoke():
    model_path = Path(fe2.DEFAULT_MODEL_PATH)
    check(fe2.available(model_path), f"glintr100.onnx missing at {model_path}")
    embedder = fe2.GlintR100Embedder(model_path=model_path, providers=["CPUExecutionProvider"])
    try:
        items = [_synthetic_face_image(101), _synthetic_face_image(102), _synthetic_face_image(103)]
        batch_vecs = embedder.embed_batch(items)
        check(batch_vecs.shape == (3, 512) and batch_vecs.dtype == np.float32, f"shape: {batch_vecs.shape}")
        check(np.isfinite(batch_vecs).all(), "embeddings must be finite")
        norms = np.linalg.norm(batch_vecs, axis=1)
        check(np.allclose(norms, 1.0, atol=1e-4), f"expected unit norms, got {norms}")

        # Single-item vs batch-of-3 parity
        single_0 = embedder.embed_batch([items[0]])[0]
        cosine_0 = float(np.dot(batch_vecs[0], single_0))
        check(cosine_0 > 0.9999, f"batch vs single parity failed: cosine={cosine_0}")
    finally:
        embedder.unload()
    check(not embedder.loaded, "embedder should be unloaded after test")


def main(argv):
    pattern = argv[0] if argv else ""
    selected = [t for t in _TESTS if pattern in t.__name__]
    failed = 0
    for t in selected:
        try:
            t()
            print(f"[PASS] {t.__name__}")
        except Exception as e:
            failed += 1
            print(f"[FAIL] {t.__name__}: {e}")
            traceback.print_exc()
    print(f"\n{len(selected) - failed}/{len(selected)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
