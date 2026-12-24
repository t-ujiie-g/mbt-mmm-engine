"""What the runs kept by funnel.py say: how close the parts of a full funnel come under each prior of
a mediator, and how often the candidate rules label a wrong answer high.
    .venv/bin/python bench/decisions/funnel_report.py --cache DIR [--name NAME]"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reference"))

import reliability_reference as reliability  # noqa: E402
from results import write_result  # noqa: E402

# As bench/lib/trials.mjs judges an ROI: wrong when missed or this far off, right when this close.
FAR, CLOSE = 0.5, 0.25
# The least share of the total from which a part counts, of the rules that weigh the parts.
LEAST_SHARES = (0.1, 0.2, 0.3)
# The seeds from which the trials confirm what was chosen on those before, and the types of trial
# that are about mediators a model should not be given, reported by type alone.
CONFIRMED_FROM = 5
ODD_KINDS = ("mostly_paid", "follows_sales")


def judged(x: dict) -> dict:
    missed = not x["q05"] <= x["truth"] <= x["q95"]
    off = abs(x["q50"] / x["truth"] - 1.0) if x["truth"] > 0.0 else np.inf
    return {"missed": missed, "wrong": missed or off > FAR, "right": not missed and off <= CLOSE}


def share(n: int, of: int) -> float | None:
    return round(n / of, 3) if of else None


def rates(rows: list[dict]) -> dict:
    """The labels of `rows`, each a `label` with what judged() gives, and how often they are wrong."""
    of = lambda keep: [r for r in rows if keep(r["label"])]  # noqa: E731
    high, not_low = of(lambda x: x == "high"), of(lambda x: x != "low")
    right = [r for r in rows if r["right"]]
    return {
        "answers": len(rows),
        "labels": {level: len(of(lambda x, level=level: x == level)) for level in reliability.LEVELS},
        "missed": sum(r["missed"] for r in rows),
        "wrong": sum(r["wrong"] for r in rows),
        "right": len(right),
        "wrong_among_high": share(sum(r["wrong"] for r in high), len(high)),
        "wrong_among_high_or_medium": share(sum(r["wrong"] for r in not_low), len(not_low)),
        "right_not_high": share(sum(r["label"] != "high" for r in right), len(right)),
    }


def part_labels(channel: dict, mediators: dict) -> dict[str, str]:
    """The label of each part: a part through a mediator has the lower of the channel's in the
    mediator's model and the mediator's in the outcome model."""
    return {key: part["label"] if key == "direct" else reliability.lower_label(part["label"], mediators[key]["label"]) for key, part in channel["parts"].items()}


def label_of_total(channel: dict, mediators: dict, kpi: float) -> str:
    """The label the total has by itself (reliability.total_flags())."""
    total, parts = channel["total"], channel["parts"]
    paths = [[*part["flags"], *mediators[key]["flags"]] for key, part in parts.items() if key != "direct"]
    return reliability.label("high", reliability.total_flags(parts["direct"]["flags"], paths, total["q95"] / total["q05"], total["q50"] / kpi))


def total_rules(channel: dict, mediators: dict, kpi: float, data_level: str) -> dict[str, str]:
    """The label of a channel's total under each candidate rule."""
    labels, parts, total = part_labels(channel, mediators), channel["parts"], channel["total"]["q50"]
    weighed = {f"parts_from_{at:g}": reliability.lower_label(*(labels[k] for k in parts if k == "direct" or parts[k]["q50"] >= at * total)) for at in LEAST_SHARES}
    own = "low" if data_level == "low" else label_of_total(channel, mediators, kpi)
    return {"lowest": reliability.lower_label(*labels.values()), "direct": labels["direct"], **weighed, "total": own}


def of_prior(trials: list[dict], prior: str) -> dict:
    """The report of the runs under one prior."""
    totals, parts, effects, own, gaps = {}, {"direct": [], "indirect": []}, [], [], {"direct": [], "indirect": [], "effect": []}
    for t in trials:
        got = t["funnel"][prior]
        kpi = t["kpi_total"]
        for channel in got["channels"].values():
            answer = judged(channel["total"])
            for rule, label in total_rules(channel, got["mediators"], kpi, got["run"]["data_level"]).items():
                totals.setdefault(rule, []).append({**answer, "label": label, "kind": t["kind"]})
            labels = part_labels(channel, got["mediators"])
            for key, part in channel["parts"].items():
                where = "direct" if key == "direct" else "indirect"
                parts[where].append({**judged(part), "label": labels[key]})
                gaps[where].append((part["q50"] - part["truth"]) / kpi)
        for m in got["mediators"].values():
            effects.append({**judged(m["effect"]), "label": m["label"]})
            gaps["effect"].append((m["effect"]["q50"] - m["effect"]["truth"]) / kpi)
            own.append(m["own"]["q50"] < 0.0)
    gap = lambda x: {"mean": round(float(np.mean(x)), 4), "mean_abs": round(float(np.mean(np.abs(x))), 4)}  # noqa: E731
    return {
        "gap_in_shares_of_the_kpi": {key: gap(x) for key, x in gaps.items()},
        "total_by_rule": {rule: rates(rows) for rule, rows in totals.items()},
        "parts": {key: rates(rows) for key, rows in parts.items()},
        "mediators": rates(effects),
        "negative_own": sum(own),
        "kpi_like_mediators": sum(m["correlation"] >= reliability.KPI_LIKE_CORRELATION for t in trials for m in t["funnel"][prior]["mediators"].values()),
        "divergent_runs": sum(t["funnel"][prior]["run"]["divergent"] > 0 for t in trials),
    }


def report(trials: list[dict]) -> dict:
    return {
        "trials": len(trials),
        "without_mediators": rates([{**judged(c), "label": c["label"]} for t in trials for c in t["alone"]["channels"].values()]),
        "by_prior": {b: of_prior(trials, b) for b in trials[0]["funnel"]},
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--name", help="writes bench/results/NAME.json, with the runs")
    args = parser.parse_args()
    trials = [json.loads(f.read_text()) for f in sorted(args.cache.glob("*.json"))]
    kinds = list(dict.fromkeys(t["kind"] for t in trials))
    usual = [t for t in trials if t["kind"] not in ODD_KINDS]
    out = {
        "definitions": {"wrong": f"the truth outside the 90% interval, or the median more than {FAR:.0%} off", "right": f"inside, and within {CLOSE:.0%}"},
        "chosen_on": report([t for t in usual if t["seed"] < CONFIRMED_FROM]),
        "confirmed_on": report([t for t in usual if t["seed"] >= CONFIRMED_FROM]),
        "by_kind": {k: report([t for t in trials if t["kind"] == k]) for k in kinds},
    }
    print(json.dumps({key: out[key] for key in ("chosen_on", "confirmed_on")}, indent=1))
    if args.name:
        write_result(args.name, {**out, "runs": trials})


if __name__ == "__main__":
    main()
