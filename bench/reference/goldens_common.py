"""What the goldens share: the points of a model they are computed at, those points standing in for
draws, and values as JSON holds them."""

from __future__ import annotations

import math

import numpy as np

import geo_reference as geo
import model_reference as model
from dataset_files import CHANNEL_COLUMNS

# The points the log density is computed at.
N_POINTS = 8
POINT_SEED = 42
MULTIPLIERS = [0.0, 0.5, 1.0, 1.5, 2.0]
# 37 draws put the 5% and 95% quantiles between two draws, on either side of halfway.
RESULTS_DRAWS = 37
# A plan is the last periods of each channel's variable times FORECAST_SCALE.
FORECAST_SEED = 9
FORECAST_SCALE = 1.1
FORECAST_NOISE_SEED = 20261207


def all_finite(value) -> bool:
    if isinstance(value, dict):
        return all(all_finite(v) for v in value.values())
    if isinstance(value, list):
        return all(all_finite(v) for v in value)
    return not isinstance(value, float) or bool(np.isfinite(value))


def nan_to_none(value):
    """Arrays to lists with null where a value is not a number (JSON has no NaN)."""
    if isinstance(value, dict):
        return {k: nan_to_none(v) for k, v in value.items()}
    if isinstance(value, np.ndarray):
        return nan_to_none(value.tolist())
    if isinstance(value, list):
        return [nan_to_none(v) for v in value]
    if isinstance(value, float) and math.isnan(value):
        return None
    return value


def random_theta(rng: np.random.Generator, data: model.ModelData) -> np.ndarray:
    """A point of a model of spend with an ROI, by normal numbers around fixed centres."""
    c, k = data.n_channels, data.n_base
    return np.concatenate(
        [
            rng.normal(0.2, 0.5, c),
            rng.normal(0.0, 1.0, c),
            rng.normal(-2.0, 1.0, c),
            rng.normal(0.0, 0.5, k),
            rng.normal(-0.5, 0.3, 1),
        ]
    )


def theta_near_start(rng: np.random.Generator, data: model.ModelData) -> np.ndarray:
    """A point around the centre of the priors, whatever each coordinate is: every block of the
    unconstrained vector moved from its start by normal numbers of the width given here."""
    c = data.n_channels
    widths = [
        np.full(c, 0.5),
        np.full(c, 1.0),
        np.where(data.is_rf, 0.4, 1.0)[~data.is_linear],
        np.full(data.n_rf, 0.4),
        np.full(data.n_base, 0.5),
    ]
    if isinstance(data, geo.GeoData):
        g, kc = data.n_geos, data.n_controls
        blocks = ((data.n_sigma, 0.3), (c, 0.5), (g * c, 1.0), (g - 1, 0.5), (kc, 0.5), (g * kc, 1.0))
        widths += [np.full(size, width) for size, width in blocks]
    else:
        widths.append(np.full(1, 0.3))
    return geo.quick_start(data) + np.concatenate(widths) * rng.normal(0.0, 1.0, data.n_params)


def draws_near_start(rng: np.random.Generator, data: model.ModelData, n: int = RESULTS_DRAWS) -> np.ndarray:
    """`n` points of theta_near_start(), one a row, which stand in for draws."""
    return np.array([theta_near_start(rng, data) for _ in range(n)])


def density_points(thetas: np.ndarray, data: model.ModelData) -> list[dict]:
    """The log density and gradient of a national or geo model at each of `thetas`."""
    points = []
    for theta in thetas:
        lp, grad = geo.logp_and_grad(theta, data)
        points.append({"theta": theta.tolist(), "logp": lp, "grad": grad.tolist()})
    return points


def constrained_json(theta: np.ndarray, data: model.ModelData) -> dict:
    """geo.constrain() as JSON: the ROI of a channel without spend is null, the `sigma` of a
    national model one number."""
    p = geo.constrain(theta, data)
    out = {name: values.tolist() for name, values in p.items()}
    out["roi"] = [None if np.isnan(v) else float(v) for v in p["roi"]]
    if not isinstance(data, geo.GeoData):
        out["sigma"] = float(p["sigma"][0])
    return out


def channel_descriptions(dataset: dict, data: model.ModelData, columns: list[dict] | None = None) -> list[dict]:
    """Each channel of a dataset as the model reads it: its variable, its effect, the columns of
    its series in the file (CHANNEL_COLUMNS unless given) and its prior parameters."""
    columns = CHANNEL_COLUMNS[dataset["name"]] if columns is None else columns
    return [
        {
            "name": name,
            "variable": spec.get("variable", "media"),
            "effect": spec.get("effect", "roi"),
            "columns": named,
            "priors": {key: float(getattr(data, key)[c]) for key in model.PRIOR_KEYS},
        }
        for c, (name, spec, named) in enumerate(zip(dataset["channels"], dataset["specs"], columns))
    ]
