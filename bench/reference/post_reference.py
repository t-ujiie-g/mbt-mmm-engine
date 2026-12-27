"""Reference of the package `post`: the numbers derived from the posterior draws, in KPI units
(MODEL.md, from "Results" to "Model comparison"). For a model of several geos what a draw gives is
computed by geo_post_reference.py (MODEL.md "Results of a geo model") and summarised here."""

from __future__ import annotations

import math

import numpy as np

import geo_post_reference as geo_post
from geo_reference import GeoData, constrain
from model_reference import ModelData
from num_reference import Rng, is_constant, sum_from_first
from transform_reference import adstock, first_weekday, frequency_hill, hill, standardize_like, weekday_design


def channel_shape(
    data: ModelData, c: int, alpha: float, ec: float, slope: float = 1.0, x: np.ndarray | None = None, f: np.ndarray | None = None
) -> np.ndarray:
    """The shape of channel `c` over time, before it is divided by its sum (MODEL.md "Media
    transforms"), on its scaled variable `x` and frequency `f` (the data's when not given)."""
    x = data.media[:, c] if x is None else x
    if data.is_rf[c]:
        x = x * frequency_hill(data.frequency[:, c] if f is None else f, ec, slope)
    a = adstock(x, alpha, data.max_lag, data.history)
    return a if data.is_straight[c] else hill(a, ec)


def media_shapes(
    data: ModelData, alpha: np.ndarray, ec: np.ndarray, slope: np.ndarray | None = None
) -> np.ndarray:
    """h[t, c], the shape of every channel. `slope` has one value per channel."""
    h = np.empty((data.n_times, data.n_channels))
    for c in range(data.n_channels):
        h[:, c] = channel_shape(data, c, alpha[c], ec[c], 1.0 if slope is None else slope[c])
    return h


def decompose(theta: np.ndarray, data: ModelData) -> tuple[np.ndarray, np.ndarray]:
    """Baseline (T) and per-channel contributions (T x C) in KPI units; they sum to the fit."""
    if isinstance(data, GeoData):
        return geo_post.decompose(theta, data)
    p = constrain(theta, data)
    h = media_shapes(data, p["alpha"], p["ec"], p["slope"])
    contrib = p["effect"] * data.effect_scale * h / h.sum(axis=0)
    baseline = data.base @ p["b"] * data.y_std + data.y_mean
    return baseline, contrib


def response_curve(
    theta: np.ndarray, data: ModelData, channel: int, multipliers: np.ndarray
) -> np.ndarray:
    """Incremental KPI of one channel when its variable in every period, those before the KPI
    included, is scaled by each multiplier. For reach and frequency it is the reach that is scaled,
    at the frequency of the data, so the curve is a straight line, as a linear channel's is."""
    if isinstance(data, GeoData):
        return geo_post.response_curve(theta, data, channel, multipliers)
    p = constrain(theta, data)
    total = p["effect"][channel] * data.effect_scale[channel]
    multipliers = np.asarray(multipliers, dtype=np.float64)
    if data.is_straight[channel]:
        return total * multipliers
    a = adstock(data.media[:, channel], p["alpha"][channel], data.max_lag, data.history)
    ec = p["ec"][channel]
    beta = total / hill(a, ec).sum()
    return np.array([beta * hill(m * a, ec).sum() for m in multipliers])


def marginal_roi(theta: np.ndarray, data: ModelData, channel: int) -> float:
    """The slope of the response curve at a multiplier of 1, in KPI value per unit of spend;
    NaN for a channel without spend (MODEL.md "Results")."""
    if not data.spend_total[channel] > 0.0:
        return math.nan
    p = constrain(theta, data)
    total = p["effect"][channel] * data.effect_scale[channel]
    if isinstance(data, GeoData):
        slope = geo_post.curve_slope(p, data, channel)
    elif data.is_straight[channel]:
        slope = total
    else:
        a = adstock(data.media[:, channel], p["alpha"][channel], data.max_lag, data.history)
        ec = p["ec"][channel]
        beta = total / hill(a, ec).sum()
        slope = beta * (a * ec / (a + ec) ** 2).sum()
    return float(slope * data.kpi_value / data.spend_total[channel])


SUMMARY_QUANTILES = (0.05, 0.5, 0.95)


def summarize(values: np.ndarray) -> dict:
    """Mean and the quantiles of SUMMARY_QUANTILES over the first axis (the draws), each with the
    shape of what remains; NaN wherever any draw is NaN (MODEL.md "Results")."""
    values = np.asarray(values, dtype=np.float64)
    mean = values.mean(axis=0)
    q05, q50, q95 = np.quantile(values, SUMMARY_QUANTILES, axis=0)
    out = {"mean": mean, "q05": q05, "q50": q50, "q95": q95}
    missing = np.isnan(values).any(axis=0)
    return {k: np.where(missing, np.nan, v) for k, v in out.items()}


def baseline_share(baseline, totals) -> float:
    """B / (B + sum_c total[c]) with B the sum of the baseline over the periods, both summed from
    the first (MODEL.md "Results")."""
    b = 0.0
    for x in baseline:
        b += float(x)
    c = 0.0
    for x in totals:
        c += float(x)
    return b / (b + c)


