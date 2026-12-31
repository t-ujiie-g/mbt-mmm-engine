"""The next move of a geo model, a plan per geo, against refitting with the plan's periods appended,
on the trials of geo_trials.py (MODEL.md "Next move of a geo model").
    .venv/bin/python bench/decisions/geo_next_move.py --cache DIR [--first-seed F] [--seeds N] [--report NAME]"""

from __future__ import annotations

import argparse
import json
import math
import subprocess
from concurrent.futures import ProcessPoolExecutor
from functools import partial
from pathlib import Path

import numpy as np

from geo_trials import CHANNELS, geo_trial  # it puts bench/reference on the path
from results import ROOT, saved, write_result

import geo_post_reference as geo_post
import geo_reference as geo
import model_reference as model
import post_reference as post
import transform_reference as transform
from next_move import log_width
from synthetic import WEEKS_PER_YEAR

KINDS = ("steady", "seasonal", "low_variation")
GEOS = (2, 5, 10)
WEEKS = 104
THREADS = 4
REPLICATIONS = 30
METHODS = ("importance", "gaussian", "projected")
# The bar, set before any seed was run through: a method's predictions are as near the refits as those
# of the next moves there are, a gap_median of at most 0.07 and a gap_q90 of at most 0.2, on every seed.
# Name, channel changed (None for none), the multiplier of its mean spend, whether in every second geo
# alone, and the weeks.
PLANS = (
    ("flat", None, 1.0, False, 13),
    ("local_half_x2", "local", 2.0, True, 13),
    ("local_half_x0", "local", 0.0, True, 13),
    ("flights_half_x0", "flights", 0.0, True, 13),
    ("local_all_x2", "local", 2.0, False, 13),
    ("local_half_x2_4w", "local", 2.0, True, 4),
    ("local_half_x0_26w", "local", 0.0, True, 26),
)


def planned_spend(trial: dict, plan: tuple) -> list[np.ndarray]:
    """Each channel at its mean of the last year, but for the change of `plan`."""
    _, changed, times, half, weeks = plan
    out = []
    for name, spend in zip(CHANNELS, trial["spend"]):
        mean = np.asarray(spend)[..., -52:].mean(axis=-1)
        if name == changed:
            mean = mean * np.where(np.arange(mean.size) % 2 == 0, times, 1.0 if half else times)
        out.append(np.round(np.repeat(np.expand_dims(mean, -1), weeks, axis=-1), 2))
    return out


def make_trial(kind: str, geos: int, seed: int, **later) -> dict:
    effect = ("large", "medium")[(KINDS.index(kind) + GEOS.index(geos) + seed) % 2]
    return geo_trial(kind, effect, geos, WEEKS, seed, **later)


