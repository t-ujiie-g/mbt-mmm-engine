"""National trials of a full funnel (MODEL.md "Full funnel") with a known truth, for funnel.py: four
channels, two of which move the searches for the brand and two the visits to the site."""

from __future__ import annotations

import datetime as dt
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reference"))

import model_reference as model  # noqa: E402
import transform_reference as transform  # noqa: E402
from synthetic import WEEKS_PER_YEAR  # noqa: E402

CHANNELS = ("tv", "video", "social", "brand_search")
# Of each channel: its direct effect as a share of sales, its direct ROI, its carryover and its
# half saturation. A trial moves the first two by a factor of its own.
DIRECT = {"tv": (0.05, 0.6, 0.6, 1.2), "video": (0.05, 1.0, 0.5, 0.8), "social": (0.06, 1.5, 0.4, 1.0), "brand_search": (0.04, 2.0, 0.2, 1.0)}
# Of each mediator: its level and noise a week, what it brings as a share of sales, its carryover,
# and the share of its level each channel makes with the channel's carryover and saturation there.
MEDIATORS = {
    "searches": {"level": 8000.0, "noise": 500.0, "effect": 0.15, "alpha": 0.4, "moved_by": {"tv": (0.15, 0.5, 1.0), "video": (0.12, 0.3, 0.8)}},
    "visits": {"level": 20000.0, "noise": 1000.0, "effect": 0.08, "alpha": 0.2, "moved_by": {"tv": (0.08, 0.4, 1.0), "social": (0.12, 0.3, 1.0)}},
}
# What each type changes: the factor of the mediators' effect (`effect`) and of the direct one
# (`direct`), whether the model is given the demand behind the spend and the mediators, the share of
# the visits the searches bring, the factor of what the channels make of the mediators, whether the
# visits follow the sales instead of bringing them, the weeks.
_BASE = {"effect": 1.0, "direct": 1.0, "demand_known": True, "linked": 0.0, "moved": 1.0, "follows_sales": False, "weeks": 156}
KINDS = {
    "usual": dict(_BASE),
    "strong": {**_BASE, "effect": 2.0},
    "weak": {**_BASE, "effect": 0.2},
    "idle": {**_BASE, "effect": 0.0},
    "mostly_indirect": {**_BASE, "direct": 0.2},
    "hidden_demand": {**_BASE, "demand_known": False},
    "linked": {**_BASE, "linked": 0.3},
    "short": {**_BASE, "weeks": 104},
    "mostly_paid": {**_BASE, "moved": 3.0},
    "follows_sales": {**_BASE, "follows_sales": True},
}
# Of the visits that follow the sales: how many a unit of sales has, and their noise by the seed.
VISITS_PER_SALE, FOLLOWING_NOISE = 0.2, (0.002, 0.01, 0.02, 0.03, 0.04)
LEVEL = 100000.0
NOISE = 3000.0
START = dt.date(2023, 12, 4)


class _Path:
    """What a series brings: `total` over the first `t` periods, saturated unless `ec` is None. The
    factor and the median are those of these periods, so that a plan after them goes on from there."""

    def __init__(self, series: np.ndarray, t: int, total: float, alpha: float, ec: float | None = None) -> None:
        past = series[:t]
        self.median, self.alpha, self.ec = float(np.median(past[past > 0.0])), alpha, ec
        self.factor = 1.0
        self.factor = total / float(self(series)[:t].sum())

    def __call__(self, series: np.ndarray) -> np.ndarray:
        a = transform.adstock(series / self.median, self.alpha, model.MAX_LAG)
        return self.factor * (a if self.ec is None else transform.hill(a, self.ec))


