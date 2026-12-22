"""Reference of the geo model (MODEL.md "Geography"): the data of G geographic areas scaled per
capita, the parameter vector with the hierarchy's blocks, the log density and its gradient, and the
quick estimate. A model of one geo is the national model of model_reference.py, built and
evaluated by its code. pymc_model.build_geo states the same model in PyMC as an independent check."""

from __future__ import annotations

import math
from dataclasses import dataclass

import numpy as np

import model_reference as model
from transform_reference import scale_kpi, standardize

# At most this many geos (FORMATS.md "Geography"; provisional).
MAX_GEOS = 50
# The priors of the hierarchy (MODEL.md "Priors of the hierarchy").
ETA_SD = 1.0
TAU_SD = 5.0
XI_SD = 5.0


@dataclass
class GeoData(model.ModelData):
    """A model of G >= 2 geos. As in ModelData, but every series over geos and periods is in layout
    order (MODEL.md "Geography", "Data"): `y` (G T), `media` and `frequency` (G (history + T) x C),
    `controls` (G T x Kc); a national channel's series is the same in every geo. `base` is the shared matrix
    `B` (T x Ks) and `coef_sd` covers `B` and then the controls."""

    population: np.ndarray | None = None
    national: np.ndarray | None = None
    controls: np.ndarray | None = None
    sigma_per_geo: bool = False

    @property
    def n_geos(self) -> int:
        return self.population.size

    @property
    def n_times(self) -> int:
        return self.base.shape[0]

    @property
    def n_shared(self) -> int:
        return self.base.shape[1]

    @property
    def n_controls(self) -> int:
        return self.controls.shape[1]

    @property
    def n_base(self) -> int:
        return self.n_shared + self.n_controls

    @property
    def n_sigma(self) -> int:
        return self.n_geos if self.sigma_per_geo else 1

    def by_geo(self, column: np.ndarray) -> np.ndarray:
        """A series in layout order as one row per geo."""
        return column.reshape(self.n_geos, -1)

    @property
    def baseline_geo(self) -> int:
        """The most populous geo, the first of them on a tie: its intercept is 0."""
        return int(np.argmax(self.population))

    @property
    def n_params(self) -> int:
        c, g, kc = self.n_channels, self.n_geos, self.n_controls
        return 3 * c + self.n_rf + self.n_base + self.n_sigma + c + g * c + (g - 1) + kc + g * kc


def sum_in_order(values: np.ndarray) -> float:
    """The sum from the first value to the last, one addition at a time ("summed from the first geo")."""
    out = 0.0
    for v in values:
        out += float(v)
    return out


def build_geo_data(
    kpi: np.ndarray,
    population: np.ndarray,
    spend: list[np.ndarray],
    base: np.ndarray,
    controls: list[np.ndarray] = (),
    max_lag: int = model.MAX_LAG,
    channels: list[dict] | None = None,
    media: list[np.ndarray] | None = None,
    frequency: list[np.ndarray | None] | None = None,
    kpi_value: float = 1.0,
    coef_sd: np.ndarray | None = None,
    group: list[int] | None = None,
    group_rho: float = 0.0,
    sigma_per_geo: bool = False,
    history: int = 0,
    per_capita: list[bool] | None = None,
) -> model.ModelData:
    """The model of a KPI per geo, `kpi` (G x T), and the population of each geo. Each channel's
    spend, variable (`media`, default the spend) and frequency (None outside reach and frequency)
    is a G x T array, or a series of length T for a national channel; so is each control. `base`
    holds the shared columns (knots, seasonality, weekdays). `media` and `frequency` hold `history`
    periods before the KPI's first; `per_capita` says which controls are divided by the population.
    With one geo this is the national model of the same data, whatever the population."""
    kpi = np.asarray(kpi, dtype=np.float64)
    if kpi.ndim != 2 or kpi.shape[0] < 1:
        raise ValueError("the KPI must be one series per geo")
    per_capita = [False] * len(controls) if per_capita is None else per_capita
    if len(per_capita) != len(controls):
        raise ValueError("per_capita must say yes or no for each control")
    for k, x in enumerate(controls):
        if per_capita[k] and np.asarray(x).ndim == 1:
            raise ValueError(f"control {k} is national: it cannot be per capita")
    if kpi.shape[0] == 1:
        return _national(kpi[0], spend, base, controls, max_lag, channels, media, frequency, kpi_value, coef_sd, group, group_rho, history)
    return _geo(kpi, population, spend, base, controls, max_lag, channels, media, frequency, kpi_value, coef_sd, group, group_rho, sigma_per_geo, history, per_capita)


