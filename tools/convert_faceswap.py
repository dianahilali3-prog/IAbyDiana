"""
Produit le modèle de face swap IA de l'app (dossier `faceswap/` + `faceswap.zip`).

Modèles : inswapper_128 (InsightFace) + ArcFace w600k_r50, au format ONNX.
Chemin : ONNX → PyTorch (onnx2torch) → coremltools → .mlpackage (iOS 18+).
(coremltools n'a plus de convertisseur ONNX direct.)

Le modèle inswapper prend un vecteur d'identité, pas une image :
    latent = normalize( normalize(arcface(visage_112)) @ emap )
« emap » est la dernière initializer du graphe inswapper (même méthode qu'insightface).
On l'intègre dans `source_encoder.mlpackage` pour que l'app n'ait qu'un appel à faire.

Testé sous Linux (Python 3.12, torch 2.5.0, coremltools 8.3) : la partie PyTorch donne les mêmes
sorties qu'onnxruntime (écart max 8e-6 pour le swapper, 3e-7 pour l'encodeur).

Usage (Mac ou Linux, Python 3.10–3.12) :
  pip install torch==2.5.0 coremltools==8.3 onnx onnx2torch onnxruntime "numpy<2.1"
  python convert_faceswap.py --download --out faceswap
  → copier faceswap.zip sur l'iPhone (Fichiers), le toucher pour le décompresser,
    puis dans l'app : Réglages › Modèles › Face swap › Importer le dossier faceswap.
Usage avec des fichiers déjà présents :
  python convert_faceswap.py --swapper inswapper_128.onnx --arcface w600k_r50.onnx --out faceswap
"""
import argparse
import hashlib
import json
import shutil
import urllib.request
from pathlib import Path

import coremltools as ct
import numpy as np
import onnx
import torch
from onnx import numpy_helper
from onnx2torch import convert

# Miroir public des poids d'origine (dépôt facefusion-assets, publications GitHub).
SOURCES = {
    "inswapper_128.onnx": (
        "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/inswapper_128.onnx",
        "a290273ed497312095dac48cdef20feec9d5208298223dd01288ab202b54bea7",
    ),
    "arcface_w600k_r50.onnx": (
        "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/arcface_w600k_r50.onnx",
        "f1f79dc3b0b79a69f94799af1fffebff09fbd78fd96a275fd8f0cbbea23270d1",
    ),
}


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch(name: str, folder: Path) -> Path:
    url, digest = SOURCES[name]
    dest = folder / name
    if not dest.exists() or sha256(dest) != digest:
        print("Téléchargement", url)
        urllib.request.urlretrieve(url, dest)
    if sha256(dest) != digest:
        raise SystemExit(f"Empreinte SHA-256 inattendue pour {name} : fichier corrompu ou modifié.")
    return dest


def io_names(model: onnx.ModelProto):
    inits = {i.name for i in model.graph.initializer}
    ins = [(i.name, [d.dim_value for d in i.type.tensor_type.shape.dim]) for i in model.graph.input if i.name not in inits]
    return ins


class SourceEncoder(torch.nn.Module):
    def __init__(self, arcface: torch.nn.Module, emap: np.ndarray):
        super().__init__()
        self.arcface = arcface
        self.register_buffer("emap", torch.from_numpy(emap.astype(np.float32)))

    def forward(self, image):  # [1,3,112,112], RGB, (x-127.5)/127.5
        e = self.arcface(image)
        e = e / e.norm(dim=1, keepdim=True)
        latent = e @ self.emap
        return latent / latent.norm(dim=1, keepdim=True)


