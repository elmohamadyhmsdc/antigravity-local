"""CPU-only unit, lifecycle, and contract tests for Phase 3 DFM training and private .dfm blobs."""

import hashlib
import io
import json
import os
import pickle
import struct
import tempfile
import threading
import time
import unittest
import zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import cv2
import numpy as np
import yaml
from fastapi.testclient import TestClient
from jsonschema import Draft202012Validator

import dfm_trainer as dt
from mobile_api.app import create_app
from mobile_api.dfm_jobs import DFM_JOB_TYPES, validate_dfm_job
from mobile_api.engines import CapabilityProbe
from mobile_api.errors import ApiError
from mobile_api.reface_runner import run_reface
from mobile_api.schemas import encode_embedding
from mobile_api.studio_jobs import validate_reface
from mobile_api.testing import FakeFace, make_test_context, unit

SPEC_PATH = Path(__file__).resolve().parent / "mobile_api" / "contract" / "openapi.yaml"


def _make_textured_face_image(seed: int, *, w: int = 320, h: int = 320) -> np.ndarray:
    rng = np.random.default_rng(seed)
    img = rng.integers(40, 200, (h, w, 3), dtype=np.uint8)
    cv2.circle(img, (160, 160), 80, (170, 150, 130), -1)
    cv2.circle(img, (130, 140), 8, (30, 30, 30), -1)
    cv2.circle(img, (190, 140), 8, (30, 30, 30), -1)
    cv2.line(img, (160, 150), (160, 180), (90, 70, 60), 3)
    cv2.ellipse(img, (160, 205), (25, 8), 0, 0, 180, (70, 50, 50), 2)
    return img


def _make_face_obj(
    bbox=(80, 70, 240, 250),
    emb_v1=None,
    det_score: float = 0.95,
    yaw_shift: float = 0.0,
    pitch_shift: float = 0.0,
    tag: str = "person",
):
    emb = unit(1) if emb_v1 is None else np.asarray(emb_v1, dtype=np.float32)
    f = FakeFace(bbox, emb, det_score=det_score)
    x1, y1, x2, y2 = bbox
    w, h = x2 - x1, y2 - y1
    f.kps = np.asarray(
        [
            [x1 + 0.30 * w, y1 + 0.35 * h],
            [x1 + 0.70 * w, y1 + 0.35 * h],
            [x1 + (0.50 + yaw_shift) * w, y1 + (0.55 + pitch_shift) * h],
            [x1 + 0.35 * w, y1 + 0.75 * h],
            [x1 + 0.65 * w, y1 + 0.75 * h],
        ],
        dtype=np.float32,
    )
    f._tag = tag
    return f


def _write_synthetic_video(path: Path, n_frames: int = 8, w: int = 256, h: int = 256, fps: float = 8.0) -> None:
    tmp_mp4 = path if path.suffix.lower() == ".mp4" else path.with_suffix(".tmp.mp4")
    writer = cv2.VideoWriter(str(tmp_mp4), cv2.VideoWriter_fourcc(*"mp4v"), fps, (w, h))
    assert writer.isOpened()
    try:
        for i in range(n_frames):
            frame = _make_textured_face_image(100 + i, w=w, h=h)
            writer.write(frame)
    finally:
        writer.release()
    if tmp_mp4 != path:
        tmp_mp4.replace(path)


class _FakeGlintEmbedder:
    def __init__(self, vec_by_tag):
        self.vec_by_tag = vec_by_tag

    def embed_frame_faces(self, bgr_image, faces):
        return [self.vec_by_tag.get(getattr(f, "_tag", "person"), unit(101)) for f in faces]


class DfmTrainerUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="ag_dfm_test_")
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_probe_dfl_environment_missing_mock_and_real(self):
        missing = dt.probe_dfl_environment(self.root / "nope")
        self.assertFalse(missing.ready)
        self.assertIsNone(missing.python_exe)

        mock_root = self.root / "dfl_mock"
        (mock_root / "_internal" / "DeepFaceLab").mkdir(parents=True)
        self.assertFalse(dt.probe_dfl_environment(mock_root).ready)

        main_py = mock_root / "_internal" / "DeepFaceLab" / "main.py"
        main_py.write_text("# mock", encoding="utf-8")
        self.assertFalse(dt.probe_dfl_environment(mock_root).ready)

        py_exe = mock_root / "_internal" / "python-3.6.8" / "python.exe"
        py_exe.parent.mkdir(parents=True)
        py_exe.write_bytes(b"exe")
        ready = dt.probe_dfl_environment(mock_root)
        self.assertTrue(ready.ready)
        self.assertEqual(ready.python_exe, py_exe)
        self.assertEqual(ready.main_py, main_py)

        # Read-only smoke check on the workspace's vendored DeepFaceLab_NVIDIA_RTX3000_series
        real_env = dt.probe_dfl_environment()
        self.assertTrue(real_env.ready, real_env.reason)
        self.assertTrue(real_env.python_exe.is_file())
        self.assertTrue(real_env.main_py.is_file())

    def test_presets_and_commands_and_progress_parsing(self):
        for key in ("amp_128", "amp_192", "amp_224", "saehd_192", "saehd_224"):
            self.assertIn(key, dt.DFL_PRESETS)
            self.assertLessEqual(dt.DFL_PRESETS[key]["batch_size"], 8)
            self.assertLessEqual(dt.DFL_PRESETS[key]["ae_dims"], 224)

        p = dt.resolve_dfl_preset("amp", 192)
        self.assertEqual(p["batch_size"], 4)
        self.assertEqual(p["model_class"], "AMP")
        with self.assertRaises(ValueError):
            dt.resolve_dfl_preset("quick96", 192)
        with self.assertRaises(ValueError):
            dt.resolve_dfl_preset("amp", 512)

        env = dt.DflEnvironment(
            True,
            self.root / "python.exe",
            self.root / "DeepFaceLab" / "main.py",
            "ready",
        )
        src_dir = self.root / "src"
        dst_dir = self.root / "dst"
        model_dir = self.root / "model"

        amp_cmd = dt.build_dfl_train_command(
            env, model_dir, src_dir, dst_dir, architecture="amp", resolution=192, model_name="alice"
        )
        self.assertEqual(amp_cmd[2], "train")
        self.assertIn("--no-preview", amp_cmd)
        self.assertIn("--silent-start", amp_cmd)
        self.assertEqual(amp_cmd[amp_cmd.index("--model") + 1], "AMP")
        self.assertEqual(amp_cmd[amp_cmd.index("--force-model-name") + 1], "alice")

        saehd_cmd = dt.build_dfl_train_command(
            env, model_dir, src_dir, dst_dir, architecture="saehd", resolution=224, batch_size=2, model_name="bob"
        )
        self.assertEqual(saehd_cmd[saehd_cmd.index("--model") + 1], "SAEHD")
        self.assertEqual(saehd_cmd[saehd_cmd.index("--force-model-name") + 1], "bob")

        exp_amp = dt.build_dfl_export_command(env, model_dir, architecture="amp", model_name="alice")
        self.assertEqual(exp_amp[2], "exportdfm")
        self.assertEqual(exp_amp[exp_amp.index("--model") + 1], "AMP")

        exp_saehd = dt.build_dfl_export_command(env, model_dir, architecture="saehd", model_name="bob")
        self.assertEqual(exp_saehd[exp_saehd.index("--model") + 1], "SAEHD")

        p1 = dt.parse_dfl_progress_line("[14:22:01][#001250][0412ms][0.2345][0.1987]")
        self.assertEqual(p1, {"iteration": 1250, "step_time_ms": 412.0, "src_loss": 0.2345, "dst_loss": 0.1987})

        p2 = dt.parse_dfl_progress_line("[00:05:10][#000012][1.5000s][0.8800][0.7700]")
        self.assertEqual(p2, {"iteration": 12, "step_time_ms": 1500.0, "src_loss": 0.88, "dst_loss": 0.77})

        self.assertIsNone(dt.parse_dfl_progress_line("Saving...."))

    def test_build_dfm_faceset_dual_purity_dedup_and_min_guard(self):
        anchor_v1 = unit(10)
        anchor_v2 = unit(20)
        intruder_v1 = unit(99)
        intruder_v2 = unit(88)

        img_paths = []
        face_map = {}
        # 10 valid distinct poses of target person (cosine >= 0.65 to anchor_v1, < 0.965 to each other)
        for i in range(10):
            p = self.root / f"valid_{i:02d}.png"
            cv2.imwrite(str(p), _make_textured_face_image(1000 + i))
            img_paths.append(p)
            emb = anchor_v1 * 0.80 + unit(200 + i) * 0.60
            emb = emb / np.linalg.norm(emb)
            yaw = -0.15 if i < 3 else (0.15 if i < 6 else 0.0)
            face_map[p.name] = [_make_face_obj(emb_v1=emb, yaw_shift=yaw, tag="target")]

        # 2 near-duplicates of valid_00 (cosine > 0.99 to valid_00 -> must be deduplicated)
        for j in range(2):
            p = self.root / f"dup_{j:02d}.png"
            cv2.imwrite(str(p), _make_textured_face_image(2000 + j))
            img_paths.append(p)
            emb0 = face_map["valid_00.png"][0].normed_embedding
            face_map[p.name] = [_make_face_obj(emb_v1=emb0, tag="target")]

        # 1 ArcFace intruder
        p_intr1 = self.root / "intruder_arc.png"
        cv2.imwrite(str(p_intr1), _make_textured_face_image(3001))
        img_paths.append(p_intr1)
        face_map[p_intr1.name] = [_make_face_obj(emb_v1=intruder_v1, tag="intruder_arc")]

        # 1 GlintR100 intruder (passes ArcFace, fails GlintR100!)
        p_intr2 = self.root / "intruder_glint.png"
        cv2.imwrite(str(p_intr2), _make_textured_face_image(3002))
        img_paths.append(p_intr2)
        face_map[p_intr2.name] = [_make_face_obj(emb_v1=anchor_v1, tag="intruder_glint")]

        # 1 tiny face (< min_face_px=96)
        p_small = self.root / "small.png"
        cv2.imwrite(str(p_small), _make_textured_face_image(3003))
        img_paths.append(p_small)
        face_map[p_small.name] = [_make_face_obj(bbox=(10, 10, 60, 60), emb_v1=anchor_v1, tag="target")]

        # Map each image back by hashing its pixel header or sequential order
        by_bytes = {cv2.imread(str(p)).tobytes(): face_map[p.name] for p in img_paths}
        detector = lambda img: by_bytes[img.tobytes()]
        glint = _FakeGlintEmbedder({"target": anchor_v2, "intruder_arc": intruder_v2, "intruder_glint": intruder_v2})

        out_zip = self.root / "faceset.zip"
        summary = dt.build_dfm_faceset(
            img_paths,
            out_zip,
            anchor_v1,
            anchor_embedding_v2=anchor_v2,
            min_quality=0.25,
            min_face_px=96,
            max_faces=128,
            detector=detector,
            glint_embedder=glint,
        )
        self.assertEqual(summary["faces_kept"], 10)
        self.assertEqual(summary["duplicates_removed"], 2)
        self.assertEqual(summary["faces_rejected"], 3)
        self.assertTrue(summary["glint_filtered"])
        self.assertTrue(out_zip.is_file())

        extract_dir = self.root / "extracted"
        extracted_imgs = dt.safe_extract_faceset_zip(out_zip, extract_dir)
        self.assertEqual(len(extracted_imgs), 10)
        manifest = json.loads((extract_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["faces_kept"], 10)
        self.assertEqual(manifest["output_size"], 512)
        self.assertEqual(manifest["face_type"], "whole_face")

        # Verify aligned image is 512x512 and contains DFL APP15 metadata
        sample_bytes = extracted_imgs[0].read_bytes()
        decoded = cv2.imdecode(np.frombuffer(sample_bytes, np.uint8), cv2.IMREAD_COLOR)
        self.assertEqual(decoded.shape, (512, 512, 3))
        self.assertIn(b"\xff\xef", sample_bytes)
        self.assertNotIn(b"numpy._core", sample_bytes)

        # Verify legacy NumPy 2.x APP15 pickle metadata is repaired cleanly
        legacy_jpg = self.root / "legacy_np2.jpg"
        raw_np2 = sample_bytes.replace(b"numpy.core.", b"numpy._core.")
        # Re-encode APP15 segment length to simulate a valid NumPy 2.x DFL JPEG
        if raw_np2 != sample_bytes:
            import struct
            idx = sample_bytes.index(b"\xff\xef")
            old_len = struct.unpack(">H", sample_bytes[idx + 2 : idx + 4])[0]
            old_payload = sample_bytes[idx + 4 : idx + 2 + old_len]
            np2_payload = old_payload.replace(b"numpy.core.", b"numpy._core.")
            rebuilt = (
                sample_bytes[: idx + 2]
                + struct.pack(">H", len(np2_payload) + 2)
                + np2_payload
                + sample_bytes[idx + 2 + old_len :]
            )
            legacy_jpg.write_bytes(rebuilt)
            self.assertTrue(dt._repair_dfl_jpeg_numpy_pickle(legacy_jpg))
            repaired_bytes = legacy_jpg.read_bytes()
            self.assertNotIn(b"numpy._core", repaired_bytes)
            self.assertTrue(dt._has_dfl_app15(repaired_bytes))

        # Minimum 8-face guard
        with self.assertRaises(ValueError):
            dt.build_dfm_faceset(
                img_paths[:5],
                self.root / "too_few.zip",
                anchor_v1,
                anchor_embedding_v2=anchor_v2,
                min_quality=0.25,
                detector=detector,
                glint_embedder=glint,
            )

    def test_safe_extract_faceset_zip_rejects_traversal_symlinks_and_bad_exts(self):
        bad_zip_traversal = self.root / "traversal.zip"
        with zipfile.ZipFile(bad_zip_traversal, "w") as zf:
            zf.writestr("../escape.jpg", b"nope")
        with self.assertRaises(ValueError):
            dt.safe_extract_faceset_zip(bad_zip_traversal, self.root / "out1")

        bad_zip_ext = self.root / "bad_ext.zip"
        with zipfile.ZipFile(bad_zip_ext, "w") as zf:
            zf.writestr("evil.py", b"print('hi')")
        with self.assertRaises(ValueError):
            dt.safe_extract_faceset_zip(bad_zip_ext, self.root / "out2")

        bad_zip_sym = self.root / "symlink.zip"
        with zipfile.ZipFile(bad_zip_sym, "w") as zf:
            info = zipfile.ZipInfo("0000.jpg")
            info.external_attr = (0o120777 << 16)
            zf.writestr(info, b"/etc/passwd")
        with self.assertRaises(ValueError):
            dt.safe_extract_faceset_zip(bad_zip_sym, self.root / "out3")


class DfmStudioApiTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="ag_dfm_api_")
        self.ctx = make_test_context(Path(self.tmp.name), blob_cache_bytes=16 * 1024 * 1024)
        self.ctx.probe.value["engines"]["dfm_train"] = True
        self.ctx.probe.value["engines"]["dfm_blob_upload"] = True
        self.ctx.probe.value["engines"]["reface_video_v2"] = True
        self.client = TestClient(create_app(self.ctx))
        self.device = self.ctx.auth.add_device("Phone")
        self.headers = {"Authorization": "Bearer " + self.device["token"]}
        self.spec = yaml.safe_load(SPEC_PATH.read_text(encoding="utf-8"))

    def tearDown(self):
        self.ctx.studio_jobs.close()
        self.ctx.video_jobs.close()
        self.client.close()
        self.tmp.cleanup()

    def _upload(self, data: bytes) -> str:
        sha = hashlib.sha256(data).hexdigest()
        r = self.client.put(f"/v1/blobs/{sha}", content=data, headers=self.headers)
        self.assertIn(r.status_code, (201, 204), r.text)
        return sha

    def _wait(self, job_id: str, states=("completed", "failed", "paused")) -> dict:
        deadline = time.monotonic() + 10.0
        while time.monotonic() < deadline:
            r = self.client.get(f"/v1/jobs/{job_id}", headers=self.headers)
            self.assertEqual(r.status_code, 200, r.text)
            body = r.json()
            if body["status"] in states:
                return body
            time.sleep(0.01)
        self.fail(f"Job {job_id} did not reach {states}")

    def _validate_jobcreate_schema(self, payload: dict) -> list:
        root = {"$ref": "#/components/schemas/JobCreate", "components": self.spec["components"]}
        return list(Draft202012Validator(root).iter_errors(payload))

    def test_validate_dfm_job_and_openapi_contract(self):
        caps = self.ctx.probe.snapshot()
        sha_img = "a" * 64
        sha_zip = "b" * 64
        sha_vid = "c" * 64
        emb = encode_embedding(unit(5))

        valid_faceset = {
            "type": "build_dfm_faceset",
            "client_job_id": "dfm-fs-1",
            "inputs": {"images": [sha_img]},
            "params": {"anchor_embedding": emb, "anchor_embedding_v2": encode_embedding(unit(6)), "max_faces": 64},
        }
        validate_dfm_job(valid_faceset, caps)
        self.assertEqual(self._validate_jobcreate_schema(valid_faceset), [])

        valid_amp = {
            "type": "train_dfm",
            "client_job_id": "dfm-tr-1",
            "inputs": {"faceset": sha_zip},
            "params": {"model_name": "person_amp", "architecture": "amp", "resolution": 192, "target_iterations": 25000, "batch_size": 4},
        }
        validate_dfm_job(valid_amp, caps)
        self.assertEqual(self._validate_jobcreate_schema(valid_amp), [])

        valid_saehd = {
            "type": "train_dfm",
            "client_job_id": "dfm-tr-2",
            "inputs": {"faceset": sha_zip, "target_video": sha_vid},
            "params": {"model_name": "person_saehd", "architecture": "saehd", "resolution": 224, "target_iterations": 50000, "batch_size": 2},
        }
        validate_dfm_job(valid_saehd, caps)
        self.assertEqual(self._validate_jobcreate_schema(valid_saehd), [])

        # SAEHD without target_video must fail both validator and OpenAPI schema
        bad_saehd = {
            "type": "train_dfm",
            "client_job_id": "dfm-tr-bad",
            "inputs": {"faceset": sha_zip},
            "params": {"model_name": "person_saehd", "architecture": "saehd"},
        }
        with self.assertRaises(ApiError):
            validate_dfm_job(bad_saehd, caps)
        self.assertGreater(len(self._validate_jobcreate_schema(bad_saehd)), 0)

        # Invalid model_name, bad resolution, out-of-range iterations
        for bad in (
            {**valid_amp, "params": {"model_name": "../bad"}},
            {**valid_amp, "params": {"model_name": "ok", "resolution": 512}},
            {**valid_amp, "params": {"model_name": "ok", "target_iterations": 500}},
            {**valid_amp, "params": {"model_name": "ok", "batch_size": 32}},
            {**valid_faceset, "inputs": {"images": []}},
            {**valid_faceset, "params": {"anchor_embedding": "bad"}},
        ):
            with self.assertRaises(ApiError):
                validate_dfm_job(bad, caps)

        # 409 engine_unavailable when dfm_train is False
        off_caps = json.loads(json.dumps(caps))
        off_caps["engines"]["dfm_train"] = False
        with self.assertRaises(ApiError) as cm:
            validate_dfm_job(valid_amp, off_caps)
        self.assertEqual(cm.exception.status, 409)
        self.assertEqual(cm.exception.code, "engine_unavailable")

    def test_studio_lifecycle_build_faceset_and_train_dfm_pause_resume(self):
        # Build a real valid zip blob to upload as faceset for train_dfm
        zip_buf = io.BytesIO()
        sample_img = np.zeros((512, 512, 3), dtype=np.uint8)
        ok, jpg_buf = cv2.imencode(".jpg", sample_img)
        self.assertTrue(ok)
        with zipfile.ZipFile(zip_buf, "w") as zf:
            for i in range(8):
                zf.writestr(f"{i:04d}.jpg", jpg_buf.tobytes())
        faceset_bytes = zip_buf.getvalue()
        faceset_sha = self._upload(faceset_bytes)
        img_sha = self._upload(jpg_buf.tobytes())

        # 1. build_dfm_faceset through StudioJobs
        def fake_build_faceset(inputs, out_zip, anchor_v1, **kwargs):
            Path(out_zip).write_bytes(faceset_bytes)
            return {
                "faces_kept": 8,
                "faces_rejected": 1,
                "duplicates_removed": 0,
                "pose_buckets": {"frontal": 8},
                "glint_filtered": True,
                "output_zip": str(out_zip),
            }

        with patch("dfm_trainer.build_dfm_faceset", side_effect=fake_build_faceset):
            r = self.client.post(
                "/v1/jobs",
                json={
                    "type": "build_dfm_faceset",
                    "client_job_id": "fs-job-1",
                    "inputs": {"images": [img_sha]},
                    "params": {"anchor_embedding": encode_embedding(unit(1)), "anchor_embedding_v2": encode_embedding(unit(2))},
                },
                headers=self.headers,
            )
            self.assertEqual(r.status_code, 201, r.text)
            fs_id = r.json()["job_id"]
            fs_done = self._wait(fs_id)
            self.assertEqual(fs_done["status"], "completed", fs_done)
            manifest = self.client.get(f"/v1/jobs/{fs_id}/result", headers=self.headers).json()
            self.assertEqual(manifest["files"][0]["name"], "dfm_faceset.zip")
            self.assertEqual(manifest["files"][0]["mime"], "application/zip")
            dl_fs = self.client.get(f"/v1/jobs/{fs_id}/result/dfm_faceset.zip", headers=self.headers)
            self.assertEqual(dl_fs.status_code, 200)
            self.assertEqual(dl_fs.content, faceset_bytes)
            self.assertEqual(self.client.delete(f"/v1/jobs/{fs_id}", headers=self.headers).status_code, 204)

        # 2. train_dfm with pause + resume through StudioJobs and real run_dfm_training orchestration
        mock_env = dt.DflEnvironment(True, Path(self.tmp.name) / "python.exe", Path(self.tmp.name) / "main.py", "ready")
        pause_gate = threading.Event()
        train_runs = []

        def fake_runner(cmd, *, cwd, env_vars, stdin_text, on_line, stopped, stop_when_reached):
            if cmd[2] == "train":
                train_runs.append(list(cmd))
                model_dir = Path(cmd[cmd.index("--model-dir") + 1])
                if len(train_runs) == 1:
                    on_line("[12:00:00][#000500][0250ms][0.4500][0.4200]")
                    (model_dir / "alice_AMP_data.dat").write_bytes(pickle.dumps({"iter": 500}))
                    pause_gate.set()
                    while not stopped():
                        time.sleep(0.01)
                    return 0
                # Resumed run sees prior checkpoint inside work_dir/model!
                self.assertTrue((model_dir / "alice_AMP_data.dat").is_file())
                on_line("[12:01:00][#001000][0220ms][0.2100][0.1900]")
                on_line("Reached target iteration.")
                return 0
            if cmd[2] == "exportdfm":
                model_dir = Path(cmd[cmd.index("--model-dir") + 1])
                (model_dir / "alice_AMP_model.dfm").write_bytes(b"FAKE_DFM_ONNX_BYTES")
                return 0
            return 1

        orig_run_training = dt.run_dfm_training

        def patched_run_training(fz, out_dfm, params, **kwargs):
            kwargs["env"] = mock_env
            kwargs["runner"] = fake_runner
            return orig_run_training(fz, out_dfm, params, **kwargs)

        with patch("dfm_trainer.run_dfm_training", side_effect=patched_run_training):
            r = self.client.post(
                "/v1/jobs",
                json={
                    "type": "train_dfm",
                    "client_job_id": "tr-job-1",
                    "inputs": {"faceset": faceset_sha},
                    "params": {"model_name": "alice", "architecture": "amp", "resolution": 192, "target_iterations": 1000, "batch_size": 4},
                },
                headers=self.headers,
            )
            self.assertEqual(r.status_code, 201, r.text)
            tr_id = r.json()["job_id"]
            self.assertTrue(pause_gate.wait(timeout=5.0))
            stop_resp = self.client.post(f"/v1/jobs/{tr_id}/stop", headers=self.headers)
            self.assertEqual(stop_resp.status_code, 200)
            paused = self._wait(tr_id, states=("paused",))
            self.assertEqual(paused["status"], "paused")

            res_resp = self.client.post(f"/v1/jobs/{tr_id}/resume", headers=self.headers)
            self.assertEqual(res_resp.status_code, 200)
            done = self._wait(tr_id, states=("completed", "failed"))
            self.assertEqual(done["status"], "completed", done)
            self.assertEqual(len(train_runs), 2)

            manifest = self.client.get(f"/v1/jobs/{tr_id}/result", headers=self.headers).json()
            self.assertEqual(manifest["files"][0]["name"], "model.dfm")
            self.assertEqual(manifest["files"][0]["mime"], "application/octet-stream")
            dl = self.client.get(f"/v1/jobs/{tr_id}/result/model.dfm", headers=self.headers)
            self.assertEqual(dl.status_code, 200)
            self.assertEqual(dl.content, b"FAKE_DFM_ONNX_BYTES")
            self.assertEqual(manifest["files"][0]["sha256"], hashlib.sha256(dl.content).hexdigest())
            self.assertEqual(self.client.delete(f"/v1/jobs/{tr_id}", headers=self.headers).status_code, 204)

    def test_private_dfm_blob_validation_contract_and_runner_v2_wiring(self):
        caps = self.ctx.probe.snapshot()
        target_sha = "1" * 64
        dfm_sha = "2" * 64

        # Valid reface_video with inputs.dfm and empty/omitted source_faces
        for params in ({}, {"source_faces": []}, {"pipeline_version": "v2", "color_transfer": "mkl"}):
            body = {
                "type": "reface_video",
                "client_job_id": "dfm-blob-1",
                "inputs": {"target": target_sha, "dfm": dfm_sha},
                "params": params,
            }
            validate_reface(body, caps)
            self.assertEqual(self._validate_jobcreate_schema(body), [])

        # Reject both inputs.dfm and params.dfm_model
        both = {
            "type": "reface_video",
            "client_job_id": "dfm-blob-both",
            "inputs": {"target": target_sha, "dfm": dfm_sha},
            "params": {"dfm_model": "RTM_WF_224"},
        }
        with self.assertRaises(ApiError):
            validate_reface(both, caps)
        self.assertGreater(len(self._validate_jobcreate_schema(both)), 0)

        # Reject inputs.dfm on legacy type
        legacy = {
            "type": "reface_image_v3",
            "client_job_id": "dfm-blob-legacy",
            "inputs": {"target": target_sha, "dfm": dfm_sha},
            "params": {"source_faces": []},
        }
        with self.assertRaises(ApiError):
            validate_reface(legacy, caps)
        self.assertGreater(len(self._validate_jobcreate_schema(legacy)), 0)

        # Reject identity_boost / swapper with inputs.dfm
        with self.assertRaises(ApiError):
            validate_reface(
                {
                    "type": "reface_video",
                    "client_job_id": "dfm-blob-boost",
                    "inputs": {"target": target_sha, "dfm": dfm_sha},
                    "params": {"identity_boost": 0.4},
                },
                caps,
            )

        # Verify reface_runner passes directory/input.dfm into RefaceVideoV2Engine
        job_dir = Path(self.tmp.name) / "runner_v2_dfm"
        job_dir.mkdir(parents=True)
        vid_path = job_dir / "input.target"
        _write_synthetic_video(vid_path, n_frames=6)
        (job_dir / "input.dfm").write_bytes(b"PRIVATE_DFM_BYTES")

        captured = {}

        class _FakeV2Engine:
            def __init__(self, **kwargs):
                captured.update(kwargs)

            def reface_video(self, target_path, faceset, **kwargs):
                part = job_dir / "render" / "part.mp4"
                part.parent.mkdir(parents=True, exist_ok=True)
                _write_synthetic_video(part, n_frames=6)
                kwargs["progress_callback"](6, 6)
                return SimpleNamespace(
                    success=True,
                    output_path=str(part),
                    message="ok",
                    faces_swapped=6,
                    details={"pipeline_version": "v2", "faces_swapped": 6},
                )

            def unload(self):
                pass

        job = {
            "type": "reface_video",
            "params": {"pipeline_version": "v2", "color_transfer": "mkl"},
        }
        with patch("reface_video_v2_engine.RefaceVideoV2Engine", _FakeV2Engine), patch(
            "ffmpeg_utils.mux_audio", return_value=False
        ):
            meta = run_reface(job, job_dir, lambda *a, **kw: None, lambda: False)

        self.assertEqual(captured.get("dfm_path"), str(job_dir / "input.dfm"))
        self.assertTrue((job_dir / "result.mp4").is_file())
        self.assertEqual(meta["faces_swapped"], 6)

        # Verify CapabilityProbe reports dfm_train and dfm_blob_upload
        probe = CapabilityProbe(Path(__file__).resolve().parent)
        engines = probe.engines()
        self.assertIn("dfm_train", engines)
        self.assertIsInstance(engines["dfm_train"], bool)
        self.assertIs(engines["dfm_blob_upload"], True)

    def test_amp_generic_dst_prealigned_raw_and_fallback(self):
        root = Path(self.tmp.name)
        # Build a valid source faceset zip with 8 faces
        src_zip = root / "src_faceset.zip"
        with zipfile.ZipFile(src_zip, "w") as zf:
            for i in range(8):
                img = _make_textured_face_image(500 + i)
                lm68 = dt._synthesize_68_landmarks(512)
                zf.writestr(f"src_{i:04d}.jpg", dt._encode_dfl_jpeg(img, lm68, f"src_{i:04d}.jpg"))

        env = dt.DflEnvironment(True, root / "py.exe", root / "main.py", "ready")

        def _fake_runner(cmd, *, cwd, env_vars, stdin_text, on_line, stopped=None, stop_when_reached=None):
            if cmd[2] == "train":
                on_line("[12:00:00][#001000][0100ms][0.2000][0.2100]")
                return 0
            if cmd[2] == "exportdfm":
                m_dir = Path(cmd[cmd.index("--model-dir") + 1])
                (m_dir / "alice_AMP_model.dfm").write_bytes(b"DFM_OK")
                return 0
            return 1

        # Case 1: Pre-aligned DFL JPEGs in dfm_generic_dst -> copied directly, zero detector calls
        prealigned_dir = root / "generic_prealigned"
        prealigned_dir.mkdir()
        for i in range(10):
            img = _make_textured_face_image(700 + i)
            lm68 = dt._synthesize_68_landmarks(512)
            (prealigned_dir / f"celeb_{i:03d}.jpg").write_bytes(dt._encode_dfl_jpeg(img, lm68, f"celeb_{i:03d}.jpg"))

        detector_called = []
        work1 = root / "work_prealigned"
        res1 = dt.run_dfm_training(
            src_zip,
            root / "out1.dfm",
            {"model_name": "alice", "architecture": "amp", "resolution": 192, "target_iterations": 1000},
            generic_dst_dir=prealigned_dir,
            detector=lambda img: detector_called.append(True) or [],
            env=env,
            work_dir=work1,
            runner=_fake_runner,
        )
        self.assertTrue(res1["used_generic_dst"])
        self.assertEqual(res1["generic_dst_count"], 10)
        self.assertNotIn("warnings", res1)
        self.assertEqual(detector_called, [])
        dst_files1 = sorted((work1 / "data_dst" / "aligned").glob("*.jpg"))
        self.assertEqual(len(dst_files1), 10)
        self.assertTrue(all(p.name.startswith("generic_") for p in dst_files1))

        # Case 2: Raw photos in dfm_generic_dst -> auto-detected & aligned with DFL APP15 metadata
        raw_dir = root / "generic_raw"
        raw_dir.mkdir()
        for i in range(9):
            cv2.imwrite(str(raw_dir / f"raw_{i:03d}.png"), _make_textured_face_image(800 + i))

        work2 = root / "work_raw"
        res2 = dt.run_dfm_training(
            src_zip,
            root / "out2.dfm",
            {"model_name": "alice", "architecture": "amp", "resolution": 192, "target_iterations": 1000},
            generic_dst_dir=raw_dir,
            detector=lambda img: [_make_face_obj()],
            env=env,
            work_dir=work2,
            runner=_fake_runner,
        )
        self.assertTrue(res2["used_generic_dst"])
        self.assertEqual(res2["generic_dst_count"], 9)
        self.assertNotIn("warnings", res2)
        dst_files2 = sorted((work2 / "data_dst" / "aligned").glob("*.jpg"))
        self.assertEqual(len(dst_files2), 9)
        self.assertTrue(all(dt._has_dfl_app15(p.read_bytes()) for p in dst_files2))

        # Case 3: Missing/empty dfm_generic_dst -> safe fallback to src + warning
        empty_dir = root / "generic_empty"
        empty_dir.mkdir()
        work3 = root / "work_empty"
        res3 = dt.run_dfm_training(
            src_zip,
            root / "out3.dfm",
            {"model_name": "alice", "architecture": "amp", "resolution": 192, "target_iterations": 1000},
            generic_dst_dir=empty_dir,
            env=env,
            work_dir=work3,
            runner=_fake_runner,
        )
        self.assertFalse(res3["used_generic_dst"])
        self.assertEqual(res3["generic_dst_count"], 0)
        self.assertIn("warnings", res3)
        self.assertIn("dfm_generic_dst", res3["warnings"][0])


if __name__ == "__main__":
    unittest.main(verbosity=2)
