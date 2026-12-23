"""The goldens of the national model: its transforms, density and quick estimate, the random numbers,
the sampler and the diagnostics."""

from __future__ import annotations

import numpy as np

import diagnostics_reference as diagnostics
import geo_reference as geo
import model_reference as model
import num_reference as num
import post_reference as post
import sampler_reference as sampler
import synthetic
import transform_reference as transform
from dataset_files import DATASETS, read_csv
from dataset_models import base_design, model_data, model_of
from goldens_common import MULTIPLIERS, N_POINTS, POINT_SEED, all_finite, channel_descriptions, constrained_json, density_points, draws_near_start, random_theta


def transforms_golden(weekly: dict) -> dict:
    x = np.round(np.random.default_rng(1).lognormal(0.0, 1.0, 24), 6)
    x[[3, 4, 11]] = 0.0
    cases = [(0.3, 8), (0.7, 8), (0.05, 3), (0.95, 12)]
    a = np.round(np.linspace(0.0, 3.0, 13), 6)
    _, medians = transform.scale_media(weekly["spend"])
    _, mean, std = transform.scale_kpi(weekly["kpi"])
    return {
        "adstock": [
            {
                "x": x.tolist(),
                "alpha": alpha,
                "max_lag": lag,
                "out": transform.adstock(x, alpha, lag).tolist(),
                "dalpha": transform.adstock_dalpha(x, alpha, lag).tolist(),
            }
            for alpha, lag in cases
        ],
        "hill": [{"a": a.tolist(), "ec": ec, "out": transform.hill(a, ec).tolist()} for ec in (0.1, 0.8, 10.0)],
        "knot_design": [
            {"n_times": t, "n_knots": k, "rows": transform.knot_design(t, k).tolist()}
            for t, k in ((5, 1), (10, 4), (7, 7), (12, 2))
        ],
        "fourier_design": [
            {"n_times": 8, "period": synthetic.WEEKS_PER_YEAR, "order": 2,
             "rows": transform.fourier_design(8, synthetic.WEEKS_PER_YEAR, 2).tolist()}
        ],
        "scale": {"dataset": weekly["name"], "media_medians": medians.tolist(), "kpi_mean": mean, "kpi_std": std},
    }


def logp_golden(dataset: dict) -> dict:
    data = model_data(dataset)
    _, names = base_design(dataset)
    rng = np.random.default_rng(POINT_SEED)
    thetas = np.array([random_theta(rng, data) for _ in range(N_POINTS)])
    return {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "base_columns": names,
        "n_times": data.n_times,
        "n_channels": data.n_channels,
        "n_params": data.n_params,
        "parameter_order": "log_roi[C], logit_alpha[C], ec_raw[C], b[K], log_sigma",
        "points": density_points(thetas, data),
    }


# A seasonal prior that shrinks with order (MODEL.md "Priors"), on a higher order than the default.
SEASON_CONFIG = {"fourier_order": 6, "season_sd": 0.5, "season_power": 1.0}


def season_golden(dataset: dict) -> dict:
    """logp_golden() with SEASON_CONFIG, and the prior width of each baseline column."""
    dataset = {**dataset, "config": {**dataset["config"], **SEASON_CONFIG}}
    data = model_data(dataset)
    return {**logp_golden(dataset), "coef_sd": data.coef_sd.tolist()}


# A prior that correlates the log ROIs of a group (MODEL.md "Groups of media"): every channel of
# weekly_mixed in one group, so its three channels with an ROI share the prior and its share does not.
GROUP_RHO = 0.5


def group_golden(dataset: dict) -> dict:
    """The log density and gradient of a dataset of CHANNEL_DATASETS with all its channels in one
    group, correlated by GROUP_RHO, at points around the centre of the priors."""
    dataset = {**dataset, "group": [0] * len(dataset["channels"]), "config": {**dataset["config"], "group_rho": GROUP_RHO}}
    data = model_data(dataset)
    rng = np.random.default_rng(POINT_SEED)
    thetas = draws_near_start(rng, data, N_POINTS)
    return {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "group": dataset["group"],
        "pooled": model.grouped_roi(data),
        "n_params": data.n_params,
        "points": density_points(thetas, data),
    }


