"""Synthetic datasets with known parameters, generated from the model itself, every array from a
seeded numpy Generator. make_fixtures.py writes them to bench/fixtures/synthetic/ and computes the
goldens from the files it wrote."""

from __future__ import annotations

import datetime as dt
import math

import numpy as np

import funnel_reference as funnel
import geo_post_reference as geo_post
import geo_reference as geo
import model_reference as model
import post_reference as post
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

    def flights(starts: tuple, length: int, level: float) -> np.ndarray:
        out = np.zeros(t)
        for start in starts:
            out[start : start + length] = level * rng.lognormal(0.0, 0.15, length)
        return out

    columns = {
        "search": 100.0 * (1.0 + 0.3 * season) * noise(0.25),
        "shopping": 70.0 * (1.0 + 0.2 * season) * noise(0.3),
        "social": np.where((week % 13) < 6, 80.0, 5.0) * noise(0.2),
        "display": 40.0 * noise(0.4),
        "video": flights((10, 49, 88, 127), 4, 300.0),
        "tv": flights((20, 72, 124), 6, 500.0),
        "audio": flights((5, 31, 57, 83, 109, 135), 3, 120.0),
        "outdoor": flights((40, 92, 144), 8, 150.0),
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

    def flights(starts: tuple, length: int, level: float) -> np.ndarray:
        out = np.zeros(t)
        for start in starts:
            out[start : start + length] = level * rng.lognormal(0.0, 0.15, length)
        return out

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
    spend[:, 3] = np.round(flights((40, 92, 144), 8, 150.0), 2)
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
        contrib[:, c] = _spread(shape, total)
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


def _spread(shape: np.ndarray, total: float) -> np.ndarray:
    return total * shape / shape.sum()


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
        contrib[:, c] = _spread(shape, total)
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

    def flights(starts: tuple, length: int, level: float) -> np.ndarray:
        out = np.zeros(t)
        for start in starts:
            if start < t:
                out[start : start + length] = (level * rng.lognormal(0.0, 0.15, length))[: t - start]
        return out

    patterns = {
        "search": lambda: 100.0 * (1.0 + 0.3 * season) * noise(0.25),
        "social": lambda: np.where((week % 13) < 6, 80.0 * noise(0.2), 5.0 * noise(0.2)),
        "video": lambda: flights((10, 49, 88, 127), 4, 300.0),
        "shopping": lambda: 70.0 * (1.0 + 0.2 * season) * noise(0.3),
        "display": lambda: 40.0 * noise(0.4),
        "tv": lambda: flights((20, 72, 124), 6, 500.0),
        "audio": lambda: flights((5, 31, 57, 83, 109, 135), 3, 120.0),
        "outdoor": lambda: flights((40, 92, 144), 8, 150.0),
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
        contrib[:, c] = _spread(shape, true["share"][c] * kpi_total)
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


def model_data(dataset: dict, specs: list[dict] | None = None) -> model.ModelData:
    """The model of a dataset; `specs` replaces the dataset's own description of its channels. Its
    `group` (one per channel, -1 for none) and its config's `group_rho` give the prior of the
    groups of media, its `history` the periods of its media before the KPI (with_history)."""
    base, _ = base_design(dataset)
    more = {
        "coef_sd": model.coef_sd(dataset["config"], base.shape[1]),
        "group": dataset.get("group"),
        "group_rho": dataset["config"].get("group_rho", model.GROUP_RHO),
        "history": dataset.get("history", 0),
    }
    if "specs" not in dataset:
        return model.build_model_data(dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"], media=dataset.get("media"), **more)
    return model.build_model_data(
        dataset["kpi"],
        dataset["spend"],
        base,
        dataset["config"]["max_lag"],
        dataset["specs"] if specs is None else specs,
        dataset["media"],
        dataset["frequency"],
        dataset["kpi_value"],
        **more,
    )


def with_history(dataset: dict, n: int) -> dict:
    """A national or geo dataset whose KPI, spend and controls start `n` periods later: its media of
    those periods come before the KPI (MODEL.md "Media before the KPI")."""
    out = {**dataset, "dates": dataset["dates"][n:], "history": n}
    out["controls"] = {k: np.asarray(v)[..., n:] for k, v in dataset["controls"].items()}
    if "geos" in dataset:
        return {**out, "kpi": dataset["kpi"][:, n:], "spend": [x[..., n:] for x in dataset["spend"]]}
    media = dataset.get("media", dataset["spend"])
    return {**out, "kpi": dataset["kpi"][n:], "spend": dataset["spend"][n:], "media": media, "frequency": dataset.get("frequency", np.zeros_like(media))}


def base_design(dataset: dict) -> tuple[np.ndarray, list[str]]:
    """Knot, seasonality, weekday and control columns of a dataset, in that order, with their names."""
    cfg = dataset["config"]
    t = len(dataset["dates"])
    knots = transform.knot_design(t, cfg["n_knots"])
    fourier = transform.fourier_design(t, cfg["period"], cfg["fourier_order"])
    weekdays = transform.weekday_design(t, transform.first_weekday(cfg))
    controls = [transform.standardize(v) for v in dataset["controls"].values()]
    names = [f"knot_{i}" for i in range(cfg["n_knots"])]
    for k in range(1, cfg["fourier_order"] + 1):
        names += [f"sin_{k}", f"cos_{k}"]
    names += [f"weekday_{j}" for j in range(1, weekdays.shape[1] + 1)]
    names += list(dataset["controls"])
    cols = [knots, fourier, weekdays] + [c[:, None] for c in controls]
    return np.column_stack(cols), names


# --- Trials of the labels -------------------------------------------------------------------
# Datasets of the shapes the labels must not be fooled by, each with a large and a small effect of
# advertising and a few seeds (bench/decisions/labels.mjs); none copies a real dataset.

# Type: periods, periods per year; the baseline's yearly wave (`season`) and sharp peaks (`peaks`:
# three short seasons a year, too sharp for the default baseline); how much the spend follows each
# (`spend_season`, `spend_peaks`); growth of both over the data; a KPI that is a count.
_TRIAL_BASE = {"periods": 156, "per_year": WEEKS_PER_YEAR, "season": 0.15, "peaks": 0.6, "spend_season": 0.0, "spend_peaks": 0.0, "growth": 0.0, "count": False}
TRIAL_KINDS = {
    "seasonal_spend": {**_TRIAL_BASE, "spend_season": 0.3, "spend_peaks": 1.5},
    "seasonal_flat": dict(_TRIAL_BASE),
    "no_season": {**_TRIAL_BASE, "season": 0.0, "peaks": 0.0},
    "growing": {**_TRIAL_BASE, "season": 0.1, "peaks": 0.0, "growth": 0.6},
    "short": {**_TRIAL_BASE, "periods": 40, "spend_season": 0.3, "spend_peaks": 1.0},
    "monthly": {**_TRIAL_BASE, "periods": 36, "per_year": 12.0, "peaks": 0.4, "spend_season": 0.3, "spend_peaks": 1.0},
    "count": {**_TRIAL_BASE, "spend_season": 0.3, "spend_peaks": 1.0, "count": True},
}
# Where the peaks start, as fractions of the year.
_TRIAL_PEAKS = (0.12, 0.45, 0.9)
# The share of the KPI that advertising brings, large and small.
TRIAL_EFFECTS = {"large": 0.3, "small": 0.03}
TRIAL_SEEDS = 5
_TRIAL_ROI_WEIGHTS = (1.5, 1.0, 0.6)
_TRIAL_ALPHA = (0.3, 0.5, 0.6)
_TRIAL_EC = (1.0, 0.8, 1.2)


def trial_peaks(kind: str) -> np.ndarray:
    """The periods of the recurring peaks of the trials of type `kind`: 1 in a peak, else 0, whether
    or not the type's KPI rises in them."""
    return _peaks(kind, TRIAL_KINDS[kind]["periods"])


def _peaks(kind: str, t: int) -> np.ndarray:
    """trial_peaks() over the first `t` periods, which may run past the trial's own."""
    per_year = TRIAL_KINDS[kind]["per_year"]
    width = max(1, round(per_year / 17))
    peak = np.zeros(t)
    for year in range(math.ceil(t / per_year) + 1):
        for at in _TRIAL_PEAKS:
            first = round((year + at) * per_year)
            peak[max(first, 0) : max(first + width, 0)] = 1.0
    return peak


def trial(kind: str, effect: str, seed: int) -> dict:
    """A dataset of type `kind` (TRIAL_KINDS) whose three channels together bring the share
    TRIAL_EFFECTS[effect] of the KPI: one always on, one in flights, one in bursts. The true ROI of
    each channel is its contribution over its spend, in KPI units per currency."""
    kinds, effects = list(TRIAL_KINDS), list(TRIAL_EFFECTS)
    rng = np.random.default_rng(20261209 + 1000 * kinds.index(kind) + 100 * effects.index(effect) + seed)
    return _trial(kind, effect, seed, TRIAL_KINDS[kind]["periods"], 3, rng)


def _trial(kind: str, effect: str, seed: int, t: int, n: int, rng: np.random.Generator) -> dict:
    """trial() over `t` periods with its first `n` channels (1 to 3), drawn from `rng`."""
    spec = TRIAL_KINDS[kind]
    per_year = spec["per_year"]
    p = np.arange(t)
    season = np.sin(2.0 * math.pi * p / per_year)
    peak = _peaks(kind, t)
    trend = 1.0 + spec["growth"] * p / t
    cycle = max(3, round(per_year / 4))
    burst = max(1, round(per_year / 13))
    bursts = np.zeros(t)
    for start in range(burst, t, round(per_year * 0.75)):
        bursts[start : start + burst] = 1.0
    patterns = [
        lambda: 100.0 * rng.lognormal(0.0, 0.25, t),
        lambda: np.where((p % cycle) < cycle // 2, 80.0, 4.0) * rng.lognormal(0.0, 0.2, t),
        lambda: np.where(bursts > 0, 300.0, 0.0) * rng.lognormal(0.0, 0.15, t),
    ]
    shapes = [patterns[c]() for c in range(n)]
    follow = (1.0 + spec["spend_season"] * season) * (1.0 + spec["spend_peaks"] * peak) * trend
    spend = np.round(np.column_stack([s * follow for s in shapes]), 2)
    alpha, ec = list(_TRIAL_ALPHA[:n]), list(_TRIAL_EC[:n])

    level = 300.0 if spec["count"] else 1000.0
    baseline = level * trend * (1.0 + spec["season"] * season) * (1.0 + spec["peaks"] * peak)
    share = TRIAL_EFFECTS[effect]
    media, _ = transform.scale_media(spend)
    unit = np.zeros((t, n))
    for c in range(n):
        shape = transform.hill(transform.adstock(media[:, c], alpha[c], model.MAX_LAG), ec[c])
        unit[:, c] = _spread(shape, _TRIAL_ROI_WEIGHTS[c] * spend[:, c].sum())
    contrib = unit * (share / (1.0 - share) * baseline.sum() / unit.sum())
    kpi = baseline + contrib.sum(axis=1) + rng.normal(0.0, 0.04 * level, t)
    kpi = np.maximum(np.round(kpi), 0.0) if spec["count"] else np.round(kpi, 2)
    if per_year == 12.0:
        dates = [dt.date(2023 + (m // 12), m % 12 + 1, 1).isoformat() for m in p]
    else:
        dates = [(dt.date(2023, 12, 4) + dt.timedelta(weeks=int(w))).isoformat() for w in p]
    return {
        "name": f"{kind}_{effect}_{seed}",
        "kind": kind,
        "effect": effect,
        "dates": dates,
        "periods_per_year": per_year,
        "count": spec["count"],
        "channels": ["always_on", "flights", "bursts"][:n],
        "spend": spend,
        "kpi": kpi,
        "true": {
            "roi": (contrib.sum(axis=0) / spend.sum(axis=0)).tolist(),
            "share": (contrib.sum(axis=0) / kpi.sum()).tolist(),
            "alpha": alpha,
            "ec": ec,
        },
        "contribution": contrib,
        # What continue_trial() needs: the medians the true effects scaled the spend with, and the
        # factor of each channel's shape in its contribution.
        "process": {
            "medians": transform.scale_media(spend)[1].tolist(),
            "factor": [float(contrib[:, c].sum() / transform.hill(transform.adstock(media[:, c], alpha[c], model.MAX_LAG), ec[c]).sum()) for c in range(n)],
        },
    }


def span_truth(trial_: dict, spans: list[tuple[int, int]]) -> list[dict]:
    """The truth of a trial (trial()) over each span (first period, number of periods), per channel
    as MODEL.md "Results over a span" defines it, from its true shape times the trial's factor."""
    spend = np.asarray(trial_["spend"], dtype=np.float64)
    contrib = np.asarray(trial_["contribution"], dtype=np.float64)
    medians, factors = trial_["process"]["medians"], trial_["process"]["factor"]
    alpha, ec = trial_["true"]["alpha"], trial_["true"]["ec"]
    out = []
    for first, days in spans:
        end = first + days
        rows = []
        for c in range(spend.shape[1]):
            held = spend[:, c].copy()
            held[first:end] = 0.0
            shape = transform.hill(transform.adstock(spend[:, c] / medians[c], alpha[c], model.MAX_LAG), ec[c])
            shape_held = transform.hill(transform.adstock(held / medians[c], alpha[c], model.MAX_LAG), ec[c])
            activity = factors[c] * float(shape.sum() - shape_held.sum())
            spent = float(spend[first:end, c].sum())
            rows.append({"within": float(contrib[first:end, c].sum()), "activity": activity, "roi": activity / spent if spent > 0 else None, "spend": spent})
        out.append({"first": first, "days": days, "channels": rows})
    return out


def curve_truth(trial_: dict, periods, multipliers) -> list[list[float]]:
    """The true response curve of each channel of a trial (trial()) over the periods `periods`, one
    value per multiplier, as MODEL.md "Response curves over periods" defines it, from its true
    shape times the trial's factor."""
    spend = np.asarray(trial_["spend"], dtype=np.float64)
    medians, factors = trial_["process"]["medians"], trial_["process"]["factor"]
    alpha, ec = trial_["true"]["alpha"], trial_["true"]["ec"]
    inside = np.zeros(spend.shape[0], dtype=bool)
    inside[list(periods)] = True
    out = []
    for c in range(spend.shape[1]):
        def total(m: float) -> float:
            x = np.where(inside, m * spend[:, c], spend[:, c])
            return float(transform.hill(transform.adstock(x / medians[c], alpha[c], model.MAX_LAG), ec[c]).sum())

        zero = total(0.0)
        out.append([factors[c] * (total(float(m)) - zero) for m in multipliers])
    return out


def continue_trial(kind: str, effect: str, seed: int, plan: np.ndarray, noise_seed: int) -> np.ndarray:
    """The KPI of the periods after trial(kind, effect, seed) under `plan` (H x 3 spend), from the
    same truth: its baseline continued, each channel's true shape over its spend past and planned,
    and noise of the trial's size from `noise_seed`."""
    base = trial(kind, effect, seed)
    spec = TRIAL_KINDS[kind]
    t, per_year = spec["periods"], spec["per_year"]
    plan = np.asarray(plan, dtype=np.float64)
    horizon = plan.shape[0]
    p = np.arange(t + horizon)
    season = np.sin(2.0 * math.pi * p / per_year)
    peak = _peaks(kind, t + horizon)
    trend = 1.0 + spec["growth"] * p / t
    level = 300.0 if spec["count"] else 1000.0
    baseline = level * trend * (1.0 + spec["season"] * season) * (1.0 + spec["peaks"] * peak)
    spend = np.vstack([base["spend"], plan])
    kpi = baseline[t:].copy()
    for c in range(3):
        shape = transform.hill(transform.adstock(spend[:, c] / base["process"]["medians"][c], _TRIAL_ALPHA[c], model.MAX_LAG), _TRIAL_EC[c])
        kpi += base["process"]["factor"][c] * shape[t:]
    kpi += np.random.default_rng(noise_seed).normal(0.0, 0.04 * level, horizon)
    return np.maximum(np.round(kpi), 0.0) if spec["count"] else np.round(kpi, 2)


# A layered trial splits each channel of a trial into two media of one group: the first takes a
# share of the group's spend around one half each period, and earns LAYER_ROI_RATIO times as much
# per unit as the second.
LAYER_MEDIA = ("a", "b")
LAYER_ROI_RATIO = 2.0
_LAYER_SPLIT_SD = 0.2
_LAYER_SPLIT_RANGE = (0.15, 0.85)


def layered_trial(kind: str, effect: str, seed: int) -> dict:
    """The trial `trial(kind, effect, seed)` with each channel split into two media with effects of
    their own (same baseline, noise and advertising total), and the truth at every layer (MODEL.md
    "Layers"); COMMANDS.md "Decisions", `layers.mjs`, says how it is made."""
    kinds, effects = list(TRIAL_KINDS), list(TRIAL_EFFECTS)
    rng = np.random.default_rng(20261211 + 1000 * kinds.index(kind) + 100 * effects.index(effect) + seed)
    return _layered(trial(kind, effect, seed), rng)


def _layered(base: dict, rng: np.random.Generator) -> dict:
    """layered_trial() of the trial `base`, its media split with `rng`: each channel of `base`
    becomes a group of two media."""
    group_spend, old = base["spend"], base["contribution"]
    t, groups = group_spend.shape
    low, high = _LAYER_SPLIT_RANGE
    spend = np.zeros((t, 2 * groups))
    for g in range(groups):
        w = np.clip(0.5 + _LAYER_SPLIT_SD * rng.standard_normal(t), low, high)
        spend[:, 2 * g] = np.round(group_spend[:, g] * w, 2)
        spend[:, 2 * g + 1] = np.round(group_spend[:, g] - spend[:, 2 * g], 2)
    media, _ = transform.scale_media(spend)
    unit = np.zeros((t, 2 * groups))
    for m in range(2 * groups):
        g = m // 2
        shape = transform.hill(transform.adstock(media[:, m], base["true"]["alpha"][g], model.MAX_LAG), base["true"]["ec"][g])
        earns = LAYER_ROI_RATIO if m % 2 == 0 else 1.0
        unit[:, m] = _spread(shape, _TRIAL_ROI_WEIGHTS[g] * earns * spend[:, m].sum())
    contrib = unit * (old.sum() / unit.sum())
    kpi = base["kpi"] - old.sum(axis=1) + contrib.sum(axis=1)
    kpi = np.maximum(np.round(kpi), 0.0) if base["count"] else np.round(kpi, 2)
    group_contrib = contrib.reshape(t, groups, 2).sum(axis=2)
    return {
        **{k: base[k] for k in ("kind", "effect", "dates", "periods_per_year", "count")},
        "name": base["name"],
        "groups": base["channels"],
        "media": [f"{g}_{m}" for g in base["channels"] for m in LAYER_MEDIA],
        "group_of": [g for g in range(groups) for _ in LAYER_MEDIA],
        "spend": spend,
        "kpi": kpi,
        "true": {
            "media_roi": (contrib.sum(axis=0) / spend.sum(axis=0)).tolist(),
            "group_roi": (group_contrib.sum(axis=0) / group_spend.sum(axis=0)).tolist(),
            "total_roi": float(contrib.sum() / spend.sum()),
        },
    }


def layered_trials() -> list[dict]:
    """Every layered trial: each type, each effect, TRIAL_SEEDS seeds."""
    return [layered_trial(kind, effect, seed) for kind in TRIAL_KINDS for effect in TRIAL_EFFECTS for seed in range(TRIAL_SEEDS)]


# Trials of the data-volume rule (MODEL.md "Reliability labels"): two years of weeks, the
# shortest data the seasonal flags can read, with one to three groups of two media each, so that
# the run of the media has 2 to 6 channels and the run of the groups 1 to 3.
VOLUME_PERIODS = 104
VOLUME_GROUPS = (1, 2, 3)
VOLUME_KINDS = ("seasonal_spend", "seasonal_flat", "no_season", "growing", "count")


def volume_trial(kind: str, effect: str, groups: int, seed: int) -> dict:
    """A layered trial (layered_trial) of type `kind` over VOLUME_PERIODS weeks whose `groups`
    groups each have two media, from a trial with `groups` channels (_trial)."""
    kinds, effects = list(TRIAL_KINDS), list(TRIAL_EFFECTS)
    at = 1000 * kinds.index(kind) + 100 * effects.index(effect) + 10 * groups + seed
    base = _trial(kind, effect, seed, VOLUME_PERIODS, groups, np.random.default_rng(20261213 + at))
    out = _layered(base, np.random.default_rng(20271213 + at))
    out["name"] = f"{kind}_{effect}_{groups}g_{seed}"
    return out


def volume_trials() -> list[dict]:
    """Every trial of the data-volume rule: each type, effect and number of groups, TRIAL_SEEDS seeds."""
    return [volume_trial(k, f, g, s) for k in VOLUME_KINDS for f in TRIAL_EFFECTS for g in VOLUME_GROUPS for s in range(TRIAL_SEEDS)]


def trials() -> list[dict]:
    """Every trial: each type, each effect, TRIAL_SEEDS seeds."""
    return [trial(kind, effect, seed) for kind in TRIAL_KINDS for effect in TRIAL_EFFECTS for seed in range(TRIAL_SEEDS)]


# --- Trials of the evaluation of an event ---------------------------------------------------
# Daily datasets with one event (a sale, a campaign) of known uplift (bench/decisions/event.mjs). Each type
# changes one thing from `base`; none copies a real dataset.

# Type: days of history; the yearly wave; the rise of advertising in the event (1.0 doubles it);
# undeclared events; a lasting rise of the level (`shift`, from `shift_before` days before); an
# undeclared event ending `near` days before (0: none); the noise of a day (None: normal).
_EVENT_BASE = {"history": 730, "season": 0.2, "ad_boost": 1.0, "undeclared": 0, "shift": 0.0, "shift_before": 0, "near": 0, "noise": None}
EVENT_KINDS = {
    "base": dict(_EVENT_BASE),
    "no_season": {**_EVENT_BASE, "season": 0.0},
    "history_365": {**_EVENT_BASE, "history": 365},
    "history_182": {**_EVENT_BASE, "history": 182},
    "no_ad_boost": {**_EVENT_BASE, "ad_boost": 0.0},
    "undeclared": {**_EVENT_BASE, "undeclared": 3},
    "level_shift": {**_EVENT_BASE, "shift": 0.25, "shift_before": 60},
    "undeclared_near": {**_EVENT_BASE, "near": 14},
}
# Types whose days jump, alone and with what makes a baseline miss (the shift of `level_shift`,
# the undeclared event of `undeclared_near`): the intervals of their check windows are wide.
EVENT_NOISY_KINDS = {
    "noise_30": {**_EVENT_BASE, "noise": 0.3},
    "noise_70": {**_EVENT_BASE, "noise": 0.7},
    "noise_30_shift": {**_EVENT_BASE, "noise": 0.3, "shift": 0.25, "shift_before": 60},
    "noise_70_shift": {**_EVENT_BASE, "noise": 0.7, "shift": 0.25, "shift_before": 60},
    "noise_30_near": {**_EVENT_BASE, "noise": 0.3, "near": 14},
    "noise_70_near": {**_EVENT_BASE, "noise": 0.7, "near": 14},
}
# The event's rise of the KPI over its baseline, large, small and none.
EVENT_LIFTS = {"large": 1.5, "small": 0.3, "none": 0.0}
EVENT_SEEDS = 3
EVENT_LENGTH = 14
# The first day of the event; the history ends the day before it.
EVENT_START = dt.date(2026, 7, 1)
# Days of the KPI and advertising after the event, which no evaluation reads.
EVENT_AFTER = 14
# Windows of the history, outside any event, that the evaluation is also run on.
EVENT_FALSE_WINDOWS = 4
# The fewest days of history before a window of the history.
EVENT_MIN_HISTORY = 120
# The weekday shape of the KPI, Monday first.
EVENT_WEEKDAY = (1.0, 0.95, 0.95, 1.0, 1.1, 1.3, 1.2)
_EVENT_LEVEL = 1000.0
_EVENT_NOISE = 0.06
_EVENT_AD_SHARE = 0.15
_EVENT_ALPHA, _EVENT_EC = 0.5, 1.0
# A declared event in the history (a sale of the year before, entered as a period): its rise and days.
_EVENT_DECLARED = (0.8, 7)
# An event nobody declared: its rise and days.
_EVENT_UNDECLARED = (0.5, 5)


def event_trial(kind: str, lift: str, seed: int) -> dict:
    """A daily dataset of type `kind` whose event of EVENT_LENGTH days from EVENT_START raises the
    baseline by EVENT_LIFTS[lift], with the truth of the event and of EVENT_FALSE_WINDOWS windows of
    the history; the advertising, one channel in flights, is raised during the event by `ad_boost`."""
    kinds, lifts = [*EVENT_KINDS, *EVENT_NOISY_KINDS], list(EVENT_LIFTS)
    spec = EVENT_KINDS[kind] if kind in EVENT_KINDS else EVENT_NOISY_KINDS[kind]
    rng = np.random.default_rng(20261214 + 1000 * kinds.index(kind) + 100 * lifts.index(lift) + seed)
    s, n = spec["history"], EVENT_LENGTH
    t = s + n + EVENT_AFTER
    day = np.arange(t)
    dates = [EVENT_START + dt.timedelta(days=int(d) - s) for d in day]
    weekday = np.array([EVENT_WEEKDAY[d.weekday()] for d in dates])
    weekday /= weekday.mean()
    # The wave is at -0.5 and rising on the first day of the event.
    season = np.sin(2.0 * math.pi * (day - s) / 365.25 - math.pi / 6.0)
    smooth = _EVENT_LEVEL * (1.0 + spec["season"] * season) * weekday
    smooth[s - spec["shift_before"] :] *= 1.0 + spec["shift"]

    events = [{"start": s, "length": n, "rise": EVENT_LIFTS[lift], "declared": False, "main": True}]
    rise, days = _EVENT_DECLARED
    events.append({"start": s // 2, "length": days, "rise": rise, "declared": True, "main": False})
    rise, days = _EVENT_UNDECLARED
    if spec["near"] > 0:
        events.append({"start": s - spec["near"] - days, "length": days, "rise": rise, "declared": False, "main": False})
    for _ in range(spec["undeclared"]):
        while True:
            at = int(rng.integers(post.EVENT_PACE_DAYS, s - n - days))
            if all(at + days <= e["start"] or e["start"] + e["length"] <= at for e in events):
                break
        events.append({"start": at, "length": days, "rise": rise, "declared": False, "main": False})

    flight = np.where((day // 14) % 2 == 0, 1.5, 0.5)
    spend = 100.0 * flight * rng.lognormal(0.0, 0.3, t)
    spend[s : s + n] *= 1.0 + spec["ad_boost"]
    spend = np.round(spend, 2)
    median = float(np.median(spend[:s]))
    factor = _EVENT_AD_SHARE / (1.0 - _EVENT_AD_SHARE) * smooth[:s].sum() / _ad_shape(spend[:s], median).sum()

    def expected(keep) -> np.ndarray:
        lifted = np.ones(t)
        for e in events:
            if keep(e):
                lifted[e["start"] : e["start"] + e["length"]] += e["rise"]
        return smooth * lifted

    base = expected(lambda e: True)
    ads = factor * _ad_shape(spend, median)
    if spec["noise"] is None:
        kpi = np.round(base + ads + rng.normal(0.0, _EVENT_NOISE * _EVENT_LEVEL, t), 2)
    else:
        # A lognormal factor of mean 1: the jumps of a KPI sold in few, large orders.
        sd = spec["noise"]
        kpi = np.round((base + ads) * rng.lognormal(-0.5 * sd * sd, sd, t), 2)

    def truth(start: int) -> float:
        return event_truth(smooth, events, spend, median, factor, start, n)

    lo = EVENT_MIN_HISTORY
    starts = [int(round(x)) for x in np.linspace(lo, s - n, EVENT_FALSE_WINDOWS)] if s - n >= lo else []
    declared = [e for e in events if e["declared"]]
    starts = [a for a in starts if all(a + n <= e["start"] or e["start"] + e["length"] <= a for e in declared)]
    return {
        "name": f"{kind}_{lift}_{seed}",
        "kind": kind,
        "lift": lift,
        "dates": [d.isoformat() for d in dates],
        "kpi": kpi,
        "spend": spend,
        "declared": [{"start": e["start"], "length": e["length"]} for e in declared],
        "event": {"start": s, "length": n, "truth": truth(s)},
        "windows": [{"start": a, "length": n, "truth": truth(a)} for a in starts],
        "checks": [{"start": a, "length": n, "truth": truth(a)} for a in post.check_windows(s, n, [(e["start"], e["length"]) for e in declared], 365.25)],
        "true": {"events": events, "ad_share": float(ads[:s].sum() / (base + ads)[:s].sum())},
    }


def _ad_shape(spend: np.ndarray, median: float) -> np.ndarray:
    return transform.hill(transform.adstock(spend / median, _EVENT_ALPHA, model.MAX_LAG), _EVENT_EC)


def event_truth(smooth: np.ndarray, events: list[dict], spend: np.ndarray, median: float, factor: float, start: int, length: int) -> float:
    """The true multiplier of the window of `length` days from `start`: its expected KPI over that
    without its undeclared events and with its advertising at its pace (post.EVENT_PACE_DAYS before).
    Declared events stay in both: they are part of the baseline."""
    end = start + length

    def expected(keep, x: np.ndarray) -> float:
        lifted = np.ones(smooth.size)
        for e in events:
            if keep(e):
                lifted[e["start"] : e["start"] + e["length"]] += e["rise"]
        return float((smooth * lifted + factor * _ad_shape(x, median))[start:end].sum())

    inside = lambda e: e["start"] < end and start < e["start"] + e["length"]  # noqa: E731
    paced = spend.copy()
    paced[start:end] = spend[start - post.EVENT_PACE_DAYS : start].mean()
    return expected(lambda e: True, spend) / expected(lambda e: e["declared"] or not inside(e), paced)


def event_trials() -> list[dict]:
    """Every trial of the evaluation of an event: each type, lift and seed."""
    return [event_trial(k, f, s) for k in EVENT_KINDS for f in EVENT_LIFTS for s in range(EVENT_SEEDS)]


def event_noisy_trials() -> list[dict]:
    """Every trial of the evaluation of an event on days that jump: each noisy type, lift and seed."""
    return [event_trial(k, f, s) for k in EVENT_NOISY_KINDS for f in EVENT_LIFTS for s in range(EVENT_SEEDS)]


# --- A control that is the KPI again --------------------------------------------------------
# A column that moves with the KPI (units sold beside sales) explains the KPI itself as a control:
# the KPI plus a normal noise sized for a correlation with it of about `r`.

KPI_LIKE_CORRELATIONS = (0.999, 0.99, 0.95, 0.8, 0.6)


def kpi_like_control(kpi: np.ndarray, r: float, seed: int) -> np.ndarray:
    """The KPI plus a normal noise whose standard deviation is the KPI's times sqrt(1 / r^2 - 1),
    held at 0 or above and rounded to cents."""
    kpi = np.asarray(kpi, float)
    rng = np.random.default_rng(20261216 + seed + round(1000 * r))
    noise = rng.normal(0.0, kpi.std() * math.sqrt(1.0 / (r * r) - 1.0), kpi.size)
    return np.round(np.maximum(kpi + noise, 0.0), 2)


def unrelated_control(t: int, seed: int, season: float = 0.0) -> np.ndarray:
    """A daily control that has nothing to do with the KPI or its events: a level of 100 with a
    yearly wave of `season` of it (a temperature, say) and a noise that lasts from day to day."""
    rng = np.random.default_rng(20261217 + seed)
    noise = np.zeros(t)
    for d, e in enumerate(rng.normal(0.0, 6.0, t)):
        noise[d] = 0.8 * noise[d - 1] + e if d > 0 else e
    return np.round(100.0 * (1.0 + season * np.sin(2.0 * math.pi * np.arange(t) / 365.25)) + noise, 2)


def control_measures(kpi: np.ndarray, x: np.ndarray, periods_per_year: float, first_weekday: int = -1) -> dict:
    """The correlation of a control `x` with the KPI as they are (`level`), of log(1 + each)
    (`log`), of their changes (`change`) and of what remains of each after the default baseline
    fitted by least squares (`rest`)."""
    kpi, x = np.asarray(kpi, float), np.asarray(x, float)
    t = kpi.size
    corr = lambda a, b: float(np.corrcoef(a, b)[0, 1]) if a.std() > 0 and b.std() > 0 else math.nan  # noqa: E731
    config = model.default_config(t, periods_per_year)
    cols = [transform.knot_design(t, config["n_knots"])]
    if config["fourier_order"] > 0:
        cols.append(transform.fourier_design(t, periods_per_year, config["fourier_order"]))
    if first_weekday >= 0:
        cols.append(transform.weekday_design(t, first_weekday))
    design = np.column_stack(cols)

    def rest(y: np.ndarray) -> np.ndarray:
        beta, *_ = np.linalg.lstsq(design, y, rcond=None)
        return y - design @ beta

    return {
        "level": corr(kpi, x),
        "log": corr(np.log1p(np.maximum(kpi, 0.0)), np.log1p(np.maximum(x, 0.0))),
        "change": corr(np.diff(kpi), np.diff(x)),
        "rest": corr(rest(kpi), rest(x)),
    }


# --- Geo datasets ---------------------------------------------------------------------------
# Datasets of several geos drawn from the geo model of MODEL.md "Geography" with known parameters
# (bench/reference/geo_reference.py). Populations are in thousands of people and invented.

GEO_WEEKS = 104
GEO_START = dt.date(2024, 12, 2)
# Per thousand people and week: the KPI's level and the noise around it.
_GEO_LEVEL = 100.0
_GEO_NOISE = 3.0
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
        _GEO_LEVEL
        + 6.0 * week[None, :] / t
        + 8.0 * season[None, :]
        + 3.0 * np.cos(4.0 * math.pi * week / WEEKS_PER_YEAR)[None, :]
        + tau_pc[:, None]
        + gamma_pc[:, :1] * temperature
        + gamma_pc[:, 1:] * holiday[None, :]
    )
    yp = baseline_pc + contrib.sum(axis=2) / pops[:, None] + rng.normal(0.0, _GEO_NOISE, (n_geos, t))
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
            "sigma": _GEO_NOISE / sd,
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


# --- Full-funnel datasets -------------------------------------------------------------------
# Advertising that moves sales itself and through two mediators (MODEL.md "Full funnel"), drawn from
# the model with known parameters. Per person and week, sales are about 100.

_FUNNEL_CHANNELS = ("tv", "video", "social", "brand_search")
# Of each channel: its direct effect as a share of the level of sales and the ROI that gives.
_FUNNEL_DIRECT = {"tv": (0.03, 0.6), "video": (0.03, 1.0), "social": (0.04, 1.5), "brand_search": (0.02, 2.0)}
_FUNNEL_SHAPE = {"tv": (0.6, 1.2), "video": (0.5, 0.8), "social": (0.4, 1.0), "brand_search": (0.2, 1.0)}
# Of each mediator: its level per person, its noise, what it brings as a share of the level of sales,
# its carryover, and the share of its level each channel makes, with the channel's shape there.
_FUNNEL_MEDIATORS = {
    "searches": {"level": 8.0, "noise": 0.5, "effect": 0.15, "alpha": 0.4, "moved_by": {"tv": (0.15, 0.5, 1.0), "video": (0.12, 0.3, 0.8)}},
    "visits": {"level": 20.0, "noise": 1.0, "effect": 0.08, "alpha": 0.2, "moved_by": {"tv": (0.08, 0.4, 1.0), "social": (0.12, 0.3, 1.0)}},
}
_FUNNEL_ETA = 0.3


def funnel_weekly(seed: int = 20261223) -> dict:
    """156 weeks of the country: television and video move the searches for the brand, television and
    social the visits; the spend on those searches follows them. Controls: demand and promotions."""
    return _funnel_dataset("funnel_weekly", seed, np.array([10000.0]), 156)


def funnel_geo(seed: int = 20261224) -> dict:
    """funnel_weekly in 5 geos and 104 weeks: television, the visits and the promotions are national,
    the rest is per geo."""
    return _funnel_dataset("funnel_geo", seed, np.array([3000.0, 2400.0, 2000.0, 1600.0, 1000.0]), GEO_WEEKS)


def _funnel_path(pops: np.ndarray, whole: np.ndarray, part: np.ndarray, w: np.ndarray, total: float, alpha: float, ec: float | None) -> np.ndarray:
    """What `part` of a series brings per geo and week when `whole` brings `total`: a national series
    counts by population; `ec` None for a linear effect, the only one a part has a meaning for."""
    people = pops.sum() if whole.ndim == 1 else pops[:, None]
    per_head = whole / people
    median = np.median(per_head[per_head > 0.0])

    def shape(series: np.ndarray) -> np.ndarray:
        rows = np.broadcast_to(series / people / median, (pops.size, series.shape[-1]))
        a = np.array([transform.adstock(row, alpha, model.MAX_LAG) for row in rows])
        return pops[:, None] * w[:, None] * (a if ec is None else transform.hill(a, ec))

    return total * shape(part) / shape(whole).sum()


def _funnel_dataset(name: str, seed: int, pops: np.ndarray, t: int) -> dict:
    rng = np.random.default_rng(seed)
    g, week, people = pops.size, np.arange(t), pops[:, None]
    per_geo = lambda sd: rng.lognormal(0.0, sd, (g, t))  # noqa: E731
    season = np.sin(2.0 * math.pi * week / WEEKS_PER_YEAR)
    sales = _GEO_LEVEL * float(pops.sum()) * t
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
        "video": np.where((week[None, :] + phase) % 17 < 7, 1.0, 0.0) * people * per_geo(0.25),
        "social": np.where((week[None, :] + 2 * phase) % 11 < 5, 1.0, 0.1) * (demand / 10.0) * people * per_geo(0.25),
    }

    def spend_on(channel: str) -> np.ndarray:
        share, roi = _FUNNEL_DIRECT[channel]
        return np.round(patterns[channel] * share * sales / roi / patterns[channel].sum(), 2)

    spend = {channel: spend_on(channel) for channel in patterns}
    mediators, moved = {}, {}
    for key, m in _FUNNEL_MEDIATORS.items():
        moved[key] = {
            channel: _funnel_path(pops, spend[channel], spend[channel], weight(), share * m["level"] * pops.sum() * t, alpha, ec)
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
        direct[channel] = _funnel_path(pops, spend[channel], spend[channel], weight(), _FUNNEL_DIRECT[channel][0] * sales, *_FUNNEL_SHAPE[channel])
    for key, m in _FUNNEL_MEDIATORS.items():
        w = weight()
        path = lambda part: _funnel_path(pops, mediators[key], part, w, m["effect"] * sales, m["alpha"], None)  # noqa: E731
        indirect[key] = {channel: path(x) for channel, x in moved[key].items()}
        own[key] = path(mediators[key]) - sum(indirect[key].values())
    level = rng.normal(0.0, 5.0, (g, 1)) if g > 1 else 0.0
    baseline = people * (70.0 + level + 5.0 * week / t + 6.0 * season + 1.5 * (demand - 10.0) + 6.0 * promo)
    added = sum(direct.values()) + sum(own.values()) + sum(x for paths in indirect.values() for x in paths.values())
    kpi = np.round(baseline + added + _GEO_NOISE * people * rng.normal(0.0, 1.0, (g, t)), 2)

    national = lambda x: x[0] if g == 1 and x.ndim == 2 else x  # noqa: E731
    return {
        "name": name,
        "dates": [(GEO_START + dt.timedelta(weeks=int(w))).isoformat() for w in week],
        **({"geos": [f"geo_{i + 1:02d}" for i in range(g)], "population": pops} if g > 1 else {}),
        "channels": list(_FUNNEL_CHANNELS),
        "specs": [{} for _ in _FUNNEL_CHANNELS],
        "spend": [national(spend[c]) for c in _FUNNEL_CHANNELS],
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
    media = dataset.get("media", dataset["spend"])
    frequency = dataset.get("frequency", [None] * len(names))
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


def geo_shared_design(dataset: dict) -> np.ndarray:
    """The shared baseline columns of a geo dataset: base_design() without the controls."""
    return base_design({**dataset, "controls": {}})[0]


def geo_model_data(dataset: dict, specs: list[dict] | None = None, sigma_per_geo: bool = False) -> model.ModelData:
    """The geo model of a geo dataset (geo_reference.build_geo_data), with its config's baseline
    and prior widths; `specs` replaces the dataset's description of its channels, its `history` the
    periods of its media before the KPI and `per_capita` which controls are per capita."""
    base = geo_shared_design(dataset)
    return geo.build_geo_data(
        dataset["kpi"],
        dataset["population"],
        dataset["spend"],
        base,
        list(dataset["controls"].values()),
        dataset["config"]["max_lag"],
        dataset["specs"] if specs is None else specs,
        dataset["media"],
        dataset["frequency"],
        dataset["kpi_value"],
        model.coef_sd(dataset["config"], base.shape[1] + len(dataset["controls"])),
        dataset.get("group"),
        dataset["config"].get("group_rho", model.GROUP_RHO),
        sigma_per_geo,
        dataset.get("history", 0),
        dataset.get("per_capita"),
    )


def coordinate_names(data: model.ModelData, channels: list[str], base_columns: list[str]) -> list[str]:
    """A name for every coordinate of the unconstrained vector, in its order."""
    effect = [f"{'logit_share' if data.is_share[c] else 'log_roi'}[{name}]" for c, name in enumerate(channels)]
    alpha = [f"logit_alpha[{name}]" for name in channels]
    ec = [f"{'log_ec_excess' if data.is_rf[c] else 'ec_raw'}[{name}]" for c, name in enumerate(channels) if not data.is_linear[c]]
    slope = [f"log_slope[{name}]" for c, name in enumerate(channels) if data.is_rf[c]]
    return [*effect, *alpha, *ec, *slope, *(f"b[{name}]" for name in base_columns), "log_sigma"]


def geo_coordinate_names(dataset: dict, data: geo.GeoData) -> list[str]:
    """A name for every coordinate of a geo model's unconstrained vector, in its order."""
    channels, geos, controls = dataset["channels"], dataset["geos"], list(dataset["controls"])
    shared = base_design({**dataset, "controls": {}})[1]
    names = coordinate_names(data, channels, shared + controls)[:-1]
    names += [f"log_sigma[{g}]" for g in geos] if data.sigma_per_geo else ["log_sigma"]
    names += [f"log_eta[{c}]" for c in channels]
    names += [f"z[{g},{c}]" for g in geos for c in channels]
    names += [f"tau[{g}]" for i, g in enumerate(geos) if i != data.baseline_geo]
    names += [f"log_xi[{k}]" for k in controls]
    names += [f"dev[{g},{k}]" for g in geos for k in controls]
    return names
