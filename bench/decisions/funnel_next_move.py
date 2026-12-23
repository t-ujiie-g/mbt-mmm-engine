"""The next move of a full funnel (MODEL.md "Next move of a full funnel") against refitting every
model with the plan's periods appended, on the trials of funnel_trials.py.
    .venv/bin/python bench/decisions/funnel_next_move.py --cache DIR --share-b B [--seeds N] [--report]"""

from __future__ import annotations

import argparse
import json
import subprocess
from concurrent.futures import ProcessPoolExecutor
from functools import partial
from pathlib import Path

import numpy as np

from funnel import ROOT, THIN, THREADS, fit_mediators, joined  # it puts bench/reference on the path
from funnel_trials import funnel_trial

import funnel_reference as funnel
import post_reference as post
from next_move import log_width
from next_move_methods import plans
from results import write_result
from synthetic import WEEKS_PER_YEAR

TRIAL_KINDS = ("usual", "strong", "mostly_indirect", "linked", "short")
KEYS = ("ratio", "direct_ratio")
ESS_BOUNDS = (0.05, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6)


def run_of(dataset: dict, share_b: float) -> tuple[funnel.Funnel, np.ndarray, list[np.ndarray]]:
    """Every model of the dataset fitted: the models, the outcome model's draws and the mediators'."""
    its = fit_mediators(dataset)
    models, outcome = joined(dataset, share_b, its)
    return models, np.array(outcome["draws"]), [np.array(m["draws"]) for m in its]


def widths(models: funnel.Funnel, draws: np.ndarray, its: list[np.ndarray], t: int) -> dict[str, list[float]]:
    """The width of each channel's total effect, and of its direct part, over the first `t` periods."""
    sums = np.array([funnel.decompose(theta, list(at), models).sums(0, t) for theta, *at in zip(draws, *its)])
    of = lambda x: [log_width(v) for v in x.T]  # noqa: E731
    return {"ratio": of(sums.sum(axis=2)), "direct_ratio": of(sums[:, :, 0])}


def run_trial(trial: tuple[str, int], cache: Path, share_b: float) -> None:
    kind, seed = trial
    file = cache / f"{kind}_{seed}.json"
    if file.exists():
        return
    dataset = funnel_trial(kind, seed)
    t = len(dataset["kpi"])
    models, draws, its = run_of(dataset, share_b)
    before = widths(models, draws, its, t)
    rows = []
    for index, (name, plan) in enumerate(plans(np.column_stack(dataset["spend"]), WEEKS_PER_YEAR)):
        appended = funnel_trial(kind, seed, plan, noise_seed=1000 * seed + index)
        controls = list(dataset["controls"].values())
        base, _ = post.future_base_design(t, dataset["config"], len(plan), controls, [x[t:] for x in appended["controls"].values()])
        got = funnel.next_move(draws, its, models, base, plan, seed=index)
        after = widths(*run_of(appended, share_b), t)
        rows.append(
            {
                "plan": name,
                "ess_share": got["effective_draws"] / got["draws"],
                "predicted": {key: got[key].tolist() for key in KEYS},
                "refit": {key: [a / b for a, b in zip(after[key], before[key])] for key in KEYS},
            }
        )
    file.write_text(json.dumps({"name": dataset["name"], "kind": kind, "before": before, "plans": rows}))
    print(dataset["name"], flush=True)


def gaps(rows: list[dict], key: str) -> dict:
    """How far the predicted log ratios of the plans `rows` are from the refits'."""
    if not rows:
        return {"plans": 0}
    got, found = (np.log([r for p in rows for r in p[of][key]]) for of in ("predicted", "refit"))
    gap = np.abs(got - found)
    return {
        "plans": len(rows),
        "predicted_mean": float(np.exp(got.mean())),
        "refit_mean": float(np.exp(found.mean())),
        "correlation": float(np.corrcoef(got, found)[0, 1]),
        "gap_median": float(np.median(gap)),
        "gap_q90": float(np.quantile(gap, 0.9)),
    }


def report(runs: list[dict]) -> dict:
    rows = [p for r in runs for p in r["plans"]]
    edges = (0.0, *ESS_BOUNDS, 1.0)
    between = lambda lo, hi: [p for p in rows if lo <= p["ess_share"] < hi]  # noqa: E731
    return {
        key: {
            "all": gaps(rows, key),
            "by_ess_share": {f"{lo:g} to {hi:g}": gaps(between(lo, hi), key) for lo, hi in zip(edges, edges[1:])},
            "by_kind": {k: gaps([p for r in runs if r["kind"] == k for p in r["plans"]], key) for k in dict.fromkeys(r["kind"] for r in runs)},
        }
        for key in KEYS
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache", type=Path, required=True, help="where each trial's plans are kept, so that a stopped run goes on")
    parser.add_argument("--share-b", type=float, required=True, help="the b of the Beta(1, b) of a mediator's share")
    parser.add_argument("--seeds", type=int, default=2)
    parser.add_argument("--report", action="store_true", help="only read the cache, and write bench/results/funnel_next_move.json")
    args = parser.parse_args()
    if not args.report:
        args.cache.mkdir(parents=True, exist_ok=True)
        subprocess.run(["npm", "run", "build"], cwd=ROOT / "npm", check=True, stdout=subprocess.DEVNULL)
        work = [(k, s) for s in range(args.seeds) for k in TRIAL_KINDS]
        with ProcessPoolExecutor(THREADS) as pool:
            list(pool.map(partial(run_trial, cache=args.cache, share_b=args.share_b), work))
        return
    runs = [json.loads(f.read_text()) for f in sorted(args.cache.glob("*.json"))]
    out = report(runs)
    print(json.dumps(out, indent=1))
    settings = {"share_b": args.share_b, "thin": THIN, "replications": post.NEXT_MOVE_REPLICATIONS}
    write_result("funnel_next_move", {"settings": settings, **out, "runs": runs})


if __name__ == "__main__":
    main()
