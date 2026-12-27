"""Meridian itself against the Python reference: the log density and the results of the same
parameters, on synthetic data (docs/dev/COMMANDS.md "Against Meridian"). Not part of the CI: it
needs an environment of its own, bench/checks/meridian-requirements.txt."""

from __future__ import annotations

import os
import sys
import warnings
from pathlib import Path

os.environ.update(MERIDIAN_BACKEND="jax", MERIDIAN_ENABLE_JAX_X64="true", TF_CPP_MIN_LOG_LEVEL="3")
BENCH = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(BENCH / "reference"), str(BENCH / "decisions")]

import arviz as az  # noqa: E402
import meridian  # noqa: E402
import numpy as np  # noqa: E402
from meridian import backend  # noqa: E402
from meridian.analysis import analyzer  # noqa: E402
from meridian.data import nd_array_input_data_builder as builder  # noqa: E402
from meridian.model import model as meridian_model  # noqa: E402
from meridian.model import spec  # noqa: E402

import dataset_models  # noqa: E402
import geo_reference as geo  # noqa: E402
import model_reference as model  # noqa: E402
import post_reference as post  # noqa: E402
import synthetic  # noqa: E402
import synthetic_geo  # noqa: E402
from results import write_result  # noqa: E402

DRAWS = 40
SPREAD = 0.3
SEED = 20261224
MULTIPLIERS = (0.5, 1.0, 1.01, 2.0)
TOLERANCE = 1e-9
HALF_LOG_2PI = 0.5 * np.log(2.0 * np.pi)
# Each kind of channel: its suffix in Meridian's names, and its effect there.
KINDS = {"media": ("m", "roi_m"), "rf": ("rf", "roi_rf"), "organic": ("om", "contribution_om")}


def comparable(dataset: dict, n_knots: int, history: int) -> dict:
    """The dataset with the baseline both can state: `n_knots` knots at whole periods, no
    seasonality, no groups of media, its first `history` periods before the KPI."""
    out = dataset_models.with_history(dataset, history) if history else dict(dataset)
    out["all_dates"] = dataset["dates"]
    if (len(out["dates"]) - 1) % (n_knots - 1) != 0:
        raise ValueError("the knots are not at whole periods")
    out["config"] = {**dataset["config"], "n_knots": n_knots, "fourier_order": 0, "group_rho": 0.0}
    return out


def by_geo(dataset: dict, x) -> np.ndarray:
    """A series as geos x periods; one of the country is allocated by population."""
    x = np.asarray(x, dtype=np.float64)
    if "geos" not in dataset:
        return x[None, :]
    pop = dataset["population"]
    return x if x.ndim == 2 else pop[:, None] / pop.sum() * x[None, :]


def columns(dataset: dict, key: str) -> list:
    """The dataset's `key`, one series per channel."""
    values = dataset.get(key, dataset["spend"])
    return list(values) if isinstance(values, list) else list(np.asarray(values).T)


def kinds(dataset: dict) -> dict[str, list[int]]:
    """The channels of each kind of KINDS, those without any left out."""
    out = {"media": [], "rf": [], "organic": []}
    for c, s in enumerate(dataset.get("specs", [{}] * len(dataset["channels"]))):
        kind = "organic" if s.get("effect") == "share" else "rf" if s.get("variable") == "reach_frequency" else "media"
        out[kind].append(c)
    return {kind: at for kind, at in out.items() if at}


