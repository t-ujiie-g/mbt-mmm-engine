"""The posteriors PyMC samples, which the engine's sampler is compared with."""

from __future__ import annotations

from collections.abc import Callable

import numpy as np

import geo_reference as geo
import model_reference as model
from dataset_models import base_design, coordinate_names, geo_coordinate_names, geo_model_data, model_data
from goldens_common import all_finite
from goldens_geo import GEO_PARAMETER_ORDER

POSTERIOR_SEED = 20261205
SAMPLER = {"draws": 2000, "tune": 1500, "chains": 4, "target_accept": 0.99}
THIN = 8


def summary(chains: np.ndarray) -> dict:
    """The posterior statistics of one quantity from its draws (chains x draws)."""
    import arviz as az

    flat = chains.reshape(-1)
    q05, q50, q95 = np.quantile(flat, [0.05, 0.5, 0.95])
    return {
        "mean": float(flat.mean()),
        "sd": float(flat.std(ddof=1)),
        "q05": float(q05),
        "q50": float(q50),
        "q95": float(q95),
        "mcse_mean": float(az.mcse(chains)),
        "ess_bulk": float(az.ess(chains)),
        "rhat": float(az.rhat(chains)),
    }


def each(values: np.ndarray) -> list[dict]:
    """summary() of every quantity of `values` (chains x draws x quantities)."""
    return [summary(values[:, :, i]) for i in range(values.shape[2])]


def how_sampled(idata) -> dict:
    """The settings, the versions and the divergent transitions of a run of PyMC."""
    import pymc
    import pytensor

    return {
        "sampler": {**SAMPLER, "seed": POSTERIOR_SEED},
        "versions": {"pymc": pymc.__version__, "pytensor": pytensor.__version__, "numpy": np.__version__},
        "divergences": int(idata.sample_stats["diverging"].values.sum()),
    }


def constrained_draws(theta: np.ndarray, data: model.ModelData) -> Callable[[str], np.ndarray]:
    """The parameters geo.constrain() makes of the draws `theta` (chains x draws x n_params), read by
    name, each as chains x draws x its size."""
    parameters = [geo.constrain(row, data) for row in theta.reshape(-1, data.n_params)]
    return lambda name: np.array([p[name].reshape(-1) for p in parameters]).reshape(*theta.shape[:2], -1)


def posterior_golden(dataset: dict) -> tuple[dict, np.ndarray]:
    """Samples the PyMC model. Returns the summary and thinned log ROI draws (chains x draws x C)."""
    import pymc_model

    data = model_data(dataset)
    _, names = base_design(dataset)
    pm_model = pymc_model.build(data)
    idata = pymc_model.sample(pm_model, POSTERIOR_SEED, **SAMPLER)
    posterior = idata.posterior

    c = data.n_channels
    log_roi = posterior["log_roi"].values
    roi = np.exp(log_roi)
    kpi_total = float(np.asarray(dataset["kpi"]).sum())
    share = roi * data.spend_total / kpi_total
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "base_columns": names,
        **how_sampled(idata),
        "true": dataset["true"],
        "parameters": {
            "log_roi": each(posterior["log_roi"].values),
            "alpha": each(posterior["alpha"].values),
            "ec": each(posterior["ec"].values),
            "b": each(posterior["b"].values),
            "sigma": summary(posterior["sigma"].values),
        },
        "roi": [summary(roi[:, :, i]) for i in range(c)],
        "contribution_share_of_kpi": [summary(share[:, :, i]) for i in range(c)],
    }
    return golden, np.round(log_roi[:, ::THIN, :], 6)


def unconstrained_draws(posterior, data: model.ModelData, sigma: np.ndarray | None = None) -> np.ndarray:
    """PyMC's draws as the reference's unconstrained vector (chains x draws x n_params), in
    the order of model.unpack(): what the engine's sampler draws. `sigma` (chains x draws)
    replaces PyMC's for a model with more than one."""
    sigma = posterior["sigma"].values if sigma is None else sigma
    chains, draws = sigma.shape
    c = data.n_channels
    effect = np.empty((chains, draws, c))
    ec_raw = np.empty((chains, draws, c))
    if not data.is_share.all():
        effect[:, :, ~data.is_share] = posterior["log_roi"].values
    if data.is_share.any():
        share = posterior["share"].values
        effect[:, :, data.is_share] = np.log(share) - np.log1p(-share)
    alpha = posterior["alpha"].values
    if not data.is_rf.all():
        frac = (posterior["ec"].values - model.EC_LO) / (model.EC_HI - model.EC_LO)
        ec_raw[:, :, ~data.is_rf] = np.log(frac) - np.log1p(-frac)
    if data.n_rf > 0:
        ec_raw[:, :, data.is_rf] = np.log(posterior["ec_rf_excess"].values)
        log_slope = np.log(posterior["slope"].values)
    else:
        log_slope = np.empty((chains, draws, 0))
    log_sigma = np.log(sigma)[:, :, None]
    return np.concatenate(
        [effect, np.log(alpha) - np.log1p(-alpha), ec_raw, log_slope, posterior["b"].values, log_sigma], axis=2
    )


