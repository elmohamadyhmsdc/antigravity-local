"""Resumable downloader / exporter for upgraded accuracy ONNX models (RTX 4050 6 GB safe).

Usage:
  # Check which upgraded vs baseline models are installed on disk (read-only):
  venv\\Scripts\\python.exe download_accuracy_models.py --status

  # Download RTMPose-l (384x288) and YOLO11l-seg (640x640 instance segmentation):
  venv\\Scripts\\python.exe download_accuracy_models.py --rtmpose-l --yolo11-seg

  # Export DINOv2-with-registers-small (384-d) via two-step CPU export + ONNX verify:
  venv_ai\\Scripts\\python.exe download_accuracy_models.py --dinov2-reg
  venv\\Scripts\\python.exe download_accuracy_models.py --dinov2-reg --verify
"""

import argparse
import os
import sys
import urllib.request
import zipfile
from pathlib import Path
from typing import Optional

import numpy as np

APP_DIR = Path(__file__).resolve().parent
BODY_DIR = APP_DIR / "models" / "body"
REID_DIR = APP_DIR / "models" / "reid"

RTMPOSE_L_URL = (
    "https://download.openmmlab.com/mmpose/v1/projects/rtmposev1/onnx_sdk/"
    "rtmpose-l_simcc-body7_pt-body7_420e-384x288-3f5a1437_20230504.zip"
)
RTMPOSE_L_PATH = BODY_DIR / "rtmpose_l_body7.onnx"
RTMPOSE_M_PATH = BODY_DIR / "rtmpose_m_body7.onnx"

YOLO11_SEG_URLS = (
    "https://huggingface.co/unileon-robotics/YOLO11-ONNX/resolve/main/yolo11l-seg.onnx",
    "https://huggingface.co/MikeLud/ObjectDetectionYOLO11-ONNX/resolve/main/yolo11l-seg.onnx",
)
YOLO11_SEG_PATH = BODY_DIR / "yolo11l-seg.onnx"
YOLOX_PATH = BODY_DIR / "yolox_m_humanart.onnx"

ANIME_HEAD_URL = (
    "https://huggingface.co/deepghs/imgutils-models/resolve/main/head_detect/head_detect_best_s.onnx"
)
ANIME_HEAD_PATH = APP_DIR / "models" / "anime_head_detect.onnx"
ANIME_FACE_PATH = APP_DIR / "models" / "anime_face_detect.onnx"

DINOV2_REG_REPO = "facebook/dinov2-with-registers-small"
DINOV2_REG_PATH = REID_DIR / "dinov2_vits14_reg4.onnx"
DINOV2_BASE_PATH = REID_DIR / "dinov2_vits14.onnx"
DINOV2_REG_PART = REID_DIR / "dinov2_vits14_reg4.onnx.part"
DINOV2_REG_PROBE = REID_DIR / "dinov2_vits14_reg4.probe.npz"


def _download_file(url: str, dest: Path, label: str) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "antigravity-downloader/1.0"})
    with urllib.request.urlopen(req, timeout=60) as resp, open(part, "wb") as out:
        total = int(resp.headers.get("Content-Length") or 0)
        done, next_report = 0, 0.1
        while True:
            chunk = resp.read(1 << 20)
            if not chunk:
                break
            out.write(chunk)
            done += len(chunk)
            if total and done / total >= next_report:
                print(f"[{label}] {done / 1e6:.1f}/{total / 1e6:.1f} MB", flush=True)
                next_report += 0.1
    if part.stat().st_size < 1024 * 1024:
        size = part.stat().st_size
        part.unlink(missing_ok=True)
        raise IOError(f"{label}: downloaded file too small ({size} bytes)")
    return part


def verify_rtmpose_l(path: Path) -> None:
    import onnxruntime as ort
    from onnx_providers import safe_session_options

    sess = ort.InferenceSession(
        str(path),
        sess_options=safe_session_options(),
        providers=["CPUExecutionProvider"],
    )
    shape = sess.get_inputs()[0].shape
    if len(shape) != 4 or (isinstance(shape[2], int) and shape[2] != 384) or (
        isinstance(shape[3], int) and shape[3] != 288
    ):
        raise ValueError(f"Unexpected RTMPose-l input shape: {shape}")


