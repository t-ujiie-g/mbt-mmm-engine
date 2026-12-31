"""Reference of the full funnel (MODEL.md "Full funnel"): the models of the mediators and that of
the KPI put together, one draw of each at a time. Series are national (T) or per geo (G x T)."""

from __future__ import annotations

import math
from dataclasses import dataclass

import numpy as np

import geo_post_reference as geo_post
import model_reference as model
import post_reference as post
from geo_reference import GeoData, constrain
from num_reference import sum_from_first
from transform_reference import adstock


@dataclass
class Mediator:
    """The model of a mediator and, for each of its channels, that channel in the outcome model."""

    data: model.ModelData
    moved_by: list[int]


@dataclass
class Funnel:
    """The outcome model, whose last channels are the `mediators` in order."""

    outcome: model.ModelData
    mediators: list[Mediator]

    def __post_init__(self) -> None:
        for j, mediator in enumerate(self.mediators):
            data, i = mediator.data, self.n_channels + j
            if i < 0 or not (self.outcome.is_linear[i] and self.outcome.is_share[i]):
                raise ValueError(f"mediator {j} is not a linear channel with a share in the outcome model")
            if len(mediator.moved_by) != data.n_channels or len(set(mediator.moved_by)) != data.n_channels:
                raise ValueError(f"mediator {j} needs one channel of the outcome model for each of its own")
            if any(not 0 <= c < self.n_channels for c in mediator.moved_by):
                raise ValueError(f"mediator {j} is moved by something that is not a channel")
            if data.n_times != self.outcome.n_times or not np.allclose(self.scaled(j, observed(data)), self.series(j), rtol=1e-9, atol=1e-9):
                raise ValueError(f"mediator {j} is not the series its model was fitted on")

    @property
    def n_channels(self) -> int:
        """The channels of advertising, without the mediators."""
        return self.outcome.n_channels - len(self.mediators)

    def series(self, j: int) -> np.ndarray:
        """Mediator `j` in the model's periods as the outcome model reads it."""
        x = self.outcome.media[:, self.n_channels + j]
        x = self.outcome.by_geo(x) if isinstance(self.outcome, GeoData) else x
        return x[..., self.outcome.history :]

    def scaled(self, j: int, series: np.ndarray) -> np.ndarray:
        """A series in the units of mediator `j`, scaled as the outcome model scaled the mediator."""
        i, data = self.n_channels + j, self.outcome
        if not isinstance(data, GeoData):
            return series / data.media_median[i]
        if data.national[i] != (series.ndim == 1):
            raise ValueError(f"mediator {j} has a series per geo in one model and one for the country in the other")
        people = sum_from_first(data.population) if data.national[i] else data.population[:, None]
        scaled = series / people / data.media_median[i]
        return np.broadcast_to(scaled, (data.n_geos, scaled.shape[-1]))


def observed(data: model.ModelData) -> np.ndarray:
    """The KPI of a model in its own units."""
    y = data.y * data.y_std + data.y_mean
    return data.by_geo(y) * data.population[:, None] if isinstance(data, GeoData) else y


def country_channel(media: np.ndarray, frequency: np.ndarray | None) -> tuple[np.ndarray, np.ndarray | None]:
    """A channel's variable and frequency for the country (FORMATS.md "Reach and frequency of several
    geos"): the variable summed over the geos, the frequency their exposures over that reach."""
    total = geo_post.national_series(media)
    if frequency is None or np.ndim(frequency) == 1:
        return total, frequency
    exposures = geo_post.national_series(media * frequency)
    return total, np.divide(exposures, total, out=np.zeros_like(total), where=total > 0.0)


def mediator_specs(specs: list[dict], moved_by: list[int], total: float, spend_total: np.ndarray) -> list[dict]:
    """The channels of the model of a mediator that adds up to `total` (MODEL.md "Priors of a full
    funnel"): their variable, and the default prior of a count, by whether they have spend."""
    paid = [c for c in moved_by if spend_total[c] > 0.0]
    count = dict(zip(("roi_mu", "roi_sd"), model.paid_total_prior(total, spend_total[paid]))) if paid else {}
    return [{"variable": specs[c].get("variable", "media")} | (count if c in paid else {"effect": "share"}) for c in moved_by]