def results(draws: np.ndarray, data: ModelData, multipliers: np.ndarray) -> dict:
    """What a run reports, summarised over the unconstrained draws (draws x parameters): the
    baseline (T) and contributions (T x C) in each period, and per channel its total
    contribution, ROI, contribution share, marginal ROI and response curve (C x multipliers)."""
    draws = np.asarray(draws, dtype=np.float64)
    c = data.n_channels
    baselines, contributions, totals, rois, shares, marginals, curves = [], [], [], [], [], [], []
    baseline_shares = []
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = decompose(theta, data)
        baselines.append(baseline)
        contributions.append(contrib)
        totals.append(p["effect"] * data.effect_scale)
        baseline_shares.append(baseline_share(baseline, totals[-1]))
        rois.append(p["roi"])
        shares.append(p["share"])
        marginals.append([marginal_roi(theta, data, i) for i in range(c)])
        curves.append([response_curve(theta, data, i, multipliers) for i in range(c)])
    return {
        "baseline": summarize(np.array(baselines)),
        "contributions": summarize(np.array(contributions)),
        "baseline_share": summarize(np.array(baseline_shares)),
        "contribution": summarize(np.array(totals)),
        "roi": summarize(np.array(rois)),
        "share": summarize(np.array(shares)),
        "marginal_roi": summarize(np.array(marginals)),
        "response_curves": summarize(np.array(curves)),
    }


def _held_sums(p: dict, data: ModelData, i: int, first: int, end: int) -> tuple[float, float]:
    """`H[i]`, the sum of channel `i`'s shape over the periods, and `H_P[i]`, that with its variable
    at 0 in the periods `first` to `end` (MODEL.md "Results over a span")."""
    if isinstance(data, GeoData):
        return geo_post.held_sums(p, data, i, first, end)
    h = channel_shape(data, i, p["alpha"][i], p["ec"][i], p["slope"][i])
    x = data.media[:, i].copy()
    x[data.history + first : data.history + end] = 0.0
    hp = channel_shape(data, i, p["alpha"][i], p["ec"][i], p["slope"][i], x)
    return sum_from_first(list(h)), sum_from_first(list(hp))


def spans(draws: np.ndarray, data: ModelData, kpi, spend, ranges: list[tuple[int, int]]) -> list[dict]:
    """What the run says about each span (first period, number of periods) of the data (MODEL.md
    "Results over a span"), summarised over the unconstrained draws: `kpi` and `spend` (T x C)
    are the data's, unscaled; for a geo model those of the country (geo_post.national_series).
    The KPI and the share are of the recorded periods."""
    draws = np.asarray(draws, dtype=np.float64)
    kpi = np.asarray(kpi, dtype=np.float64)
    spend_all = np.asarray(spend, dtype=np.float64).reshape(data.n_times, data.n_channels)
    t, c = data.n_times, data.n_channels
    for first, periods in ranges:
        if periods < 1 or first < 0 or first + periods > t:
            raise ValueError("a span outside the data")
    per = [{"baseline": [], "within": [], "activity": [], "roi": [], "share": []} for _ in ranges]
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = decompose(theta, data)
        total = p["effect"] * data.effect_scale
        for j, (first, periods) in enumerate(ranges):
            end = first + periods
            within = np.array([sum_from_first(list(contrib[first:end, i])) for i in range(c)])
            activity = np.empty(c)
            for i in range(c):
                big, small = _held_sums(p, data, i, first, end)
                activity[i] = total[i] * (big - small) / big
            spent = np.array([sum_from_first(list(spend_all[first:end, i])) for i in range(c)])
            known = np.flatnonzero(data.recorded[first:end]) + first
            kpi_span = sum_from_first(list(kpi[known]))
            shown = np.array([sum_from_first(list(contrib[known, i])) for i in range(c)])
            per[j]["baseline"].append(sum_from_first(list(baseline[first:end])))
            per[j]["within"].append(within)
            per[j]["activity"].append(activity)
            per[j]["roi"].append(np.where(spent > 0.0, activity * data.kpi_value / np.where(spent > 0.0, spent, 1.0), math.nan))
            per[j]["share"].append(shown / kpi_span if known.size else np.full(c, math.nan))
    out = []
    for j, (first, periods) in enumerate(ranges):
        end = first + periods
        out.append(
            {
                "first": first,
                "periods": periods,
                "kpi": sum_from_first(list(kpi[first:end][data.recorded[first:end]])),
                "spend": [sum_from_first(list(spend_all[first:end, i])) for i in range(c)],
                "baseline": summarize(np.array(per[j]["baseline"])),
                "contribution": summarize(np.array(per[j]["within"]).reshape(len(draws), c)),
                "activity": summarize(np.array(per[j]["activity"]).reshape(len(draws), c)),
                "roi": summarize(np.array(per[j]["roi"]).reshape(len(draws), c)),
                "share": summarize(np.array(per[j]["share"]).reshape(len(draws), c)),
            }
        )
    return out


def _period_set(data: ModelData, spend, periods, multipliers) -> tuple[np.ndarray, np.ndarray, list[float]]:
    """The checks of a set of periods and its multipliers (MODEL.md "Response curves over
    periods"): the data's spend (T x C), the set as a mask, the multipliers as floats."""
    t, c = data.n_times, data.n_channels
    spend_all = np.asarray(spend, dtype=np.float64).reshape(t, c)
    periods = [int(p) for p in periods]
    multipliers = [float(m) for m in multipliers]
    if not periods or any(p < 0 or p >= t for p in periods):
        raise ValueError("a set of periods that is empty or reaches outside the data")
    if any(not math.isfinite(m) or m < 0.0 for m in multipliers):
        raise ValueError("a multiplier below 0 or not finite")
    inside = np.zeros(t, dtype=bool)
    inside[periods] = True
    return spend_all, inside, multipliers


