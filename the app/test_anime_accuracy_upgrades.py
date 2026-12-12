"""Tests for 6 GB VRAM-safe anime/cartoon accuracy upgrades:
- Rotation fallback + AnimeHeadDetector recovery
- CCIP Flip-TTA + multi-crop portrait fusion (bounded <= 4 batch)
- CPU-only WD14 hair/eye attribute veto and character name formatting
"""

import unittest
from unittest.mock import patch

import numpy as np

import anime_attributes as aa
import anime_detector as ad
import character_embedder as ce


class AnimeAccuracyUpgradesTest(unittest.TestCase):
    def test_anime_detect_with_rotation_maps_90_degree_hit_back(self):
        img = np.zeros((200, 300, 3), dtype=np.uint8)
        det = ad.AnimeFaceDetector.__new__(ad.AnimeFaceDetector)

        def fake_detect(im, score_thresh=ad.DEFAULT_CONF, iou_thresh=ad.DEFAULT_IOU):
            # Upright is (200, 300) -> 0 hits; 90° rotated is (300, 200) -> 1 hit
            if im.shape[:2] == (300, 200):
                return [{"bbox": [40.0, 50.0, 120.0, 130.0], "score": 0.88}]
            return []

        with patch.object(det, "detect", side_effect=fake_detect):
            hits = det.detect_with_rotation(img)
        self.assertEqual(len(hits), 1)
        x1, y1, x2, y2 = hits[0]["bbox"]
        self.assertGreaterEqual(x2 - x1, 75.0)
        self.assertGreaterEqual(y2 - y1, 75.0)

    def test_anime_head_detector_recovers_only_non_overlapping_heads(self):
        img = np.zeros((300, 400, 3), dtype=np.uint8)
        head_det = ad.AnimeHeadDetector.__new__(ad.AnimeHeadDetector)
        existing = [{"bbox": [20.0, 20.0, 100.0, 100.0], "score": 0.90}]
        fake_heads = [
            {"bbox": [25.0, 22.0, 98.0, 102.0], "score": 0.85},  # overlaps existing -> skip
            {"bbox": [220.0, 40.0, 310.0, 130.0], "score": 0.78},  # new side-profile head -> keep
        ]
        with patch.object(head_det, "detect_with_rotation", return_value=fake_heads):
            recovered = head_det.recover_missing_faces(img, existing)
        self.assertEqual(len(recovered), 1)
        self.assertEqual(recovered[0]["bbox"], [220.0, 40.0, 310.0, 130.0])

    def test_ccip_multicrop_and_flip_tta_stays_unit_768_and_bounded_batch(self):
        recorded_batches = []

        class FakeSession:
            def run(self, outputs, feed):
                batch = next(iter(feed.values()))
                recorded_batches.append(batch.shape)
                n = batch.shape[0]
                out = np.zeros((n, ce.CCIP_DIM), dtype=np.float32)
                for i in range(n):
                    out[i, 0] = 1.0
                    out[i, 1 + i] = 0.2
                return [out]

        emb = ce.CcipEmbedder.__new__(ce.CcipEmbedder)
        emb.session = FakeSession()
        emb.input_name = "input"

        img = np.full((400, 400, 3), 120, dtype=np.uint8)
        vec = emb.embed_portrait_multicrop(img, [140.0, 100.0, 240.0, 200.0], flip_tta=True)
        self.assertIsNotNone(vec)
        self.assertEqual(vec.shape, (ce.CCIP_DIM,))
        self.assertAlmostEqual(float(np.linalg.norm(vec)), 1.0, places=5)
        # Single bounded batch of 4 crops (portrait + flip + tight + flip)
        self.assertEqual(recorded_batches, [(4, 3, ce.CCIP_SIZE, ce.CCIP_SIZE)])

    def test_wd14_attribute_veto_blocks_conflicting_hair_and_allows_compatible(self):
        blue = {"hair_colors": {"blue_hair": 0.91}, "eye_colors": {"blue_eyes": 0.85}}
        blonde = {"hair_colors": {"blonde_hair": 0.89}, "eye_colors": {"green_eyes": 0.82}}
        silver = {"hair_colors": {"silver_hair": 0.80}, "eye_colors": {"red_eyes": 0.80}}
        white = {"hair_colors": {"white_hair": 0.85}, "eye_colors": {"red_eyes": 0.88}}

        self.assertTrue(aa.attributes_conflict(blue, blonde))
        self.assertFalse(aa.attributes_conflict(silver, white))
        self.assertEqual(aa.format_character_name("tifa_lockhart"), "Tifa Lockhart")
        self.assertEqual(aa.format_character_name("rem_(re:zero)"), "Rem")


if __name__ == "__main__":
    unittest.main()
