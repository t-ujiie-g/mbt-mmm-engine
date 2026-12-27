"""The goldens of what is reported from the draws of a national model."""

from __future__ import annotations

from functools import partial

import numpy as np

import funnel_reference as funnel
import geo_post_reference as geo_post
import model_reference as model
import post_reference as post
import reliability_reference as reliability
import synthetic_funnel
from dataset_models import geo_model_data, head, model_data
from goldens_common import FORECAST_NOISE_SEED, FORECAST_SCALE, FORECAST_SEED, MULTIPLIERS, POINT_SEED, draws_near_start, nan_to_none, random_theta


def media_over(dataset: dict, periods: slice) -> tuple[np.ndarray, np.ndarray | None]:
    """The channels' variables over `periods` of a national dataset, and their frequencies if any."""
    media = np.asarray(dataset.get("media", dataset["spend"]), dtype=np.float64)[periods]
    return media, np.asarray(dataset["frequency"], dtype=np.float64)[periods] if "frequency" in dataset else None


def decompose_golden(dataset: dict) -> dict:
    data = model_data(dataset)
    theta = random_theta(np.random.default_rng(POINT_SEED), data)
    baseline, contrib = post.decompose(theta, data)
    return {
        "dataset": dataset["name"],
        "theta": theta.tolist(),
        "baseline": baseline.tolist(),
        "contributions": contrib.tolist(),
        "contribution_totals": contrib.sum(axis=0).tolist(),
        "multipliers": MULTIPLIERS,
        "response_curves": [
            post.response_curve(theta, data, c, np.array(MULTIPLIERS)).tolist() for c in range(data.n_channels)
        ],
    }


# Every golden here but decompose.json reads RESULTS_DRAWS points around the centre of the priors.
RESULTS_SEED = 7


def results_golden(datasets: list[dict]) -> dict:
    """post.results() over RESULTS_DRAWS points of each dataset, with the draws and the marginal
    ROI of each channel at the first draw."""
    rng = np.random.default_rng(RESULTS_SEED)
    out = {}
    for dataset in datasets:
        data = model_data(dataset)
        draws = draws_near_start(rng, data)
        summary = post.results(draws, data, np.array(MULTIPLIERS))
        out[dataset["name"]] = nan_to_none(
            {
                "config": dataset["config"],
                "multipliers": MULTIPLIERS,
                "draws": draws,
                "marginal_roi_first": [post.marginal_roi(draws[0], data, c) for c in range(data.n_channels)],
                **summary,
            }
        )
    return out


# reallocation.json: points around the centre of the priors standing in for draws, and the cases
# run on each dataset: the defaults, a larger budget within other bounds, and a budget above
# every upper bound, which is brought down to their sum.
REALLOCATION_SEED = 8
REALLOCATION_CASES = [
    {"name": "defaults"},
    {"name": "wider", "budget_scale": 1.2, "lower": 0.5, "upper": 1.5},
    {"name": "larger_budget", "budget_scale": 10.0},
    {"name": "bounds_above_budget", "budget_scale": 0.8, "lower": 1.2, "upper": 1.5},
]


def reallocation_golden(datasets: list[dict]) -> dict:
    """post.reallocate() on RESULTS_DRAWS points of each dataset, in each of REALLOCATION_CASES."""
    rng = np.random.default_rng(REALLOCATION_SEED)
    out = {}
    for dataset in datasets:
        data = model_data(dataset)
        draws = draws_near_start(rng, data)
        present = float(data.spend_total.sum())
        cases = []
        for case in REALLOCATION_CASES:
            budget = present * case["budget_scale"] if "budget_scale" in case else None
            lower = np.full(data.n_channels, case["lower"]) if "lower" in case else None
            upper = np.full(data.n_channels, case["upper"]) if "upper" in case else None
            got = post.reallocate(draws, data, budget, lower, upper)
            asked = {"budget_asked": budget, "lower": lower, "upper": upper}
            cases.append(
                nan_to_none(
                    {"name": case["name"], **{k: v for k, v in asked.items() if v is not None}, **got}
                )
            )
        out[dataset["name"]] = {"config": dataset["config"], "draws": draws.tolist(), "cases": cases}
    return out


# Results over spans of the data (MODEL.md "Results over a span"): a quarter, a burst, a span over
# the end of the data and the whole data.
SPANS_SEED = 14
SPANS = ((0, 13), (60, 4), (100, 56), (0, 156))


