"""Compares the priors that MODEL.md "Priors" still marks as initial, by how well each recovers
a known truth: the prior of paid channels when the KPI is a count without a value per unit, and
the prior of a channel without spend.

    python3 bench/reference/prior_options.py

Fits the model with PyMC on synthetic datasets (several seeds, three true sizes of the effect),
once per prior option, and writes bench/results/prior_options.json: per fit and per channel the
true share of the KPI total and its posterior, the same for the sum of the paid channels, and
the convergence of the fit; per option and true size, the coverage of the 90% intervals, the
error of the posterior median and the width of the interval; and what each prior says before
any data. It measures recovery, not time, so the fits run in parallel. `smoke` as an argument
runs a few short fits and writes nothing.

Needs pymc and arviz (requirements.txt).
"""

from __future__ import annotations

import datetime as dt
import json
import platform
import subprocess
import sys
from multiprocessing import Pool
from pathlib import Path

import arviz as az
import numpy as np

import model_reference as model
import pymc as pm
import pymc_model
import pytensor
import reliability_reference as reliability
import synthetic

BENCH = Path(__file__).resolve().parent.parent
DATASET_SEEDS = (101, 102, 103, 104, 105)
SAMPLER_SEED = 20261206
SETTINGS = {"chains": 4, "tune": 1000, "draws": 1000, "target_accept": 0.99}
SMOKE_SETTINGS = {"chains": 2, "tune": 100, "draws": 100, "target_accept": 0.9}
PRIOR_DRAWS = 200_000
WORKERS = 4
# The sum of the true shares of the three paid channels of weekly_count.
COUNT_LEVELS = {"small": 0.1, "medium": 0.3, "large": 0.6}
COUNT_DEFAULT_TOTAL = 0.32
# The true share of the posts of weekly_mixed.
POSTS_LEVELS = {"small": 0.005, "medium": 0.04, "large": 0.15}
POSTS_DEFAULT_TOTAL = 9000.0
POSTS = 3

BETA_OPTIONS = {"beta_1_99": (1.0, 99.0), "beta_1_19": (1.0, 19.0), "beta_1_9": (1.0, 9.0), "beta_1_1": (1.0, 1.0)}
QUESTIONS = {
    "count_kpi_paid": {
        "dataset": "weekly_count",
        "levels": COUNT_LEVELS,
        "options": [*BETA_OPTIONS, "paid_total_roi"],
        "summarised": ["search", "social", "video"],
    },
    "channel_without_spend": {
        "dataset": "weekly_mixed",
        "levels": POSTS_LEVELS,
        "options": list(BETA_OPTIONS),
        "summarised": ["posts"],
    },
}


def make_dataset(question: str, level: str, seed: int) -> dict:
    if question == "count_kpi_paid":
        return synthetic.weekly_count(seed, share_scale=COUNT_LEVELS[level] / COUNT_DEFAULT_TOTAL)
    share = POSTS_LEVELS[level]
    without_posts = float(synthetic.weekly_mixed(seed)["kpi"].sum()) - POSTS_DEFAULT_TOTAL
    return synthetic.weekly_mixed(seed, organic_total=share * without_posts / (1.0 - share))


def paid_total_roi_prior(dataset: dict) -> tuple[float, float]:
    """Meridian's ROI prior for a KPI without a value: the `mu` and `sigma` of one LogNormal,
    in KPI units per unit of spend, for every paid channel."""
    return model.paid_total_prior(float(dataset["kpi"].sum()), dataset["spend"].sum(axis=0))


def make_specs(question: str, option: str, dataset: dict) -> list[dict]:
    if option == "paid_total_roi":
        mu, sigma = paid_total_roi_prior(dataset)
        return [{"effect": "roi", "roi_mu": mu, "roi_sd": sigma} for _ in dataset["channels"]]
    a, b = BETA_OPTIONS[option]
    prior = {"effect": "share", "share_a": a, "share_b": b}
    if question == "count_kpi_paid":
        return [dict(prior) for _ in dataset["channels"]]
    return [prior if c == POSTS else spec for c, spec in enumerate(dataset["specs"])]


def describe(draws: np.ndarray) -> dict:
    q05, q50, q95 = np.quantile(draws, [0.05, 0.5, 0.95])
    return {"mean": float(draws.mean()), "median": float(q50), "q05": float(q05), "q95": float(q95)}


