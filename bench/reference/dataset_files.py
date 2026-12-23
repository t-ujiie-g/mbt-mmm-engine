"""The files of the synthetic datasets in bench/fixtures/synthetic/: which column holds which series
of a channel, writing a generator's dataset and reading it back, and a read dataset as JSON."""

from __future__ import annotations

import csv
import json
from pathlib import Path

import numpy as np

import synthetic
import synthetic_geo

BENCH = Path(__file__).resolve().parent.parent
FIXTURES = BENCH / "fixtures" / "synthetic"
# The datasets of spend.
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
# channels is a file beside the CSV (description_file()).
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
GEO_DATASETS = (synthetic_geo.geo_small, synthetic_geo.geo_skewed)
# Geo datasets that are only timed. No golden holds them: the description of their channels is a
# file beside their CSVs (description_file()).
TIMED_GEO_DATASETS = (synthetic_geo.geo_47,)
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


def csv_file(name: str) -> Path:
    return FIXTURES / f"{name}.csv"


def write_csv(dataset: dict) -> None:
    series = channel_series(dataset)
    names = ["date", "kpi", *(column for column, _, _ in series), *dataset["controls"]]
    with csv_file(dataset["name"]).open("w", newline="") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(names)
        for i, date in enumerate(dataset["dates"]):
            row = [date, f"{dataset['kpi'][i]:.2f}"]
            row += [SERIES_FORMAT[kind].format(dataset[kind][i, c]) for _, kind, c in series]
            row += [f"{int(v[i])}" for v in dataset["controls"].values()]
            writer.writerow(row)


def read_csv(dataset: dict) -> dict:
    """The dataset as the engine will see it: every number parsed back from its file."""
    with csv_file(dataset["name"]).open() as f:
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


def description_file(name: str) -> Path:
    """What describes the channels of a dataset that is only timed."""
    return FIXTURES / f"{name}.json"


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
    write_csv(dataset)
    read = read_csv(dataset)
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