def check_against_onnxruntime(swapper_path: Path, sw_torch, enc_torch, arcface_path: Path, emap, target_name, source_name, S):
    """Compare la version PyTorch (celle qui est convertie) au modèle ONNX d'origine."""
    try:
        import onnxruntime as ort
    except ImportError:
        print("onnxruntime absent : vérification ignorée.")
        return
    rng = np.random.default_rng(0)
    t = rng.random((1, 3, S, S), dtype=np.float32)
    lat = rng.standard_normal((1, 512)).astype(np.float32)
    lat /= np.linalg.norm(lat)
    ref = ort.InferenceSession(str(swapper_path), providers=["CPUExecutionProvider"]).run(None, {target_name: t, source_name: lat})[0]
    with torch.no_grad():
        got = sw_torch(torch.from_numpy(t), torch.from_numpy(lat)).numpy()
    d1 = float(np.abs(got - ref).max())

    img = rng.random((1, 3, 112, 112), dtype=np.float32) * 2 - 1
    a = ort.InferenceSession(str(arcface_path), providers=["CPUExecutionProvider"])
    e = a.run(None, {a.get_inputs()[0].name: img})[0]
    e /= np.linalg.norm(e)
    l_ref = e @ emap
    l_ref /= np.linalg.norm(l_ref)
    with torch.no_grad():
        l_got = enc_torch(torch.from_numpy(img)).numpy()
    d2 = float(np.abs(l_got - l_ref).max())
    print(f"Vérification : swapper écart max {d1:.2e}, encodeur écart max {d2:.2e}")
    if d1 > 1e-3 or d2 > 1e-3:
        raise SystemExit("La conversion PyTorch ne reproduit pas le modèle ONNX : arrêt.")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--download", action="store_true", help="télécharge et vérifie les deux modèles ONNX")
    ap.add_argument("--swapper")
    ap.add_argument("--arcface")
    ap.add_argument("--out", default="faceswap")
    ap.add_argument("--fp32", action="store_true", help="poids FP32 pour le swapper (2× plus lourd)")
    args = ap.parse_args()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    if args.download:
        cache = out.parent / "onnx"
        cache.mkdir(parents=True, exist_ok=True)
        swapper_path, arcface_path = fetch("inswapper_128.onnx", cache), fetch("arcface_w600k_r50.onnx", cache)
    elif args.swapper and args.arcface:
        swapper_path, arcface_path = Path(args.swapper), Path(args.arcface)
    else:
        raise SystemExit("Indiquer --download, ou --swapper et --arcface.")

    # --- swapper
    sw_onnx = onnx.load(swapper_path)
    ins = io_names(sw_onnx)
    print("Swapper — entrées :", ins)
    emap = numpy_helper.to_array(sw_onnx.graph.initializer[-1])
    if emap.shape != (512, 512):
        raise SystemExit(f"emap inattendu {emap.shape} : ce n'est pas un modèle inswapper.")
    target_name = next(n for n, s in ins if len(s) == 4)
    source_name = next(n for n, s in ins if len(s) == 2)
    S = next(s for n, s in ins if len(s) == 4)[2] or 128
    if [n for n, _ in ins] != [target_name, source_name]:
        raise SystemExit("Ordre des entrées inattendu (target, source attendu).")
    sw_torch = convert(sw_onnx).eval()

    # --- encodeur source (ArcFace + emap)
    enc = SourceEncoder(convert(onnx.load(arcface_path)).eval(), emap).eval()

    check_against_onnxruntime(swapper_path, sw_torch, enc, arcface_path, emap, target_name, source_name, S)

    traced = torch.jit.trace(sw_torch, (torch.rand(1, 3, S, S), torch.rand(1, 512)))
    ml = ct.convert(
        traced,
        inputs=[ct.TensorType(name="target", shape=(1, 3, S, S)), ct.TensorType(name="source", shape=(1, 512))],
        outputs=[ct.TensorType(name="output")],
        minimum_deployment_target=ct.target.iOS18,
        compute_precision=ct.precision.FLOAT32 if args.fp32 else ct.precision.FLOAT16,
    )
    shutil.rmtree(out / "swapper.mlpackage", ignore_errors=True)
    ml.save(str(out / "swapper.mlpackage"))

    traced_enc = torch.jit.trace(enc, torch.rand(1, 3, 112, 112))
    ml_enc = ct.convert(
        traced_enc,
        inputs=[ct.TensorType(name="image", shape=(1, 3, 112, 112))],
        outputs=[ct.TensorType(name="latent")],
        minimum_deployment_target=ct.target.iOS18,
        compute_precision=ct.precision.FLOAT32,  # l'identité est sensible à la précision
    )
    shutil.rmtree(out / "source_encoder.mlpackage", ignore_errors=True)
    ml_enc.save(str(out / "source_encoder.mlpackage"))

    cfg = {
        "swapper": "swapper.mlpackage", "encoder": "source_encoder.mlpackage", "size": int(S),
        "targetInput": "target", "sourceInput": "source", "output": "output",
        "encoderInput": "image", "encoderOutput": "latent",
    }
    (out / "config.json").write_text(json.dumps(cfg, indent=2))
    archive = shutil.make_archive(str(out), "zip", root_dir=out.parent, base_dir=out.name)
    print("OK →", out.resolve(), "et", archive)


if __name__ == "__main__":
    main()
