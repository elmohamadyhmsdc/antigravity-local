"""CPU-only unit and contract tests for Photo Reface 2.0 and Face-Only LoRA dataset mode."""

import base64
import hashlib
import os
import tempfile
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

from face_masking import REGIONS
from lora_dataset import build_caption, extract_face_and_body_crop
from mobile_api.app import create_app
from mobile_api.artifact_jobs import run_artifact, validate_artifact
from mobile_api.engines import CapabilityProbe
from mobile_api.errors import ApiError
from mobile_api.schemas import encode_embedding
from mobile_api.studio_jobs import validate_reface_photo_lora
from mobile_api.testing import FakeFace, make_test_context, unit
import reface_photo_diffusion as rpd


SPEC_PATH = Path(__file__).resolve().parent / "mobile_api" / "contract" / "openapi.yaml"


class _FakeMasker:
    """Synthetic BiSeNet + XSeg masker for deterministic CPU tests."""

    def __init__(self, seg_map, occ_map=None):
        self._seg = seg_map
        self._occ = occ_map

    def segment(self, crop_bgr):
        h, w = crop_bgr.shape[:2]
        return cv2.resize(self._seg, (w, h), interpolation=cv2.INTER_NEAREST)

    def occlusion_mask(self, crop_bgr):
        if self._occ is None:
            return None
        h, w = crop_bgr.shape[:2]
        return cv2.resize(self._occ, (w, h), interpolation=cv2.INTER_LINEAR)


class RefacePhotoLoraTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="ag_photo_lora_")
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def _make_model_dir(self, rel_path: str):
        model_dir = self.root / rel_path
        (model_dir / "unet").mkdir(parents=True, exist_ok=True)
        (model_dir / "vae").mkdir(parents=True, exist_ok=True)
        (model_dir / "text_encoder").mkdir(parents=True, exist_ok=True)
        (model_dir / "model_index.json").write_text("{}", encoding="utf-8")
        (model_dir / "unet" / "diffusion_pytorch_model.safetensors").write_bytes(b"u")
        (model_dir / "vae" / "diffusion_pytorch_model.safetensors").write_bytes(b"v")
        (model_dir / "text_encoder" / "model.safetensors").write_bytes(b"t")
        return model_dir

    def test_model_resolution_and_ready_probe(self):
        self.assertIsNone(rpd.photo_lora_inpaint_model(self.root))
        self.assertFalse(rpd.ready(self.root))

        v5 = self._make_model_dir("models/undress/Uminosachi--realisticVisionV51_v51VAE-inpainting")
        self.assertEqual(rpd.photo_lora_inpaint_model(self.root), v5)

        v6 = self._make_model_dir("models/undress/andregn--Realistic_Vision_V6.0-inpainting")
        self.assertEqual(rpd.photo_lora_inpaint_model(self.root), v6)

        venv_py = self.root / "venv_ai" / "Scripts" / "python.exe"
        venv_py.parent.mkdir(parents=True, exist_ok=True)
        venv_py.write_bytes(b"exe")

        fake_home = self.root / "home"
        buffalo = fake_home / ".insightface" / "models" / "buffalo_l"
        buffalo.mkdir(parents=True, exist_ok=True)
        (buffalo / "det_10g.onnx").write_bytes(b"d")
        with patch("pathlib.Path.home", return_value=fake_home):
            self.assertFalse(rpd.ready(self.root))
            (buffalo / "w600k_r50.onnx").write_bytes(b"w")
            self.assertTrue(rpd.ready(self.root))

    def test_prepare_crop_padding_and_bit_identical_composite(self):
        rng = np.random.default_rng(42)
        orig = rng.integers(0, 255, (600, 800, 3), dtype=np.uint8)

        # Centered face: no border padding
        crop_c, rect_c, pad_c = rpd.prepare_face_inpaint_crop(orig, (320, 220, 440, 360))
        self.assertEqual(crop_c.shape, (768, 768, 3))
        self.assertEqual(pad_c, (0, 0, 0, 0))

        # Edge face: requires border padding
        crop_e, rect_e, pad_e = rpd.prepare_face_inpaint_crop(orig, (5, 10, 125, 140))
        self.assertEqual(crop_e.shape, (768, 768, 3))
        self.assertGreater(pad_e[0], 0)
        self.assertGreater(pad_e[1], 0)
        self.assertEqual(rect_e[0], 0)
        self.assertEqual(rect_e[1], 0)

        # Fallback mask + bit-identical preservation outside mask
        inpaint_u8, alpha_f32 = rpd.build_jawline_face_mask(crop_e, masker=None, mask_expand=0.22)
        self.assertEqual(inpaint_u8.shape, (768, 768))
        self.assertEqual(alpha_f32.shape, (768, 768))
        self.assertTrue(np.all(alpha_f32[inpaint_u8 == 0] == 0.0))

        # Generated image differs sharply inside and outside mask
        generated = np.full_like(crop_e, 250)
        composited = rpd.composite_inpaint_result(orig, generated, alpha_f32, rect_e, pad_e)
        self.assertEqual(composited.shape, orig.shape)
        # Pixels outside crop_rect_xyxy must be bit-identical
        self.assertTrue(np.array_equal(composited[:, rect_e[2]:], orig[:, rect_e[2]:]))
        self.assertTrue(np.array_equal(composited[rect_e[3]:, :], orig[rect_e[3]:, :]))
        # Bottom-right corner of the edge crop (outside ellipse mask) must also be bit-identical
        self.assertTrue(np.array_equal(composited[rect_e[3] - 5:rect_e[3], rect_e[2] - 5:rect_e[2]],
                                       orig[rect_e[3] - 5:rect_e[3], rect_e[2] - 5:rect_e[2]]))
        # Center of face must be modified
        self.assertFalse(np.array_equal(composited[60:80, 50:70], orig[60:80, 50:70]))

    def test_jawline_expansion_and_xseg_occluder_subtraction(self):
        crop = np.full((256, 256, 3), 120, dtype=np.uint8)
        seg = np.zeros((256, 256), dtype=np.uint8)
        seg[80:160, 80:160] = REGIONS["skin"]
        seg[60:80, 80:160] = REGIONS["hair"]  # hair above forehead should stay excluded
        occ = np.ones((256, 256), dtype=np.float32)
        occ[110:150, 100:140] = 0.0  # simulated hand/glasses occluding lower face

        masker = _FakeMasker(seg, occ)
        mask_no_occ, alpha_no_occ = rpd.build_jawline_face_mask(crop, masker=masker, mask_expand=0.22, use_occluder=False)
        mask_occ, alpha_occ = rpd.build_jawline_face_mask(crop, masker=masker, mask_expand=0.22, use_occluder=True)

        # Jawline dilated below y=160 (into chin/neck area)
        self.assertEqual(mask_no_occ[168, 120], 255)
        # Hair outside face contour stays excluded
        self.assertEqual(mask_no_occ[70, 120], 0)
        # Occluded center becomes 0 when use_occluder=True
        self.assertEqual(mask_no_occ[130, 120], 255)
        self.assertEqual(mask_occ[130, 120], 0)
        self.assertEqual(float(alpha_occ[130, 120]), 0.0)

        # Verify occluded pixels remain bit-identical in composite
        orig = np.random.default_rng(7).integers(0, 255, (512, 512, 3), dtype=np.uint8)
        crop_768, rect, pad = rpd.prepare_face_inpaint_crop(orig, (160, 160, 320, 320))
        _, alpha_768 = rpd.build_jawline_face_mask(crop_768, masker=masker, mask_expand=0.22, use_occluder=True)
        generated = np.zeros_like(crop_768)
        comp = rpd.composite_inpaint_result(orig, generated, alpha_768, rect, pad)
        # Center of occluded patch in original coords corresponds to (240, 240) region
        # Check every pixel where resized alpha == 0 is bit-identical
        rw, rh = rect[2] - rect[0], rect[3] - rect[1]
        alpha_patch = cv2.resize(alpha_768, (rw, rh), interpolation=cv2.INTER_LINEAR)
        orig_patch = orig[rect[1]:rect[3], rect[0]:rect[2]]
        comp_patch = comp[rect[1]:rect[3], rect[0]:rect[2]]
        zero_mask = alpha_patch == 0.0
        self.assertTrue(np.any(zero_mask))
        self.assertTrue(np.array_equal(comp_patch[zero_mask], orig_patch[zero_mask]))

    def test_run_reface_photo_lora_target_and_hybrid_swap(self):
        rng = np.random.default_rng(99)
        img = rng.integers(20, 220, (640, 640, 3), dtype=np.uint8)
        target_path = self.root / "target.png"
        lora_path = self.root / "person.safetensors"
        out_path = self.root / "out.png"
        lora_path.write_bytes(b"lora")
        cv2.imwrite(str(target_path), img)

        f1 = FakeFace((100, 100, 220, 240), unit(1))
        f2 = FakeFace((380, 200, 500, 340), unit(2))
        seen_payloads = []
        swap_calls = []

        def fake_worker(payload):
            seen_payloads.append(payload)
            arr = cv2.imdecode(np.frombuffer(base64.b64decode(payload["crop_png_b64"]), np.uint8), cv2.IMREAD_COLOR)
            # Modify inside face center
            arr[250:500, 250:500] = 240
            ok, buf = cv2.imencode(".png", arr)
            self.assertTrue(ok)
            return {"ok": True, "image_png_b64": base64.b64encode(buf.tobytes()).decode("ascii")}

        def fake_swapper(crop_bgr, face, params):
            swap_calls.append(face.bbox.tolist())
            return np.full_like(crop_bgr, 111)

        meta = rpd.run_reface_photo_lora(
            target_path,
            lora_path,
            out_path,
            {
                "trigger_word": "sksalice",
                "target_faces": [{"x": 100, "y": 100, "w": 120, "h": 140}],
                "strength": 0.78,
                "steps": 24,
                "lora_scale": 0.9,
                "init_mode": "hybrid_swap",
                "seed": 123,
            },
            worker_runner=fake_worker,
            face_detector=lambda _im: [f1, f2],
            masker=_FakeMasker(np.zeros((64, 64), np.uint8)),
            swapper_init=fake_swapper,
        )
        self.assertTrue(out_path.is_file())
        self.assertEqual(meta["engine"], "reface_photo_lora")
        self.assertEqual(meta["faces_swapped"], 1)
        self.assertEqual(meta["init_mode"], "hybrid_swap")
        # Hybrid swap caps effective strength at min(0.78, 0.58) == 0.58
        self.assertAlmostEqual(meta["strength"], 0.58)
        self.assertEqual(len(swap_calls), 1)
        self.assertEqual(len(seen_payloads), 1)
        self.assertAlmostEqual(seen_payloads[0]["strength"], 0.58)

        # Unselected second face region must remain bit-identical to original
        written = cv2.imread(str(out_path))
        self.assertTrue(np.array_equal(written[200:340, 380:500], img[200:340, 380:500]))

    def test_dataset_mode_face_only_crops_captions_and_artifact_validation(self):
        img = np.full((600, 800, 3), 130, dtype=np.uint8)
        src_path = self.root / "photo.jpg"
        cv2.imwrite(str(src_path), img)
        rec = {
            "source_path": str(src_path),
            "bbox_x": 300,
            "bbox_y": 150,
            "bbox_width": 100,
            "bbox_height": 120,
            "quality_score": 0.9,
        }
        extracted = extract_face_and_body_crop(rec, face_app=None, dataset_mode="face_only")
        self.assertIsNotNone(extracted["face_crop"])
        self.assertEqual(extracted["face_crop"].shape, (512, 512, 3))
        self.assertIsNone(extracted["body_crop"])
        self.assertTrue(extracted["skipped_body"])

        body_rec = {"source_path": str(src_path), "training_view": "confirmed_body", "quality_score": 1.0}
        self.assertIsNone(extract_face_and_body_crop(body_rec, face_app=None, dataset_mode="face_only")["face_crop"])

        cap = build_caption(
            extracted["face_crop"],
            trigger_word="sksbob",
            quality_score=0.95,
            observation_tags=["three-quarter view", "bent arm"],
            dataset_mode="face_only",
        )
        self.assertIn("close-up candid portrait photo of sksbob person, natural skin texture, sharp facial features", cap)
        self.assertIn("three-quarter view", cap)
        self.assertNotIn("bent arm", cap)

        # Validation & run_artifact default enable_face_detailer=False in face_only mode
        anchor = encode_embedding(unit(1))
        caps = {"engines": {}, "lora_base_checkpoints": ["sd15_realistic_base"]}
        validate_artifact({
            "type": "build_lora_dataset",
            "params": {"trigger_word": "sksbob", "anchor_embedding": anchor, "dataset_mode": "face_only"},
            "inputs": {"images": ["a" * 64]},
        }, caps)
        with self.assertRaises(ApiError):
            validate_artifact({
                "type": "build_lora_dataset",
                "params": {"trigger_word": "sksbob", "anchor_embedding": anchor, "dataset_mode": "upper_only"},
                "inputs": {"images": ["a" * 64]},
            }, caps)

        job_dir = self.root / "job_ds"
        job_dir.mkdir()
        for i in range(5):
            (job_dir / f"input.images.{i:04d}").write_bytes(src_path.read_bytes())
        fake_face = FakeFace((300, 150, 400, 270), unit(1))
        fake_app = SimpleNamespace(get=lambda _im: [fake_face])
        ctx = SimpleNamespace(engines=SimpleNamespace(load=lambda: None, _face_app=fake_app, _body=None))
        with patch.dict(os.environ, AG_FLORENCE_CAPTIONS="0"):
            meta = run_artifact(
                {
                    "type": "build_lora_dataset",
                    "params": {"trigger_word": "sksbob", "anchor_embedding": anchor, "dataset_mode": "face_only"},
                },
                job_dir,
                lambda *a, **k: None,
                lambda: False,
                ctx,
            )
        self.assertFalse(meta["face_detailer"])
        self.assertEqual(meta["dataset_mode"], "face_only")
        self.assertEqual(meta["image_count"], 5)
        with zipfile.ZipFile(job_dir / "dataset.zip") as zf:
            names = zf.namelist()
            self.assertEqual(sum(n.endswith("_face.jpg") for n in names), 5)
            self.assertEqual(sum(n.endswith("_body.jpg") for n in names), 0)
            first_jpg = next(n for n in names if n.endswith(".jpg"))
            decoded = cv2.imdecode(np.frombuffer(zf.read(first_jpg), np.uint8), cv2.IMREAD_COLOR)
            self.assertEqual(decoded.shape, (512, 512, 3))
            txt = zf.read(first_jpg.replace(".jpg", ".txt")).decode("utf-8")
            self.assertIn("close-up candid portrait photo of sksbob person", txt)

    def test_validate_reface_photo_lora_and_openapi_schema(self):
        spec = yaml.safe_load(SPEC_PATH.read_text(encoding="utf-8"))
        validator = Draft202012Validator({"$ref": "#/components/schemas/JobCreate", "components": spec["components"]})

        caps = {"engines": {"reface_photo_lora": True}}
        sha_target = "a" * 64
        sha_lora = "b" * 64
        valid_body = {
            "client_job_id": "photo-lora-1",
            "type": "reface_photo_lora",
            "inputs": {"target": sha_target, "lora": sha_lora},
            "params": {
                "trigger_word": "sksalice",
                "strength": 0.62,
                "steps": 28,
                "lora_scale": 0.85,
                "guidance_scale": 5.5,
                "mask_expand": 0.22,
                "use_occluder": True,
                "seed": 42,
                "init_mode": "hybrid_swap",
                "target_faces": [{"x": 10, "y": 10, "w": 100, "h": 120}],
                "source_faces": [{"embedding": encode_embedding(unit(3)), "quality": 0.9}],
            },
        }
        validate_reface_photo_lora(valid_body, caps)
        self.assertEqual(list(validator.iter_errors(valid_body)), [])

        # Missing lora
        bad_inputs = {**valid_body, "inputs": {"target": sha_target}}
        with self.assertRaises(ApiError):
            validate_reface_photo_lora(bad_inputs, caps)
        self.assertTrue(list(validator.iter_errors(bad_inputs)))

        # Bad trigger word, out-of-range strength, bad steps type, bad init_mode, unknown option
        for patch_params in (
            {"trigger_word": "1bad"},
            {"trigger_word": "x"},
            {"strength": 0.1},
            {"strength": 0.99},
            {"steps": True},
            {"steps": 100},
            {"lora_scale": 2.0},
            {"guidance_scale": 0.5},
            {"mask_expand": 0.9},
            {"init_mode": "magic"},
            {"unknown_opt": 1},
        ):
            mutated = {**valid_body, "params": {**valid_body["params"], **patch_params}}
            with self.assertRaises(ApiError):
                validate_reface_photo_lora(mutated, caps)

        # Unavailable engine -> 409 engine_unavailable
        with self.assertRaises(ApiError) as err:
            validate_reface_photo_lora(valid_body, {"engines": {"reface_photo_lora": False}})
        self.assertEqual(err.exception.status, 409)
        self.assertEqual(err.exception.code, "engine_unavailable")

    def test_capability_probe_exposes_photo_lora_and_face_only(self):
        probe = CapabilityProbe(app_dir=self.root)
        with patch("photo_edit.ready", return_value=False), \
             patch("equipment_detection.model_available", return_value=False), \
             patch("mobile_api.engines.available_dfm_models", return_value=[]):
            eng = probe.engines()
        self.assertIn("reface_photo_lora", eng)
        self.assertIs(eng["reface_photo_lora"], False)
        self.assertIs(eng["lora_face_only"], True)

    def test_studio_jobs_round_trip_with_stubbed_worker(self):
        ctx = make_test_context(self.root / "ws")
        ctx.probe.value["engines"]["reface_photo_lora"] = True
        release_calls = []
        ctx.engines.unload = lambda: release_calls.append(True)

        client = TestClient(create_app(ctx))
        device = ctx.auth.add_device("Phone")
        headers = {"Authorization": "Bearer " + device["token"]}

        try:
            img = np.full((320, 320, 3), 140, dtype=np.uint8)
            ok, buf = cv2.imencode(".png", img)
            self.assertTrue(ok)
            target_bytes = buf.tobytes()
            lora_bytes = b"fake-safetensors-weights"
            sha_target = hashlib.sha256(target_bytes).hexdigest()
            sha_lora = hashlib.sha256(lora_bytes).hexdigest()

            self.assertIn(client.put(f"/v1/blobs/{sha_target}", content=target_bytes, headers=headers).status_code, (200, 201, 204))
            self.assertIn(client.put(f"/v1/blobs/{sha_lora}", content=lora_bytes, headers=headers).status_code, (200, 201, 204))

            def fake_run(target_path, lora_path, output_path, params, **kwargs):
                self.assertTrue(str(lora_path).endswith(".safetensors"))
                self.assertEqual(Path(lora_path).read_bytes(), lora_bytes)
                cv2.imwrite(str(output_path), np.full((320, 320, 3), 200, dtype=np.uint8))
                return {"engine": "reface_photo_lora", "faces_swapped": 1, "init_mode": "target",
                        "strength": 0.62, "steps": 28, "lora_scale": 0.85}

            body = {
                "client_job_id": "studio-photo-lora-1",
                "type": "reface_photo_lora",
                "inputs": {"target": sha_target, "lora": sha_lora},
                "params": {"trigger_word": "sksalice"},
            }
            with patch("reface_photo_diffusion.run_reface_photo_lora", side_effect=fake_run):
                resp = client.post("/v1/jobs", json=body, headers=headers)
                self.assertEqual(resp.status_code, 201, resp.text)
                job_id = resp.json()["job_id"]
                deadline = time.monotonic() + 5
                status = None
                while time.monotonic() < deadline:
                    status = client.get(f"/v1/jobs/{job_id}", headers=headers).json()
                    if status["status"] in ("completed", "failed"):
                        break
                    time.sleep(0.01)
                self.assertEqual(status["status"], "completed", status)

            self.assertTrue(release_calls, "scan engines should be released before GPU run")
            manifest = client.get(f"/v1/jobs/{job_id}/result", headers=headers).json()
            self.assertEqual(manifest["files"][0]["name"], "result.png")
            self.assertEqual(manifest["files"][0]["mime"], "image/png")
            dl = client.get(f"/v1/jobs/{job_id}/result/result.png", headers=headers)
            self.assertEqual(dl.status_code, 200)
            self.assertEqual(hashlib.sha256(dl.content).hexdigest(), manifest["files"][0]["sha256"])
            self.assertEqual(client.delete(f"/v1/jobs/{job_id}", headers=headers).status_code, 204)
        finally:
            ctx.studio_jobs.close()
            ctx.video_jobs.close()
            client.close()


if __name__ == "__main__":
    unittest.main()
