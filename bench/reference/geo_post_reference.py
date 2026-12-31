"""Reference of the package `post` for a model of several geos (MODEL.md "Results of a geo model"):
what one draw gives for the country. post_reference.py calls these for a geo model and summarises
them over the draws with the code of the national model."""

from __future__ import annotations

import math

import numpy as np

import geo_reference as geo
from num_reference import is_constant, sum_from_first
from transform_reference import adstock, frequency_hill, hill, standardize_like


def national_series(series: np.ndarray) -> np.ndarray:
    """A series of the data for the country: the sum over the geos (G x T, from the first geo) in
    each period, or a national series as it is."""
    series = np.asarray(series, dtype=np.float64)
    return series if series.ndim == 1 else _over_geos(series)


def national_columns(series) -> np.ndarray:
    """The series of each channel for the country, a column each (T x C)."""
    return np.column_stack([national_series(x) for x in series])


def country_control(series: np.ndarray, population: np.ndarray, mean: bool) -> np.ndarray:
    """A control for the country (MODEL.md "Reliability labels of a geo model"): one that is a mean
    (a price, a temperature) averaged over the geos by population, any other their sum."""
    series = np.asarray(series, dtype=np.float64)
    if series.ndim == 1 or not mean:
        return national_series(series)
    return _over_geos(series * population[:, None]) / sum_from_first(population)


def _over_geos(values: np.ndarray) -> np.ndarray:
    """The sum of the rows of `values` (G x n), from the first geo."""
    out = np.zeros(values.shape[1])
    for row in values:
        out = out + row
    return out


def national_variable(data: geo.GeoData, c: int) -> np.ndarray:
    """The variable of channel `c` for the country in each period, over the channel's median: the
    sum over the geos of its per-capita values times the population."""
    x = data.by_geo(data.media[:, c])[:, data.history :]
    return x[0] if data.national[c] else _over_geos(data.population[:, None] * x)


def geo_weights(p: dict, data: geo.GeoData, c: int) -> np.ndarray:
    """`pop[g] w[g,c]`, what the shape of each geo counts for in the national shape."""
    return data.population * np.exp(p["eta"][c] * p["z"][:, c])


def _adstocked(p: dict, data: geo.GeoData, c: int, x: np.ndarray) -> np.ndarray:
    """The adstock of each row of `x` (G x (history + n)) in its n periods from the data's first:
    it reaches back only within the geo."""
    return np.array([adstock(row, p["alpha"][c], data.max_lag, data.history) for row in x])


def national_shape(p: dict, data: geo.GeoData, c: int, x: np.ndarray | None = None, f: np.ndarray | None = None) -> np.ndarray:
    """`hbar[t,c] = sum_g pop[g] w[g,c] h[g,t,c]` under the constrained parameters `p`, each geo's
    shape computed from its own scaled variable `x` and frequency `f` (G x (history + n); the data's
    when not given)."""
    x = data.by_geo(data.media[:, c]) if x is None else x
    return _over_geos(weighted_shapes(p, data, c, x, f))


def weighted_shapes(p: dict, data: geo.GeoData, c: int, x: np.ndarray, f: np.ndarray | None = None) -> np.ndarray:
    """`pop[g] w[g,c] h[g,t,c]` (G x n), what national_shape() sums over the geos."""
    if data.is_rf[c]:
        x = x * frequency_hill(data.by_geo(data.frequency[:, c]) if f is None else f, p["ec"][c], p["slope"][c])
    a = _adstocked(p, data, c, x)
    return geo_weights(p, data, c)[:, None] * (a if data.is_straight[c] else hill(a, p["ec"][c]))


def _total(p: dict, data: geo.GeoData, c: int) -> float:
    return float(p["effect"][c] * data.effect_scale[c])


def geo_baseline(p: dict, data: geo.GeoData, shared: np.ndarray, controls: np.ndarray) -> np.ndarray:
    """`(((B bs)[t] + tau[g] + sum_k xc[g,t,k] gamma[g,k]) sd + ybar) pop[g]` (G x n) for the shared
    columns (n x Ks) and the controls of each geo (G x n x Kc)."""
    mean = (shared @ p["b"][: data.n_shared])[None, :] + p["tau"][:, None]
    for k in range(data.n_controls):
        mean = mean + controls[:, :, k] * p["gamma"][:, k][:, None]
    return (mean * data.y_std + data.y_mean) * data.population[:, None]


