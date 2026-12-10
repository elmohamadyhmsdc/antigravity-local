"""Unit tests for GPU mutual exclusion, ScanWorker idle eviction, and binary pixel IPC."""

import base64
import json
import sys
import types
import unittest
from pathlib import Path
from unittest.mock import MagicMock

import numpy as np

from analysis import AnalyzeOptions
from mobile_api.engines import InsightEngines
from mobile_api.scan_worker import ScanWorker


class GpuLifecycleTests(unittest.TestCase):
    def test_pose_semantics_unloads_scan_worker_before_running(self):
        events = []
        engines = InsightEngines(log=lambda *_: None, isolate_scans=False)
        mock_worker = MagicMock()
        mock_worker.close.side_effect = lambda: events.append("scan_worker.close")
        engines._scan_worker = mock_worker

        fake_ps = types.ModuleType("pose_semantics")
        fake_ps.unload_worker = lambda: events.append("pose_semantics.unload")
        fake_ps.compute_pose_semantics = lambda crops: (events.append("pose_semantics.compute"), ["ok"] * len(crops))[1]

        prev = sys.modules.get("pose_semantics")
        sys.modules["pose_semantics"] = fake_ps
        try:
            out = engines.compute_pose_semantics(["crop1"])
            self.assertEqual(out, ["ok"])
            self.assertEqual(events, ["scan_worker.close", "pose_semantics.compute"])
            self.assertIsNone(engines._scan_worker)
        finally:
            if prev is None:
                sys.modules.pop("pose_semantics", None)
            else:
                sys.modules["pose_semantics"] = prev

    def test_scan_analyze_unloads_pose_semantics_before_running(self):
        events = []
        engines = InsightEngines(log=lambda *_: None, isolate_scans=True)
        mock_worker = MagicMock()
        mock_worker.analyze.side_effect = lambda img, opts: (events.append("scan_worker.analyze"), "ok")[1]
        engines._scan_worker = mock_worker

        fake_ps = types.ModuleType("pose_semantics")
        fake_ps.unload_worker = lambda: events.append("pose_semantics.unload")

        prev = sys.modules.get("pose_semantics")
        sys.modules["pose_semantics"] = fake_ps
        try:
            out = engines.analyze(np.zeros((8, 8, 3), dtype=np.uint8), AnalyzeOptions())
            self.assertEqual(out, "ok")
            self.assertEqual(events, ["pose_semantics.unload", "scan_worker.analyze"])
        finally:
            if prev is None:
                sys.modules.pop("pose_semantics", None)
            else:
                sys.modules["pose_semantics"] = prev

    def test_scan_worker_idle_timeout_unloads_process(self):
        dummy_cmd = [
            sys.executable,
            "-u",
            "-c",
            (
                "import sys, json\n"
                "for line in sys.stdin:\n"
                "    req = json.loads(line)\n"
                "    sys.stdout.write('AG_SCAN_RESULT ' + json.dumps({'outlines': []}) + '\\n')\n"
                "    sys.stdout.flush()\n"
            ),
        ]
        worker = ScanWorker(log=lambda *_: None, command=dummy_cmd, timeout=5, idle_timeout_s=0.15)
        try:
            res = worker.outlines(np.zeros((4, 4, 3), dtype=np.uint8), [])
            self.assertEqual(res, [])
            self.assertTrue(worker.loaded)
            import time
            deadline = time.monotonic() + 2.0
            while worker.loaded and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertFalse(worker.loaded)
        finally:
            worker.close()

    def test_scan_worker_active_request_cancels_idle_timer(self):
        dummy_cmd = [
            sys.executable,
            "-u",
            "-c",
            (
                "import sys, json\n"
                "for line in sys.stdin:\n"
                "    req = json.loads(line)\n"
                "    sys.stdout.write('AG_SCAN_RESULT ' + json.dumps({'outlines': []}) + '\\n')\n"
                "    sys.stdout.flush()\n"
            ),
        ]
        worker = ScanWorker(log=lambda *_: None, command=dummy_cmd, timeout=5, idle_timeout_s=0.25)
        try:
            import time
            for _ in range(3):
                self.assertEqual(worker.outlines(np.zeros((4, 4, 3), dtype=np.uint8), []), [])
                time.sleep(0.1)
            self.assertTrue(worker.loaded)
        finally:
            worker.close()

    def test_scan_worker_ipc_accepts_pixels_path_and_cleans_up_temp_dir(self):
        # Child echoes pixels_path and verifies it can read exact bytes via np.fromfile
        dummy_cmd = [
            sys.executable,
            "-u",
            "-c",
            (
                "import sys, json, numpy as np\n"
                "for line in sys.stdin:\n"
                "    req = json.loads(line)\n"
                "    assert 'pixels_path' in req and 'pixels' not in req\n"
                "    arr = np.fromfile(req['pixels_path'], dtype=np.uint8).reshape(req['shape'])\n"
                "    assert int(arr.sum()) == 42\n"
                "    sys.stdout.write('AG_SCAN_RESULT ' + json.dumps({'outlines': [req['pixels_path']]}) + '\\n')\n"
                "    sys.stdout.flush()\n"
            ),
        ]
        img = np.zeros((4, 4, 3), dtype=np.uint8)
        img[0, 0, 0] = 42
        worker = ScanWorker(log=lambda *_: None, command=dummy_cmd, timeout=5, idle_timeout_s=0)
        try:
            out = worker.outlines(img, [])
            self.assertEqual(len(out), 1)
            staged_path = Path(out[0])
            self.assertFalse(staged_path.exists())
            self.assertFalse(staged_path.parent.exists())
        finally:
            worker.close()

    def test_scan_worker_backward_compat_accepts_inline_pixels(self):
        # Verify scan_worker.main()'s pixel decoding helper accepts both pixels_path and legacy inline pixels
        from mobile_api import scan_worker as sw
        img = np.arange(24, dtype=np.uint8).reshape((2, 4, 3))
        b64 = base64.b64encode(img.tobytes()).decode("ascii")
        decoded = sw._decode_request_image({"shape": [2, 4, 3], "pixels": b64})
        np.testing.assert_array_equal(decoded, img)

    def test_process_guard_assign_handles_real_subprocess_without_error(self):
        import subprocess
        from mobile_api import process_guard

        proc = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(5)"])
        try:
            attached = process_guard.attach_child(proc)
            if sys.platform == "win32":
                self.assertTrue(attached)
            else:
                self.assertFalse(attached)
        finally:
            proc.terminate()
            proc.wait(timeout=5)


if __name__ == "__main__":
    unittest.main()
