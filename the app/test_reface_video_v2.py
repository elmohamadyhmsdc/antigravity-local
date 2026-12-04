"""CPU-only unit, integration, and contract tests for Video Reface 2.0 (Phase 2)."""

import os
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import cv2
import numpy as np
import yaml
from jsonschema import Draft202012Validator

from face_masking import REGIONS
from mobile_api.engines import CapabilityProbe
from mobile_api.errors import ApiError
from mobile_api.reface_runner import run_reface
from mobile_api.schemas import encode_embedding
from mobile_api.studio_jobs import validate_reface
from mobile_api.testing import FakeFace, FakeProbe, unit
from reface_color_transfer import (
    TemporalColorSmoother,
    apply_color_transfer,
    color_transfer_mkl,
    color_transfer_rct,
)
from reface_engine import FaceData, Faceset
from reface_track_pass import (
    FaceTrack,
    FrameDetection,
    TrackObservation,
    downsample_for_scene_cut,
    interpolate_track_gaps,
    is_scene_cut,
    link_detections_to_tracks,
    select_tracks_by_identity,
    smooth_track_landmarks,
)
from reface_video_io import validate_video
from reface_video_v2_engine import CleanFaceCompositor, RefaceVideoV2Engine, reface_image_v2

SPEC_PATH = Path(__file__).resolve().parent / "mobile_api" / "contract" / "openapi.yaml"


def _make_kps(cx: float, cy: float, scale: float = 60.0) -> np.ndarray:
    return np.array(
        [
            [cx - 0.30 * scale, cy - 0.25 * scale],
            [cx + 0.30 * scale, cy - 0.25 * scale],
            [cx, cy + 0.05 * scale],
            [cx - 0.25 * scale, cy + 0.35 * scale],
            [cx + 0.25 * scale, cy + 0.35 * scale],
        ],
        dtype=np.float32,
    )


def _make_bbox(cx: float, cy: float, scale: float = 60.0) -> np.ndarray:
    return np.array([cx - scale, cy - scale, cx + scale, cy + scale], dtype=np.float32)


def _write_synthetic_video(path: Path, n_frames: int = 12, w: int = 256, h: int = 256, fps: float = 12.0) -> None:
    writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"mp4v"), fps, (w, h))
    assert writer.isOpened()
    try:
        for i in range(n_frames):
            frame = np.full((h, w, 3), (40, 50, 60), dtype=np.uint8)
            cx = 100 + i * 3
            cy = 128
            cv2.circle(frame, (cx, cy), 45, (140, 170, 210), -1)
            writer.write(frame)
    finally:
        writer.release()


class _FakeMasker:
    def __init__(self, seg_map, occ_map=None):
        self._seg = seg_map
        self._occ = occ_map
        self.segment_calls = 0

    def segment(self, crop_bgr):
        self.segment_calls += 1
        h, w = crop_bgr.shape[:2]
        return cv2.resize(self._seg, (w, h), interpolation=cv2.INTER_NEAREST)

    def occlusion_mask(self, crop_bgr):
        if self._occ is None:
            return None
        h, w = crop_bgr.shape[:2]
        return cv2.resize(self._occ, (w, h), interpolation=cv2.INTER_LINEAR)