def _period_channel(data: ModelData, spend_all: np.ndarray, inside: np.ndarray, i: int) -> tuple[float, float] | None:
    """The spend of channel `i` in the set and the end of the spend seen; None when it has no
    spend in the set or at all."""
    spent = sum_from_first([float(spend_all[p, i]) for p in np.flatnonzero(inside)])
    if not (spent > 0.0 and data.spend_total[i] > 0.0):
        return None
    x = geo_post.national_variable(data, i) if isinstance(data, GeoData) else data.media[data.history :, i]
    seen = float(x[inside].max())
    return spent, (float(x.max()) / seen if seen > 0.0 else math.inf)


def _period_draw(theta: np.ndarray, data: ModelData, i: int, inside: np.ndarray, spent: float, multipliers) -> tuple[list[float], list[float]]:
    """At one draw, channel `i`'s curve over the set and its next unit's return at each multiplier."""
    p = constrain(theta, data)
    inside = np.concatenate([np.zeros(data.history, dtype=bool), inside])
    if isinstance(data, GeoData):
        curve, slopes = geo_post.period_draw(p, data, i, inside, multipliers)
        return curve, [s * data.kpi_value / spent for s in slopes]
    total = p["effect"][i] * data.effect_scale[i]
    alpha, ec = p["alpha"][i], p["ec"][i]
    x = data.media[:, i]
    if data.is_straight[i]:
        big = sum_from_first(list(channel_shape(data, i, alpha, ec, p["slope"][i])))
        part = sum_from_first(list(channel_shape(data, i, alpha, ec, p["slope"][i], np.where(inside, x, 0.0))))
        return [total * m * part / big for m in multipliers], [total * part / big * data.kpi_value / spent for _ in multipliers]
    big = sum_from_first(list(hill(adstock(x, alpha, data.max_lag, data.history), ec)))
    a_out = adstock(np.where(inside, 0.0, x), alpha, data.max_lag, data.history)
    a_in = adstock(np.where(inside, x, 0.0), alpha, data.max_lag, data.history)
    zero = sum_from_first(list(hill(a_out, ec)))
    row, slope_row = [], []
    for m in multipliers:
        a = adstock(np.where(inside, m * x, x), alpha, data.max_lag, data.history)
        row.append(total * (sum_from_first(list(hill(a, ec))) - zero) / big)
        slope = sum_from_first(list(ec * a_in / (a + ec) ** 2))
        slope_row.append(total * slope / big * data.kpi_value / spent)
    return row, slope_row


def period_curves(draws: np.ndarray, data: ModelData, spend, periods, multipliers, at_draw=None) -> list[dict]:
    """The response curve of each channel over the set of periods `periods`, summarised over the
    unconstrained draws, as MODEL.md "Response curves over periods" reports it; `spend` (T x C) is
    the data's, unscaled. `at_draw` replaces _period_draw() at the draw of that number."""
    at_draw = at_draw or (lambda d, *rest: _period_draw(draws[d], data, *rest))
    draws = np.asarray(draws, dtype=np.float64)
    spend_all, inside, multipliers = _period_set(data, spend, periods, multipliers)
    out = []
    for i in range(data.n_channels):
        found = _period_channel(data, spend_all, inside, i)
        if found is None:
            continue
        spent, boundary = found
        rows = [at_draw(d, i, inside, spent, multipliers) for d in range(len(draws))]
        out.append(
            {
                "channel": i,
                "spend": spent,
                "boundary": boundary,
                "curve": summarize(np.array([r[0] for r in rows])),
                "marginal": summarize(np.array([r[1] for r in rows])),
            }
        )
    return out


def period_totals(draws: np.ndarray, data: ModelData, spend, sets, multipliers, at_draw=None) -> list[dict]:
    """What the channels with spend in each of `sets` of periods bring together at one multiplier, as
    MODEL.md "Response curves over periods", "Totals" reports it; `at_draw` as period_curves() takes it."""
    at_draw = at_draw or (lambda d, *rest: _period_draw(draws[d], data, *rest))
    draws = np.asarray(draws, dtype=np.float64)
    out = []
    for periods in sets:
        spend_all, inside, ms = _period_set(data, spend, periods, multipliers)
        paid = [(i, *found) for i in range(data.n_channels) if (found := _period_channel(data, spend_all, inside, i))]
        spent = sum_from_first([s for _, s, _ in paid])
        total, marginal = np.full((2, len(draws), len(ms)), 0.0 if paid else math.nan)
        for d in range(len(draws)):
            for i, _, _ in paid:
                curve, slope = at_draw(d, i, inside, spent, ms)
                total[d] += curve
                marginal[d] += slope
        amounts = np.array([m * spent if m * spent > 0.0 else math.nan for m in ms])
        out.append(
            {
                "channels": [i for i, _, _ in paid],
                "spend": spent,
                "boundary": min((b for _, _, b in paid), default=math.nan),
                "total": summarize(total),
                "roas": summarize(total * data.kpi_value / amounts),
                "marginal": summarize(marginal),
            }
        )
    return out


