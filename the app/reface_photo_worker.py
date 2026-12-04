"""Offline venv_ai PyTorch CUDA worker for Photo Reface 2.0 (Face-Only LoRA Inpainting)."""

import base64
import io
import json
import os
import sys
from pathlib import Path

PREFIX = "@@reface_photo_lora "


def _png_b64(pil_image) -> str:
    buf = io.BytesIO()
    pil_image.save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode("ascii")


def _load_lora(pipe, lora_path: str, lora_scale: float) -> None:
    try:
        from lora_generate import load_person_lora
        load_person_lora(pipe, lora_path, lora_scale=float(lora_scale))
        return
    except Exception:
        pass
    pipe.load_lora_weights(lora_path, adapter_name="person_lora")
    if hasattr(pipe, "set_adapters"):
        pipe.set_adapters(["person_lora"], adapter_weights=[float(lora_scale)])


def main() -> None:
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    os.environ["TOKENIZERS_PARALLELISM"] = "false"

    try:
        import torch
        from diffusers import DPMSolverMultistepScheduler, StableDiffusionInpaintPipeline
        from PIL import Image

        raw = sys.stdin.buffer.read(32 * 1024 * 1024 + 1)
        if len(raw) > 32 * 1024 * 1024:
            raise ValueError("Photo LoRA Reface request is too large.")
        req = json.loads(raw.decode("utf-8"))

        model_dir = str(req["model_dir"])
        lora_path = str(req["lora_path"])
        trigger_word = str(req.get("trigger_word", ""))
        strength = float(req.get("strength", 0.62))
        steps = int(req.get("steps", 28))
        lora_scale = float(req.get("lora_scale", 0.85))
        guidance_scale = float(req.get("guidance_scale", 5.5))
        seed = int(req.get("seed", -1))
        prompt = req.get("prompt") or (
            f"raw candid photograph of {trigger_word} person, natural lighting matching the scene, "
            "realistic skin pores and micro-texture, natural eyes and expression, sharp DSLR focus, 35mm photography"
        )
        negative_prompt = req.get("negative_prompt") or (
            "plastic skin, airbrushed, CGI, 3d render, wax figure, doll, over-smoothed, "
            "deformed, asymmetric eyes, blurry, cartoon, anime, painting, watermark"
        )

        init_image = Image.open(io.BytesIO(base64.b64decode(req["crop_png_b64"], validate=True))).convert("RGB")
        mask_image = Image.open(io.BytesIO(base64.b64decode(req["mask_png_b64"], validate=True))).convert("L")
        width, height = init_image.size

        device = "cuda" if torch.cuda.is_available() else "cpu"
        dtype = torch.float16 if device == "cuda" else torch.float32

        pipe = StableDiffusionInpaintPipeline.from_pretrained(
            model_dir,
            torch_dtype=dtype,
            local_files_only=True,
            use_safetensors=True,
            safety_checker=None,
            requires_safety_checker=False,
        )
        pipe.scheduler = DPMSolverMultistepScheduler.from_config(
            pipe.scheduler.config,
            use_karras_sigmas=True,
        )
        _load_lora(pipe, lora_path, lora_scale)

        if hasattr(pipe, "enable_attention_slicing"):
            pipe.enable_attention_slicing()
        if hasattr(pipe, "enable_vae_slicing"):
            pipe.enable_vae_slicing()
        if device == "cuda":
            pipe.enable_model_cpu_offload()
        else:
            pipe.to(device)
        pipe.set_progress_bar_config(disable=True)

        tokenizer = getattr(pipe, "tokenizer", None)
        if tokenizer is not None and hasattr(tokenizer, "model_max_length"):
            max_len = tokenizer.model_max_length
            if len(tokenizer(prompt, truncation=False).input_ids) > max_len:
                ids = tokenizer(prompt, truncation=True, max_length=max_len - 2).input_ids
                prompt = tokenizer.decode(ids, skip_special_tokens=True)

        generator = torch.Generator(device="cpu")
        if seed >= 0:
            generator.manual_seed(seed)
        else:
            generator.seed()

        out = pipe(
            prompt=prompt,
            negative_prompt=negative_prompt,
            image=init_image,
            mask_image=mask_image,
            height=height,
            width=width,
            strength=strength,
            num_inference_steps=steps,
            guidance_scale=guidance_scale,
            generator=generator,
        )
        result_img = out.images[0].convert("RGB")
        print(PREFIX + json.dumps({"ok": True, "image_png_b64": _png_b64(result_img)}), flush=True)
    except Exception as exc:
        print(PREFIX + json.dumps({"ok": False, "error": f"{type(exc).__name__}: {exc}"}), flush=True)
        sys.exit(1)


if __name__ == "__main__":
    main()