def _one_geo(x: np.ndarray) -> np.ndarray:
    x = np.asarray(x, dtype=np.float64)
    return x if x.ndim == 1 else x[0]


def _national(kpi, spend, base, controls, max_lag, channels, media, frequency, kpi_value, coef_sd, group, group_rho, history) -> model.ModelData:
    media = spend if media is None else media
    columns = [np.asarray(base, dtype=np.float64)] + [standardize(_one_geo(x))[:, None] for x in controls]
    t = kpi.size
    freq = np.zeros((history + t, len(spend)))
    for c, f in enumerate(frequency or []):
        if f is not None:
            freq[:, c] = _one_geo(f)
    return model.build_model_data(
        kpi,
        np.column_stack([_one_geo(x) for x in spend]) if spend else np.zeros((t, 0)),
        np.column_stack(columns),
        max_lag,
        channels,
        np.column_stack([_one_geo(x) for x in media]) if media else np.zeros((history + t, 0)),
        freq,
        kpi_value,
        coef_sd,
        group,
        group_rho,
        history,
    )


def _geo(kpi, population, spend, base, controls, max_lag, channels, media, frequency, kpi_value, coef_sd, group, group_rho, sigma_per_geo, history, per_capita) -> GeoData:
    """MODEL.md "Geography", "Scaling"."""
    n_geos, t = kpi.shape
    pop = np.asarray(population, dtype=np.float64)
    base = np.asarray(base, dtype=np.float64)
    used = model.used_history(history, max_lag)
    cut = lambda x: np.asarray(x, dtype=np.float64)[..., history - used :]  # noqa: E731
    media = [cut(x) for x in (spend if media is None else media)]
    frequency = [None if f is None else cut(f) for f in ([None] * len(spend) if frequency is None else frequency)]
    _check_geo_inputs(kpi, pop, spend, media, frequency, base, controls, max_lag, kpi_value, used)
    total_pop = sum_in_order(pop)

    yp = kpi / pop[:, None]
    y, y_mean, y_std = scale_kpi(yp.reshape(-1))
    n_channels = len(spend)
    national = np.array([x.ndim == 1 for x in media], dtype=bool)
    unscaled = np.empty((n_geos * (used + t), n_channels))
    scaled = np.empty((n_geos * (used + t), n_channels))
    medians = np.empty(n_channels)
    freq = np.zeros((n_geos * (used + t), n_channels))
    for c in range(n_channels):
        x = media[c]
        xp = x / total_pop if national[c] else x / pop[:, None]
        if not np.any(xp[..., used:] > 0.0):
            raise ValueError(f"channel {c} is zero in every geo and period")
        xp = xp.reshape(-1)
        medians[c] = float(np.median(xp[xp > 0.0]))
        unscaled[:, c] = np.tile(xp, n_geos) if national[c] else xp
        scaled[:, c] = np.tile(xp / medians[c], n_geos) if national[c] else xp / medians[c]
        if frequency[c] is not None:
            f = frequency[c]
            freq[:, c] = np.tile(f, n_geos) if f.ndim == 1 else f.reshape(-1)
    xc = np.empty((n_geos * t, len(controls)))
    for k, x in enumerate(controls):
        x = np.asarray(x, dtype=np.float64)
        x = x / pop[:, None] if per_capita[k] else x
        xc[:, k] = np.tile(standardize(x), n_geos) if x.ndim == 1 else standardize(x.reshape(-1))
    coef_sd, group = model.check_settings(coef_sd, base.shape[1] + len(controls), group, n_channels, group_rho)
    if coef_sd is None:
        coef_sd = np.full(base.shape[1] + len(controls), model.COEF_SD)
    data = GeoData(
        y=y,
        media=scaled,
        media_median=medians,
        base=base,
        spend_total=np.array([float(np.sum(np.asarray(x, dtype=np.float64))) for x in spend]),
        y_mean=y_mean,
        y_std=y_std,
        max_lag=max_lag,
        kpi_total=float(kpi.sum()),
        kpi_value=kpi_value,
        coef_sd=coef_sd,
        group=group,
        group_rho=group_rho,
        history=used,
        population=pop,
        national=national,
        controls=xc,
        sigma_per_geo=sigma_per_geo,
    )
    return model.describe_channels(data, channels, unscaled, freq)


