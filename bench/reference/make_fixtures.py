"""Writes the synthetic datasets and the goldens computed from them (COMMANDS.md "The Python
reference" lists every option and what each output depends on).

    python3 make_fixtures.py              # datasets and the deterministic goldens
    python3 make_fixtures.py --posterior  # also samples the PyMC model (needs pymc, a few minutes)
    python3 make_fixtures.py --channels   # only the datasets and goldens of CHANNEL_DATASETS
    python3 make_fixtures.py --geo        # only the geo datasets and the goldens of GEO_DATASETS (--posterior: their PyMC posterior)
    python3 make_fixtures.py --text       # only text.json, the golden of table_reference.py
    python3 make_fixtures.py --history    # only history.json, models with media before the KPI
"""

from __future__ import annotations

import csv
import datetime as dt
import json
import math
import struct
import sys
from pathlib import Path

import numpy as np

import diagnostics_reference as diagnostics
import geo_post_reference as geo_post
import geo_reference as geo
import model_reference as model
import num_reference as num
import post_reference as post
import prepare_cases
import prepare_reference as prep
import reliability_reference as reliability
import sampler_reference as sampler
import synthetic
import table_reference as table
import transform_reference as transform

BENCH = Path(__file__).resolve().parent.parent
ROOT = BENCH.parent
FIXTURES = BENCH / "fixtures" / "synthetic"
GOLDEN = BENCH / "golden"
N_POINTS = 8
POINT_SEED = 42
POSTERIOR_SEED = 20261205
SAMPLER = {"draws": 2000, "tune": 1500, "chains": 4, "target_accept": 0.99}
THIN = 8
MULTIPLIERS = [0.0, 0.5, 1.0, 1.5, 2.0]
# The draws results.json summarises: points around the centre of the priors (theta_near_start).
# 37 draws put the 5% and 95% quantiles between two draws, on either side of halfway.
RESULTS_SEED = 7
RESULTS_DRAWS = 37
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
QUICK_PATH = 20
RANDOM_SEEDS = [0, 1, 20261205, 2**53 - 1, 2**64 - 1]
RANDOM_CHAINS = 4
SAMPLER_TRACE_SEED = 20261205
SAMPLER_TRACE_CHAIN = 1
SAMPLER_TRACE_WARMUP = 50
SAMPLER_TRACE_DRAWS = 10
# The traces check the algorithm, not the defaults: they keep the target they were made with.
SAMPLER_TRACE_TARGET_ACCEPT = 0.95
# (dataset, what the scale is estimated from)
SAMPLER_TRACES = [("weekly_short", "draws"), ("weekly_short", "draws_and_gradients"), ("weekly_3ch", "draws")]
# The goldens and datasets the MoonBit tests read (COMMANDS.md "Goldens" says which package reads
# which). Tests cannot read files on every backend, so each is embedded once, in testdata.
EMBEDDED = [
    "transforms.json",
    "logp_grad.json",
    "season_prior.json",
    "group_prior.json",
    "quick.json",
    "diagnostics.json",
    "random.json",
    "sampler.json",
    "decompose.json",
    "results.json",
    "reallocation.json",
    "forecast.json",
    "fit.json",
    "next_move.json",
    "reliability.json",
    "peaks.json",
    "layers.json",
    "weekly_3ch",
    "weekly_low",
    "weekly_short",
    "channels.json",
    "quick_channels.json",
    "weekly_mixed",
    "weekly_count",
    "text.json",
    "prepare.json",
    "prepare_geo.json",
    "daily.json",
    "event.json",
    "spans.json",
    "controls.json",
    "period_curves.json",
    "geo.json",
    "quick_geo.json",
    "geo_results.json",
    "history.json",
    "geo_small",
    "geo_skewed",
]
DATASETS = (
    synthetic.weekly_3ch,
    synthetic.weekly_low,
    synthetic.weekly_short,
    synthetic.daily_2ch,
    synthetic.weekly_10ch,
)
# The datasets whose channels are more than spend with an ROI (MODEL.md "Channels"). Their
# goldens are files of their own: channels.json, quick_channels.json, posterior_channels.json.
CHANNEL_DATASETS = (synthetic.weekly_mixed, synthetic.weekly_count)
# Datasets of such channels that are only timed. No golden holds them: the description of their
# channels is a file beside the CSV (timed_description()).
TIMED_CHANNEL_DATASETS = (synthetic.weekly_10ch_mixed,)
# Dataset -> for each channel, the column of each series it has in the file. A channel without
# "spend" has none, one without "media" has its spend as its variable, and "frequency" is that
# of a reach-and-frequency channel, whose "media" is its reach.
CHANNEL_COLUMNS = {
    "weekly_mixed": [
        {"spend": "search"},
        {"spend": "display_spend", "media": "display_impressions"},
        {"spend": "video_spend", "media": "video_reach", "frequency": "video_frequency"},
        {"media": "posts"},
    ],
    "weekly_count": [{"spend": "search"}, {"spend": "social"}, {"spend": "video"}],
    "weekly_10ch_mixed": [
        {"spend": "search"},
        {"spend": "shopping"},
        {"spend": "social"},
        {"spend": "outdoor"},
        {"spend": "affiliate"},
        {"spend": "display_spend", "media": "display_impressions"},
        {"spend": "native_spend", "media": "native_impressions"},
        {"spend": "video_spend", "media": "video_reach", "frequency": "video_frequency"},
        {"spend": "tv_spend", "media": "tv_reach", "frequency": "tv_frequency"},
        {"media": "posts"},
    ],
}
# The datasets of several geos (MODEL.md "Geography"), each in three files as FORMATS.md
# "Geography" reads them: `<name>.csv`, long, with a `geo` column (the KPI and what is per geo);
# `<name>_national.csv`, the national channels and controls; `<name>_population.csv`.
GEO_DATASETS = (synthetic.geo_small, synthetic.geo_skewed)
# Geo datasets that are only timed. No golden holds them: the description of their channels is a
# file beside their CSVs (timed_geo_description()).
TIMED_GEO_DATASETS = (synthetic.geo_47,)
_GEO_FOUR_CHANNELS = [
    {"spend": "search"},
    {"spend": "social"},
    {"spend": "tv"},
    {"spend": "video_spend", "media": "video_reach", "frequency": "video_frequency"},
]
GEO_COLUMNS = {
    "geo_small": [{"spend": "search"}, {"spend": "social"}, {"spend": "tv"}],
    "geo_skewed": _GEO_FOUR_CHANNELS,
    "geo_47": _GEO_FOUR_CHANNELS,
}
GEO_CONTROL_FORMAT = {"temperature": "{:.1f}", "holiday": "{:.0f}"}
# How a series is printed: money and frequencies with 2 decimals, a delivery as a whole number.
# The generators round to the same, so the file holds their values exactly.
SERIES_FORMAT = {"spend": "{:.2f}", "media": "{:.0f}", "frequency": "{:.2f}"}


def channel_series(dataset: dict) -> list[tuple[str, str, int]]:
    """The channel columns of a dataset's file, in order: (column, series, channel)."""
    if dataset["name"] not in CHANNEL_COLUMNS:
        return [(name, "spend", c) for c, name in enumerate(dataset["channels"])]
    return [
        (columns[series], series, c)
        for c, columns in enumerate(CHANNEL_COLUMNS[dataset["name"]])
        for series in SERIES_FORMAT
        if series in columns
    ]


def write_csv(dataset: dict) -> Path:
    path = FIXTURES / f"{dataset['name']}.csv"
    series = channel_series(dataset)
    names = ["date", "kpi", *(column for column, _, _ in series), *dataset["controls"]]
    with path.open("w", newline="") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(names)
        for i, date in enumerate(dataset["dates"]):
            row = [date, f"{dataset['kpi'][i]:.2f}"]
            row += [SERIES_FORMAT[kind].format(dataset[kind][i, c]) for _, kind, c in series]
            row += [f"{int(v[i])}" for v in dataset["controls"].values()]
            writer.writerow(row)
    return path


def read_csv(path: Path, dataset: dict) -> dict:
    """The dataset as the engine will see it: every number parsed back from the file."""
    with path.open() as f:
        rows = list(csv.DictReader(f))
    out = dict(dataset)
    out["dates"] = [r["date"] for r in rows]
    out["kpi"] = np.array([float(r["kpi"]) for r in rows])
    out["controls"] = {k: np.array([float(r[k]) for r in rows]) for k in dataset["controls"]}
    if dataset["name"] not in CHANNEL_COLUMNS:
        out["spend"] = np.array([[float(r[c]) for c in dataset["channels"]] for r in rows])
        return out
    read = {kind: np.zeros((len(rows), len(dataset["channels"]))) for kind in SERIES_FORMAT}
    for column, kind, c in channel_series(dataset):
        read[kind][:, c] = [float(r[column]) for r in rows]
    for c, columns in enumerate(CHANNEL_COLUMNS[dataset["name"]]):
        if "media" not in columns:
            read["media"][:, c] = read["spend"][:, c]
    out.update(read)
    return out


def geo_files(name: str) -> dict[str, Path]:
    return {kind: FIXTURES / f"{name}{suffix}.csv" for kind, suffix in (("geo", ""), ("national", "_national"), ("population", "_population"))}


def geo_series(dataset: dict) -> list[tuple[str, str, int]]:
    """The channel columns of a geo dataset's files, in order: (column, series, channel)."""
    return [
        (columns[series], series, c)
        for c, columns in enumerate(GEO_COLUMNS[dataset["name"]])
        for series in SERIES_FORMAT
        if series in columns
    ]


def write_geo_csv(dataset: dict) -> None:
    """The three files of a geo dataset; the long file has a row per date and geo, geo by geo
    within a date."""
    paths = geo_files(dataset["name"])
    series = geo_series(dataset)
    is_national = lambda kind, c: np.asarray(dataset[kind][c]).ndim == 1  # noqa: E731
    local = [(col, kind, c) for col, kind, c in series if not is_national(kind, c)]
    national = [(col, kind, c) for col, kind, c in series if is_national(kind, c)]
    local_controls = [k for k, v in dataset["controls"].items() if v.ndim == 2]
    national_controls = [k for k, v in dataset["controls"].items() if v.ndim == 1]
    with paths["geo"].open("w", newline="") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(["date", "geo", "kpi", *(col for col, _, _ in local), *local_controls])
        for t, date in enumerate(dataset["dates"]):
            for g, geo_name in enumerate(dataset["geos"]):
                row = [date, geo_name, f"{dataset['kpi'][g, t]:.2f}"]
                row += [SERIES_FORMAT[kind].format(dataset[kind][c][g, t]) for _, kind, c in local]
                row += [GEO_CONTROL_FORMAT[k].format(dataset["controls"][k][g, t]) for k in local_controls]
                writer.writerow(row)
    with paths["national"].open("w", newline="") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(["date", *(col for col, _, _ in national), *national_controls])
        for t, date in enumerate(dataset["dates"]):
            row = [date, *(SERIES_FORMAT[kind].format(dataset[kind][c][t]) for _, kind, c in national)]
            row += [GEO_CONTROL_FORMAT[k].format(dataset["controls"][k][t]) for k in national_controls]
            writer.writerow(row)
    with paths["population"].open("w", newline="") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(["geo", "population"])
        for geo_name, pop in zip(dataset["geos"], dataset["population"]):
            writer.writerow([geo_name, f"{pop:.0f}"])


def read_geo_csv(dataset: dict) -> dict:
    """A geo dataset as the engine will see it: every number parsed back from its files. The
    generator's dataset says which series are per geo and which channel is reach and frequency."""
    paths = geo_files(dataset["name"])
    with paths["geo"].open() as f:
        rows = list(csv.DictReader(f))
    with paths["national"].open() as f:
        national = list(csv.DictReader(f))
    with paths["population"].open() as f:
        population = {r["geo"]: float(r["population"]) for r in csv.DictReader(f)}
    geos = list(dict.fromkeys(r["geo"] for r in rows))
    dates = list(dict.fromkeys(r["date"] for r in rows))
    at = {(r["date"], r["geo"]): r for r in rows}
    per_geo = lambda column: np.array([[float(at[(d, g)][column]) for d in dates] for g in geos])  # noqa: E731
    by_date = lambda column: np.array([float(r[column]) for r in national])  # noqa: E731
    out = dict(dataset)
    out.update({"dates": dates, "geos": geos, "population": np.array([population[g] for g in geos]), "kpi": per_geo("kpi")})
    for kind in SERIES_FORMAT:
        out[kind] = [None] * len(dataset["channels"])
    for column, kind, c in geo_series(dataset):
        out[kind][c] = by_date(column) if np.asarray(dataset[kind][c]).ndim == 1 else per_geo(column)
    for c, columns in enumerate(GEO_COLUMNS[dataset["name"]]):
        if "media" not in columns:
            out["media"][c] = out["spend"][c]
    out["controls"] = {k: by_date(k) if v.ndim == 1 else per_geo(k) for k, v in dataset["controls"].items()}
    return out


