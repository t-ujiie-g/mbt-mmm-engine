"""Measures candidate values for the steps a screen offers in place of two priors of a channel
(MODEL.md "Priors"): the adstock decay `alpha` ("gone quickly", "lasts several weeks") and the
half-saturation point `ec` of a `media` channel ("saturates early", "saturates late").

    python3 bench/reference/prior_presets.py

Fits the model with PyMC on weekly_3ch generated with a known `alpha` or `ec` of one channel,
once per candidate prior of that channel and once under the default, the other two channels at
their usual truths and default priors. Every candidate is so measured where it is right and where
it is wrong. Writes bench/results/prior_presets.json: what each candidate says before any data;
per fit the posterior of the channel's ROI and of the parameter against the truth, and the
convergence; per true value and prior, the coverage of the 90% intervals, the error of the
posterior median and the width of the interval, and the same paired with the default on the same
dataset. It measures recovery, not time, so the fits run in parallel. `smoke` as an argument
runs a few short fits and writes nothing.

Needs pymc and arviz (requirements.txt).
"""

from __future__ import annotations

import json
import math
import sys
import time
from multiprocessing import Pool

import arviz as az
import numpy as np

import model_reference as model
import prior_options as po
import pymc_model
import reliability_reference as reliability
import synthetic

DEFAULT = "default"
ALPHA_CANDIDATES = {
    DEFAULT: {"step": "do_not_know", "alpha_a": model.ALPHA_A, "alpha_b": model.ALPHA_B},
    "beta_1_3": {"step": "gone_quickly", "alpha_a": 1.0, "alpha_b": 3.0},
    "beta_2_6": {"step": "gone_quickly", "alpha_a": 2.0, "alpha_b": 6.0},
    "beta_3_1": {"step": "lasts_several_weeks", "alpha_a": 3.0, "alpha_b": 1.0},
    "beta_3_2": {"step": "lasts_several_weeks", "alpha_a": 3.0, "alpha_b": 2.0},
    "beta_3_3": {"step": "lasts_several_weeks", "alpha_a": 3.0, "alpha_b": 3.0},
}
EC_CANDIDATES = {
    DEFAULT: {"step": "default", "ec_mu": model.EC_MU, "ec_sd": model.EC_SD},
    "tn_0.4_0.4": {"step": "saturates_early", "ec_mu": 0.4, "ec_sd": 0.4},
    "tn_0.3_0.2": {"step": "saturates_early", "ec_mu": 0.3, "ec_sd": 0.2},
    "tn_2.0_1.0": {"step": "saturates_late", "ec_mu": 2.0, "ec_sd": 1.0},
    "tn_3.0_1.5": {"step": "saturates_late", "ec_mu": 3.0, "ec_sd": 1.5},
}
CANDIDATES = {"alpha": ALPHA_CANDIDATES, "ec": EC_CANDIDATES}
TRUE_ALPHA = (0.1, 0.3, 0.6, 0.8)
TRUE_EC = (0.3, 0.8, 2.5)
# The channel whose prior and truth change: search is spent on every week, video in four flights
# of four weeks. Three seeds and no study of `ec` on video keep the run near an hour.
STUDIES = {
    "alpha_continuous": {"parameter": "alpha", "channel": 0, "truths": TRUE_ALPHA},
    "ec_continuous": {"parameter": "ec", "channel": 0, "truths": TRUE_EC},
    "alpha_flighted": {"parameter": "alpha", "channel": 2, "truths": TRUE_ALPHA},
}
DATASET_SEEDS = po.DATASET_SEEDS[:3]
PRIOR_KEYS = {"alpha": ("alpha_a", "alpha_b"), "ec": ("ec_mu", "ec_sd")}


def make_dataset(study: str, truth: float, seed: int) -> dict:
    """weekly_3ch with one true parameter of one channel replaced, in the form `model_data`
    takes channel priors for."""
    s = STUDIES[study]
    true = {name: list(synthetic.weekly_3ch.__defaults__[i]) for i, name in ((1, "alpha"), (2, "ec"))}
    true[s["parameter"]][s["channel"]] = truth
    dataset = synthetic.weekly_3ch(seed, alpha=tuple(true["alpha"]), ec=tuple(true["ec"]))
    spend = dataset["spend"]
    return {
        **dataset,
        "specs": [{} for _ in dataset["channels"]],
        "media": spend,
        "frequency": np.zeros_like(spend),
        "kpi_value": 1.0,
    }