def _check_geo_inputs(kpi, pop, spend, media, frequency, base, controls, max_lag, kpi_value, history) -> None:
    """MODEL.md "Input errors of a geo model", besides those describe_channels() raises."""
    n_geos, t = kpi.shape
    if n_geos > MAX_GEOS:
        raise ValueError(f"a model has at most {MAX_GEOS} geos")
    if t == 0 or not np.all(np.isfinite(kpi)):
        raise ValueError("the KPI must be a series of finite numbers in every geo")
    if pop.shape != (n_geos,) or not np.all(np.isfinite(pop)) or bool(np.any(pop <= 0.0)):
        raise ValueError("every geo needs a population that is positive and finite")
    if len(media) != len(spend) or len(frequency) != len(spend):
        raise ValueError("spend, media and frequency must hold the same channels")
    for c, (s, x, f) in enumerate(zip(spend, media, frequency)):
        s = np.asarray(s, dtype=np.float64)
        arrays = [s, x] if f is None else [s, x, f]
        of_geo = s.shape[:-1]
        if of_geo not in ((), (n_geos,)) or s.shape != (*of_geo, t) or any(a.shape != (*of_geo, history + t) for a in arrays[1:]):
            raise ValueError(f"channel {c} must be all per geo (G x T) or all national (T), its variable with its history")
        if any(not np.all(np.isfinite(a)) or bool(np.any(a < 0.0)) for a in arrays):
            raise ValueError(f"channel {c} must hold numbers that are finite and not negative")
    for k, x in enumerate(controls):
        x = np.asarray(x, dtype=np.float64)
        if x.shape not in ((t,), (n_geos, t)) or not np.all(np.isfinite(x)):
            raise ValueError(f"control {k} must be a finite series per geo (G x T) or national (T)")
    if base.ndim != 2 or base.shape[0] != t or not np.all(np.isfinite(base)):
        raise ValueError("the shared base columns must be as long as the periods and finite")
    if not (0 <= max_lag <= t):
        raise ValueError("max_lag must be between 0 and the number of periods")
    if not (math.isfinite(kpi_value) and kpi_value > 0.0):
        raise ValueError("the value of a unit of KPI must be positive")


def unpack(theta: np.ndarray, data: GeoData) -> dict[str, np.ndarray]:
    """The blocks of the unconstrained vector (MODEL.md "Geography", "Parameter vector"), named as
    in model.unpack() and then `log_eta`, `z` (G x C), `tau` (G - 1), `log_xi`, `dev` (G x Kc)."""
    theta = np.asarray(theta, dtype=np.float64)
    if theta.size != data.n_params:
        raise ValueError("theta has the wrong length")
    c, g, kc = data.n_channels, data.n_geos, data.n_controls
    sizes = [
        ("log_roi", c),
        ("logit_alpha", c),
        ("ec_raw", c),
        ("log_slope", data.n_rf),
        ("b", data.n_base),
        ("log_sigma", data.n_sigma),
        ("log_eta", c),
        ("z", g * c),
        ("tau", g - 1),
        ("log_xi", kc),
        ("dev", g * kc),
    ]
    out, at = {}, 0
    for name, size in sizes:
        out[name] = theta[at : at + size]
        at += size
    out["z"] = out["z"].reshape(g, c)
    out["dev"] = out["dev"].reshape(g, kc)
    return out