def write_geo_exactly(dataset: dict) -> dict:
    """Writes a geo dataset and returns it read back, having checked that the files hold every
    value of the generator to the last bit."""
    write_geo_csv(dataset)
    read = read_geo_csv(dataset)
    assert read["dates"] == dataset["dates"] and read["geos"] == dataset["geos"]
    assert np.array_equal(read["population"], dataset["population"]) and np.array_equal(read["kpi"], dataset["kpi"])
    for kind in SERIES_FORMAT:
        for c, value in enumerate(dataset[kind]):
            same = value is None if read[kind][c] is None else np.array_equal(read[kind][c], value)
            assert same, f"{dataset['name']}: {kind} of channel {c} changes in the files"
    for name, values in dataset["controls"].items():
        assert np.array_equal(read["controls"][name], values), f"{dataset['name']}: {name} changes in the files"
    return read


def write_exactly(dataset: dict) -> dict:
    """Writes a dataset and returns it read back, having checked that the file holds every
    value of the generator to the last bit."""
    read = read_csv(write_csv(dataset), dataset)
    assert read["dates"] == dataset["dates"]
    for key in ("kpi", *SERIES_FORMAT):
        assert np.array_equal(read[key], dataset[key]), f"{dataset['name']}: {key} changes in the file"
    for name, values in dataset["controls"].items():
        assert np.array_equal(read["controls"][name], values), f"{dataset['name']}: {name} changes in the file"
    return read


def dataset_json(dataset: dict) -> str:
    """A dataset read back from its CSV, as JSON: the series by column, for the MoonBit tests."""
    value = {
        "name": dataset["name"],
        "dates": dataset["dates"],
        "kpi": dataset["kpi"].tolist(),
        "channels": list(dataset["channels"]),
        "spend": dataset["spend"].T.tolist(),
        "control_names": list(dataset["controls"]),
        "controls": [v.tolist() for v in dataset["controls"].values()],
    }
    if dataset["name"] in CHANNEL_COLUMNS:
        value["columns"] = CHANNEL_COLUMNS[dataset["name"]]
        value["specs"] = dataset["specs"]
        value["media"] = dataset["media"].T.tolist()
        value["frequency"] = dataset["frequency"].T.tolist()
        value["kpi_value"] = dataset["kpi_value"]
    return json.dumps(value, indent=1)


def geo_dataset_json(dataset: dict) -> str:
    """A geo dataset read back from its files, as JSON for the MoonBit tests: the KPI and every
    series per geo as G rows of T, a national series as one row of T, a series a channel does not
    have as null."""
    rows = lambda x: None if x is None else np.asarray(x).tolist()  # noqa: E731
    value = {
        "name": dataset["name"],
        "dates": dataset["dates"],
        "geos": dataset["geos"],
        "population": dataset["population"].tolist(),
        "kpi": dataset["kpi"].tolist(),
        "channels": list(dataset["channels"]),
        "columns": GEO_COLUMNS[dataset["name"]],
        "specs": dataset["specs"],
        "kpi_value": dataset["kpi_value"],
        "spend": [rows(x) for x in dataset["spend"]],
        "media": [rows(x) for x in dataset["media"]],
        "frequency": [rows(x) for x in dataset["frequency"]],
        "control_names": list(dataset["controls"]),
        "controls": [v.tolist() for v in dataset["controls"].values()],
    }
    return json.dumps(value, indent=1)


# A MoonBit string constant of more lines than this draws the warning that its segment is too long.
MAX_EMBEDDED_LINES = 10000


def folded_json(value, indent: str = "") -> str:
    """JSON with every list of scalars on one line: fewer lines than `dump` writes, same values."""
    inner = indent + " "
    if isinstance(value, dict):
        if not value:
            return "{}"
        entries = [f"{inner}{json.dumps(k)}: {folded_json(v, inner)}" for k, v in value.items()]
        return "{\n" + ",\n".join(entries) + "\n" + indent + "}"
    if isinstance(value, list) and any(isinstance(v, (dict, list)) for v in value):
        return "[\n" + ",\n".join(inner + folded_json(v, inner) for v in value) + "\n" + indent + "]"
    return json.dumps(value)


def mbt_string(name: str, doc: str, origin: str, text: str) -> str:
    """`text` as a public MoonBit multi-line string constant, one line per line, as `moon fmt`
    leaves it."""
    head = f"// Generated by bench/reference/make_fixtures.py from {origin}: do not edit.\n\n"
    head += f"///|\n/// {doc}\npub let {name} : String =\n"
    return head + "".join(f"  #|{line}\n" for line in text.rstrip("\n").split("\n"))


def embedded() -> dict[Path, str]:
    """Every generated MoonBit file of testdata with its text, from the committed goldens and
    datasets."""
    files = {}
    datasets = {make.__name__: make for make in (*DATASETS, *CHANNEL_DATASETS)}
    geo_datasets = {make.__name__: make for make in GEO_DATASETS}
    for name in EMBEDDED:
        if name in datasets:
            origin = f"bench/fixtures/synthetic/{name}.csv"
            text = dataset_json(read_csv(FIXTURES / f"{name}.csv", datasets[name]()))
            doc = f"The dataset of {origin}, read back and written as JSON."
            files[ROOT / "testdata" / f"{name}_fixture.mbt"] = mbt_string(f"{name}_fixture", doc, origin, text)
        elif name in geo_datasets:
            origin = f"bench/fixtures/synthetic/{name}*.csv"
            text = geo_dataset_json(read_geo_csv(geo_datasets[name]()))
            if text.count("\n") > MAX_EMBEDDED_LINES:
                text = folded_json(json.loads(text)) + "\n"
            doc = f"The geo dataset of the three files {origin}, read back and written as JSON."
            files[ROOT / "testdata" / f"{name}_fixture.mbt"] = mbt_string(f"{name}_fixture", doc, origin, text)
        else:
            stem = Path(name).stem
            origin = f"bench/golden/{name}"
            text = (GOLDEN / name).read_text()
            if text.count("\n") > MAX_EMBEDDED_LINES:
                text = folded_json(json.loads(text)) + "\n"
            doc = f"The text of {origin}."
            files[ROOT / "testdata" / f"{stem}_golden.mbt"] = mbt_string(f"{stem}_golden", doc, origin, text)
    return files


def dump(name: str, value) -> None:
    (GOLDEN / name).write_text(json.dumps(value, indent=1) + "\n")


def model_data(dataset: dict) -> tuple[model.ModelData, list[str]]:
    _, names = synthetic.base_design(dataset)
    return synthetic.model_data(dataset), names


def random_theta(rng: np.random.Generator, data: model.ModelData) -> np.ndarray:
    c, k = data.n_channels, data.n_base
    return np.concatenate(
        [
            rng.normal(0.2, 0.5, c),
            rng.normal(0.0, 1.0, c),
            rng.normal(-2.0, 1.0, c),
            rng.normal(0.0, 0.5, k),
            rng.normal(-0.5, 0.3, 1),
        ]
    )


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
    data, names = model_data(dataset)
    rng = np.random.default_rng(POINT_SEED)
    points = []
    for _ in range(N_POINTS):
        theta = random_theta(rng, data)
        lp, grad = model.logp_and_grad(theta, data)
        points.append({"theta": theta.tolist(), "logp": lp, "grad": grad.tolist()})
    return {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "base_columns": names,
        "n_times": data.n_times,
        "n_channels": data.n_channels,
        "n_params": data.n_params,
        "parameter_order": "log_roi[C], logit_alpha[C], ec_raw[C], b[K], log_sigma",
        "points": points,
    }


# A seasonal prior that shrinks with order (MODEL.md "Priors"), on a higher order than the default.
SEASON_CONFIG = {"fourier_order": 6, "season_sd": 0.5, "season_power": 1.0}


def season_golden(dataset: dict) -> dict:
    """logp_golden() with SEASON_CONFIG, and the prior width of each baseline column."""
    dataset = {**dataset, "config": {**dataset["config"], **SEASON_CONFIG}}
    data, _ = model_data(dataset)
    return {**logp_golden(dataset), "coef_sd": data.coef_sd.tolist()}


# A prior that correlates the log ROIs of a group (MODEL.md "Groups of media"): every channel of
# weekly_mixed in one group, so its three channels with an ROI share the prior and its share does not.
GROUP_RHO = 0.5


def group_golden(dataset: dict) -> dict:
    """The log density and gradient of a dataset of CHANNEL_DATASETS with all its channels in one
    group, correlated by GROUP_RHO, at points around the centre of the priors."""
    dataset = {**dataset, "group": [0] * len(dataset["channels"]), "config": {**dataset["config"], "group_rho": GROUP_RHO}}
    data, _ = model_data(dataset)
    rng = np.random.default_rng(POINT_SEED)
    points = []
    for _ in range(N_POINTS):
        theta = theta_near_start(rng, data)
        lp, grad = model.logp_and_grad(theta, data)
        points.append({"theta": theta.tolist(), "logp": lp, "grad": grad.tolist()})
    return {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "group": dataset["group"],
        "pooled": model.grouped_roi(data),
        "n_params": data.n_params,
        "points": points,
    }


def theta_near_start(rng: np.random.Generator, data: model.ModelData) -> np.ndarray:
    """A point around the centre of the priors, whatever each coordinate is: every block of
    model.unpack() moved by a normal number of the width given here."""
    c = data.n_channels
    widths = [
        np.full(c, 0.5),
        np.full(c, 1.0),
        np.where(data.is_rf, 0.4, 1.0),
        np.full(data.n_rf, 0.4),
        np.full(data.n_base, 0.5),
        np.full(1, 0.3),
    ]
    return model.quick_start(data) + np.concatenate(widths) * rng.normal(0.0, 1.0, data.n_params)


def constrained_json(theta: np.ndarray, data: model.ModelData) -> dict:
    """model.constrain() as JSON; the ROI of a channel without spend is null."""
    p = model.constrain(theta, data)
    out = {name: values.tolist() for name, values in p.items()}
    out["roi"] = [None if np.isnan(v) else float(v) for v in p["roi"]]
    out["sigma"] = float(p["sigma"][0])
    return out


def channel_descriptions(dataset: dict, data: model.ModelData, columns: list[dict] | None = None) -> list[dict]:
    """Each channel of a dataset as the model reads it: its variable, its effect, the columns of
    its series in the file (CHANNEL_COLUMNS unless given) and its prior parameters."""
    columns = CHANNEL_COLUMNS[dataset["name"]] if columns is None else columns
    return [
        {
            "name": name,
            "variable": spec.get("variable", "media"),
            "effect": spec.get("effect", "roi"),
            "columns": named,
            "priors": {key: float(getattr(data, key)[c]) for key in model.PRIOR_KEYS},
        }
        for c, (name, spec, named) in enumerate(zip(dataset["channels"], dataset["specs"], columns))
    ]


def timed_description(dataset: dict) -> dict:
    """What a measurement needs to build the model of a dataset of TIMED_CHANNEL_DATASETS, with
    the keys of an entry of channels.json."""
    data, names = model_data(dataset)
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
    data, names = model_data(dataset)
    _, medians = transform.scale_media(dataset["media"])
    rng = np.random.default_rng(POINT_SEED)
    points = []
    for _ in range(N_POINTS):
        theta = theta_near_start(rng, data)
        lp, grad = model.logp_and_grad(theta, data)
        points.append(
            {"theta": theta.tolist(), "logp": lp, "grad": grad.tolist(), "constrained": constrained_json(theta, data)}
        )
    theta = np.array(points[0]["theta"])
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


def quick_golden(dataset: dict) -> dict:
    data, _ = model_data(dataset)
    found = model.quick_estimate(data)
    path = [model.quick_estimate(data, max_iterations=k) for k in range(1, QUICK_PATH + 1)]
    return {
        "dataset": dataset["name"],
        "start": model.quick_start(data).tolist(),
        "path": [{"iterations": p["iterations"], "logp": p["logp"], "evaluations": p["evaluations"]} for p in path],
        "theta": found["theta"].tolist(),
        "logp": found["logp"],
        "iterations": found["iterations"],
        "evaluations": found["evaluations"],
        "stop": found["stop"],
    }


def decompose_golden(dataset: dict) -> dict:
    data, _ = model_data(dataset)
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