def funnel_trial(kind: str, seed: int, plan: np.ndarray | None = None, noise_seed: int = 0) -> dict:
    """A trial as synthetic_funnel.funnel_inputs() reads it, with the true parts of every channel over
    its own weeks. With a `plan` (H x 4 spend) the weeks after it are appended, their demand and
    noise from `noise_seed`."""
    spec = KINDS[kind]
    t = spec["weeks"]
    horizon = 0 if plan is None else len(plan)
    n = t + horizon
    rng = np.random.default_rng([20261223, list(KINDS).index(kind), seed])
    later = np.random.default_rng([20261223, 1 + noise_seed])
    normal = lambda sd=1.0: np.concatenate([rng.normal(0.0, sd, t), later.normal(0.0, sd, horizon)])  # noqa: E731
    week = np.arange(n)
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR + rng.uniform(0.0, 2.0 * math.pi))
    wave = rng.uniform(0.0, 0.08)
    steps, demand = normal(0.7), np.zeros(n)
    for i in range(n):
        demand[i] = (0.7 * demand[i - 1] if i else 0.0) + steps[i]

    flights = np.zeros(t)
    start = int(rng.integers(2, 14))
    while start < t:
        flights[start : start + 6] = rng.lognormal(0.0, 0.2, flights[start : start + 6].size)
        start += int(rng.integers(16, 35))
    phase = rng.integers(0, 17, 2)
    patterns = {
        "tv": flights,
        "video": np.where((week[:t] + phase[0]) % 17 < 7, 1.0, 0.0) * rng.lognormal(0.0, 0.25, t),
        "social": np.where((week[:t] + phase[1]) % 11 < 5, 1.0, 0.1) * (1.0 + 0.1 * demand[:t]) * rng.lognormal(0.0, 0.25, t),
    }
    follows = rng.lognormal(0.0, 0.2, t)
    sales = LEVEL * t
    share = {c: DIRECT[c][0] * spec["direct"] * rng.lognormal(0.0, 0.4) for c in CHANNELS}
    roi = {c: DIRECT[c][1] * rng.lognormal(0.0, 0.3) for c in CHANNELS}
    spend = {}

    def spend_on(c: str) -> None:
        past = np.round(patterns[c] * (DIRECT[c][0] * sales / roi[c]) / patterns[c].sum(), 2)
        spend[c] = past if plan is None else np.concatenate([past, plan[:, CHANNELS.index(c)]])

    for c in patterns:
        spend_on(c)
    series, moved = {}, {}
    for key, m in MEDIATORS.items():
        whole = m["level"] * t
        moved[key] = {c: _Path(spend[c], t, s * spec["moved"] * whole, alpha, ec)(spend[c]) for c, (s, alpha, ec) in m["moved_by"].items()}
        without = m["level"] * (1.0 + wave * season + 0.05 * demand) + m["noise"] * normal()
        if key == "visits" and spec["linked"] > 0.0:
            link = _Path(series["searches"], t, spec["linked"] * whole, 0.0)
            without = without + link(series["searches"]) - link(sum(moved["searches"].values()))
            for c, x in moved["searches"].items():
                moved[key][c] = moved[key].get(c, 0.0) + link(x)
        series[key] = np.maximum(np.round(without + sum(moved[key].values())), 0.0)
        if key == "searches":
            patterns["brand_search"] = series["searches"][:t] * follows
            spend_on("brand_search")

    parts = {c: {"direct": _Path(spend[c], t, share[c] * sales, *DIRECT[c][2:])(spend[c])} for c in CHANNELS}
    own = {}
    for key, m in MEDIATORS.items():
        effect = 0.0 if key == "visits" and spec["follows_sales"] else m["effect"] * spec["effect"]
        path = _Path(series[key], t, effect * sales, m["alpha"])
        for c, x in moved[key].items():
            parts[c][key] = path(x)
        own[key] = path(series[key]) - sum(path(x) for x in moved[key].values())
    baseline = LEVEL * (0.7 + 0.05 * week / t + wave * season + 0.015 * demand)
    kpi = np.round(baseline + sum(sum(x.values()) for x in parts.values()) + sum(own.values()) + NOISE * normal(), 2)
    if spec["follows_sales"]:
        noise = FOLLOWING_NOISE[seed % len(FOLLOWING_NOISE)]
        series["visits"] = np.round(VISITS_PER_SALE * kpi * (1.0 + noise * normal()))
    within = lambda x: float(x[:t].sum())  # noqa: E731
    return {
        "name": f"{kind}_{seed}",
        "dates": [(START + dt.timedelta(weeks=int(w))).isoformat() for w in week],
        "channels": list(CHANNELS),
        "specs": [{} for _ in CHANNELS],
        "flags": [["demand_harvesting"] if c == "brand_search" else [] for c in CHANNELS],
        "spend": [spend[c] for c in CHANNELS],
        "media": [spend[c] for c in CHANNELS],
        "frequency": [None] * len(CHANNELS),
        "mediators": {key: {"series": series[key], "moved_by": list(m["moved_by"])} for key, m in MEDIATORS.items()},
        "controls": {"demand": np.round(10.0 + demand, 2)} if spec["demand_known"] else {},
        "mean_controls": ["demand"],
        "kpi": kpi,
        "config": model.default_config(n, WEEKS_PER_YEAR),
        "true": {"parts": {c: {key: within(x) for key, x in each.items()} for c, each in parts.items()}, "own": {key: within(x) for key, x in own.items()}},
    }