def download_rtmpose_l(url: str = RTMPOSE_L_URL, dest: Path = RTMPOSE_L_PATH) -> Path:
    if dest.is_file() and dest.stat().st_size > 40 * 1024 * 1024:
        verify_rtmpose_l(dest)
        print(f"[rtmpose-l] already installed & verified: {dest}")
        return dest
    zip_dest = dest.with_suffix(".zip")
    part_zip = _download_file(url, zip_dest, "rtmpose-l")
    os.replace(part_zip, zip_dest)
    part_onnx = dest.with_name(dest.name + ".part")
    try:
        with zipfile.ZipFile(zip_dest) as zf:
            member = next(n for n in zf.namelist() if n.endswith("end2end.onnx"))
            with zf.open(member) as src, open(part_onnx, "wb") as out:
                while True:
                    chunk = src.read(1 << 20)
                    if not chunk:
                        break
                    out.write(chunk)
        verify_rtmpose_l(part_onnx)
        os.replace(part_onnx, dest)
        print(f"[rtmpose-l] ready: {dest} ({dest.stat().st_size / 1e6:.1f} MB)")
        return dest
    finally:
        zip_dest.unlink(missing_ok=True)
        part_onnx.unlink(missing_ok=True)


def verify_yolo11_seg(path: Path) -> None:
    import onnxruntime as ort
    from onnx_providers import safe_session_options

    sess = ort.InferenceSession(
        str(path),
        sess_options=safe_session_options(),
        providers=["CPUExecutionProvider"],
    )
    outs = sess.get_outputs()
    if len(outs) < 2:
        raise ValueError(f"Expected 2 outputs for YOLO11-seg, got {len(outs)}")
    inp_name = sess.get_inputs()[0].name
    dummy = np.zeros((1, 3, 640, 640), dtype=np.float32)
    out0, out1 = sess.run(None, {inp_name: dummy})[:2]
    if out0.ndim != 3 or out0.shape[1] < 4 + 1 + 32:
        raise ValueError(f"Unexpected YOLO11-seg output0 shape: {out0.shape}")
    if out1.ndim != 4 or out1.shape[1] != 32:
        raise ValueError(f"Unexpected YOLO11-seg output1 shape: {out1.shape}")


def download_yolo11_seg(
    url: Optional[str] = None,
    dest: Path = YOLO11_SEG_PATH,
    export_ultralytics: bool = False,
) -> Path:
    if dest.is_file() and dest.stat().st_size > 20 * 1024 * 1024:
        verify_yolo11_seg(dest)
        print(f"[yolo11-seg] already installed & verified: {dest}")
        return dest
    if export_ultralytics:
        from ultralytics import YOLO

        dest.parent.mkdir(parents=True, exist_ok=True)
        model = YOLO("yolo11l-seg.pt")
        exported = Path(model.export(format="onnx", imgsz=640, opset=17, simplify=False))
        part = dest.with_name(dest.name + ".part")
        os.replace(exported, part)
        verify_yolo11_seg(part)
        os.replace(part, dest)
        print(f"[yolo11-seg] exported & verified: {dest}")
        return dest

    urls = (url,) if url else YOLO11_SEG_URLS
    last_err: Optional[Exception] = None
    for candidate in urls:
        part = dest.with_name(dest.name + ".part")
        try:
            print(f"[yolo11-seg] downloading from {candidate}", flush=True)
            part = _download_file(candidate, dest, "yolo11-seg")
            verify_yolo11_seg(part)
            os.replace(part, dest)
            print(f"[yolo11-seg] ready: {dest} ({dest.stat().st_size / 1e6:.1f} MB)")
            return dest
        except Exception as exc:
            last_err = exc
            part.unlink(missing_ok=True)
            print(f"[yolo11-seg] failed from {candidate}: {exc}", flush=True)
    raise RuntimeError(f"Could not download yolo11l-seg.onnx: {last_err}")