def all_finite(value) -> bool:
    if isinstance(value, dict):
        return all(all_finite(v) for v in value.values())
    if isinstance(value, list):
        return all(all_finite(v) for v in value)
    return not isinstance(value, float) or bool(np.isfinite(value))


def sampler_golden() -> dict:
    """Short traces of the reference sampler on the committed datasets. Each starts from the
    mode stored with it, so that a reader of the golden does not depend on its own quick estimate."""
    makers = {make.__name__: make for make in DATASETS}
    traces = []
    for name, scale_from in SAMPLER_TRACES:
        data, _ = model_data(read_csv(FIXTURES / f"{name}.csv", makers[name]()))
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


# The trials whose KPI peaks.json keeps, and series made for the corners of the definition.
PEAK_TRIALS = (("seasonal_flat", "large", 0), ("count", "small", 0), ("monthly", "large", 0), ("no_season", "large", 0))
PEAK_SEED = 20261210


def peaks_golden() -> dict:
    """reliability.recurring_peaks with its running median, on the KPI of a few trials and on series built
    for a peak across the turn of the year, too little data and no spread."""
    rng = np.random.default_rng(PEAK_SEED)
    cases = []
    for kind, effect, seed in PEAK_TRIALS:
        d = synthetic.trial(kind, effect, seed)
        cases.append({"name": d["name"], "kpi": d["kpi"].tolist(), "periods_per_year": d["periods_per_year"]})
    turn = np.round(10.0 + rng.normal(0.0, 0.1, 156), 6)
    for year in range(3):
        turn[[52 * year + 51, 52 * year, 52 * year + 1]] += 5.0
    cases.append({"name": "turn_of_year", "kpi": turn.tolist(), "periods_per_year": synthetic.WEEKS_PER_YEAR})
    cases.append({"name": "under_two_years", "kpi": np.round(rng.normal(10.0, 1.0, 103), 6).tolist(), "periods_per_year": synthetic.WEEKS_PER_YEAR})
    cases.append({"name": "constant", "kpi": [3.0] * 30, "periods_per_year": 12.0})
    out = []
    for case in cases:
        p = int(math.floor(case["periods_per_year"]))
        h = max(3, (p // 4) | 1) // 2
        runs = reliability.recurring_peaks(case["kpi"], case["periods_per_year"])
        out.append({**case, "running_median": reliability.running_median(case["kpi"], h), "runs": [list(r) for r in runs]})
    return {"cases": out}


def reliability_golden(datasets: list[dict], thinned: dict) -> dict:
    """Flags and labels: the data flags from each channel's variable, the posterior flags and
    `small_effect` from the effect draws stored here, each entry labelled under the divergent
    transitions of RELIABILITY_DIVERGENT."""
    out = {}
    for dataset in datasets:
        data, _ = model_data(dataset)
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


LAYERS_SEED = 20261211


def layers_golden(datasets: list[dict], thinned: dict) -> dict:
    """MODEL.md "Layers": the pooled ROI of sets of channels over RESULTS_DRAWS points of each
    dataset, and the trade-offs of the effect draws of reliability.json (named, not repeated)
    under a few groupings and of draws made to trade off."""
    rng = np.random.default_rng(LAYERS_SEED)
    pooled = {}
    for dataset in datasets:
        data, _ = model_data(dataset)
        c = data.n_channels
        draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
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


def nan_to_none(value):
    """Arrays to lists with null where a value is not a number (JSON has no NaN)."""
    if isinstance(value, dict):
        return {k: nan_to_none(v) for k, v in value.items()}
    if isinstance(value, np.ndarray):
        return nan_to_none(value.tolist())
    if isinstance(value, list):
        return [nan_to_none(v) for v in value]
    if isinstance(value, float) and math.isnan(value):
        return None
    return value


def results_golden(datasets: list[dict]) -> dict:
    """post.results() over RESULTS_DRAWS points of each dataset, with the draws and the marginal
    ROI of each channel at the first draw."""
    rng = np.random.default_rng(RESULTS_SEED)
    out = {}
    for dataset in datasets:
        data, _ = model_data(dataset)
        draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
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


def reallocation_golden(datasets: list[dict]) -> dict:
    """post.reallocate() on RESULTS_DRAWS points of each dataset, in each of REALLOCATION_CASES."""
    rng = np.random.default_rng(REALLOCATION_SEED)
    out = {}
    for dataset in datasets:
        data, _ = model_data(dataset)
        draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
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


# forecast.json: points standing in for draws, the length of the plan, and its cases: the last
# FORECAST_HORIZON periods of each channel's variable times FORECAST_SCALE, with the controls at
# their mean, or with their last periods planned and the predicted KPI from FORECAST_NOISE_SEED.
FORECAST_SEED = 9
FORECAST_HORIZON = 13
FORECAST_SCALE = 1.1
FORECAST_NOISE_SEED = 20261207


# A model of days with every kind of baseline column, with and without its channel (MODEL.md
# "Baseline", "No channels"): DAILY_DAYS days of an event trial from its day DAILY_FIRST (a
# Thursday), two knots, seasonality of order 2 and the seasonal prior of the goldens' datasets.
DAILY_TRIAL = ("base", "large", 0)
DAILY_FIRST = 3
DAILY_DAYS = 120
DAILY_CONFIG = {"n_knots": 2, "fourier_order": 2}
DAILY_HORIZON = 10
# weekday_design(n_times, first_weekday, start) on short spans, the start past the end of the data.
DAILY_WEEKDAYS = ((9, transform.NO_WEEKDAY, 0), (9, 0, 0), (9, 3, 0), (10, 6, 0), (8, 5, 120))


def daily_golden() -> dict:
    trial = synthetic.event_trial(*DAILY_TRIAL)
    days = slice(DAILY_FIRST, DAILY_FIRST + DAILY_DAYS)
    dates = trial["dates"][days]
    first = dt.date.fromisoformat(dates[0]).weekday()
    config = {**synthetic.fixture_config(DAILY_DAYS, 365.25), **DAILY_CONFIG, "first_weekday": first}
    kpi = np.asarray(trial["kpi"][days], dtype=np.float64)
    spend = np.asarray(trial["spend"][days], dtype=np.float64)[:, None]
    rng = np.random.default_rng(FORECAST_SEED)
    models = {}
    for name, channels in (("no_channels", spend[:, :0]), ("one_channel", spend)):
        dataset = {"name": name, "dates": dates, "kpi": kpi, "spend": channels, "controls": {}, "config": config}
        data, names = model_data(dataset)
        points = []
        for _ in range(N_POINTS):
            theta = theta_near_start(rng, data)
            lp, grad = model.logp_and_grad(theta, data)
            points.append({"theta": theta.tolist(), "logp": lp, "grad": grad.tolist()})
        draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
        h = DAILY_HORIZON
        base, assumed = post.future_base_design(data.n_times, config, h, [], [])
        media = np.full((h, channels.shape[1]), float(channels[-28:].mean()) if channels.shape[1] else 0.0)
        got = post.forecast(draws, data, base, media, None, FORECAST_NOISE_SEED)
        models[name] = {
            "base_columns": names,
            "base": data.base.T.tolist(),
            "coef_sd": data.coef_sd.tolist(),
            "n_channels": data.n_channels,
            "n_params": data.n_params,
            "points": points,
            "forecast": nan_to_none({"draws": draws.tolist(), "media": media.T.tolist(), "noise_seed": FORECAST_NOISE_SEED, "future_base": base, "assumed": assumed, **got}),
        }
    return {
        "weekday_design": [
            {"n_times": n, "first_weekday": w, "start": start, "columns": transform.weekday_design(n, w, start).T.tolist()} for n, w, start in DAILY_WEEKDAYS
        ],
        "dataset": {"trial": list(DAILY_TRIAL), "first_day": DAILY_FIRST, "dates": dates, "kpi": kpi.tolist(), "spend": spend[:, 0].tolist(), "config": config},
        "models": models,
    }


# The evaluation of an event (MODEL.md "Evaluation of an event"): the model of daily.json with its
# channel, an event of EVENT_DAYS days after the data and EVENT_AFTER days after it, its actual KPI
# the trial's own days, and the label of an event on cases of the rule.
EVENT_DAYS = 14
EVENT_AFTER = 7
EVENT_DECLARED = ((700, 7), (690, 3))
EVENT_LABELS = (
    (730, [(0.95, 1.05)] * 4, False),
    (364, [], False),
    (400, [], False),
    (730, [(1.11, 1.3), (0.95, 1.05)], False),
    (730, [(0.7, 0.89), (1.11, 1.3), (0.95, 1.05)], False),
    (730, [(1.1, 1.3), (0.7, 0.9)], False),
    (730, [(math.nan, math.nan), (0.95, 1.05)], False),
    (730, [(0.8, 1.2)] * 4, False),
    (730, [(0.8, 1.0), (0.8, 1.2)], False),
    (730, [(0.8, 1.01), (0.7, 5.0)], False),
    (730, [(0.5, 0.8), (1.2, 1.9)], False),
    (730, [(1.2, 1.4), (0.6, 1.5)], False),
    (364, [(0.6, 1.5)], False),
    (730, [(0.95, 1.05)] * 4, True),
    (364, [], True),
)


# The daily event trial bench/checks/chromium.mjs evaluates through the package, written beside the
# other fixtures so that a job without NumPy can read it.
EVENT_FIXTURE = "event_base_large_0.json"


def write_event_fixture() -> None:
    d = synthetic.event_trial("base", "large", 0)
    epoch = dt.date(1970, 1, 1)
    fixture = {
        "days": [(dt.date.fromisoformat(x) - epoch).days for x in d["dates"]],
        "kpi": d["kpi"].tolist(),
        "spend": d["spend"].tolist(),
        "declared": d["declared"],
        "event": d["event"],
    }
    (FIXTURES / EVENT_FIXTURE).write_text(json.dumps(fixture) + "\n")


def event_golden() -> dict:
    trial = synthetic.event_trial(*DAILY_TRIAL)
    days = slice(DAILY_FIRST, DAILY_FIRST + DAILY_DAYS)
    first = dt.date.fromisoformat(trial["dates"][days][0]).weekday()
    config = {**synthetic.fixture_config(DAILY_DAYS, 365.25), **DAILY_CONFIG, "first_weekday": first}
    kpi = np.asarray(trial["kpi"], dtype=np.float64)
    spend = np.asarray(trial["spend"], dtype=np.float64)
    dataset = {"name": "event", "dates": trial["dates"][days], "kpi": kpi[days], "spend": spend[days][:, None], "controls": {}, "config": config}
    data, _ = model_data(dataset)
    rng = np.random.default_rng(FORECAST_SEED)
    draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
    h = EVENT_DAYS + EVENT_AFTER
    end = DAILY_FIRST + DAILY_DAYS
    pace = post.event_pace(spend[DAILY_FIRST:end], DAILY_DAYS)
    base, _ = post.future_base_design(data.n_times, config, h, [], [])
    media = np.full((h, 1), pace)
    actual = kpi[end : end + h]
    segments = [(0, EVENT_DAYS), (EVENT_DAYS, EVENT_AFTER)]
    found = post.event_effect(draws, data, base, media, None, actual, segments, FORECAST_NOISE_SEED)
    return nan_to_none(
        {
            "pace_days": post.EVENT_PACE_DAYS,
            "pace": pace,
            "draws": draws.tolist(),
            "media": media[:, 0].tolist(),
            "noise_seed": FORECAST_NOISE_SEED,
            "future_base": base,
            "actual": actual.tolist(),
            "segments": [list(seg) for seg in segments],
            "segments_found": found,
            "check_windows": [
                {"start": a, "length": n, "declared": [list(p) for p in declared], "starts": post.check_windows(a, n, list(declared), 365.25)}
                for a, n, declared in ((730, 14, ()), (393, 14, ()), (378, 14, ()), (730, 14, EVENT_DECLARED), (60, 7, ()), (730, 14, ((-5, 720),)))
            ],
            "labels": [
                {"n_times": t, "checks": [list(c) for c in checks], "kpi_like": kpi_like, "label": label, "flags": flags, "off": off}
                for t, checks, kpi_like in EVENT_LABELS
                for label, flags, off in [reliability.event_label(t, 365.25, checks, kpi_like)]
            ],
        }
    )


# Controls that are the KPI again (MODEL.md "Reliability labels"): the KPI of a weekly trial with
# controls made from it at these correlations, and the controls of an event's days.
CONTROLS_SEED = 3


def controls_golden() -> dict:
    """The correlation of each control with the KPI and the KPI-like controls among them, on the
    cases COMMANDS.md "Goldens" lists for controls.json."""
    cases = []
    weekly = synthetic.trial("seasonal_flat", "large", 0)
    kpi = np.asarray(weekly["kpi"], dtype=np.float64)
    controls = [synthetic.kpi_like_control(kpi, r, CONTROLS_SEED) for r in synthetic.KPI_LIKE_CORRELATIONS]
    controls += [synthetic.trial_peaks("seasonal_flat").astype(np.float64), np.full(len(kpi), 3.0), -kpi, kpi]
    cases.append((weekly["name"], kpi, controls))
    event = synthetic.event_trial("base", "large", 0)
    days = int(event["event"]["start"])
    kpi = np.asarray(event["kpi"], dtype=np.float64)[:days]
    declared = np.zeros(days)
    for period in event["declared"]:
        declared[period["start"] : min(days, period["start"] + period["length"])] = 1.0
    cases.append((event["name"], kpi, [synthetic.kpi_like_control(kpi, 0.99, CONTROLS_SEED), declared]))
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


# Results over spans of the data (MODEL.md "Results over a span"): a quarter, a burst, a span over
# the end of the data and the whole data.
SPANS_SEED = 14
SPANS = ((0, 13), (60, 4), (100, 56), (0, 156))


def spans_golden(datasets: list[dict]) -> dict:
    """post.spans() on RESULTS_DRAWS points of each dataset."""
    rng = np.random.default_rng(SPANS_SEED)
    out = {}
    for dataset in datasets:
        data, _ = model_data(dataset)
        draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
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
        data, _ = model_data(dataset)
        draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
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


def forecast_golden(datasets: list[dict]) -> dict:
    """post.forecast() on RESULTS_DRAWS points of each dataset, for two plans."""
    rng = np.random.default_rng(FORECAST_SEED)
    out = {}
    for dataset in datasets:
        data, _ = model_data(dataset)
        draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
        h = FORECAST_HORIZON
        media = np.asarray(dataset.get("media", dataset["spend"]), dtype=np.float64)[-h:] * FORECAST_SCALE
        frequency = np.asarray(dataset["frequency"], dtype=np.float64)[-h:] if "frequency" in dataset else None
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
        data, _ = model_data(dataset)
        mode = model.quick_estimate(data)["theta"]
        draws = mode + NEXT_MOVE_WIDTH * rng.normal(0.0, 1.0, (NEXT_MOVE_DRAWS, data.n_params))
        h = NEXT_MOVE_HORIZON
        media = np.asarray(dataset.get("media", dataset["spend"]), dtype=np.float64)[-h:]
        frequency = np.asarray(dataset["frequency"], dtype=np.float64)[-h:] if "frequency" in dataset else None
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


def head(dataset: dict, n: int) -> dict:
    """The dataset cut to its first n periods: every series along time, the rest as it is."""
    out = dict(dataset)
    out["dates"] = dataset["dates"][:n]
    out["kpi"] = np.asarray(dataset["kpi"])[:n]
    out["controls"] = {k: np.asarray(v)[:n] for k, v in dataset["controls"].items()}
    for key in ("spend", "media", "frequency"):
        if key in dataset:
            out[key] = np.asarray(dataset[key])[:n]
    return out


def fit_golden(datasets: list[dict]) -> dict:
    """The in-sample fit of each dataset and the holdout: a model of the periods before it, and
    post.forecast() of the held-out periods from their actual media, frequency and controls."""
    rng = np.random.default_rng(FIT_SEED)
    out = {}
    for dataset in datasets:
        data, _ = model_data(dataset)
        draws = np.array([theta_near_start(rng, data) for _ in range(RESULTS_DRAWS)])
        kpi = np.asarray(dataset["kpi"], dtype=np.float64)
        in_sample = post.fitted(draws, data)
        h = post.holdout_length(data.n_times)
        n = data.n_times - h
        train = head(dataset, n)
        train_data, _ = model_data(train)
        train_draws = np.array([theta_near_start(rng, train_data) for _ in range(RESULTS_DRAWS)])
        controls = [np.asarray(v, dtype=np.float64) for v in dataset["controls"].values()]
        base, assumed = post.future_base_design(
            n, dataset["config"], h, [v[:n] for v in controls], [v[n:] for v in controls]
        )
        assert assumed == []
        media = np.asarray(dataset.get("media", dataset["spend"]), dtype=np.float64)[n:]
        frequency = np.asarray(dataset["frequency"], dtype=np.float64)[n:] if "frequency" in dataset else None
        held = post.forecast(train_draws, train_data, base, media, frequency)["expected"]["mean"]
        out[dataset["name"]] = nan_to_none(
            {
                "config": dataset["config"],
                "draws": draws.tolist(),
                "fitted": in_sample.tolist(),
                "in_sample": post.fit_metrics(kpi, in_sample),
                "holdout": {
                    "length": h,
                    "draws": train_draws.tolist(),
                    "fitted": held.tolist(),
                    "metrics": post.fit_metrics(kpi[n:], held),
                },
            }
        )
    return out


def posterior_golden(dataset: dict) -> tuple[dict, np.ndarray]:
    """Samples the PyMC model. Returns the summary and thinned log ROI draws (chains x draws x C)."""
    import arviz as az
    import pymc
    import pytensor

    import pymc_model

    data, names = model_data(dataset)
    pm_model = pymc_model.build(data)
    idata = pymc_model.sample(pm_model, POSTERIOR_SEED, **SAMPLER)
    posterior = idata.posterior

    def stats(chains: np.ndarray) -> dict:
        flat = chains.reshape(-1)
        q05, q50, q95 = np.quantile(flat, [0.05, 0.5, 0.95])
        return {
            "mean": float(flat.mean()),
            "sd": float(flat.std(ddof=1)),
            "q05": float(q05),
            "q50": float(q50),
            "q95": float(q95),
            "mcse_mean": float(az.mcse(chains)),
            "ess_bulk": float(az.ess(chains)),
            "rhat": float(az.rhat(chains)),
        }

    def each(var: str) -> list[dict]:
        values = posterior[var].values
        return [stats(values[:, :, i]) for i in range(values.shape[2])]

    c = data.n_channels
    log_roi = posterior["log_roi"].values
    roi = np.exp(log_roi)
    kpi_total = float(np.asarray(dataset["kpi"]).sum())
    share = roi * data.spend_total / kpi_total
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "base_columns": names,
        "sampler": {**SAMPLER, "seed": POSTERIOR_SEED},
        "versions": {"pymc": pymc.__version__, "pytensor": pytensor.__version__, "numpy": np.__version__},
        "divergences": int(idata.sample_stats["diverging"].values.sum()),
        "true": dataset["true"],
        "parameters": {
            "log_roi": each("log_roi"),
            "alpha": each("alpha"),
            "ec": each("ec"),
            "b": each("b"),
            "sigma": stats(posterior["sigma"].values),
        },
        "roi": [stats(roi[:, :, i]) for i in range(c)],
        "contribution_share_of_kpi": [stats(share[:, :, i]) for i in range(c)],
    }
    return golden, np.round(log_roi[:, ::THIN, :], 6)


def unconstrained_draws(posterior, data: model.ModelData, sigma: np.ndarray | None = None) -> np.ndarray:
    """PyMC's draws as the reference's unconstrained vector (chains x draws x n_params), in
    the order of model.unpack(): what the engine's sampler draws. `sigma` (chains x draws)
    replaces PyMC's for a model with more than one."""
    sigma = posterior["sigma"].values if sigma is None else sigma
    chains, draws = sigma.shape
    c = data.n_channels
    effect = np.empty((chains, draws, c))
    ec_raw = np.empty((chains, draws, c))
    if not data.is_share.all():
        effect[:, :, ~data.is_share] = posterior["log_roi"].values
    if data.is_share.any():
        share = posterior["share"].values
        effect[:, :, data.is_share] = np.log(share) - np.log1p(-share)
    alpha = posterior["alpha"].values
    if not data.is_rf.all():
        frac = (posterior["ec"].values - model.EC_LO) / (model.EC_HI - model.EC_LO)
        ec_raw[:, :, ~data.is_rf] = np.log(frac) - np.log1p(-frac)
    if data.n_rf > 0:
        ec_raw[:, :, data.is_rf] = np.log(posterior["ec_rf_excess"].values)
        log_slope = np.log(posterior["slope"].values)
    else:
        log_slope = np.empty((chains, draws, 0))
    log_sigma = np.log(sigma)[:, :, None]
    return np.concatenate(
        [effect, np.log(alpha) - np.log1p(-alpha), ec_raw, log_slope, posterior["b"].values, log_sigma], axis=2
    )


def coordinate_names(data: model.ModelData, channels: list[str], base_columns: list[str]) -> list[str]:
    """A name for every coordinate of the unconstrained vector, in its order."""
    effect = [f"{'logit_share' if data.is_share[c] else 'log_roi'}[{name}]" for c, name in enumerate(channels)]
    alpha = [f"logit_alpha[{name}]" for name in channels]
    ec = [f"{'log_ec_excess' if data.is_rf[c] else 'ec_raw'}[{name}]" for c, name in enumerate(channels)]
    slope = [f"log_slope[{name}]" for c, name in enumerate(channels) if data.is_rf[c]]
    return [*effect, *alpha, *ec, *slope, *(f"b[{name}]" for name in base_columns), "log_sigma"]


def channels_posterior_golden(dataset: dict) -> dict:
    """Samples the PyMC model of a dataset of CHANNEL_DATASETS, with the settings and the
    statistics of posterior_golden(). `unconstrained` summarises every coordinate the engine
    samples, in its order; the other entries summarise what a result shows, per channel."""
    import arviz as az
    import pymc
    import pytensor

    import pymc_model

    data, names = model_data(dataset)
    idata = pymc_model.sample(pymc_model.build(data), POSTERIOR_SEED, **SAMPLER)
    theta = unconstrained_draws(idata.posterior, data)

    def stats(chains: np.ndarray) -> dict:
        flat = chains.reshape(-1)
        q05, q50, q95 = np.quantile(flat, [0.05, 0.5, 0.95])
        return {
            "mean": float(flat.mean()),
            "sd": float(flat.std(ddof=1)),
            "q05": float(q05),
            "q50": float(q50),
            "q95": float(q95),
            "mcse_mean": float(az.mcse(chains)),
            "ess_bulk": float(az.ess(chains)),
            "rhat": float(az.rhat(chains)),
        }

    def each(values: np.ndarray) -> list[dict]:
        return [stats(values[:, :, i]) for i in range(values.shape[2])]

    c = data.n_channels
    constrained = [model.constrain(row, data) for row in theta.reshape(-1, data.n_params)]

    def of(name: str) -> np.ndarray:
        return np.array([p[name] for p in constrained]).reshape(theta.shape[0], theta.shape[1], -1)

    roi, slope = of("roi"), of("slope")
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "base_columns": names,
        "channels": dataset["channels"],
        "specs": dataset["specs"],
        "sampler": {**SAMPLER, "seed": POSTERIOR_SEED},
        "versions": {"pymc": pymc.__version__, "pytensor": pytensor.__version__, "numpy": np.__version__},
        "divergences": int(idata.sample_stats["diverging"].values.sum()),
        "true": dataset["true"],
        "parameter_order": "effect[C], logit_alpha[C], ec_raw[C], log_slope[R], b[K], log_sigma",
        "coordinates": coordinate_names(data, dataset["channels"], names),
        "unconstrained": each(theta),
        "effect": each(of("effect")),
        "roi": [stats(roi[:, :, i]) if data.spend_total[i] > 0.0 else None for i in range(c)],
        "contribution_share_of_kpi": each(of("share")),
        "alpha": each(of("alpha")),
        "ec": each(of("ec")),
        "slope": [stats(slope[:, :, i]) if data.is_rf[i] else None for i in range(c)],
        "sigma": stats(of("sigma")[:, :, 0]),
    }
    assert all_finite(golden), "a non-finite value in the posterior of the channels"
    return golden