def period_trial(draws: np.ndarray, data: ModelData, spend, periods, multipliers, at_draw=None) -> dict:
    """New amounts tried over the set of periods `periods`, one multiplier per channel of the
    model, reported as MODEL.md "Response curves over periods", "Trying amounts" says; `at_draw` as
    period_curves() takes it."""
    at_draw = at_draw or (lambda d, *rest: _period_draw(draws[d], data, *rest))
    draws = np.asarray(draws, dtype=np.float64)
    if len(multipliers) != data.n_channels:
        raise ValueError("not one multiplier per channel")
    spend_all, inside, multipliers = _period_set(data, spend, periods, multipliers)
    channels = []
    totals = np.zeros(len(draws))
    present, tried = 0.0, 0.0
    for i in range(data.n_channels):
        found = _period_channel(data, spend_all, inside, i)
        if found is None:
            continue
        spent, boundary = found
        m = multipliers[i]
        present += spent
        tried += m * spent
        curve, change, marginal = [], [], []
        for d in range(len(draws)):
            (now, at), (_, slope) = at_draw(d, i, inside, spent, [1.0, m])
            curve.append(at)
            change.append(at - now)
            marginal.append(slope)
            totals[d] += at - now
        channels.append(
            {
                "channel": i,
                "spend": spent,
                "boundary": boundary,
                "multiplier": m,
                "curve": summarize(np.array(curve)),
                "change": summarize(np.array(change)),
                "marginal": summarize(np.array(marginal)),
            }
        )
    return {"channels": channels, "total": summarize(totals), "spend": present, "tried": tried}


def pooled_roi(draws: np.ndarray, data: ModelData, members) -> dict:
    """The ROI of the channels `members` taken together, per draw `sum total[c] v / sum S[c]` over
    the members with spend, both sums from the first member, summarised; not a number when no
    member has spend (MODEL.md "Layers")."""
    paid = [int(c) for c in members if data.spend_total[int(c)] > 0.0]
    if not paid:
        return summarize(np.full(len(draws), np.nan))
    spend = 0.0
    for c in paid:
        spend += float(data.spend_total[c])
    values = []
    for theta in np.asarray(draws, dtype=np.float64):
        total = constrain(theta, data)["effect"] * data.effect_scale
        value = 0.0
        for c in paid:
            value += float(total[c]) * data.kpi_value
        values.append(value / spend)
    return summarize(np.array(values))


# Budget reallocation (MODEL.md "Budget reallocation"): how far each channel's spend may move by
# default, as a share of its present spend, and the steps the budget is given out in.
REALLOCATION_RANGE = 0.3
REALLOCATION_STEPS = 1000
MAX_REALLOCATION_STEPS = 100_000


class _Curves:
    """The response curve of one channel in every draw, kept in the form a step needs: for a
    media channel its adstocked variable, `ec` and `beta`, for one whose curve is a line its total.
    Sums run from the first period and the means from the first draw, as the engine adds them."""

    def __init__(self, draws: np.ndarray, data: ModelData, channel: int) -> None:
        self.straight = bool(data.is_straight[channel])
        self.parts, self.totals = [], []
        for theta in draws:
            p = constrain(theta, data)
            total = float(p["effect"][channel] * data.effect_scale[channel])
            self.totals.append(total)
            if self.straight:
                self.parts.append((None, 0.0, total))
                continue
            a = [float(x) for x in adstock(data.media[:, channel], p["alpha"][channel], data.max_lag, data.history)]
            ec = float(p["ec"][channel])
            saturated = 0.0
            for x in a:
                saturated += x / (x + ec)
            self.parts.append((a, ec, total / saturated))

    def values(self, m: float) -> list[float]:
        """The curve at multiplier m in each draw."""
        out = []
        for a, ec, beta in self.parts:
            if a is None:
                out.append(beta * m)
                continue
            total = 0.0
            for x in a:
                scaled = m * x
                total += scaled / (scaled + ec)
            out.append(beta * total)
        return out


def _mean(values: list[float]) -> float:
    total = 0.0
    for v in values:
        total += v
    return total / len(values)