def _path(p: dict, data: model.ModelData, c: int, x: np.ndarray | None = None, f: np.ndarray | None = None) -> np.ndarray:
    """The contribution of channel `c` in each period (and geo) in units of the model's KPI, when its
    scaled variable and frequency, their history included, are `x` and `f` (the data's when not
    given); both may go on after the data."""
    if isinstance(data, GeoData):
        return _gain(p, data, c) * geo_post.weighted_shapes(p, data, c, _variable(data, c) if x is None else x, f)
    return _gain(p, data, c) * post.channel_shape(data, c, p["alpha"][c], p["ec"][c], p["slope"][c], x, f)


def _gain(p: dict, data: model.ModelData, c: int) -> float:
    """The total contribution of channel `c` over the sum of its shape in the data."""
    if isinstance(data, GeoData):
        shape = geo_post.national_shape(p, data, c)
    else:
        shape = post.channel_shape(data, c, p["alpha"][c], p["ec"][c], p["slope"][c])
    return float(p["effect"][c] * data.effect_scale[c] / shape.sum())


def _variable(data: model.ModelData, c: int) -> np.ndarray:
    return data.by_geo(data.media[:, c]) if isinstance(data, GeoData) else data.media[:, c]


def _slope_path(p: dict, data: model.ModelData, c: int, x: np.ndarray, moving: np.ndarray) -> np.ndarray:
    """The derivative of _path() at `x` when the variable moves along `moving`."""
    if data.is_straight[c]:
        return _path(p, data, c, moving)
    ec = p["ec"][c]
    a, step = (np.apply_along_axis(adstock, -1, v, p["alpha"][c], data.max_lag, data.history) for v in (x, moving))
    slope = _gain(p, data, c) * ec * step / (a + ec) ** 2
    return geo_post.geo_weights(p, data, c)[:, None] * slope if isinstance(data, GeoData) else slope


def through(funnel: Funnel, p: dict, j: int, series: np.ndarray) -> np.ndarray:
    """What `series`, a part of mediator `j` in its units, brings to the KPI of the country in each
    period, under the outcome model's parameters `p`."""
    return geo_post.national_series(through_geos(funnel, p, j, series))


def through_geos(funnel: Funnel, p: dict, j: int, series: np.ndarray) -> np.ndarray:
    """through() in each geo (G x T, or T for a national model): nothing of `series` comes before
    the first period."""
    scaled = funnel.scaled(j, series)
    before = np.zeros((*scaled.shape[:-1], funnel.outcome.history))
    return _path(p, funnel.outcome, funnel.n_channels + j, np.concatenate([before, scaled], axis=-1))


@dataclass
class Parts:
    """The fit of the KPI of the country in one draw: `baseline` (T), `direct` (T x C), `indirect`
    (J x T x C) and `own` (T x J), what each mediator brings without the advertising."""

    baseline: np.ndarray
    direct: np.ndarray
    indirect: np.ndarray
    own: np.ndarray

    @property
    def total(self) -> np.ndarray:
        """Each channel's total effect in each period (T x C)."""
        return self.direct + self.indirect.sum(axis=0)

    def sums(self, periods: slice | np.ndarray) -> np.ndarray:
        """Each channel's parts over `periods`, direct then indirect (C x (1 + J))."""
        return np.column_stack([part[periods].sum(axis=0) for part in (self.direct, *self.indirect)])