def geo_coordinate_names(dataset: dict, data: geo.GeoData) -> list[str]:
    """A name for every coordinate of a geo model's unconstrained vector, in its order."""
    channels, geos, controls = dataset["channels"], dataset["geos"], list(dataset["controls"])
    shared = synthetic.base_design({**dataset, "controls": {}})[1]
    names = coordinate_names(data, channels, shared + controls)[:-1]
    names += [f"log_sigma[{g}]" for g in geos] if data.sigma_per_geo else ["log_sigma"]
    names += [f"log_eta[{c}]" for c in channels]
    names += [f"z[{g},{c}]" for g in geos for c in channels]
    names += [f"tau[{g}]" for i, g in enumerate(geos) if i != data.baseline_geo]
    names += [f"log_xi[{k}]" for k in controls]
    names += [f"dev[{g},{k}]" for g in geos for k in controls]
    return names


def geo_unconstrained_draws(posterior, data: geo.GeoData) -> np.ndarray:
    """PyMC's draws of the geo model as geo_reference's unconstrained vector (chains x draws x
    n_params): what the engine's sampler will draw."""
    chains, draws = posterior["eta"].values.shape[:2]
    national = unconstrained_draws(posterior, data, posterior["sigma"].values[:, :, 0])[:, :, :-1]
    parts = [national, np.log(posterior["sigma"].values), np.log(posterior["eta"].values)]
    parts.append(posterior["z"].values.reshape(chains, draws, -1))
    parts.append(posterior["tau"].values)
    if data.n_controls > 0:
        parts += [np.log(posterior["xi"].values), posterior["dev"].values.reshape(chains, draws, -1)]
    return np.concatenate(parts, axis=2)