def reallocate(
    draws: np.ndarray,
    data: ModelData,
    budget: float | None = None,
    lower: np.ndarray | None = None,
    upper: np.ndarray | None = None,
    steps: int = REALLOCATION_STEPS,
    curves_of=None,
    n_channels: int | None = None,
    spend=None,
) -> dict:
    """The spend of each channel that gives the most KPI for a budget, each within `lower` to `upper`
    times its present share of it, and what it gives over the draws (MODEL.md "Budget reallocation").
    `curves_of` replaces the curves of _Curves, for the first `n_channels` channels; `spend` theirs."""
    draws = np.asarray(draws, dtype=np.float64)
    c = data.n_channels if n_channels is None else n_channels
    spend = data.spend_total[:c] if spend is None else spend
    lower = np.full(c, 1.0 - REALLOCATION_RANGE) if lower is None else np.asarray(lower, dtype=np.float64)
    upper = np.full(c, 1.0 + REALLOCATION_RANGE) if upper is None else np.asarray(upper, dtype=np.float64)
    if lower.shape != (c,) or upper.shape != (c,):
        raise ValueError("lower and upper need one bound per channel")
    for i in range(c):
        if not (0.0 <= lower[i] <= upper[i] < math.inf):
            raise ValueError(f"the bounds of channel {i} are not 0 <= lower <= upper, finite")
    if budget is not None and not (math.isfinite(budget) and budget >= 0.0):
        raise ValueError("the budget is not a finite number at or above 0")
    if not 1 <= steps <= MAX_REALLOCATION_STEPS:
        raise ValueError(f"the steps are not from 1 to {MAX_REALLOCATION_STEPS}")
    if len(draws) == 0:
        raise ValueError("there are no draws")
    moving = [i for i in range(c) if spend[i] > 0.0]
    present = 0.0
    for i in moving:
        present += spend[i]
    asked = present if budget is None else float(budget)
    # The present spend scaled to the budget: each channel's bounds follow it.
    g = asked / present if present > 0.0 else 1.0
    low = [lower[i] * (g * spend[i]) for i in range(c)]
    high = [upper[i] * (g * spend[i]) for i in range(c)]
    low_total = 0.0
    high_total = 0.0
    for i in moving:
        low_total += low[i]
        high_total += high[i]
    used = min(max(asked, low_total), high_total)
    step = (used - low_total) / steps
    taken = [0] * c

    def at(i: int, k: int) -> float:
        """Channel i's spend after k steps."""
        return low[i] + k * step

    one = geo_post.Curves if isinstance(data, GeoData) else _Curves
    curves_of = curves_of or (lambda i: one(draws, data, i))
    curves = {i: curves_of(i) for i in moving}
    current = {i: curves[i].values(at(i, 0) / spend[i]) for i in moving}

    def gain(i: int) -> float:
        ahead = curves[i].values(at(i, taken[i] + 1) / spend[i])
        return _mean([x - y for x, y in zip(ahead, current[i])])

    gains = {i: gain(i) for i in moving}
    if step > 0.0:
        for _ in range(steps):
            best = -1
            for i in moving:
                if at(i, taken[i] + 1) > high[i]:
                    continue
                if best < 0 or gains[i] > gains[best]:
                    best = i
            if best < 0:
                break
            taken[best] += 1
            current[best] = curves[best].values(at(best, taken[best]) / spend[best])
            gains[best] = gain(best)
    after = np.array([at(i, taken[i]) if spend[i] > 0.0 else 0.0 for i in range(c)])
    before_draws = np.array([(curves[i] if i in curves else curves_of(i)).totals for i in range(c)]).T
    after_draws = before_draws.copy()
    for i in moving:
        after_draws[:, i] = curves[i].values(after[i] / spend[i])
    with np.errstate(divide="ignore", invalid="ignore"):
        roi_after = np.where(after > 0.0, after_draws * data.kpi_value / after, np.nan)
    total_before = before_draws.sum(axis=1)
    total_after = after_draws.sum(axis=1)
    return {
        "budget": used,
        "spend_before": spend.copy(),
        "spend_after": after,
        "steps_taken": taken,
        "contribution_before": summarize(before_draws),
        "contribution_after": summarize(after_draws),
        "roi_after": summarize(roi_after),
        "total_before": summarize(total_before),
        "total_after": summarize(total_after),
        "uplift": summarize(total_after - total_before),
    }


class _PeriodCurves:
    """_Curves over the set of periods `inside`, read from period_curves()'s `at_draw`."""

    def __init__(self, at_draw, n_draws: int, channel: int, inside: np.ndarray, paid: bool) -> None:
        self.values = lambda m: [at_draw(d, channel, inside, 1.0, [m])[0][0] for d in range(n_draws)]
        self.totals = self.values(1.0) if paid else [0.0] * n_draws


def reallocate_periods(draws: np.ndarray, data: ModelData, spend, periods, at_draw=None, n_channels: int | None = None, **asked) -> dict:
    """reallocate() over the set of periods `periods` (MODEL.md "Budget reallocation", "Over a set of
    periods"), with the end of the spend seen of each channel; `at_draw` as period_curves() takes it."""
    at_draw = at_draw or (lambda d, *rest: _period_draw(draws[d], data, *rest))
    spend_all, inside, _ = _period_set(data, spend, periods, [])
    if len(set(periods)) != len(periods):
        raise ValueError("a period is given twice")
    found = [_period_channel(data, spend_all, inside, i) for i in range(data.n_channels if n_channels is None else n_channels)]
    curves_of = lambda i: _PeriodCurves(at_draw, len(draws), i, inside, found[i] is not None)  # noqa: E731
    spent = np.array([0.0 if f is None else f[0] for f in found])
    got = reallocate(draws, data, **asked, curves_of=curves_of, n_channels=len(found), spend=spent)
    return {**got, "boundary": np.array([math.nan if f is None else f[1] for f in found])}


def future_base_design(
    n_times: int,
    config: dict,
    horizon: int,
    controls: list[np.ndarray],
    planned: list[np.ndarray | None],
) -> tuple[np.ndarray, list[int]]:
    """The baseline columns of the `horizon` periods after `n_times` (MODEL.md "Forecast"): the rows
    (horizon x K) and the controls assumed at their mean, including any past the end of
    `planned`. A control of a geo model with a series per geo (G x T) can only be at its mean."""
    if horizon < 0:
        raise ValueError("the horizon is negative")
    if len(planned) > len(controls):
        raise ValueError(f"the plan of control {len(controls)} has no control")
    planned = list(planned) + [None] * (len(controls) - len(planned))
    t = np.arange(n_times, n_times + horizon, dtype=np.float64)
    knots = np.zeros((horizon, config["n_knots"]))
    knots[:, -1] = 1.0
    cols = [knots]
    for k in range(1, config["fourier_order"] + 1):
        angle = 2.0 * math.pi * k * t / config["period"]
        cols.append(np.column_stack([np.sin(angle), np.cos(angle)]))
    cols.append(weekday_design(horizon, first_weekday(config), n_times))
    assumed = []
    for j, (history, future) in enumerate(zip(controls, planned)):
        if future is None:
            assumed.append(j)
            cols.append(np.zeros((horizon, 1)))
            continue
        history = np.asarray(history, dtype=np.float64)
        if history.ndim != 1:
            raise ValueError(f"control {j} has a series per geo: a plan for the country cannot hold it")
        future = np.asarray(future, dtype=np.float64)
        if future.shape != (horizon,) or not np.all(np.isfinite(future)):
            raise ValueError(f"the plan of control {j} is not {horizon} finite numbers")
        cols.append(standardize_like(future, history)[:, None])
    return np.column_stack(cols), assumed


