"""The goldens of the geo model and of its results."""

from __future__ import annotations

import numpy as np

import funnel_reference as funnel
import geo_post_reference as geo_post
import geo_reference as geo
import model_reference as model
import post_reference as post
import reliability_reference as reliability
from dataset_files import GEO_COLUMNS
from dataset_models import base_design, geo_coordinate_names, geo_head, geo_model_data, geo_national_plan
from goldens_common import FORECAST_SCALE, MULTIPLIERS, N_POINTS, POINT_SEED, all_finite, channel_descriptions, constrained_json, density_points, draws_near_start, nan_to_none
from num_reference import sum_from_first

GEO_PARAMETER_ORDER = (
    "effect[C], logit_alpha[C], ec_raw[C], log_slope[R], b[K], log_sigma, log_eta[C], z[G*C], tau[G-1], log_xi[Kc], dev[G*Kc]"
)


def geo_golden(dataset: dict) -> dict:
    """channels_golden() for a dataset of GEO_DATASETS: how the geo model reads the dataset, the
    log density and gradient at points around the start of the quick estimate with the
    parameters there, and each geo's baseline and contributions at the first point."""
    data = geo_model_data(dataset)
    shared = base_design({**dataset, "controls": {}})[1]
    rng = np.random.default_rng(POINT_SEED)
    thetas = draws_near_start(rng, data, N_POINTS)
    points = [{**point, "constrained": constrained_json(theta, data)} for point, theta in zip(density_points(thetas, data), thetas)]
    theta = thetas[0]
    contrib = geo.contributions(theta, data)
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "geos": dataset["geos"],
        "population": dataset["population"].tolist(),
        "total_population": sum_from_first(dataset["population"]),
        "baseline_geo": data.baseline_geo,
        "base_columns": shared,
        "control_names": list(dataset["controls"]),
        "control_national": [bool(np.asarray(v).ndim == 1) for v in dataset["controls"].values()],
        "n_geos": data.n_geos,
        "n_times": data.n_times,
        "n_channels": data.n_channels,
        "n_rf": data.n_rf,
        "n_shared": data.n_shared,
        "n_controls": data.n_controls,
        "n_sigma": data.n_sigma,
        "n_params": data.n_params,
        "parameter_order": GEO_PARAMETER_ORDER,
        "coordinates": geo_coordinate_names(dataset, data),
        "channels": [
            {**ch, "national": bool(data.national[c])}
            for c, ch in enumerate(channel_descriptions(dataset, data, GEO_COLUMNS[dataset["name"]]))
        ],
        "kpi_value": data.kpi_value,
        "kpi_total": data.kpi_total,
        "kpi_mean": data.y_mean,
        "kpi_std": data.y_std,
        "spend_total": data.spend_total.tolist(),
        "media_medians": data.media_median.tolist(),
        "effect_scale": data.effect_scale.tolist(),
        "ec_log_norm": data.ec_log_norm.tolist(),
        "coef_sd": data.coef_sd.tolist(),
        "start": geo.quick_start(data).tolist(),
        "points": points,
        "decomposition": {
            "point": 0,
            "baseline": geo.baseline(theta, data).tolist(),
            "contributions": contrib.tolist(),
            "contribution_totals": contrib.sum(axis=(0, 1)).tolist(),
        },
    }
    assert all_finite(golden), "a non-finite value in the geo golden"
    return golden


def timed_geo_description(dataset: dict) -> dict:
    """What a measurement needs to build the model of a dataset of TIMED_GEO_DATASETS, with the
    keys of an entry of geo.json."""
    data = geo_model_data(dataset)
    return {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "geos": dataset["geos"],
        "population": dataset["population"].tolist(),
        "base_columns": base_design({**dataset, "controls": {}})[1],
        "control_names": list(dataset["controls"]),
        "control_national": [bool(np.asarray(v).ndim == 1) for v in dataset["controls"].values()],
        "n_geos": data.n_geos,
        "n_times": data.n_times,
        "n_channels": data.n_channels,
        "n_params": data.n_params,
        "channels": [
            {**ch, "national": bool(data.national[c])}
            for c, ch in enumerate(channel_descriptions(dataset, data, GEO_COLUMNS[dataset["name"]]))
        ],
        "kpi_value": data.kpi_value,
    }


