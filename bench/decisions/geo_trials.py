"""Trials of several geos whose geos differ in ways the geo model does not assume, with the true
national ROIs known, for bench/decisions/geo_labels.mjs (trial_data.py geo)."""

from __future__ import annotations

import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reference"))

import model_reference as model  # noqa: E402
import reliability_reference as reliability  # noqa: E402
import synthetic  # noqa: E402
import transform_reference as transform  # noqa: E402
import trials  # noqa: E402

GEOS = (2, 3, 5, 10)
WEEKS = (104, 156)
# `spend_season`, `spend_peaks`: how much every channel follows the KPI's yearly wave and peaks;
# `noise`: the spread of the log of a week's spend, `local_noise` its range for `local`, drawn per
# trial; `yearly`: whether the flights fall on the same weeks every year; `bursts`: television's.
KINDS = {
    "steady": {"season": 0.15, "peaks": 0.0, "spend_season": 0.0, "spend_peaks": 0.0, "noise": 0.35, "local_noise": (0.35, 0.35), "yearly": False, "bursts": True},
    "seasonal": {"season": 0.15, "peaks": 0.6, "spend_season": 0.3, "spend_peaks": 1.5, "noise": 0.35, "local_noise": (0.2, 0.8), "yearly": True, "bursts": True},
    "low_variation": {"season": 0.15, "peaks": 0.0, "spend_season": 0.0, "spend_peaks": 0.0, "noise": 0.08, "local_noise": (0.08, 0.08), "yearly": False, "bursts": False},
}
# The share of the national KPI that advertising brings.
EFFECTS = {"large": 0.3, "medium": 0.15}
CHANNELS = ("local", "flights", "proportional", "tv")
# The four ROIs of a trial are in these ratios, in an order drawn per trial.
ROI_WEIGHTS = (1.5, 1.0, 0.8, 0.6)
ALPHA = {"local": 0.3, "flights": 0.5, "proportional": 0.4, "tv": 0.6}
EC = {"local": 1.0, "flights": 0.8, "proportional": 1.0, "tv": 1.2}
LEVEL = 100.0
MAX_SEEDS = 50


