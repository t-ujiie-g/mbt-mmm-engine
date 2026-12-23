"""Synthetic datasets of several geos, drawn from the geo model of MODEL.md "Geography" with known
parameters. Populations are in thousands of people and invented."""

from __future__ import annotations

import datetime as dt
import math

import numpy as np

import model_reference as model
import transform_reference as transform
from synthetic import WEEKS_PER_YEAR, fixture_config

GEO_WEEKS = 104
GEO_START = dt.date(2024, 12, 2)
# Per thousand people and week: the KPI's level and the noise around it.
GEO_LEVEL = 100.0
GEO_NOISE = 3.0
_GEO_TV_WEEKS = (8, 34, 60, 86)
_GEO_VIDEO_WEEKS = (18, 44, 70, 96)
# The true parameters of each channel the datasets may have.
_GEO_TRUE = {
    "search": {"roi": 2.5, "alpha": 0.3, "ec": 1.0, "slope": 1.0, "eta": 0.3},
    "social": {"roi": 1.5, "alpha": 0.5, "ec": 0.8, "slope": 1.0, "eta": 0.5},
    "tv": {"roi": 1.2, "alpha": 0.7, "ec": 1.5, "slope": 1.0, "eta": 0.2},
    "video": {"roi": 1.8, "alpha": 0.5, "ec": 2.5, "slope": 2.0, "eta": 0.4},
}


def geo_small(seed: int = 20261219) -> dict:
    """5 geos x 104 weeks, a moderate skew of population (the largest geo 30%): search and social
    per geo, television national; a temperature per geo and a national holiday flag."""
    return _geo_dataset("geo_small", seed, np.array([3000.0, 2400.0, 2000.0, 1600.0, 1000.0]), ["search", "social", "tv"])


def geo_skewed(seed: int = 20261220) -> dict:
    """10 geos x 104 weeks with one geo of 36% of the population, as in Japan's broadcast areas:
    search, social and video (reach and frequency) per geo, television national; the controls of
    geo_small."""
    pops = np.array([12000.0, 5400.0, 3600.0, 3000.0, 2400.0, 2100.0, 1800.0, 1500.0, 1200.0, 600.0])
    return _geo_dataset("geo_skewed", seed, pops, ["search", "social", "tv", "video"])


def geo_47(seed: int = 20261221) -> dict:
    """47 geos x 104 weeks, as many as Japan's prefectures, with a skew of population like theirs
    (the largest geo 17%, 17 times the smallest), for timing only: the channels and controls of
    geo_skewed. The populations are invented."""
    pops = np.round(13000.0 / np.arange(1.0, 48.0) + 500.0, -1)
    return _geo_dataset("geo_47", seed, pops, ["search", "social", "tv", "video"])