class ColorTransferTests(unittest.TestCase):
    def test_mkl_and_rct_transfer_distribution_and_constant_crop_safety(self):
        rng = np.random.default_rng(7)
        h, w = 64, 64
        mask = np.zeros((h, w), dtype=np.float32)
        mask[12:52, 12:52] = 1.0

        # Source is cool/blueish, target is warm/bright skin tone inside mask
        src = np.clip(rng.normal(loc=[170, 120, 100], scale=[12, 10, 10], size=(h, w, 3)), 0, 255).astype(np.uint8)
        tgt = np.clip(rng.normal(loc=[110, 150, 200], scale=[18, 15, 16], size=(h, w, 3)), 0, 255).astype(np.uint8)

        out_mkl = color_transfer_mkl(src, tgt, mask)
        self.assertEqual(out_mkl.dtype, np.uint8)
        self.assertTrue(np.isfinite(out_mkl).all())
        sel = mask > 0.5
        np.testing.assert_allclose(out_mkl[sel].mean(axis=0), tgt[sel].mean(axis=0), atol=3.5)
        np.testing.assert_allclose(out_mkl[sel].std(axis=0), tgt[sel].std(axis=0), atol=3.5)

        out_rct = color_transfer_rct(src, tgt, mask)
        self.assertEqual(out_rct.dtype, np.uint8)
        self.assertTrue(np.isfinite(out_rct).all())
        tgt_lab = cv2.cvtColor(tgt, cv2.COLOR_BGR2LAB).astype(np.float32)
        out_lab = cv2.cvtColor(out_rct, cv2.COLOR_BGR2LAB).astype(np.float32)
        np.testing.assert_allclose(out_lab[sel].mean(axis=0), tgt_lab[sel].mean(axis=0), atol=3.0)

        # Constant-color source and constant-color target must never produce NaN or crash
        const_src = np.full((h, w, 3), 120, dtype=np.uint8)
        const_tgt = np.full((h, w, 3), 185, dtype=np.uint8)
        for fn in (color_transfer_mkl, color_transfer_rct):
            res1 = fn(const_src, const_tgt, mask)
            res2 = fn(src, const_tgt, mask)
            res3 = fn(const_src, tgt, mask)
            for res in (res1, res2, res3):
                self.assertTrue(np.isfinite(res).all())
                self.assertEqual(res.dtype, np.uint8)
        np.testing.assert_allclose(color_transfer_mkl(const_src, const_tgt, mask)[sel].mean(), 185.0, atol=2.0)

    def test_temporal_smoother_and_apply_modes(self):
        h, w = 48, 48
        mask = np.ones((h, w), dtype=np.float32)
        src = np.full((h, w, 3), (100, 100, 100), dtype=np.uint8)
        tgt_dark = np.full((h, w, 3), (80, 90, 100), dtype=np.uint8)
        tgt_bright = np.full((h, w, 3), (180, 190, 200), dtype=np.uint8)

        # "none" returns exact input
        self.assertIs(apply_color_transfer(src, tgt_bright, mask, mode="none"), src)

        smoother = TemporalColorSmoother()
        out0 = apply_color_transfer(src, tgt_dark, mask, mode="mkl", track_id=1, smoother=smoother, alpha=0.35)
        out1 = apply_color_transfer(src, tgt_bright, mask, mode="mkl", track_id=1, smoother=smoother, alpha=0.35)
        # EMA with alpha=0.35: 0.35*180 + 0.65*80 = 115 (well below unsmoothed 180)
        self.assertAlmostEqual(float(out0[..., 0].mean()), 80.0, delta=2.0)
        self.assertAlmostEqual(float(out1[..., 0].mean()), 115.0, delta=3.0)

        # Different track_id has independent state
        out_other = apply_color_transfer(src, tgt_bright, mask, mode="mkl", track_id=2, smoother=smoother, alpha=0.35)
        self.assertAlmostEqual(float(out_other[..., 0].mean()), 180.0, delta=2.0)

        smoother.reset(1)
        out_reset = apply_color_transfer(src, tgt_bright, mask, mode="mkl", track_id=1, smoother=smoother, alpha=0.35)
        self.assertAlmostEqual(float(out_reset[..., 0].mean()), 180.0, delta=2.0)


