"""Unit and integration tests for PC unified FIFO GpuCoordinator, VideoJobs/StudioJobs queueing, and MemoryError handling."""

import hashlib
import io
import json
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import cv2
import numpy as np
from fastapi.testclient import TestClient

from mobile_api.app import create_app
from mobile_api.testing import make_test_context


class _FakeCapture:
    def __init__(self, path):
        self.position = 0

    def isOpened(self):
        return True

    def get(self, prop):
        return 2 if prop == cv2.CAP_PROP_FPS else 4

    def set(self, prop, value):
        self.position = int(value)

    def read(self):
        return True, np.full((64, 64, 3), (self.position * 10) % 256, np.uint8)

    def release(self):
        pass


class UnifiedQueuePcTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.ctx = make_test_context(Path(self.tmp.name))
        self.app = create_app(self.ctx)
        self.client = TestClient(self.app)
        self.device = self.ctx.auth.add_device("Phone")
        self.headers = {"Authorization": "Bearer " + self.device["token"]}
        self.ctx.video_jobs.capture = _FakeCapture

        video_bytes = b"fake-video-bytes"
        self.video_sha = hashlib.sha256(video_bytes).hexdigest()
        r = self.client.put("/v1/blobs/" + self.video_sha, content=video_bytes, headers=self.headers)
        self.assertIn(r.status_code, (200, 201))

        ok, enc = cv2.imencode(".png", np.full((64, 64, 3), 120, np.uint8))
        self.assertTrue(ok)
        img_bytes = enc.tobytes()
        self.img_sha = hashlib.sha256(img_bytes).hexdigest()
        r2 = self.client.put("/v1/blobs/" + self.img_sha, content=img_bytes, headers=self.headers)
        self.assertIn(r2.status_code, (200, 201))

        self.video_body = {
            "type": "analyze_video",
            "params": {"frame_interval": 1},
            "inputs": {"video": self.video_sha},
        }
        from mobile_api.schemas import encode_embedding
        vec = np.zeros(512, dtype=np.float32)
        vec[0] = 1.0
        self.studio_body = {
            "type": "reface_image_v3",
            "params": {"source_faces": [{"embedding": encode_embedding(vec), "quality": 0.8}]},
            "inputs": {"target": self.img_sha},
        }

    def tearDown(self):
        self.ctx.video_jobs.close()
        self.ctx.studio_jobs.close()
        self.client.close()
        self.tmp.cleanup()

    def _wait_job(self, job_id, targets=("completed", "failed"), timeout=5.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            r = self.client.get(f"/v1/jobs/{job_id}", headers=self.headers)
            self.assertIn(r.status_code, (200, 201))
            data = r.json()
            if data["status"] in targets:
                return data
            time.sleep(0.03)
        self.fail(f"Job {job_id} did not reach {targets}")

    def test_multiple_video_jobs_queue_and_run_sequentially(self):
        entered = threading.Event()
        release = threading.Event()
        active_lock = threading.Lock()
        active_count = 0
        max_overlap = 0
        original = self.ctx.engines.analyze

        def gated_analyze(img, opts):
            nonlocal active_count, max_overlap
            with active_lock:
                active_count += 1
                max_overlap = max(max_overlap, active_count)
            try:
                if not entered.is_set():
                    entered.set()
                    release.wait(5)
                return original(img, opts)
            finally:
                with active_lock:
                    active_count -= 1

        self.ctx.engines.analyze = gated_analyze

        r1 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "v1"}, headers=self.headers)
        self.assertEqual(r1.status_code, 201)
        j1 = r1.json()["job_id"]
        self.assertTrue(entered.wait(5))

        try:
            r2 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "v2"}, headers=self.headers)
            self.assertEqual(r2.status_code, 201)
            self.assertEqual(r2.json()["status"], "queued")
            j2 = r2.json()["job_id"]
        finally:
            release.set()

        self.assertEqual(self._wait_job(j1)["status"], "completed")
        self.assertEqual(self._wait_job(j2)["status"], "completed")
        self.assertEqual(max_overlap, 1)

    def test_video_and_studio_jobs_interleave_in_strict_fifo_order(self):
        entered_v1 = threading.Event()
        release_v1 = threading.Event()
        exec_log = []
        original_analyze = self.ctx.engines.analyze

        def gated_analyze(img, opts):
            if not entered_v1.is_set():
                exec_log.append("video1")
                entered_v1.set()
                release_v1.wait(5)
            elif "studio1" in exec_log and "video2" not in exec_log:
                exec_log.append("video2")
            return original_analyze(img, opts)

        def fake_studio_runner(job, directory, report, stopped):
            exec_log.append("studio1")
            (directory / "result.png").write_bytes(b"png-bytes")
            return {"ok": True}

        self.ctx.engines.analyze = gated_analyze
        self.ctx.studio_jobs.runner = fake_studio_runner

        v1 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "fifo-v1"}, headers=self.headers).json()["job_id"]
        self.assertTrue(entered_v1.wait(5))

        try:
            s1 = self.client.post("/v1/jobs", json={**self.studio_body, "client_job_id": "fifo-s1"}, headers=self.headers).json()["job_id"]
            v2 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "fifo-v2"}, headers=self.headers).json()["job_id"]
        finally:
            release_v1.set()

        self.assertEqual(self._wait_job(v1)["status"], "completed")
        self.assertEqual(self._wait_job(s1)["status"], "completed")
        self.assertEqual(self._wait_job(v2)["status"], "completed")
        self.assertEqual(exec_log, ["video1", "studio1", "video2"])

    def test_pausing_queued_video_removes_it_from_queue_and_lets_next_run(self):
        entered = threading.Event()
        release = threading.Event()
        original = self.ctx.engines.analyze

        def gated_analyze(img, opts):
            if not entered.is_set():
                entered.set()
                release.wait(5)
            return original(img, opts)

        self.ctx.engines.analyze = gated_analyze

        j1 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "p1"}, headers=self.headers).json()["job_id"]
        self.assertTrue(entered.wait(5))
        try:
            j2 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "p2"}, headers=self.headers).json()["job_id"]
            j3 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "p3"}, headers=self.headers).json()["job_id"]
            stop_resp = self.client.post(f"/v1/jobs/{j2}/stop", headers=self.headers)
            self.assertEqual(stop_resp.status_code, 200)
            self.assertEqual(stop_resp.json()["status"], "paused")
        finally:
            release.set()

        self.assertEqual(self._wait_job(j1)["status"], "completed")
        self.assertEqual(self._wait_job(j3)["status"], "completed")
        self.assertEqual(self.client.get(f"/v1/jobs/{j2}", headers=self.headers).json()["status"], "paused")

    def test_all_analyze_routes_map_memory_error_to_503_resource_pressure(self):
        ok, enc = cv2.imencode(".png", np.full((32, 32, 3), 100, np.uint8))
        self.assertTrue(ok)
        png_bytes = enc.tobytes()

        with patch.object(self.ctx.engines, "compute_sensitive", side_effect=MemoryError("oom")), \
                patch.object(self.ctx.engines, "compute_outlines", side_effect=MemoryError("oom")), \
                patch.object(self.ctx.engines, "compute_targeted", side_effect=MemoryError("oom"), create=True):
            r_sens = self.client.post(
                "/v1/analyze/sensitive",
                headers=self.headers,
                files={"image": ("a.png", png_bytes, "image/png")},
                data={"bodies": "[]", "embeddings": "false"},
            )
            self.assertEqual(r_sens.status_code, 503)
            self.assertEqual(r_sens.json()["error"]["code"], "resource_pressure")
            self.assertIn("Retry-After", r_sens.headers)

            r_out = self.client.post(
                "/v1/analyze/outlines",
                headers=self.headers,
                files={"image": ("a.png", png_bytes, "image/png")},
                data={"targets": "[]"},
            )
            self.assertEqual(r_out.status_code, 503)
            self.assertEqual(r_out.json()["error"]["code"], "resource_pressure")
            self.assertIn("Retry-After", r_out.headers)

            r_tgt = self.client.post(
                "/v1/analyze/targeted",
                headers=self.headers,
                files={"image": ("a.png", png_bytes, "image/png")},
                data={"target_kind": "face"},
            )
            self.assertEqual(r_tgt.status_code, 503)
            self.assertEqual(r_tgt.json()["error"]["code"], "resource_pressure")
            self.assertIn("Retry-After", r_tgt.headers)

    def test_deleting_queued_video_is_rejected_and_does_not_deadlock_queue(self):
        entered = threading.Event()
        release = threading.Event()
        original = self.ctx.engines.analyze

        def gated_analyze(img, opts):
            if not entered.is_set():
                entered.set()
                release.wait(5)
            return original(img, opts)

        self.ctx.engines.analyze = gated_analyze

        j1 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "del-1"}, headers=self.headers).json()["job_id"]
        self.assertTrue(entered.wait(5))
        try:
            j2 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "del-2"}, headers=self.headers).json()["job_id"]
            j3 = self.client.post("/v1/jobs", json={**self.video_body, "client_job_id": "del-3"}, headers=self.headers).json()["job_id"]
            # Queued video cannot be deleted directly while still queued (must pause first).
            del_queued = self.client.delete(f"/v1/jobs/{j2}", headers=self.headers)
            self.assertEqual(del_queued.status_code, 409)
            self.assertEqual(del_queued.json()["error"]["code"], "job_running")
            # Pause then delete must release its coordinator ticket so j3 runs without deadlocking.
            self.assertEqual(self.client.post(f"/v1/jobs/{j2}/stop", headers=self.headers).status_code, 200)
            self.assertEqual(self.client.delete(f"/v1/jobs/{j2}", headers=self.headers).status_code, 204)
            self.assertFalse(self.ctx.gpu_coordinator.has_ticket(j2))
        finally:
            release.set()

        self.assertEqual(self._wait_job(j1)["status"], "completed")
        self.assertEqual(self._wait_job(j3)["status"], "completed")

    def test_gpu_coordinator_requeue_front_keeps_head_position(self):
        coord = self.ctx.gpu_coordinator
        coord.enqueue("a")
        coord.enqueue("b")
        self.assertTrue(coord.acquire_head("a"))
        self.assertEqual(coord.requeue_front("a"), 0)
        self.assertTrue(coord.is_head("a"))
        self.assertEqual(coord.position("a"), 0)
        self.assertEqual(coord.position("b"), 1)


if __name__ == "__main__":
    unittest.main()