def plan_parts(
    p: dict, data: ModelData, future_base: np.ndarray, scaled: np.ndarray, frequency: np.ndarray | None
) -> tuple[np.ndarray, np.ndarray]:
    """The baseline (H) and each channel's contribution (H x C) over the periods of a plan, in KPI
    units, under the constrained parameters `p`: `scaled` (H x C) is the planned variable over
    the channel's median (MODEL.md "Forecast")."""
    if isinstance(data, GeoData):
        return geo_post.plan_parts(p, data, future_base, scaled, frequency)
    horizon, c = future_base.shape[0], data.n_channels
    baseline = future_base @ p["b"] * data.y_std + data.y_mean
    contrib = np.empty((horizon, c))
    for i in range(c):
        x = np.concatenate([data.media[:, i], scaled[:, i]])
        f = np.concatenate([data.frequency[:, i], frequency[:, i]]) if data.is_rf[i] else None
        h = channel_shape(data, i, p["alpha"][i], p["ec"][i], p["slope"][i], x, f)
        total = p["effect"][i] * data.effect_scale[i]
        contrib[:, i] = total * h[data.n_times :] / h[: data.n_times].sum()
    return baseline, contrib


def check_plan(
    data: ModelData, future_base: np.ndarray, media: np.ndarray, frequency: np.ndarray | None
) -> np.ndarray | None:
    """Raises on a plan `forecast` refuses (MODEL.md "Forecast"); returns the frequency as an array."""
    horizon = future_base.shape[0]
    c = data.n_channels
    if media.shape != (horizon, c) or not np.all(np.isfinite(media)) or bool(np.any(media < 0.0)):
        raise ValueError("the plan needs, per channel, a variable that is not negative in every period")
    if data.n_rf > 0:
        frequency = np.asarray(frequency, dtype=np.float64)
        if frequency.shape != (horizon, c) or not np.all(np.isfinite(frequency[:, data.is_rf])) or bool(
            np.any(frequency[:, data.is_rf] < 0.0)
        ):
            raise ValueError("the plan needs the frequency of every reach-and-frequency channel")
    if future_base.shape[1] != data.n_base:
        raise ValueError("future_base must have the columns of the baseline")
    return frequency


def _noise_scales(p: dict, data: ModelData) -> list[float]:
    """The standard deviation of the observation noise in KPI units, `sigma sd(y)`: one, or one per
    geo of a geo model."""
    if isinstance(data, GeoData):
        return [float(v) for v in geo_post.noise_scales(p, data)]
    return [float(p["sigma"][0]) * data.y_std]


def _national_only(data: ModelData, what: str) -> None:
    """Raises for a geo model, which `what` does not take (MODEL.md "Results of a geo model")."""
    if isinstance(data, GeoData):
        raise ValueError(f"{what} is of a national model")


def forecast(
    draws: np.ndarray,
    data: ModelData,
    future_base: np.ndarray,
    media: np.ndarray,
    frequency: np.ndarray | None = None,
    noise_seed: int | None = None,
) -> dict:
    """The KPI over the periods of a plan (MODEL.md "Forecast"): `future_base` (H x K) from
    future_base_design(), `media` (H x C) each channel's planned variable in the data's units,
    `frequency` (H x C) read in the reach-and-frequency channels. Summarised over the draws."""
    draws = np.asarray(draws, dtype=np.float64)
    future_base = np.asarray(future_base, dtype=np.float64)
    media = np.asarray(media, dtype=np.float64)
    horizon = future_base.shape[0]
    frequency = check_plan(data, future_base, media, frequency)
    scaled = media / data.media_median
    rng = None if noise_seed is None else Rng(noise_seed, 0)
    baselines, contributions, expected, predicted = [], [], [], []
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = plan_parts(p, data, future_base, scaled, frequency)
        fit = baseline + contrib.sum(axis=1)
        baselines.append(baseline)
        contributions.append(contrib)
        expected.append(fit)
        if rng is not None:
            drawn = fit.copy()
            for noise in _noise_scales(p, data):
                for h in range(horizon):
                    drawn[h] += noise * rng.normal()
            predicted.append(drawn)
    contributions = np.array(contributions)
    expected = np.array(expected)
    out = {
        "baseline": summarize(np.array(baselines)),
        "contributions": summarize(contributions),
        "expected": summarize(expected),
        "channel_totals": summarize(contributions.sum(axis=1)),
        "uplift": summarize(contributions.sum(axis=(1, 2))),
        "expected_total": summarize(expected.sum(axis=1)),
    }
    if rng is not None:
        predicted = np.array(predicted)
        out["predicted"] = summarize(predicted)
        out["predicted_total"] = summarize(predicted.sum(axis=1))
    return out