def decompose(theta: np.ndarray, mediators: list[np.ndarray], funnel: Funnel) -> Parts:
    """The parts of the fit (MODEL.md "What goes through a mediator") at one draw of the outcome
    model and one of each mediator's."""
    c = funnel.n_channels
    p = constrain(theta, funnel.outcome)
    baseline, contrib = post.decompose(theta, funnel.outcome)
    indirect = np.zeros((len(funnel.mediators), funnel.outcome.n_times, c))
    for j, (mediator, draw) in enumerate(zip(funnel.mediators, mediators)):
        own = constrain(draw, mediator.data)
        for k, i in enumerate(mediator.moved_by):
            indirect[j, :, i] = through(funnel, p, j, _path(own, mediator.data, k))
    return Parts(baseline, contrib[:, :c], indirect, contrib[:, c:] - indirect.sum(axis=2).T)


def by_part(funnel: Funnel, theta: np.ndarray, mediators: list[np.ndarray], c: int, change) -> list[float]:
    """The sum over the periods of what `change` gives of channel `c`, directly and through each
    mediator (0 through one it does not move): `change(p, data, k)` is a path in units of the KPI
    of `data`, where the channel is number `k`."""
    p = constrain(theta, funnel.outcome)
    parts = [float(geo_post.national_series(change(p, funnel.outcome, c)).sum())]
    for j, (mediator, draw) in enumerate(zip(funnel.mediators, mediators)):
        if c in mediator.moved_by:
            path = change(constrain(draw, mediator.data), mediator.data, mediator.moved_by.index(c))
            parts.append(float(through(funnel, p, j, path).sum()))
        else:
            parts.append(0.0)
    return parts


def response_curve(theta: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, c: int, multipliers: np.ndarray) -> np.ndarray:
    """post_reference.response_curve() of the total effect of channel `c`."""
    at = lambda m: by_part(funnel, theta, mediators, c, lambda p, data, k: _path(p, data, k, m * _variable(data, k)))  # noqa: E731
    return np.array([sum(at(m)) for m in multipliers])


def marginal_roi(theta: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, c: int) -> float:
    """post_reference.marginal_roi() of the total effect of channel `c`."""
    outcome = funnel.outcome
    if not outcome.spend_total[c] > 0.0:
        return math.nan
    slope = lambda p, data, k: _slope_path(p, data, k, _variable(data, k), _variable(data, k))  # noqa: E731
    return sum(by_part(funnel, theta, mediators, c, slope)) * outcome.kpi_value / outcome.spend_total[c]


def _summaries(kept: list[dict]) -> dict:
    """The summary over the draws of every value of the dicts, one dict per draw."""
    return {key: post.summarize(np.array([value[key] for value in kept])) for key in kept[0]}


def _paired(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel) -> list[tuple[np.ndarray, list[np.ndarray]]]:
    """Each draw of the outcome model with one of each mediator's, in order."""
    if len(mediators) != len(funnel.mediators) or any(len(m) != len(draws) for m in mediators):
        raise ValueError("every model needs the same number of draws")
    return [(theta, [m[d] for m in mediators]) for d, theta in enumerate(draws)]


def _split(parts: np.ndarray, spend: np.ndarray, kpi_value: float, kpi: float, returned: np.ndarray | None = None, shown: np.ndarray | None = None) -> dict:
    """The contribution, ROI and share of the total effect and of its parts (C x (1 + J): direct, then
    through each mediator); the ROI is of `returned` when given, NaN without spend, and the share of
    `shown`."""
    returned = parts if returned is None else returned
    shown = parts if shown is None else shown
    spend = np.where(spend > 0.0, spend, np.nan)
    total = {"contribution": parts.sum(axis=1), "roi": returned.sum(axis=1) * kpi_value / spend}
    each = {"contribution_parts": parts, "roi_parts": returned * kpi_value / spend[:, None], "share_parts": shown / kpi}
    return {**total, "share": shown.sum(axis=1) / kpi, **each}


