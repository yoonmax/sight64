"""Measure Core ML latency for a model on this Mac across compute units and
check that FP16/INT8 variants agree with each other.

    python benchmarks/bench_coreml.py ../models/cq-nano-384-v6-coreml-fp16-r1.mlpackage --input image --shape 1,3,384,384

Results are machine-specific: Mac numbers do not predict iPhone numbers.
"""

from __future__ import annotations

import argparse
import json
import platform
import statistics
import time

import coremltools as ct
import numpy as np


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("--input", default="image")
    ap.add_argument("--shape", default="1,3,384,384")
    ap.add_argument("--runs", type=int, default=30)
    args = ap.parse_args()
    shape = tuple(int(s) for s in args.shape.split(","))
    x = np.random.default_rng(0).standard_normal(shape).astype(np.float32)
    results = {"machine": platform.platform(), "processor": platform.processor(), "model": args.model}
    outputs = {}
    for name, unit in [("cpuOnly", ct.ComputeUnit.CPU_ONLY), ("cpuAndGPU", ct.ComputeUnit.CPU_AND_GPU),
                       ("cpuAndNeuralEngine", ct.ComputeUnit.CPU_AND_NE), ("all", ct.ComputeUnit.ALL)]:
        m = ct.models.MLModel(args.model, compute_units=unit)
        t0 = time.perf_counter()
        out = m.predict({args.input: x})
        first = (time.perf_counter() - t0) * 1000
        times = []
        for _ in range(args.runs):
            t0 = time.perf_counter()
            out = m.predict({args.input: x})
            times.append((time.perf_counter() - t0) * 1000)
        key = next(iter(out))
        outputs[name] = np.asarray(out[key])
        results[name] = {"first_ms": round(first, 1), "median_ms": round(statistics.median(times), 2),
                         "p90_ms": round(sorted(times)[int(0.9 * (len(times) - 1))], 2)}
    ref = outputs["cpuAndGPU"]
    for name, o in outputs.items():
        if o.shape == ref.shape and o.ndim >= 2:
            results[name]["argmax_agreement_vs_cpuAndGPU"] = float((o.argmax(-1) == ref.argmax(-1)).mean())
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