# Evaluation of an event (MODEL.md "Evaluation of an event"): the days whose mean spend is the
# pace of the advertising, and the most check windows.
EVENT_PACE_DAYS = 56
EVENT_CHECKS = 4


def event_pace(x, start: int) -> float:
    """The pace of a channel's variable before day `start`: its mean over the EVENT_PACE_DAYS days
    before it (all of them when fewer), the sum from the first day; 0 with no day before."""
    days = [float(v) for v in x[max(0, start - EVENT_PACE_DAYS) : start]]
    return sum_from_first(days) / len(days) if days else 0.0


def check_windows(start: int, length: int, declared: list[tuple[int, int]], periods_per_year: float) -> list[int]:
    """The first days of the check windows of the event of `length` days from day `start`
    (MODEL.md "Evaluation of an event"): up to EVENT_CHECKS, the latest first, each with at least
    P days before it and clear of the `declared` periods (first day, number of days)."""
    if length < 1:
        raise ValueError("an event of no days")
    whole = int(math.floor(periods_per_year))
    out = []
    end = start
    while len(out) < EVENT_CHECKS and end - length >= whole:
        a = end - length
        clash = [first for first, days in declared if first < a + length and a < first + days]
        if clash:
            end = min(clash)
            continue
        out.append(a)
        end = a
    return out


def event_effect(
    draws: np.ndarray,
    data: ModelData,
    future_base: np.ndarray,
    media: np.ndarray,
    frequency: np.ndarray | None,
    actual,
    segments: list[tuple[int, int]],
    noise_seed: int,
) -> list[dict]:
    """The multiplier and the uplift of each segment (first day, number of days) of the plan
    (MODEL.md "Evaluation of an event"): per draw the predicted KPI as forecast() draws it, summed
    over the segment's days, against the `actual` KPI of those days. Summarised over the draws."""
    _national_only(data, "the evaluation of an event")
    draws = np.asarray(draws, dtype=np.float64)
    future_base = np.asarray(future_base, dtype=np.float64)
    media = np.asarray(media, dtype=np.float64)
    horizon = future_base.shape[0]
    frequency = check_plan(data, future_base, media, frequency)
    actual = [float(v) for v in actual]
    if len(actual) != horizon or not all(math.isfinite(v) for v in actual):
        raise ValueError(f"the actual KPI is not {horizon} finite numbers")
    for first, days in segments:
        if days < 1 or first < 0 or first + days > horizon:
            raise ValueError("a segment outside the plan")
    scaled = media / data.media_median
    rng = Rng(noise_seed, 0)
    baselines = [[] for _ in segments]
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = plan_parts(p, data, future_base, scaled, frequency)
        fit = baseline + contrib.sum(axis=1)
        noise = float(p["sigma"][0]) * data.y_std
        predicted = [fit[h] + noise * rng.normal() for h in range(horizon)]
        for j, (first, days) in enumerate(segments):
            baselines[j].append(sum_from_first(predicted[first : first + days]))
    out = []
    for j, (first, days) in enumerate(segments):
        a = sum_from_first(actual[first : first + days])
        b = np.array(baselines[j])
        baseline = summarize(b)
        out.append(
            {
                "first": first,
                "days": days,
                "actual": a,
                "baseline": baseline,
                "multiplier": event_multiplier(a, b, baseline),
                "uplift": summarize(a - b),
            }
        )
    return out


def event_multiplier(actual: float, b: np.ndarray, baseline: dict) -> dict:
    """The summary of the multiplier `actual / B` from the draws `b` of the baseline and their
    summary (MODEL.md "Evaluation of an event"): its quantiles from the baseline's, the 95% point
    infinite when the baseline's 5% point is not above 0 but its median is."""
    b05, b50, b95 = float(baseline["q05"]), float(baseline["q50"]), float(baseline["q95"])
    nan = math.nan
    if b05 > 0.0:
        low, high = actual / b95, actual / b05
        mean = float(np.mean(actual / b)) if bool(np.all(b > 0.0)) else nan
        return {"mean": mean, "q05": min(low, high), "q50": actual / b50, "q95": max(low, high)}
    if b50 > 0.0 and actual > 0.0:
        return {"mean": nan, "q05": actual / b95, "q50": actual / b50, "q95": math.inf}
    return {"mean": nan, "q05": nan, "q50": nan, "q95": nan}


# Next move (MODEL.md "Next move"): KPIs simulated per plan, and the quantiles of the width.
NEXT_MOVE_REPLICATIONS = 30
NEXT_MOVE_LOW, NEXT_MOVE_HIGH = 0.05, 0.95


def weighted_quantile(x: list[float], c: list[float], p: float) -> float:
    """The quantile `p` of sorted values `x` whose cumulative weights at their midpoints are `c`
    (MODEL.md "Next move")."""
    if p <= c[0]:
        return x[0]
    for j in range(1, len(x)):
        if c[j] >= p:
            return x[j - 1] + (x[j] - x[j - 1]) * (p - c[j - 1]) / (c[j] - c[j - 1])
    return x[-1]