def geo_posterior_golden(dataset: dict) -> dict:
    """Samples the PyMC geo model of a dataset of GEO_DATASETS with the settings and statistics of
    posterior_golden(): `unconstrained` summarises every coordinate the engine samples, in its
    order; then what a result shows per channel, the hierarchy's parameters and how the sampler
    went (tree depth, gradient evaluations per transition, divergent transitions)."""
    import arviz as az
    import pymc
    import pytensor

    import pymc_model

    data = synthetic.geo_model_data(dataset)
    idata = pymc_model.sample(pymc_model.build_geo(data), POSTERIOR_SEED, **SAMPLER)
    theta = geo_unconstrained_draws(idata.posterior, data)

    def stats(chains: np.ndarray) -> dict:
        flat = chains.reshape(-1)
        q05, q50, q95 = np.quantile(flat, [0.05, 0.5, 0.95])
        return {
            "mean": float(flat.mean()),
            "sd": float(flat.std(ddof=1)),
            "q05": float(q05),
            "q50": float(q50),
            "q95": float(q95),
            "mcse_mean": float(az.mcse(chains)),
            "ess_bulk": float(az.ess(chains)),
            "rhat": float(az.rhat(chains)),
        }

    def each(values: np.ndarray) -> list[dict]:
        return [stats(values[:, :, i]) for i in range(values.shape[2])]

    constrained = [geo.constrain(row, data) for row in theta.reshape(-1, data.n_params)]

    def of(name: str) -> np.ndarray:
        return np.array([np.asarray(p[name]).reshape(-1) for p in constrained]).reshape(theta.shape[0], theta.shape[1], -1)

    roi, slope = of("roi"), of("slope")
    depth = idata.sample_stats["tree_depth"].values
    steps = idata.sample_stats["n_steps"].values
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "geos": dataset["geos"],
        "population": dataset["population"].tolist(),
        "channels": dataset["channels"],
        "specs": dataset["specs"],
        "national": data.national.tolist(),
        "sampler": {**SAMPLER, "seed": POSTERIOR_SEED},
        "versions": {"pymc": pymc.__version__, "pytensor": pytensor.__version__, "numpy": np.__version__},
        "divergences": int(idata.sample_stats["diverging"].values.sum()),
        "tree_depth": {"mean": float(depth.mean()), "max": int(depth.max())},
        "gradient_evaluations": {"mean": float(steps.mean()), "max": int(steps.max())},
        "true": dataset["true"],
        "parameter_order": GEO_PARAMETER_ORDER,
        "coordinates": geo_coordinate_names(dataset, data),
        "unconstrained": each(theta),
        "effect": each(of("effect")),
        "roi": [stats(roi[:, :, i]) if data.spend_total[i] > 0.0 else None for i in range(data.n_channels)],
        "contribution_share_of_kpi": each(of("share")),
        "alpha": each(of("alpha")),
        "ec": each(of("ec")),
        "slope": [stats(slope[:, :, i]) if data.is_rf[i] else None for i in range(data.n_channels)],
        "sigma": each(of("sigma")),
        "eta": each(of("eta")),
        "tau": each(np.delete(of("tau"), data.baseline_geo, axis=2)),
        "gamma": each(of("gamma")),
    }
    assert all_finite(golden), "a non-finite value in the posterior of a geo model"
    return golden


GEO_PARAMETER_ORDER = (
    "effect[C], logit_alpha[C], ec_raw[C], log_slope[R], b[K], log_sigma, log_eta[C], z[G*C], tau[G-1], log_xi[Kc], dev[G*Kc]"
)


def geo_theta_near_start(rng: np.random.Generator, data: geo.GeoData) -> np.ndarray:
    """theta_near_start() for a geo model: the national blocks moved as there, then `log_eta`,
    `z`, `tau`, `log_xi` and `dev` by normal numbers of the widths given here."""
    c, g, kc = data.n_channels, data.n_geos, data.n_controls
    widths = [
        np.full(c, 0.5),
        np.full(c, 1.0),
        np.where(data.is_rf, 0.4, 1.0),
        np.full(data.n_rf, 0.4),
        np.full(data.n_base, 0.5),
        np.full(data.n_sigma, 0.3),
        np.full(c, 0.5),
        np.full(g * c, 1.0),
        np.full(g - 1, 0.5),
        np.full(kc, 0.5),
        np.full(g * kc, 1.0),
    ]
    return geo.quick_start(data) + np.concatenate(widths) * rng.normal(0.0, 1.0, data.n_params)


def geo_constrained_json(theta: np.ndarray, data: geo.GeoData) -> dict:
    """geo.constrain() as JSON; the ROI of a channel without spend is null."""
    p = geo.constrain(theta, data)
    out = {name: values.tolist() for name, values in p.items()}
    out["roi"] = [None if np.isnan(v) else float(v) for v in p["roi"]]
    return out


def geo_golden(dataset: dict) -> dict:
    """channels_golden() for a dataset of GEO_DATASETS: how the geo model reads the dataset, the
    log density and gradient at points around the start of the quick estimate with the
    parameters there, and each geo's baseline and contributions at the first point."""
    data = synthetic.geo_model_data(dataset)
    shared = synthetic.base_design({**dataset, "controls": {}})[1]
    rng = np.random.default_rng(POINT_SEED)
    points = []
    for _ in range(N_POINTS):
        theta = geo_theta_near_start(rng, data)
        lp, grad = geo.logp_and_grad(theta, data)
        points.append(
            {"theta": theta.tolist(), "logp": lp, "grad": grad.tolist(), "constrained": geo_constrained_json(theta, data)}
        )
    theta = np.array(points[0]["theta"])
    contrib = geo.contributions(theta, data)
    golden = {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "geos": dataset["geos"],
        "population": dataset["population"].tolist(),
        "total_population": geo.sum_in_order(dataset["population"]),
        "baseline_geo": data.baseline_geo,
        "base_columns": shared,
        "control_names": list(dataset["controls"]),
        "control_national": [bool(np.asarray(v).ndim == 1) for v in dataset["controls"].values()],
        "n_geos": data.n_geos,
        "n_times": data.n_times,
        "n_channels": data.n_channels,
        "n_rf": data.n_rf,
        "n_shared": data.n_shared,
        "n_controls": data.n_controls,
        "n_sigma": data.n_sigma,
        "n_params": data.n_params,
        "parameter_order": GEO_PARAMETER_ORDER,
        "coordinates": geo_coordinate_names(dataset, data),
        "channels": [
            {**ch, "national": bool(data.national[c])}
            for c, ch in enumerate(channel_descriptions(dataset, data, GEO_COLUMNS[dataset["name"]]))
        ],
        "kpi_value": data.kpi_value,
        "kpi_total": data.kpi_total,
        "kpi_mean": data.y_mean,
        "kpi_std": data.y_std,
        "spend_total": data.spend_total.tolist(),
        "media_medians": data.media_median.tolist(),
        "effect_scale": data.effect_scale.tolist(),
        "ec_log_norm": data.ec_log_norm.tolist(),
        "coef_sd": data.coef_sd.tolist(),
        "start": geo.quick_start(data).tolist(),
        "points": points,
        "decomposition": {
            "point": 0,
            "baseline": geo.baseline(theta, data).tolist(),
            "contributions": contrib.tolist(),
            "contribution_totals": contrib.sum(axis=(0, 1)).tolist(),
        },
    }
    assert all_finite(golden), "a non-finite value in the geo golden"
    return golden


def quick_geo_golden(dataset: dict) -> dict:
    """quick_golden() for a geo model."""
    data = synthetic.geo_model_data(dataset)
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


# geo_results.json: points standing in for draws, and what is asked of them. Nine draws put the 5%
# and 95% quantiles between two draws, on either side of halfway.
GEO_RESULTS_SEED = 21
GEO_RESULTS_DRAWS = 9
GEO_SPANS = ((0, 104), (8, 6), (30, 13), (103, 1))
GEO_PERIOD_SETS = (("whole", list(range(104))), ("weeks", list(range(60, 64))), ("apart", [8, 9, 10, 47, 48, 90]))
GEO_PERIOD_MULTIPLIERS = (0.0, 0.5, 1.0, 2.5)
GEO_TRIAL = (0.5, 2.0, 1.0, 3.0)
GEO_HORIZON = 8
GEO_NOISE_SEED = 20261222


def geo_national_plan(dataset: dict, first: int) -> tuple[np.ndarray, np.ndarray]:
    """The country's variable and frequency (each periods x C) of a geo dataset from period `first`,
    as a plan gives them: the sum over the geos, and the mean of the geos' frequencies weighted by
    their reach (0 where nobody is reached, or without a frequency)."""
    media, frequency = [], []
    for x, f in zip(dataset["media"], dataset["frequency"]):
        total = geo_post.national_series(x)
        shown = np.zeros(total.size) if f is None else geo_post.national_series(x * f)
        media.append(total[first:])
        frequency.append(np.divide(shown, total, out=np.zeros(total.size), where=total > 0.0)[first:])
    return np.column_stack(media), np.column_stack(frequency)


def geo_head(dataset: dict, n: int) -> dict:
    """The geo dataset cut to its first n periods in every geo."""
    cut = lambda x: None if x is None else np.asarray(x)[..., :n]  # noqa: E731
    out = {**dataset, "dates": dataset["dates"][:n], "kpi": cut(dataset["kpi"])}
    out["controls"] = {k: cut(v) for k, v in dataset["controls"].items()}
    out.update({key: [cut(x) for x in dataset[key]] for key in ("spend", "media", "frequency")})
    return out


def geo_forecast_case(name: str, dataset: dict, data: model.ModelData, draws: np.ndarray, planned: list, seed: int | None) -> dict:
    """post.forecast() of a model over GEO_HORIZON periods: the country's last periods times
    FORECAST_SCALE, with the controls `planned` (None at their mean)."""
    if isinstance(data, geo.GeoData):
        media, frequency = geo_national_plan(dataset, -GEO_HORIZON)
    else:
        media, frequency = dataset["media"][-GEO_HORIZON:], dataset["frequency"][-GEO_HORIZON:]
    media = media * FORECAST_SCALE
    controls = list(dataset["controls"].values())
    base, assumed = post.future_base_design(data.n_times, dataset["config"], GEO_HORIZON, controls, planned)
    case = {"name": name, "media": media, "frequency": frequency, "future_base": base, "assumed": assumed}
    case["controls_future"] = planned
    case["noise_seed"] = seed
    return {**case, **post.forecast(draws, data, base, media, frequency, seed)}


def geo_fit_case(rng: np.random.Generator, dataset: dict, data: geo.GeoData, draws: np.ndarray) -> dict:
    """fit_golden() for a geo dataset: the metrics are of the country's series, the holdout the last
    periods of every geo, forecast from the country's actual media and national controls."""
    kpi = geo_post.national_series(dataset["kpi"])
    in_sample = post.fitted(draws, data)
    h = post.holdout_length(data.n_times)
    n = data.n_times - h
    train = synthetic.geo_model_data(geo_head(dataset, n))
    train_draws = np.array([geo_theta_near_start(rng, train) for _ in range(GEO_RESULTS_DRAWS)])
    controls = [np.asarray(v) for v in dataset["controls"].values()]
    planned = [v[n:] if v.ndim == 1 else None for v in controls]
    base, _ = post.future_base_design(n, dataset["config"], h, [v[..., :n] for v in controls], planned)
    media, frequency = geo_national_plan(dataset, n)
    held = post.forecast(train_draws, train, base, media, frequency)["expected"]["mean"]
    return {
        "fitted": in_sample,
        "in_sample": post.fit_metrics(kpi, in_sample),
        "holdout": {
            "length": h,
            "draws": train_draws,
            "media": media,
            "frequency": frequency,
            "fitted": held,
            "metrics": post.fit_metrics(kpi[n:], held),
        },
    }


