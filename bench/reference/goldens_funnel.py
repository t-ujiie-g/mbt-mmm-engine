"""The goldens of a full funnel, and of media before the KPI."""

from __future__ import annotations

import numpy as np

import funnel_reference as funnel
import geo_post_reference as geo_post
import geo_reference as geo
import model_reference as model
import post_reference as post
import synthetic
import synthetic_funnel
from dataset_files import GEO_DATASETS, read_csv, read_geo_csv
from dataset_models import geo_model_data, geo_national_plan, model_of, with_history
from goldens_common import MULTIPLIERS, POINT_SEED, density_points, draws_near_start, nan_to_none
from goldens_geo import GEO_NOISE_SEED, GEO_PERIOD_MULTIPLIERS, GEO_RESULTS_DRAWS, GEO_TRIAL, geo_data_flags, geo_forecast_case, period_sets
from goldens_model import quick_golden

# funnel.json: the models of the full-funnel datasets, with their inputs, at a few points.
FUNNEL_DATASETS = (synthetic_funnel.funnel_weekly, synthetic_funnel.funnel_geo)
FUNNEL_POINTS = 3


def funnel_golden(dataset: dict) -> list[dict]:
    """The outcome model of a full-funnel dataset, then each mediator's: the inputs, the log density
    and gradient at points around the start with the parameters there, and the results of the
    country at the first point. What is not a number is null: the `ec` of a linear channel."""
    return [funnel_model_golden(inputs) for inputs in synthetic_funnel.funnel_inputs(dataset)]


def funnel_model_golden(inputs: dict) -> dict:
    """One of the models of funnel_golden()."""
    data = geo_model_data(inputs)
    rng = np.random.default_rng(POINT_SEED)
    thetas = draws_near_start(rng, data, FUNNEL_POINTS)
    points = [{**point, "ec": geo.constrain(theta, data)["ec"]} for point, theta in zip(density_points(thetas, data), thetas)]
    theta = thetas[0]
    baseline, contrib = post.decompose(theta, data)
    channels = range(data.n_channels)
    keys = ("name", "geos", "population", "kpi", "channels", "specs", "kpi_value", "spend", "media", "frequency")
    return nan_to_none(
        {
            "inputs": {**{key: inputs[key] for key in keys}, "controls": list(inputs["controls"].values())},
            "n_params": data.n_params,
            "n_ec": data.n_ec,
            "start": geo.quick_start(data),
            "points": points,
            "baseline": baseline,
            "contributions": contrib.T,
            "multipliers": MULTIPLIERS,
            "response_curves": [post.response_curve(theta, data, c, np.array(MULTIPLIERS)) for c in channels],
            "marginal_roi": [post.marginal_roi(theta, data, c) for c in channels],
        }
    )


# funnel_results.json: what those models say together (MODEL.md "Results of a full funnel"), also with
# media before the KPI; a holdout is given the data's last weeks again as what happened after it.
FUNNEL_CASES = ((synthetic_funnel.funnel_weekly, 0), (synthetic_funnel.funnel_weekly, 10), (synthetic_funnel.funnel_geo, 0), (synthetic_funnel.funnel_geo, 10))
FUNNEL_SEED = 31
FUNNEL_DRAWS = 5
FUNNEL_SPANS = ((0, 94), (30, 13))
FUNNEL_PERIOD_SETS = (("whole", list(range(94))), ("apart", [0, 1, 40, 41]))
FUNNEL_HORIZON = 6
FUNNEL_NOISE_SEED = 7
FUNNEL_NEXT_MOVE_DRAWS = 100
FUNNEL_NEXT_MOVE_WIDTH = 0.05


def funnel_results_golden(make, weeks: int) -> dict:
    """The results of a full-funnel dataset without the KPI of its first `weeks`, over a few points of
    each model around the centre of its priors."""
    dataset = make()
    inputs = synthetic_funnel.funnel_inputs(dataset)
    if weeks:
        inputs = [with_history({**its, "dates": dataset["dates"]}, weeks) for its in inputs]
    models = synthetic_funnel.joined_models(dataset, inputs)
    every, c = [models.outcome, *(m.data for m in models.mediators)], models.n_channels
    rng = np.random.default_rng(FUNNEL_SEED)
    draws, *mediators = [np.array([geo.quick_start(data) + rng.normal(0.0, 0.4, data.n_params) for _ in range(FUNNEL_DRAWS)]) for data in every]
    run = (draws, mediators, models)
    country = lambda its, key: np.column_stack([geo_post.national_series(x) for x in its[key]])  # noqa: E731
    kpi, spend = geo_post.national_series(inputs[0]["kpi"]), country(inputs[0], "spend")[:, :c]
    controls = list(inputs[0]["controls"].values())
    base, _ = post.future_base_design(len(kpi), inputs[0]["config"], FUNNEL_HORIZON, controls, [None] * len(controls))
    media, frequency = [x[:, :c] for x in geo_national_plan(inputs[0], -FUNNEL_HORIZON)]
    media = 1.1 * media
    golden = {
        "dataset": make.__name__,
        "weeks_before": weeks,
        "moved_by": [m.moved_by for m in models.mediators],
        "draws": [draws, *mediators],
        "multipliers": MULTIPLIERS,
        "results": funnel.results(*run, np.array(MULTIPLIERS)),
        "pooled_roi": [{"members": m, "roi": funnel.pooled_roi(*run, m)} for m in ([0, 2], list(range(c)))],
        "spans": funnel.spans(*run, kpi, spend, list(FUNNEL_SPANS)),
        "period_multipliers": list(GEO_PERIOD_MULTIPLIERS),
        "period_sets": [
            {
                "name": name,
                "periods": periods,
                "channels": funnel.period_curves(*run, spend, periods, GEO_PERIOD_MULTIPLIERS),
                "trial": {"multipliers": list(GEO_TRIAL[:c]), **funnel.period_trial(*run, spend, periods, GEO_TRIAL[:c])},
            }
            for name, periods in FUNNEL_PERIOD_SETS
        ],
        "reallocation": [{"name": "defaults", **funnel.reallocate(*run)}],
        "plan": {"future_base": base, "media": media, "frequency": frequency, "noise_seed": FUNNEL_NOISE_SEED},
        "forecast": funnel.forecast(*run, base, media, frequency, noise_seed=FUNNEL_NOISE_SEED),
        "held_out": funnel.held_out(*run, [last_weeks_again(its, data) for its, data in zip(inputs, every)]),
    }
    if not isinstance(models.outcome, geo.GeoData) and not weeks:
        near = [geo.quick_start(data) + rng.normal(0.0, FUNNEL_NEXT_MOVE_WIDTH, (FUNNEL_NEXT_MOVE_DRAWS, data.n_params)) for data in every]
        golden["next_move"] = {"points": near, "seed": FUNNEL_NOISE_SEED, **funnel.next_move(near[0], near[1:], models, base, media, frequency, seed=FUNNEL_NOISE_SEED)}
    return nan_to_none(golden)


