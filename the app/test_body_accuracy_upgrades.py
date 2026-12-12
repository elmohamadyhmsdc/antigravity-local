"""Tests for Phase 1 & Phase 2 body accuracy upgrades (YOLO11-seg, RTMPose-l, DINOv2-reg4,
anatomical gate, RMBG/instance-mask outlines, foreground masking, unclothed OSNet/HSV suppression)."""

import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import cv2
import numpy as np

import body_detector as bd
import body_embeddings as be
import body_reid as br
import outlines as ol
import person_linking as pl


def _make_pose_body(bbox=(50, 50, 250, 450), score=0.85, visible_count=10, spread=True):
    kpts = np.zeros((17, 2), dtype=np.float32)
    scores = np.zeros(17, dtype=np.float32)
    x1, y1, x2, y2 = bbox
    for i in range(min(visible_count, 17)):
        if spread:
            frac = i / max(visible_count - 1, 1)
            kpts[i] = [x1 + (x2 - x1) * (0.3 + 0.4 * (i % 2)), y1 + (y2 - y1) * (0.1 + 0.8 * frac)]
        else:
            kpts[i] = [x1 + 50.0, y1 + 50.0]
        scores[i] = 0.80
    return bd.Body(bbox=np.array(bbox, dtype=np.float32), score=score, kpts=kpts, kpt_scores=scores)