def export_dinov2_reg(
    part_path: Path = DINOV2_REG_PART,
    probe_path: Path = DINOV2_REG_PROBE,
) -> Path:
    """Step 1 (run with venv_ai): CPU-only export of facebook/dinov2-with-registers-small."""
    import torch
    from transformers import AutoModel

    part_path.parent.mkdir(parents=True, exist_ok=True)
    print(f"[dinov2-reg] loading {DINOV2_REG_REPO} on CPU...", flush=True)
    backbone = AutoModel.from_pretrained(DINOV2_REG_REPO).eval().cpu()

    class _ClsWrapper(torch.nn.Module):
        def __init__(self, net):
            super().__init__()
            self.net = net

        def forward(self, pixel_values):
            out = self.net(pixel_values=pixel_values)
            return out.last_hidden_state[:, 0, :]

    wrapper = _ClsWrapper(backbone).eval()
    rng = np.random.default_rng(42)
    probe_in = rng.standard_normal((2, 3, 224, 224)).astype(np.float32)
    with torch.no_grad():
        # Compute ground-truth output from original unmodified model before baking 224x224 pos_embed.
        probe_out = wrapper(torch.from_numpy(probe_in)).numpy().astype(np.float32)

        # Pre-bake 224x224 positional embeddings once so ONNX export avoids aten::_upsample_bicubic2d_aa.
        emb = backbone.embeddings
        dummy_patches = emb.patch_embeddings(torch.zeros((1, 3, 224, 224), dtype=torch.float32))
        cls_tok = emb.cls_token.expand(1, -1, -1)
        tokens_with_cls = torch.cat((cls_tok, dummy_patches), dim=1)
        pos_224 = emb.interpolate_pos_encoding(tokens_with_cls, 224, 224).detach().clone()
        emb.position_embeddings = torch.nn.Parameter(pos_224)
        emb.interpolate_pos_encoding = lambda embeddings, height, width: emb.position_embeddings
        backbone.config.image_size = 224
        if hasattr(emb.patch_embeddings, "image_size"):
            emb.patch_embeddings.image_size = (224, 224)

        torch.onnx.export(
            wrapper,
            (torch.from_numpy(probe_in[:1]),),
            str(part_path),
            input_names=["pixel_values"],
            output_names=["cls_embedding"],
            dynamic_axes={"pixel_values": {0: "batch"}, "cls_embedding": {0: "batch"}},
            opset_version=17,
        )
    np.savez(probe_path, inputs=probe_in, outputs=probe_out)
    print(f"[dinov2-reg] exported part -> {part_path} ({part_path.stat().st_size / 1e6:.1f} MB)")
    print("[dinov2-reg] now run with venv: download_accuracy_models.py --dinov2-reg --verify")
    return part_path


def verify_dinov2_reg(
    part_path: Path = DINOV2_REG_PART,
    probe_path: Path = DINOV2_REG_PROBE,
    dest: Path = DINOV2_REG_PATH,
) -> Path:
    """Step 2 (run with venv): verify dynamic batch & numerical parity, then atomically promote."""
    import onnxruntime as ort
    from onnx_providers import safe_session_options

    src = part_path if part_path.is_file() else dest
    if not src.is_file():
        raise FileNotFoundError(f"Missing ONNX file: {part_path} (run export with venv_ai first)")
    sess = ort.InferenceSession(
        str(src),
        sess_options=safe_session_options(),
        providers=["CPUExecutionProvider"],
    )
    inp_name = sess.get_inputs()[0].name
    if probe_path.is_file():
        with np.load(probe_path) as data:
            probe_in = data["inputs"].astype(np.float32)
            probe_out = data["outputs"].astype(np.float32)
        out1 = sess.run(None, {inp_name: probe_in[:1]})[0]
        out2 = sess.run(None, {inp_name: probe_in})[0]
        if out1.shape != (1, 384) or out2.shape != (2, 384):
            raise ValueError(f"Unexpected dinov2-reg output shapes: {out1.shape}, {out2.shape}")
        max_diff = float(np.max(np.abs(out2 - probe_out)))
        if max_diff >= 1e-2:
            raise ValueError(f"dinov2-reg parity mismatch: max_diff={max_diff:.5f} >= 1e-2")
        print(f"[dinov2-reg] parity verified (max_diff={max_diff:.6f})")
    else:
        out1 = sess.run(None, {inp_name: np.zeros((1, 3, 224, 224), np.float32)})[0]
        out2 = sess.run(None, {inp_name: np.zeros((2, 3, 224, 224), np.float32)})[0]
        if out1.shape != (1, 384) or out2.shape != (2, 384):
            raise ValueError(f"Unexpected dinov2-reg output shapes: {out1.shape}, {out2.shape}")
    if src == part_path:
        os.replace(part_path, dest)
        probe_path.unlink(missing_ok=True)
    print(f"[dinov2-reg] ready: {dest} ({dest.stat().st_size / 1e6:.1f} MB)")
    return dest


