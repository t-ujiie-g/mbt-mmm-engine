"""How well a geo model predicts the periods held out, by what it is given of them (MODEL.md
"Results of a geo model", "Model comparison"): `plan` a plan of the country (its media allocated by
past shares, the controls per geo at their mean), `media` each geo's media, `actual` its controls too.
At the mode of each model, over seeds of the generators of geo_small and geo_skewed.

    .venv/bin/python bench/decisions/geo_holdout.py [--seeds N]
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench" / "reference"))

import geo_post_reference as geo_post  # noqa: E402
import geo_reference as geo  # noqa: E402
import make_fixtures  # noqa: E402
import post_reference as post  # noqa: E402
import synthetic  # noqa: E402


def trial(dataset: dict) -> dict:
    """The fit metrics of the held-out periods of `dataset` under each way of giving them."""
    kpi = geo_post.national_series(dataset["kpi"])
    h = post.holdout_length(kpi.size)
    n = kpi.size - h
    train = synthetic.geo_model_data(make_fixtures.geo_head(dataset, n))
    draws = geo.quick_estimate(train)["theta"][None, :]
    controls = list(dataset["controls"].values())
    past, later = [x[..., :n] for x in controls], [x[..., n:] for x in controls]
    media, frequency = make_fixtures.geo_national_plan(dataset, n)
    base, _ = post.future_base_design(n, dataset["config"], h, past, [x if x.ndim == 1 else None for x in later])
    given = {
        "controls": later,
        "media": [x[..., n:] for x in dataset["media"]],
        "frequency": [None if f is None else f[..., n:] for f in dataset["frequency"]],
    }
    at_mean = [x if x.ndim == 1 else np.full(x.shape, past[k].mean()) for k, x in enumerate(later)]
    shared = base[:, : train.n_shared]
    predicted = {
        "plan": post.forecast(draws, train, base, media, frequency)["expected"]["mean"],
        "media": geo_post.held_out(draws, train, shared, past, {**given, "controls": at_mean}),
        "actual": geo_post.held_out(draws, train, shared, past, given),
    }
    return {name: post.fit_metrics(kpi[n:], fitted) for name, fitted in predicted.items()}


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--seeds", type=int, default=5, help="seeds beside each dataset's own")
    seeds = parser.parse_args().seeds
    trials = []
    for make in (synthetic.geo_small, synthetic.geo_skewed):
        for seed in [None, *range(1, seeds + 1)]:
            metrics = trial(make() if seed is None else make(seed))
            trials.append({"dataset": make.__name__, "seed": seed, **metrics})
            print(make.__name__, seed, {name: round(m["wmape"], 4) for name, m in metrics.items()}, flush=True)
    out = ROOT / "bench" / "results" / "geo_holdout.json"
    out.write_text(json.dumps({"trials": trials}, indent=1) + "\n")


if __name__ == "__main__":
    main()