def decompose(theta: np.ndarray, data: geo.GeoData) -> tuple[np.ndarray, np.ndarray]:
    """post_reference.decompose() for the country: the baseline (T) and contributions (T x C)."""
    p = geo.constrain(theta, data)
    controls = data.controls.reshape(data.n_geos, data.n_times, data.n_controls)
    contrib = np.empty((data.n_times, data.n_channels))
    for c in range(data.n_channels):
        h = national_shape(p, data, c)
        contrib[:, c] = _total(p, data, c) * h / h.sum()
    return _over_geos(geo_baseline(p, data, data.base, controls)), contrib


def response_curve(theta: np.ndarray, data: geo.GeoData, c: int, multipliers: np.ndarray) -> np.ndarray:
    """post_reference.response_curve() with every geo's variable scaled by each multiplier."""
    p = geo.constrain(theta, data)
    total = _total(p, data, c)
    multipliers = np.asarray(multipliers, dtype=np.float64)
    if data.is_straight[c]:
        return total * multipliers
    x = data.by_geo(data.media[:, c])
    big_d = national_shape(p, data, c).sum()
    return np.array([total * national_shape(p, data, c, m * x).sum() / big_d for m in multipliers])


def _slope(p: dict, data: geo.GeoData, c: int, a: np.ndarray, moving: np.ndarray) -> float:
    """The derivative of `sum_t hbar[t,c]` when the adstocked variable `a` of each geo (G x T) moves
    along `moving` (G x T): `sum_g pop[g] w[g,c] sum_t ec moving / (a + ec)^2`."""
    ec = p["ec"][c]
    return sum_from_first(geo_weights(p, data, c) * (ec * moving / (a + ec) ** 2).sum(axis=1))


def curve_slope(p: dict, data: geo.GeoData, c: int) -> float:
    """The slope of the response curve at a multiplier of 1."""
    if data.is_straight[c]:
        return _total(p, data, c)
    a = _adstocked(p, data, c, data.by_geo(data.media[:, c]))
    return _total(p, data, c) * _slope(p, data, c, a, a) / national_shape(p, data, c).sum()


def held_sums(p: dict, data: geo.GeoData, c: int, first: int, end: int) -> tuple[float, float]:
    """The sum over the periods of the national shape, and that with every geo's variable at 0 in
    the periods `first` to `end` (MODEL.md "Results over a span")."""
    held = data.by_geo(data.media[:, c]).copy()
    held[:, data.history + first : data.history + end] = 0.0
    return sum_from_first(national_shape(p, data, c)), sum_from_first(national_shape(p, data, c, held))


def period_draw(p: dict, data: geo.GeoData, c: int, inside: np.ndarray, multipliers) -> tuple[list[float], list[float]]:
    """The curve over the set of periods `inside` (a mask over the history and the periods) and its
    derivative at each multiplier (MODEL.md "Response curves over periods"), every geo's variable
    multiplied in the set."""
    total = _total(p, data, c)
    x = data.by_geo(data.media[:, c])
    big_d = sum_from_first(national_shape(p, data, c))
    zero = sum_from_first(national_shape(p, data, c, np.where(inside, 0.0, x)))
    if data.is_straight[c]:
        part = sum_from_first(national_shape(p, data, c, np.where(inside, x, 0.0)))
        return [total * m * part / big_d for m in multipliers], [total * part / big_d for _ in multipliers]
    moving = _adstocked(p, data, c, np.where(inside, x, 0.0))
    curve, slope = [], []
    for m in multipliers:
        changed = np.where(inside, m * x, x)
        curve.append(total * (sum_from_first(national_shape(p, data, c, changed)) - zero) / big_d)
        slope.append(total * _slope(p, data, c, _adstocked(p, data, c, changed), moving) / big_d)
    return curve, slope