def spans_golden(datasets: list[dict]) -> dict:
    """post.spans() on RESULTS_DRAWS points of each dataset."""
    rng = np.random.default_rng(SPANS_SEED)
    out = {}
    for dataset in datasets:
        data = model_data(dataset)
        draws = draws_near_start(rng, data)
        spans = [s for s in SPANS if s[0] + s[1] <= data.n_times]
        out[dataset["name"]] = nan_to_none({"config": dataset["config"], "draws": draws.tolist(), "spans": post.spans(draws, data, dataset["kpi"], dataset["spend"], spans)})
    return out


# Response curves over periods (MODEL.md "Response curves over periods"): the whole data, four
# weeks, three runs of weeks apart taken together, and weeks where a channel has no spend.
PERIOD_CURVES_SEED = 15
PERIOD_SETS = (
    ("whole", None),
    ("weeks", list(range(60, 64))),
    ("apart", list(range(10, 14)) + list(range(60, 64)) + list(range(110, 114))),
    ("bursts", [3, 4, 5, 40, 41]),
)
PERIOD_MULTIPLIERS = (0.0, 0.5, 1.0, 1.5, 2.0, 3.0, 5.0)
# Amounts tried (MODEL.md "Trying amounts"): per channel a multiplier, cycled over the channels.
PERIOD_TRIALS = (("whole", (0.5, 2.0, 1.0, 5.0)), ("apart", (3.0, 0.0, 1.5, 0.8)))


def period_curves_golden(datasets: list[dict]) -> dict:
    """post.period_curves() on RESULTS_DRAWS points of each dataset, over each of PERIOD_SETS."""
    rng = np.random.default_rng(PERIOD_CURVES_SEED)
    out = {}
    for dataset in datasets:
        data = model_data(dataset)
        draws = draws_near_start(rng, data)
        sets = []
        for name, periods in PERIOD_SETS:
            chosen = list(range(data.n_times)) if periods is None else periods
            sets.append({"name": name, "periods": chosen, "channels": post.period_curves(draws, data, dataset["spend"], chosen, PERIOD_MULTIPLIERS)})
        trials = []
        for name, cycle in PERIOD_TRIALS:
            chosen = next(s["periods"] for s in sets if s["name"] == name)
            multipliers = [cycle[i % len(cycle)] for i in range(data.n_channels)]
            trials.append({"name": name, "periods": chosen, "multipliers": multipliers, **post.period_trial(draws, data, dataset["spend"], chosen, multipliers)})
        out[dataset["name"]] = nan_to_none({"config": dataset["config"], "multipliers": list(PERIOD_MULTIPLIERS), "draws": draws.tolist(), "sets": sets, "trials": trials})
    return out


# Totals over sets of periods (MODEL.md "Response curves over periods", "Totals"), on a national
# dataset, one with every kind of channel, one of geos and a full funnel.
PERIOD_TOTALS_SEED = 41
PERIOD_TOTALS_DRAWS = 5
PERIOD_TOTALS_SETS = [list(range(94)), [60, 61, 62, 63], [3, 4, 5, 40, 41]]
PERIOD_TOTALS_MULTIPLIERS = [0.0, 0.5, 1.0, 1.5, 3.0]


def _over_periods(seed: int, nationals: list[dict], geo_dataset: dict, funnel_dataset: dict, of_model, of_funnel) -> dict:
    """What `of_model(draws, data, spend)` or, of a full funnel, `of_funnel(draws, mediators, models,
    spend)` gives for each dataset, with the draws of each of its models."""
    rng = np.random.default_rng(seed)
    country = lambda spend: np.column_stack([geo_post.national_series(x) for x in spend])  # noqa: E731
    out = {}
    for dataset in (*nationals, geo_dataset):
        of_geos = dataset is geo_dataset
        data = geo_model_data(dataset) if of_geos else model_data(dataset)
        spend = country(dataset["spend"]) if of_geos else dataset["spend"]
        draws = draws_near_start(rng, data, PERIOD_TOTALS_DRAWS)
        out[dataset["name"]] = {"draws": [draws], "moved_by": [], **of_model(draws, data, spend)}
    models = synthetic_funnel.funnel_models(funnel_dataset)
    draws, *of_mediators = [draws_near_start(rng, data, PERIOD_TOTALS_DRAWS) for data in (models.outcome, *(m.data for m in models.mediators))]
    found = of_funnel(draws, of_mediators, models, country(funnel_dataset["spend"]))
    out[funnel_dataset["name"]] = {"draws": [draws, *of_mediators], "moved_by": [m.moved_by for m in models.mediators], **found}
    return nan_to_none(out)


