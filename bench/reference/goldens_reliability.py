"""The goldens of the reliability labels: the flags, the recurring peaks, the trade-offs of the
layers, the total effect of a full funnel and the controls that are the KPI again."""

from __future__ import annotations

import itertools
import math

import numpy as np

import model_reference as model
import post_reference as post
import reliability_reference as reliability
import trials
from dataset_models import model_data
from goldens_common import draws_near_start, nan_to_none
from synthetic import WEEKS_PER_YEAR

# Effect draws for the datasets with other kinds of channel, which have no PyMC posterior here:
# per channel the centre and the standard deviation of normal draws of its effect coordinate, and
# whether the first chain is shifted by a standard deviation (a chain that has not mixed).
RELIABILITY_DRAWS = {
    "weekly_mixed": [(0.3, 0.1, False), (0.1, 0.45, False), (0.0, 0.8, False), (-3.0, 1.2, False)],
    "weekly_count": [(-0.5, 0.2, False), (-0.6, 0.62, False), (-0.4, 0.1, True)],
}
RELIABILITY_SEED = 20261206
# Divergent transitions out of the draws kept that each entry is labelled under: none, one, and
# the share MAX_DIVERGENT_SHARE.
RELIABILITY_DIVERGENT = (0, 1, None)


def reliability_draws(name: str, rng: np.random.Generator) -> np.ndarray:
    """Draws of the effect coordinates (4 chains x 500 draws x C) as RELIABILITY_DRAWS says."""
    channels = []
    for centre, sd, shifted in RELIABILITY_DRAWS[name]:
        chains = rng.normal(centre, sd, (4, 500))
        if shifted:
            chains[0] += sd
        channels.append(chains)
    return np.round(np.stack(channels, axis=2), 6)


def share_medians(draws: np.ndarray, data: model.ModelData) -> np.ndarray:
    """The median over the effect draws (chains x draws x C) of each channel's contribution share,
    `effect * effect_scale / kpi_total` as `model.constrain` gives it."""
    flat = draws.reshape(-1, draws.shape[2])
    effect = np.where(data.is_share, 1.0 / (1.0 + np.exp(-flat)), np.exp(flat))
    return post.summarize(effect * data.effect_scale / data.kpi_total)["q50"]


def reliability_golden(datasets: list[dict], thinned: dict) -> dict:
    """Flags and labels: the data flags from each channel's variable, the posterior flags and
    `small_effect` from the effect draws stored here, each entry labelled under the divergent
    transitions of RELIABILITY_DIVERGENT."""
    out = {}
    for dataset in datasets:
        data = model_data(dataset)
        flags = reliability.data_flags(
            dataset.get("media", dataset["spend"]), data.n_base, dataset["kpi"], dataset["config"]["period"]
        )
        entry = {
            "channels": dataset["channels"],
            "n_base": data.n_base,
            "periods_per_year": dataset["config"]["period"],
            "data": flags,
        }
        if dataset["name"] in thinned:
            draws = thinned[dataset["name"]]
            posterior = reliability.posterior_flags(draws, data)
            kept = draws.shape[0] * draws.shape[1]
            entry["effect_draws"] = draws.tolist()
            entry["posterior"] = posterior
            entry["share_q50"] = share_medians(draws, data).tolist()
            entry["effect"] = [reliability.effect_flags(m) for m in entry["share_q50"]]
            entry["runs"] = []
            for divergent in RELIABILITY_DIVERGENT:
                if divergent is None:
                    divergent = math.ceil(reliability.MAX_DIVERGENT_SHARE * kept)
                run = reliability.run_flags(divergent, kept)
                labels = [
                    reliability.label(
                        flags["data_level"],
                        flags["channels"][i]["flags"] + posterior[i]["flags"] + entry["effect"][i] + run,
                    )
                    for i in range(data.n_channels)
                ]
                entry["runs"].append({"divergent": divergent, "draws": kept, "flags": run, "labels": labels})
        out[dataset["name"]] = nan_to_none(entry)
    return out


# The trials whose KPI peaks.json keeps, and series made for the corners of the definition.
PEAK_TRIALS = (("seasonal_flat", "large", 0), ("count", "small", 0), ("monthly", "large", 0), ("no_season", "large", 0))
PEAK_SEED = 20261210