def make_specs(study: str, prior: str, dataset: dict) -> list[dict]:
    s = STUDIES[study]
    candidate = CANDIDATES[s["parameter"]][prior]
    specs = [{} for _ in dataset["channels"]]
    specs[s["channel"]] = {key: candidate[key] for key in PRIOR_KEYS[s["parameter"]]}
    return specs


def same_week_share(alpha: np.ndarray, max_lag: int = model.MAX_LAG) -> np.ndarray:
    return (1.0 - alpha) / (1.0 - alpha ** (max_lag + 1))


def truncated_normal(rng: np.random.Generator, mu: float, sd: float, n: int) -> np.ndarray:
    out = np.empty(0)
    while out.size < n:
        draws = rng.normal(mu, sd, 2 * n)
        out = np.concatenate([out, draws[(draws >= model.EC_LO) & (draws <= model.EC_HI)]])
    return out[:n]


def norm_cdf(z: float) -> float:
    return 0.5 * math.erfc(-z / math.sqrt(2.0))


def prior_implied(parameter: str, candidate: dict) -> dict:
    """What a candidate says before any data."""
    rng = np.random.default_rng(po.SAMPLER_SEED)
    if parameter == "alpha":
        alpha = rng.beta(candidate["alpha_a"], candidate["alpha_b"], po.PRIOR_DRAWS)
        return {
            "alpha": po.describe(alpha),
            "weeks_to_half": po.describe(np.array([model.weeks_to_half(a) for a in alpha])),
            "half_life_untruncated": po.describe(np.log(0.5) / np.log(alpha)),
            "same_week_share": po.describe(same_week_share(alpha)),
            "probability_half_within_delivery_week": float(np.mean(same_week_share(alpha) >= 0.5)),
        }
    mu, sd = candidate["ec_mu"], candidate["ec_sd"]
    ec = truncated_normal(rng, mu, sd, po.PRIOR_DRAWS)
    return {
        "ec": po.describe(ec),
        "saturation_at_median_delivery": po.describe(1.0 / (1.0 + ec)),
        "normal_mass_below_lower_bound": norm_cdf((model.EC_LO - mu) / sd),
        "normal_mass_above_upper_bound": 1.0 - norm_cdf((model.EC_HI - mu) / sd),
    }


def against_truth(draws: np.ndarray, true: float) -> dict:
    out = po.against_truth(draws, true)
    out["error"] = out["median"] - out["true"]
    out["width"] = out["q95"] - out["q05"]
    return out


def run(task: tuple[str, float, str, int, dict]) -> dict:
    study, truth, prior, seed, settings = task
    started = time.perf_counter()
    s = STUDIES[study]
    dataset = make_dataset(study, truth, seed)
    data = synthetic.model_data(dataset, make_specs(study, prior, dataset))
    names = dataset["channels"]
    true = dataset["true"]

    idata = pymc_model.sample(pymc_model.build(data), po.SAMPLER_SEED, **settings)
    posterior = idata.posterior
    draws = {
        "roi": np.exp(posterior["log_roi"].values.reshape(-1, data.n_channels)),
        "alpha": posterior["alpha"].values.reshape(-1, data.n_channels),
        "ec": posterior["ec"].values.reshape(-1, data.n_channels),
    }
    rhat = az.rhat(posterior)
    ess = az.ess(posterior, method="bulk")
    print(f"{study} {truth} {prior} {seed}: {time.perf_counter() - started:.0f} s", file=sys.stderr, flush=True)
    return {
        "study": study,
        "truth": truth,
        "prior": prior,
        "dataset_seed": seed,
        "channel": names[s["channel"]],
        "prior_parameters": {key: getattr(data, key).tolist() for key in ("alpha_a", "alpha_b", "ec_mu", "ec_sd")},
        "channels": {
            name: {key: against_truth(draws[key][:, c], true[key][c]) for key in draws} for c, name in enumerate(names)
        },
        "max_rhat": float(max(float(rhat[v].max()) for v in rhat.data_vars)),
        "min_ess_bulk": float(min(float(ess[v].min()) for v in ess.data_vars)),
        "divergences": int(idata.sample_stats["diverging"].values.sum()),
    }


def aggregate(rows: list[dict]) -> dict:
    return {
        **po.aggregate(rows),
        "median_error": float(np.median([r["error"] for r in rows])),
        "median_abs_error": float(np.median([abs(r["error"]) for r in rows])),
        "median_width": float(np.median([r["width"] for r in rows])),
        "mean_posterior_median": float(np.mean([r["median"] for r in rows])),
    }


