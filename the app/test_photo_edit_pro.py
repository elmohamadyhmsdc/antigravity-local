"""CPU-only unit tests for Pro Photo Edit (masks, face protection, upscaling, API contract)."""

import base64
import io
import json
import tempfile
import unittest
from pathlib import Path

import cv2
import numpy as np
from fastapi.testclient import TestClient
from PIL import Image

import photo_edit
import photo_edit_masks
import photo_edit_upscale
from mobile_api.app import create_app
from mobile_api.errors import ApiError
from mobile_api.photo_edit import validate_photo_edit
from mobile_api.testing import make_test_context


class ProPhotoEditTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.directory = Path(self.tmp.name)

        yy, xx = np.indices((120, 180))
        self.photo = np.stack(
            [(xx * 2) % 256, (yy * 2) % 256, ((xx + yy) * 2) % 256, np.full_like(xx, 255)],
            axis=2,
        ).astype(np.uint8)
        # Distinct face patch at [12:44, 70:102] (32x32 square)
        self.photo[12:44, 70:102, :3] = [210, 165, 140]
        # Distinct torso/clothing patch at [46:100, 60:112]
        self.photo[46:100, 60:112, :3] = [180, 40, 50]
        Image.fromarray(self.photo).save(self.directory / "input.image", format="PNG")

    @staticmethod
    def _solid_renderer(canvas, mask, options, stopped):
        h, w = canvas.shape[:2]
        return np.full((h, w, 3), (30, 190, 90), dtype=np.uint8)

    def test_remove_operation_does_not_protect_face_core(self):
        mask = np.zeros((120, 180), dtype=np.uint8)
        mask[12:100, 60:112] = 255
        Image.fromarray(mask).save(self.directory / "input.mask", format="PNG")

        face_box = [70.0, 12.0, 102.0, 44.0]
        job = {
            "type": "edit_image",
            "params": {"operation": "remove", "remove_quality": "clean", "seed": 11},
        }
        meta = photo_edit.edit_photo(
            job,
            self.directory,
            lambda *_: None,
            lambda: False,
            finder=lambda _: [face_box],
            renderer=self._solid_renderer,
        )
        result = np.asarray(Image.open(self.directory / "result.png"))
        np.testing.assert_array_equal(result[mask == 0], self.photo[mask == 0])
        # Face center MUST be removed (changed), NOT preserved by protect_face_cores
        self.assertFalse(np.array_equal(result[28, 86, :3], self.photo[28, 86, :3]))
        np.testing.assert_array_equal(result[28, 86, :3], [30, 190, 90])
        self.assertEqual(meta["operation"], "remove")
        self.assertEqual(meta["remove_quality"], "clean")

    def test_replace_operation_still_protects_face_core(self):
        mask = np.zeros((120, 180), dtype=np.uint8)
        # Large body selection + minor overlap into the face
        mask[42:105, 55:115] = 255
        mask[20:42, 72:100] = 255
        Image.fromarray(mask).save(self.directory / "input.mask", format="PNG")

        face_box = [70.0, 12.0, 102.0, 44.0]
        job = {
            "type": "edit_image",
            "params": {"operation": "replace", "instruction": "a blue jacket", "seed": 22},
        }
        photo_edit.edit_photo(
            job,
            self.directory,
            lambda *_: None,
            lambda: False,
            finder=lambda _: [face_box],
            renderer=self._solid_renderer,
        )
        result = np.asarray(Image.open(self.directory / "result.png"))
        np.testing.assert_array_equal(result[mask == 0], self.photo[mask == 0])
        # Face center must still be protected for Replace
        np.testing.assert_array_equal(result[27, 86], self.photo[27, 86])
        # Body pixels must be replaced
        np.testing.assert_array_equal(result[75, 86, :3], [30, 190, 90])

    def test_watermark_roi_refinement_preserves_inter_letter_background(self):
        h, w = 240, 360
        yy, xx = np.indices((h, w))
        bg = np.stack(
            [
                40 + (xx * 90 // w),
                60 + (yy * 80 // h),
                80 + ((xx + yy) * 40 // (w + h)),
            ],
            axis=2,
        ).astype(np.uint8)
        img = bg.copy()
        cv2.putText(
            img,
            "WATERMARK",
            (55, 195),
            cv2.FONT_HERSHEY_SIMPLEX,
            1.1,
            (255, 255, 255),
            2,
            cv2.LINE_AA,
        )
        diff = np.max(np.abs(img.astype(np.int16) - bg.astype(np.int16)), axis=2)
        text_pixels = diff > 25

        roi_norm = (40 / w, 150 / h, 325 / w, 215 / h)
        res = photo_edit_masks.refine_watermark_mask(img, roi_norm=roi_norm, stroke_margin_px=3)
        mask = res["mask"]

        self.assertGreater(res["stroke_pixels"], 0)
        recall = float(np.count_nonzero(mask[text_pixels] > 0)) / float(np.count_nonzero(text_pixels))
        self.assertGreater(recall, 0.70)

        roi_box = mask[150:215, 40:325]
        roi_bg = ~text_pixels[150:215, 40:325]
        unselected_bg_frac = float(np.count_nonzero(roi_box[roi_bg] == 0)) / float(np.count_nonzero(roi_bg))
        self.assertGreater(unselected_bg_frac, 0.50)

        # Outside ROI must be zero
        outside = mask.copy()
        outside[150:215, 40:325] = 0
        self.assertEqual(int(np.count_nonzero(outside)), 0)

    def test_watermark_auto_detect_finds_corner_logo(self):
        h, w = 480, 640
        yy, xx = np.indices((h, w))
        img = np.stack(
            [
                30 + (xx * 70 // w),
                45 + (yy * 60 // h),
                65 + (xx * 40 // w),
            ],
            axis=2,
        ).astype(np.uint8)
        cv2.putText(
            img,
            "STUDIO",
            (465, 445),
            cv2.FONT_HERSHEY_SIMPLEX,
            1.0,
            (250, 250, 250),
            2,
            cv2.LINE_AA,
        )

        res = photo_edit_masks.refine_watermark_mask(img, roi_norm=None, stroke_margin_px=3)
        mask = res["mask"]
        self.assertGreater(res["coverage"], 0.0)
        self.assertGreater(res["stroke_pixels"], 0)
        self.assertGreater(int(np.count_nonzero(mask[360:, 420:])), 0)
        self.assertEqual(int(np.count_nonzero(mask[:200, :250])), 0)

    def test_upscale_options_validation_and_maskless_job(self):
        opts = photo_edit.validate_options({"operation": "upscale"})
        self.assertEqual(opts["upscale_factor"], 2)
        self.assertEqual(opts["upscale_preset"], "photo")
        self.assertEqual(opts["face_enhance"], "natural")

        opts4 = photo_edit.validate_options({
            "operation": "upscale",
            "upscale_factor": 4,
            "upscale_preset": "anime",
            "face_enhance": "off",
        })
        self.assertEqual(opts4["upscale_factor"], 4)
        self.assertEqual(opts4["upscale_preset"], "anime")
        self.assertEqual(opts4["face_enhance"], "off")

        for bad in (
            {"operation": "upscale", "upscale_factor": 3},
            {"operation": "upscale", "upscale_factor": True},
            {"operation": "upscale", "upscale_preset": "3d"},
            {"operation": "upscale", "face_enhance": "ultra"},
            {"operation": "remove", "upscale_factor": 2},
            {"operation": "watermark", "remove_quality": "pro"},
        ):
            with self.subTest(bad=bad), self.assertRaises(photo_edit.PhotoEditError):
                photo_edit.validate_options(bad)

        sha = "a" * 64
        caps_ok = {"engines": {"photo_edit_upscale": True}}
        validate_photo_edit(
            {"type": "edit_image", "params": {"operation": "upscale", "upscale_factor": 4}, "inputs": {"image": sha}},
            caps_ok,
        )
        with self.assertRaises(ApiError) as err_mask:
            validate_photo_edit(
                {"type": "edit_image", "params": {"operation": "upscale"}, "inputs": {"image": sha, "mask": sha}},
                caps_ok,
            )
        self.assertEqual(err_mask.exception.status, 400)

        with self.assertRaises(ApiError) as err_cap:
            validate_photo_edit(
                {"type": "edit_image", "params": {"operation": "upscale"}, "inputs": {"image": sha}},
                {"engines": {"photo_edit": True, "photo_edit_upscale": False}},
            )
        self.assertEqual(err_cap.exception.status, 409)

        # Maskless upscale execution via edit_photo (remove input.mask to prove mask isn't required)
        (self.directory / "input.mask").unlink(missing_ok=True)
        meta = photo_edit.edit_photo(
            {"type": "edit_image", "params": {"operation": "upscale", "upscale_factor": 2, "upscale_preset": "photo"}},
            self.directory,
            lambda *_: None,
            lambda: False,
            renderer=lambda rgb, mask, o, s: cv2.resize(rgb, (rgb.shape[1] * 2, rgb.shape[0] * 2)),
        )
        self.assertEqual(meta["operation"], "upscale")
        self.assertEqual((meta["width"], meta["height"]), (360, 240))
        with Image.open(self.directory / "result.png") as out_img:
            self.assertEqual(out_img.size, (360, 240))

    def test_rrdbnet_tiled_upscale_forward_pass(self):
        import torch

        torch.manual_seed(7)
        tiny_model = photo_edit_upscale.build_rrdbnet(
            num_feat=8,
            num_grow_ch=4,
            num_block=2,
            scale=4,
        )
        tiny_model.eval()

        # Check full 23-block photo & 6-block anime architectures construct cleanly
        for blocks in (23, 6):
            net = photo_edit_upscale.build_rrdbnet(num_block=blocks, scale=4)
            with torch.inference_mode():
                out = net(torch.zeros((1, 3, 16, 16), dtype=torch.float32))
            self.assertEqual(tuple(out.shape), (1, 3, 64, 64))

        h, w = 58, 70
        yy, xx = np.indices((h, w))
        grad_rgb = np.stack(
            [
                (xx * 255 // w),
                (yy * 255 // h),
                ((xx + yy) * 255 // (w + h)),
            ],
            axis=2,
        ).astype(np.uint8)

        out_4x = photo_edit_upscale.upscale_image(
            grad_rgb,
            scale=4,
            preset="photo",
            face_enhance="off",
            device="cpu",
            tile_size=32,
            tile_pad=8,
            model=tiny_model,
        )
        self.assertEqual(out_4x.shape, (h * 4, w * 4, 3))
        self.assertEqual(out_4x.dtype, np.uint8)
        self.assertTrue(np.isfinite(out_4x).all())

        # Check tile seam smoothness near tile boundary x = 32 * 4 = 128
        col_diffs = np.abs(out_4x.astype(np.int16)[:, 1:, :] - out_4x.astype(np.int16)[:, :-1, :])
        interior_max = float(col_diffs[:, 16:80, :].max())
        seam_max = float(col_diffs[:, 96:140, :].max())
        self.assertLessEqual(seam_max, max(8.0, interior_max * 2.5))

        out_2x = photo_edit_upscale.upscale_image(
            grad_rgb,
            scale=2,
            preset="anime",
            face_enhance="off",
            device="cpu",
            tile_size=32,
            tile_pad=8,
            model=tiny_model,
        )
        self.assertEqual(out_2x.shape, (h * 2, w * 2, 3))
        self.assertEqual(out_2x.dtype, np.uint8)

        # Max output pixel cap
        capped = photo_edit_upscale.upscale_image(
            grad_rgb,
            scale=4,
            face_enhance="off",
            device="cpu",
            tile_size=32,
            tile_pad=8,
            max_output_pixels=10_000,
            model=tiny_model,
        )
        self.assertLessEqual(capped.shape[0] * capped.shape[1], 10_000)

    def test_photo_edit_mask_endpoint_contract(self):
        ctx = make_test_context(self.directory / "api_ws")
        client = TestClient(create_app(ctx), raise_server_exceptions=False)
        try:
            code = ctx.pairing.issue().code
            pair_resp = client.post("/v1/pair/complete", json={"code": code, "device_name": "Test Phone"})
            self.assertEqual(pair_resp.status_code, 200)
            headers = {"Authorization": f"Bearer {pair_resp.json()['token']}"}

            h, w = 240, 360
            yy, xx = np.indices((h, w))
            img = np.stack(
                [35 + (xx * 70 // w), 45 + (yy * 60 // h), 60 + (xx * 40 // w)],
                axis=2,
            ).astype(np.uint8)
            cv2.putText(img, "SAMPLE", (200, 215), cv2.FONT_HERSHEY_SIMPLEX, 0.9, (255, 255, 255), 2, cv2.LINE_AA)
            ok, encoded = cv2.imencode(".png", img)
            self.assertTrue(ok)
            png_bytes = encoded.tobytes()

            unauth = client.post(
                "/v1/analyze/photo_edit_mask",
                files={"image": ("photo.png", png_bytes, "image/png")},
                data={"options": json.dumps({"mode": "watermark_auto"})},
            )
            self.assertEqual(unauth.status_code, 401)

            roi_resp = client.post(
                "/v1/analyze/photo_edit_mask",
                files={"image": ("photo.png", png_bytes, "image/png")},
                data={"options": json.dumps({"mode": "watermark_roi", "roi": [185 / w, 175 / h, 350 / w, 230 / h]})},
                headers=headers,
            )
            self.assertEqual(roi_resp.status_code, 200, roi_resp.text)
            roi_body = roi_resp.json()
            self.assertEqual(set(roi_body), {"mask_png_b64", "width", "height", "coverage", "matched"})
            self.assertTrue(roi_body["matched"])
            self.assertGreater(roi_body["coverage"], 0.0)
            with Image.open(io.BytesIO(base64.b64decode(roi_body["mask_png_b64"]))) as mask_img:
                self.assertEqual(mask_img.size, (roi_body["width"], roi_body["height"]))
                self.assertEqual(mask_img.mode, "L")

            auto_resp = client.post(
                "/v1/analyze/photo_edit_mask",
                files={"image": ("photo.png", png_bytes, "image/png")},
                data={"options": json.dumps({"mode": "watermark_auto"})},
                headers=headers,
            )
            self.assertEqual(auto_resp.status_code, 200, auto_resp.text)
            auto_body = auto_resp.json()
            self.assertTrue(auto_body["matched"])
            self.assertGreater(auto_body["coverage"], 0.0)

            bad_mode = client.post(
                "/v1/analyze/photo_edit_mask",
                files={"image": ("photo.png", png_bytes, "image/png")},
                data={"options": json.dumps({"mode": "unknown"})},
                headers=headers,
            )
            self.assertEqual(bad_mode.status_code, 400)

            missing_roi = client.post(
                "/v1/analyze/photo_edit_mask",
                files={"image": ("photo.png", png_bytes, "image/png")},
                data={"options": json.dumps({"mode": "watermark_roi"})},
                headers=headers,
            )
            self.assertEqual(missing_roi.status_code, 400)
        finally:
            ctx.image_decoder.close()
            ctx.studio_jobs.close()
            ctx.video_jobs.close()
            client.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
