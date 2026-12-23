"""Synthetic trials with a known truth for the measurements of bench/decisions/: weekly and layered
datasets, days with an event, and controls made from the KPI. None copies a real dataset."""

from __future__ import annotations

import datetime as dt
import math

import numpy as np

import model_reference as model
import post_reference as post
import transform_reference as transform
from synthetic import WEEKS_PER_YEAR, spread

# --- Trials of the labels: a large and a small effect of advertising, a few seeds of each ---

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


def trial_peaks(kind: str, t: int | None = None) -> np.ndarray:
    """The periods of the recurring peaks of the trials of type `kind`: 1 in a peak, else 0, whether
    or not the type's KPI rises in them; over the first `t` periods, or the trial's own."""
    per_year = TRIAL_KINDS[kind]["per_year"]
    t = TRIAL_KINDS[kind]["periods"] if t is None else t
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
    peak = trial_peaks(kind, t)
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
        unit[:, c] = spread(shape, _TRIAL_ROI_WEIGHTS[c] * spend[:, c].sum())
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
    peak = trial_peaks(kind, t + horizon)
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
        unit[:, m] = spread(shape, _TRIAL_ROI_WEIGHTS[g] * earns * spend[:, m].sum())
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


# --- Trials of the evaluation of an event (bench/decisions/event.mjs) ---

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


# --- Controls that are the KPI again: units sold beside sales, say ---

# The correlations of such a control with the KPI, about.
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