def geo_data_flags(dataset: dict, data: geo.GeoData) -> dict:
    """reliability.geo_data_flags() of a geo dataset, its flags read on the country's series of the
    data's periods."""
    variable = np.column_stack([geo_post.national_series(x)[-data.n_times :] for x in dataset["media"]])
    country = reliability.data_flags(variable, data.n_base, geo_post.national_series(dataset["kpi"]), dataset["config"]["period"])
    return reliability.geo_data_flags(country, data)


def period_sets(draws: np.ndarray, data: model.ModelData, spend: np.ndarray, sets) -> list[dict]:
    """post.period_curves() and post.period_trial() over each of the named `sets` of periods."""
    trial = GEO_TRIAL[: data.n_channels]
    return [
        {
            "name": name,
            "periods": periods,
            "channels": post.period_curves(draws, data, spend, periods, GEO_PERIOD_MULTIPLIERS),
            "trial": {"multipliers": list(trial), **post.period_trial(draws, data, spend, periods, trial)},
        }
        for name, periods in sets
    ]


def geo_results_golden(dataset: dict) -> dict:
    """What post reports for a geo model, over GEO_RESULTS_DRAWS points of a dataset of
    GEO_DATASETS (MODEL.md "Results of a geo model")."""
    rng = np.random.default_rng(GEO_RESULTS_SEED)
    data = synthetic.geo_model_data(dataset)
    c = data.n_channels
    draws = np.array([geo_theta_near_start(rng, data) for _ in range(GEO_RESULTS_DRAWS)])
    kpi = geo_post.national_series(dataset["kpi"])
    spend = np.column_stack([geo_post.national_series(x) for x in dataset["spend"]])
    present = float(data.spend_total.sum())
    controls = [np.asarray(v) for v in dataset["controls"].values()]
    planned = [v[-GEO_HORIZON:] if v.ndim == 1 else None for v in controls]
    per_geo = synthetic.geo_model_data(dataset, sigma_per_geo=True)
    per_geo_draws = np.array([geo_theta_near_start(rng, per_geo) for _ in range(GEO_RESULTS_DRAWS)])
    golden = {
        "config": dataset["config"],
        "draws": draws,
        "kpi": kpi,
        "spend": spend,
        "multipliers": MULTIPLIERS,
        "results": post.results(draws, data, np.array(MULTIPLIERS)),
        "pooled_roi": [{"members": m, "roi": post.pooled_roi(draws, data, m)} for m in ([0, 2], list(range(c)))],
        "spans": post.spans(draws, data, kpi, spend, list(GEO_SPANS)),
        "period_multipliers": list(GEO_PERIOD_MULTIPLIERS),
        "period_sets": period_sets(draws, data, spend, GEO_PERIOD_SETS),
        "reallocation": [
            {"name": "defaults", **post.reallocate(draws, data)},
            {
                "name": "wider",
                "budget_asked": 1.2 * present,
                "lower": np.full(c, 0.5),
                "upper": np.full(c, 1.5),
                **post.reallocate(draws, data, 1.2 * present, np.full(c, 0.5), np.full(c, 1.5)),
            },
        ],
        "forecast": [
            geo_forecast_case("controls_at_mean", dataset, data, draws, [None] * len(controls), None),
            geo_forecast_case("controls_planned", dataset, data, draws, planned, GEO_NOISE_SEED),
        ],
        "forecast_sigma_per_geo": {
            "draws": per_geo_draws,
            **geo_forecast_case("sigma_per_geo", dataset, per_geo, per_geo_draws, planned, GEO_NOISE_SEED),
        },
        "fit": geo_fit_case(rng, dataset, data, draws),
        "data_flags": geo_data_flags(dataset, data),
    }
    return nan_to_none(golden)


# history.json: datasets whose first weeks lose their KPI, more of them than max_lag so that the
# model cuts the media kept (MODEL.md "Media before the KPI"); the geos' first control per capita.
HISTORY_DATASETS = ("weekly_3ch", "weekly_mixed", "geo_small", "geo_skewed")
HISTORY_WEEKS = 10
HISTORY_SEED = 23
HISTORY_POINTS = 3
HISTORY_SPANS = ((0, 94), (0, 3), (30, 13))
HISTORY_PERIOD_SETS = (("whole", list(range(94))), ("first", list(range(5))), ("apart", [0, 1, 40, 41]))


def history_dataset(name: str) -> dict:
    """A dataset of history.json, read from its file and cut."""
    of_geos = {make.__name__: make for make in GEO_DATASETS}
    if name in of_geos:
        cut = synthetic.with_history(read_geo_csv(of_geos[name]()), HISTORY_WEEKS)
        return {**cut, "per_capita": [k == 0 for k in range(len(cut["controls"]))]}
    return synthetic.with_history(read_csv(FIXTURES / f"{name}.csv", getattr(synthetic, name)()), HISTORY_WEEKS)


def history_golden(name: str) -> dict:
    """A model with media before the KPI: how it reads the dataset, its log density and gradient, its
    quick estimate, and what post reports over GEO_RESULTS_DRAWS points."""
    rng = np.random.default_rng(HISTORY_SEED)
    dataset = history_dataset(name)
    of_geos = "geos" in dataset
    data = synthetic.geo_model_data(dataset) if of_geos else synthetic.model_data(dataset)
    near_start = geo_theta_near_start if of_geos else theta_near_start
    points = []
    for _ in range(HISTORY_POINTS):
        theta = near_start(rng, data)
        lp, grad = geo.logp_and_grad(theta, data)
        points.append({"theta": theta, "logp": lp, "grad": grad})
    draws = np.array([near_start(rng, data) for _ in range(GEO_RESULTS_DRAWS)])
    kpi = geo_post.national_series(dataset["kpi"])
    spend = np.column_stack([geo_post.national_series(x) for x in dataset["spend"]]) if of_geos else dataset["spend"]
    quick = quick_geo_golden(dataset) if of_geos else quick_golden(dataset)
    if quick["stop"] == "iterations":  # short of the mode, where it ends depends on the last bits
        quick = {key: quick[key] for key in ("start", "path", "stop")}
    golden = {
        "config": dataset["config"],
        "weeks_before": HISTORY_WEEKS,
        "history": data.history,
        "per_capita": dataset.get("per_capita", []),
        "media_medians": data.media_median,
        "points": points,
        "quick": quick,
        "draws": draws,
        "multipliers": MULTIPLIERS,
        "results": post.results(draws, data, np.array(MULTIPLIERS)),
        "spans": post.spans(draws, data, kpi, spend, list(HISTORY_SPANS)),
        "period_multipliers": list(GEO_PERIOD_MULTIPLIERS),
        "period_sets": period_sets(draws, data, spend, HISTORY_PERIOD_SETS),
        "reallocation": [{"name": "defaults", **post.reallocate(draws, data)}],
        "forecast": [geo_forecast_case("controls_at_mean", dataset, data, draws, [None] * len(dataset["controls"]), GEO_NOISE_SEED)],
        **({"data_flags": geo_data_flags(dataset, data)} if of_geos else {}),
    }
    return nan_to_none(golden)


def timed_geo_description(dataset: dict) -> dict:
    """What a measurement needs to build the model of a dataset of TIMED_GEO_DATASETS, with the
    keys of an entry of geo.json."""
    data = synthetic.geo_model_data(dataset)
    return {
        "dataset": dataset["name"],
        "config": dataset["config"],
        "geos": dataset["geos"],
        "population": dataset["population"].tolist(),
        "base_columns": synthetic.base_design({**dataset, "controls": {}})[1],
        "control_names": list(dataset["controls"]),
        "control_national": [bool(np.asarray(v).ndim == 1) for v in dataset["controls"].values()],
        "n_geos": data.n_geos,
        "n_times": data.n_times,
        "n_channels": data.n_channels,
        "n_params": data.n_params,
        "channels": [
            {**ch, "national": bool(data.national[c])}
            for c, ch in enumerate(channel_descriptions(dataset, data, GEO_COLUMNS[dataset["name"]]))
        ],
        "kpi_value": data.kpi_value,
    }


def write_geo(posterior: bool) -> None:
    """The fixtures and goldens of GEO_DATASETS; with PyMC, posterior_geo.json. Also the fixtures
    of TIMED_GEO_DATASETS, each with the description of its channels."""
    for make in TIMED_GEO_DATASETS:
        dataset = write_geo_exactly(make())
        path = FIXTURES / f"{dataset['name']}.json"
        path.write_text(json.dumps(timed_geo_description(dataset), indent=1) + "\n")
    datasets = [write_geo_exactly(make()) for make in GEO_DATASETS]
    dump("geo.json", {d["name"]: geo_golden(d) for d in datasets})
    dump("quick_geo.json", {d["name"]: quick_geo_golden(d) for d in datasets})
    dump("geo_results.json", {d["name"]: geo_results_golden(d) for d in datasets})
    if posterior:
        dump("posterior_geo.json", {d["name"]: geo_posterior_golden(d) for d in datasets})