def peaks_golden() -> dict:
    """reliability.recurring_peaks with its running median, on the KPI of a few trials and on series built
    for a peak across the turn of the year, too little data and no spread."""
    rng = np.random.default_rng(PEAK_SEED)
    cases = []
    for kind, effect, seed in PEAK_TRIALS:
        d = trials.trial(kind, effect, seed)
        cases.append({"name": d["name"], "kpi": d["kpi"].tolist(), "periods_per_year": d["periods_per_year"]})
    turn = np.round(10.0 + rng.normal(0.0, 0.1, 156), 6)
    for year in range(3):
        turn[[52 * year + 51, 52 * year, 52 * year + 1]] += 5.0
    cases.append({"name": "turn_of_year", "kpi": turn.tolist(), "periods_per_year": WEEKS_PER_YEAR})
    cases.append({"name": "under_two_years", "kpi": np.round(rng.normal(10.0, 1.0, 103), 6).tolist(), "periods_per_year": WEEKS_PER_YEAR})
    cases.append({"name": "constant", "kpi": [3.0] * 30, "periods_per_year": 12.0})
    out = []
    for case in cases:
        p = int(math.floor(case["periods_per_year"]))
        h = max(3, (p // 4) | 1) // 2
        runs = reliability.recurring_peaks(case["kpi"], case["periods_per_year"])
        out.append({**case, "running_median": reliability.running_median(case["kpi"], h), "runs": [list(r) for r in runs]})
    return {"cases": out}


LAYERS_SEED = 20261211


def layers_golden(datasets: list[dict], thinned: dict) -> dict:
    """MODEL.md "Layers": the pooled ROI of sets of channels over RESULTS_DRAWS points of each
    dataset, and the trade-offs of the effect draws of reliability.json (named, not repeated)
    under a few groupings and of draws made to trade off."""
    rng = np.random.default_rng(LAYERS_SEED)
    pooled = {}
    for dataset in datasets:
        data = model_data(dataset)
        c = data.n_channels
        draws = draws_near_start(rng, data)
        members = [[0], list(range(c)), list(range(1, c)), [c - 1]]
        pooled[dataset["name"]] = nan_to_none(
            {"config": dataset["config"], "draws": draws, "cases": [{"members": m, **post.pooled_roi(draws, data, m)} for m in members]}
        )
    cases = []
    for name in sorted(thinned):
        effect = thinned[name]
        c = effect.shape[2]
        for group_of in ([0] * c, [0, 0] + [-1] * (c - 2), [g % 2 for g in range(c)]):
            cases.append({"name": name, "effect": effect, "group_of": group_of})
    a = rng.normal(size=(4, 60))
    traded = np.round(np.stack([a, -a + 0.3 * rng.normal(size=a.shape), a + rng.normal(size=a.shape), np.full(a.shape, 0.5)], axis=2), 6)
    for group_of in ([0, 0, 0, 0], [0, 0, 1, 1], [1, -1, 1, 0]):
        cases.append({"name": "made_to_trade_off", "effect": traded, "group_of": group_of})
    for case in cases:
        case["trade_offs"] = nan_to_none(reliability.trade_offs(case["effect"], case["group_of"]))
        if case["name"] in thinned:
            del case["effect"]
        else:
            case["effect"] = case["effect"].tolist()
    return {"trade_off_correlation": reliability.TRADE_OFF_CORRELATION, "pooled_roi": pooled, "trade_offs": cases}


# The labels of the total effect of a full funnel: direct parts, paths through mediators, interval
# ratios and shares around the thresholds.
TOTAL_DIRECT = (
    [],
    ["prior_dominated", "wide_interval", "small_effect"],
    ["collinear", "moderate_interval"],
    ["demand_harvesting", "not_converged"],
    ["low_variation", "kpi_like_mediator"],
    ["divergent_transitions"],
)
TOTAL_PATHS = (
    [],
    [["wide_interval", "low_variation"]],
    [["negative_own"], ["not_converged"]],
    [["divergent_transitions", "many_divergent_transitions"], ["divergent_transitions"]],
)
TOTAL_SIZES = ((1.5, 0.1), (3.0, 0.02), (3.1, 0.1), (6.1, 0.1), (1.5, 0.01), (1.0e300, 0.0))


def funnel_labels_golden() -> list[dict]:
    """The flags and the label of a total effect for every combination of the cases above."""
    cases = []
    for direct, paths, (ratio, share) in itertools.product(TOTAL_DIRECT, TOTAL_PATHS, TOTAL_SIZES):
        flags = reliability.total_flags(direct, paths, ratio, share)
        of = {"direct": direct, "paths": paths, "interval_ratio": ratio, "share": share}
        cases.append({**of, "flags": flags, "label": reliability.label("high", flags)})
    return nan_to_none(cases)


# Controls that are the KPI again (MODEL.md "Reliability labels"): the KPI of a weekly trial with
# controls made from it at these correlations, and the controls of an event's days.
CONTROLS_SEED = 3


def controls_golden() -> dict:
    """The correlation of each control with the KPI and the KPI-like controls among them, on the
    cases COMMANDS.md "Goldens" lists for controls.json."""
    cases = []
    weekly = trials.trial("seasonal_flat", "large", 0)
    kpi = np.asarray(weekly["kpi"], dtype=np.float64)
    controls = [trials.kpi_like_control(kpi, r, CONTROLS_SEED) for r in trials.KPI_LIKE_CORRELATIONS]
    controls += [trials.trial_peaks("seasonal_flat").astype(np.float64), np.full(len(kpi), 3.0), -kpi, kpi]
    cases.append((weekly["name"], kpi, controls))
    event = trials.event_trial("base", "large", 0)
    days = int(event["event"]["start"])
    kpi = np.asarray(event["kpi"], dtype=np.float64)[:days]
    declared = np.zeros(days)
    for period in event["declared"]:
        declared[period["start"] : min(days, period["start"] + period["length"])] = 1.0
    cases.append((event["name"], kpi, [trials.kpi_like_control(kpi, 0.99, CONTROLS_SEED), declared]))
    return nan_to_none(
        {
            "threshold": reliability.KPI_LIKE_CORRELATION,
            "cases": [
                {
                    "name": name,
                    "kpi": k.tolist(),
                    "controls": [list(map(float, c)) for c in cs],
                    "correlations": reliability.control_correlations(k, cs),
                    "kpi_like": reliability.kpi_like_controls(k, cs),
                    "flags": reliability.control_flags(k, cs),
                }
                for name, k, cs in cases
            ],
        }
    )