def verify_anime_head(path: Path) -> None:
    import onnxruntime as ort
    from onnx_providers import safe_session_options

    sess = ort.InferenceSession(
        str(path),
        sess_options=safe_session_options(),
        providers=["CPUExecutionProvider"],
    )
    inp = sess.get_inputs()[0]
    dummy = np.zeros((1, 3, 640, 640), dtype=np.float32)
    out = sess.run(None, {inp.name: dummy})[0]
    if out.ndim != 3 or min(out.shape[1], out.shape[2]) < 5:
        raise ValueError(f"Unexpected anime_head_detect output shape: {out.shape}")


def download_anime_head(url: str = ANIME_HEAD_URL, dest: Path = ANIME_HEAD_PATH) -> Path:
    if dest.is_file() and dest.stat().st_size > 5 * 1024 * 1024:
        verify_anime_head(dest)
        print(f"[anime-head] already installed & verified: {dest}")
        return dest
    part = _download_file(url, dest, "anime-head")
    try:
        verify_anime_head(part)
        os.replace(part, dest)
        print(f"[anime-head] ready: {dest} ({dest.stat().st_size / 1e6:.1f} MB)")
        return dest
    finally:
        part.unlink(missing_ok=True)


def print_status() -> None:
    items = [
        ("Person seg (upgraded)", YOLO11_SEG_PATH),
        ("Person det (baseline)", YOLOX_PATH),
        ("Pose (upgraded RTMPose-l)", RTMPOSE_L_PATH),
        ("Pose (baseline RTMPose-m)", RTMPOSE_M_PATH),
        ("Body DINOv2-reg4 (upgraded)", DINOV2_REG_PATH),
        ("Body DINOv2 (baseline)", DINOV2_BASE_PATH),
        ("Anime head det (upgraded)", ANIME_HEAD_PATH),
        ("Anime face det (baseline)", ANIME_FACE_PATH),
    ]
    for label, path in items:
        if path.is_file():
            print(f"  [INSTALLED] {label:30s} {path.name} ({path.stat().st_size / 1e6:.1f} MB)")
        else:
            print(f"  [MISSING]   {label:30s} {path.name}")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Download / export upgraded accuracy ONNX models.")
    parser.add_argument("--status", action="store_true", help="Print installed vs missing models (read-only).")
    parser.add_argument("--rtmpose-l", action="store_true", help="Download RTMPose-l (384x288) ONNX.")
    parser.add_argument("--yolo11-seg", action="store_true", help="Download YOLO11l-seg ONNX.")
    parser.add_argument("--url", default=None, help="Custom URL override for --yolo11-seg.")
    parser.add_argument("--export-ultralytics", action="store_true", help="Export YOLO11l-seg locally via ultralytics.")
    parser.add_argument("--dinov2-reg", action="store_true", help="Export (venv_ai) or verify (venv --verify) DINOv2-reg4.")
    parser.add_argument("--verify", action="store_true", help="Verify exported DINOv2-reg4 ONNX and promote atomically.")
    parser.add_argument("--anime-head", action="store_true", help="Download anime/cartoon head detector ONNX.")
    args = parser.parse_args(argv)

    if args.status or not (args.rtmpose_l or args.yolo11_seg or args.dinov2_reg or args.anime_head):
        print_status()
        return 0

    if args.rtmpose_l:
        download_rtmpose_l()
    if args.yolo11_seg:
        download_yolo11_seg(url=args.url, export_ultralytics=args.export_ultralytics)
    if args.anime_head:
        download_anime_head()
    if args.dinov2_reg:
        if args.verify:
            verify_dinov2_reg()
        else:
            export_dinov2_reg()
    return 0


if __name__ == "__main__":
    sys.exit(main())
