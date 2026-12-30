"""The mbt-mmm v1 model stated in PyMC, independently of model_reference.py, which the tests compare
it with; make_fixtures.py samples it for the posterior goldens. Needs pymc."""

from __future__ import annotations

import numpy as np
import pymc as pm
import pytensor.tensor as pt

from geo_reference import ETA_SD, TAU_SD, XI_SD, GeoData
from model_reference import EC_HI, EC_LO, RF_EC_SHIFT, SIGMA_SD, ModelData, grouped_roi

ORDER = ("log_roi", "alpha", "ec", "b", "sigma")


def _groups(data: ModelData) -> dict[str, np.ndarray]:
    """The channels each per-channel variable covers. A variable without channels is not made."""
    channels = np.arange(data.n_channels)
    groups = {
        "log_roi": channels[~data.is_share],
        "share": channels[data.is_share],
        "ec": channels[~data.is_straight],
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


def _lagged(x: np.ndarray, lags: int) -> np.ndarray:
    """A series and its copies shifted by 1 to lags - 1 periods, T x lags."""
    t = x.size
    out = np.zeros((t, lags))
    for lag in range(lags):
        out[lag:, lag] = x[: t - lag]
    return out


def _channel_variables(data: ModelData) -> dict:
    """The per-channel random variables of the current model, by name, and `at`: for each name the
    position of each channel in its variable."""
    c = data.n_channels
    groups = _groups(data)
    v = {"at": {name: {int(ch): j for j, ch in enumerate(index)} for name, index in groups.items()}}
    if "log_roi" in groups:
        at = groups["log_roi"]
        v["log_roi"] = pm.Normal("log_roi", data.roi_mu[at], data.roi_sd[at], shape=at.size)
    if "share" in groups:
        at = groups["share"]
        v["share"] = pm.Beta("share", alpha=data.share_a[at], beta=data.share_b[at], shape=at.size)
    if np.all(data.alpha_a == 1.0) and np.all(data.alpha_b == 1.0):
        # The same density as Beta(1, 1); kept so that the posterior golden is sampled from
        # the graph it was made with.
        v["alpha"] = pm.Uniform("alpha", 0.0, 1.0, shape=c)
    else:
        v["alpha"] = pm.Beta("alpha", alpha=data.alpha_a, beta=data.alpha_b, shape=c)
    if "ec" in groups:
        at = groups["ec"]
        v["ec"] = pm.TruncatedNormal("ec", mu=data.ec_mu[at], sigma=data.ec_sd[at], lower=EC_LO, upper=EC_HI, shape=at.size)
    if "ec_rf_excess" in groups:
        at = groups["ec_rf_excess"]
        v["ec_rf"] = RF_EC_SHIFT + pm.LogNormal("ec_rf_excess", mu=data.ec_mu[at], sigma=data.ec_sd[at], shape=at.size)
        v["slope"] = pm.LogNormal("slope", mu=data.slope_mu[at], sigma=data.slope_sd[at], shape=at.size)
    return v


def _shape(v: dict, i: int, x: np.ndarray, f: np.ndarray | None, lags: int, history: int):
    """Channel `i`'s shape on the scaled series `x` (and frequency `f` for reach and frequency),
    one value a period after the first `history` of the series."""
    alpha = v["alpha"]
    if f is not None:
        j = v["at"]["slope"][i]
        seen = f > 0.0
        powered = pt.as_tensor(np.where(seen, f, 1.0)) ** v["slope"][j]
        reached = pt.as_tensor(np.where(seen, x, 0.0))
        return _adstock(reached * powered / (powered + v["ec_rf"][j] ** v["slope"][j]), alpha[i], lags)[history:]
    w = alpha[i] ** pt.arange(lags)
    a = pt.dot(_lagged(x, lags)[history:], w) / w.sum()
    if i not in v["at"].get("ec", {}):
        return a
    return a / (a + v["ec"][v["at"]["ec"][i]])


def _effect(v: dict, data: ModelData, i: int):
    if data.is_share[i]:
        return v["share"][v["at"]["share"][i]]
    return pt.exp(v["log_roi"][v["at"]["log_roi"][i]])


def build(data: ModelData) -> pm.Model:
    if grouped_roi(data):
        raise NotImplementedError("the prior of groups of media is checked against the density written out, not PyMC")
    c, lags = data.n_channels, data.max_lag + 1
    gain_unit = np.where(data.is_share, data.kpi_total, data.spend_total / data.kpi_value) / data.y_std
    with pm.Model() as model:
        v = _channel_variables(data)
        b = pm.Normal("b", 0.0, data.coef_sd, shape=data.n_base)
        sigma = pm.HalfNormal("sigma", SIGMA_SD)
        mean = pt.dot(data.base, b)
        for i in range(c):
            f = data.frequency[:, i] if data.is_rf[i] else None
            h = _shape(v, i, data.media[:, i], f, lags, data.history)
            mean = mean + _effect(v, data, i) * gain_unit[i] * h / h.sum()
        pm.Normal("y", mean[data.recorded], sigma, observed=data.y[data.recorded])
    return model


def build_geo(data: GeoData) -> pm.Model:
    """The geo model of MODEL.md "Geography", written from its formulas: the shapes per geo (once
    for a national channel), the weights exp(eta z), the intercepts and the controls' hierarchy."""
    if grouped_roi(data):
        raise NotImplementedError("the prior of groups of media is checked against the density written out, not PyMC")
    g, t, c, ks, kc, lags = data.n_geos, data.n_times, data.n_channels, data.n_shared, data.n_controls, data.max_lag + 1
    gain_unit = np.where(data.is_share, data.kpi_total, data.spend_total / data.kpi_value) / data.y_std
    pop = data.population
    xc = data.controls.reshape(g, t, kc)
    others = [k for k in range(g) if k != data.baseline_geo]
    with pm.Model() as model:
        v = _channel_variables(data)
        b = pm.Normal("b", 0.0, data.coef_sd, shape=data.n_base)
        sigma = pm.HalfNormal("sigma", SIGMA_SD, shape=data.n_sigma)
        eta = pm.HalfNormal("eta", ETA_SD, shape=c)
        z = pm.Normal("z", 0.0, 1.0, shape=(g, c))
        tau = pm.Normal("tau", 0.0, TAU_SD, shape=g - 1)
        if kc > 0:
            xi = pm.HalfNormal("xi", XI_SD, shape=kc)
            dev = pm.Normal("dev", 0.0, 1.0, shape=(g, kc))
        intercept = pt.set_subtensor(pt.zeros(g)[others], tau)
        mean = pt.dot(data.base, b[:ks])[None, :] + intercept[:, None]
        if kc > 0:
            gamma = b[ks:][None, :] + xi[None, :] * dev
            mean = mean + (pt.as_tensor(xc) * gamma[:, None, :]).sum(axis=2)
        for i in range(c):
            x = data.by_geo(data.media[:, i])
            f = data.by_geo(data.frequency[:, i]) if data.is_rf[i] else None
            if data.national[i]:
                h = pt.stack([_shape(v, i, x[0], None if f is None else f[0], lags, data.history)] * g)
            else:
                h = pt.stack([_shape(v, i, x[k], None if f is None else f[k], lags, data.history) for k in range(g)])
            w = pt.exp(eta[i] * z[:, i])
            spread = (pop * w * h.sum(axis=1)).sum()
            mean = mean + _effect(v, data, i) * gain_unit[i] * w[:, None] * h / spread
        noise = sigma[:, None] if data.sigma_per_geo else sigma[0]
        known = data.recorded
        pm.Normal("y", mean[:, known], noise, observed=data.y.reshape(g, t)[:, known])
    return model


def logp_and_grad(model: pm.Model, theta: np.ndarray, data: ModelData) -> tuple[float, np.ndarray]:
    """PyMC's log density (with Jacobians) and gradient at model_reference's unconstrained vector,
    or geo_reference's for a GeoData: every PyMC transform is the reference's coordinate."""
    c, k, n_rf = data.n_channels, data.n_base, data.n_rf
    geo = isinstance(data, GeoData)
    theta = np.asarray(theta, dtype=np.float64)
    sizes = [("effect", c), ("alpha", c), ("ec", data.n_ec), ("slope", n_rf), ("b", k), ("sigma", data.n_sigma if geo else 1)]
    shapes = {}
    if geo:
        g, kc = data.n_geos, data.n_controls
        sizes += [("eta", c), ("z", g * c), ("tau", g - 1), ("xi", kc), ("dev", g * kc)]
        shapes = {"z": (g, c), "dev": (g, kc)}
    blocks, at = {}, 0
    for name, size in sizes:
        blocks[name] = np.arange(at, at + size)
        at += size
    groups = _groups(data)
    where = {name: blocks[name] for name in ("alpha", "b", "sigma", "eta", "z", "tau", "xi", "dev") if name in blocks and blocks[name].size > 0}
    ec_at = np.cumsum(~data.is_linear) - 1
    for name, block in (("log_roi", "effect"), ("share", "effect"), ("ec", "ec"), ("ec_rf_excess", "ec")):
        if name in groups:
            where[name] = blocks[block][ec_at[groups[name]] if block == "ec" else groups[name]]
    if "slope" in groups:
        where["slope"] = blocks["slope"]

    values = {name: model.rvs_to_values[model[name]] for name in where}
    point = {
        values[name].name: theta[index].reshape(shapes.get(name, index.shape)) if values[name].ndim else theta[index[0]]
        for name, index in where.items()
    }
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