def last_weeks_again(inputs: dict, data: model.ModelData) -> funnel.Later:
    """The last FUNNEL_HORIZON weeks of the inputs of a model as what happened after its data."""
    last = lambda x: np.asarray(x)[..., -FUNNEL_HORIZON:]  # noqa: E731
    controls = list(inputs["controls"].values())
    planned = [] if isinstance(data, geo.GeoData) else [last(x) for x in controls]
    of_columns = controls if planned else []
    base, _ = post.future_base_design(data.n_times, inputs["config"], FUNNEL_HORIZON, of_columns, planned)
    media, frequency = [last(x) for x in inputs["media"]], [None if f is None else last(f) for f in inputs["frequency"]]
    if isinstance(data, geo.GeoData):
        return geo_post.happened(data, base, controls, {"controls": [last(x) for x in controls], "media": media, "frequency": frequency})
    times = [np.zeros(FUNNEL_HORIZON) if f is None else f for f in frequency]
    return funnel.planned(data, base, np.column_stack(media), np.column_stack(times))


# history.json: datasets whose first weeks lose their KPI, more of them than max_lag so that the
# model cuts the media kept (MODEL.md "Media before the KPI"); the geos' first control per capita.
HISTORY_DATASETS = ("weekly_3ch", "weekly_mixed", "geo_small", "geo_skewed")
HISTORY_WEEKS = 10
HISTORY_SEED = 23
HISTORY_POINTS = 3
HISTORY_SPANS = ((0, 94), (0, 3), (30, 13))
HISTORY_PERIOD_SETS = (("whole", list(range(94))), ("first", list(range(5))), ("apart", [0, 1, 40, 41]))


def history_dataset(name: str) -> dict:
    """A dataset of history.json, read from its file and cut."""
    of_geos = {make.__name__: make for make in GEO_DATASETS}
    if name in of_geos:
        cut = with_history(read_geo_csv(of_geos[name]()), HISTORY_WEEKS)
        return {**cut, "per_capita": [k == 0 for k in range(len(cut["controls"]))]}
    return with_history(read_csv(getattr(synthetic, name)()), HISTORY_WEEKS)


def history_golden(name: str) -> dict:
    """A model with media before the KPI: how it reads the dataset, its log density and gradient, its
    quick estimate, and what post reports over GEO_RESULTS_DRAWS points."""
    rng = np.random.default_rng(HISTORY_SEED)
    dataset = history_dataset(name)
    of_geos = "geos" in dataset
    data = model_of(dataset)
    points = density_points(draws_near_start(rng, data, HISTORY_POINTS), data)
    draws = draws_near_start(rng, data, GEO_RESULTS_DRAWS)
    kpi = geo_post.national_series(dataset["kpi"])
    spend = np.column_stack([geo_post.national_series(x) for x in dataset["spend"]]) if of_geos else dataset["spend"]
    quick = quick_golden(dataset)
    if quick["stop"] == "iterations":  # short of the mode, where it ends depends on the last bits
        quick = {key: quick[key] for key in ("start", "path", "stop")}
    golden = {
        "config": dataset["config"],
        "weeks_before": HISTORY_WEEKS,
        "history": data.history,
        "per_capita": dataset.get("per_capita", []),
        "media_medians": data.media_median,
        "points": points,
        "quick": quick,
        "draws": draws,
        "multipliers": MULTIPLIERS,
        "results": post.results(draws, data, np.array(MULTIPLIERS)),
        "spans": post.spans(draws, data, kpi, spend, list(HISTORY_SPANS)),
        "period_multipliers": list(GEO_PERIOD_MULTIPLIERS),
        "period_sets": period_sets(draws, data, spend, HISTORY_PERIOD_SETS),
        "reallocation": [{"name": "defaults", **post.reallocate(draws, data)}],
        "forecast": [geo_forecast_case("controls_at_mean", dataset, data, draws, [None] * len(dataset["controls"]), GEO_NOISE_SEED)],
        **({"data_flags": geo_data_flags(dataset, data)} if of_geos else {}),
    }
    return nan_to_none(golden)