def geo_trial(kind: str, effect: str, n_geos: int, weeks: int, seed: int, shared_noise: bool = True, plan: list | None = None, noise_seed: int = 0) -> dict:
    """One trial: a KPI per geo and four channels, two bought per geo, one spread by population
    exactly, and one national. Without `shared_noise` each geo's own noise is as large as its own
    and the shared one together. With a `plan`, each channel's spend after the data as the spend is
    given, `later_kpi` is what the same truth then brings (G x H), its noise from `noise_seed`."""
    # Against the model: the geos' effects are not log-normal and lean on size, their saturation,
    # season and trend differ, the noise is autocorrelated and partly shared.
    assert 0 <= seed < MAX_SEEDS
    spec = KINDS[kind]
    key = [20261222, list(KINDS).index(kind), list(EFFECTS).index(effect), n_geos, weeks, seed]
    rng = np.random.default_rng(key)
    year = synthetic.WEEKS_PER_YEAR
    week = np.arange(weeks)
    season = np.sin(2.0 * math.pi * week / year)
    peak = trials.trial_peaks("seasonal_flat", weeks)
    rank = np.arange(n_geos)
    pops = np.round(10000.0 / (rank + 1.0) ** 0.8 * rng.lognormal(0.0, 0.15, n_geos))
    size = np.log(pops) - np.log(pops).mean()

    follow = (1.0 + spec["spend_season"] * season) * (1.0 + spec["spend_peaks"] * peak)
    noise = spec["noise"]
    # What a geo spends per head: more where there are more people, and by local habit.
    habit = np.exp(0.15 * size[:, None] + rng.normal(0.0, 0.25, (n_geos, 2)))
    phase = rng.integers(0, 13, (n_geos, 1))
    cycle = np.full((n_geos, 1), 13) if spec["yearly"] else rng.integers(9, 13, (n_geos, 1))
    on = ((week[None, :] + phase) % cycle) < cycle // 2
    local_noise = rng.uniform(*spec["local_noise"])
    per_head = {
        "local": 10.0 * habit[:, :1] * rng.lognormal(0.0, local_noise, (n_geos, weeks)) * follow,
        "flights": np.where(on, 8.0, 0.4) * habit[:, 1:] * rng.lognormal(0.0, 0.2, (n_geos, weeks)) * follow,
        "proportional": np.tile(6.0 * rng.lognormal(0.0, noise, weeks) * follow, (n_geos, 1)),
    }
    if spec["bursts"]:
        start = int(rng.integers(2, 10))
        burst = np.zeros(weeks)
        while start < weeks:
            burst[start : start + 4] = 1.0
            start += int(rng.integers(14, 21))
        tv = np.where(burst > 0, 18.0, 0.0) * rng.lognormal(0.0, 0.15, weeks)
    else:
        tv = 5.0 * rng.lognormal(0.0, noise, weeks)
    spend = {c: x * pops[:, None] for c, x in per_head.items()}
    national_tv = tv * follow * pops.sum()

    # The effect per head of a unit of saturated advertising in each geo: two kinds of place, a
    # lean on size, and a little of its own; the largest geo's saturation comes sooner or later.
    after = 0 if plan is None else np.shape(plan[0])[-1]
    contrib = np.zeros((n_geos, weeks + after, len(CHANNELS)))
    weights = rng.permutation(ROI_WEIGHTS)
    totals = np.array([spend[c].sum() if c in spend else national_tv.sum() for c in CHANNELS])
    spread = np.zeros((n_geos, len(CHANNELS)))
    for i, c in enumerate(CHANNELS):
        x = per_head[c] if c in per_head else np.tile(tv * follow, (n_geos, 1))
        median = np.median(x[x > 0.0])
        if after:
            people = pops[:, None] if c in per_head else pops.sum()
            x = np.hstack([x, np.broadcast_to(np.asarray(plan[i]) / people, (n_geos, after))])
        scaled = x / median
        strong = rng.random(n_geos) < 0.4
        spread[:, i] = np.where(strong, 1.6, 0.8) * np.exp(rng.uniform(-0.3, 0.3) * size) * rng.uniform(0.85, 1.15, n_geos)
        ec = EC[c] * rng.uniform(0.7, 1.4, n_geos)
        alpha = np.clip(ALPHA[c] + rng.uniform(-0.1, 0.1, n_geos), 0.0, 0.95)
        for g in range(n_geos):
            contrib[g, :, i] = pops[g] * spread[g, i] * transform.hill(transform.adstock(scaled[g], alpha[g], model.MAX_LAG), ec[g])
        contrib[:, :, i] *= weights[i] * totals[i] / contrib[:, :weeks, i].sum()

    level = LEVEL * np.exp(0.1 * size + rng.normal(0.0, 0.1, n_geos))
    amplitude = spec["season"] * rng.uniform(0.6, 1.4, n_geos)
    height = spec["peaks"] * rng.uniform(0.7, 1.3, n_geos)
    growth = rng.normal(0.02, 0.04, n_geos)[:, None]
    to_the_end = np.arange(weeks + after)
    all_season = np.sin(2.0 * math.pi * to_the_end / year)
    all_peaks = trials.trial_peaks("seasonal_flat", weeks + after)
    trend = 1.0 + growth * to_the_end / year
    base = level[:, None] * trend * (1.0 + amplitude[:, None] * all_season) * (1.0 + height[:, None] * all_peaks) * pops[:, None]
    share = EFFECTS[effect]
    contrib *= share / (1.0 - share) * base[:, :weeks].sum() / contrib[:, :weeks].sum()
    own = 0.04 * LEVEL * (pops.max() / pops) ** 0.25
    common = 0.025 * LEVEL

    def observed(periods: slice, rng: np.random.Generator) -> np.ndarray:
        length = base[:, periods].shape[1]
        shocks = _autoregressive(rng, (n_geos, length), 0.3)
        if shared_noise:
            shocks = shocks * own[:, None] + common * _autoregressive(rng, (1, length), 0.3)
        else:
            shocks = shocks * np.sqrt(own**2 + common**2)[:, None]
        return np.round(base[:, periods] + contrib[:, periods].sum(axis=2) + shocks * pops[:, None], 2)

    kpi = observed(slice(0, weeks), rng)
    later_kpi = observed(slice(weeks, None), np.random.default_rng(noise_seed)) if after else None
    contrib = contrib[:, :weeks]

    rounded = [np.round(spend[c], 2).tolist() if c in spend else np.round(national_tv, 2).tolist() for c in CHANNELS]
    national = [np.asarray(s).sum(axis=0) if np.ndim(s) == 2 else np.asarray(s) for s in rounded]
    out = {
        "name": f"{kind}_{effect}_{n_geos}g_{weeks}w_{seed}",
        "kind": kind,
        "effect": effect,
        "geos": n_geos,
        "weeks": weeks,
        "seed": seed,
        "periods_per_year": year,
        "population": pops.tolist(),
        "channels": list(CHANNELS),
        "kpi": kpi.tolist(),
        "spend": rounded,
        "national_kpi": kpi.sum(axis=0).tolist(),
        "national_spend": [x.tolist() for x in national],
        "true": {
            "roi": (contrib.sum(axis=(0, 1)) / np.array([x.sum() for x in national])).tolist(),
            "share": (contrib.sum(axis=(0, 1)) / kpi.sum()).tolist(),
            "geo_roi": [
                (contrib[:, :, i].sum(axis=1) / np.asarray(s).sum(axis=1)).tolist() if np.ndim(s) == 2 else None for i, s in enumerate(rounded)
            ],
            "geo_effect_sd": np.log(spread).std(axis=0).tolist(),
        },
    }
    if after:
        out["later_kpi"] = later_kpi.tolist()
    out["inputs"] = input_measures(kpi, [np.broadcast_to(np.asarray(s) if np.ndim(s) == 2 else pops[:, None] * np.asarray(s) / pops.sum(), (n_geos, weeks)) for s in rounded], pops, year)
    return out