class TrackPassTests(unittest.TestCase):
    def test_scene_cut_and_30_frame_track_linking(self):
        f_a = np.full((18, 32, 3), 20.0, dtype=np.float32)
        f_b = np.full((18, 32, 3), 22.0, dtype=np.float32)
        f_c = np.full((18, 32, 3), 180.0, dtype=np.float32)
        self.assertFalse(is_scene_cut(f_a, f_b))
        self.assertTrue(is_scene_cut(f_b, f_c))

        emb_a = unit(10)
        emb_b = unit(20)
        frame_dets = {}
        for t in range(30):
            # Face A moves right; Face B moves left; scene cut at frame 15
            cx_a = 60.0 + t * 4.0
            cx_b = 300.0 - t * 3.0
            frame_dets[t] = [
                FrameDetection(t, _make_bbox(cx_a, 100.0, 35.0), _make_kps(cx_a, 100.0, 35.0), 0.9, emb_a),
                FrameDetection(t, _make_bbox(cx_b, 180.0, 35.0), _make_kps(cx_b, 180.0, 35.0), 0.9, emb_b),
            ]

        tracks = link_detections_to_tracks(frame_dets, scene_cuts=[15], max_gap_frames=4)
        # 2 identities x 2 scenes = 4 clean tracks
        self.assertEqual(len(tracks), 4)
        for tr in tracks:
            frames = [o.frame_idx for o in tr.observations]
            self.assertTrue(all(f < 15 for f in frames) or all(f >= 15 for f in frames))
            self.assertEqual(len(frames), 15)

    def test_track_identity_locking_across_profile_dips_and_glint_consensus(self):
        target_w = unit(1)
        bystander_w = unit(2)
        target_g = unit(101)
        bystander_g = unit(102)

        # Target track: 10 clear frontal frames + 5 steep profile-turn frames where w600k dips to ~0.22
        obs_target = []
        for t in range(15):
            if 5 <= t < 10:
                dipped = 0.22 * target_w + 0.975 * unit(500 + t)
                dipped /= np.linalg.norm(dipped)
                w_emb = dipped
                score = 0.55
            else:
                w_emb = target_w
                score = 0.95
            obs_target.append(
                TrackObservation(t, _make_bbox(100 + t * 2, 120, 40), _make_kps(100 + t * 2, 120, 40), score, w_emb, target_g)
            )
        tr_target = FaceTrack(track_id=1, observations=obs_target)

        # Bystander track: consistently matches bystander_w
        obs_bystander = [
            TrackObservation(t, _make_bbox(300, 120, 40), _make_kps(300, 120, 40), 0.92, bystander_w, bystander_g)
            for t in range(15)
        ]
        tr_bystander = FaceTrack(track_id=2, observations=obs_bystander)

        # Borderline bystander track: slightly above 0.35 in w600k, but GlintR100 strongly disagrees with anchor!
        borderline_w = 0.38 * target_w + 0.925 * unit(777)
        borderline_w /= np.linalg.norm(borderline_w)
        tr_bleed = FaceTrack(
            track_id=3,
            observations=[
                TrackObservation(t, _make_bbox(450, 120, 40), _make_kps(450, 120, 40), 0.85, borderline_w, bystander_g)
                for t in range(8)
            ],
        )

        # Borderline target track (e.g. post-cut heavy profile): w600k=0.28, GlintR100=target_g -> rescued!
        turned_w = 0.28 * target_w + 0.96 * unit(888)
        turned_w /= np.linalg.norm(turned_w)
        tr_rescued = FaceTrack(
            track_id=4,
            observations=[
                TrackObservation(t, _make_bbox(140, 120, 40), _make_kps(140, 120, 40), 0.70, turned_w, target_g)
                for t in range(16, 22)
            ],
        )

        select_tracks_by_identity(
            [tr_target, tr_bystander, tr_bleed, tr_rescued],
            [target_w, bystander_w],
            [0],
            use_glint_consensus=True,
        )
        self.assertTrue(tr_target.selected)
        self.assertTrue(tr_target.glint_verified)
        # All 15 observations (including profile frames 5..9) belong to the selected track!
        self.assertEqual(len(tr_target.observations), 15)
        self.assertFalse(tr_bystander.selected)
        self.assertFalse(tr_bleed.selected)
        self.assertTrue(tr_rescued.selected)
        self.assertTrue(tr_rescued.glint_verified)

        # All-faces mode selects everything
        select_tracks_by_identity([tr_target, tr_bystander], None, None)
        self.assertTrue(tr_target.selected)
        self.assertTrue(tr_bystander.selected)

    def test_bidirectional_gap_interpolation_and_scene_cut_refusal(self):
        emb = unit(5)
        # Present at frames 0, 1, [2,3,4 dropped], 5, 6, [7,8 dropped across cut at 8], 9
        obs = [
            TrackObservation(0, _make_bbox(100, 100, 40), _make_kps(100, 100, 40), 0.9, emb),
            TrackObservation(1, _make_bbox(104, 100, 40), _make_kps(104, 100, 40), 0.9, emb),
            TrackObservation(5, _make_bbox(120, 100, 40), _make_kps(120, 100, 40), 0.9, emb),
            TrackObservation(6, _make_bbox(124, 100, 40), _make_kps(124, 100, 40), 0.9, emb),
            TrackObservation(9, _make_bbox(136, 100, 40), _make_kps(136, 100, 40), 0.9, emb),
        ]
        tr = FaceTrack(track_id=1, observations=obs, selected=True)
        interpolate_track_gaps([tr], scene_cuts=[8], max_gap_frames=4)

        by_f = {o.frame_idx: o for o in tr.observations}
        # Frames 2, 3, 4 filled linearly
        for f_idx, expected_cx in ((2, 108.0), (3, 112.0), (4, 116.0)):
            self.assertIn(f_idx, by_f)
            self.assertTrue(by_f[f_idx].interpolated)
            np.testing.assert_allclose(by_f[f_idx].kps[2, 0], expected_cx, atol=0.1)
        # Frames 7, 8 NOT filled across scene cut at 8
        self.assertNotIn(7, by_f)
        self.assertNotIn(8, by_f)

        # Huge displacement (> 1.5 * face_size) is refused
        tr_jump = FaceTrack(
            track_id=2,
            observations=[
                TrackObservation(0, _make_bbox(50, 50, 20), _make_kps(50, 50, 20), 0.9, emb),
                TrackObservation(3, _make_bbox(350, 50, 20), _make_kps(350, 50, 20), 0.9, emb),
            ],
            selected=True,
        )
        interpolate_track_gaps([tr_jump], max_gap_frames=4)
        self.assertEqual(len(tr_jump.observations), 2)

    def test_zero_phase_savgol_jitter_reduction_and_zero_pan_lag_vs_ema(self):
        n = 30
        true_cx = np.array([100.0 + 4.0 * t for t in range(n)], dtype=np.float32)

        # 1. Constant-velocity pan without noise: Savitzky-Golay has ~0.0 lag, EMA lags!
        obs_sg = [TrackObservation(t, _make_bbox(true_cx[t], 120, 40), _make_kps(true_cx[t], 120, 40)) for t in range(n)]
        obs_ema = [TrackObservation(t, _make_bbox(true_cx[t], 120, 40), _make_kps(true_cx[t], 120, 40)) for t in range(n)]
        tr_sg = FaceTrack(1, obs_sg, selected=True)
        tr_ema = FaceTrack(2, obs_ema, selected=True)

        smooth_track_landmarks([tr_sg], mode="zero_phase", window=7, polyorder=2)
        smooth_track_landmarks([tr_ema], mode="ema", ema_alpha=0.6)

        sg_cx = np.array([o.kps[2, 0] for o in tr_sg.observations])
        ema_cx = np.array([o.kps[2, 0] for o in tr_ema.observations])
        sg_lag = float(np.max(np.abs(sg_cx - true_cx)))
        ema_lag = float(np.mean(np.abs(ema_cx[5:] - true_cx[5:])))
        self.assertLess(sg_lag, 0.05)
        self.assertGreater(ema_lag, 2.0)

        # 2. High-frequency frame-to-frame jitter reduction > 60%
        jitter = np.array([((-1) ** t) * 4.0 for t in range(n)], dtype=np.float32)
        obs_noisy = [
            TrackObservation(t, _make_bbox(true_cx[t] + jitter[t], 120, 40), _make_kps(true_cx[t] + jitter[t], 120, 40))
            for t in range(n)
        ]
        tr_noisy = FaceTrack(3, obs_noisy, selected=True)
        smooth_track_landmarks([tr_noisy], mode="zero_phase", window=7, polyorder=2)
        smoothed_cx = np.array([o.kps[2, 0] for o in tr_noisy.observations])
        residual_err = float(np.std(smoothed_cx[3:-3] - true_cx[3:-3]))
        raw_err = float(np.std(jitter[3:-3]))
        reduction = 1.0 - (residual_err / raw_err)
        self.assertGreater(reduction, 0.60)