def against_truth(draws: np.ndarray, true: float) -> dict:
    out = {"true": float(true), **describe(draws)}
    out["covered"] = bool(out["q05"] <= true <= out["q95"])
    out["relative_error"] = float((out["median"] - true) / true)
    out["relative_width"] = float((out["q95"] - out["q05"]) / true)
    return out


def shares(data, effect: dict[str, np.ndarray]) -> np.ndarray:
    """The share of the KPI total of every channel, draws x channels, whatever its effect."""
    n = next(iter(effect.values())).shape[0]
    out = np.empty((n, data.n_channels))
    if "share" in effect:
        out[:, data.is_share] = effect["share"]
    if "roi" in effect:
        paid = ~data.is_share
        out[:, paid] = effect["roi"] * data.spend_total[paid] / (data.kpi_value * data.kpi_total)
    return out


def prior_shares(data, rng: np.random.Generator) -> np.ndarray:
    effect = {}
    if data.is_share.any():
        at = data.is_share
        effect["share"] = rng.beta(data.share_a[at], data.share_b[at], (PRIOR_DRAWS, int(at.sum())))
    if not data.is_share.all():
        at = ~data.is_share
        effect["roi"] = rng.lognormal(data.roi_mu[at], data.roi_sd[at], (PRIOR_DRAWS, int(at.sum())))
    return shares(data, effect)


def posterior_shares(data, idata) -> np.ndarray:
    posterior = idata.posterior
    effect = {}
    if "share" in posterior:
        effect["share"] = posterior["share"].values.reshape(-1, int(data.is_share.sum()))
    if "log_roi" in posterior:
        effect["roi"] = np.exp(posterior["log_roi"].values.reshape(-1, int((~data.is_share).sum())))
    return shares(data, effect)


def fit(dataset: dict, specs: list[dict], settings: dict, paid=None) -> dict:
    """One fit of a dataset under the priors of `specs`: the shares before any data and after,
    against the truth, and the convergence. `paid` selects the channels summed into
    `paid_total`: those with spend, unless given."""
    data = synthetic.model_data(dataset, specs)
    names = dataset["channels"]
    if paid is None:
        paid = data.spend_total > 0.0
    true = np.array(dataset["true"]["share"])

    prior = prior_shares(data, np.random.default_rng(SAMPLER_SEED))
    idata = pymc_model.sample(pymc_model.build(data), SAMPLER_SEED, **settings)
    post = posterior_shares(data, idata)
    rhat = az.rhat(idata.posterior)
    ess = az.ess(idata.posterior, method="bulk")
    return {
        "kpi_total": data.kpi_total,
        "spend_total": data.spend_total.tolist(),
        "prior_parameters": {
            "effect": ["share" if s else "roi" for s in data.is_share],
            "roi_mu": data.roi_mu.tolist(),
            "roi_sd": data.roi_sd.tolist(),
            "share_a": data.share_a.tolist(),
            "share_b": data.share_b.tolist(),
        },
        "prior": {
            "channels": {name: describe(prior[:, c]) for c, name in enumerate(names)},
            "paid_total": describe(prior[:, paid].sum(axis=1)),
        },
        "channels": {name: against_truth(post[:, c], true[c]) for c, name in enumerate(names)},
        "paid_total": against_truth(post[:, paid].sum(axis=1), true[paid].sum()),
        "max_rhat": float(max(float(rhat[v].max()) for v in rhat.data_vars)),
        "min_ess_bulk": float(min(float(ess[v].min()) for v in ess.data_vars)),
        "divergences": int(idata.sample_stats["diverging"].values.sum()),
    }


def run(task: tuple[str, str, str, int, dict]) -> dict:
    question, level, option, seed, settings = task
    dataset = make_dataset(question, level, seed)
    return {
        "question": question,
        "level": level,
        "option": option,
        "dataset_seed": seed,
        **fit(dataset, make_specs(question, option, dataset), settings),
    }


def aggregate(rows: list[dict]) -> dict:
    return {
        "n": len(rows),
        "mean_true": float(np.mean([r["true"] for r in rows])),
        "coverage": float(np.mean([r["covered"] for r in rows])),
        "median_abs_relative_error": float(np.median([abs(r["relative_error"]) for r in rows])),
        "median_relative_error": float(np.median([r["relative_error"] for r in rows])),
        "median_relative_width": float(np.median([r["relative_width"] for r in rows])),
    }