def paired(rows: list[dict], default_rows: list[dict]) -> dict:
    """A prior against the default on the same datasets, in the order of the seeds: negative
    differences of the absolute error and width ratios below 1 favour the prior."""
    return {
        "median_abs_relative_error_minus_default": float(
            np.median([abs(r["relative_error"]) - abs(d["relative_error"]) for r, d in zip(rows, default_rows)])
        ),
        "median_width_ratio_to_default": float(
            np.median([r["width"] / d["width"] for r, d in zip(rows, default_rows)])
        ),
        "datasets_with_smaller_abs_error": int(
            sum(abs(r["error"]) < abs(d["error"]) for r, d in zip(rows, default_rows))
        ),
    }


def summary(fits: list[dict], default_fits: list[dict], parameter: str) -> dict:
    channel = fits[0]["channel"]
    others = [name for name in fits[0]["channels"] if name != channel]
    assert [f["dataset_seed"] for f in fits] == [f["dataset_seed"] for f in default_fits]
    pick = lambda rows, key: [f["channels"][channel][key] for f in rows]
    return {
        "fits": len(fits),
        "roi": aggregate(pick(fits, "roi")),
        parameter: aggregate(pick(fits, parameter)),
        "roi_against_default": paired(pick(fits, "roi"), pick(default_fits, "roi")),
        f"{parameter}_against_default": paired(pick(fits, parameter), pick(default_fits, parameter)),
        "roi_of_other_channels": aggregate([f["channels"][name]["roi"] for f in fits for name in others]),
        "fits_with_divergences": float(np.mean([f["divergences"] > 0 for f in fits])),
        "fits_over_rhat_limit": float(np.mean([f["max_rhat"] > reliability.MAX_RHAT for f in fits])),
        "max_rhat": float(max(f["max_rhat"] for f in fits)),
        "min_ess_bulk": float(min(f["min_ess_bulk"] for f in fits)),
        "divergences": int(sum(f["divergences"] for f in fits)),
    }


def main() -> None:
    smoke = sys.argv[1:] == ["smoke"]
    settings = po.SMOKE_SETTINGS if smoke else po.SETTINGS
    seeds = DATASET_SEEDS[:1] if smoke else DATASET_SEEDS
    tasks = [
        (study, truth, prior, seed, settings)
        for study, s in STUDIES.items()
        for truth in (s["truths"][:1] if smoke else s["truths"])
        for prior in CANDIDATES[s["parameter"]]
        for seed in seeds
    ]
    started = time.perf_counter()
    with Pool(po.WORKERS) as pool:
        fits = pool.map(run, tasks, chunksize=1)
    example = synthetic.weekly_3ch(seeds[0])
    out = {
        **po.header(settings, seeds, workers=po.WORKERS, max_lag=model.MAX_LAG, ec_bounds=[model.EC_LO, model.EC_HI]),
        "fits": len(fits),
        "wall_minutes": round((time.perf_counter() - started) / 60.0, 1),
        "dataset": "weekly_3ch",
        "config": example["config"],
        "channels": example["channels"],
        "true_roi": example["true"]["roi"],
        "true_alpha_unless_studied": example["true"]["alpha"],
        "true_ec_unless_studied": example["true"]["ec"],
        "candidates": {
            parameter: {
                name: {**candidate, "prior": prior_implied(parameter, candidate)} for name, candidate in group.items()
            }
            for parameter, group in CANDIDATES.items()
        },
        "studies": {},
    }
    for study, s in STUDIES.items():
        mine = [f for f in fits if f["study"] == study]
        cell = lambda truth, prior: [f for f in mine if f["truth"] == truth and f["prior"] == prior]
        out["studies"][study] = {
            "parameter": s["parameter"],
            "channel": example["channels"][s["channel"]],
            "truths": sorted({f["truth"] for f in mine}),
            "priors": list(CANDIDATES[s["parameter"]]),
            "summary": {
                str(truth): {
                    prior: summary(cell(truth, prior), cell(truth, DEFAULT), s["parameter"])
                    for prior in CANDIDATES[s["parameter"]]
                }
                for truth in sorted({f["truth"] for f in mine})
            },
            "fits": mine,
        }
    if smoke:
        summaries = {name: s["summary"] for name, s in out["studies"].items()}
        print(json.dumps({"candidates": out["candidates"], **summaries}, indent=1))
        return
    path = po.BENCH / "results" / "prior_presets.json"
    path.write_text(json.dumps(out, indent=1) + "\n")
    print("wrote", path)


if __name__ == "__main__":
    main()