def results(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, multipliers: np.ndarray) -> dict:
    """What a full funnel reports (MODEL.md "Results of a full funnel"), summarised over the draws of
    the outcome model and as many of each mediator's, paired in order."""
    c, outcome = funnel.n_channels, funnel.outcome
    kept = []
    for theta, at in _paired(draws, mediators, funnel):
        parts = decompose(theta, at, funnel)
        split = _split(parts.sums(slice(None)), outcome.spend_total[:c], outcome.kpi_value, outcome.kpi_total)
        own = parts.own.sum(axis=0)
        kept.append(
            {
                "baseline": parts.baseline,
                "own": parts.own,
                "contributions": parts.total,
                "baseline_share": post.baseline_share([*parts.baseline, *own], split["contribution"]),
                "own_total": own,
                **split,
                "marginal_roi": [marginal_roi(theta, at, funnel, i) for i in range(c)],
                "response_curves": [response_curve(theta, at, funnel, i, multipliers) for i in range(c)],
            }
        )
    return _summaries(kept)


def spans(
    draws: np.ndarray,
    mediators: list[np.ndarray],
    funnel: Funnel,
    kpi: np.ndarray,
    spend: np.ndarray,
    ranges: list[tuple[int, int]],
) -> list[dict]:
    """post_reference.spans() of the total effect of each channel and of its parts, with what each
    mediator brings by itself; `spend` (T x C) is that of the channels."""
    c, outcome = funnel.n_channels, funnel.outcome
    out = []
    for first, periods in ranges:
        inside = slice(first, first + periods)
        held = slice(outcome.history + first, outcome.history + first + periods)
        known = np.flatnonzero(outcome.recorded[inside]) + first
        kpi_sum, spent = float(np.sum(kpi[known])) if known.size else math.nan, spend[inside].sum(axis=0)

        def lost(p: dict, data: model.ModelData, k: int) -> np.ndarray:
            x = _variable(data, k).copy()
            x[..., held] = 0.0
            return _path(p, data, k) - _path(p, data, k, x)

        kept = []
        for theta, at in _paired(draws, mediators, funnel):
            parts = decompose(theta, at, funnel)
            activity = np.array([by_part(funnel, theta, at, i, lost) for i in range(c)])
            split = _split(parts.sums(inside), spent, outcome.kpi_value, kpi_sum, activity, parts.sums(known))
            kept.append(
                {
                    "baseline": parts.baseline[inside].sum(),
                    "own": parts.own[inside].sum(axis=0),
                    "activity": activity.sum(axis=1),
                    "activity_parts": activity,
                    **split,
                }
            )
        out.append({"first": first, "periods": periods, "kpi": kpi_sum, "spend": spent, **_summaries(kept)})
    return out


def geo_results(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, kpi: np.ndarray, spend: list[np.ndarray], span: tuple[int, int]) -> list[dict]:
    """What the run says about each geo over a span, of the total effects (MODEL.md "Results per
    geo"): `kpi` is G x T, `spend` one series per channel, G x T or T for a national one."""
    outcome, (first, periods) = funnel.outcome, span
    if not isinstance(outcome, GeoData):
        raise ValueError("only a model of geos has results per geo")
    if periods < 1 or first < 0 or first + periods > outcome.n_times:
        raise ValueError("a span outside the data")
    inside, held = slice(first, first + periods), slice(outcome.history + first, outcome.history + first + periods)
    known = np.flatnonzero(outcome.recorded[inside]) + first
    national = np.array([np.ndim(x) == 1 for x in spend])
    spent = np.column_stack([np.full(outcome.n_geos, np.nan) if one else np.asarray(x)[:, inside].sum(axis=1) for x, one in zip(spend, national)])
    country = spent.sum(axis=0)

    def lost(p: dict, data: model.ModelData, k: int) -> np.ndarray:
        x = _variable(data, k).copy()
        x[..., held] = 0.0
        return _path(p, data, k) - _path(p, data, k, x)

    kept = []
    for theta, at in _paired(draws, mediators, funnel):
        p = constrain(theta, outcome)
        controls = outcome.controls.reshape(outcome.n_geos, outcome.n_times, outcome.n_controls)
        baseline = geo_post.geo_baseline(p, outcome, outcome.base, controls)[:, inside].sum(axis=1)
        within = _by_geo(funnel, p, at, _path, inside)
        activity = _by_geo(funnel, p, at, lost, slice(None)).sum(axis=2)
        own = np.column_stack([_path(p, outcome, funnel.n_channels + j)[:, inside].sum(axis=1) for j in range(len(mediators))] or [np.empty((outcome.n_geos, 0))])
        with np.errstate(invalid="ignore", divide="ignore"):
            roi = np.where(spent > 0.0, activity * outcome.kpi_value / spent, np.nan)
            above = np.where((spent > 0.0) & (spent < country), activity * country > activity.sum(axis=0) * spent, np.nan)
        kept.append({"baseline": baseline, "contribution": within.sum(axis=2), "activity": activity, "roi": roi, "above": above, "own": own - within[:, :, 1:].sum(axis=1)})
    found = {key: np.array([one[key] for one in kept]) for key in kept[0]}
    return [
        {
            "kpi": float(np.sum(kpi[g, known])) if known.size else math.nan,
            "spend": spent[g],
            **{key: post.summarize(found[key][:, g]) for key in ("baseline", "contribution", "activity", "roi", "own")},
            "above": found["above"][:, g].mean(axis=0),
        }
        for g in range(outcome.n_geos)
    ]


