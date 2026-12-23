"""The goldens of a model of days and of the evaluation of an event."""

from __future__ import annotations

import datetime as dt
import math

import numpy as np

import post_reference as post
import reliability_reference as reliability
import transform_reference as transform
import trials
from dataset_models import base_design, model_data
from goldens_common import FORECAST_NOISE_SEED, FORECAST_SEED, N_POINTS, density_points, draws_near_start, nan_to_none
from synthetic import fixture_config

# DAILY_DAYS days of an event trial from its day DAILY_FIRST (a Thursday), with every kind of
# baseline column.
DAILY_TRIAL = ("base", "large", 0)
DAILY_FIRST = 3
DAILY_DAYS = 120
DAILY_CONFIG = {"n_knots": 2, "fourier_order": 2}
DAILY_HORIZON = 10
# weekday_design(n_times, first_weekday, start) on short spans, the start past the end of the data.
DAILY_WEEKDAYS = ((9, transform.NO_WEEKDAY, 0), (9, 0, 0), (9, 3, 0), (10, 6, 0), (8, 5, 120))


def daily_config(dates: list[str]) -> dict:
    """The baseline of the models of `dates`: DAILY_CONFIG and the seasonal prior of the datasets."""
    first = dt.date.fromisoformat(dates[0]).weekday()
    return {**fixture_config(DAILY_DAYS, 365.25), **DAILY_CONFIG, "first_weekday": first}


def daily_golden() -> dict:
    """A model of days with and without its channel (MODEL.md "Baseline", "No channels"): its design,
    its density and a forecast."""
    trial = trials.event_trial(*DAILY_TRIAL)
    days = slice(DAILY_FIRST, DAILY_FIRST + DAILY_DAYS)
    dates = trial["dates"][days]
    config = daily_config(dates)
    kpi = np.asarray(trial["kpi"][days], dtype=np.float64)
    spend = np.asarray(trial["spend"][days], dtype=np.float64)[:, None]
    rng = np.random.default_rng(FORECAST_SEED)
    models = {}
    for name, channels in (("no_channels", spend[:, :0]), ("one_channel", spend)):
        dataset = {"name": name, "dates": dates, "kpi": kpi, "spend": channels, "controls": {}, "config": config}
        data = model_data(dataset)
        points = density_points(draws_near_start(rng, data, N_POINTS), data)
        draws = draws_near_start(rng, data)
        h = DAILY_HORIZON
        base, assumed = post.future_base_design(data.n_times, config, h, [], [])
        media = np.full((h, channels.shape[1]), float(channels[-28:].mean()) if channels.shape[1] else 0.0)
        got = post.forecast(draws, data, base, media, None, FORECAST_NOISE_SEED)
        models[name] = {
            "base_columns": base_design(dataset)[1],
            "base": data.base.T.tolist(),
            "coef_sd": data.coef_sd.tolist(),
            "n_channels": data.n_channels,
            "n_params": data.n_params,
            "points": points,
            "forecast": nan_to_none({"draws": draws.tolist(), "media": media.T.tolist(), "noise_seed": FORECAST_NOISE_SEED, "future_base": base, "assumed": assumed, **got}),
        }
    return {
        "weekday_design": [
            {"n_times": n, "first_weekday": w, "start": start, "columns": transform.weekday_design(n, w, start).T.tolist()} for n, w, start in DAILY_WEEKDAYS
        ],
        "dataset": {"trial": list(DAILY_TRIAL), "first_day": DAILY_FIRST, "dates": dates, "kpi": kpi.tolist(), "spend": spend[:, 0].tolist(), "config": config},
        "models": models,
    }


# The evaluation of an event (MODEL.md "Evaluation of an event"): the model of daily.json with its
# channel, an event of EVENT_DAYS days after the data and EVALUATED_AFTER days after it, its actual KPI
# the trial's own days, and the label of an event on cases of the rule.
EVENT_DAYS = 14
EVALUATED_AFTER = 7
EVENT_DECLARED = ((700, 7), (690, 3))
EVENT_LABELS = (
    (730, [(0.95, 1.05)] * 4, False),
    (364, [], False),
    (400, [], False),
    (730, [(1.11, 1.3), (0.95, 1.05)], False),
    (730, [(0.7, 0.89), (1.11, 1.3), (0.95, 1.05)], False),
    (730, [(1.1, 1.3), (0.7, 0.9)], False),
    (730, [(math.nan, math.nan), (0.95, 1.05)], False),
    (730, [(0.8, 1.2)] * 4, False),
    (730, [(0.8, 1.0), (0.8, 1.2)], False),
    (730, [(0.8, 1.01), (0.7, 5.0)], False),
    (730, [(0.5, 0.8), (1.2, 1.9)], False),
    (730, [(1.2, 1.4), (0.6, 1.5)], False),
    (364, [(0.6, 1.5)], False),
    (730, [(0.95, 1.05)] * 4, True),
    (364, [], True),
)


def event_golden() -> dict:
    trial = trials.event_trial(*DAILY_TRIAL)
    days = slice(DAILY_FIRST, DAILY_FIRST + DAILY_DAYS)
    config = daily_config(trial["dates"][days])
    kpi = np.asarray(trial["kpi"], dtype=np.float64)
    spend = np.asarray(trial["spend"], dtype=np.float64)
    dataset = {"name": "event", "dates": trial["dates"][days], "kpi": kpi[days], "spend": spend[days][:, None], "controls": {}, "config": config}
    data = model_data(dataset)
    rng = np.random.default_rng(FORECAST_SEED)
    draws = draws_near_start(rng, data)
    h = EVENT_DAYS + EVALUATED_AFTER
    end = DAILY_FIRST + DAILY_DAYS
    pace = post.event_pace(spend[DAILY_FIRST:end], DAILY_DAYS)
    base, _ = post.future_base_design(data.n_times, config, h, [], [])
    media = np.full((h, 1), pace)
    actual = kpi[end : end + h]
    segments = [(0, EVENT_DAYS), (EVENT_DAYS, EVALUATED_AFTER)]
    found = post.event_effect(draws, data, base, media, None, actual, segments, FORECAST_NOISE_SEED)
    return nan_to_none(
        {
            "pace_days": post.EVENT_PACE_DAYS,
            "pace": pace,
            "draws": draws.tolist(),
            "media": media[:, 0].tolist(),
            "noise_seed": FORECAST_NOISE_SEED,
            "future_base": base,
            "actual": actual.tolist(),
            "segments": [list(seg) for seg in segments],
            "segments_found": found,
            "check_windows": [
                {"start": a, "length": n, "declared": [list(p) for p in declared], "starts": post.check_windows(a, n, list(declared), 365.25)}
                for a, n, declared in ((730, 14, ()), (393, 14, ()), (378, 14, ()), (730, 14, EVENT_DECLARED), (60, 7, ()), (730, 14, ((-5, 720),)))
            ],
            "labels": [
                {"n_times": t, "checks": [list(c) for c in checks], "kpi_like": kpi_like, "label": label, "flags": flags, "off": off}
                for t, checks, kpi_like in EVENT_LABELS
                for label, flags, off in [reliability.event_label(t, 365.25, checks, kpi_like)]
            ],
        }
    )