# geo_results.json: points standing in for draws, and what is asked of them. Nine draws put the 5%
# and 95% quantiles between two draws, on either side of halfway.
GEO_RESULTS_SEED = 21
GEO_RESULTS_DRAWS = 9
GEO_SPANS = ((0, 104), (8, 6), (30, 13), (103, 1))
GEO_PERIOD_SETS = (("whole", list(range(104))), ("weeks", list(range(60, 64))), ("apart", [8, 9, 10, 47, 48, 90]))
GEO_PERIOD_MULTIPLIERS = (0.0, 0.5, 1.0, 2.5)
GEO_TRIAL = (0.5, 2.0, 1.0, 3.0)
GEO_HORIZON = 8
GEO_NOISE_SEED = 20261222


def geo_forecast_case(name: str, dataset: dict, data: model.ModelData, draws: np.ndarray, planned: list, seed: int | None) -> dict:
    """post.forecast() of a model over GEO_HORIZON periods: the country's last periods times
    FORECAST_SCALE, with the controls `planned` (None at their mean)."""
    if isinstance(data, geo.GeoData):
        media, frequency = geo_national_plan(dataset, -GEO_HORIZON)
    else:
        media, frequency = dataset["media"][-GEO_HORIZON:], dataset["frequency"][-GEO_HORIZON:]
    media = media * FORECAST_SCALE
    controls = list(dataset["controls"].values())
    base, assumed = post.future_base_design(data.n_times, dataset["config"], GEO_HORIZON, controls, planned)
    case = {"name": name, "media": media, "frequency": frequency, "future_base": base, "assumed": assumed}
    case["controls_future"] = planned
    case["noise_seed"] = seed
    return {**case, **post.forecast(draws, data, base, media, frequency, seed)}


def geo_next_move_case(dataset: dict, data: geo.GeoData, draws: np.ndarray, planned: list) -> dict:
    """geo_post.next_move() over GEO_HORIZON periods that repeat each geo's last ones, and with every
    channel that has a row per geo paused in every second geo."""
    last = lambda series: [None if x is None else np.asarray(x)[..., -GEO_HORIZON:] for x in series]  # noqa: E731
    kept, frequency = last(dataset["media"]), last(dataset["frequency"])
    paused = [x * (np.arange(len(x)) % 2)[:, None] if x.ndim == 2 else x for x in kept]
    base, _ = post.future_base_design(data.n_times, dataset["config"], GEO_HORIZON, list(dataset["controls"].values()), planned)
    cases = [{"media": media, "ratio": geo_post.next_move(draws, data, base, media, frequency)} for media in (kept, paused)]
    return {"future_base": base, "controls_future": planned, "frequency": frequency, "cases": cases}


def geo_fit_case(rng: np.random.Generator, dataset: dict, data: geo.GeoData, draws: np.ndarray) -> dict:
    """fit_golden() for a geo dataset: the metrics are of the country's series, the holdout the last
    periods of every geo, predicted from the media and controls each geo had in them."""
    kpi = geo_post.national_series(dataset["kpi"])
    in_sample, known = post.fitted(draws, data), data.recorded
    h = post.holdout_length(data.recorded)
    n = data.n_times - h
    train = geo_model_data(geo_head(dataset, n))
    train_draws = draws_near_start(rng, train, GEO_RESULTS_DRAWS)
    controls = [np.asarray(v) for v in dataset["controls"].values()]
    shared, _ = post.future_base_design(n, dataset["config"], h, [], [])
    later = {
        "controls": [v[..., n:] for v in controls],
        "media": [x[..., n:] for x in dataset["media"]],
        "frequency": [None if f is None else f[..., n:] for f in dataset["frequency"]],
    }
    held = geo_post.held_out(train_draws, train, shared, [v[..., :n] for v in controls], later)
    return {
        "fitted": in_sample,
        "in_sample": post.fit_metrics(kpi[known], in_sample[known]),
        "holdout": {
            "length": h,
            "draws": train_draws,
            "fitted": held,
            "metrics": post.fit_metrics(kpi[n:][known[n:]], held[known[n:]]),
        },
    }


# The controls of the geo datasets that are means, averaged over the geos by population.
GEO_MEAN_CONTROLS = ("temperature",)


def geo_controls_case(dataset: dict, data: geo.GeoData) -> dict:
    """The correlation of each control of a geo dataset with the KPI, both for the country."""
    mean = [name in GEO_MEAN_CONTROLS for name in dataset["controls"]]
    controls = [geo_post.country_control(x, data.population, m) for x, m in zip(dataset["controls"].values(), mean)]
    known = data.recorded
    kpi = geo_post.national_series(dataset["kpi"])
    return {"mean": mean, "correlations": reliability.control_correlations(kpi[known], [x[known] for x in controls])}