def intercepts(tau: np.ndarray, data: GeoData) -> np.ndarray:
    """The intercept of every geo, 0 for the baseline geo, from the G - 1 of the vector."""
    return np.insert(np.asarray(tau, dtype=np.float64), data.baseline_geo, 0.0)


def constrain(theta: np.ndarray, data: model.ModelData) -> dict[str, np.ndarray]:
    """model.constrain(), and for a geo model `sigma` per entry of `log_sigma`, `eta`, `z`, `tau`
    (every geo), `xi`, `dev` and `gamma`, each geo's control coefficients (G x Kc)."""
    if not isinstance(data, GeoData):
        return model.constrain(theta, data)
    p = unpack(theta, data)
    v = model.parameter_values(p, data)
    slope = np.ones(data.n_channels)
    slope[data.is_rf] = v["slope"]
    total = v["effect"] * data.effect_scale
    with np.errstate(divide="ignore", invalid="ignore"):
        roi = np.where(data.spend_total > 0.0, total * data.kpi_value / data.spend_total, np.nan)
    xi = np.exp(p["log_xi"])
    return {
        "effect": v["effect"],
        "roi": roi,
        "share": total / data.kpi_total,
        "alpha": v["alpha"],
        "ec": v["ec"],
        "slope": slope,
        "b": p["b"].copy(),
        "sigma": np.exp(p["log_sigma"]),
        "eta": np.exp(p["log_eta"]),
        "z": p["z"].copy(),
        "tau": intercepts(p["tau"], data),
        "xi": xi,
        "dev": p["dev"].copy(),
        "gamma": p["b"][data.n_shared :] + xi * p["dev"],
    }


def unconstrain(
    effect: np.ndarray,
    alpha: np.ndarray,
    ec: np.ndarray,
    b: np.ndarray,
    sigma: np.ndarray,
    eta: np.ndarray,
    z: np.ndarray,
    tau: np.ndarray,
    xi: np.ndarray,
    dev: np.ndarray,
    data: GeoData,
    slope: np.ndarray | None = None,
) -> np.ndarray:
    """The inverse of constrain(): `sigma` has an entry per entry of `log_sigma`, `tau` one per
    geo (the baseline geo's is left out), `z` and `dev` are G x C and G x Kc."""
    national = model.unconstrain(effect, alpha, ec, b, 1.0, data, slope)[:-1]
    return np.concatenate(
        [
            national,
            np.log(np.asarray(sigma, dtype=np.float64)).reshape(-1),
            np.log(np.asarray(eta, dtype=np.float64)),
            np.asarray(z, dtype=np.float64).reshape(-1),
            np.delete(np.asarray(tau, dtype=np.float64), data.baseline_geo),
            np.log(np.asarray(xi, dtype=np.float64)),
            np.asarray(dev, dtype=np.float64).reshape(-1),
        ]
    )


def channel_shapes(data: GeoData, c: int, alpha: float, ec: float, slope: float) -> list[np.ndarray | None]:
    """The shape of channel `c` in every geo and its derivatives (model.channel_shape), each G x T;
    a national channel's are computed once and read by every geo."""
    g, t = data.n_geos, data.n_times
    x = data.by_geo(data.media[:, c])
    f = data.by_geo(data.frequency[:, c]) if data.is_rf[c] else None
    if data.national[c]:
        once = model.channel_shape(x[0], None if f is None else f[0], alpha, ec, slope, data.max_lag, data.history)
        return [None if a is None else np.broadcast_to(a, (g, t)) for a in once]
    geos = [model.channel_shape(x[i], None if f is None else f[i], alpha, ec, slope, data.max_lag, data.history) for i in range(g)]
    return [None if geos[0][k] is None else np.array([s[k] for s in geos]) for k in range(4)]


def _spread(data: GeoData, h: np.ndarray, w: np.ndarray) -> tuple[np.ndarray, float]:
    """`H[g]` and `D = sum_g pop[g] w[g] H[g]` of a channel (MODEL.md "Mean and likelihood")."""
    big_h = h.sum(axis=1)
    return big_h, sum_in_order(data.population * w * big_h)


