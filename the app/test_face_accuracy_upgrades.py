"""Tests for Phase 3 face accuracy upgrades (rotation-aware detection + Flip-TTA)."""

import unittest
from types import SimpleNamespace
from unittest.mock import patch

import cv2
import numpy as np

import analysis
import face_embedder_v2 as fv2


class FaceAccuracyUpgradesTest(unittest.TestCase):
    def test_unrotate_points_is_exact_inverse_for_90_180_270(self):
        orig_h, orig_w = 240, 320
        img = np.zeros((orig_h, orig_w, 3), dtype=np.uint8)
        px, py = 75, 140
        img[py, px] = (10, 200, 250)

        for angle in (90, 180, 270):
            rot = analysis._rotate_image(img, angle)
            ys, xs = np.where((rot[:, :, 1] == 200) & (rot[:, :, 2] == 250))
            self.assertEqual(len(xs), 1, f"pixel not found at angle {angle}")
            mapped = analysis._unrotate_points(
                np.array([[float(xs[0]), float(ys[0])]], dtype=np.float32),
                angle,
                orig_w,
                orig_h,
            )
            np.testing.assert_allclose(mapped[0], [px, py], atol=1e-4)

    def test_detect_faces_with_rotation_falls_back_when_upright_empty(self):
        img = np.zeros((200, 300, 3), dtype=np.uint8)
        calls = []

        def fake_detect(face_app, im, *, sizes=None):
            calls.append(im.shape[:2])
            # Upright is (200, 300) -> return nothing; 90° rotated is (300, 200) -> return face
            if im.shape[:2] == (300, 200):
                return [
                    SimpleNamespace(
                        bbox=np.array([40.0, 50.0, 120.0, 130.0], dtype=np.float32),
                        kps=np.array(
                            [[60.0, 70.0], [100.0, 70.0], [80.0, 90.0], [65.0, 110.0], [95.0, 110.0]],
                            dtype=np.float32,
                        ),
                        det_score=0.92,
                        embedding=np.ones(512, dtype=np.float32),
                    )
                ]
            return []

        with patch.object(analysis, "detect_faces", side_effect=fake_detect):
            faces = analysis.detect_faces_with_rotation(object(), img)

        self.assertEqual(len(faces), 1)
        self.assertEqual(len(calls), 2)  # upright + 90° (stopped immediately once passing face found)
        # Bbox mapped back to original (300x200) coordinates
        self.assertGreaterEqual(faces[0].bbox[2] - faces[0].bbox[0], 70.0)
        self.assertGreaterEqual(faces[0].bbox[3] - faces[0].bbox[1], 70.0)

    def test_glint_flip_tta_returns_unit_512_and_respects_gpu_batch_cap(self):
        recorded_batches = []

        class FakeSession:
            def get_providers(self):
                return ["CUDAExecutionProvider"]

            def run(self, output_names, inputs):
                tensor = next(iter(inputs.values()))
                recorded_batches.append(tensor.shape[0])
                n = tensor.shape[0]
                out = np.zeros((n, 512), dtype=np.float32)
                for i in range(n):
                    # Slightly different vector per image/flip
                    out[i, 0] = 1.0
                    out[i, 1] = float(tensor[i].mean()) * 0.1
                return [out]

        embedder = fv2.GlintR100Embedder.__new__(fv2.GlintR100Embedder)
        embedder._session = FakeSession()
        embedder._input_name = "input"
        embedder._output_name = "output"

        crops = [(np.full((112, 112, 3), 120 + i, dtype=np.uint8), None) for i in range(12)]
        vecs = embedder.embed_batch(crops, flip_tta=True)
        self.assertEqual(vecs.shape, (12, 512))
        self.assertEqual(vecs.dtype, np.dtype("<f4"))
        norms = np.linalg.norm(vecs, axis=1)
        np.testing.assert_allclose(norms, np.ones(12), atol=1e-5)
        # Total batch sent to ONNX must never exceed GPU_MAX_BATCH (16)
        self.assertTrue(all(b <= fv2.GPU_MAX_BATCH for b in recorded_batches))

    def test_w600k_flip_tta_preserves_original_norm(self):
        img = np.full((160, 160, 3), 128, dtype=np.uint8)
        face = SimpleNamespace(
            kps=np.array(
                [[50, 55], [100, 55], [75, 80], [55, 110], [95, 110]],
                dtype=np.float32,
            ),
            embedding=np.ones(512, dtype=np.float32),
        )

        class FakeRecModel:
            def get_feat(self, imgs):
                v0 = np.zeros(512, dtype=np.float32)
                v0[0] = 20.0  # norm = 20.0
                v1 = np.zeros(512, dtype=np.float32)
                v1[0] = 19.0
                v1[1] = 2.0
                return np.stack([v0, v1], axis=0)

        analysis._apply_rec_flip_tta(img, face, FakeRecModel())
        self.assertAlmostEqual(float(np.linalg.norm(face.embedding)), 20.0, places=3)
        self.assertGreater(float(face.embedding[1]), 0.0)


if __name__ == "__main__":
    unittest.main()