def stated_in_meridian(dataset: dict, sigma_per_geo: bool) -> meridian_model.Meridian:
    """The dataset as a Meridian model with Meridian's own default priors."""
    dates, all_dates = dataset["dates"], dataset["all_dates"]
    geos = dataset.get("geos", ["national_geo"])
    stack = lambda key, at: np.stack([by_geo(dataset, columns(dataset, key)[c]) for c in at], axis=-1)  # noqa: E731
    names = lambda at: [dataset["channels"][c] for c in at]  # noqa: E731
    b = builder.NDArrayInputDataBuilder(kpi_type="revenue")
    b.geos, b.time_coords, b.media_time_coords = geos, dates, all_dates
    b = b.with_kpi(by_geo(dataset, dataset["kpi"]))
    b = b.with_population(np.asarray(dataset.get("population", [1.0]), dtype=np.float64))
    controls = [np.broadcast_to(np.asarray(v, dtype=np.float64), (len(geos), len(dates))) for v in dataset["controls"].values()]
    b = b.with_controls(np.stack(controls, axis=-1), list(dataset["controls"]))
    for kind, at in kinds(dataset).items():
        if kind == "media":
            b = b.with_media(stack("media", at), stack("spend", at), names(at))
        elif kind == "organic":
            b = b.with_organic_media(stack("media", at), names(at))
        else:
            frequency = np.stack([np.broadcast_to(columns(dataset, "frequency")[c], (len(geos), len(all_dates))) for c in at], axis=-1)
            b = b.with_reach(stack("media", at), frequency, stack("spend", at), names(at))
    settings = spec.ModelSpec(knots=dataset["config"]["n_knots"], max_lag=dataset["config"]["max_lag"], unique_sigma_for_each_geo=sigma_per_geo)
    return meridian_model.Meridian(input_data=b.build(), model_spec=settings)


def in_meridians_names(dataset: dict, data: model.ModelData, theta: np.ndarray) -> dict[str, np.ndarray]:
    """The parameters at `theta` under Meridian's names. A national model has no spread between
    geos: its deviations are 0 and so are their scales."""
    p = geo.constrain(theta, data)
    c, kc = data.n_channels, len(dataset["controls"])
    g = len(dataset.get("geos", [0]))
    shared = data.base.shape[1] - (0 if g > 1 else kc)
    eta, z = p.get("eta", np.zeros(c)), p.get("z", np.zeros((g, c)))
    out = {
        "knot_values": p["b"][:shared],
        "gamma_c": p["b"][shared:],
        "sigma": p["sigma"] if p["sigma"].size > 1 else p["sigma"].reshape(()),
        "tau_g_excl_baseline": np.delete(p["tau"], data.baseline_geo) if g > 1 else np.zeros(0),
        "xi_c": p.get("xi", np.zeros(kc)),
        "gamma_gc_dev": p.get("dev", np.zeros((g, kc))),
    }
    for kind, at in kinds(dataset).items():
        suffix, effect = KINDS[kind]
        out[effect] = p["effect"][at]
        for name, values in (("alpha", p["alpha"]), ("ec", p["ec"]), ("slope", p["slope"]), ("eta", eta)):
            out[f"{name}_{suffix}"] = values[at]
        out[f"beta_g{suffix}_dev"] = z[:, at]
    return out


def log_jacobian(data: model.ModelData, theta: np.ndarray) -> float:
    """log |d parameters / d theta|, as Meridian's density is over the parameters themselves."""
    u, p = geo.unpack(theta, data) if isinstance(data, geo.GeoData) else model.unpack(theta, data), geo.constrain(theta, data)
    e, a, ec = p["effect"], p["alpha"], p["ec"]
    width = model.EC_HI - model.EC_LO
    out = np.sum(np.where(data.is_share, np.log(e) + np.log1p(-e), np.log(e))) + np.sum(np.log(a) + np.log1p(-a))
    out += np.sum(np.where(data.is_rf, np.log(ec - model.RF_EC_SHIFT), np.log(ec - model.EC_LO) + np.log((model.EC_HI - ec) / width)))
    return float(out + sum(np.sum(u[name]) for name in ("log_slope", "log_sigma", "log_eta", "log_xi") if name in u))


def largest_gap(ours: np.ndarray, theirs) -> float:
    """The largest difference, relative to the largest value of ours."""
    ours, theirs = np.asarray(ours), np.asarray(theirs)
    if ours.shape != theirs.shape:
        raise ValueError(f"shapes {ours.shape} and {theirs.shape}")
    return float(np.max(np.abs(ours - theirs)) / np.max(np.abs(ours)))


