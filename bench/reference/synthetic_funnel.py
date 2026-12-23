"""Synthetic full-funnel datasets: advertising that moves sales itself and through two mediators
(MODEL.md "Full funnel"), with known parameters. Per person and week, sales are about 100."""

from __future__ import annotations

import datetime as dt
import math

import numpy as np

import funnel_reference as funnel
import geo_post_reference as geo_post
import model_reference as model
import transform_reference as transform
from dataset_models import geo_model_data
from synthetic import WEEKS_PER_YEAR, fixture_config
from synthetic_geo import GEO_LEVEL, GEO_NOISE, GEO_START, GEO_WEEKS

_FUNNEL_CHANNELS = ("tv", "video", "social", "brand_search")
# Of each channel: its direct effect as a share of the level of sales and the ROI that gives.
_FUNNEL_DIRECT = {"tv": (0.03, 0.6), "video": (0.03, 1.0), "social": (0.04, 1.5), "brand_search": (0.02, 2.0)}
_FUNNEL_SHAPE = {"tv": (0.6, 1.2), "video": (0.5, 2.5), "social": (0.4, 1.0), "brand_search": (0.2, 1.0)}
# The slope of the frequency of a channel of reach and frequency, whose second number above is then
# the frequency of half the effect.
_FUNNEL_SLOPE = {"video": 2.0}
# Of each mediator: its level per person, its noise, what it brings as a share of the level of sales,
# its carryover, and the share of its level each channel makes, with the channel's shape there.
_FUNNEL_MEDIATORS = {
    "searches": {"level": 8.0, "noise": 0.5, "effect": 0.15, "alpha": 0.4, "moved_by": {"tv": (0.15, 0.5, 1.0), "video": (0.12, 0.3, 2.0)}},
    "visits": {"level": 20.0, "noise": 1.0, "effect": 0.08, "alpha": 0.2, "moved_by": {"tv": (0.08, 0.4, 1.0), "social": (0.12, 0.3, 1.0)}},
}
_FUNNEL_ETA = 0.3


def funnel_weekly(seed: int = 20261223) -> dict:
    """156 weeks of the country: television and video move the searches for the brand, television and
    social the visits; the spend on those searches follows them. Video has a reach and a frequency.
    Controls: demand and promotions."""
    return _funnel_dataset("funnel_weekly", seed, np.array([10000.0]), 156)


def funnel_geo(seed: int = 20261224) -> dict:
    """funnel_weekly in 5 geos and 104 weeks: television, the visits and the promotions are national,
    the rest is per geo."""
    return _funnel_dataset("funnel_geo", seed, np.array([3000.0, 2400.0, 2000.0, 1600.0, 1000.0]), GEO_WEEKS)


def _funnel_path(
    pops: np.ndarray, whole: np.ndarray, part: np.ndarray, w: np.ndarray, total: float, alpha: float, ec: float | None, seen: np.ndarray | None = None
) -> np.ndarray:
    """What `part` of a series brings per geo and week when `whole` brings `total`: a national series
    counts by population; `ec` None for a linear effect, the only one a part has a meaning for, or
    where `seen` is the saturated frequency of a reach."""
    people = pops.sum() if whole.ndim == 1 else pops[:, None]
    per_head = whole / people
    median = np.median(per_head[per_head > 0.0])

    def shape(series: np.ndarray) -> np.ndarray:
        rows = np.broadcast_to(series / people / median, (pops.size, series.shape[-1])) * (1.0 if seen is None else seen)
        a = np.array([transform.adstock(row, alpha, model.MAX_LAG) for row in rows])
        return pops[:, None] * w[:, None] * (a if ec is None else transform.hill(a, ec))

    return total * shape(part) / shape(whole).sum()