def _autoregressive(rng: np.random.Generator, shape: tuple, rho: float) -> np.ndarray:
    """Series over the last axis of standard deviation 1 and correlation `rho` between neighbours."""
    e = rng.normal(0.0, 1.0, shape)
    for t in range(1, shape[1]):
        e[:, t] = rho * e[:, t - 1] + math.sqrt(1.0 - rho * rho) * e[:, t]
    return e


def input_measures(kpi: np.ndarray, media: list, pops: np.ndarray, year: float) -> dict:
    """What a rule may read from the inputs of each channel (`G x T`, a national one allocated by
    population), on the national series and on the per-capita series within the geos."""
    yp = kpi / pops[:, None]
    xps = [x / pops[:, None] for x in media]
    corr = np.corrcoef([x.sum(axis=0) for x in media])
    within = [x - x.mean(axis=1, keepdims=True) for x in xps]
    scale = [math.sqrt(float((w * w).sum())) for w in within]
    # A pooled correlation of two channels: their deviations from each geo's own mean, over all G T.
    pooled = np.array([[float((a * b).sum()) / (sa * sb) for b, sb in zip(within, scale)] for a, sa in zip(within, scale)])
    channels = []
    for i, x in enumerate(media):
        series, xp = x.sum(axis=0), xps[i]
        others = [j for j in range(len(media)) if j != i]
        # The part of the variation over time within the geos that the geos do not share.
        apart = within[i] - within[i].mean(axis=0, keepdims=True)
        channels.append(
            {
                "active_periods": int((series > 0).sum()),
                "variation": float(series.std() / series.mean()),
                "max_correlation": float(np.abs(corr[i, others]).max()),
                "calendar_share": reliability.calendar_share(series, year),
                "geo_active_periods": int((xp > 0).sum(axis=1).min()),
                "geo_variation": math.sqrt(float((within[i] ** 2).mean())) / float(xp.mean()),
                "geo_max_correlation": float(np.abs(pooled[i, others]).max()),
                "geo_calendar_share": pooled_calendar_share(xp, year),
                "local_share": float((apart**2).sum() / (within[i] ** 2).sum()),
            }
        )
    return {
        "kpi_calendar_share": reliability.calendar_share(kpi.sum(axis=0), year),
        "geo_kpi_calendar_share": pooled_calendar_share(yp, year),
        "channels": channels,
    }


def pooled_calendar_share(xp: np.ndarray, year: float) -> float:
    """reliability.calendar_share over the geos: each geo's squared distances from its own mean and
    from its own profile of the year, added up. One geo gives calendar_share itself."""
    n_geos, t = xp.shape
    p = int(math.floor(year))
    rest = total = 0.0
    for x in xp:
        profile = np.array([x[b::p].mean() for b in range(p)])
        rest += float(((x - profile[np.arange(t) % p]) ** 2).sum())
        total += float(((x - x.mean()) ** 2).sum())
    return 1.0 - (rest / (n_geos * (t - p))) / (total / (n_geos * (t - 1)))


def geo_trials(seeds: range, geos=GEOS, weeks=WEEKS, shared_noise=True) -> list[dict]:
    """Every kind, effect, number of geos and length, the seeds outermost, so that the runs made
    so far always cover the whole design."""
    return [geo_trial(k, f, g, t, s, shared_noise) for s in seeds for k in KINDS for f in EFFECTS for t in weeks for g in geos]
