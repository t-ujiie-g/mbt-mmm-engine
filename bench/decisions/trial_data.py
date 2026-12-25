"""The synthetic trials of bench/reference/ as JSON, for the measurements in bench/decisions/.
    .venv/bin/python bench/decisions/trial_data.py <command> [options]   (bench/lib/python.mjs calls it)"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import sys
from pathlib import Path

import numpy as np

import geo_trials

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reference"))

import dataset_models  # noqa: E402
import model_reference as model  # noqa: E402
import post_reference as post  # noqa: E402
import prepare_reference as prep  # noqa: E402
import reliability_reference as reliability  # noqa: E402
import synthetic_geo  # noqa: E402
import transform_reference as transform  # noqa: E402
import trials  # noqa: E402

# trials.trial spaces the generator seeds of the effects 100 apart.
MAX_SEEDS = 100


def seed_range(first: int, count: int | None) -> range:
    seeds = range(first, first + (trials.TRIAL_SEEDS if count is None else count))
    if not (seeds.start >= 0 and seeds.stop <= MAX_SEEDS):
        raise SystemExit(f"trials: seeds run from 0 to {MAX_SEEDS - 1}")
    return seeds


def weekly_json(d: dict) -> dict:
    """A weekly trial with its series as lists, the spend one list per channel."""
    d["spend"] = d["spend"].T.tolist()
    d["kpi"] = d["kpi"].tolist()
    d.pop("contribution", None)
    return d


def event_json(d: dict) -> dict:
    """An event trial with its series as lists and the days its pace is read over."""
    d["kpi"] = d["kpi"].tolist()
    d["spend"] = d["spend"].tolist()
    d["pace_days"] = post.EVENT_PACE_DAYS
    return d


def weekly_raw(seeds: range) -> list:
    """Every type and effect of trials.trial for `seeds`."""
    return [trials.trial(k, f, s) for k in trials.TRIAL_KINDS for f in trials.TRIAL_EFFECTS for s in seeds]


def weekly(args) -> dict:
    seeds = seed_range(args.first, args.count)
    return {"seeds": [seeds.start, seeds.stop - 1], "trials": [weekly_json(d) for d in weekly_raw(seeds)]}


def layered(_args) -> list:
    return [weekly_json(d) for d in trials.layered_trials()]


def volume(_args) -> list:
    return [weekly_json(d) for d in trials.volume_trials()]


def events(args) -> list:
    out = trials.event_noisy_trials() if args.noisy else trials.event_trials()
    return [event_json(d) for d in out[: args.count]]


def spans(args) -> list:
    """The weekly trials with their months, quarters, halves and years from the first period, and
    the truth over each (trials.span_truth)."""
    out = []
    for d in weekly_raw(range(args.seeds)):
        p = int(d["periods_per_year"])
        d["spans"] = []
        for name, fraction in (("month", 1 / 12), ("quarter", 1 / 4), ("half", 1 / 2), ("year", 1)):
            n = max(1, round(p * fraction))
            d["spans"] += [{"length": name, "first": a, "days": n} for a in range(0, len(d["kpi"]) - n + 1, n)]
        d["span_truth"] = trials.span_truth(d, [(s["first"], s["days"]) for s in d["spans"]])
        out.append(weekly_json(d))
    return out


def comoving(args) -> list:
    """The event trials of `kinds`, each with its controls: none, the KPI plus noise at each of
    `correlations`, and two unrelated ones."""
    out = []
    for k in args.kinds:
        for f in trials.EVENT_LIFTS:
            for seed in range(args.seeds):
                d = trials.event_trial(k, f, seed)
                t = len(d["kpi"])
                d["controls"] = [{"name": "none", "series": None}]
                d["controls"] += [{"name": f"r{r}", "series": trials.kpi_like_control(d["kpi"], r, seed).tolist()} for r in args.correlations]
                d["controls"] += [{"name": n, "series": trials.unrelated_control(t, seed, w).tolist()} for n, w in (("noise", 0.0), ("season", 0.3))]
                d.pop("true")
                out.append(event_json(d))
    return out


def kpi_like(args) -> dict:
    """The weekly and event trials, each with its controls: per control its name, series and
    trials.control_measures."""

    def controls(kpi, ppy, extra, first_weekday=-1, rs=trials.KPI_LIKE_CORRELATIONS, seed=0):
        out = [{"name": "none", "series": None, "measures": None}]
        named = [(f"r{r}", trials.kpi_like_control(kpi, r, seed)) for r in rs] + extra
        for name, x in named:
            out.append({"name": name, "series": x.tolist(), "measures": trials.control_measures(kpi, x, ppy, first_weekday)})
        return out

    weekly_out = []
    for k in trials.TRIAL_KINDS:
        for f in trials.TRIAL_EFFECTS:
            for seed in range(args.seeds):
                d = trials.trial(k, f, seed)
                extra = [("peaks", trials.trial_peaks(k))] if trials.TRIAL_KINDS[k]["peaks"] > 0 else []
                d["controls"] = controls(d["kpi"], d["periods_per_year"], extra, seed=seed)
                weekly_out.append(weekly_json(d))
    events_out = []
    for k in args.event_kinds:
        for f in trials.EVENT_LIFTS:
            for seed in range(args.event_seeds):
                d = trials.event_trial(k, f, seed)
                first_weekday = dt.date.fromisoformat(d["dates"][0]).weekday()
                d["controls"] = controls(d["kpi"], prep.DAYS_PER_YEAR, [], first_weekday, args.event_correlations, seed)
                d.pop("true")
                events_out.append(event_json(d))
    return {"weekly": weekly_out, "events": events_out}


def residual(x, design):
    x = np.asarray(x, float)
    if design is None:
        return x
    beta, *_ = np.linalg.lstsq(design, x, rcond=None)
    return x - design @ beta


def peaks(args) -> dict:
    """The weekly trials with, per control (none, the true peaks, the peaks recurring_peaks finds),
    its series and per rule whether each channel overlaps the season; and what was found."""
    seeds = seed_range(args.first, args.count)
    out = []
    for k in trials.TRIAL_KINDS:
        for f in trials.TRIAL_EFFECTS:
            for s in seeds:
                d = trials.trial(k, f, s)
                t, ppy = len(d["kpi"]), d["periods_per_year"]
                p = math.floor(ppy)
                runs = reliability.recurring_peaks(d["kpi"], ppy)
                bins = {(a + i) % p for a, n in runs for i in range(n)}
                found = np.array([1.0 if i % p in bins else 0.0 for i in range(t)])
                truth = trials.trial_peaks(k)
                has_peaks = trials.TRIAL_KINDS[k]["peaks"] > 0
                controls = {"none": None, "truth": truth if has_peaks else None, "found": found if bins else None}
                config = model.default_config(t, ppy)
                base = [transform.knot_design(t, config["n_knots"])]
                if config["fourier_order"] > 0:
                    base.append(transform.fourier_design(t, ppy, config["fourier_order"]))
                base = np.column_stack(base)
                overlap = {}
                for v, c in controls.items():
                    if c is None and v != "none":
                        continue
                    extra = [] if c is None else [c[:, None]]
                    designs = {"R0": None, "R1": np.column_stack([np.ones((t, 1))] + extra), "R2": np.column_stack([base] + extra)}
                    overlap[v] = {}
                    for rule, design in designs.items():
                        kpi = residual(d["kpi"], design)
                        spend = [residual(x, design) for x in d["spend"].T]
                        overlap[v][rule] = [s["overlaps"] for s in reliability.season_overlaps(kpi, spend, ppy)]
                d["controls"] = {v: (None if c is None else c.tolist()) for v, c in controls.items()}
                d["overlap"] = overlap
                d["found"] = {
                    "runs": [list(r) for r in runs],
                    "peak_periods": int(truth.sum()) if has_peaks else 0,
                    "covered": int((found * truth).sum()) if has_peaks else 0,
                    "others": int((found * (1 - truth)).sum()) if has_peaks else int(found.sum()),
                }
                out.append(weekly_json(d))
    return {"seeds": [seeds.start, seeds.stop - 1], "trials": out}


def curves(args) -> list:
    """The response curves of every run off its draws (post.period_curves, MODEL.md "Response
    curves over periods") and the truth (trials.curve_truth): one row per trial, channel, set
    of periods and multiplier."""
    rows = []
    for run in json.loads(Path(args.runs).read_text()):
        d = trials.trial(run["kind"], run["effect"], run["seed"])
        t = len(d["kpi"])
        dataset = {"kpi": d["kpi"], "spend": d["spend"], "dates": d["dates"], "config": model.default_config(t, d["periods_per_year"]), "controls": {}}
        data = dataset_models.model_data(dataset)
        draws = np.array(run["draws"])
        assert draws.shape[1] == data.n_params, (draws.shape, data.n_params)
        months = sorted({x[:7] for x in d["dates"]})[-12:]
        sets = {"all": list(range(t))}
        for k in args.months:
            # Data under a year (the type "short") takes the months at the same places among those it has.
            sets[f"month_{k}"] = [i for i, x in enumerate(d["dates"]) if x[:7] == months[k * len(months) // 12]]
        sets["three"] = sorted(sum((sets[f"month_{k}"] for k in args.months), []))
        for name, periods in sets.items():
            truth = trials.curve_truth(d, periods, args.multipliers)
            for c in post.period_curves(draws, data, d["spend"], periods, args.multipliers):
                i = c["channel"]
                for k, m in enumerate(args.multipliers):
                    rows.append(
                        {
                            "name": run["name"],
                            "kind": run["kind"],
                            "effect": run["effect"],
                            "channel": i,
                            "label": run["labels"][i],
                            "set": name,
                            "periods": len(periods),
                            "m": m,
                            "boundary": c["boundary"],
                            "inside": m <= c["boundary"],
                            "truth": truth[i][k],
                            **{q: float(c["curve"][q][k]) for q in ("q05", "q50", "q95")},
                        }
                    )
    return rows


def geo(args) -> list:
    return geo_trials.geo_trials(range(args.first, args.first + args.count), shared_noise=not args.own_noise)


def seasons(args) -> dict:
    """By trial, what `seasonal_overlap` reads (reliability.season_overlaps) of the weekly or of the geo
    trials of some seeds, the geo ones on the country's series."""
    seeds = range(args.first, args.first + args.count)
    if args.trials == "geo":
        series = [(d["name"], d["national_kpi"], d["national_spend"], d["periods_per_year"]) for d in geo_trials.geo_trials(seeds)]
    else:
        series = [(d["name"], d["kpi"], d["spend"].T, d["periods_per_year"]) for d in weekly_raw(seeds)]
    number = lambda v: None if math.isnan(v) else v
    return {
        name: {
            "kpi_calendar_share": number(reliability.calendar_share(kpi, year)),
            "channels": [{k: number(s[k]) for k in ("calendar_share", "season_correlation")} for s in reliability.season_overlaps(kpi, spend, year)],
        }
        for name, kpi, spend, year in series
    }


def seasons_by_chance(_args) -> list:
    """How often the season correlation of a channel without a season reaches SEASON_CORRELATION, when
    it and a seasonal KPI grow by `growth` of their first level a year."""
    rng = np.random.default_rng(1)
    rows = []
    for period, year, years in (("week", 365.25 / 7.0, 2), ("week", 365.25 / 7.0, 3), ("month", 12.0, 2), ("month", 12.0, 3)):
        p = math.floor(year)
        t = np.arange(p * years)
        for growth in (0.0, 0.3, 1.0):
            trend = 1.0 + growth * t / p
            season = 100.0 * trend * (1.0 + 0.15 * np.sin(2.0 * math.pi * t / year))
            found = [
                reliability.season_correlation(trend * rng.lognormal(0.0, 0.3, len(t)), season + rng.normal(0.0, 4.0, len(t)), year)
                for _ in range(500)
            ]
            rows.append({"period": period, "years": years, "growth": growth, "raised": float(np.mean(np.array(found) >= reliability.SEASON_CORRELATION))})
    return rows


def geo_47_truth(_args) -> list:
    """The true national ROI of each channel of the dataset geo_47."""
    return synthetic_geo.geo_47()["true"]["roi"]


def label_rule(_args) -> dict:
    """What a channel's label is made from (MODEL.md "Reliability labels"), as the reference has it."""
    names = ("MIN_ACTIVE_PERIODS", "MIN_VARIATION", "MAX_CORRELATION", "KPI_SEASON_SHARE", "CHANNEL_SEASON_SHARE", "SEASON_CORRELATION", "MIN_CONTRACTION", "INTERVAL_LOW", "INTERVAL_MEDIUM", "MAX_RHAT", "MIN_ESS", "MIN_EFFECT_SHARE", "MAX_DIVERGENT_SHARE", "MIN_LOCAL_SHARE", "LOCAL_VARIATION_SHARE")
    return {"low_flags": list(reliability.LOW_FLAGS), "ratio_low": reliability.RATIO_LOW, "thresholds": {n.lower(): getattr(reliability, n) for n in names}}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    numbers = {"nargs": "+", "type": float}

    def command(name, run, **options):
        sub = commands.add_parser(name)
        for flag, spec in options.items():
            sub.add_argument(flag, **spec)
        sub.set_defaults(run=run)

    command("weekly", weekly, **{"--first": {"type": int, "default": 0}, "--count": {"type": int}})
    command("layered", layered)
    command("volume", volume)
    command("events", events, **{"--noisy": {"action": "store_true"}, "--count": {"type": int}})
    command("spans", spans, **{"--seeds": {"type": int, "required": True}})
    command("comoving", comoving, **{"--seeds": {"type": int, "required": True}, "--kinds": {"nargs": "+", "required": True}, "--correlations": numbers})
    command(
        "kpi-like",
        kpi_like,
        **{"--seeds": {"type": int, "required": True}, "--event-seeds": {"type": int, "required": True}, "--event-kinds": {"nargs": "+", "required": True}, "--event-correlations": numbers},
    )
    command("peaks", peaks, **{"--first": {"type": int, "default": 0}, "--count": {"type": int}})
    command("curves", curves, **{"runs": {}, "--multipliers": numbers, "--months": {"nargs": "+", "type": int}})
    command("geo", geo, **{"--first": {"type": int, "default": 0}, "--count": {"type": int, "required": True}, "--own-noise": {"action": "store_true"}})
    command("seasons", seasons, **{"--trials": {"choices": ("weekly", "geo"), "required": True}, "--first": {"type": int, "required": True}, "--count": {"type": int, "required": True}})
    command("seasons-by-chance", seasons_by_chance)
    command("geo-47-truth", geo_47_truth)
    command("label-rule", label_rule)
    args = parser.parse_args()
    print(json.dumps(args.run(args)))


if __name__ == "__main__":
    main()
