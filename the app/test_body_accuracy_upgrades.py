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

    def test_analyze_frame_uses_yolo_seg_on_real_photos_even_when_detect_characters_is_on(self):
        import analysis
        from analysis import AnalyzeOptions, analyze_frame
        from mobile_api.testing import FakeBody, FakeFace, unit

        calls = []

        class SegBodies:
            available = True
            seg_detector = object()

            def analyze(self, img, score_thr=0.5, *, prefer_seg=True):
                calls.append(("analyze", prefer_seg))
                return [FakeBody((20, 30, 260, 460), (130, 90))]

            def recover_for_faces(self, img, wanted, bodies, score_thr=0.5, *, prefer_seg=True):
                calls.append(("recover", prefer_seg))
                return bodies

        img = np.zeros((480, 640, 3), dtype=np.uint8)
        real_face = FakeFace((60, 50, 200, 230), unit(1))
        saved_det = analysis._anime_detector
        analysis._anime_detector = SimpleNamespace(detect=lambda im, score_thresh: [])
        try:
            # Real photo with detect_characters=True, faceless_characters=False (Android default)
            analyze_frame(
                None,
                SegBodies(),
                img,
                AnalyzeOptions(detect_bodies=True, detect_characters=True, faceless_characters=False),
                detect=lambda im: [real_face],
                assess=lambda im, f: {"quality_score": 0.8},
            )
            self.assertEqual(calls, [("analyze", True), ("recover", True)])

            # Illustrated photo (faceless_characters=True) -> falls back to HumanArt (prefer_seg=False)
            calls.clear()
            analyze_frame(
                None,
                SegBodies(),
                img,
                AnalyzeOptions(detect_bodies=True, detect_characters=True, faceless_characters=True),
                detect=lambda im: [],
                assess=lambda im, f: {"quality_score": 0.8},
            )
            self.assertEqual(calls, [("analyze", False), ("recover", False)])
        finally:
            analysis._anime_detector = saved_det

    def test_merge_person_indices_keeps_distinct_overlapping_people_with_disjoint_masks(self):
        # Foreground person box sits inside wider background person box (containment = 1.0, IoU = 0.25)
        dets = np.array(
            [
                [0.0, 0.0, 200.0, 400.0, 0.92],
                [50.0, 100.0, 150.0, 300.0, 0.85],
            ],
            dtype=np.float32,
        )
        # Disjoint instance masks -> keep BOTH people
        bg_mask = np.ones((400, 200), dtype=np.uint8)
        bg_mask[100:300, 50:150] = 0
        fg_mask = np.ones((200, 100), dtype=np.uint8)
        kept = bd._merge_person_indices(dets, masks=[(bg_mask, (0, 0)), (fg_mask, (50, 100))])
        self.assertEqual(kept, [0, 1])

        # Overlapping masks (same person cropped in a tile) -> drop duplicate
        same_mask = np.ones((400, 200), dtype=np.uint8)
        kept_dup = bd._merge_person_indices(dets, masks=[(same_mask, (0, 0)), (fg_mask, (50, 100))])
        self.assertEqual(kept_dup, [0])

    def test_assign_regions_to_bodies_uses_instance_mask_to_separate_hugging_people(self):
        import sensitive_detection as sd

        # Two overlapping bodies whose rectangular bboxes both contain the exposed region
        mask_a = np.zeros((300, 200), dtype=np.uint8)
        mask_a[:, 0:90] = 1
        mask_b = np.zeros((300, 200), dtype=np.uint8)
        mask_b[:, 110:200] = 1
        bodies = [
            {"bbox": [0.0, 0.0, 200.0, 300.0], "mask": mask_a, "mask_origin": (0, 0)},
            {"bbox": [0.0, 0.0, 200.0, 300.0], "mask": mask_b, "mask_origin": (0, 0)},
        ]
        reg_on_b = {"label": "FEMALE_BREAST_EXPOSED", "bbox": [120.0, 80.0, 170.0, 130.0], "score": 0.9}
        reg_on_a = {"label": "FEMALE_BREAST_EXPOSED", "bbox": [20.0, 80.0, 70.0, 130.0], "score": 0.9}
        assigned = sd.assign_regions_to_bodies([reg_on_b, reg_on_a], bodies)
        self.assertEqual(assigned, [1, 0])

    def test_face_body_score_pairs_lying_and_bent_single_person_while_rejecting_neighbour(self):
        # Lying horizontal person (bw=400 > bh=180): face is at right end, rel_y=0.58
        lying_box = np.array([20.0, 100.0, 420.0, 280.0], dtype=np.float32)
        lying_face = np.array([330.0, 165.0, 410.0, 245.0], dtype=np.float32)
        self.assertGreaterEqual(pl.face_body_score(lying_face, lying_box), 0.5)

        # Bent-over upright person: face at bottom (rel_y=0.72), pose head keypoints confirm face
        bent_box = np.array([50.0, 20.0, 250.0, 420.0], dtype=np.float32)
        bent_face = np.array([110.0, 270.0, 190.0, 350.0], dtype=np.float32)
        kpts = np.zeros((17, 2), dtype=np.float32)
        kscores = np.zeros(17, dtype=np.float32)
        for i, (dx, dy) in enumerate(((0, 0), (-10, -5), (10, -5), (-18, 0), (18, 0))):
            kpts[i] = [150.0 + dx, 310.0 + dy]
            kscores[i] = 0.9
        self.assertGreaterEqual(pl.face_body_score(bent_face, bent_box, None, kpts, kscores), 0.7)

        # Contradictory head keypoints elsewhere still veto to exact 0.0
        other_face = np.array([60.0, 40.0, 120.0, 100.0], dtype=np.float32)
        self.assertEqual(pl.face_body_score(other_face, bent_box, None, kpts, kscores), 0.0)

    def test_sensitive_for_skips_duplicate_partial_inside_body_and_pairs_lone_closeup(self):
        from analysis import FrameAnalysis
        from mobile_api.engines import InsightEngines

        eng = InsightEngines.__new__(InsightEngines)
        eng._outline_engine = None
        img = np.zeros((500, 400, 3), dtype=np.uint8)

        # Case 1: unassigned region lies inside an existing body -> must NOT synthesize a second orphan body
        existing_body = bd.Body(bbox=np.array([40.0, 20.0, 360.0, 480.0], np.float32), score=0.9)
        res1 = FrameAnalysis(
            faces=[], quality=[], passes_gate=[], bodies=[existing_body],
            appearances=[None], pairs=[], image_w=400, image_h=500,
        )
        reg_inside = {"label": "FEMALE_BREAST_EXPOSED", "bbox": [120.0, 180.0, 220.0, 260.0], "score": 0.9, "body_index": None}
        with patch.object(eng, "_detect_sensitive", return_value=[dict(reg_inside)]), \
             patch.object(eng, "_embed_dicts", return_value=[None]):
            eng._sensitive_for(img, res1, wants_embeddings=True, wants_outlines=False)
        self.assertEqual(len(res1.bodies), 1)

        # Case 2: 0 YOLO bodies, 1 passing face + chest directly below -> synthetic partial body pairs with face!
        lone_face = SimpleNamespace(bbox=np.array([140.0, 40.0, 260.0, 170.0], np.float32))
        res2 = FrameAnalysis(
            faces=[lone_face], quality=[{"quality_score": 0.9}], passes_gate=[True],
            bodies=[], appearances=[], pairs=[], image_w=400, image_h=500,
        )
        reg_chest = {"label": "FEMALE_BREAST_EXPOSED", "bbox": [110.0, 200.0, 290.0, 340.0], "score": 0.92, "body_index": None}
        with patch.object(eng, "_detect_sensitive", return_value=[dict(reg_chest)]), \
             patch.object(eng, "_embed_dicts", return_value=[{"chest_embedding": None, "buttocks_embedding": None, "morphology": {}}]):
            eng._sensitive_for(img, res2, wants_embeddings=True, wants_outlines=False)
        self.assertEqual(len(res2.bodies), 1)
        self.assertEqual(res2.face_of_body, {0: 0})


if __name__ == "__main__":
    unittest.main()
