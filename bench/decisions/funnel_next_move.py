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

from funnel import ROOT, THIN, THREADS, fit_mediators, fit_outcome, joined  # it puts bench/reference on the path
from funnel_trials import funnel_trial

import funnel_reference as funnel
import post_reference as post
import reliability_reference as reliability
from next_move import log_width
from next_move_methods import plans
from results import write_result
from synthetic import WEEKS_PER_YEAR

TRIAL_KINDS = ("usual", "strong", "mostly_indirect", "linked", "short")
KEYS = ("ratio", "direct_ratio")
# The plans plans() makes for four channels.
PLANS = 9
ESS_BOUNDS = (0.005, 0.01, 0.015, 0.02, 0.03, 0.04)


def run_of(dataset: dict, share_b: float) -> tuple[funnel.Funnel, np.ndarray, list[np.ndarray]]:
    """Every model of the dataset fitted: the models, the outcome model's draws and the mediators'."""
    its = fit_mediators(dataset)
    models, inputs = joined(dataset, share_b)
    outcome = fit_outcome(dataset, inputs)
    return models, np.array(outcome["draws"]), [np.array(m["draws"]) for m in its]


def widths(models: funnel.Funnel, draws: np.ndarray, its: list[np.ndarray], t: int) -> dict[str, list[float]]:
    """The width of each channel's total effect, and of its direct part, over the first `t` periods."""
    sums = np.array([funnel.decompose(theta, list(at), models).sums(0, t) for theta, *at in zip(draws, *its)])
    of = lambda x: [log_width(v) for v in x.T]  # noqa: E731
    return {"ratio": of(sums.sum(axis=2)), "direct_ratio": of(sums[:, :, 0])}


def saved(file: Path, make) -> dict:
    """What `file` holds, made and written whole first when it is not there."""
    if not file.exists():
        made = json.dumps(make())
        partial = file.with_suffix(".tmp")
        partial.write_text(made)
        partial.rename(file)
        print(file.stem, flush=True)
    return json.loads(file.read_text())


def fit_before(trial: tuple[str, int], cache: Path, share_b: float) -> dict:
    """The draws of the trial's own models, outcome model first."""

    def make() -> dict:
        _, draws, its = run_of(funnel_trial(*trial), share_b)
        return {"draws": [x.tolist() for x in (draws, *its)]}

    return saved(cache / "before" / f"{trial[0]}_{trial[1]}.json", make)


def run_plan(work: tuple[str, int, int], cache: Path, share_b: float) -> dict:
    """The next move of one plan of a trial, predicted and found by refitting."""
    kind, seed, index = work

    def make() -> dict:
        dataset = funnel_trial(kind, seed)
        t = len(dataset["kpi"])
        draws, *its = (np.array(x) for x in fit_before((kind, seed), cache, share_b)["draws"])
        models, _ = joined(dataset, share_b)
        name, plan = plans(np.column_stack(dataset["spend"]), WEEKS_PER_YEAR)[index]
        appended = funnel_trial(kind, seed, plan, noise_seed=1000 * seed + index)
        controls = list(dataset["controls"].values())
        base, _ = post.future_base_design(t, dataset["config"], len(plan), controls, [x[t:] for x in appended["controls"].values()])
        got = funnel.next_move(draws, its, models, base, plan, seed=index)
        before, after = widths(models, draws, its, t), widths(*run_of(appended, share_b), t)
        return {
            "name": dataset["name"],
            "kind": kind,
            "seed": seed,
            "plan": name,
            "ess_share": got["effective_draws"] / got["draws"],
            "predicted": {key: got[key].tolist() for key in KEYS},
            "refit": {key: [a / b for a, b in zip(after[key], before[key])] for key in KEYS},
        }

    return saved(cache / f"{kind}_{seed}_{index}.json", make)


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


def report(rows: list[dict]) -> dict:
    edges = (0.0, *ESS_BOUNDS, 1.0)
    between = lambda lo, hi: [p for p in rows if lo <= p["ess_share"] < hi]  # noqa: E731
    bound, seeds = reliability.FUNNEL_NEXT_MOVE_ESS_SHARE, sorted({p["seed"] for p in rows})
    of_seed = lambda s, lo, hi: [p for p in between(lo, hi) if p["seed"] == s]  # noqa: E731
    return {
        key: {
            "all": gaps(rows, key),
            "at_the_bound": {f"seed {s}": {"below": gaps(of_seed(s, 0.0, bound), key), "from it": gaps(of_seed(s, bound, 1.0), key)} for s in seeds},
            "by_ess_share": {f"{lo:g} to {hi:g}": gaps(between(lo, hi), key) for lo, hi in zip(edges, edges[1:])},
            "by_kind": {k: gaps([p for p in rows if p["kind"] == k], key) for k in dict.fromkeys(p["kind"] for p in rows)},
        }
        for key in KEYS
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache", type=Path, required=True, help="where each plan's answer is kept, so that a stopped run goes on")
    parser.add_argument("--share-b", type=float, required=True, help="the b of the Beta(1, b) of a mediator's share")
    parser.add_argument("--seeds", type=int, default=2)
    parser.add_argument("--report", action="store_true", help="only read the cache, and write bench/results/funnel_next_move.json")
    args = parser.parse_args()
    if not args.report:
        (args.cache / "before").mkdir(parents=True, exist_ok=True)
        subprocess.run(["npm", "run", "build"], cwd=ROOT / "npm", check=True, stdout=subprocess.DEVNULL)
        trials = [(k, s) for s in range(args.seeds) for k in TRIAL_KINDS]
        settings = {"cache": args.cache, "share_b": args.share_b}
        with ProcessPoolExecutor(THREADS) as pool:
            list(pool.map(partial(fit_before, **settings), trials))
            list(pool.map(partial(run_plan, **settings), [(*trial, i) for trial in trials for i in range(PLANS)]))
        return
    rows = [json.loads(f.read_text()) for f in sorted(args.cache.glob("*.json"))]
    out = report(rows)
    print(json.dumps(out, indent=1))
    settings = {"share_b": args.share_b, "thin": THIN, "replications": post.NEXT_MOVE_REPLICATIONS}
    write_result("funnel_next_move", {"settings": settings, **out, "plans": rows})


if __name__ == "__main__":
    main()