# The cases of text.json. Invented, like every fixture: no cell comes from a real file.
TEXT_NORMALISE = [
    "", "abc", "  abc  ", "\t12\t", "　１２３　", " \t　", "a b", "０１２３４５６７８９", "＋－．，％／",
    "−5", "２０２６／１／５", "￥１，０００", "媒体", " キャンペーン　A ", " 12", "12\n",
]  # fmt: skip
TEXT_NUMBERS = [
    # read on the exact path
    "0", "7", "42", "-42", "+42", "1234567", "1,234,567", "12,345", "1,000", "999", "0,123", "000123",
    "3.14", ".5", "5.", "-.5", "0.000123", "1,234.56", "1e3", "1E3", "1.5e-3", "2e+2", "1,000e2", "0.3",
    "12.5%", "-3%", "100％", "¥1,000", "￥1,000", "$12.50", "€7", "£0.99", "-¥500", "¥-500", "+$5", "$+5",
    "￥1,200,000", "¥5%", "100円", "-1,500円", "１２０円", "¥ 100", "￥　1,000", "-¥ 5", "$  3.5", "１２３", "１，２３４．５", "－１２３", "−45.5", "＋７", "  12  ", "\t12\t",
    "　1,234　", "-0", "0.0", "-0.00", "0e999", "0.000e-999", "9007199254740991", "1e22", "1e-22",
    "123456789012345e22", "0.000000000000000000001", "100000000000000000000000e-23",
    # read on the other path
    "9007199254740992", "9007199254740993", "123456789012345678", "1234567890123456789012345",
    "0.1234567890123456789", "1e23", "1e-23", "6.02214076e23", "1.7976931348623157e308", "1e308",
    "2.2250738585072014e-308", "3e-308", "1e-300", "123456789e-200", "-98765432109876543210.5", "4.9e300",
    "0.00000000000000000000000000000000000000000000000000012345",
    # blank
    "", " ", "　", "\t 　",
    # not numbers
    "-", "+", ".", "-.", "e5", "1e", "1e+", "abc", "12a", "1 000", "1,00", "1,0000", ",123", "1,,234", "1,234,",
    "12,34.5", "1234,567", "1.5,000", "--1", "+-1", "¥¥1", "$¥1", "-¥-1", "1-", "1¥", "¥100円", "100円%", "1円0", "円", "(123)", "NaN",
    "nan", "inf", "-inf", "Infinity", "0x1F", "1.2.3", "1e2.5", "1%%", "%", "¥", "12 %", "- 1", "１２　３", "1_000",
    "٣", "1e400", "1e309", "1.8e308", "1e-400", "2e-308", "5e-324", "1e999999999999999999999",
    "-1e-99999999999999999999", "2026-01-05", "媒体",
    # the digits of the cell move a long written exponent by almost MAX_FIELD_LENGTH
    "1" + "0" * 9979 + "e-100000", "0." + "0" * 9990 + "1e100000",
]  # fmt: skip
TEXT_DATES = [
    # days
    "2026-01-05", "2026-1-5", "2026-1-05", "2026/01/05", "2026/1/5", "2026/12/1", "20260105", "2026年1月5日",
    "2026年01月05日", "２０２６年１月５日", "２０２６／１／５", "２０２６０１０５", "2026－01－05", "2026−1−5",
    " 2026-01-05 ", "　2026/1/5　", "2024-02-29", "2000-02-29", "20240229", "1900-01-01", "19000101",
    "2200-12-31", "22001231", "1970-01-01", "1969-12-31", "2026-12-31", "2026年12月31日",
    "2026-01-05 00:00:00", "2026-01-05T00:00", "2026/1/5 0:00", "20260105 00:00", "2026年1月5日 0:00",
    "2026-01-05T0:00:00", "２０２６/１/５　０:００",
    # months
    "2026-01", "2026-1", "2026/1", "2026/01", "2026年1月", "2026年01月", "２０２６年１２月", "1900-01", "2200/12",
    "2024-02", " 2026-07 ",
    # not dates
    "", " ", "　", "2026-02-30", "2025-02-29", "1900-02-29", "2100年2月29日", "2026-13-01", "2026-00-10",
    "2026-01-00", "2026-04-31", "1899-12-31", "2201-01-01", "18991231", "22010101", "20260230", "20261301",
    "202601", "2026", "26/1/5", "2026-01-05 01:00", "2026-01-05 0:00:01", "2026-01-05 0", "2026-01-05 000:00",
    "2026-01 00:00", "2026-01-05 00:00:00:00", "2026-01-05  00:00", "2026-01-05 00:0", "2026-01-05t00:00", "2026-01/05",
    "2026/01-05", "2026-001-05", "2026-01-005", "2026-01-", "2026-", "2026--05", "2026年1月5", "2026年1",
    "2026年1日", "2026年1月5日月", "2026年 1月 5日", "2026.01.05", "01/05/2026", "1/5/2026", "Jan 5 2026",
    "2026-1-5-", "2026/1/5/", "2026-01-05x", "202601051", "2026010", "2026年13月", "2026年0月", "2026-13",
    "0000-01-01", "abcd-01-05", "令和8年1月5日", "2026 01 05", "-2026-01-05", "+20260105", "2026年1月5日(月)",
]  # fmt: skip
TEXT_CALENDAR_DAYS = [
    (1, 1, 1), (1600, 2, 29), (1899, 12, 31), (1900, 1, 1), (1900, 2, 28), (1900, 3, 1), (1969, 12, 31),
    (1970, 1, 1), (1970, 1, 2), (1970, 3, 1), (1999, 12, 31), (2000, 1, 1), (2000, 2, 29), (2000, 3, 1),
    (2024, 2, 29), (2024, 12, 30), (2025, 2, 28), (2026, 1, 4), (2026, 1, 5), (2026, 4, 30), (2026, 12, 31),
    (2100, 2, 28), (2100, 3, 1), (2200, 12, 31), (2400, 2, 29), (9999, 12, 31),
]  # fmt: skip
TEXT_CALENDAR_STRIDE = range(-30011, 85000, 3331)
LONG_HEADER = "日付,媒体,キャンペーン,費用,表示回数\n"
# (text, the delimiter given or None, the limits that differ from the constants)
TEXT_CSV: list[tuple[str, str | None, dict]] = [
    ("date,kpi\n2026-01-05,10\n2026-01-12,12\n", None, {}),
    ("date,kpi\n2026-01-05,10\n2026-01-12,12", None, {}),
    ("date,kpi\r\n2026-01-05,10\r\n2026-01-12,12\r\n", None, {}),
    ("date,kpi\r2026-01-05,10\r2026-01-12,12\r", None, {}),
    ("date,kpi\r\n2026-01-05,10\n2026-01-12,12\r2026-01-19,9", None, {}),
    ("﻿date,kpi\n2026-01-05,10\n", None, {}),
    ("﻿\ndate,kpi\n2026-01-05,10\n", None, {}),
    ("date,﻿kpi\n2026-01-05,10\n", None, {}),
    (
        LONG_HEADER
        + '2026年1月5日,テレビ,春の新生活,"￥1,200,000",３４５６７８\n'
        + '２０２６年１月１２日,検索,ブランド指名,"￥350,000","12,345"\n',
        None,
        {},
    ),
    # the delimiter
    ("date\tkpi\tsearch\n2026-01-05\t10\t1,5\n2026-01-12\t12\t2,5\n", None, {}),
    ("date;kpi\n2026-01-05;1,5\n2026-01-12;2,5\n", None, {}),
    ("a,b;c\n1,2;3\n", None, {}),
    ("a\tb;c\n1\t2;3\n", None, {}),
    ("a;b;c,d\n1;2;3,4\n", None, {}),
    ("a,b\tc\td;e;f;g\n1,2\t3\t4;5;6;7\n", None, {}),
    ("a b\n1 2\n", None, {}),
    ("a,b;c\n1;2\n", None, {}),
    ("a,b\n1;2;3\n4;5;6\n", None, {}),
    ('name,note\n"a;b;c",x\n"d;e",y\n', None, {}),
    ('name;note\n"a\nb,c";x\ny;z\n', None, {}),
    ("\n\na;b\n\n1;2\n", None, {}),
    ("k,v\n" * 10 + "x;y;z\n", None, {}),
    ("k;v\n" * 9 + "x,y;z\n", None, {}),
    ("k;v\n" * 10 + "x,y;z\n", None, {}),
    ("a;b\n1;2\n", ",", {}),
    ("a,b\n1,2\n", ";", {}),
    ("a,b\n1,2\n", "\t", {}),
    ("媒体;費用\nテレビ;1,5\n", ";", {}),
    # quotes
    ('media,note\n"TV, national","said ""hi"""\n"line1\nline2",x\n', None, {}),
    ('a,b\n"x\r\ny",1\n"p\rq",2\n3,4,5\n', None, {}),
    ('a,b\n"",""\n""\n', None, {}),
    ('a,b\n1,"2"', None, {}),
    ('a\tb\n"x\ty"\t1\n', None, {}),
    ('"first\nheader","second, header"\n1,2\n', None, {}),
    ('a,b\n5" screen,1\n x "y",2\n', None, {}),
    ('a,b\n"""",""""""\n', None, {}),
    ('"', None, {}),
    ('""', None, {}),
    ('"""', None, {}),
    ('""""', None, {}),
    ('""\n""\n', None, {}),
    ('"\n"\n"\n"\n', None, {}),
    ('a,b\n1,2\n3,"oops\nmore\n', None, {}),
    ('a,b\n"x"y,1\n', None, {}),
    ('"a" ,b\n1,2\n', None, {}),
    ('a\n\n"x"garbage"more"\n', None, {}),
    ('a,b\n"x""\n', None, {}),
    # empty lines and the shape of rows
    ("a,b\n\n1,2\n\r\n\r\n3,4\n\n", None, {}),
    ("a,b\r\r1,2\r\r", None, {}),
    ("a,b\n \n1,2\n", None, {}),
    ("a, b\n 1 ,2\t\n", None, {}),
    ("a,b,c\n1\n1,2\n1,2,3\n,,\n", None, {}),
    ("a,b\n1,", None, {}),
    ("a,b\n1,2,3\n", None, {}),
    ("a,b\n1,2,\n", None, {}),
    ("a,b\n1,2,,\n3,4\n5,6,\r\n", None, {}),
    ("a;b\n1;2;;\n", None, {}),
    ("a,b\n1,2, \n", None, {}),
    ('a,b\n1,2,""\n', None, {}),
    ("a,b\n\n\n1,2\n\n1,2,3\n", None, {}),
    ("媒体\nテレビ\n検索\n", None, {}),
    ("", None, {}),
    ("a,b", None, {}),
    ("a,b\n", None, {}),
    ("\n\n\r\n", None, {}),
    ("﻿", None, {}),
    # the limits, at each and one above
    ("a\n1\n2\n", None, {"max_rows": 3}),
    ("a\n1\n2\n3", None, {"max_rows": 3}),
    ("a\n\n1\n2\n\n3\n", None, {"max_rows": 3}),
    ("a\n1\n2\n\n\n", None, {"max_rows": 3}),
    ("a,b,c\n1,2,3\n", None, {"max_columns": 3}),
    ("a,b,c,d\n1,2,3,4\n", None, {"max_columns": 3}),
    ("a,b,c\n1,2,3,\n", None, {"max_columns": 3}),
    ("a,b\n1,2,3,4\n", None, {"max_columns": 3}),
    ("abcde,b\n12345,テレビ広告\n", None, {"max_field_length": 5}),
    ("a,b\n123456,2\n", None, {"max_field_length": 5}),
    ('a,b\n"12,45",2\n', None, {"max_field_length": 5}),
    ('a,b\n"12,456",2\n', None, {"max_field_length": 5}),
    ('a,b\n"1""""5",2\n', None, {"max_field_length": 5}),
    ('a,b\n1,"2\n3,4\n5,6\n7,8\n', None, {"max_field_length": 5}),
    ("a,b\n1,2\n3,4", None, {"max_file_bytes": 11}),
    ("a,b,c\n1\n\n2\n", None, {"max_cells": 9}),
    ("a,b,c\n1\n\n2\n3\n", None, {"max_cells": 9}),
    ("a,b\n1,2,\n3,4\n", None, {"max_cells": 6}),
    ("a,b\n1,2,\n3,4\n", None, {"max_cells": 5}),
    ("a,b\n1,2\n3,4\n", None, {"max_file_bytes": 11}),
]
TEXT_CSV_CELLS = [
    "", "abc", "TV", "テレビ", "0", "1,000", "=SUM(A1:A9)", "+1", "-1", "@cmd", "\tx", "\rx", "=", "+", "-", "@",
    "\t", "\r", "\n", ",", '"', '""', "a=b", "a+b", "a-b", "a@b", "a,b", 'say "hi"', "line1\nline2", "a\rb",
    "x\r\ny", "=1,2", '="x"', '-"a",b', "'already", "'=1", " =x", "＝全角", "－全角", "a;b", "a\tb", "a'b",
    "媒体, キャンペーン", "検索@ブランド", "-キャンペーン", "@媒体", "+81-3-0000-0000",
    '=HYPERLINK("http://example.invalid","x")', "\r\n", "\n=1", "x ", " x", "\u3000x", "x\u3000", "\ufeffx",
    "\u00a0x", "x\t", "\x85x", "\u200bx",
]  # fmt: skip

COLUMNS_EXPORT = (
    LONG_HEADER
    + '2026年1月5日,テレビ,春の新生活,"￥1,200,000",３４５６７８\n'
    + '２０２６/１/１２,検索,ブランド指名,,"12,345"\n'
    + "2026-01-19 0:00,検索,一般,350000円,\n"
    + "2026-01-26,動画,春の新生活,-,(1200)\n"
)
COLUMNS_BAD_CELLS = "date,kpi\n2026-01-05,10\n,\n 　,　\n2026-01-19,abc\n2026-13-01,12.5%\n"
# (CSV text, column): each column is read both as dates and as numbers.
TEXT_COLUMNS: list[tuple[str, int]] = [
    (COLUMNS_EXPORT, 0),
    (COLUMNS_EXPORT, 1),
    (COLUMNS_EXPORT, 3),
    (COLUMNS_EXPORT, 4),
    (LONG_HEADER + '2026/1/5,テレビ,春,"1,000",1e400\n2026/2/30,検索,夏,1.5,0.000\n', 4),
    ("月,売上\n2026-01,100\n2026-02-01,200\n2026年3月,300\n20260401,400\n", 0),
    ("月,売上\n2026-01,100\n2026-02-01,200\n2026年3月,300\n20260401,400\n", 1),
    (COLUMNS_BAD_CELLS, 0),
    (COLUMNS_BAD_CELLS, 1),
    ("date,kpi\n" + "x,1\n" * 20 + "2026-01-05,y\n", 0),
    ("date,kpi\n" + "x,1\n" * 21 + "2026-01-05,y\n", 0),
    ("date,kpi\n2026-01-05,1\n" + "x,y\n" * 20, 1),
    ("date,kpi\n2026-01-05,1\n" + "x,y\n" * 25, 1),
    ("date,kpi\n2026-01-05,1\n", 2),
    ("date,kpi\n2026-01-05,1\n", -1),
]


def double_bits(value: float) -> str:
    """The IEEE 754 bits of a double as 16 hexadecimal digits."""
    return struct.pack(">d", value).hex()