class BodyAccuracyUpgradesTest(unittest.TestCase):
    def test_anatomical_gate_rejects_pillow_or_furniture_false_positives(self):
        img_shape = (600, 800, 3)
        # 1. Pose-less weak box (0.55) -> rejected
        weak_no_pose = bd.Body(bbox=np.array([50, 50, 250, 350], np.float32), score=0.55)
        self.assertFalse(bd.is_plausible_human_body(weak_no_pose, img_shape))

        # 2. Pose with only 2 stray keypoints -> rejected
        two_kpts = _make_pose_body(score=0.80, visible_count=2)
        self.assertFalse(bd.is_plausible_human_body(two_kpts, img_shape))

        # 3. Pose with collapsed keypoints (0 spread) -> rejected
        collapsed = _make_pose_body(score=0.80, visible_count=6, spread=False)
        self.assertFalse(bd.is_plausible_human_body(collapsed, img_shape))

        # 4. Valid human body with spread keypoints -> accepted
        valid = _make_pose_body(score=0.80, visible_count=8, spread=True)
        self.assertTrue(bd.is_plausible_human_body(valid, img_shape))

        # 5. Any body with paired face, exposed region, or forced override -> accepted
        self.assertTrue(bd.is_plausible_human_body(weak_no_pose, img_shape, has_face=True))
        self.assertTrue(bd.is_plausible_human_body(weak_no_pose, img_shape, has_exposed_region=True))
        self.assertTrue(bd.is_plausible_human_body(weak_no_pose, img_shape, is_forced=True))

    def test_pose_estimator_reads_dynamic_input_shape_for_rtmpose_l(self):
        class FakeInput:
            name = "input"
            shape = [1, 3, 384, 288]

        class FakeSession:
            def get_inputs(self):
                return [FakeInput()]

        with patch.object(bd, "_session", return_value=FakeSession()):
            est = bd.PoseEstimator(Path("fake_rtmpose_l.onnx"))
            self.assertEqual((est.H, est.W), (384, 288))

    def test_dinov2_resolve_model_path_prefers_reg4(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "dinov2_vits14.onnx"
            reg4 = Path(tmp) / "dinov2_vits14_reg4.onnx"
            base.write_bytes(b"base")
            with patch.object(be, "MODEL_PATH", base), patch.object(be, "REG4_MODEL_PATH", reg4):
                self.assertEqual(be.resolve_model_path(), base)
                reg4.write_bytes(b"reg4")
                self.assertEqual(be.resolve_model_path(), reg4)
                self.assertEqual(be.resolve_model_path(base), base)

    def test_foreground_mask_replaces_background_with_neutral_gray(self):
        patch_bgr = np.full((100, 100, 3), 250, dtype=np.uint8)
        patch_bgr[20:80, 20:80] = (40, 80, 180)
        body_mask = np.zeros((100, 100), dtype=np.uint8)
        body_mask[20:80, 20:80] = 1
        masked, fg = be.apply_foreground_mask(
            patch_bgr, [0, 0, 100, 100], body_mask=body_mask, mask_origin=(0, 0)
        )
        self.assertIsNotNone(fg)
        # Corner background pixel should now be ImageNet neutral gray (104, 116, 124), not white (250)
        np.testing.assert_allclose(masked[0, 0], [104, 116, 124], atol=2)
        # Center foreground pixel should remain unchanged
        np.testing.assert_allclose(masked[50, 50], [40, 80, 180], atol=2)

    def test_rmbg_empty_flat_response_does_not_stretch_into_fake_blob(self):
        eng = ol.OutlineEngine()
        eng.rmbg_session = object()
        img = np.zeros((300, 300, 3), dtype=np.uint8)
        body = bd.Body(bbox=np.array([50, 50, 200, 250], np.float32), score=0.9)
        # Flat low-response RMBG output (min=0.01, max=0.05) should return None, not a stretched blob.
        flat_out = np.full((1, 1, 64, 64), 0.02, dtype=np.float32)
        flat_out[0, 0, 0, 0] = 0.05
        with patch.object(eng, "_run_rmbg", return_value=flat_out):
            polys = eng.body_outlines(img, [body])
        self.assertEqual(polys, [None])

    def test_outline_uses_yolo_instance_mask_when_present(self):
        eng = ol.OutlineEngine()
        eng.rmbg_session = object()
        img = np.zeros((300, 300, 3), dtype=np.uint8)
        inst = np.zeros((200, 150), dtype=np.uint8)
        inst[30:170, 30:120] = 1
        body = bd.Body(
            bbox=np.array([50, 50, 200, 250], np.float32),
            score=0.9,
            mask=inst,
            mask_origin=(50, 50),
        )
        # Even if RMBG returns flat noise, Body.mask still yields a clean tight polygon.
        flat_out = np.full((1, 1, 64, 64), 0.02, dtype=np.float32)
        with patch.object(eng, "_run_rmbg", return_value=flat_out):
            polys = eng.body_outlines(img, [body])
        self.assertIsNotNone(polys[0])
        self.assertGreaterEqual(len(polys[0]), 4)

    def test_body_reid_skips_bare_skin_and_exposed_bodies(self):
        # Solid skin-colored BGR image (YCrCb falls inside bare skin range)
        skin_bgr = np.full((300, 150, 3), (130, 165, 225), dtype=np.uint8)
        self.assertGreaterEqual(br._bare_skin_share(skin_bgr), 0.45)

        reid = br.BodyReid.__new__(br.BodyReid)
        reid.session = None
        reid.input_name = "x"
        body = bd.Body(bbox=np.array([10, 10, 130, 290], np.float32), score=0.95)
        out = reid.describe(skin_bgr, [body])
        self.assertEqual(out, [None])

        # Clothed body explicitly marked exposed via exposed_body_indices is also skipped
        blue_bgr = np.full((300, 150, 3), (220, 40, 20), dtype=np.uint8)
        out2 = reid.describe(blue_bgr, [body], exposed_body_indices={0})
        self.assertEqual(out2, [None])

    def test_appearance_descriptor_suppresses_bare_skin_torso(self):
        skin_bgr = np.full((300, 200, 3), (130, 165, 225), dtype=np.uint8)
        # Body with torso only (no legs) -> torso is bare skin -> returns None
        kpts = np.zeros((17, 2), dtype=np.float32)
        kscores = np.zeros(17, dtype=np.float32)
        kpts[5], kscores[5] = [60, 40], 0.9
        kpts[6], kscores[6] = [140, 40], 0.9
        kpts[11], kscores[11] = [65, 180], 0.9
        kpts[12], kscores[12] = [135, 180], 0.9
        desc = pl.appearance_descriptor(skin_bgr, [20, 10, 180, 280], kpts, kscores)
        self.assertIsNotNone(desc)
        self.assertTrue(pl.skin_dominated(desc))


if __name__ == "__main__":
    unittest.main()