def fit(trial: dict, draws: bool = False) -> dict:
    """A run of the engine (geo_next_move_fit.mjs)."""
    payload = {key: trial[key] for key in ("kpi", "spend", "population", "periods_per_year")}
    script = str(ROOT / "bench" / "decisions" / "geo_next_move_fit.mjs")
    out = subprocess.run(["node", script], input=json.dumps({**payload, "periods": WEEKS, "draws": draws}), capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def fit_before(work: tuple[str, int, int], cache: Path) -> dict:
    return saved(cache / "before" / "_".join(map(str, work)), lambda: fit(make_trial(*work), draws=True))


def expected(draws: np.ndarray, data: geo.GeoData, shared: np.ndarray, media: list) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Per draw the expected KPI of each geo and period of the plan (S x G x H), the noise of each geo
    (S x G) and the logs of the channels' totals (S x C)."""
    g, h, t = data.n_geos, shared.shape[0], data.n_times
    _, controls, xs, _ = geo_post.happened(data, shared, [], {"controls": [], "media": media, "frequency": [None] * data.n_channels})
    joined = [np.hstack([data.by_geo(data.media[:, c]), x]) for c, x in enumerate(xs)]
    means, noise, logs = [], [], []
    for theta in draws:
        p = geo.constrain(theta, data)
        mean = geo_post.geo_baseline(p, data, shared, controls)
        totals = [geo_post._total(p, data, c) for c in range(data.n_channels)]
        for c, x in enumerate(joined):
            shapes = geo_post.weighted_shapes(p, data, c, x)
            mean = mean + totals[c] * shapes[:, t:] / shapes[:, :t].sum()
        assert mean.shape == (g, h)
        means.append(mean)
        noise.append(geo_post.noise_scales(p, data))
        logs.append(np.log(totals))
    return np.array(means), np.array(noise), np.array(logs)


def weights_of(log_lik: np.ndarray) -> tuple[np.ndarray, float]:
    w = np.exp(log_lik - log_lik.max())
    w = np.minimum(w, w.mean() * math.sqrt(w.size))
    return w, float(w.sum() ** 2 / (w * w).sum())


def predictions(means: np.ndarray, noise: np.ndarray, logs: np.ndarray, seed: int) -> dict:
    """The narrowing each of METHODS predicts: `importance`, the weights of "Next move" over every geo
    and period; `gaussian`, the draws taken as jointly normal; `projected`, the weights of each
    channel's best linear guess of its effect from the plan's KPI, one number per replication."""
    s, c = logs.shape
    m = means.reshape(s, -1)
    sd = np.repeat(noise, means.shape[2], axis=1)
    variance = (sd**2).mean(axis=0)
    centred, about = m - m.mean(axis=0), logs - logs.mean(axis=0)
    cross = centred.T @ about / s
    gain = np.linalg.solve(centred.T @ centred / s + np.diag(variance), cross)
    explained = (gain * cross).sum(axis=0) / about.var(axis=0)
    before = [log_width(np.exp(logs[:, i])) for i in range(c)]
    rng = np.random.default_rng(seed)
    ratios = {"importance": [], "projected": []}
    ess = {"importance": [], "projected": []}
    guess, guess_var = m @ gain, sd**2 @ gain**2
    for _ in range(REPLICATIONS):
        k = int(rng.integers(s))
        y = m[k] + sd[k] * rng.standard_normal(m.shape[1])
        w, n = weights_of(-0.5 * (((y - m) / sd) ** 2).sum(axis=1) - np.log(sd).sum(axis=1))
        ess["importance"].append([n / s] * c)
        ratios["importance"].append([log_width(np.exp(logs[:, i]), w) / before[i] for i in range(c)])
        own = [weights_of(-0.5 * (y @ gain[:, i] - guess[:, i]) ** 2 / guess_var[:, i] - 0.5 * np.log(guess_var[:, i])) for i in range(c)]
        ess["projected"].append([n / s for _, n in own])
        ratios["projected"].append([log_width(np.exp(logs[:, i]), w) / before[i] for i, (w, _) in enumerate(own)])
    return {
        "gaussian": np.sqrt(np.maximum(1.0 - explained, 0.0)).tolist(),
        **{key: np.mean(r, axis=0).tolist() for key, r in ratios.items()},
        "ess_share": {key: np.median(e, axis=0).tolist() for key, e in ess.items()},
    }


def run_plan(work: tuple[str, int, int, int], cache: Path) -> dict:
    kind, geos, seed, index = work

    def make() -> dict:
        trial = make_trial(kind, geos, seed)
        before = fit_before((kind, geos, seed), cache)
        plan = planned_spend(trial, PLANS[index])
        # The defaults of a geo model, but for the baseline, which is that of the run.
        cfg = {"n_knots": before["config"]["nKnots"], "fourier_order": before["config"]["fourierOrder"], "period": WEEKS_PER_YEAR, "max_lag": before["config"]["maxLag"]}
        base = np.hstack([transform.knot_design(WEEKS, cfg["n_knots"]), transform.fourier_design(WEEKS, WEEKS_PER_YEAR, cfg["fourier_order"])])
        data = geo.build_geo_data(np.asarray(trial["kpi"]), np.asarray(trial["population"]), [np.asarray(x) for x in trial["spend"]], base, [], cfg["max_lag"], coef_sd=model.coef_sd(cfg, base.shape[1]))
        shared, _ = post.future_base_design(WEEKS, cfg, PLANS[index][4], [], [])
        parts = expected(np.array(before["draws"]), data, shared, plan)
        later = make_trial(kind, geos, seed, plan=plan, noise_seed=1000 * (seed + 1) + index)
        both = lambda a, b: np.concatenate([np.asarray(a), np.asarray(b)], axis=-1).tolist()  # noqa: E731
        refit = fit({**trial, "kpi": both(trial["kpi"], later["later_kpi"]), "spend": [both(a, b) for a, b in zip(trial["spend"], plan)]})
        return {
            "trial": trial["name"],
            "kind": kind,
            "geos": geos,
            "seed": seed,
            "plan": PLANS[index][0],
            "weeks": PLANS[index][4],
            **predictions(*parts, seed=index),
            "refit": [a / b for a, b in zip(refit["widths"], before["widths"])],
        }

    return saved(cache / f"{kind}_{geos}_{seed}_{index}.json", make)


def gaps(rows: list[dict], method: str) -> dict:
    """How far the predicted log ratios of `rows`, one per plan and channel, are from the refits'."""
    if not rows:
        return {"pairs": 0}
    got, found = (np.log([r[of] for r in rows]) for of in (method, "refit"))
    gap = np.abs(got - found)
    return {
        "pairs": len(rows),
        "predicted_mean": float(np.exp(got.mean())),
        "refit_mean": float(np.exp(found.mean())),
        "correlation": float(np.corrcoef(got, found)[0, 1]) if len(rows) > 2 else math.nan,
        "gap_median": float(np.median(gap)),
        "gap_q90": float(np.quantile(gap, 0.9)),
    }


ESS_EDGES = {"importance": (0.0, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.4, 1.01), "projected": (0.0, 0.2, 0.4, 0.6, 0.8, 0.9, 1.01)}


def report(plans: list[dict]) -> dict:
    rows = [
        {"kind": p["kind"], "geos": p["geos"], "plan": p["plan"], "weeks": p["weeks"], "channel": name, "refit": p["refit"][i], "ess": {k: v[i] for k, v in p["ess_share"].items()}, **{m: p[m][i] for m in METHODS}}
        for p in plans
        for i, name in enumerate(CHANNELS)
    ]
    by = lambda key, m: {str(v): gaps([r for r in rows if r[key] == v], m) for v in dict.fromkeys(r[key] for r in rows)}  # noqa: E731
    out = {}
    for m in METHODS:
        out[m] = {"all": gaps(rows, m), **{f"by_{key}": by(key, m) for key in ("geos", "kind", "plan", "channel")}}
        if m in ESS_EDGES:
            e = ESS_EDGES[m]
            out[m]["by_ess_share"] = {f"{lo:g} to {min(hi, 1):g}": gaps([r for r in rows if lo <= r["ess"][m] < hi], m) for lo, hi in zip(e, e[1:])}
    return out


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache", type=Path, required=True, help="where each plan's answer is kept, so that a stopped run goes on")
    parser.add_argument("--first-seed", type=int, default=0)
    parser.add_argument("--seeds", type=int, default=1)
    parser.add_argument("--report", help="only read the cache, and write bench/results/<name>.json")
    args = parser.parse_args()
    seeds = range(args.first_seed, args.first_seed + args.seeds)
    trials = [(k, g, s) for s in seeds for g in GEOS for k in KINDS]
    work = [(*trial, i) for trial in trials for i in range(len(PLANS))]
    if args.report:
        plans = [json.loads((args.cache / f"{'_'.join(map(str, w))}.json").read_text()) for w in work]
        settings = {"seeds": list(seeds), "weeks": WEEKS, "replications": REPLICATIONS}
        write_result(args.report, {"settings": settings, **report(plans), "plans": plans})
        return
    (args.cache / "before").mkdir(parents=True, exist_ok=True)
    subprocess.run(["npm", "run", "build"], cwd=ROOT / "npm", check=True, stdout=subprocess.DEVNULL)
    with ProcessPoolExecutor(THREADS) as pool:
        list(pool.map(partial(fit_before, cache=args.cache), trials))
        list(pool.map(partial(run_plan, cache=args.cache), work))


if __name__ == "__main__":
    main()
