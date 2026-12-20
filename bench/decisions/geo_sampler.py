"""The reference sampler on the geo datasets (MODEL.md "Geography", "Quick estimate and sampler"):
whether its defaults cope with the hierarchy. Records only what does not depend on the machine:
gradient evaluations, tree depth, divergent transitions, rhat, ess_bulk per gradient evaluation,
and how many true parameters the 90% intervals hold. Step 2-5 times the engine on the dev machine.

    .venv/bin/python bench/decisions/geo_sampler.py [--draws N] [--datasets geo_small,geo_skewed]
"""

from __future__ import annotations

import argparse
import json
import platform
import sys
from multiprocessing import Pool
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reference"))

import diagnostics_reference as diagnostics  # noqa: E402
import geo_reference as geo  # noqa: E402
import make_fixtures as mf  # noqa: E402
import sampler_reference as sampler  # noqa: E402
import synthetic  # noqa: E402

SEED = 20261205
MAKERS = {make.__name__: make for make in mf.GEO_DATASETS}


def load(name: str) -> tuple[dict, geo.GeoData]:
    dataset = mf.read_geo_csv(MAKERS[name]())
    return dataset, synthetic.geo_model_data(dataset)


def run(task: tuple[str, int, int, int]) -> dict:
    name, chain, warmup, draws = task
    _, data = load(name)
    mode = geo.quick_estimate(data)["theta"]
    out, _ = sampler.sample_chain(
        data, mode, SEED, chain, warmup=warmup, draws=draws, density=lambda x: geo.logp_and_grad(x, data)
    )
    warm, kept = out[:warmup], out[warmup:]
    return {
        "task": task,
        "theta": np.array([o["theta"] for o in kept]),
        "warmup_gradients": sum(o["n_steps"] for o in warm),
        "gradients": sum(o["n_steps"] for o in kept),
        "divergent_warmup": sum(o["diverging"] for o in warm),
        "divergent": sum(o["diverging"] for o in kept),
        "max_depth_reached": sum(o["max_depth_reached"] for o in kept),
        "depth": [o["depth"] for o in kept],
        "n_steps": [o["n_steps"] for o in kept],
    }


def truth_coverage(dataset: dict, data: geo.GeoData, flat: np.ndarray) -> dict:
    """For each kind of parameter with a known truth, how many of its true values lie within the
    5% to 95% quantiles of the draws (`flat`, draws x n_params), out of how many."""
    parts = [geo.constrain(t, data) for t in flat]
    true = dataset["true"]
    g0 = data.baseline_geo
    truths = {
        "roi": (lambda p: p["roi"], np.array(true["roi"])),
        "alpha": (lambda p: p["alpha"], np.array(true["alpha"])),
        "ec": (lambda p: p["ec"], np.array(true["ec"])),
        "slope": (lambda p: p["slope"][data.is_rf], np.array(true["slope"])[data.is_rf]),
        "eta": (lambda p: p["eta"], np.array(true["eta"])),
        "z": (lambda p: p["z"].reshape(-1), np.array(true["z"]).reshape(-1)),
        "tau": (lambda p: np.delete(p["tau"], g0), np.delete(np.array(true["tau"]), g0)),
        "gamma": (lambda p: p["gamma"].reshape(-1), np.array(true["gamma"]).reshape(-1)),
        "sigma": (lambda p: p["sigma"], np.array([true["sigma"]])),
    }
    out = {}
    for name, (pick, value) in truths.items():
        draws = np.array([pick(p) for p in parts])
        low, high = np.quantile(draws, [0.05, 0.95], axis=0)
        out[name] = {"held": int(np.sum((low <= value) & (value <= high))), "of": int(value.size)}
    return out


def summary(name: str, chains: list[dict]) -> dict:
    dataset, data = load(name)
    theta = np.stack([c["theta"] for c in chains])
    rhat = [diagnostics.rhat(theta[:, :, i]) for i in range(theta.shape[2])]
    ess = [diagnostics.ess_bulk(theta[:, :, i]) for i in range(theta.shape[2])]
    gradients = sum(c["gradients"] for c in chains)
    depth = np.concatenate([c["depth"] for c in chains])
    steps = np.concatenate([c["n_steps"] for c in chains])
    names = mf.geo_coordinate_names(dataset, data)
    return {
        "n_params": data.n_params,
        "warmup_gradients": sum(c["warmup_gradients"] for c in chains),
        "gradients": gradients,
        "gradients_per_transition": float(steps.mean()),
        "mean_depth": float(depth.mean()),
        "max_depth": int(depth.max()),
        "divergent_warmup": sum(c["divergent_warmup"] for c in chains),
        "divergent": sum(c["divergent"] for c in chains),
        "max_depth_reached": sum(c["max_depth_reached"] for c in chains),
        "max_rhat": float(max(rhat)),
        "max_rhat_at": names[int(np.argmax(rhat))],
        "min_ess_bulk": float(min(ess)),
        "min_ess_bulk_at": names[int(np.argmin(ess))],
        "min_ess_per_1000_gradients": float(min(ess) / gradients * 1000.0),
        "truth_in_90": truth_coverage(dataset, data, theta.reshape(-1, theta.shape[2])),
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--warmup", type=int, default=sampler.SAMPLER_WARMUP)
    parser.add_argument("--draws", type=int, default=1000)
    parser.add_argument("--datasets", default=",".join(MAKERS))
    args = parser.parse_args()
    names = args.datasets.split(",")
    tasks = [(name, chain, args.warmup, args.draws) for name in names for chain in range(sampler.SAMPLER_CHAINS)]
    with Pool() as pool:
        results = pool.map(run, tasks, chunksize=1)
    out = {
        "settings": {
            "chains": sampler.SAMPLER_CHAINS,
            "warmup": args.warmup,
            "draws": args.draws,
            "target_accept": sampler.SAMPLER_TARGET_ACCEPT,
            "max_depth": sampler.SAMPLER_MAX_DEPTH,
            "seed": SEED,
        },
        "python": platform.python_version(),
        "numpy": np.__version__,
        "results": {name: summary(name, [r for r in results if r["task"][0] == name]) for name in names},
    }
    path = mf.BENCH / "results" / "geo_sampler.json"
    path.write_text(json.dumps(out, indent=1) + "\n")
    print("wrote", path)


if __name__ == "__main__":
    main()