def _funnel_dataset(name: str, seed: int, pops: np.ndarray, t: int) -> dict:
    rng = np.random.default_rng(seed)
    g, week, people = pops.size, np.arange(t), pops[:, None]
    per_geo = lambda sd: rng.lognormal(0.0, sd, (g, t))  # noqa: E731
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR)
    sales = GEO_LEVEL * float(pops.sum()) * t
    demand = np.zeros((g, t))
    for i in range(t):
        demand[:, i] = (0.7 * demand[:, i - 1] if i else 0.0) + rng.normal(0.0, 0.7, g)
    demand = np.round(10.0 + demand + 0.8 * season, 2)
    promo = (rng.random(t) < 0.1).astype(np.float64)
    weight = lambda: np.exp(_FUNNEL_ETA * rng.normal(0.0, 1.0, g)) if g > 1 else np.ones(1)  # noqa: E731

    phase = rng.integers(0, 13, (g, 1))
    flights = np.zeros(t)
    for start in range(8, t, 26):
        flights[start : start + 6] = rng.lognormal(0.0, 0.2, flights[start : start + 6].size)
    patterns = {
        "tv": flights,
        "social": np.where((week[None, :] + 2 * phase) % 11 < 5, 1.0, 0.1) * (demand / 10.0) * people * per_geo(0.25),
    }

    on = (week[None, :] + phase) % 17 < 7
    media = {"video": np.where(on, np.round(300.0 * people * per_geo(0.25)), 0.0)}
    frequency = {"video": np.where(on, np.round(rng.uniform(1.2, 6.0, (g, t)), 2), 0.0)}
    patterns["video"] = media["video"] * frequency["video"]

    def spend_on(channel: str) -> np.ndarray:
        share, roi = _FUNNEL_DIRECT[channel]
        return np.round(patterns[channel] * share * sales / roi / patterns[channel].sum(), 2)

    spend = {channel: spend_on(channel) for channel in patterns}

    def path_of(channel: str, total: float, alpha: float, ec: float) -> np.ndarray:
        x = media.get(channel, spend[channel])
        if channel not in frequency:
            return _funnel_path(pops, x, x, weight(), total, alpha, ec)
        seen = transform.frequency_hill(frequency[channel], ec, _FUNNEL_SLOPE[channel])
        return _funnel_path(pops, x, x, weight(), total, alpha, None, seen)

    mediators, moved = {}, {}
    for key, m in _FUNNEL_MEDIATORS.items():
        moved[key] = {
            channel: path_of(channel, share * m["level"] * pops.sum() * t, alpha, ec)
            for channel, (share, alpha, ec) in m["moved_by"].items()
        }
        without = m["level"] * people * (1.0 + 0.1 * season + 0.05 * (demand - 10.0)) + m["noise"] * people * rng.normal(0.0, 1.0, (g, t))
        series = np.maximum(np.round(without + sum(moved[key].values())), 0.0)
        if key == "visits":
            series = series.sum(axis=0)
            moved[key] = {channel: x.sum(axis=0) for channel, x in moved[key].items()}
        mediators[key] = series
    patterns["brand_search"] = mediators["searches"] * per_geo(0.2)
    spend["brand_search"] = spend_on("brand_search")

    direct, indirect, own = {}, {}, {}
    for channel in _FUNNEL_CHANNELS:
        direct[channel] = path_of(channel, _FUNNEL_DIRECT[channel][0] * sales, *_FUNNEL_SHAPE[channel])
    for key, m in _FUNNEL_MEDIATORS.items():
        w = weight()
        path = lambda part: _funnel_path(pops, mediators[key], part, w, m["effect"] * sales, m["alpha"], None)  # noqa: E731
        indirect[key] = {channel: path(x) for channel, x in moved[key].items()}
        own[key] = path(mediators[key]) - sum(indirect[key].values())
    level = rng.normal(0.0, 5.0, (g, 1)) if g > 1 else 0.0
    baseline = people * (70.0 + level + 5.0 * week / t + 6.0 * season + 1.5 * (demand - 10.0) + 6.0 * promo)
    added = sum(direct.values()) + sum(own.values()) + sum(x for paths in indirect.values() for x in paths.values())
    kpi = np.round(baseline + added + GEO_NOISE * people * rng.normal(0.0, 1.0, (g, t)), 2)

    national = lambda x: x[0] if g == 1 and x.ndim == 2 else x  # noqa: E731
    return {
        "name": name,
        "dates": [(GEO_START + dt.timedelta(weeks=int(w))).isoformat() for w in week],
        **({"geos": [f"geo_{i + 1:02d}" for i in range(g)], "population": pops} if g > 1 else {}),
        "channels": list(_FUNNEL_CHANNELS),
        "specs": [{"variable": "reach_frequency"} if c in frequency else {} for c in _FUNNEL_CHANNELS],
        "spend": [national(spend[c]) for c in _FUNNEL_CHANNELS],
        "media": [national(media.get(c, spend[c])) for c in _FUNNEL_CHANNELS],
        "frequency": [national(frequency[c]) if c in frequency else None for c in _FUNNEL_CHANNELS],
        "mediators": {key: {"series": national(x), "moved_by": list(_FUNNEL_MEDIATORS[key]["moved_by"])} for key, x in mediators.items()},
        "controls": {"demand": national(demand), "promo": promo},
        "mean_controls": ["demand"],
        "kpi": national(kpi),
        "true": {
            "direct": {c: float(x.sum()) for c, x in direct.items()},
            "indirect": {key: {c: float(x.sum()) for c, x in paths.items()} for key, paths in indirect.items()},
            "own": {key: float(x.sum()) for key, x in own.items()},
        },
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }


def funnel_inputs(dataset: dict) -> list[dict]:
    """The inputs of the outcome model of a full-funnel dataset, then those of each mediator's
    (MODEL.md "Two stages"), each as a geo dataset, of one geo for a national model. With a
    `history` the media and the mediators start that many periods before the KPI."""
    names, mediators, before = dataset["channels"], dataset["mediators"], dataset.get("history", 0)
    media, frequency = dataset["media"], dataset["frequency"]
    spend_total = np.array([float(np.sum(x)) for x in dataset["spend"]])
    country = {"geos": ["country"], "population": np.ones(1)}
    of_geos = {**country, **dataset, "kpi_value": 1.0}
    outcome = {
        **of_geos,
        "name": "outcome",
        "kpi": np.atleast_2d(dataset["kpi"]),
        "channels": [*names, *mediators],
        "specs": [*dataset["specs"], *({"variable": "linear", "effect": "share"} for _ in mediators)],
        "spend": [*dataset["spend"], *(np.zeros_like(m["series"][..., before:]) for m in mediators.values())],
        "media": [*media, *(m["series"] for m in mediators.values())],
        "frequency": [*frequency, *(None for _ in mediators)],
    }
    models = [outcome]
    for key, m in mediators.items():
        moved_by, series = [names.index(c) for c in m["moved_by"]], m["series"][..., before:]
        spend, x, f = ([columns[c] for c in moved_by] for columns in (dataset["spend"], media, frequency))
        its = {
            **of_geos,
            "name": key,
            "kpi": np.atleast_2d(series),
            "channels": m["moved_by"],
            "specs": funnel.mediator_specs(dataset["specs"], moved_by, float(np.sum(series)), spend_total),
        }
        if series.ndim == 1 and "geos" in dataset:
            joined = [funnel.country_channel(a, b) for a, b in zip(x, f)]
            spend, x, f = [geo_post.national_series(s) for s in spend], [a for a, _ in joined], [b for _, b in joined]
            controls = {k: geo_post.country_control(v, dataset["population"], k in dataset["mean_controls"]) for k, v in dataset["controls"].items()}
            its.update(country, controls=controls)
        models.append({**its, "spend": spend, "media": x, "frequency": f})
    return models


def funnel_models(dataset: dict) -> funnel.Funnel:
    """The models of a full-funnel dataset."""
    return joined_models(dataset, funnel_inputs(dataset))


def joined_models(dataset: dict, inputs: list[dict]) -> funnel.Funnel:
    """The models of the `inputs`, funnel_inputs() of the dataset, put together."""
    outcome, *mediators = [geo_model_data(its) for its in inputs]
    moved_by = [[dataset["channels"].index(c) for c in m["moved_by"]] for m in dataset["mediators"].values()]
    return funnel.Funnel(outcome, [funnel.Mediator(data, by) for data, by in zip(mediators, moved_by)])