def _by_geo(funnel: Funnel, p: dict, mediators: list[np.ndarray], change, periods: slice) -> np.ndarray:
    """by_part() of every channel in each geo, summed over `periods` (G x C x (1 + J))."""
    outcome = funnel.outcome
    out = np.zeros((outcome.n_geos, funnel.n_channels, 1 + len(mediators)))
    for c in range(funnel.n_channels):
        out[:, c, 0] = change(p, outcome, c)[:, periods].sum(axis=1)
    for j, (mediator, draw) in enumerate(zip(funnel.mediators, mediators)):
        own = constrain(draw, mediator.data)
        for k, c in enumerate(mediator.moved_by):
            out[:, c, 1 + j] = through_geos(funnel, p, j, change(own, mediator.data, k))[:, periods].sum(axis=1)
    return out


def _period_draw(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel):
    """What the functions of post_reference over a set of periods read at a draw, of the total effect."""
    pairs, outcome = _paired(draws, mediators, funnel), funnel.outcome

    def at_draw(d: int, i: int, inside: np.ndarray, spent: float, multipliers: list[float]) -> tuple[list[float], list[float]]:
        inside = np.concatenate([np.zeros(outcome.history, dtype=bool), inside])
        in_set = lambda data, k, m: np.where(inside, m, 1.0) * _variable(data, k)  # noqa: E731
        curve = lambda m: lambda p, data, k: _path(p, data, k, in_set(data, k, m)) - _path(p, data, k, in_set(data, k, 0.0))  # noqa: E731
        slope = lambda m: lambda p, data, k: _slope_path(p, data, k, in_set(data, k, m), np.where(inside, _variable(data, k), 0.0))  # noqa: E731
        total = lambda change: sum(by_part(funnel, *pairs[d], i, change))  # noqa: E731
        return [total(curve(m)) for m in multipliers], [total(slope(m)) * outcome.kpi_value / spent for m in multipliers]

    return at_draw


def _of_all(funnel: Funnel, series: np.ndarray) -> np.ndarray:
    """Series of the channels (n x C) with a 0 for each mediator, as the outcome model has them."""
    return np.hstack([series, np.zeros((len(series), len(funnel.mediators)))])


def period_curves(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, spend: np.ndarray, periods, multipliers) -> list[dict]:
    """post_reference.period_curves() of the total effect of each channel."""
    at_draw = _period_draw(draws, mediators, funnel)
    return post.period_curves(draws, funnel.outcome, _of_all(funnel, spend), periods, multipliers, at_draw)


def period_totals(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, spend: np.ndarray, sets, multipliers) -> list[dict]:
    """post_reference.period_totals() of the total effect of the channels."""
    return post.period_totals(draws, funnel.outcome, _of_all(funnel, spend), sets, multipliers, _period_draw(draws, mediators, funnel))


