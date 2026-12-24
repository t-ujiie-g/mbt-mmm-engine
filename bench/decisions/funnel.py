"""How a full funnel answers on trials with a known truth (funnel_trials.py), under several priors of
a mediator's share of the KPI, beside the model without mediators. funnel_report.py reads the runs.
    .venv/bin/python bench/decisions/funnel.py --cache DIR [--seeds N] [--first-seed F] [--kinds K ...]"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench" / "reference"))

import funnel_reference as funnel  # noqa: E402
import reliability_reference as reliability  # noqa: E402
import synthetic_funnel  # noqa: E402
from funnel_trials import KINDS, funnel_trial  # noqa: E402
from results import saved  # noqa: E402

# The `b` of the Beta(1, b) of a mediator's share.
SHARE_B = (99.0, 19.0, 9.0, 3.0)
THIN = 4
THREADS = 4


def fit(inputs: dict, flags: list[list[str]]) -> dict:
    """A full run of the engine (funnel_fit.mjs) on one of the models of funnel_inputs()."""
    channels = []
    for i, spec in enumerate(inputs["specs"]):
        priors = {key: value for key, value in spec.items() if key not in ("variable", "effect")}
        series = {"spend": inputs["spend"][i].tolist(), "media": inputs["media"][i].tolist(), "frequency": None}
        channels.append({"variable": spec.get("variable", "media"), "effect": spec.get("effect", "roi"), "priors": priors, "flags": flags[i], **series})
    model = {
        "kpi": inputs["kpi"][0].tolist(),
        "controls": [x.tolist() for x in inputs["controls"].values()],
        "channels": channels,
        "config": inputs["config"],
        "kpiValue": inputs["kpi_value"],
    }
    script = str(ROOT / "bench" / "decisions" / "funnel_fit.mjs")
    out = subprocess.run(["node", script], input=json.dumps({"model": model, "thin": THIN}), capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def joined(dataset: dict, share_b: float) -> tuple[funnel.Funnel, dict]:
    """The models of the dataset put together, and the inputs of the outcome model."""
    inputs = synthetic_funnel.funnel_inputs(dataset)
    for spec in inputs[0]["specs"][len(dataset["channels"]) :]:
        spec["share_b"] = share_b
    return synthetic_funnel.joined_models(dataset, inputs), inputs[0]


def fit_outcome(dataset: dict, inputs: dict) -> dict:
    """The fit of the outcome model."""
    return fit(inputs, [*dataset["flags"], *([] for _ in dataset["mediators"])])


def fit_mediators(dataset: dict) -> list[dict]:
    """The fit of each mediator's model."""
    return [fit(x, [[] for _ in x["specs"]]) for x in synthetic_funnel.funnel_inputs(dataset)[1:]]


def spread(values: np.ndarray, truth: float) -> dict:
    q05, q50, q95 = np.quantile(values, [0.05, 0.5, 0.95])
    return {"truth": truth, "q05": float(q05), "q50": float(q50), "q95": float(q95)}


def labelled(channel: dict) -> dict:
    return {"label": channel["label"], "flags": channel["flags"], "interval_ratio": channel["intervalRatio"], "contraction": channel["contraction"], "rhat": channel["rhat"], "ess_bulk": channel["essBulk"]}


def run_of(fitted: dict) -> dict:
    return {"divergent": fitted["run"]["divergent"], "draws": fitted["run"]["draws"], "data_level": fitted["run"]["dataLevel"], "flags": fitted["run"]["flags"]}


def answer(dataset: dict, share_b: float, its_mediators: list[dict]) -> dict:
    """What a full funnel says under one prior of the mediators: each channel's total and parts and
    each mediator's own part, all in units of sales, with the truth and the labels of the parts."""
    names, mediators, truth = dataset["channels"], dataset["mediators"], dataset["true"]
    models, inputs = joined(dataset, share_b)
    outcome = fit_outcome(dataset, inputs)
    draws = zip(np.array(outcome["draws"]), *(np.array(m["draws"]) for m in its_mediators))
    parts = [funnel.decompose(theta, list(at), models) for theta, *at in draws]
    sums = np.array([p.sums(0, models.outcome.n_times) for p in parts])
    own = np.array([p.own.sum(axis=0) for p in parts])
    channels = {}
    for i, c in enumerate(names):
        true = truth["parts"][c]
        each = {"direct": {**spread(sums[:, i, 0], true["direct"]), **labelled(outcome["channels"][i])}}
        for j, (key, m) in enumerate(mediators.items()):
            if c in m["moved_by"]:
                its = its_mediators[j]["channels"][m["moved_by"].index(c)]
                each[key] = {**spread(sums[:, i, 1 + j], true[key]), **labelled(its)}
        # A path the model is not given (searches bringing visits) counts in the total alone.
        channels[c] = {"total": spread(sums[:, i].sum(axis=1), sum(true.values())), "parts": each}
    kpi = dataset["kpi"]
    return {
        "run": run_of(outcome),
        "channels": channels,
        "mediators": {
            key: {
                "own": spread(own[:, j], truth["own"][key]),
                "effect": spread(own[:, j] + sums[:, :, 1 + j].sum(axis=1), truth["own"][key] + sum(p.get(key, 0.0) for p in truth["parts"].values())),
                "correlation": reliability.correlation(m["series"], kpi),
                "run": run_of(its_mediators[j]),
                **labelled(outcome["channels"][len(names) + j]),
            }
            for j, (key, m) in enumerate(mediators.items())
        },
    }


def alone(dataset: dict) -> dict:
    """The model without mediators: its answer for each channel against the total truth."""
    fitted = fit(synthetic_funnel.funnel_inputs({**dataset, "mediators": {}})[0], dataset["flags"])
    return {
        "run": run_of(fitted),
        "channels": {
            c: {"truth": sum(dataset["true"]["parts"][c].values()), **{q: fitted["channels"][i]["contribution"][q] for q in ("q05", "q50", "q95")}, **labelled(fitted["channels"][i])}
            for i, c in enumerate(dataset["channels"])
        },
    }


def run_trial(kind: str, seed: int) -> dict:
    """What the trial is and every answer to it."""
    dataset = funnel_trial(kind, seed)
    its_mediators = fit_mediators(dataset)
    return {
        "name": dataset["name"],
        "kind": kind,
        "seed": seed,
        "kpi_total": float(dataset["kpi"].sum()),
        "spend": [float(x.sum()) for x in dataset["spend"]],
        "alone": alone(dataset),
        "funnel": {f"{b:g}": answer(dataset, b, its_mediators) for b in SHARE_B},
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache", type=Path, required=True, help="where each trial's answer is kept, so that a stopped run goes on")
    parser.add_argument("--seeds", type=int, default=5)
    parser.add_argument("--first-seed", type=int, default=0)
    parser.add_argument("--kinds", nargs="+", choices=list(KINDS), default=list(KINDS))
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    subprocess.run(["npm", "run", "build"], cwd=ROOT / "npm", check=True, stdout=subprocess.DEVNULL)
    work = [(k, s) for s in range(args.first_seed, args.first_seed + args.seeds) for k in args.kinds]
    with ThreadPoolExecutor(THREADS) as pool:
        list(pool.map(lambda trial: saved(args.cache / f"{trial[0]}_{trial[1]}.json", lambda: run_trial(*trial)), work))


if __name__ == "__main__":
    main()