def timed_description(dataset: dict) -> dict:
    """What a measurement needs to build the model of a dataset of TIMED_CHANNEL_DATASETS, with
    the keys of an entry of channels.json."""
    data = model_data(dataset)
    _, names = base_design(dataset)
    return {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "base_columns": names,
        "n_times": data.n_times,
        "n_channels": data.n_channels,
        "n_rf": data.n_rf,
        "n_params": data.n_params,
        "channels": channel_descriptions(dataset, data),
        "kpi_value": data.kpi_value,
    }


def channels_golden(dataset: dict) -> dict:
    """What a port of the channels of MODEL.md "Channels" is checked against, piece by piece:
    how the model reads the dataset, the log density and gradient at points around the centre
    of the priors with the parameters there, and the results in KPI units at the first point."""
    data = model_data(dataset)
    _, names = base_design(dataset)
    _, medians = transform.scale_media(dataset["media"])
    rng = np.random.default_rng(POINT_SEED)
    thetas = draws_near_start(rng, data, N_POINTS)
    points = [{**point, "constrained": constrained_json(theta, data)} for point, theta in zip(density_points(thetas, data), thetas)]
    theta = thetas[0]
    p = model.constrain(theta, data)
    baseline, contrib = post.decompose(theta, data)
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "base_columns": names,
        "n_times": data.n_times,
        "n_channels": data.n_channels,
        "n_rf": data.n_rf,
        "n_params": data.n_params,
        "parameter_order": "effect[C], logit_alpha[C], ec_raw[C], log_slope[R], b[K], log_sigma",
        "channels": channel_descriptions(dataset, data),
        "kpi_value": data.kpi_value,
        "kpi_total": data.kpi_total,
        "kpi_mean": data.y_mean,
        "kpi_std": data.y_std,
        "spend_total": data.spend_total.tolist(),
        "media_medians": medians.tolist(),
        "effect_scale": data.effect_scale.tolist(),
        "ec_log_norm": data.ec_log_norm.tolist(),
        "start": model.quick_start(data).tolist(),
        "points": points,
        "decomposition": {
            "point": 0,
            "shapes": post.media_shapes(data, p["alpha"], p["ec"], p["slope"]).tolist(),
            "baseline": baseline.tolist(),
            "contributions": contrib.tolist(),
            "contribution_totals": contrib.sum(axis=0).tolist(),
            "multipliers": MULTIPLIERS,
            "response_curves": [
                post.response_curve(theta, data, c, np.array(MULTIPLIERS)).tolist() for c in range(data.n_channels)
            ],
        },
    }
    assert all_finite(golden), "a non-finite value in the channels golden"
    return golden


QUICK_PATH = 20


def quick_golden(dataset: dict) -> dict:
    """The quick estimate of the model of a national or geo dataset, and its first iterations."""
    data = model_of(dataset)
    found = geo.quick_estimate(data)
    path = [geo.quick_estimate(data, max_iterations=k) for k in range(1, QUICK_PATH + 1)]
    return {
        "dataset": dataset["name"],
        "start": geo.quick_start(data).tolist(),
        "path": [{"iterations": p["iterations"], "logp": p["logp"], "evaluations": p["evaluations"]} for p in path],
        "theta": found["theta"].tolist(),
        "logp": found["logp"],
        "iterations": found["iterations"],
        "evaluations": found["evaluations"],
        "stop": found["stop"],
    }


def diagnostics_golden() -> dict:
    """Small chains with known behaviour: independent, autocorrelated, one chain shifted, and ties."""
    rng = np.random.default_rng(3)
    independent = rng.normal(size=(4, 60))
    ar = np.empty((4, 61))
    ar[:, 0] = rng.normal(size=4)
    for t in range(1, 61):
        ar[:, t] = 0.8 * ar[:, t - 1] + 0.6 * rng.normal(size=4)
    shifted = rng.normal(size=(4, 60))
    shifted[0] += 1.5
    ties = np.round(rng.normal(size=(2, 40)), 0)
    cases = {"independent": independent, "autocorrelated": ar, "one_chain_shifted": shifted, "ties": ties}
    out = {
        "norm_ppf": [{"p": p, "z": num.norm_ppf(p)} for p in (1e-12, 1e-6, 0.001, 0.075, 0.3, 0.5, 0.925, 0.999999)],
        "cases": {},
    }
    for name, chains in cases.items():
        chains = np.round(chains, 6)
        out["cases"][name] = {"chains": chains.tolist(), "rhat": diagnostics.rhat(chains), "ess_bulk": diagnostics.ess_bulk(chains)}
    return out


