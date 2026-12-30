"""The goldens of a KPI with periods without a record (MODEL.md "Periods without a record")."""

from __future__ import annotations

import math

import numpy as np

import funnel_reference as funnel
import geo_reference as geo
import goldens_geo
import goldens_model
import goldens_results
import reliability_reference as reliability
import synthetic
import synthetic_funnel
import synthetic_geo
from dataset_files import csv_file, read_csv, read_geo_csv
from dataset_models import geo_model_data, model_data, with_gaps
from goldens_common import MULTIPLIERS, POINT_SEED, density_points, draws_near_start, nan_to_none

# The weeks without a KPI of the datasets of 156 weeks, each a first week and a number of weeks: the
# first and the last weeks, and the whole of one of goldens_results.SPANS.
GAPS = [(0, 6), (57, 10), (120, 3), (150, 6)]
# The same of a dataset of geos, of 104 weeks and goldens_geo.GEO_SPANS.
GEO_GAPS = [(0, 5), (28, 16), (99, 2)]
FUNNEL_SEED = 37
FUNNEL_DRAWS = 5
FUNNEL_SPANS = ((0, 13), (58, 6), (0, 156))

# The file of the end-to-end check of the package: funnel_weekly with GAPS and one of its mediators.
GAPPED_FUNNEL = "funnel_gaps"
MEDIATOR = "searches"


def gapped_datasets() -> list[dict]:
    """The datasets of recorded.json: ROI alone, and every kind of channel."""
    return [with_gaps(read_csv(make()), GAPS) for make in (synthetic.weekly_3ch, synthetic.weekly_mixed)]


def recorded_golden() -> dict:
    """What the goldens of data without gaps hold, on datasets with GAPS, under the names of those
    goldens; `inputs` is what is read from the data alone."""
    datasets = gapped_datasets()
    by_name = lambda golden: {d["name"]: golden(d) for d in datasets}  # noqa: E731
    return {
        "recorded": datasets[0]["recorded"].tolist(),
        "models": nan_to_none(by_name(model_and_points)),
        "quick": by_name(goldens_model.quick_golden),
        "results": goldens_results.results_golden(datasets),
        "spans": goldens_results.spans_golden(datasets),
        "fit": goldens_results.fit_golden(datasets),
        "inputs": nan_to_none(by_name(inputs)),
        "funnel": funnel_with_gaps(),
        "geo": geo_with_gaps(),
    }


def model_and_points(dataset: dict) -> dict:
    """The scales of the KPI, and the log density and gradient at points around the centre of the
    priors."""
    data = model_data(dataset)
    thetas = draws_near_start(np.random.default_rng(POINT_SEED), data, 3)
    return {"config": dataset["config"], "kpi_mean": data.y_mean, "kpi_std": data.y_std, "kpi_total": data.kpi_total, "points": density_points(thetas, data)}


def inputs(dataset: dict) -> dict:
    """The flags, the season and the correlations read from the recorded periods, with a control that
    is the KPI again and the recurring peaks of a KPI that has them."""
    recorded, period = dataset["recorded"], dataset["config"]["period"]
    kpi, variable = dataset["kpi"], dataset.get("media", dataset["spend"])
    controls = [*dataset["controls"].values(), np.where(recorded, 2.0 * np.nan_to_num(kpi) + 1.0, 0.0)]
    peaks = np.where(recorded, np.nan_to_num(kpi), np.nan)
    peaks[[20, 72, 124]] += 5000.0
    peaks[[9, 61, 113]] += 5000.0  # recorded twice: a peak
    peaks[[5, 57, 109]] += 5000.0  # recorded once: not one
    return {
        "calendar_shares": [reliability.calendar_share(x, period, recorded) for x in (kpi, *variable.T)],
        "overlaps": reliability.season_overlaps(kpi, variable.T, period, recorded),
        "data_flags": reliability.data_flags(variable, model_data(dataset).n_base, kpi, period, recorded),
        "controls": [list(map(float, x)) for x in controls],
        "control_correlations": reliability.control_correlations(kpi[recorded], [x[recorded] for x in controls]),
        "kpi_like": reliability.kpi_like_controls(kpi[recorded], [x[recorded] for x in controls]),
        "peaks_kpi": peaks,
        "peaks": reliability.recurring_peaks(peaks, period, recorded),
    }


def geo_with_gaps() -> dict:
    """The model of geo_small whose sales have GEO_GAPS in every geo, with one `sigma` and with one
    per geo, and what geo_results.json holds of it."""
    dataset = with_gaps(read_geo_csv(synthetic_geo.geo_small()), GEO_GAPS)
    models = []
    for per_geo in (False, True):
        data = geo_model_data(dataset, sigma_per_geo=per_geo)
        thetas = draws_near_start(np.random.default_rng(POINT_SEED), data, 2)
        models.append({"kpi_mean": data.y_mean, "kpi_std": data.y_std, "kpi_total": data.kpi_total, "points": density_points(thetas, data)})
    return {"dataset": dataset["name"], "recorded": dataset["recorded"].tolist(), "models": models, "results": goldens_geo.geo_results_golden(dataset)}


def funnel_with_gaps() -> dict:
    """The results and spans of funnel_weekly whose sales, not whose mediators, have GAPS."""
    dataset = synthetic_funnel.funnel_weekly()
    outcome, *mediators = synthetic_funnel.funnel_inputs(dataset)
    outcome = with_gaps(outcome, GAPS)
    models = synthetic_funnel.joined_models(dataset, [outcome, *mediators])
    rng = np.random.default_rng(FUNNEL_SEED)
    draws, *of_mediators = [
        np.array([geo.quick_start(data) + rng.normal(0.0, 0.4, data.n_params) for _ in range(FUNNEL_DRAWS)])
        for data in (models.outcome, *(m.data for m in models.mediators))
    ]
    run = (draws, of_mediators, models)
    spend = np.column_stack(outcome["spend"])[:, : models.n_channels]
    return nan_to_none(
        {
            "dataset": dataset["name"],
            "moved_by": [m.moved_by for m in models.mediators],
            "draws": [draws, *of_mediators],
            "multipliers": MULTIPLIERS,
            "results": funnel.results(*run, np.array(MULTIPLIERS)),
            "spans": funnel.spans(*run, outcome["kpi"][0], spend, list(FUNNEL_SPANS)),
        }
    )


def gapped_funnel_rows() -> list[str]:
    """The lines of GAPPED_FUNNEL: a blank for the sales of a week without a record."""
    dataset = with_gaps(synthetic_funnel.funnel_weekly(), GAPS)
    columns = {"date": dataset["dates"], "sales": ["" if math.isnan(v) else f"{v:.2f}" for v in dataset["kpi"]]}
    for c, name in enumerate(dataset["channels"]):
        columns[f"{name}_spend"] = [f"{v:.2f}" for v in dataset["spend"][c]]
        if dataset["frequency"][c] is not None:
            columns[f"{name}_reach"] = [f"{v:.0f}" for v in dataset["media"][c]]
            columns[f"{name}_frequency"] = [f"{v:.2f}" for v in dataset["frequency"][c]]
    columns[MEDIATOR] = [f"{v:.0f}" for v in dataset["mediators"][MEDIATOR]["series"]]
    columns.update({name: [f"{v:g}" for v in values] for name, values in dataset["controls"].items()})
    return [",".join(row) for row in [tuple(columns), *zip(*columns.values())]]


def write_gapped_funnel() -> None:
    csv_file(GAPPED_FUNNEL).write_text("\n".join(gapped_funnel_rows()) + "\n")
