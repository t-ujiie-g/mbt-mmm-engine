"""Reference of the full funnel (MODEL.md "Full funnel"): the models of the mediators and that of
the KPI put together, one draw of each at a time. Series are national (T) or per geo (G x T)."""

from __future__ import annotations

import math
from dataclasses import dataclass

import numpy as np

import geo_post_reference as geo_post
import model_reference as model
import post_reference as post
from geo_reference import GeoData, constrain, sum_in_order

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
        people = sum_in_order(data.population) if data.national[i] else data.population[:, None]
        return np.broadcast_to(series / people / data.media_median[i], (data.n_geos, data.n_times))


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


def _path(p: dict, data: model.ModelData, c: int, x: np.ndarray | None = None) -> np.ndarray:
    """The contribution of channel `c` in each period (and geo) in units of the model's KPI, when its
    scaled variable, its history included, is `x` (the data's when not given)."""
    total = float(p["effect"][c] * data.effect_scale[c])
    if isinstance(data, GeoData):
        x = data.by_geo(data.media[:, c]) if x is None else x
        return total * geo_post.weighted_shapes(p, data, c, x) / geo_post.national_shape(p, data, c).sum()
    shape = lambda x: post.channel_shape(data, c, p["alpha"][c], p["ec"][c], p["slope"][c], x)  # noqa: E731
    return total * shape(x) / shape(None).sum()


def _variable(data: model.ModelData, c: int) -> np.ndarray:
    return data.by_geo(data.media[:, c]) if isinstance(data, GeoData) else data.media[:, c]


def _slope_path(p: dict, data: model.ModelData, c: int) -> np.ndarray:
    """The derivative of _path() by a multiplier of the whole variable, at 1."""
    path = _path(p, data, c)
    if data.is_straight[c]:
        return path
    x, alpha, ec = _variable(data, c), p["alpha"][c], p["ec"][c]
    a = np.apply_along_axis(post.adstock, -1, x, alpha, data.max_lag, data.history)
    return path * ec / (a + ec)


def through(funnel: Funnel, p: dict, j: int, series: np.ndarray) -> np.ndarray:
    """What `series`, a part of mediator `j` in its units, brings to the KPI of the country in each
    period, under the outcome model's parameters `p`: nothing of it comes before the first period."""
    scaled = funnel.scaled(j, series)
    before = np.zeros((*scaled.shape[:-1], funnel.outcome.history))
    return geo_post.national_series(_path(p, funnel.outcome, funnel.n_channels + j, np.concatenate([before, scaled], axis=-1)))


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


def response_curve(theta: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, c: int, multipliers: np.ndarray) -> np.ndarray:
    """post_reference.response_curve() of the total effect of channel `c`."""
    p = constrain(theta, funnel.outcome)
    out = post.response_curve(theta, funnel.outcome, c, multipliers)
    for j, k, data, own in _paths_of(mediators, funnel, c):
        x = _variable(data, k)
        out = out + np.array([through(funnel, p, j, _path(own, data, k, m * x)).sum() for m in multipliers])
    return out


def marginal_roi(theta: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, c: int) -> float:
    """post_reference.marginal_roi() of the total effect of channel `c`."""
    outcome = funnel.outcome
    if not outcome.spend_total[c] > 0.0:
        return math.nan
    p = constrain(theta, outcome)
    slope = sum(through(funnel, p, j, _slope_path(own, data, k)).sum() for j, k, data, own in _paths_of(mediators, funnel, c))
    return post.marginal_roi(theta, outcome, c) + float(slope) * outcome.kpi_value / outcome.spend_total[c]


def _paths_of(mediators: list[np.ndarray], funnel: Funnel, c: int) -> list[tuple]:
    """For each mediator channel `c` moves: its position, the channel's in its model, that model and
    its parameters."""
    return [
        (j, mediator.moved_by.index(c), mediator.data, constrain(draw, mediator.data))
        for j, (mediator, draw) in enumerate(zip(funnel.mediators, mediators))
        if c in mediator.moved_by
    ]


def results(draws: np.ndarray, mediators: list[np.ndarray], funnel: Funnel, multipliers: np.ndarray) -> dict:
    """What a full funnel reports (MODEL.md "Results of a full funnel"), summarised over the draws of
    the outcome model and as many of each mediator's, paired in order. A ROI is NaN without spend."""
    if len(mediators) != len(funnel.mediators) or any(len(m) != len(draws) for m in mediators):
        raise ValueError("every model needs the same number of draws")
    c, outcome = funnel.n_channels, funnel.outcome
    spend = np.where(outcome.spend_total[:c] > 0.0, outcome.spend_total[:c], np.nan)
    kept = {key: [] for key in ("baseline", "own", "contributions", "baseline_share", "contribution", "direct", "indirect", "own_total")}
    kept |= {key: [] for key in ("roi", "direct_roi", "indirect_roi", "share", "marginal_roi", "response_curves")}
    for d, theta in enumerate(draws):
        at = [m[d] for m in mediators]
        parts = decompose(theta, at, funnel)
        direct, indirect, own = parts.direct.sum(axis=0), parts.indirect.sum(axis=1), parts.own.sum(axis=0)
        total = direct + indirect.sum(axis=0)
        value = {
            "baseline": parts.baseline,
            "own": parts.own,
            "contributions": parts.total,
            "baseline_share": post.baseline_share([*parts.baseline, *own], total),
            "contribution": total,
            "direct": direct,
            "indirect": indirect,
            "own_total": own,
            "roi": total * outcome.kpi_value / spend,
            "direct_roi": direct * outcome.kpi_value / spend,
            "indirect_roi": indirect * outcome.kpi_value / spend,
            "share": total / outcome.kpi_total,
            "marginal_roi": [marginal_roi(theta, at, funnel, i) for i in range(c)],
            "response_curves": [response_curve(theta, at, funnel, i, multipliers) for i in range(c)],
        }
        for key, v in value.items():
            kept[key].append(v)
    return {key: post.summarize(np.array(v)) for key, v in kept.items()}