RANDOM_SEEDS = [0, 1, 20261205, 2**53 - 1, 2**64 - 1]
RANDOM_CHAINS = 4


def halves(value: int) -> list[int]:
    """A 64-bit integer as its high and low 32 bits, which JSON numbers hold exactly."""
    return [value >> 32, value & 0xFFFFFFFF]


def random_golden() -> dict:
    streams = []
    for seed in RANDOM_SEEDS:
        for chain in range(RANDOM_CHAINS):
            rng = num.Rng(seed, chain)
            streams.append(
                {
                    "seed": halves(seed),
                    "chain": chain,
                    "u64": [halves(rng.next_u64()) for _ in range(8)],
                    "uniform": [rng.uniform() for _ in range(8)],
                    "normal": [rng.normal() for _ in range(9)],
                    "after": halves(rng.next_u64()),
                }
            )
    return {"streams": streams}


SAMPLER_TRACE_SEED = 20261205
SAMPLER_TRACE_CHAIN = 1
SAMPLER_TRACE_WARMUP = 50
SAMPLER_TRACE_DRAWS = 10
# The traces check the algorithm, not the defaults: they keep the target they were made with.
SAMPLER_TRACE_TARGET_ACCEPT = 0.95
# (dataset, what the scale is estimated from)
SAMPLER_TRACES = [("weekly_short", "draws"), ("weekly_short", "draws_and_gradients"), ("weekly_3ch", "draws")]


def sampler_trace(
    data: model.ModelData,
    mode: np.ndarray,
    scale_from: str,
    warmup: int = SAMPLER_TRACE_WARMUP,
    draws: int = SAMPLER_TRACE_DRAWS,
    transitions: int | None = None,
) -> dict:
    """One chain started near `mode`, as `sampler.sample_chain` runs it: the start, the scale and
    step size the chain begins with, every transition (or the first `transitions`), and the
    scale it ends with."""
    rng = num.Rng(SAMPLER_TRACE_SEED, SAMPLER_TRACE_CHAIN)
    start = sampler.chain_start(mode, rng)
    chain = sampler.Chain(
        data, rng, start, warmup=warmup, target_accept=SAMPLER_TRACE_TARGET_ACCEPT, scale_from=scale_from
    )
    trace = {
        "start": start.tolist(),
        "initial_scale": chain.scale.tolist(),
        "initial_step": chain.step,
        "transitions": [],
    }
    for _ in range(warmup + draws if transitions is None else transitions):
        t = chain.transition()
        trace["transitions"].append(
            {
                "theta": t["theta"].tolist(),
                "logp": float(t["logp"]),
                "energy": float(t["energy"]),
                "index": int(t["index"]),
                "depth": int(t["depth"]),
                "n_steps": int(t["n_steps"]),
                "diverging": bool(t["diverging"]),
                "max_depth_reached": bool(t["max_depth_reached"]),
                "accept": float(t["accept"]),
                "accept_sym": float(t["accept_sym"]),
                "step": float(t["step"]),
                "warmup": bool(t["warmup"]),
            }
        )
    trace["final_scale"] = chain.scale.tolist()
    return trace


def sampler_golden() -> dict:
    """Short traces of the reference sampler on the committed datasets. Each starts from the
    mode stored with it, so that a reader of the golden does not depend on its own quick estimate."""
    makers = {make.__name__: make for make in DATASETS}
    traces = []
    for name, scale_from in SAMPLER_TRACES:
        data = model_data(read_csv(makers[name]()))
        mode = model.quick_estimate(data)["theta"]
        traces.append(
            {"dataset": name, "scale_from": scale_from, "mode": mode.tolist(), **sampler_trace(data, mode, scale_from)}
        )
    golden = {
        "settings": {
            "seed": SAMPLER_TRACE_SEED,
            "chain": SAMPLER_TRACE_CHAIN,
            "warmup": SAMPLER_TRACE_WARMUP,
            "draws": SAMPLER_TRACE_DRAWS,
            "target_accept": SAMPLER_TRACE_TARGET_ACCEPT,
            "max_depth": sampler.SAMPLER_MAX_DEPTH,
        },
        "traces": traces,
    }
    assert all_finite(golden), "a non-finite value in the sampler golden"
    return golden