def _shape_pull(data: GeoData, r: np.ndarray, h: np.ndarray, dh: np.ndarray, w: np.ndarray, big_d: float) -> float:
    """`sum_g sum_t r dq/dtheta` of a shape parameter whose derivative of `h` is `dh`: `A1 / D -
    A0 dD / D^2` (MODEL.md "Geography", "Log density and gradient")."""
    a1 = sum_in_order(w * (r * dh).sum(axis=1))
    a0 = sum_in_order(w * (r * h).sum(axis=1))
    d_big_d = sum_in_order(data.population * w * dh.sum(axis=1))
    return model.ieee_divide(a1, big_d) - model.ieee_divide(a0 * d_big_d, big_d * big_d)


def logp_and_grad(theta: np.ndarray, data: model.ModelData) -> tuple[float, np.ndarray]:
    """Log posterior density on the unconstrained scale, with all constants, and its gradient
    (MODEL.md "Geography", "Log density and gradient"); a model of one geo is the national one."""
    if not isinstance(data, GeoData):
        return model.logp_and_grad(theta, data)
    g, t, c, ks, kc = data.n_geos, data.n_times, data.n_channels, data.n_shared, data.n_controls
    p = unpack(theta, data)
    v = model.parameter_values(p, data)
    alpha, ec, slope, gain = v["alpha"], v["ec"], v["slope"], v["gain"]
    eta, xi, z, dev = np.exp(p["log_eta"]), np.exp(p["log_xi"]), p["z"], p["dev"]
    sigma = np.exp(p["log_sigma"])
    var = np.broadcast_to(sigma * sigma, (g,))
    b = p["b"]
    gamma = b[ks:] + xi * dev
    xc = data.controls.reshape(g, t, kc)

    mean = (data.base @ b[:ks])[None, :] + intercepts(p["tau"], data)[:, None]
    for k in range(kc):
        mean = mean + xc[:, :, k] * gamma[:, k][:, None]
    channels = []
    j = 0
    for i in range(c):
        shapes = channel_shapes(data, i, alpha[i], ec[i], slope[j] if data.is_rf[i] else 1.0)
        j += int(data.is_rf[i])
        with np.errstate(over="ignore", invalid="ignore"):
            w = np.exp(eta[i] * z[:, i])
            big_h, big_d = _spread(data, shapes[0], w)
            q = w[:, None] * shapes[0] / big_d
        mean = mean + gain[i] * q
        channels.append((shapes, w, big_h, big_d, q))

    resid = data.y.reshape(g, t) - mean
    r = resid / var[:, None]
    pulls = {name: np.empty(c) for name in ("effect", "alpha", "ec")}
    pulls["slope"] = np.empty(data.n_rf)
    grad_log_eta = np.empty(c)
    grad_z = np.empty((g, c))
    j = 0
    for i, (shapes, w, big_h, big_d, q) in enumerate(channels):
        h = shapes[0]
        pull_geo = gain[i] * (r * q).sum(axis=1)
        pull = sum_in_order(pull_geo)
        with np.errstate(invalid="ignore"):
            part = data.population * w * big_h / big_d
        excess = pull_geo - part * pull
        pulls["effect"][i] = pull
        grad_z[:, i] = eta[i] * excess - z[:, i]
        grad_log_eta[i] = eta[i] * sum_in_order(z[:, i] * excess) - eta[i] ** 2 / ETA_SD**2 + 1.0
        pulls["alpha"][i] = gain[i] * _shape_pull(data, r, h, shapes[1], w, big_d)
        pulls["ec"][i] = gain[i] * _shape_pull(data, r, h, shapes[2], w, big_d)
        if data.is_rf[i]:
            pulls["slope"][j] = gain[i] * _shape_pull(data, r, h, shapes[3], w, big_d)
            j += 1
    u = np.einsum("gtk,gt->gk", xc, r)
    pulls["base"] = np.concatenate([data.base.T @ r.sum(axis=0), u.sum(axis=0)])
    if data.sigma_per_geo:
        ss, n_obs = [float(row @ row) for row in resid], [t] * g
    else:
        flat = resid.reshape(-1)
        ss, n_obs = [float(flat @ flat)], [g * t]
    lp, grad = model.assemble(p, v, data, pulls, ss, n_obs)

    log_eta, tau, log_xi = p["log_eta"], p["tau"], p["log_xi"]
    half_normal = math.log(2.0) - 0.5 * model.LOG_2PI
    lp += float(np.sum(half_normal - math.log(ETA_SD) - 0.5 * (eta / ETA_SD) ** 2 + log_eta))
    lp += float(np.sum(-0.5 * z**2 - 0.5 * model.LOG_2PI))
    lp += float(np.sum(-0.5 * (tau / TAU_SD) ** 2 - math.log(TAU_SD) - 0.5 * model.LOG_2PI))
    lp += float(np.sum(half_normal - math.log(XI_SD) - 0.5 * (xi / XI_SD) ** 2 + log_xi))
    lp += float(np.sum(-0.5 * dev**2 - 0.5 * model.LOG_2PI))
    grad_tau = np.delete(r.sum(axis=1), data.baseline_geo) - tau / TAU_SD**2
    grad_log_xi = xi * (dev * u).sum(axis=0) - xi**2 / XI_SD**2 + 1.0
    grad_dev = xi * u - dev
    return lp, np.concatenate([grad, grad_log_eta, grad_z.reshape(-1), grad_tau, grad_log_xi, grad_dev.reshape(-1)])