class Curves:
    """post_reference._Curves for a geo model: the response curve of channel `c` in every draw."""

    def __init__(self, draws: np.ndarray, data: geo.GeoData, c: int) -> None:
        self.straight = bool(data.is_straight[c])
        self.parts = []
        for theta in draws:
            p = geo.constrain(theta, data)
            a = _adstocked(p, data, c, data.by_geo(data.media[:, c]))
            ec, w = p["ec"][c], geo_weights(p, data, c)
            beta = _total(p, data, c) / sum_from_first(w * hill(a, ec).sum(axis=1))
            self.parts.append((a, ec, w, beta))
        self.totals = [_total(geo.constrain(theta, data), data, c) for theta in draws]

    def values(self, m: float) -> list[float]:
        """The curve at multiplier m in each draw."""
        if self.straight:
            return [total * m for total in self.totals]
        return [beta * sum_from_first(w * hill(m * a, ec).sum(axis=1)) for a, ec, w, beta in self.parts]


def geo_shares(data: geo.GeoData, c: int) -> np.ndarray:
    """`s[g,c]`, each geo's share of channel `c`'s variable over the data's periods (MODEL.md "Results
    of a geo model", "Forecast"); the median the scaled variable was divided by cancels."""
    totals = data.population * data.by_geo(data.media[:, c])[:, data.history :].sum(axis=1)
    return totals / sum_from_first(totals)


def plan_parts(p: dict, data: geo.GeoData, future_base: np.ndarray, scaled: np.ndarray, frequency: np.ndarray | None) -> tuple[np.ndarray, np.ndarray]:
    """post_reference.plan_parts() for a geo model."""
    return _later_parts(p, data, *planned(data, future_base, scaled, frequency))


def planned(data: geo.GeoData, future_base: np.ndarray, scaled: np.ndarray, frequency: np.ndarray | None) -> tuple:
    """What _later_parts() takes for a plan: `scaled` (H x C), the country's planned variable over
    the channel's median, is allocated to the geos; the planned controls (the last columns of
    `future_base`) and the frequency are the same in every geo."""
    g, ks = data.n_geos, data.n_shared
    horizon = future_base.shape[0]
    controls = np.broadcast_to(future_base[:, ks:], (g, horizon, data.n_controls))
    xs, fs = [], []
    for c in range(data.n_channels):
        if data.national[c]:
            per_capita = np.full(g, 1.0 / sum_from_first(data.population))
        else:
            per_capita = geo_shares(data, c) / data.population
        xs.append(per_capita[:, None] * scaled[:, c][None, :])
        fs.append(np.tile(frequency[:, c], (g, 1)) if data.is_rf[c] else None)
    return future_base[:, :ks], controls, xs, fs


def _later_parts(p: dict, data: geo.GeoData, shared: np.ndarray, controls: np.ndarray, media: list, frequency: list) -> tuple[np.ndarray, np.ndarray]:
    """The baseline and the contributions (H x C) of the periods after the data, from the shared
    columns (H x Ks), the standardized controls (G x H x Kc) and each channel's scaled variable and
    frequency per geo (G x H)."""
    t = data.n_times
    contrib = np.empty((shared.shape[0], data.n_channels))
    for c, (later, times) in enumerate(zip(media, frequency)):
        x = np.hstack([data.by_geo(data.media[:, c]), later])
        f = np.hstack([data.by_geo(data.frequency[:, c]), times]) if data.is_rf[c] else None
        h = national_shape(p, data, c, x, f)
        contrib[:, c] = _total(p, data, c) * h[t:] / h[:t].sum()
    return _over_geos(geo_baseline(p, data, shared, controls)), contrib


def held_out(draws: np.ndarray, data: geo.GeoData, shared: np.ndarray, controls: list, later: dict, per_capita: list | None = None) -> np.ndarray:
    """The mean expected KPI of the country over the periods after the data, from what happened in
    each geo (MODEL.md "Results of a geo model", "Model comparison"), given as happened() takes it."""
    parts = happened(data, shared, controls, later, per_capita)
    fits = []
    for theta in draws:
        baseline, contrib = _later_parts(geo.constrain(theta, data), data, *parts)
        fits.append(baseline + contrib.sum(axis=1))
    return np.mean(fits, axis=0)


def happened(data: geo.GeoData, shared: np.ndarray, controls: list, later: dict, per_capita: list | None = None) -> tuple:
    """What _later_parts() takes for periods that happened: `shared` their shared columns, `controls`
    those of the data, `later` the `controls`, `media` and `frequency` of the periods."""
    g, horizon, pop = data.n_geos, shared.shape[0], data.population
    per_capita = [False] * len(controls) if per_capita is None else per_capita
    xc = np.empty((g, horizon, data.n_controls))
    for k, (past, future) in enumerate(zip(controls, later["controls"])):
        over = pop[:, None] if per_capita[k] else 1.0
        past = np.asarray(past, dtype=np.float64) / over
        xc[:, :, k] = standardize_like(np.asarray(future, dtype=np.float64) / over, past)
    return shared, xc, *per_geo_media(data, later["media"], later["frequency"], horizon)