def period_trial(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, spend: np.ndarray, periods, multipliers) -> dict:
    """post_reference.period_trial() of the total effect of each channel."""
    at_draw, still = _period_draw(draws, mediators, funnel), [1.0] * len(funnel.mediators)
    return post.period_trial(draws, funnel.outcome, _of_all(funnel, spend), periods, [*multipliers, *still], at_draw)


class _Curves:
    """post_reference._Curves of the total effect: a channel in every draw."""

    def __init__(self, pairs: list[tuple], funnel: Funnel, c: int) -> None:
        self.at = lambda m: [float(response_curve(theta, at, funnel, c, [m])[0]) for theta, at in pairs]
        self.totals = self.at(1.0)

    def values(self, m: float) -> list[float]:
        return self.at(m)


def reallocate(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, **asked) -> dict:
    """post_reference.reallocate() of the total effect of each channel."""
    pairs = _paired(draws, mediators, funnel)
    return post.reallocate(draws, funnel.outcome, curves_of=lambda c: _Curves(pairs, funnel, c), n_channels=funnel.n_channels, **asked)


def reallocate_periods(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, spend: np.ndarray, periods, **asked) -> dict:
    """post_reference.reallocate_periods() of the total effect of each channel."""
    at_draw = _period_draw(draws, mediators, funnel)
    return post.reallocate_periods(draws, funnel.outcome, _of_all(funnel, spend), periods, at_draw, funnel.n_channels, **asked)


def pooled_roi(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, members: list[int]) -> dict:
    """post_reference.pooled_roi() of the total effect of the channels `members`."""
    outcome = funnel.outcome
    paid = [c for c in members if outcome.spend_total[c] > 0.0]
    if not paid:
        return post.summarize(np.full(len(draws), np.nan))
    totals = [decompose(theta, at, funnel).total.sum(axis=0) for theta, at in _paired(draws, mediators, funnel)]
    return post.summarize(np.array(totals)[:, paid].sum(axis=1) * outcome.kpi_value / outcome.spend_total[paid].sum())


# The periods after the data, as one of the models reads them: the shared columns, the controls per
# geo (None for a national model, whose columns hold them), each channel's scaled variable and frequency.
Later = tuple[np.ndarray, np.ndarray | None, list, list]


def planned(data: model.ModelData, future_base: np.ndarray, media: np.ndarray, frequency: np.ndarray) -> Later:
    """The periods of a plan of the country (H x C, in the units of the data)."""
    scaled = media / data.media_median
    if isinstance(data, GeoData):
        return geo_post.planned(data, future_base, scaled, frequency)
    return future_base, None, list(scaled.T), [f if rf else None for f, rf in zip(frequency.T, data.is_rf)]


def _after(p: dict, data: model.ModelData, later: Later) -> tuple[np.ndarray, list[np.ndarray]]:
    """The baseline of the periods after the data (per geo) and each channel's contribution in the
    data and after it, in units of the model's KPI."""
    shared, controls, xs, fs = later
    if isinstance(data, GeoData):
        baseline = geo_post.geo_baseline(p, data, shared, controls)
        times = lambda c: data.by_geo(data.frequency[:, c])  # noqa: E731
    else:
        baseline = shared @ p["b"] * data.y_std + data.y_mean
        times = lambda c: data.frequency[:, c]  # noqa: E731
    join = lambda a, b: np.concatenate([a, b], axis=-1)  # noqa: E731
    paths = [_path(p, data, c, join(_variable(data, c), x), None if f is None else join(times(c), f)) for c, (x, f) in enumerate(zip(xs, fs))]
    return baseline, paths