def period_totals_golden(*datasets) -> dict:
    """period_totals() over PERIOD_TOTALS_SETS."""
    asked = (PERIOD_TOTALS_SETS, PERIOD_TOTALS_MULTIPLIERS)
    of_model = lambda *model: {"totals": post.period_totals(*model, *asked)}  # noqa: E731
    of_funnel = lambda *models: {"totals": funnel.period_totals(*models, *asked)}  # noqa: E731
    return {"sets": PERIOD_TOTALS_SETS, "multipliers": PERIOD_TOTALS_MULTIPLIERS, "datasets": _over_periods(PERIOD_TOTALS_SEED, *datasets, of_model, of_funnel)}


# Reallocations over sets of periods (MODEL.md "Budget reallocation", "Over a set of periods"): a
# month, periods apart with a larger budget within wider bounds, and a longer run of periods.
REALLOCATION_PERIODS_SEED = 52
REALLOCATION_PERIODS_STEPS = 200
REALLOCATION_PERIODS_CASES = [
    {"name": "month", "periods": [60, 61, 62, 63]},
    {"name": "apart", "periods": [3, 4, 5, 40, 41], "budget_scale": 1.2, "lower": 0.5, "upper": 1.5},
    {"name": "run", "periods": list(range(94)), "budget_scale": 0.8, "lower": 0.2, "upper": 2.0},
]


def reallocation_periods_golden(*datasets) -> dict:
    """reallocate_periods() in each of REALLOCATION_PERIODS_CASES."""

    def cases_of(reallocate, spend, n_channels: int) -> dict:
        cases = []
        for case in REALLOCATION_PERIODS_CASES:
            asked = {k: np.full(n_channels, case[k]) for k in ("lower", "upper") if k in case}
            if "budget_scale" in case:
                asked["budget"] = float(case["budget_scale"] * np.asarray(spend)[case["periods"]].sum())
            got = reallocate(case["periods"], steps=REALLOCATION_PERIODS_STEPS, **asked)
            if "budget" in asked:
                asked["budget_asked"] = asked.pop("budget")
            cases.append({"name": case["name"], "periods": case["periods"], **asked, **got})
        return {"cases": cases}

    of_model = lambda draws, data, spend: cases_of(partial(post.reallocate_periods, draws, data, spend), spend, data.n_channels)  # noqa: E731
    of_funnel = lambda draws, its, models, spend: cases_of(partial(funnel.reallocate_periods, draws, its, models, spend), spend, models.n_channels)  # noqa: E731
    return {"steps": REALLOCATION_PERIODS_STEPS, "datasets": _over_periods(REALLOCATION_PERIODS_SEED, *datasets, of_model, of_funnel)}


# forecast.json: points standing in for draws, the length of the plan, and its cases: the last
# FORECAST_HORIZON periods of each channel's variable times FORECAST_SCALE, with the controls at
# their mean, or with their last periods planned and the predicted KPI from FORECAST_NOISE_SEED.
FORECAST_HORIZON = 13


def forecast_golden(datasets: list[dict]) -> dict:
    """post.forecast() on RESULTS_DRAWS points of each dataset, for two plans."""
    rng = np.random.default_rng(FORECAST_SEED)
    out = {}
    for dataset in datasets:
        data = model_data(dataset)
        draws = draws_near_start(rng, data)
        h = FORECAST_HORIZON
        media, frequency = media_over(dataset, slice(-h, None))
        media = media * FORECAST_SCALE
        controls = [np.asarray(v, dtype=np.float64) for v in dataset["controls"].values()]
        cases = []
        for name, planned, seed in (
            ("controls_at_mean", [None] * len(controls), None),
            ("controls_planned", [v[-h:] for v in controls], FORECAST_NOISE_SEED),
        ):
            base, assumed = post.future_base_design(data.n_times, dataset["config"], h, controls, planned)
            got = post.forecast(draws, data, base, media, frequency, seed)
            case = {"name": name, "future_base": base, "assumed": assumed, **got}
            if seed is not None:
                case["noise_seed"] = seed
                case["controls_future"] = [v.tolist() for v in planned]
            cases.append(nan_to_none(case))
        out[dataset["name"]] = {
            "config": dataset["config"],
            "media_median": data.media_median.tolist(),
            "draws": draws.tolist(),
            "media": media.tolist(),
            **({"frequency": frequency.tolist()} if frequency is not None else {}),
            "cases": cases,
        }
    return out


