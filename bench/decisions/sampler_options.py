"""The reference sampler under the choices the port of nuts-rs leaves open (MODEL.md "Sampler").
    .venv/bin/python bench/decisions/sampler_options.py"""

from __future__ import annotations

import json
import platform
import sys
from multiprocessing import Pool
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reference"))

import dataset_files as files  # noqa: E402
import dataset_models  # noqa: E402
import diagnostics_reference as diagnostics  # noqa: E402
import model_reference as model  # noqa: E402
import sampler_reference as sampler  # noqa: E402
import synthetic  # noqa: E402
from results import write_result  # noqa: E402

# The measurement's own settings, which do not follow the reference's defaults.
CHAINS = 4
WARMUP = 1000
DRAWS = 1000
TARGET_ACCEPT = 0.95
SEEDS = (20261205, 7)
BOTH = "draws_and_gradients"
# name: (settings, seeds)
VARIANTS = {
    "draws": ({"scale_from": "draws"}, SEEDS),
    "draws_and_gradients": ({"scale_from": BOTH}, SEEDS),
    "draws_and_gradients_no_jitter": ({"scale_from": BOTH, "step_jitter": 0.0}, SEEDS[:1]),
    "draws_and_gradients_unit_start": ({"scale_from": BOTH, "initial_scale": "unit"}, SEEDS[:1]),
    "draws_and_gradients_unit_start_no_jitter": ({"scale_from": BOTH, "initial_scale": "unit", "step_jitter": 0.0}, SEEDS[:1]),
}
MAKERS = {make.__name__: make for make in (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short)}


def load(name: str) -> model.ModelData:
    return dataset_models.model_data(files.read_csv(MAKERS[name]()))


def run(task: tuple[str, str, int, int]) -> dict:
    name, variant, seed, chain = task
    data = load(name)
    mode = model.quick_estimate(data)["theta"]
    settings, _ = VARIANTS[variant]
    out, chain_state = sampler.sample_chain(
        data, mode, seed, chain, warmup=WARMUP, draws=DRAWS, target_accept=TARGET_ACCEPT, **settings
    )
    warm, kept = out[:WARMUP], out[WARMUP:]
    return {
        "task": task,
        "theta": np.array([o["theta"] for o in kept]),
        "warmup_gradients": sum(o["n_steps"] for o in warm),
        "gradients": sum(o["n_steps"] for o in kept),
        "divergent_warmup": sum(o["diverging"] for o in warm),
        "divergent": sum(o["diverging"] for o in kept),
        "max_depth_reached": sum(o["max_depth_reached"] for o in kept),
        "mean_depth": float(np.mean([o["depth"] for o in kept])),
        "step": float(np.exp(chain_state.dual.log_step_adapted)),
        "accept": float(np.mean([o["accept"] for o in kept])),
    }


def expected(name: str) -> tuple[np.ndarray, np.ndarray]:
    """PyMC's posterior mean and sd of every unconstrained coordinate that posterior.json holds."""
    p = json.loads((files.BENCH / "golden" / "posterior.json").read_text())[name]["parameters"]
    rows = [*p["log_roi"], *p["alpha"], *p["ec"], *p["b"], p["sigma"]]
    return np.array([r["mean"] for r in rows]), np.array([r["sd"] for r in rows])


def summary(name: str, chains: list[dict]) -> dict:
    data = load(name)
    theta = np.stack([c["theta"] for c in chains])
    rhat = [diagnostics.rhat(theta[:, :, i]) for i in range(theta.shape[2])]
    ess = [diagnostics.ess_bulk(theta[:, :, i]) for i in range(theta.shape[2])]
    flat = theta.reshape(-1, theta.shape[2])
    parts = [model.constrain(t, data) for t in flat]
    constrained = np.array([np.concatenate([np.log(q["roi"]), q["alpha"], q["ec"], q["b"], np.ravel(q["sigma"])]) for q in parts])
    mean, sd = expected(name)
    gradients = sum(c["gradients"] for c in chains)
    return {
        "warmup_gradients": sum(c["warmup_gradients"] for c in chains),
        "gradients": gradients,
        "divergent_warmup": sum(c["divergent_warmup"] for c in chains),
        "divergent": sum(c["divergent"] for c in chains),
        "max_depth_reached": sum(c["max_depth_reached"] for c in chains),
        "mean_depth": float(np.mean([c["mean_depth"] for c in chains])),
        "step": [c["step"] for c in chains],
        "accept": float(np.mean([c["accept"] for c in chains])),
        "max_rhat": float(max(rhat)),
        "min_ess_bulk": float(min(ess)),
        "min_ess_per_1000_gradients": float(min(ess) / gradients * 1000.0),
        "max_mean_distance_in_sd": float(np.max(np.abs(constrained.mean(axis=0) - mean) / sd)),
        "sd_ratio_range": [float(np.min(constrained.std(axis=0, ddof=1) / sd)), float(np.max(constrained.std(axis=0, ddof=1) / sd))],
    }


def main() -> None:
    tasks = [
        (name, variant, seed, chain)
        for name in MAKERS
        for variant, (_, seeds) in VARIANTS.items()
        for seed in seeds
        for chain in range(CHAINS)
    ]
    with Pool() as pool:
        results = pool.map(run, tasks, chunksize=1)
    out = {
        "variants": {variant: {"settings": settings, "seeds": list(seeds)} for variant, (settings, seeds) in VARIANTS.items()},
        "settings": {"chains": CHAINS, "warmup": WARMUP, "draws": DRAWS, "target_accept": TARGET_ACCEPT},
        "python": platform.python_version(),
        "numpy": np.__version__,
        "results": {},
    }
    for name in MAKERS:
        out["results"][name] = {
            variant: {str(seed): summary(name, [r for r in results if r["task"][:3] == (name, variant, seed)]) for seed in seeds}
            for variant, (_, seeds) in VARIANTS.items()
        }
    write_result("sampler_options", out)


if __name__ == "__main__":
    main()