def compare(dataset: dict, sigma_per_geo: bool = False) -> dict:
    """The largest differences between the two over random parameters around the quick estimate."""
    national = "geos" not in dataset
    data = dataset_models.model_data(dataset) if national else dataset_models.geo_model_data(dataset, sigma_per_geo=sigma_per_geo)
    mmm = stated_in_meridian(dataset, sigma_per_geo)
    centre = geo.quick_start(data)
    draws = centre + SPREAD * np.random.default_rng(SEED).normal(size=(DRAWS, centre.size))
    named = [in_meridians_names(dataset, data, theta) for theta in draws]
    order = [c for at in kinds(dataset).values() for c in at]

    density = mmm.posterior_sampler_callable._get_joint_dist_sampling()
    unused = (data.n_channels + len(dataset["controls"])) * HALF_LOG_2PI if national else 0.0
    ours = np.array([geo.logp_and_grad(theta, data)[0] for theta in draws])
    theirs = np.array([float(density.log_prob({k: backend.to_tensor(v) for k, v in p.items()})) for p in named])
    theirs += np.array([log_jacobian(data, theta) for theta in draws]) + unused

    latents = {k: np.stack([p[k] for p in named])[None] for k in named[0]}
    rebuilt = mmm.posterior_sampler_callable._reconstruct_posteriors(
        latents={k: backend.to_tensor(v) for k, v in latents.items()}, rng_handler=backend.RNGHandler(SEED), batch_size=DRAWS
    )
    inference_data = az.from_dict(
        posterior={**latents, **rebuilt},
        coords=mmm.model_context.create_inference_data_coords(1, DRAWS),
        dims=mmm.model_context.create_inference_data_dims(),
    )
    look = analyzer.Analyzer(model_context=mmm.model_context, inference_data=inference_data)
    over = {"use_kpi": True, "include_non_paid_channels": True}
    parts = [post.decompose(theta, data) for theta in draws]
    contribution = np.stack([part[:, order] for _, part in parts])
    fit = np.stack([base + part.sum(axis=1) for base, part in parts])
    paid = [c for c in order if not data.is_share[c]]
    curves = np.array([[post.response_curve(theta, data, c, np.array(MULTIPLIERS)) for c in order] for theta in draws])
    their_curves = np.stack([np.asarray(look.incremental_outcome(scaling_factor1=m, **over))[0] for m in MULTIPLIERS], axis=-1)
    roi = np.stack([geo.constrain(theta, data)["roi"][paid] for theta in draws])
    step = MULTIPLIERS.index(1.01)
    at_paid = [order.index(c) for c in paid]
    rise = (curves[:, at_paid, step] - curves[:, at_paid, step - 1]) / (0.01 * data.spend_total[paid])
    return {
        "periods": len(dataset["dates"]),
        "history": dataset.get("history", 0),
        "parameters": int(centre.size),
        "log_density": largest_gap(ours, theirs),
        "fit": largest_gap(fit, look.expected_outcome(aggregate_times=False, use_kpi=True)[0]),
        "contributions_by_period": largest_gap(contribution, look.incremental_outcome(aggregate_times=False, **over)[0]),
        "roi": largest_gap(roi, look.roi(use_kpi=True)[0]),
        "marginal_roi_of_1_percent": largest_gap(rise, look.marginal_roi(use_kpi=True)[0]),
        "response_curves": largest_gap(curves, their_curves),
    }


def main() -> None:
    national, mixed, small, video = synthetic.weekly_3ch(), synthetic.weekly_mixed(), synthetic_geo.geo_small(), synthetic_geo.geo_skewed()
    cases = {
        "weekly_3ch": (national, 6, 0, False),
        "weekly_3ch, media before the KPI": (national, 8, 8, False),
        "weekly_mixed": (mixed, 6, 0, False),
        "geo_small": (small, 2, 0, False),
        "geo_small, media before the KPI, sigma per geo": (small, 6, 8, True),
        "geo_skewed": (video, 2, 0, False),
    }
    out = {}
    for name, (dataset, n_knots, history, sigma_per_geo) in cases.items():
        out[name] = compare(comparable(dataset, n_knots, history), sigma_per_geo)
        print(name, out[name], flush=True)
    write_result("meridian", {"meridian": meridian.__version__, "draws": DRAWS, "seed": SEED, "tolerance": TOLERANCE, "cases": out})
    far = [f"{name}, {what}: {v:.1e}" for name, case in out.items() for what, v in case.items() if isinstance(v, float) and not v < TOLERANCE]
    if far:
        sys.exit("\n".join(["further from Meridian than the tolerance:", *far]))


if __name__ == "__main__":
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        main()