# next_move.json: draws around the quick estimate, the plan's length, its cases (each channel's
# variable of the last periods, and the same with channel 0 paused) and the cases of the label.
NEXT_MOVE_SEED = 12
NEXT_MOVE_DRAWS = 200
NEXT_MOVE_WIDTH = 0.05
NEXT_MOVE_HORIZON = 8
NEXT_MOVE_NOISE_SEED = 20261212
NEXT_MOVE_LABELS = (
    (900.0, 2000, 156, 13, 52.1775, "high"),
    (799.0, 2000, 156, 13, 52.1775, "high"),
    (799.0, 2000, 156, 13, 52.1775, "low"),
    (float("nan"), 2000, 156, 13, 52.1775, "medium"),
    (1500.0, 2000, 40, 12, 52.1775, "high"),
    (1500.0, 2000, 40, 11, 52.1775, "high"),
    (1500.0, 2000, 52, 13, 52.1775, "high"),
    (10.0, 2000, 30, 3, 12.0, "medium"),
)


def next_move_golden(datasets: list[dict]) -> dict:
    """post.next_move() on NEXT_MOVE_DRAWS points around the quick estimate of each dataset, for
    two plans, and next_move_flags() and next_move_label() on NEXT_MOVE_LABELS."""
    rng = np.random.default_rng(NEXT_MOVE_SEED)
    out = {}
    for dataset in datasets:
        data = model_data(dataset)
        mode = model.quick_estimate(data)["theta"]
        draws = mode + NEXT_MOVE_WIDTH * rng.normal(0.0, 1.0, (NEXT_MOVE_DRAWS, data.n_params))
        h = NEXT_MOVE_HORIZON
        media, frequency = media_over(dataset, slice(-h, None))
        controls = [np.asarray(v, dtype=np.float64) for v in dataset["controls"].values()]
        base, _ = post.future_base_design(data.n_times, dataset["config"], h, controls, [None] * len(controls))
        paused = media.copy()
        paused[:, 0] = 0.0
        cases = []
        for name, plan in (("as_before", media), ("pause_0", paused)):
            got = post.next_move(draws, data, base, plan, frequency, NEXT_MOVE_NOISE_SEED)
            cases.append(nan_to_none({"name": name, "media": plan.tolist(), **got}))
        out[dataset["name"]] = {
            "config": dataset["config"],
            "draws": draws.tolist(),
            "future_base": base.tolist(),
            **({"frequency": frequency.tolist()} if frequency is not None else {}),
            "seed": NEXT_MOVE_NOISE_SEED,
            "replications": post.NEXT_MOVE_REPLICATIONS,
            "cases": cases,
        }
    labels = []
    for ess, n, t, horizon, per_year, channel in NEXT_MOVE_LABELS:
        flags = reliability.next_move_flags(ess, n, t, horizon, per_year)
        labels.append(
            nan_to_none(
                {
                    "effective_draws": ess,
                    "draws": n,
                    "n_times": t,
                    "horizon": horizon,
                    "periods_per_year": per_year,
                    "channel_label": channel,
                    "flags": flags,
                    "label": reliability.next_move_label(channel, flags),
                }
            )
        )
    return {"ess_share": reliability.NEXT_MOVE_ESS_SHARE, "datasets": out, "labels": labels}


# fit.json: points standing in for draws of the model of the whole data and of the model of the
# periods before the holdout (MODEL.md "Model comparison").
FIT_SEED = 10


def fit_golden(datasets: list[dict]) -> dict:
    """The in-sample fit of each dataset and the holdout: a model of the periods before it, and
    post.forecast() of the held-out periods from their actual media, frequency and controls."""
    rng = np.random.default_rng(FIT_SEED)
    out = {}
    for dataset in datasets:
        data = model_data(dataset)
        draws = draws_near_start(rng, data)
        kpi = np.asarray(dataset["kpi"], dtype=np.float64)
        in_sample, known = post.fitted(draws, data), data.recorded
        h = post.holdout_length(data.recorded)
        n = data.n_times - h
        train = head(dataset, n)
        train_data = model_data(train)
        train_draws = draws_near_start(rng, train_data)
        controls = [np.asarray(v, dtype=np.float64) for v in dataset["controls"].values()]
        base, assumed = post.future_base_design(
            n, dataset["config"], h, [v[:n] for v in controls], [v[n:] for v in controls]
        )
        assert assumed == []
        media, frequency = media_over(dataset, slice(n, None))
        held = post.forecast(train_draws, train_data, base, media, frequency)["expected"]["mean"]
        out[dataset["name"]] = nan_to_none(
            {
                "config": dataset["config"],
                "draws": draws.tolist(),
                "fitted": in_sample.tolist(),
                "in_sample": post.fit_metrics(kpi[known], in_sample[known]),
                "holdout": {
                    "length": h,
                    "draws": train_draws.tolist(),
                    "fitted": held.tolist(),
                    "metrics": post.fit_metrics(kpi[n:][known[n:]], held[known[n:]]),
                },
            }
        )
    return out
