"""Which way of predicting the narrowing of an interval to use for the next move:
bench/reference/next_move.py's importance weighting, Fisher update of the draws' covariance and
Laplace update against the yardstick, refitting with the periods appended.

For trials of bench/reference/synthetic.py (every type and effect, seeds 0 to SEEDS - 1): a full
run of the trial (bench/lib/fit.mjs, the engine under the default sampler); then for each plan of
the next quarter of a year (every channel at its mean spend over the last year; and each channel
paused or doubled, the others at that mean), both predictions from the run's draws, and the
yardstick: the KPI of those periods from the trial's truth (synthetic.continue_trial), the data
with them appended run again, and each channel's ROI over the trial's own periods read off the new
draws. For each channel the ratio of its log interval width after to before, predicted and found.
It records no time. Writes bench/results/next_move.json.

    .venv/bin/python bench/next_move.py [--seeds N]   (from the repository root; builds npm/ first)
"""

from __future__ import annotations

import datetime as dt
import json
import math
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "bench" / "reference"))

import model_reference as model  # noqa: E402
import next_move  # noqa: E402
import post_reference as post  # noqa: E402
import synthetic  # noqa: E402
import transform_reference as transform  # noqa: E402

SEEDS = 2
THIN = 4
REPLICATIONS = 30
FISHER_POINTS = 20
MULTIPLIERS = (0.0, 2.0)
THREADS = 4


def fit(kpi: np.ndarray, spend: np.ndarray, per_year: float, count: bool) -> np.ndarray:
    """The draws of a full run of the engine (bench/lib/fit.mjs), thinned to every THIN-th."""
    payload = {"kpi": kpi.tolist(), "spend": spend.T.tolist(), "periods_per_year": per_year, "count": count}
    out = subprocess.run(
        ["node", str(ROOT / "bench" / "lib" / "fit.mjs")], input=json.dumps(payload), capture_output=True, text=True, check=True
    )
    return np.array(json.loads(out.stdout)["draws"])[::THIN]


def engine_model(kpi: np.ndarray, spend: np.ndarray, per_year: float, count: bool) -> tuple[model.ModelData, dict]:
    """The model the engine builds for the same data (bench/lib/fit.mjs): the baseline the
    measurement was made with, that of the synthetic datasets."""
    t = kpi.size
    config = synthetic.fixture_config(t, per_year)
    base = [transform.knot_design(t, config["n_knots"])]
    if config["fourier_order"] > 0:
        base.append(transform.fourier_design(t, per_year, config["fourier_order"]))
    channels = None
    if count:
        mu, sd = model.paid_total_prior(float(kpi.sum()), spend.sum(axis=0))
        channels = [{"roi_mu": mu, "roi_sd": sd}] * spend.shape[1]
    return model.build_model_data(kpi, spend, np.column_stack(base), config["max_lag"], channels), config


def plans(spend: np.ndarray, per_year: float) -> list[tuple[str, np.ndarray]]:
    """The plans of the next quarter of a year: every channel at its mean over the last year, and
    each channel at each of MULTIPLIERS times that mean."""
    horizon = max(1, round(per_year / 4))
    mean = spend[-int(math.floor(per_year)) :].mean(axis=0)
    out = [("flat", np.tile(mean, (horizon, 1)))]
    for c in range(spend.shape[1]):
        for m in MULTIPLIERS:
            changed = mean.copy()
            changed[c] *= m
            out.append((f"{c}x{m:g}", np.tile(changed, (horizon, 1))))
    return out


