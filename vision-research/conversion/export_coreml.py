"""Export a trained square classifier to ONNX and Core ML, optionally
quantized, and check that predictions survive conversion.

    python conversion/export_coreml.py runs/square_classifier/<run>/best.pt --out ../models/sight64-square-v1
    python conversion/export_coreml.py <ckpt> --quantize int8

Converting to Core ML does not by itself make inference faster: measure it
with benchmarks/bench_coreml.py on the target device.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from training.train_square_classifier import build_model  # noqa: E402


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("checkpoint", type=Path)
    ap.add_argument("--out", type=Path, default=Path("exports/sight64-square"))
    ap.add_argument("--quantize", choices=["none", "fp16", "int8"], default="fp16")
    args = ap.parse_args()

    ckpt = torch.load(args.checkpoint, map_location="cpu")
    model = build_model(ckpt["arch"])
    model.load_state_dict(ckpt["state_dict"])
    model.eval()
    crop = ckpt["crop"]
    example = torch.randn(64, 3, crop, crop)
    args.out.parent.mkdir(parents=True, exist_ok=True)

    onnx_path = args.out.with_suffix(".onnx")
    torch.onnx.export(model, example, onnx_path, input_names=["squares"], output_names=["logits"], opset_version=17)
    print(f"ONNX -> {onnx_path}")

    import coremltools as ct

    traced = torch.jit.trace(model, example)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="squares", shape=example.shape)],
        outputs=[ct.TensorType(name="logits")],
        compute_precision=ct.precision.FLOAT32 if args.quantize == "none" else ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS17,
    )
    if args.quantize == "int8":
        import coremltools.optimize as cto

        config = cto.coreml.OptimizationConfig(global_config=cto.coreml.OpLinearQuantizerConfig(mode="linear_symmetric"))
        mlmodel = cto.coreml.linear_quantize_weights(mlmodel, config)
    mlmodel.short_description = "sight64 per-square chess piece classifier (13 classes, canonical a8..h1 order)"
    pkg = args.out.with_suffix(".mlpackage")
    mlmodel.save(str(pkg))
    print(f"Core ML -> {pkg}")

    # Agreement check (runs Core ML only on macOS).
    with torch.no_grad():
        ref = model(example).argmax(-1).numpy()
    try:
        pred = mlmodel.predict({"squares": example.numpy()})["logits"].argmax(-1)
        agree = float((pred == ref).mean())
        print(f"argmax agreement torch vs Core ML ({args.quantize}): {agree:.4f}")
    except Exception as exc:  # pragma: no cover - platform dependent
        print(f"Core ML prediction check skipped: {exc}")


if __name__ == "__main__":
    main()