def geo_data_flags(dataset: dict, data: geo.GeoData) -> dict:
    """reliability.geo_data_flags() of a geo dataset, its flags read on the country's series of the
    data's periods."""
    variable = np.column_stack([geo_post.national_series(x)[-data.n_times :] for x in dataset["media"]])
    country = reliability.data_flags(variable, data.n_base, geo_post.national_series(dataset["kpi"]), dataset["config"]["period"], data.recorded)
    return reliability.geo_data_flags(country, data)


def period_sets(draws: np.ndarray, data: model.ModelData, spend: np.ndarray, sets) -> list[dict]:
    """post.period_curves() and post.period_trial() over each of the named `sets` of periods."""
    trial = GEO_TRIAL[: data.n_channels]
    return [
        {
            "name": name,
            "periods": periods,
            "channels": post.period_curves(draws, data, spend, periods, GEO_PERIOD_MULTIPLIERS),
            "trial": {"multipliers": list(trial), **post.period_trial(draws, data, spend, periods, trial)},
        }
        for name, periods in sets
    ]


def per_geo_golden(draws: np.ndarray, mediators: list, models: funnel.Funnel, dataset: dict, spans) -> list[dict]:
    """funnel.geo_results() over each of `spans`, each channel with its `cap`, its label in the geo under
    a high of the country; `dataset` is that of the outcome model."""
    spend = dataset["spend"][: models.n_channels]
    over = lambda first, n: funnel.geo_results(draws, mediators, models, dataset["kpi"], spend, (first, n))  # noqa: E731
    activities = [geo["activity"] for geo in over(0, np.shape(dataset["kpi"])[1])]
    caps = [[reliability.geo_label("high", {q: a[q][c] for q in ("q05", "q95")}) for c in range(models.n_channels)] for a in activities]
    return [{"first": first, "periods": n, "geos": [{**geo, "cap": cap} for geo, cap in zip(over(first, n), caps)]} for first, n in spans]


def geo_results_golden(dataset: dict) -> dict:
    """What post reports for a geo model, over GEO_RESULTS_DRAWS points of a dataset of
    GEO_DATASETS (MODEL.md "Results of a geo model")."""
    rng = np.random.default_rng(GEO_RESULTS_SEED)
    data = geo_model_data(dataset)
    c = data.n_channels
    draws = draws_near_start(rng, data, GEO_RESULTS_DRAWS)
    kpi = geo_post.national_series(dataset["kpi"])
    spend = geo_post.national_columns(dataset["spend"])
    present = float(data.spend_total.sum())
    controls = [np.asarray(v) for v in dataset["controls"].values()]
    planned = [v[-GEO_HORIZON:] if v.ndim == 1 else None for v in controls]
    per_geo = geo_model_data(dataset, sigma_per_geo=True)
    per_geo_draws = draws_near_start(rng, per_geo, GEO_RESULTS_DRAWS)
    golden = {
        "config": dataset["config"],
        "draws": draws,
        "kpi": kpi,
        "spend": spend,
        "multipliers": MULTIPLIERS,
        "results": post.results(draws, data, np.array(MULTIPLIERS)),
        "pooled_roi": [{"members": m, "roi": post.pooled_roi(draws, data, m)} for m in ([0, 2], list(range(c)))],
        "spans": post.spans(draws, data, kpi, spend, list(GEO_SPANS)),
        "per_geo": per_geo_golden(draws, [], funnel.Funnel(data, []), dataset, GEO_SPANS),
        "period_multipliers": list(GEO_PERIOD_MULTIPLIERS),
        "period_sets": period_sets(draws, data, spend, GEO_PERIOD_SETS),
        "reallocation": [
            {"name": "defaults", **post.reallocate(draws, data)},
            {
                "name": "wider",
                "budget_asked": 1.2 * present,
                "lower": np.full(c, 0.5),
                "upper": np.full(c, 1.5),
                **post.reallocate(draws, data, 1.2 * present, np.full(c, 0.5), np.full(c, 1.5)),
            },
        ],
        "forecast": [
            geo_forecast_case("controls_at_mean", dataset, data, draws, [None] * len(controls), None),
            geo_forecast_case("controls_planned", dataset, data, draws, planned, GEO_NOISE_SEED),
        ],
        "next_move": geo_next_move_case(dataset, data, draws, planned),
        "forecast_sigma_per_geo": {
            "draws": per_geo_draws,
            **geo_forecast_case("sigma_per_geo", dataset, per_geo, per_geo_draws, planned, GEO_NOISE_SEED),
        },
        "fit": geo_fit_case(rng, dataset, data, draws),
        "data_flags": geo_data_flags(dataset, data),
        "controls": geo_controls_case(dataset, data),
    }
    return nan_to_none(golden)
