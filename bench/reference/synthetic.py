"""Synthetic national datasets with known parameters, generated from the model itself, every array
from a seeded numpy Generator. make_fixtures.py writes them to bench/fixtures/synthetic/ and
computes the goldens from the files it wrote."""

from __future__ import annotations

import datetime as dt
import math

import numpy as np

import model_reference as model
import transform_reference as transform

WEEKS_PER_YEAR = 365.25 / 7.0


def fixture_config(n_times: int, periods_per_year: float) -> dict:
    """The baseline of the datasets of the goldens, fixed with them so that the defaults can change
    without them (MODEL.md "Defaults")."""
    whole = int(math.floor(periods_per_year))
    return {
        "n_knots": n_times // whole + 1,
        "fourier_order": 2 if n_times >= 2 * whole else (1 if n_times >= whole else 0),
        "period": periods_per_year,
        "max_lag": model.MAX_LAG,
        "season_sd": model.COEF_SD,
        "season_power": 0.0,
        "group_rho": 0.0,
    }


def spread(shape: np.ndarray, total: float) -> np.ndarray:
    """`total` over the periods in proportion to `shape`."""
    return total * shape / shape.sum()


def flights(rng: np.random.Generator, t: int, starts: tuple, length: int, level: float) -> np.ndarray:
    """The spend of `t` weeks in flights of `length` weeks from each of `starts`, around `level`; a
    flight that starts after the data draws nothing, one that runs past their end is cut."""
    out = np.zeros(t)
    for start in starts:
        if start < t:
            out[start : start + length] = (level * rng.lognormal(0.0, 0.15, length))[: t - start]
    return out


def weekly_3ch(
    seed: int = 20261205,
    alpha: tuple[float, float, float] = (0.3, 0.5, 0.7),
    ec: tuple[float, float, float] = (1.0, 0.8, 1.5),
) -> dict:
    """156 weeks, 3 channels with different spend patterns, one promotion flag. `alpha` and `ec`
    are the true adstock and saturation of the channels; the spend does not depend on them."""
    rng = np.random.default_rng(seed)
    t = 156
    week = np.arange(t)
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR)
    search = 100.0 * (1.0 + 0.3 * season) * rng.lognormal(0.0, 0.25, t)
    social = np.where((week % 13) < 6, 80.0 * rng.lognormal(0.0, 0.2, t), 5.0 * rng.lognormal(0.0, 0.2, t))
    video = np.zeros(t)
    for start in (10, 49, 88, 127):
        video[start : start + 4] = 300.0 * rng.lognormal(0.0, 0.15, 4)
    spend = np.round(np.column_stack([search, social, video]), 2)
    promo = (rng.random(t) < 0.1).astype(np.float64)

    true = {
        "roi": [3.0, 1.5, 0.8],
        "alpha": list(alpha),
        "ec": list(ec),
        "sigma_kpi": 40.0,
    }
    media, _ = transform.scale_media(spend)
    contrib = np.zeros((t, 3))
    for c in range(3):
        h = transform.hill(transform.adstock(media[:, c], true["alpha"][c], model.MAX_LAG), true["ec"][c])
        contrib[:, c] = true["roi"][c] * spend[:, c].sum() * h / h.sum()
    baseline = 1000.0 + 1.2 * week + 120.0 * season + 60.0 * np.cos(4.0 * math.pi * week / WEEKS_PER_YEAR) + 150.0 * promo
    kpi = np.round(baseline + contrib.sum(axis=1) + rng.normal(0.0, true["sigma_kpi"], t), 2)
    start = dt.date(2023, 12, 4)
    dates = [(start + dt.timedelta(weeks=int(w))).isoformat() for w in week]
    return {
        "name": "weekly_3ch",
        "dates": dates,
        "channels": ["search", "social", "video"],
        "spend": spend,
        "controls": {"promo": promo},
        "kpi": kpi,
        "true": true,
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }


def weekly_low(seed: int = 20261206) -> dict:
    """52 weeks, 5 channels: two move together, one barely changes, one runs for 5 weeks."""
    rng = np.random.default_rng(seed)
    t = 52
    week = np.arange(t)
    base_wave = 60.0 * (1.0 + 0.5 * np.sin(2.0 * math.pi * week / 13.0)) * rng.lognormal(0.0, 0.1, t)
    display = base_wave
    social = 0.7 * base_wave * rng.lognormal(0.0, 0.05, t)
    search = 120.0 * rng.lognormal(0.0, 0.05, t)
    video = np.zeros(t)
    video[20:25] = 250.0 * rng.lognormal(0.0, 0.1, 5)
    affiliate = 30.0 * rng.lognormal(0.0, 0.5, t)
    spend = np.round(np.column_stack([display, social, search, video, affiliate]), 2)
    true = {
        "roi": [1.2, 1.0, 2.5, 0.6, 1.8],
        "alpha": [0.4, 0.4, 0.2, 0.6, 0.3],
        "ec": [0.9, 0.9, 1.2, 1.5, 0.7],
        "sigma_kpi": 50.0,
    }
    media, _ = transform.scale_media(spend)
    total = np.zeros(t)
    for c in range(5):
        h = transform.hill(transform.adstock(media[:, c], true["alpha"][c], model.MAX_LAG), true["ec"][c])
        total += true["roi"][c] * spend[:, c].sum() * h / h.sum()
    kpi = np.round(900.0 + 2.0 * week + total + rng.normal(0.0, true["sigma_kpi"], t), 2)
    start = dt.date(2025, 12, 1)
    dates = [(start + dt.timedelta(weeks=int(w))).isoformat() for w in week]
    return {
        "name": "weekly_low",
        "dates": dates,
        "channels": ["display", "social", "search", "video", "affiliate"],
        "spend": spend,
        "controls": {},
        "kpi": kpi,
        "true": true,
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }


def weekly_short() -> dict:
    """The first 26 weeks of weekly_low: too little data, and the engine must still answer."""
    full = weekly_low()
    t = 26
    return {
        "name": "weekly_short",
        "dates": full["dates"][:t],
        "channels": full["channels"],
        "spend": full["spend"][:t],
        "controls": {},
        "kpi": full["kpi"][:t],
        "true": full["true"],
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }


def weekly_10ch(seed: int = 20261208) -> dict:
    """156 weeks, 10 channels, one promotion flag: the size VISION §2 states its time target for.
    It is only timed; no golden holds its posterior."""
    rng = np.random.default_rng(seed)
    t = 156
    week = np.arange(t)
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR)
    noise = lambda sd: rng.lognormal(0.0, sd, t)
    columns = {
        "search": 100.0 * (1.0 + 0.3 * season) * noise(0.25),
        "shopping": 70.0 * (1.0 + 0.2 * season) * noise(0.3),
        "social": np.where((week % 13) < 6, 80.0, 5.0) * noise(0.2),
        "display": 40.0 * noise(0.4),
        "video": flights(rng, t, (10, 49, 88, 127), 4, 300.0),
        "tv": flights(rng, t, (20, 72, 124), 6, 500.0),
        "audio": flights(rng, t, (5, 31, 57, 83, 109, 135), 3, 120.0),
        "outdoor": flights(rng, t, (40, 92, 144), 8, 150.0),
        "affiliate": 30.0 * (1.0 + 0.004 * week) * noise(0.2),
        "native": np.where((week % 26) < 10, 60.0, 0.0) * noise(0.25),
    }
    names = list(columns)
    spend = np.round(np.column_stack([columns[name] for name in names]), 2)
    promo = (rng.random(t) < 0.1).astype(np.float64)

    true = {
        "roi": [3.0, 2.5, 1.5, 0.6, 0.8, 1.2, 0.9, 0.5, 2.0, 1.0],
        "alpha": [0.3, 0.2, 0.5, 0.4, 0.7, 0.8, 0.6, 0.7, 0.1, 0.4],
        "ec": [1.0, 0.9, 0.8, 1.2, 1.5, 1.3, 1.0, 2.0, 0.7, 1.1],
        "sigma_kpi": 60.0,
    }
    media, _ = transform.scale_media(spend)
    contrib = np.zeros((t, len(names)))
    for c in range(len(names)):
        h = transform.hill(transform.adstock(media[:, c], true["alpha"][c], model.MAX_LAG), true["ec"][c])
        contrib[:, c] = true["roi"][c] * spend[:, c].sum() * h / h.sum()
    baseline = 2000.0 + 2.0 * week + 200.0 * season + 80.0 * np.cos(4.0 * math.pi * week / WEEKS_PER_YEAR) + 250.0 * promo
    kpi = np.round(baseline + contrib.sum(axis=1) + rng.normal(0.0, true["sigma_kpi"], t), 2)
    start = dt.date(2023, 12, 4)
    dates = [(start + dt.timedelta(weeks=int(w))).isoformat() for w in week]
    return {
        "name": "weekly_10ch",
        "dates": dates,
        "channels": names,
        "spend": spend,
        "controls": {"promo": promo},
        "kpi": kpi,
        "true": true,
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }


def weekly_10ch_mixed(seed: int = 20261212) -> dict:
    """156 weeks, 10 channels of every kind (5 of spend, 2 of impressions, 2 of reach and frequency,
    posts without spend) and a promotion flag: the size of VISION §2's time target. Only timed."""
    rng = np.random.default_rng(seed)
    t = 156
    week = np.arange(t)
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR)
    noise = lambda sd: rng.lognormal(0.0, sd, t)

    def bursts(starts: tuple, length: int, level: float, price: float) -> tuple:
        reach = np.zeros(t)
        frequency = np.zeros(t)
        for start in starts:
            reach[start : start + length] = np.round(level * rng.lognormal(0.0, 0.2, length))
            frequency[start : start + length] = np.round(rng.uniform(1.2, 6.0, length), 2)
        return np.round(reach * frequency * price * noise(0.1), 2), reach, frequency

    names = ["search", "shopping", "social", "outdoor", "affiliate", "display", "native", "video", "tv", "posts"]
    spend = np.zeros((t, len(names)))
    spend[:, 0] = np.round(100.0 * (1.0 + 0.3 * season) * noise(0.25), 2)
    spend[:, 1] = np.round(70.0 * (1.0 + 0.2 * season) * noise(0.3), 2)
    spend[:, 2] = np.round(np.where((week % 13) < 6, 80.0, 5.0) * noise(0.2), 2)
    spend[:, 3] = np.round(flights(rng, t, (40, 92, 144), 8, 150.0), 2)
    spend[:, 4] = np.round(30.0 * (1.0 + 0.004 * week) * noise(0.2), 2)
    media = spend.copy()
    frequency = np.zeros_like(spend)
    media[:, 5] = np.round(np.where((week % 13) < 7, 4.0e5, 3.0e4) * noise(0.25))
    spend[:, 5] = np.round(media[:, 5] * 2.0e-4 * noise(0.3), 2)
    media[:, 6] = np.round(np.where((week % 26) < 10, 2.5e5, 0.0) * noise(0.25))
    spend[:, 6] = np.round(media[:, 6] * 2.4e-4 * noise(0.2), 2)
    spend[:, 7], media[:, 7], frequency[:, 7] = bursts((10, 49, 88, 127), 4, 2.0e5, 1.5e-4)
    spend[:, 8], media[:, 8], frequency[:, 8] = bursts((20, 72, 124), 6, 6.0e5, 2.5e-4)
    posts = np.round(rng.poisson(6.0, t) * noise(0.4) * 1000.0)
    posts[posts <= 0.0] = 1000.0
    media[:, 9] = posts
    promo = (rng.random(t) < 0.1).astype(np.float64)

    true = {
        "roi": [3.0, 2.5, 1.5, 0.5, 2.0, 0.6, 1.0, 0.8, 1.2, None],
        "alpha": [0.3, 0.2, 0.5, 0.7, 0.1, 0.4, 0.4, 0.6, 0.8, 0.4],
        "ec": [1.0, 0.9, 0.8, 2.0, 0.7, 1.2, 1.1, 2.5, 2.0, 1.2],
        "slope": [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 2.0, 1.5, 1.0],
        "organic_total": 9000.0,
        "sigma_kpi": 60.0,
    }
    specs = [{} for _ in names]
    specs[7] = {"variable": "reach_frequency"}
    specs[8] = {"variable": "reach_frequency"}
    specs[9] = {"effect": "share"}
    scaled, _ = transform.scale_media(media)
    contrib = np.zeros((t, len(names)))
    for c, spec in enumerate(specs):
        if spec.get("variable") == "reach_frequency":
            g = transform.frequency_hill(frequency[:, c], true["ec"][c], true["slope"][c])
            shape = transform.adstock(scaled[:, c] * g, true["alpha"][c], model.MAX_LAG)
        else:
            shape = transform.hill(transform.adstock(scaled[:, c], true["alpha"][c], model.MAX_LAG), true["ec"][c])
        total = true["organic_total"] if true["roi"][c] is None else true["roi"][c] * spend[:, c].sum()
        contrib[:, c] = spread(shape, total)
    baseline = 2000.0 + 2.0 * week + 200.0 * season + 80.0 * np.cos(4.0 * math.pi * week / WEEKS_PER_YEAR) + 250.0 * promo
    kpi = np.round(baseline + contrib.sum(axis=1) + rng.normal(0.0, true["sigma_kpi"], t), 2)
    true["contribution"] = contrib.sum(axis=0).tolist()
    true["share"] = (contrib.sum(axis=0) / kpi.sum()).tolist()
    start = dt.date(2023, 12, 4)
    return {
        "name": "weekly_10ch_mixed",
        "dates": [(start + dt.timedelta(weeks=int(w))).isoformat() for w in week],
        "channels": names,
        "specs": specs,
        "spend": spend,
        "media": media,
        "frequency": frequency,
        "kpi_value": 1.0,
        "controls": {"promo": promo},
        "kpi": kpi,
        "true": true,
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }


def daily_2ch(seed: int = 20261207) -> dict:
    """400 days from a Wednesday, for the daily-to-weekly aggregation: both ends are partial weeks."""
    rng = np.random.default_rng(seed)
    n = 400
    start = dt.date(2025, 10, 1)
    dates = [(start + dt.timedelta(days=d)).isoformat() for d in range(n)]
    weekday = np.array([(start + dt.timedelta(days=d)).weekday() for d in range(n)])
    search = np.round(15.0 * rng.lognormal(0.0, 0.3, n), 2)
    social = np.round(np.where(weekday >= 4, 20.0, 6.0) * rng.lognormal(0.0, 0.2, n), 2)
    kpi = np.round(150.0 + 40.0 * (weekday >= 5) + 1.5 * search + 0.9 * social + rng.normal(0.0, 12.0, n), 2)
    return {
        "name": "daily_2ch",
        "dates": dates,
        "channels": ["search", "social"],
        "spend": np.column_stack([search, social]),
        "controls": {},
        "kpi": kpi,
    }


def weekly_mixed(seed: int = 20261210, organic_total: float = 9000.0) -> dict:
    """156 weeks, a KPI in currency and one channel of each kind (MODEL.md "Channels"): spend,
    impressions bought at a varying price, reach and frequency, and posts without spend.
    `organic_total` is the true contribution of the posts, in KPI units."""
    rng = np.random.default_rng(seed)
    t = 156
    week = np.arange(t)
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR)
    search = np.round(100.0 * (1.0 + 0.3 * season) * rng.lognormal(0.0, 0.25, t), 2)
    on_display = (week % 13) < 7
    impressions = np.round(np.where(on_display, 4.0e5, 3.0e4) * rng.lognormal(0.0, 0.25, t))
    display = np.round(impressions * 2.0e-4 * rng.lognormal(0.0, 0.3, t), 2)
    reach = np.zeros(t)
    frequency = np.zeros(t)
    for start in (6, 32, 58, 84, 110, 136):
        reach[start : start + 5] = np.round(2.0e5 * rng.lognormal(0.0, 0.2, 5))
        frequency[start : start + 5] = np.round(rng.uniform(1.2, 6.0, 5), 2)
    video = np.round(reach * frequency * 1.5e-4 * rng.lognormal(0.0, 0.1, t), 2)
    posts = np.round(rng.poisson(6.0, t) * rng.lognormal(0.0, 0.4, t) * 1000.0)
    posts[posts <= 0.0] = 1000.0
    spend = np.column_stack([search, display, video, np.zeros(t)])
    media = np.column_stack([search, impressions, reach, posts])
    freq = np.column_stack([np.zeros(t), np.zeros(t), frequency, np.zeros(t)])
    promo = (rng.random(t) < 0.1).astype(np.float64)

    true = {
        "roi": [2.5, 1.2, 1.8, None],
        "alpha": [0.3, 0.5, 0.6, 0.4],
        "ec": [1.0, 0.8, 2.5, 1.2],
        "slope": [1.0, 1.0, 2.0, 1.0],
        "organic_total": organic_total,
        "sigma_kpi": 40.0,
    }
    scaled, _ = transform.scale_media(media)
    contrib = np.zeros((t, 4))
    for c in range(4):
        if c == 2:
            g = transform.frequency_hill(frequency, true["ec"][c], true["slope"][c])
            shape = transform.adstock(scaled[:, c] * g, true["alpha"][c], model.MAX_LAG)
        else:
            shape = transform.hill(transform.adstock(scaled[:, c], true["alpha"][c], model.MAX_LAG), true["ec"][c])
        total = true["organic_total"] if c == 3 else true["roi"][c] * spend[:, c].sum()
        contrib[:, c] = spread(shape, total)
    baseline = 1000.0 + 1.2 * week + 120.0 * season + 60.0 * np.cos(4.0 * math.pi * week / WEEKS_PER_YEAR) + 150.0 * promo
    kpi = np.round(baseline + contrib.sum(axis=1) + rng.normal(0.0, true["sigma_kpi"], t), 2)
    true["contribution"] = contrib.sum(axis=0).tolist()
    true["share"] = (contrib.sum(axis=0) / kpi.sum()).tolist()
    start = dt.date(2023, 12, 4)
    return {
        "name": "weekly_mixed",
        "dates": [(start + dt.timedelta(weeks=int(w))).isoformat() for w in week],
        "channels": ["search", "display", "video", "posts"],
        "specs": [{}, {}, {"variable": "reach_frequency"}, {"effect": "share"}],
        "spend": spend,
        "media": media,
        "frequency": freq,
        "kpi_value": 1.0,
        "controls": {"promo": promo},
        "kpi": kpi,
        "true": true,
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }


def weekly_count(
    seed: int = 20261211,
    share_scale: float = 1.0,
    n_channels: int = 3,
    weeks: int = 156,
    paid_total: float | None = None,
) -> dict:
    """156 weeks (`weeks`), 3 channels of spend and a count KPI without a value per unit, so every
    effect is a share (MODEL.md "Channels"); true shares sum to 0.32 times `share_scale`, or to
    `paid_total`. Channels beyond 3 cycle weekly_10ch's spend patterns with effects of their own."""
    rng = np.random.default_rng(seed)
    t = weeks
    week = np.arange(t)
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR)
    noise = lambda sd: rng.lognormal(0.0, sd, t)
    patterns = {
        "search": lambda: 100.0 * (1.0 + 0.3 * season) * noise(0.25),
        "social": lambda: np.where((week % 13) < 6, 80.0 * noise(0.2), 5.0 * noise(0.2)),
        "video": lambda: flights(rng, t, (10, 49, 88, 127), 4, 300.0),
        "shopping": lambda: 70.0 * (1.0 + 0.2 * season) * noise(0.3),
        "display": lambda: 40.0 * noise(0.4),
        "tv": lambda: flights(rng, t, (20, 72, 124), 6, 500.0),
        "audio": lambda: flights(rng, t, (5, 31, 57, 83, 109, 135), 3, 120.0),
        "outdoor": lambda: flights(rng, t, (40, 92, 144), 8, 150.0),
        "affiliate": lambda: 30.0 * (1.0 + 0.004 * week) * noise(0.2),
        "native": lambda: np.where((week % 26) < 10, 60.0, 0.0) * noise(0.25),
    }
    kinds = [list(patterns)[c % len(patterns)] for c in range(n_channels)]
    names = [kind if c < len(patterns) else f"{kind}_{c // len(patterns) + 1}" for c, kind in enumerate(kinds)]
    spend = np.round(np.column_stack([patterns[kind]() for kind in kinds]), 2)

    true = {
        "share": [share * share_scale for share in (0.2, 0.08, 0.04)][:n_channels],
        "alpha": [0.3, 0.5, 0.7][:n_channels],
        "ec": [1.0, 0.8, 1.5][:n_channels],
        "sigma_kpi": 12.0,
    }
    per_spend = 0.32 * share_scale / spend[:, :3].sum()
    for c in range(3, n_channels):
        true["share"].append(float(per_spend * math.exp(rng.uniform(-math.log(3.0), math.log(3.0))) * spend[:, c].sum()))
        true["alpha"].append(float(rng.uniform(0.1, 0.8)))
        true["ec"].append(float(rng.uniform(0.7, 2.0)))
    if paid_total is not None:
        scale = paid_total / sum(true["share"])
        true["share"] = [share * scale for share in true["share"]]
    if sum(true["share"]) >= 1.0:
        raise ValueError("the true shares sum to 1 or more: pass paid_total")
    baseline = 220.0 + 0.2 * week + 25.0 * season
    organic_total = baseline.sum()
    kpi_total = organic_total / (1.0 - sum(true["share"]))
    media, _ = transform.scale_media(spend)
    contrib = np.zeros((t, n_channels))
    for c in range(n_channels):
        shape = transform.hill(transform.adstock(media[:, c], true["alpha"][c], model.MAX_LAG), true["ec"][c])
        contrib[:, c] = spread(shape, true["share"][c] * kpi_total)
    kpi = np.maximum(np.round(baseline + contrib.sum(axis=1) + rng.normal(0.0, true["sigma_kpi"], t)), 0.0)
    true["contribution"] = contrib.sum(axis=0).tolist()
    true["share"] = (contrib.sum(axis=0) / kpi.sum()).tolist()
    roi_mu, roi_sd = model.paid_total_prior(float(kpi.sum()), spend.sum(axis=0))
    start = dt.date(2023, 12, 4)
    return {
        "name": "weekly_count",
        "dates": [(start + dt.timedelta(weeks=int(w))).isoformat() for w in week],
        "channels": names,
        "specs": [{"roi_mu": roi_mu, "roi_sd": roi_sd}] * n_channels,
        "spend": spend,
        "media": spend,
        "frequency": np.zeros_like(spend),
        "kpi_value": 1.0,
        "controls": {},
        "kpi": kpi,
        "true": true,
        "config": fixture_config(t, WEEKS_PER_YEAR),
    }