def text_golden() -> dict:
    """Cells, numbers, dates and calendar days as table_reference.py reads them, accepted and
    refused, in the layout COMMANDS.md "Goldens" gives for text.json."""
    numbers = []
    for text in TEXT_NUMBERS:
        try:
            value = table.read_number(text)
        except ValueError:
            numbers.append({"text": text, "error": True})
            continue
        if value is None:
            numbers.append({"text": text, "blank": True})
        else:
            numbers.append({"text": text, "value": value, "bits": double_bits(value)})

    dates = []
    for text in TEXT_DATES:
        try:
            kind, day = table.read_date(text)
        except ValueError:
            dates.append({"text": text, "error": True})
            continue
        dates.append({"text": text, "kind": kind, "day": day})

    days = [table.days_from_civil(*ymd) for ymd in TEXT_CALENDAR_DAYS] + list(TEXT_CALENDAR_STRIDE)
    calendar = []
    for day in sorted(days):
        y, m, d = table.civil_from_days(day)
        assert table.days_from_civil(y, m, d) == day
        calendar.append(
            {
                "day": day,
                "year": y,
                "month": m,
                "day_of_month": d,
                "weekday": table.weekday(day),
                "days_in_month": table.days_in_month(y, m),
                "text": table.format_day(day),
            }
        )

    csv_cases = []
    for text, delimiter, changed in TEXT_CSV:
        limits = {
            "max_file_bytes": table.MAX_FILE_BYTES,
            "max_rows": table.MAX_ROWS,
            "max_columns": table.MAX_COLUMNS,
            "max_field_length": table.MAX_FIELD_LENGTH,
            "max_cells": table.MAX_CELLS,
            **changed,
        }
        case = {"text": text, "delimiter": delimiter, "limits": limits}
        try:
            read = table.read_csv(text, delimiter, **limits)
        except table.CsvError as e:
            case["error"] = {"kind": e.kind, "row": e.row}
        else:
            case["table"] = {
                "delimiter": read.delimiter,
                "rows": read.rows,
                "skipped_lines": read.skipped_lines,
                "padded_rows": read.padded_rows,
                "trimmed_rows": read.trimmed_rows,
            }
        csv_cases.append(case)

    columns = []
    for text, column in TEXT_COLUMNS:
        rows = table.read_csv(text).rows
        case = {"text": text, "column": column}
        try:
            date_column = table.read_date_column(rows, column)
            number_column = table.read_number_column(rows, column)
        except ValueError:
            case["error"] = True
        else:
            case["dates"] = {
                "kinds": date_column.kinds,
                "days": date_column.days,
                "bad_rows": date_column.bad_rows,
                "bad_count": date_column.bad_count,
            }
            case["numbers"] = {
                "bits": [None if value is None else double_bits(value) for value in number_column.values],
                "bad_rows": number_column.bad_rows,
                "bad_count": number_column.bad_count,
            }
        columns.append(case)

    return {
        "limits": {
            "max_file_bytes": table.MAX_FILE_BYTES,
            "max_rows": table.MAX_ROWS,
            "max_columns": table.MAX_COLUMNS,
            "max_field_length": table.MAX_FIELD_LENGTH,
            "max_cells": table.MAX_CELLS,
            "delimiter_lines": table.DELIMITER_LINES,
            "min_year": table.MIN_YEAR,
            "max_year": table.MAX_YEAR,
            "max_reported_rows": table.MAX_REPORTED_ROWS,
        },
        "normalise": [{"text": text, "out": table.normalise(text)} for text in TEXT_NORMALISE],
        "numbers": numbers,
        "dates": dates,
        "calendar": calendar,
        "csv": csv_cases,
        "csv_cells": [{"text": text, "out": table.csv_cell(text)} for text in TEXT_CSV_CELLS],
        "columns": columns,
    }


def write_channels(posterior: bool) -> None:
    """The fixtures and goldens of CHANNEL_DATASETS."""
    datasets = [write_exactly(make()) for make in CHANNEL_DATASETS]
    dump("channels.json", {d["name"]: channels_golden(d) for d in datasets})
    dump("quick_channels.json", {d["name"]: quick_golden(d) for d in datasets})
    if posterior:
        dump("posterior_channels.json", {d["name"]: channels_posterior_golden(d) for d in datasets})


def write_timed() -> None:
    """The fixtures of TIMED_CHANNEL_DATASETS, each with the description of its channels."""
    for make in TIMED_CHANNEL_DATASETS:
        dataset = write_exactly(make())
        path = FIXTURES / f"{dataset['name']}.json"
        path.write_text(json.dumps(timed_description(dataset), indent=1) + "\n")


def write_embedded() -> None:
    for path, source in embedded().items():
        path.write_text(source)
    print("wrote", sorted(p.name for p in GOLDEN.iterdir()))


def prepare_golden() -> dict:
    """What prepare_reference.py makes of the sources of prepare_cases.py."""

    def refused(call) -> dict:
        try:
            call()
        except prep.PrepareError as error:
            return {"error": error.kind, "source": error.source, "days": error.days, "count": error.count}
        raise AssertionError("the case was to be refused")

    def split(case: dict) -> dict:
        try:
            keys = prep.group_keys(case["keys"], case["groups"]) if "groups" in case else case["keys"]
            names, days, series = prep.split_sum(case["days"], keys, case["values"])
        except prep.PrepareError as error:
            return {**case, "error": error.kind}
        return {**case, "names": names, "sorted_days": days, "series": series}

    def split_list(case: dict) -> dict:
        try:
            names, totals = prep.split_values(case["keys"], case["values"])
        except prep.PrepareError as error:
            return {**case, "error": error.kind}
        return {**case, "names": names, "totals": totals}

    def granularity(case: dict) -> dict:
        try:
            return {**case, "granularity": prep.detect_granularity(case["kinds"], case["days"])}
        except prep.PrepareError as error:
            return {**case, "error": error.kind}

    return {
        "min_periods": prep.MIN_PERIODS,
        "max_split_channels": prep.MAX_SPLIT_CHANNELS,
        "max_split_values": prep.MAX_SPLIT_VALUES,
        "tables": {name: {"spec": make(), "table": prep.prepare(make())} for name, make in prepare_cases.TABLES.items()},
        "errors": {
            name: {"spec": spec, **refused(lambda spec=spec: prep.prepare(spec))} for name, (_, spec) in prepare_cases.errors().items()
        },
        "splits": [split(case) for case in prepare_cases.splits()],
        "split_lists": [split_list(case) for case in prepare_cases.split_lists()],
        "granularities": [granularity(case) for case in prepare_cases.granularities()],
    }


def prepare_geo_golden() -> dict:
    """What prepare_reference.py makes of the sources of prepare_cases.py that have a geo column."""

    def refusal(error: prep.PrepareError) -> dict:
        return {"error": error.kind, "source": error.source, "days": error.days, "count": error.count, "geos": error.geos}

    def table(spec: dict) -> dict:
        try:
            return {"spec": spec, "table": prep.prepare_geo(spec)}
        except prep.PrepareError as error:
            return {"spec": spec, **refusal(error)}

    def geo_list(cells: list[str]) -> dict:
        try:
            names, index = prep.read_geos(cells)
        except prep.PrepareError as error:
            return {"cells": cells, "error": error.kind}
        return {"cells": cells, "names": names, "index": index}

    def split(case: dict) -> dict:
        try:
            names, geos, parts = prep.split_geos(case["days"], prep.group_keys(case["keys"], case.get("groups", [])), case["geos"], case["values"])
        except prep.PrepareError as error:
            return {**case, "error": error.kind}
        return {**case, "names": names, "geo_names": geos, "parts": parts}

    return {
        "max_geos": prep.MAX_GEOS,
        "tables": {name: table(make()) for name, make in prepare_cases.GEO_TABLES.items()},
        "errors": {name: table(spec) for name, (_, spec) in prepare_cases.geo_errors().items()},
        "lists": [geo_list(cells) for cells in prepare_cases.geo_lists()],
        "splits": [split(case) for case in prepare_cases.geo_splits()],
    }


def main() -> None:
    FIXTURES.mkdir(parents=True, exist_ok=True)
    GOLDEN.mkdir(parents=True, exist_ok=True)
    if "--prepare" in sys.argv:
        dump("prepare.json", prepare_golden())
        write_embedded()
        return
    if "--prepare-geo" in sys.argv:
        dump("prepare_geo.json", prepare_geo_golden())
        write_embedded()
        return
    if "--text" in sys.argv:
        dump("text.json", text_golden())
        write_embedded()
        return
    if "--season" in sys.argv:
        weekly = synthetic.weekly_3ch()
        dump("season_prior.json", season_golden(read_csv(FIXTURES / f"{weekly['name']}.csv", weekly)))
        write_embedded()
        return
    if "--group" in sys.argv:
        mixed = synthetic.weekly_mixed()
        dump("group_prior.json", group_golden(read_csv(FIXTURES / f"{mixed['name']}.csv", mixed)))
        write_embedded()
        return
    if "--next-move" in sys.argv:
        weekly = synthetic.weekly_3ch()
        mixed = synthetic.weekly_mixed()
        dump(
            "next_move.json",
            next_move_golden([read_csv(FIXTURES / f"{weekly['name']}.csv", weekly), read_csv(FIXTURES / f"{mixed['name']}.csv", mixed)]),
        )
        write_embedded()
        return
    if "--spans" in sys.argv:
        weekly = synthetic.weekly_3ch()
        mixed = synthetic.weekly_mixed()
        dump("spans.json", spans_golden([read_csv(FIXTURES / f"{weekly['name']}.csv", weekly), read_csv(FIXTURES / f"{mixed['name']}.csv", mixed)]))
        write_embedded()
        return
    if "--event" in sys.argv:
        dump("event.json", event_golden())
        write_event_fixture()
        write_embedded()
        return
    if "--period-curves" in sys.argv:
        weekly = synthetic.weekly_3ch()
        mixed = synthetic.weekly_mixed()
        dump("period_curves.json", period_curves_golden([read_csv(FIXTURES / f"{weekly['name']}.csv", weekly), read_csv(FIXTURES / f"{mixed['name']}.csv", mixed)]))
        write_embedded()
        return
    if "--controls" in sys.argv:
        dump("controls.json", controls_golden())
        write_embedded()
        return
    if "--daily" in sys.argv:
        dump("daily.json", daily_golden())
        write_embedded()
        return
    if "--history" in sys.argv:
        dump("history.json", {name: history_golden(name) for name in HISTORY_DATASETS})
        write_embedded()
        return
    if "--timed" in sys.argv:
        write_timed()
        return
    if "--geo" in sys.argv:
        write_geo("--posterior" in sys.argv)
        write_embedded()
        return
    write_channels("--posterior" in sys.argv)
    if "--channels" in sys.argv:
        write_embedded()
        return
    write_geo("--posterior" in sys.argv)
    datasets = []
    for make in DATASETS:
        dataset = make()
        datasets.append(read_csv(write_csv(dataset), dataset))
    weekly, low, short, daily, _timed_only = datasets
    modelled = [weekly, low, short]

    dump("transforms.json", transforms_golden(weekly))
    dump("logp_grad.json", {d["name"]: logp_golden(d) for d in modelled})
    dump("season_prior.json", season_golden(weekly))
    mixed = synthetic.weekly_mixed()
    dump("group_prior.json", group_golden(read_csv(FIXTURES / f"{mixed['name']}.csv", mixed)))
    dump("quick.json", {d["name"]: quick_golden(d) for d in modelled})
    dump("decompose.json", decompose_golden(weekly))
    channel_datasets = [read_csv(FIXTURES / f"{make.__name__}.csv", make()) for make in CHANNEL_DATASETS]
    dump("results.json", results_golden([weekly, *channel_datasets]))
    dump("reallocation.json", reallocation_golden([weekly, channel_datasets[0]]))
    dump("forecast.json", forecast_golden([weekly, channel_datasets[0]]))
    dump("spans.json", spans_golden([weekly, channel_datasets[0]]))
    dump("period_curves.json", period_curves_golden([weekly, channel_datasets[0]]))
    dump("history.json", {name: history_golden(name) for name in HISTORY_DATASETS})
    dump("daily.json", daily_golden())
    dump("event.json", event_golden())
    write_event_fixture()
    dump("controls.json", controls_golden())
    dump("fit.json", fit_golden([weekly, channel_datasets[0]]))
    dump("next_move.json", next_move_golden([weekly, channel_datasets[0]]))
    dump("diagnostics.json", diagnostics_golden())
    dump("random.json", random_golden())
    dump("sampler.json", sampler_golden())

    if "--posterior" in sys.argv:
        golden = {}
        thinned = {}
        for dataset in modelled:
            golden[dataset["name"]], thinned[dataset["name"]] = posterior_golden(dataset)
        dump("posterior.json", golden)
    else:
        path = GOLDEN / "reliability.json"
        kept = json.loads(path.read_text()) if path.exists() else {}
        thinned = {k: np.array(v["effect_draws"]) for k, v in kept.items() if "effect_draws" in v}
    rng = np.random.default_rng(RELIABILITY_SEED)
    for name in RELIABILITY_DRAWS:
        thinned[name] = reliability_draws(name, rng)
    dump("reliability.json", reliability_golden(modelled + channel_datasets, thinned))
    dump("peaks.json", peaks_golden())
    dump("layers.json", layers_golden([weekly, *channel_datasets], thinned))
    write_embedded()


if __name__ == "__main__":
    main()