def weighted_log_width(values: np.ndarray, weights: np.ndarray, order: np.ndarray | None = None) -> float:
    """q(0.95) - q(0.05) of the logs of positive `values` under `weights` (MODEL.md "Next move");
    `order` the ascending order of the values, ties in the order of the draws, when known."""
    if order is None:
        order = np.argsort(values, kind="stable")
    x = [math.log(float(values[i])) for i in order]
    total = sum_from_first([float(weights[i]) for i in order])
    c, run = [], 0.0
    for i in order:
        w = float(weights[i]) / total
        run += w
        c.append(run - 0.5 * w)
    return weighted_quantile(x, c, NEXT_MOVE_HIGH) - weighted_quantile(x, c, NEXT_MOVE_LOW)


def next_move(
    draws: np.ndarray,
    data: ModelData,
    future_base: np.ndarray,
    media: np.ndarray,
    frequency: np.ndarray | None = None,
    seed: int = 0,
    replications: int = NEXT_MOVE_REPLICATIONS,
) -> dict:
    """How much the interval of each channel's effect would narrow if the plan's periods were
    observed (MODEL.md "Next move"): per channel the mean over the replications of the ratio of
    the weighted log width after to the width before, and the median effective draws."""
    _national_only(data, "a next move")
    draws = np.asarray(draws, dtype=np.float64)
    future_base = np.asarray(future_base, dtype=np.float64)
    media = np.asarray(media, dtype=np.float64)
    n = draws.shape[0]
    if n < 1:
        raise ValueError("next_move needs at least one draw")
    if replications < 1:
        raise ValueError("next_move needs at least one replication")
    horizon = future_base.shape[0]
    frequency = check_plan(data, future_base, media, frequency)
    scaled = media / data.media_median
    means, noise, totals = [], [], []
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = plan_parts(p, data, future_base, scaled, frequency)
        means.append([float(baseline[h]) + sum_from_first([float(v) for v in contrib[h]]) for h in range(horizon)])
        noise.append(float(p["sigma"][0]) * data.y_std)
        totals.append(p["effect"] * data.effect_scale)
    totals = np.array(totals)
    c = data.n_channels
    orders = [np.argsort(totals[:, i], kind="stable") for i in range(c)]
    equal = np.full(n, 1.0 / n)
    before = [weighted_log_width(totals[:, i], equal, orders[i]) for i in range(c)]
    rng = Rng(seed, 0)
    ratios = [[] for _ in range(c)]
    ess = []
    for _ in range(replications):
        k = min(int(rng.uniform() * n), n - 1)
        y = [means[k][h] + noise[k] * rng.normal() for h in range(horizon)]
        logl = []
        for d in range(n):
            ss = 0.0
            for h in range(horizon):
                z = (y[h] - means[d][h]) / noise[d]
                ss += z * z
            logl.append(-0.5 * ss - horizon * math.log(noise[d]))
        top = max(logl)
        w = [math.exp(v - top) for v in logl]
        cap = sum_from_first(w) / n * math.sqrt(n)
        w = [min(v, cap) for v in w]
        sw = sum_from_first(w)
        ess.append(sw * sw / sum_from_first([v * v for v in w]))
        for i in range(c):
            ratios[i].append(weighted_log_width(totals[:, i], np.array(w), orders[i]) / before[i] if before[i] > 0.0 else math.nan)
    return {
        "ratio": [sum_from_first(r) / replications for r in ratios],
        "effective_draws": float(np.median(ess)),
        "draws": n,
    }


# One period in HOLDOUT_DIVISOR, rounded up, is held out at the end (MODEL.md "Model comparison").
HOLDOUT_DIVISOR = 10


def holdout_length(recorded) -> int:
    """The number of last periods held out, which hold ceil(T_R / HOLDOUT_DIVISOR) of the T_R periods
    `recorded` and start with one of them."""
    known = np.flatnonzero(recorded)
    return len(recorded) - int(known[-((known.size + HOLDOUT_DIVISOR - 1) // HOLDOUT_DIVISOR)])


def fitted(draws: np.ndarray, data: ModelData) -> np.ndarray:
    """In each period the mean over the draws of the expected KPI, baseline plus contributions."""
    fits = []
    for theta in np.asarray(draws, dtype=np.float64):
        baseline, contrib = decompose(theta, data)
        fits.append(baseline + contrib.sum(axis=1))
    return summarize(np.array(fits))["mean"]


def fit_metrics(actual: np.ndarray, fitted: np.ndarray) -> dict:
    """R², MAPE (over the periods where the KPI is not 0, with the number left out) and wMAPE,
    as fractions (MODEL.md "Model comparison"). Sums run from the first period."""
    y = [float(v) for v in actual]
    f = [float(v) for v in fitted]
    if len(y) != len(f):
        raise ValueError("actual and fitted must have the same length")
    n = len(y)
    mean = math.nan if n == 0 else sum_from_first(y) / n
    residual = sum_from_first([(a - b) ** 2 for a, b in zip(y, f)])
    spread = sum_from_first([(a - mean) ** 2 for a in y])
    errors = [abs(a - b) / abs(a) for a, b in zip(y, f) if a != 0.0]
    absolute = sum_from_first([abs(a) for a in y])
    return {
        "r2": 1.0 - residual / spread if spread > 0.0 and not is_constant(y) else math.nan,
        "mape": sum_from_first(errors) / len(errors) if errors else math.nan,
        "mape_excluded": n - len(errors),
        "wmape": sum_from_first([abs(a - b) for a, b in zip(y, f)]) / absolute if absolute > 0.0 else math.nan,
    }