def per_geo_media(data: geo.GeoData, media: list, frequency: list, horizon: int) -> tuple[list, list]:
    """The scaled variable and the frequency (G x H) of each channel from its own series in each geo
    (G x H), or its one series (H) when it is national."""
    shape = (data.n_geos, horizon)
    xs, fs = [], []
    for c, (x, f) in enumerate(zip(media, frequency)):
        people = sum_from_first(data.population) if data.national[c] else data.population[:, None]
        xs.append(np.broadcast_to(np.asarray(x, dtype=np.float64) / people / data.media_median[c], shape))
        fs.append(np.broadcast_to(f, shape) if data.is_rf[c] else None)
    return xs, fs


def _check_geo_plan(data: geo.GeoData, series: list, c: int, horizon: int) -> None:
    x = np.asarray(series[c], dtype=np.float64)
    if x.shape != ((horizon,) if data.national[c] else (data.n_geos, horizon)) or not (np.isfinite(x).all() and (x >= 0.0).all()):
        raise ValueError(f"the plan of channel {c} is not a finite, non-negative series per geo, or one for a national channel")


def next_move(draws: np.ndarray, data: geo.GeoData, future_base: np.ndarray, media: list, frequency: list | None = None) -> list[float]:
    """The ratio of the width of each channel's interval after a plan per geo to before (MODEL.md
    "Next move of a geo model"); `media` and `frequency` as per_geo_media() takes them."""
    draws, future_base = np.asarray(draws, dtype=np.float64), np.asarray(future_base, dtype=np.float64)
    frequency = [None] * data.n_channels if frequency is None else frequency
    horizon, ks, t = future_base.shape[0], data.n_shared, data.n_times
    if draws.shape[0] < 1 or future_base.shape[1] != ks + data.n_controls or not len(media) == len(frequency) == data.n_channels:
        raise ValueError("next_move needs a draw, the baseline's columns and a plan of each channel")
    for c in range(data.n_channels):
        _check_geo_plan(data, media, c, horizon)
        if data.is_rf[c]:
            _check_geo_plan(data, frequency, c, horizon)
    controls = np.broadcast_to(future_base[:, ks:], (data.n_geos, horizon, data.n_controls))
    xs, fs = per_geo_media(data, media, frequency, horizon)
    means, noise, logs = [], [], []
    for theta in draws:
        p = geo.constrain(theta, data)
        mean = geo_baseline(p, data, future_base[:, :ks], controls)
        totals = [_total(p, data, c) for c in range(data.n_channels)]
        for c, total in enumerate(totals):
            f = np.hstack([data.by_geo(data.frequency[:, c]), fs[c]]) if data.is_rf[c] else None
            shapes = weighted_shapes(p, data, c, np.hstack([data.by_geo(data.media[:, c]), xs[c]]), f)
            mean = mean + total * shapes[:, t:] / shapes[:, :t].sum()
        means.append(mean.ravel())
        noise.append(np.repeat(noise_scales(p, data), horizon))
        logs.append(np.log(totals))
    m, l = np.array(means), np.array(logs)
    m, l = m - m.mean(axis=0), l - l.mean(axis=0)
    n = draws.shape[0]
    lower = np.linalg.cholesky(m.T @ m / n + np.diag((np.array(noise) ** 2).mean(axis=0)))
    known = (np.linalg.solve(lower, m.T @ l / n) ** 2).sum(axis=0)
    varies = [not is_constant(x) for x in np.array(logs).T]
    variance = (l**2).mean(axis=0)
    return [math.sqrt(max(1.0 - k / v, 0.0)) if moves else math.nan for k, v, moves in zip(known, variance, varies)]


def noise_scales(p: dict, data: geo.GeoData) -> np.ndarray:
    """`sigma[g] sd pop[g]`, the standard deviation of the KPI of each geo in KPI units."""
    return np.broadcast_to(p["sigma"], (data.n_geos,)) * data.y_std * data.population
