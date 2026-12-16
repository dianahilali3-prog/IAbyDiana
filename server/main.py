"""
Serveur local optionnel « IA by Diana » (PC Linux/Windows avec GPU NVIDIA, ou Mac Apple Silicon — lent).
Sur le même Wi-Fi que l'iPhone. L'app fonctionne sans ce serveur.

  GET  /health
  POST /video/generate   Wan 2.2 TI2V-5B (diffusers) : texte→vidéo, ou image→vidéo si `image` est fourni
  POST /tts/clone        Chatterbox Multilingual (MIT) : clonage vocal zero-shot, 23 langues dont fr / ar

Sécurité : jeton obligatoire (variable DIANA_TOKEN). N'exposez jamais ce port sur Internet.

  python -m venv .venv && source .venv/bin/activate
  pip install -r requirements.txt
  DIANA_TOKEN=un-long-secret uvicorn main:app --host 0.0.0.0 --port 8188
"""
from __future__ import annotations

import asyncio
import os
import re
import secrets
import shutil
import tempfile
import uuid
from pathlib import Path

from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, UploadFile
from fastapi.responses import FileResponse

TOKEN = os.environ.get("DIANA_TOKEN", "")
WAN_MODEL = os.environ.get("WAN_MODEL", "Wan-AI/Wan2.2-TI2V-5B-Diffusers")
WORK = Path(tempfile.gettempdir()) / "diana-server"
WORK.mkdir(exist_ok=True)

if not TOKEN:
    raise SystemExit("Définissez DIANA_TOKEN (jeton partagé avec l'app) avant de lancer le serveur.")

app = FastAPI(title="IA by Diana — serveur local")
_gpu_lock = asyncio.Lock()  # une génération lourde à la fois
_models: dict[str, object] = {}


def auth(authorization: str = Header(default="")) -> None:
    if not secrets.compare_digest(authorization.encode(), f"Bearer {TOKEN}".encode()):
        raise HTTPException(status_code=401, detail="jeton invalide")


async def save_upload(f: UploadFile, suffix: str) -> Path:
    path = WORK / f"{uuid.uuid4().hex}{suffix}"
    with path.open("wb") as out:
        shutil.copyfileobj(f.file, out)
    return path


def _device() -> str:
    import torch

    if torch.cuda.is_available():
        return "cuda"
    if torch.backends.mps.is_available():
        return "mps"
    return "cpu"


@app.get("/health", dependencies=[Depends(auth)])
async def health():
    try:
        device = _device()
    except ImportError:
        device = "torch non installé"
    return {"ok": True, "device": device, "loaded": sorted(_models)}


# ------------------------------------------------------------------ Vidéo : Wan 2.2 TI2V-5B


def _wan_pipelines():
    """Charge Wan 2.2 TI2V-5B une fois. Le même modèle sert au texte→vidéo et à l'image→vidéo."""
    if "wan_t2v" not in _models:
        import torch
        from diffusers import AutoencoderKLWan, WanImageToVideoPipeline, WanPipeline

        device = _device()
        dtype = torch.bfloat16 if device == "cuda" else torch.float32 if device == "cpu" else torch.float16
        vae = AutoencoderKLWan.from_pretrained(WAN_MODEL, subfolder="vae", torch_dtype=torch.float32)
        t2v = WanPipeline.from_pretrained(WAN_MODEL, vae=vae, torch_dtype=dtype)
        if device == "cuda":
            t2v.enable_model_cpu_offload()  # tient sur ~24 Go de VRAM
        else:
            t2v.to(device)
        _models["wan_t2v"] = t2v
        _models["wan_i2v"] = WanImageToVideoPipeline.from_pipe(t2v)
    return _models["wan_t2v"], _models["wan_i2v"]


NEGATIVE = ("blurry, low quality, static, distorted face, deformed hands, extra fingers, watermark, text, "
            "subtitles, jpeg artifacts, worst quality")


@app.post("/video/generate", dependencies=[Depends(auth)])
async def video_generate(prompt: str = Form(...), image: UploadFile | None = File(None)):
    img_path = await save_upload(image, ".jpg") if image else None
    out = WORK / f"{uuid.uuid4().hex}.mp4"

    def run():
        from diffusers.utils import export_to_video, load_image

        t2v, i2v = _wan_pipelines()
        common = dict(prompt=prompt, negative_prompt=NEGATIVE, height=704, width=1280,
                      num_frames=121, num_inference_steps=40, guidance_scale=5.0)
        if img_path:
            frames = i2v(image=load_image(str(img_path)), **common).frames[0]
        else:
            frames = t2v(**common).frames[0]
        export_to_video(frames, str(out), fps=24)

    async with _gpu_lock:
        try:
            await asyncio.to_thread(run)
        except Exception as e:  # message lisible côté iPhone
            raise HTTPException(500, f"Wan 2.2 : {type(e).__name__}: {e}") from e
        finally:
            if img_path:
                img_path.unlink(missing_ok=True)
    return FileResponse(out, media_type="video/mp4")


# ------------------------------------------------------------------ Voix : Chatterbox Multilingual


def _tts():
    if "tts" not in _models:
        from chatterbox.mtl_tts import ChatterboxMultilingualTTS

        _models["tts"] = ChatterboxMultilingualTTS.from_pretrained(device=_device())
    return _models["tts"]


def split_sentences(text: str, max_len: int = 250) -> list[str]:
    """Découpe en morceaux ≤ max_len caractères aux fins de phrase (., !, ?, ؟)."""
    parts, cur = [], ""
    for s in re.split(r"(?<=[.!?؟。])\s+", text.strip()):
        if not s:
            continue
        if cur and len(cur) + 1 + len(s) > max_len:
            parts.append(cur)
            cur = s
        else:
            cur = f"{cur} {s}".strip()
    if cur:
        parts.append(cur)
    return parts


@app.post("/tts/clone", dependencies=[Depends(auth)])
async def tts_clone(text: str = Form(...), language: str = Form("fr"), reference: UploadFile = File(...)):
    if not text.strip() or len(text) > 5000:
        raise HTTPException(400, "texte vide ou trop long (5000 caractères max)")
    ref = await save_upload(reference, Path(reference.filename or "ref.wav").suffix or ".wav")
    out = WORK / f"{uuid.uuid4().hex}.wav"

    def run():
        import torch
        import torchaudio as ta

        model = _tts()
        wavs = [model.generate(chunk, language_id=language, audio_prompt_path=str(ref)) for chunk in split_sentences(text)]
        ta.save(str(out), torch.cat(wavs, dim=-1), model.sr)

    async with _gpu_lock:
        try:
            await asyncio.to_thread(run)
        except Exception as e:
            raise HTTPException(500, f"Chatterbox : {type(e).__name__}: {e}") from e
        finally:
            ref.unlink(missing_ok=True)
    return FileResponse(out, media_type="audio/wav")
