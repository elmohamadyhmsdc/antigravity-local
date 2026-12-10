"""CPU unit tests for pose_semantics tag extraction and persistent worker lifecycle."""

import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path

import pose_semantics


class ExtractPoseTagsTest(unittest.TestCase):
    def test_extracts_all_8_surfaces(self):
        cases = {
            "A woman lying on a bed with white pillows": "on_bed",
            "Someone lounging on a leather couch": "on_couch",
            "Sitting upright on a wooden chair": "on_chair",
            "Kneeling barefoot on a wooden floor": "on_floor",
            "Leaning against a brick wall": "against_wall",
            "Standing waist deep in a swimming pool": "in_water",
            "Taking a mirror selfie holding a smartphone": "mirror_selfie",
            "Posing outdoors on a sandy beach in bright sunlight": "outdoors",
        }
        for caption, expected in cases.items():
            with self.subTest(expected=expected):
                tags = pose_semantics.extract_pose_tags(caption)
                self.assertIn(expected, tags, f"{caption!r} -> {tags}")

    def test_extracts_all_12_ai_postures(self):
        cases = {
            "A person kneeling on a rug": "ai_kneeling",
            "Posing on hands and knees on the mattress": "ai_all_fours",
            "A deep squatting pose by the railing": "ai_squatting",
            "Lying on her back gazing upward": "ai_lying_back",
            "Lying on her stomach reading a book": "ai_lying_stomach",
            "Curled lying on her side on a sofa": "ai_lying_side",
            "Bending forward toward the camera": "ai_bending_over",
            "Sitting cross-legged on a woven rug": "ai_sitting_floor",
            "A couple straddling on the edge of the bed": "ai_straddling",
            "Stretching with an arched back": "ai_stretching",
            "Two people embracing warmly indoors": "ai_embracing",
            "Standing turned away looking over her shoulder": "ai_looking_back",
        }
        for caption, expected in cases.items():
            with self.subTest(expected=expected):
                tags = pose_semantics.extract_pose_tags(caption)
                self.assertIn(expected, tags, f"{caption!r} -> {tags}")

    def test_on_hands_and_knees_prefers_all_fours_only(self):
        tags = pose_semantics.extract_pose_tags("A person on hands and knees on the carpet")
        self.assertIn("ai_all_fours", tags)
        self.assertNotIn("ai_kneeling", tags)
        self.assertIn("on_floor", tags)

    def test_neutral_and_empty_captions_return_no_tags(self):
        self.assertEqual(pose_semantics.extract_pose_tags(""), [])
        self.assertEqual(pose_semantics.extract_pose_tags("A portrait standing in a bedroom"), [])


class PersistentWorkerTest(unittest.TestCase):
    def _fake_worker_cmd(self):
        script = textwrap.dedent(
            """
            import json, os, sys
            prefix = "@@pose_semantics "
            pid = os.getpid()
            for raw in sys.stdin:
                line = raw.strip()
                if not line:
                    continue
                req = json.loads(line)
                if req.get("cmd") == "quit":
                    break
                if req.get("cmd") == "caption_batch":
                    out = []
                    for i, b64 in enumerate(req.get("crops") or []):
                        if b64 == "QkFE":  # base64("BAD")
                            out.append(None)
                        else:
                            out.append({"caption": f"pid:{pid} kneeling on a wooden floor"})
                    print(prefix + json.dumps({"results": out}), flush=True)
            """
        )
        return [sys.executable, "-u", "-c", script]

    def test_reuses_worker_handles_corrupt_crops_and_unloads(self):
        worker = pose_semantics.PoseSemanticsWorker(
            worker_command=self._fake_worker_cmd(),
            idle_timeout_s=5.0,
            startup_timeout_s=10.0,
            per_image_timeout_s=5.0,
        )
        try:
            r1 = worker.analyze_crops([b"good1", b"BAD"])
            self.assertEqual(len(r1), 2)
            self.assertIsNotNone(r1[0])
            self.assertIsNone(r1[1])
            self.assertIn("ai_kneeling", r1[0]["tags"])
            self.assertIn("on_floor", r1[0]["tags"])
            pid1 = r1[0]["summary"].split()[0]
            self.assertTrue(worker.is_running())

            r2 = worker.analyze_crops([b"good2"])
            pid2 = r2[0]["summary"].split()[0]
            self.assertEqual(pid1, pid2, "Worker subprocess should stay alive across batches")

            worker.unload()
            self.assertFalse(worker.is_running())

            r3 = worker.analyze_crops([b"good3"])
            pid3 = r3[0]["summary"].split()[0]
            self.assertNotEqual(pid1, pid3, "Unload should stop process so next call spawns fresh one")
        finally:
            worker.unload()

    def test_idle_timeout_unloads_worker(self):
        worker = pose_semantics.PoseSemanticsWorker(
            worker_command=self._fake_worker_cmd(),
            idle_timeout_s=0.25,
            startup_timeout_s=10.0,
            per_image_timeout_s=5.0,
        )
        try:
            res = worker.analyze_crops([b"img"])
            self.assertIsNotNone(res[0])
            self.assertTrue(worker.is_running())
            deadline = time.monotonic() + 3.0
            while worker.is_running() and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertFalse(worker.is_running())
        finally:
            worker.unload()

    def test_rejects_more_than_16_crops(self):
        worker = pose_semantics.PoseSemanticsWorker(worker_command=self._fake_worker_cmd())
        with self.assertRaises(ValueError):
            worker.analyze_crops([b"x"] * 17)

    def test_worker_crash_raises_runtime_error_instead_of_silent_nones(self):
        crashing_cmd = [sys.executable, "-u", "-c", "import sys; sys.exit(1)"]
        worker = pose_semantics.PoseSemanticsWorker(
            worker_command=crashing_cmd,
            idle_timeout_s=5.0,
            startup_timeout_s=5.0,
            per_image_timeout_s=2.0,
        )
        try:
            with self.assertRaises(RuntimeError):
                worker.analyze_crops([b"img1", b"img2"])
        finally:
            worker.unload()

    def test_model_available_checks_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            model_dir = root / "model"
            py = root / "python.exe"
            self.assertFalse(pose_semantics.model_available(model_dir, py))
            model_dir.mkdir()
            (model_dir / "model.safetensors").write_bytes(b"0")
            self.assertFalse(pose_semantics.model_available(model_dir, py))
            py.write_bytes(b"0")
            self.assertTrue(pose_semantics.model_available(model_dir, py))


if __name__ == "__main__":
    unittest.main()