def _geo_dataset(name: str, seed: int, pops: np.ndarray, names: list[str]) -> dict:
    rng = np.random.default_rng(seed)
    n_geos, t = pops.size, GEO_WEEKS
    week = np.arange(t)
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR)
    people = pops[:, None]
    level = rng.lognormal(0.0, 0.3, (n_geos, 1))
    spend, media, frequency, specs = [], [], [], []
    for channel in names:
        f = None
        if channel == "search":
            x = np.round(5.0 * people * level * (1.0 + 0.3 * season) * rng.lognormal(0.0, 0.25, (n_geos, t)), 2)
            s = x
        elif channel == "social":
            phase = rng.integers(0, 13, (n_geos, 1))
            on = ((week[None, :] + phase) % 13) < 6
            x = np.round(np.where(on, 3.0, 0.2) * people * level * rng.lognormal(0.0, 0.2, (n_geos, t)), 2)
            s = x
        elif channel == "tv":
            x = np.zeros(t)
            for start in _GEO_TV_WEEKS:
                x[start : start + 6] = 150000.0 * rng.lognormal(0.0, 0.15, 6)
            x = np.round(x, 2)
            s = x
        else:
            x = np.zeros((n_geos, t))
            f = np.zeros((n_geos, t))
            for start in _GEO_VIDEO_WEEKS:
                for g in range(n_geos):
                    at = start + int(rng.integers(0, 3))
                    x[g, at : at + 4] = np.round(250.0 * people[g, 0] * rng.lognormal(0.0, 0.2, 4))
                    f[g, at : at + 4] = np.round(rng.uniform(1.2, 6.0, 4), 2)
            s = np.round(x * f * 5.0e-3 * rng.lognormal(0.0, 0.1, (n_geos, t)), 2)
        spend.append(s)
        media.append(x)
        frequency.append(f)
        specs.append({"variable": "reach_frequency"} if f is not None else {})

    true = {key: [_GEO_TRUE[c][key] for c in names] for key in ("roi", "alpha", "ec", "slope", "eta")}
    true["z"] = rng.normal(0.0, 1.0, (n_geos, len(names)))
    contrib = _geo_contributions(pops, spend, media, frequency, true)

    temperature = np.round(
        15.0 + 8.0 * np.sin(2.0 * math.pi * (week[None, :] - 10.0) / WEEKS_PER_YEAR) + rng.normal(0.0, 3.0, (n_geos, 1)) + rng.normal(0.0, 1.5, (n_geos, t)),
        1,
    )
    holiday = (rng.random(t) < 0.08).astype(np.float64)
    gamma_pc = np.column_stack([-0.4 + 0.2 * rng.normal(0.0, 1.0, n_geos), 6.0 + 2.0 * rng.normal(0.0, 1.0, n_geos)])
    tau_pc = rng.normal(0.0, 8.0, n_geos)
    baseline_pc = (
        GEO_LEVEL
        + 6.0 * week[None, :] / t
        + 8.0 * season[None, :]
        + 3.0 * np.cos(4.0 * math.pi * week / WEEKS_PER_YEAR)[None, :]
        + tau_pc[:, None]
        + gamma_pc[:, :1] * temperature
        + gamma_pc[:, 1:] * holiday[None, :]
    )
    yp = baseline_pc + contrib.sum(axis=2) / pops[:, None] + rng.normal(0.0, GEO_NOISE, (n_geos, t))
    kpi = np.round(yp * pops[:, None], 2)

    # The truths on the model's scale (MODEL.md "Geography", "Scaling"): the standardised
    # controls move each geo's level by its coefficient times the control's mean.
    _, _, sd = transform.scale_kpi((kpi / pops[:, None]).reshape(-1))
    centre = np.array([temperature.mean(), holiday.mean()])
    spread = np.array([temperature.std(), holiday.std()])
    level_pc = tau_pc + gamma_pc @ centre
    g0 = int(np.argmax(pops))
    true.update(
        {
            "z": true["z"].tolist(),
            "tau": ((level_pc - level_pc[g0]) / sd).tolist(),
            "gamma": (gamma_pc * spread / sd).tolist(),
            "sigma": GEO_NOISE / sd,
            "contribution": contrib.sum(axis=(0, 1)).tolist(),
            "share": (contrib.sum(axis=(0, 1)) / kpi.sum()).tolist(),
        }
    )
    return {
        "name": name,
        "dates": [(GEO_START + dt.timedelta(weeks=int(w))).isoformat() for w in week],
        "geos": [f"geo_{g + 1:02d}" for g in range(n_geos)],
        "population": pops,
        "channels": names,
        "specs": specs,
        "spend": spend,
        "media": media,
        "frequency": frequency,
        "kpi_value": 1.0,
        "controls": {"temperature": temperature, "holiday": holiday},
        "kpi": kpi,
        "true": true,
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }


def _geo_contributions(pops: np.ndarray, spend: list, media: list, frequency: list, true: dict) -> np.ndarray:
    """Each channel's contribution in each geo and week (G x T x C), from MODEL.md "Geography"
    written out: per-capita series over their median, the shape in each geo, the weights
    exp(eta z) and the national total roi * spend spread by population, weight and shape."""
    n_geos, t = pops.size, GEO_WEEKS
    out = np.zeros((n_geos, t, len(media)))
    for c, x in enumerate(media):
        xp = x / pops.sum() if x.ndim == 1 else x / pops[:, None]
        scaled = np.broadcast_to(xp / np.median(xp[xp > 0.0]), (n_geos, t))
        f = None if frequency[c] is None else np.broadcast_to(frequency[c], (n_geos, t))
        h = np.empty((n_geos, t))
        for g in range(n_geos):
            if f is None:
                h[g] = transform.hill(transform.adstock(scaled[g], true["alpha"][c], model.MAX_LAG), true["ec"][c])
            else:
                g_f = transform.frequency_hill(f[g], true["ec"][c], true["slope"][c])
                h[g] = transform.adstock(scaled[g] * g_f, true["alpha"][c], model.MAX_LAG)
        w = np.exp(true["eta"][c] * true["z"][:, c])
        weight = pops[:, None] * w[:, None] * h
        out[:, :, c] = true["roi"][c] * spend[c].sum() * weight / weight.sum()
    return out