def contributions(theta: np.ndarray, data: GeoData) -> np.ndarray:
    """Each channel's contribution in each geo and period in KPI units, G x T x C:
    `total[c] pop[g] w[g,c] h[g,t,c] / D[c]` (MODEL.md "Mean and likelihood" of "Geography")."""
    p = unpack(theta, data)
    v = model.parameter_values(p, data)
    total = v["effect"] * data.effect_scale
    eta = np.exp(p["log_eta"])
    out = np.empty((data.n_geos, data.n_times, data.n_channels))
    j = 0
    for i in range(data.n_channels):
        h = channel_shapes(data, i, v["alpha"][i], v["ec"][i], v["slope"][j] if data.is_rf[i] else 1.0)[0]
        j += int(data.is_rf[i])
        w = np.exp(eta[i] * p["z"][:, i])
        _, big_d = _spread(data, h, w)
        out[:, :, i] = total[i] * data.population[:, None] * w[:, None] * h / big_d
    return out


def baseline(theta: np.ndarray, data: GeoData) -> np.ndarray:
    """Each geo's baseline in each period in KPI units, G x T: `((B bs)[t] + tau[g] + sum_k
    xc[g,t,k] gamma[g,k]) sd + ybar`, times `pop[g]` (MODEL.md "Results of a geo model")."""
    p = constrain(theta, data)
    g, t = data.n_geos, data.n_times
    xc = data.controls.reshape(g, t, data.n_controls)
    mean = (data.base @ p["b"][: data.n_shared])[None, :] + p["tau"][:, None]
    for k in range(data.n_controls):
        mean = mean + xc[:, :, k] * p["gamma"][:, k][:, None]
    return (mean * data.y_std + data.y_mean) * data.population[:, None]


def quick_start(data: model.ModelData) -> np.ndarray:
    """model.quick_start(), with the hierarchy's blocks at 0: `z`, `tau`, `dev`, and `log_eta`
    and `log_xi` (eta = xi = 1); every `log_sigma` at 0 (MODEL.md "Quick estimate and sampler")."""
    national = model.quick_start(data)
    if not isinstance(data, GeoData):
        return national
    rest = data.n_params - (national.size - 1)
    return np.concatenate([national[:-1], np.zeros(rest)])


def quick_estimate(
    data: model.ModelData, start: np.ndarray | None = None, max_iterations: int = model.QUICK_MAX_ITERATIONS
) -> dict:
    """The posterior mode by the L-BFGS of model.quick_estimate(), from quick_start();
    `max_iterations` stops it early, as there."""
    x = quick_start(data) if start is None else np.asarray(start, dtype=np.float64)
    return model.maximize(lambda theta: logp_and_grad(theta, data), x, max_iterations)