def ahead(theta: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, laters: list[Later]) -> Parts:
    """The parts of the expected KPI in the periods after the data, `laters` giving them to the outcome
    model, whose mediators are not read there but predicted, and to each mediator's model."""
    t, c, outcome = funnel.outcome.n_times, funnel.n_channels, funnel.outcome
    p = constrain(theta, outcome)
    baseline, direct = _after(p, outcome, laters[0])
    horizon = baseline.shape[-1]
    after = lambda series: geo_post.national_series(series)[t:]  # noqa: E731
    indirect, own = np.zeros((len(mediators), horizon, c)), np.zeros((horizon, len(mediators)))
    for j, (mediator, draw) in enumerate(zip(funnel.mediators, mediators)):
        its_baseline, paths = _after(constrain(draw, mediator.data), mediator.data, laters[1 + j])
        expected = its_baseline + sum(path[..., t:] for path in paths)
        i = c + j
        x = np.concatenate([_variable(outcome, i), funnel.scaled(j, expected)], axis=-1)
        for k, path in zip(mediator.moved_by, paths):
            indirect[j, :, k] = through(funnel, p, j, path)[t:]
        own[:, j] = after(_path(p, outcome, i, x)) - indirect[j].sum(axis=1)
    return Parts(geo_post.national_series(baseline), np.column_stack([after(path) for path in direct[:c]]), indirect, own)


def forecast(
    draws: np.ndarray,
    mediators: list[np.ndarray],
    funnel: Funnel,
    future_base: np.ndarray,
    media: np.ndarray,
    frequency: np.ndarray | None = None,
    noise_seed: int | None = None,
) -> dict:
    """post_reference.forecast() of a full funnel: `media` and `frequency` (H x C) are those of the
    channels, and every model reads the same `future_base`."""
    t, horizon = funnel.outcome.n_times, len(future_base)
    frequency = np.zeros_like(media) if frequency is None else frequency
    laters = [planned(funnel.outcome, future_base, _of_all(funnel, media), _of_all(funnel, frequency))]
    laters += [planned(m.data, future_base, media[:, m.moved_by], frequency[:, m.moved_by]) for m in funnel.mediators]
    rng = None if noise_seed is None else post.Rng(noise_seed, 0)
    kept = []
    for theta, at in _paired(draws, mediators, funnel):
        parts = ahead(theta, at, funnel, laters)
        expected = parts.baseline + parts.total.sum(axis=1) + parts.own.sum(axis=1)
        value = {
            "baseline": parts.baseline,
            "own": parts.own,
            "contributions": parts.total,
            "expected": expected,
            "own_totals": parts.own.sum(axis=0),
            "channel_totals": parts.total.sum(axis=0),
            "uplift": parts.total.sum(),
            "expected_total": expected.sum(),
        }
        if rng is not None:
            p = constrain(theta, funnel.outcome)
            predicted = expected + geo_post.national_series(_noise(rng, p, funnel.outcome, horizon))
            for j, (mediator, draw) in enumerate(zip(funnel.mediators, at)):
                noise = _noise(rng, constrain(draw, mediator.data), mediator.data, horizon)
                predicted = predicted + through(funnel, p, j, np.concatenate([np.zeros((*noise.shape[:-1], t)), noise], axis=-1))[t:]
            value |= {"predicted": predicted, "predicted_total": predicted.sum()}
        kept.append(value)
    return _summaries(kept)


def _noise(rng, p: dict, data: model.ModelData, horizon: int) -> np.ndarray:
    """The observation noise of the periods after the data, geo by geo."""
    if isinstance(data, GeoData):
        return np.array([[scale * rng.normal() for _ in range(horizon)] for scale in geo_post.noise_scales(p, data)])
    return np.array([float(p["sigma"][0]) * data.y_std * rng.normal() for _ in range(horizon)])


def held_out(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, laters: list[Later]) -> np.ndarray:
    """The mean expected KPI of the country in the periods after the data, given what happened to the
    channels and controls in them (geo_post.happened(), or planned() for a national model)."""
    fits = []
    for theta, at in _paired(draws, mediators, funnel):
        parts = ahead(theta, at, funnel, laters)
        fits.append(parts.baseline + parts.total.sum(axis=1) + parts.own.sum(axis=1))
    return np.mean(fits, axis=0)