def mean_of(rows: list[dict]) -> dict:
    return {key: float(np.mean([r[key] for r in rows])) for key in rows[0]}


def summary(fits: list[dict], channels: list[str]) -> dict:
    problems = [f["divergences"] > 0 or f["max_rhat"] > reliability.MAX_RHAT for f in fits]
    return {
        "fits": len(fits),
        "channels": aggregate([f["channels"][name] for f in fits for name in channels]),
        "by_channel": {name: aggregate([f["channels"][name] for f in fits]) for name in channels},
        "paid_total": aggregate([f["paid_total"] for f in fits]),
        "fits_with_problems": float(np.mean(problems)),
        "fits_with_divergences": float(np.mean([f["divergences"] > 0 for f in fits])),
        "fits_over_rhat_limit": float(np.mean([f["max_rhat"] > reliability.MAX_RHAT for f in fits])),
        "max_rhat": float(max(f["max_rhat"] for f in fits)),
        "min_ess_bulk": float(min(f["min_ess_bulk"] for f in fits)),
        "divergences": int(sum(f["divergences"] for f in fits)),
        "prior": {
            "by_channel": {name: mean_of([f["prior"]["channels"][name] for f in fits]) for name in channels},
            "paid_total": mean_of([f["prior"]["paid_total"] for f in fits]),
        },
    }


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=BENCH, capture_output=True, text=True, check=True).stdout.strip()


def machine() -> str:
    try:
        cpu = subprocess.run(
            ["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True, check=True
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        cpu = platform.processor() or "unknown cpu"
    return f"{cpu}, {sys.platform} {platform.machine()}"


def header(settings: dict, seeds: tuple[int, ...], **more_settings) -> dict:
    """What every result file of the prior measurements starts with: when, where and with what
    it was measured, and the settings, to which a script adds its own."""
    return {
        "measured": dt.date.today().isoformat(),
        "reference_commit": git("rev-parse", "--short", "HEAD")
        + (" with uncommitted changes" if git("status", "--porcelain") else ""),
        "machine": machine(),
        "python": platform.python_version(),
        "numpy": np.__version__,
        "pymc": pm.__version__,
        "pytensor": pytensor.__version__,
        "arviz": az.__version__,
        "settings": {
            **settings,
            "sampler_seed": SAMPLER_SEED,
            "dataset_seeds": list(seeds),
            "prior_draws": PRIOR_DRAWS,
            "interval": [0.05, 0.95],
            "rhat_limit": reliability.MAX_RHAT,
            **more_settings,
        },
    }


def main() -> None:
    smoke = sys.argv[1:] == ["smoke"]
    settings = SMOKE_SETTINGS if smoke else SETTINGS
    seeds = DATASET_SEEDS[:1] if smoke else DATASET_SEEDS
    tasks = [
        (question, level, option, seed, settings)
        for question, q in QUESTIONS.items()
        for level in (["medium"] if smoke else q["levels"])
        for option in q["options"]
        for seed in seeds
    ]
    with Pool(WORKERS) as pool:
        fits = pool.map(run, tasks, chunksize=1)
    paid_total_roi = {"share_mean": model.PAID_SHARE_MEAN, "share_sd": model.PAID_SHARE_SD}
    out = {**header(settings, seeds, paid_total_roi=paid_total_roi), "questions": {}}
    for question, q in QUESTIONS.items():
        mine = [f for f in fits if f["question"] == question]
        levels = sorted({f["level"] for f in mine}, key=list(q["levels"]).index)
        out["questions"][question] = {
            "dataset": q["dataset"],
            "true_size": {level: q["levels"][level] for level in levels},
            "options": q["options"],
            "summarised_channels": q["summarised"],
            "summary": {
                level: {
                    option: summary([f for f in mine if f["level"] == level and f["option"] == option], q["summarised"])
                    for option in q["options"]
                }
                for level in levels
            },
            "fits": mine,
        }
    if smoke:
        print(json.dumps({name: q["summary"] for name, q in out["questions"].items()}, indent=1))
        return
    path = BENCH / "results" / "prior_options.json"
    path.write_text(json.dumps(out, indent=1) + "\n")
    print("wrote", path)


if __name__ == "__main__":
    main()