def run_trial(args: tuple[str, str, int]) -> dict:
    kind, effect, seed = args
    trial = synthetic.trial(kind, effect, seed)
    kpi, spend, per_year, count = trial["kpi"], trial["spend"], trial["periods_per_year"], trial["count"]
    t, c = spend.shape
    draws = fit(kpi, spend, per_year, count)
    data, config = engine_model(kpi, spend, per_year, count)
    before = [next_move.log_width(r) for r in next_move.roi_draws(draws, data).T]
    rows = []
    for index, (name, plan) in enumerate(plans(spend, per_year)):
        future_base, _ = post.future_base_design(t, config, plan.shape[0], [], [])
        weighted = next_move.importance_shrink(draws, data, future_base, plan, REPLICATIONS, seed=index)
        linear = next_move.fisher_shrink(draws, data, future_base, plan, FISHER_POINTS, seed=index)
        laplace = next_move.laplace_shrink(data, future_base, plan)
        new_kpi = synthetic.continue_trial(kind, effect, seed, plan, noise_seed=1000 * seed + index)
        all_kpi, all_spend = np.concatenate([kpi, new_kpi]), np.vstack([spend, plan])
        refit = fit(all_kpi, all_spend, per_year, count)
        refit_data, _ = engine_model(all_kpi, all_spend, per_year, count)
        roi = np.array([post.decompose(theta, refit_data)[1][:t].sum(axis=0) / spend.sum(axis=0) for theta in refit])
        found = [next_move.log_width(roi[:, i]) / before[i] for i in range(c)]
        rows.append({"plan": name, "importance": weighted["ratio"], "ess": weighted["ess"], "fisher": linear["ratio"], "laplace": laplace["ratio"], "refit": found})
    print(f"{kind}_{effect}_{seed}", flush=True)
    return {"name": f"{kind}_{effect}_{seed}", "kind": kind, "effect": effect, "draws": int(draws.shape[0]), "plans": rows}


def summary(runs: list[dict]) -> dict:
    """Per method, over every plan and channel: the correlation of log predicted and log found
    ratios, the median and 90% point of |log predicted - log found|, the mean of each; and per
    trial and channel, how often the plan a method expects to narrow it most is the one that did."""
    found = np.log([r for t in runs for p in t["plans"] for r in p["refit"]])
    out = {"pairs": int(found.size), "found_mean": float(np.exp(found.mean()))}
    for method in ("importance", "fisher", "laplace"):
        got = np.log([r for t in runs for p in t["plans"] for r in p[method]])
        gap = np.sort(np.abs(got - found))
        best = []
        for t in runs:
            for i in range(len(t["plans"][0]["refit"])):
                best.append(int(np.argmin([p[method][i] for p in t["plans"]])) == int(np.argmin([p["refit"][i] for p in t["plans"]])))
        out[method] = {
            "correlation": float(np.corrcoef(got, found)[0, 1]),
            "gap_median": float(gap[gap.size // 2]),
            "gap_q90": float(gap[int(0.9 * gap.size)]),
            "mean": float(np.exp(got.mean())),
            "best_plan_agrees": round(sum(best) / len(best), 3),
        }
    return out


def main() -> None:
    seeds = int(sys.argv[sys.argv.index("--seeds") + 1]) if "--seeds" in sys.argv else SEEDS
    subprocess.run(["npm", "run", "build"], cwd=ROOT / "npm", check=True, stdout=subprocess.DEVNULL)
    work = [(k, f, s) for k in synthetic.TRIAL_KINDS for f in synthetic.TRIAL_EFFECTS for s in range(seeds)]
    with ThreadPoolExecutor(THREADS) as pool:
        runs = list(pool.map(run_trial, work))
    kinds = list(synthetic.TRIAL_KINDS)
    out = {
        "measured": dt.date.today().isoformat(),
        "engine_commit": subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip(),
        "settings": {"seeds": seeds, "thin": THIN, "replications": REPLICATIONS, "fisher_points": FISHER_POINTS, "multipliers": list(MULTIPLIERS)},
        "definitions": {
            "ratio": "log(q95 / q05) of a channel's ROI over the trial's periods, after the plan's periods over before",
            "best_plan_agrees": "per trial and channel, the plan with the smallest predicted ratio is the one with the smallest found",
        },
        "all": summary(runs),
        "by_type": {k: summary([r for r in runs if r["kind"] == k]) for k in kinds},
        "runs": runs,
    }
    (ROOT / "bench" / "results" / "next_move.json").write_text(json.dumps(out, indent=1) + "\n")
    print(json.dumps(out["all"], indent=1))
    print("bench/results/next_move.json")


if __name__ == "__main__":
    main()