def next_move(
    draws: np.ndarray,
    mediators: list[np.ndarray],
    funnel: Funnel,
    future_base: np.ndarray,
    media: np.ndarray,
    frequency: np.ndarray | None = None,
    seed: int = 0,
    replications: int = post.NEXT_MOVE_REPLICATIONS,
) -> dict:
    """post_reference.next_move() of a national full funnel (MODEL.md "Next move of a full funnel"):
    the ratio of each channel's total effect, and of its direct part."""
    if isinstance(funnel.outcome, GeoData):
        raise ValueError("a next move is of a national model")
    pairs, c, t, horizon = _paired(draws, mediators, funnel), funnel.n_channels, funnel.outcome.n_times, len(future_base)
    frequency = np.zeros_like(media) if frequency is None else frequency
    outcome_later = planned(funnel.outcome, future_base, _of_all(funnel, media), _of_all(funnel, frequency))
    laters = [planned(m.data, future_base, media[:, m.moved_by], frequency[:, m.moved_by]) for m in funnel.mediators]
    noise_of = lambda p, data: float(p["sigma"][0]) * data.y_std  # noqa: E731
    read, totals, direct = [], [], []
    for theta, at in pairs:
        p = constrain(theta, funnel.outcome)
        baseline, paths = _after(p, funnel.outcome, outcome_later)
        its = []
        for mediator, draw, later in zip(funnel.mediators, at, laters):
            own = constrain(draw, mediator.data)
            level, added = _after(own, mediator.data, later)
            its.append((level + sum(path[t:] for path in added), noise_of(own, mediator.data)))
        read.append((p, baseline + sum(path[t:] for path in paths[:c]), noise_of(p, funnel.outcome), its))
        parts = decompose(theta, at, funnel)
        totals.append(parts.total.sum(axis=0))
        direct.append(parts.direct.sum(axis=0))

    def outcome_mean(d: int, simulated: list[np.ndarray]) -> np.ndarray:
        p, mean, _, _ = read[d]
        for j, series in enumerate(simulated):
            x = np.concatenate([_variable(funnel.outcome, c + j), funnel.scaled(j, series)])
            mean = mean + _path(p, funnel.outcome, c + j, x)[t:]
        return mean

    def log_likelihood(y: np.ndarray, mean: np.ndarray, noise: float) -> float:
        return -0.5 * float((((y - mean) / noise) ** 2).sum()) - horizon * math.log(noise)

    n = len(pairs)
    effects = {"ratio": np.array(totals), "direct_ratio": np.array(direct)}
    before = {key: [post.weighted_log_width(v[:, i], np.full(n, 1.0 / n)) for i in range(c)] for key, v in effects.items()}
    ratios, ess, rng = {key: [] for key in effects}, [], post.Rng(seed, 0)
    for _ in range(replications):
        k = min(int(rng.uniform() * n), n - 1)
        draw_from = lambda mean, noise: np.array([v + noise * rng.normal() for v in mean])  # noqa: E731
        simulated = [draw_from(mean, noise) for mean, noise in read[k][3]]
        y = draw_from(outcome_mean(k, simulated), read[k][2])
        logs = [
            log_likelihood(y, outcome_mean(d, simulated), read[d][2])
            + sum(log_likelihood(m, mean, noise) for m, (mean, noise) in zip(simulated, read[d][3]))
            for d in range(n)
        ]
        w = np.exp(np.array(logs) - max(logs))
        w = np.minimum(w, w.mean() * math.sqrt(n))
        ess.append(float(w.sum() ** 2 / (w**2).sum()))
        for key, v in effects.items():
            ratios[key].append([post.weighted_log_width(v[:, i], w) / (before[key][i] or math.nan) for i in range(c)])
    return {**{key: np.mean(v, axis=0) for key, v in ratios.items()}, "effective_draws": float(np.median(ess)), "draws": n}