def channels_posterior_golden(dataset: dict) -> dict:
    """Samples the PyMC model of a dataset of CHANNEL_DATASETS, with the settings and the
    statistics of posterior_golden(). `unconstrained` summarises every coordinate the engine
    samples, in its order; the other entries summarise what a result shows, per channel."""
    import pymc_model

    data = model_data(dataset)
    _, names = base_design(dataset)
    idata = pymc_model.sample(pymc_model.build(data), POSTERIOR_SEED, **SAMPLER)
    theta = unconstrained_draws(idata.posterior, data)

    c = data.n_channels
    of = constrained_draws(theta, data)
    roi, slope = of("roi"), of("slope")
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "base_columns": names,
        "channels": dataset["channels"],
        "specs": dataset["specs"],
        **how_sampled(idata),
        "true": dataset["true"],
        "parameter_order": "effect[C], logit_alpha[C], ec_raw[C], log_slope[R], b[K], log_sigma",
        "coordinates": coordinate_names(data, dataset["channels"], names),
        "unconstrained": each(theta),
        "effect": each(of("effect")),
        "roi": [summary(roi[:, :, i]) if data.spend_total[i] > 0.0 else None for i in range(c)],
        "contribution_share_of_kpi": each(of("share")),
        "alpha": each(of("alpha")),
        "ec": each(of("ec")),
        "slope": [summary(slope[:, :, i]) if data.is_rf[i] else None for i in range(c)],
        "sigma": summary(of("sigma")[:, :, 0]),
    }
    assert all_finite(golden), "a non-finite value in the posterior of the channels"
    return golden


def geo_unconstrained_draws(posterior, data: geo.GeoData) -> np.ndarray:
    """PyMC's draws of the geo model as geo_reference's unconstrained vector (chains x draws x
    n_params): what the engine's sampler will draw."""
    chains, draws = posterior["eta"].values.shape[:2]
    national = unconstrained_draws(posterior, data, posterior["sigma"].values[:, :, 0])[:, :, :-1]
    parts = [national, np.log(posterior["sigma"].values), np.log(posterior["eta"].values)]
    parts.append(posterior["z"].values.reshape(chains, draws, -1))
    parts.append(posterior["tau"].values)
    if data.n_controls > 0:
        parts += [np.log(posterior["xi"].values), posterior["dev"].values.reshape(chains, draws, -1)]
    return np.concatenate(parts, axis=2)


def geo_posterior_golden(dataset: dict) -> dict:
    """Samples the PyMC geo model of a dataset of GEO_DATASETS with the settings and statistics of
    posterior_golden(): every coordinate the engine samples, in its order, what a result shows per
    channel, the hierarchy's parameters and how the sampler went."""
    import pymc_model

    data = geo_model_data(dataset)
    idata = pymc_model.sample(pymc_model.build_geo(data), POSTERIOR_SEED, **SAMPLER)
    theta = geo_unconstrained_draws(idata.posterior, data)

    of = constrained_draws(theta, data)
    roi, slope = of("roi"), of("slope")
    depth = idata.sample_stats["tree_depth"].values
    steps = idata.sample_stats["n_steps"].values
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "geos": dataset["geos"],
        "population": dataset["population"].tolist(),
        "channels": dataset["channels"],
        "specs": dataset["specs"],
        "national": data.national.tolist(),
        **how_sampled(idata),
        "tree_depth": {"mean": float(depth.mean()), "max": int(depth.max())},
        "gradient_evaluations": {"mean": float(steps.mean()), "max": int(steps.max())},
        "true": dataset["true"],
        "parameter_order": GEO_PARAMETER_ORDER,
        "coordinates": geo_coordinate_names(dataset, data),
        "unconstrained": each(theta),
        "effect": each(of("effect")),
        "roi": [summary(roi[:, :, i]) if data.spend_total[i] > 0.0 else None for i in range(data.n_channels)],
        "contribution_share_of_kpi": each(of("share")),
        "alpha": each(of("alpha")),
        "ec": each(of("ec")),
        "slope": [summary(slope[:, :, i]) if data.is_rf[i] else None for i in range(data.n_channels)],
        "sigma": each(of("sigma")),
        "eta": each(of("eta")),
        "tau": each(np.delete(of("tau"), data.baseline_geo, axis=2)),
        "gamma": each(of("gamma")),
    }
    assert all_finite(golden), "a non-finite value in the posterior of a geo model"
    return golden
