"""The mbt-mmm v1 model stated in PyMC.

An independent statement of docs/dev/MODEL.md: test_model_reference.py and test_pymc_extended.py
compare its log density and gradient with model_reference.py, and make_fixtures.py samples it for
the posterior golden.
Needs pymc (requirements.txt); nothing else in bench/reference/ does.
"""

from __future__ import annotations

import numpy as np
import pymc as pm
import pytensor.tensor as pt

from model_reference import EC_HI, EC_LO, RF_EC_SHIFT, SIGMA_SD, ModelData, grouped_roi

ORDER = ("log_roi", "alpha", "ec", "b", "sigma")


def _groups(data: ModelData) -> dict[str, np.ndarray]:
    """The channels each per-channel variable covers. A variable without channels is not made."""
    channels = np.arange(data.n_channels)
    groups = {
        "log_roi": channels[~data.is_share],
        "share": channels[data.is_share],
        "ec": channels[~data.is_rf],
        "ec_rf_excess": channels[data.is_rf],
        "slope": channels[data.is_rf],
    }
    return {name: index for name, index in groups.items() if index.size > 0}


def _adstock(x, alpha, lags: int):
    """Geometric adstock of a series of fixed length, as a weighted sum of its shifted copies."""
    t = x.shape[0]
    shifted = pt.stack([pt.concatenate([pt.zeros(lag), x[: t - lag]]) for lag in range(lags)])
    w = alpha ** pt.arange(lags)
    return pt.dot(w, shifted) / w.sum()


def build(data: ModelData) -> pm.Model:
    if grouped_roi(data):
        raise NotImplementedError("the prior of groups of media is checked against the density written out, not PyMC")
    t, c, lags = data.n_times, data.n_channels, data.max_lag + 1
    lagged = np.zeros((c, t, lags))
    for i in range(c):
        for lag in range(lags):
            lagged[i, lag:, lag] = data.media[: t - lag, i]
    gain_unit = np.where(data.is_share, data.kpi_total, data.spend_total / data.kpi_value) / data.y_std
    groups = _groups(data)
    position = {name: {int(ch): j for j, ch in enumerate(index)} for name, index in groups.items()}
    with pm.Model() as model:
        if "log_roi" in groups:
            at = groups["log_roi"]
            log_roi = pm.Normal("log_roi", data.roi_mu[at], data.roi_sd[at], shape=at.size)
        if "share" in groups:
            at = groups["share"]
            share = pm.Beta("share", alpha=data.share_a[at], beta=data.share_b[at], shape=at.size)
        if np.all(data.alpha_a == 1.0) and np.all(data.alpha_b == 1.0):
            # The same density as Beta(1, 1); kept so that the posterior golden is sampled from
            # the graph it was made with.
            alpha = pm.Uniform("alpha", 0.0, 1.0, shape=c)
        else:
            alpha = pm.Beta("alpha", alpha=data.alpha_a, beta=data.alpha_b, shape=c)
        if "ec" in groups:
            at = groups["ec"]
            ec = pm.TruncatedNormal(
                "ec", mu=data.ec_mu[at], sigma=data.ec_sd[at], lower=EC_LO, upper=EC_HI, shape=at.size
            )
        if "ec_rf_excess" in groups:
            at = groups["ec_rf_excess"]
            ec_rf = RF_EC_SHIFT + pm.LogNormal("ec_rf_excess", mu=data.ec_mu[at], sigma=data.ec_sd[at], shape=at.size)
            slope = pm.LogNormal("slope", mu=data.slope_mu[at], sigma=data.slope_sd[at], shape=at.size)
        b = pm.Normal("b", 0.0, data.coef_sd, shape=data.n_base)
        sigma = pm.HalfNormal("sigma", SIGMA_SD)
        mean = pt.dot(data.base, b)
        for i in range(c):
            if data.is_rf[i]:
                j = position["slope"][i]
                seen = data.frequency[:, i] > 0.0
                powered = pt.as_tensor(np.where(seen, data.frequency[:, i], 1.0)) ** slope[j]
                reached = pt.as_tensor(np.where(seen, data.media[:, i], 0.0))
                h = _adstock(reached * powered / (powered + ec_rf[j] ** slope[j]), alpha[i], lags)
            else:
                w = alpha[i] ** pt.arange(lags)
                a = pt.dot(lagged[i], w) / w.sum()
                h = a / (a + ec[position["ec"][i]])
            if data.is_share[i]:
                effect = share[position["share"][i]]
            else:
                effect = pt.exp(log_roi[position["log_roi"][i]])
            mean = mean + effect * gain_unit[i] * h / h.sum()
        pm.Normal("y", mean, sigma, observed=data.y)
    return model


def logp_and_grad(model: pm.Model, theta: np.ndarray, data: ModelData) -> tuple[float, np.ndarray]:
    """PyMC's log density (with Jacobians) and gradient at model_reference's unconstrained vector.

    Every PyMC transform is the reference's coordinate: log-odds for alpha and a share, the
    interval's logit for ec, the log for ec_rf_excess, slope and sigma.
    """
    c, k, n_rf = data.n_channels, data.n_base, data.n_rf
    theta = np.asarray(theta, dtype=np.float64)
    blocks = {
        "effect": np.arange(c),
        "alpha": np.arange(c, 2 * c),
        "ec": np.arange(2 * c, 3 * c),
        "slope": np.arange(3 * c, 3 * c + n_rf),
        "b": np.arange(3 * c + n_rf, 3 * c + n_rf + k),
        "sigma": np.arange(3 * c + n_rf + k, 3 * c + n_rf + k + 1),
    }
    groups = _groups(data)
    where = {"alpha": blocks["alpha"], "b": blocks["b"], "sigma": blocks["sigma"]}
    for name, block in (("log_roi", "effect"), ("share", "effect"), ("ec", "ec"), ("ec_rf_excess", "ec")):
        if name in groups:
            where[name] = blocks[block][groups[name]]
    if "slope" in groups:
        where["slope"] = blocks["slope"]

    values = {name: model.rvs_to_values[model[name]] for name in where}
    point = {values[name].name: theta[index] if values[name].ndim else theta[index[0]] for name, index in where.items()}
    lp = float(model.compile_logp()(point))
    flat = np.asarray(model.compile_dlogp()(point), dtype=np.float64)
    by_value_name = {values[name].name: index for name, index in where.items()}
    grad = np.empty(theta.size)
    offset = 0
    for var in model.value_vars:
        index = by_value_name[var.name]
        grad[index] = flat[offset : offset + index.size]
        offset += index.size
    return lp, grad


def sample(
    model: pm.Model, seed: int, draws: int = 2000, tune: int = 1500, chains: int = 4, target_accept: float = 0.99
):
    """NUTS draws for the posterior golden. MODEL.md "Sampler" says why the target is this high."""
    with model:
        return pm.sample(
            draws=draws,
            tune=tune,
            chains=chains,
            cores=1,
            random_seed=seed,
            target_accept=target_accept,
            progressbar=False,
        )