class CleanCompositorAndEngineTests(unittest.TestCase):
    def test_clean_compositor_dfm_and_zero_shot_occluder_no_intersection(self):
        frame = np.full((256, 256, 3), (80, 90, 100), dtype=np.uint8)
        kps = _make_kps(128.0, 128.0, 60.0)
        from face_compositor import alignment_matrix

        m_swap = alignment_matrix(kps, 128)
        swapped_crop = np.full((128, 128, 3), (200, 180, 160), dtype=np.uint8)

        # Occluder blocks left half of face crop (occ=0 on left 64 px, occ=1 on right)
        occ = np.ones((128, 128), dtype=np.float32)
        occ[:, :64] = 0.0

        seg = np.zeros((128, 128), dtype=np.uint8)
        seg[24:104, 24:104] = REGIONS["skin"]
        masker = _FakeMasker(seg, occ)

        # 1. Zero-shot path: segment() called ONLY once (on orig_aligned, never on swapped!)
        comp = CleanFaceCompositor(masker=masker, color_transfer="none", temporal=False)
        out_zs = comp.composite(frame, swapped_crop, m_swap, kps, is_dfm=False)
        self.assertEqual(comp.last_status, "swapped")
        self.assertEqual(masker.segment_calls, 1)
        # Left occluded side stays original color (80, 90, 100); right unoccluded side receives swap
        np.testing.assert_array_equal(out_zs[128, 100], frame[128, 100])
        self.assertGreater(float(np.abs(out_zs[128, 155].astype(np.float32) - frame[128, 155].astype(np.float32)).mean()), 20.0)

        # 2. DFM path: uses celeb_mask * face_mask + occluder, never calls BiSeNet segment()
        masker.segment_calls = 0
        celeb_m = np.zeros((128, 128), dtype=np.uint8)
        celeb_m[20:108, 20:108] = 255
        face_m = np.zeros((128, 128), dtype=np.uint8)
        face_m[25:103, 25:103] = 255
        out_dfm = comp.composite(
            frame,
            swapped_crop,
            m_swap,
            kps,
            is_dfm=True,
            dfm_celeb_mask=celeb_m,
            dfm_face_mask=face_m,
        )
        self.assertEqual(comp.last_status, "swapped")
        self.assertEqual(masker.segment_calls, 0)
        np.testing.assert_array_equal(out_dfm[128, 100], frame[128, 100])
        self.assertGreater(float(np.abs(out_dfm[128, 155].astype(np.float32) - frame[128, 155].astype(np.float32)).mean()), 20.0)

    def test_v2_engine_two_pass_render_unloads_glint_before_pass2_and_pause_resume(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            video_path = tmp_dir / "clip.mp4"
            _write_synthetic_video(video_path, n_frames=12, w=256, h=256, fps=12.0)

            events = []
            target_emb = unit(1)
            target_glint = unit(101)
            call_counter = {"n": 0}

            def detector(frame):
                idx = call_counter["n"]
                call_counter["n"] += 1
                # Drop detector on frames 5 and 6 (2-frame internal dropout)
                if idx in (5, 6):
                    return []
                cx = 100.0 + idx * 3.0
                return [FakeFace(_make_bbox(cx, 128.0, 45.0), target_emb, det_score=0.95)]

            class FakeGlint:
                def embed_frame_faces(self, frame, faces):
                    events.append("glint_embed")
                    return [target_glint for _ in faces]

                def unload(self):
                    events.append("glint_unload")

            class FakeSwapper:
                def get(self, img, target_face, source_face, paste_back=False):
                    events.append("swapper_get")
                    from face_compositor import alignment_matrix

                    m = alignment_matrix(target_face.kps, 128)
                    crop = np.full((128, 128, 3), (40, 210, 220), dtype=np.uint8)
                    return crop, m

            faceset = Faceset("src")
            faceset.add_face(FaceData("", unit(99), (0.0, 0.0, 0.0), [], 0.9))

            seg = np.full((128, 128), REGIONS["skin"], dtype=np.uint8)
            masker = _FakeMasker(seg)
            statuses = []

            engine = RefaceVideoV2Engine(
                output_dir=str(tmp_dir / "out"),
                color_transfer="mkl",
                use_glint_tracking=True,
                landmark_smoothing="zero_phase",
                detector=detector,
                glint_embedder=FakeGlint(),
                swapper_obj=FakeSwapper(),
                masker=masker,
            )

            res = engine.reface_video(
                str(video_path),
                faceset,
                target_face_indices=[0],
                target_face_embeddings=[target_emb],
                status_callback=lambda p, m: statuses.append((round(p, 3), m)),
            )
            self.assertTrue(res.success, res.message)
            self.assertIsNotNone(res.output_path)
            info = validate_video(res.output_path, expected_frames=12, expected_fps=12.0)
            self.assertEqual(info["frames"], 12)
            # Every single frame (including dropped 5 & 6) was swapped!
            self.assertEqual(res.faces_swapped, 12)
            self.assertEqual(res.details["pipeline_version"], "v2")
            self.assertEqual(res.details["tracks_total"], 1)
            self.assertEqual(res.details["tracks_selected"], 1)
            self.assertEqual(res.details["frames_interpolated"], 2)
            self.assertEqual(res.details["frames_swapped"], 12)
            self.assertTrue(res.details["glint_tracking_used"])
            # GlintR100 MUST be unloaded strictly before swapper runs in Pass 2
            self.assertIn("glint_unload", events)
            self.assertIn("swapper_get", events)
            self.assertLess(events.index("glint_unload"), events.index("swapper_get"))
            self.assertTrue(any(m == "Analyzing video tracks" for _, m in statuses))
            self.assertTrue(any(m == "Rendering video" for _, m in statuses))

            # Pause/Resume check: stop after 5 frames, then resume from frame 5
            call_counter["n"] = 0
            p1 = engine.reface_video(
                str(video_path),
                faceset,
                target_face_indices=[0],
                target_face_embeddings=[target_emb],
                progress_callback=lambda count, _tot: count < 5,
                finalize=False,
            )
            self.assertTrue(p1.success)
            validate_video(p1.output_path, expected_frames=5, expected_fps=12.0)

            call_counter["n"] = 0
            p2 = engine.reface_video(
                str(video_path),
                faceset,
                target_face_indices=[0],
                target_face_embeddings=[target_emb],
                resume_from_frame=5,
                finalize=False,
            )
            self.assertTrue(p2.success)
            validate_video(p2.output_path, expected_frames=7, expected_fps=12.0)

    def test_reface_image_v2_and_mobile_runner_dispatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            img = np.full((160, 160, 3), (70, 80, 90), dtype=np.uint8)
            target_path = directory / "input.target"
            cv2.imencode(".png", img)[1].tofile(target_path)

            emb = unit(3)
            detector = lambda _im: [FakeFace(_make_bbox(80, 80, 40), emb)]

            class FakeSwapper:
                def get(self, im, tf, src, paste_back=False):
                    from face_compositor import alignment_matrix

                    return np.full((128, 128, 3), (120, 170, 210), dtype=np.uint8), alignment_matrix(tf.kps, 128)

            faceset = Faceset("src")
            faceset.add_face(FaceData("", unit(99), (0, 0, 0), [], 0.9))
            seg = np.full((128, 128), REGIONS["skin"], dtype=np.uint8)

            res = reface_image_v2(
                str(target_path),
                faceset,
                output_dir=str(directory / "out"),
                detector=detector,
                swapper_obj=FakeSwapper(),
                masker=_FakeMasker(seg),
            )
            self.assertTrue(res.success, res.message)
            self.assertEqual(res.faces_swapped, 1)
            self.assertEqual(res.details["pipeline_version"], "v2")
            self.assertTrue(Path(res.output_path).exists())

            # Runner dispatch with pipeline_version="v2" defaults identity_boost to 0.0
            seen = {}

            class StubV2Engine:
                def __init__(self, **kwargs):
                    seen.update(kwargs)

                def _detect(self, _img, embeddings=False):
                    return [FakeFace((40, 40, 120, 120), emb)]

                def reface_image_v2(self, target, fset, selected, refs):
                    out = directory / "v2.png"
                    cv2.imwrite(str(out), np.ones((64, 64, 3), dtype=np.uint8))
                    return SimpleNamespace(
                        success=True,
                        output_path=str(out),
                        faces_swapped=1,
                        details={"pipeline_version": "v2", "color_transfer": "mkl"},
                    )

            job = {
                "type": "reface_image",
                "params": {
                    "source_faces": [{"embedding": encode_embedding(unit(1)), "quality": 0.9}],
                    "pipeline_version": "v2",
                    "color_transfer": "mkl",
                    "use_glint_tracking": True,
                    "landmark_smoothing": "zero_phase",
                },
            }
            with patch("reface_video_v2_engine.RefaceVideoV2Engine", StubV2Engine):
                meta = run_reface(job, directory, lambda *a, **k: None, lambda: False)
            self.assertEqual(seen["identity_boost"], 0.0)
            self.assertEqual(seen["color_transfer"], "mkl")
            self.assertEqual(seen["landmark_smoothing"], "zero_phase")
            self.assertTrue(seen["use_glint_tracking"])
            self.assertEqual(meta["pipeline_version"], "v2")
            self.assertTrue((directory / "result.png").exists())


class ApiValidationAndContractTests(unittest.TestCase):
    def test_capability_probe_and_validate_reface_v2_options(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "models").mkdir(parents=True, exist_ok=True)
            probe = CapabilityProbe(root)
            with patch("mobile_api.engines.available_dfm_models", return_value=[]):
                self.assertFalse(probe.engines()["reface_video_v2"])
                (root / "models" / "inswapper_128.onnx").write_bytes(b"x")
                self.assertTrue(probe.engines()["reface_video_v2"])

        caps = FakeProbe().snapshot()
        caps["engines"]["reface_video_v2"] = True
        src = [{"embedding": encode_embedding(unit(1)), "quality": 0.9}]

        # Valid v2 unified video and image requests
        validate_reface(
            {
                "type": "reface_video",
                "inputs": {"target": "a" * 64},
                "params": {
                    "source_faces": src,
                    "pipeline_version": "v2",
                    "color_transfer": "rct",
                    "use_glint_tracking": False,
                    "landmark_smoothing": "ema",
                },
            },
            caps,
        )
        validate_reface(
            {
                "type": "reface_image",
                "inputs": {"target": "a" * 64},
                "params": {"source_faces": src, "pipeline_version": "v2", "color_transfer": "mkl"},
            },
            caps,
        )

        # Reject v2 options on legacy _v2 jobs
        with self.assertRaises(ApiError):
            validate_reface(
                {
                    "type": "reface_video_v2",
                    "inputs": {"target": "a" * 64},
                    "params": {"source_faces": src, "pipeline_version": "v2"},
                },
                caps,
            )

        # Reject invalid enums/types
        for bad_key, bad_val in [
            ("pipeline_version", "v3"),
            ("color_transfer", "hsv"),
            ("use_glint_tracking", "yes"),
            ("landmark_smoothing", "kalman"),
        ]:
            with self.assertRaises(ApiError):
                validate_reface(
                    {
                        "type": "reface_video",
                        "inputs": {"target": "a" * 64},
                        "params": {"source_faces": src, bad_key: bad_val},
                    },
                    caps,
                )

        # 409 engine_unavailable when reface_video_v2 is False
        caps["engines"]["reface_video_v2"] = False
        with self.assertRaises(ApiError) as ctx:
            validate_reface(
                {
                    "type": "reface_video",
                    "inputs": {"target": "a" * 64},
                    "params": {"source_faces": src, "pipeline_version": "v2"},
                },
                caps,
            )
        self.assertEqual(ctx.exception.status, 409)

    def test_openapi_schema_includes_v2_fields(self):
        spec = yaml.safe_load(SPEC_PATH.read_text(encoding="utf-8"))
        cap_props = spec["components"]["schemas"]["Capabilities"]["properties"]["engines"]["properties"]
        self.assertIn("reface_video_v2", cap_props)

        ref_props = spec["components"]["schemas"]["RefaceParams"]["properties"]
        for field in ("pipeline_version", "color_transfer", "use_glint_tracking", "landmark_smoothing"):
            self.assertIn(field, ref_props)

        root = {"$ref": "#/components/schemas/RefaceParams", "components": spec["components"]}
        validator = Draft202012Validator(root)
        errs = list(
            validator.iter_errors(
                {
                    "pipeline_version": "v2",
                    "color_transfer": "mkl",
                    "use_glint_tracking": True,
                    "landmark_smoothing": "zero_phase",
                }
            )
        )
        self.assertEqual(errs, [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
