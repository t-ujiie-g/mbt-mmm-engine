"""Measures the default prior of paid channels when the KPI is a count without a value per unit
(MODEL.md "Channels") at other sizes of data than prior_options.py did: many channels, and few
periods.

    python3 bench/reference/prior_sizes.py

Fits the model with PyMC on weekly_count at several shapes (channels x weeks), three true sizes
of the paid total and several seeds, once per prior option: the default (one LogNormal ROI prior
from the paid total), and a Beta(1, 9) and a flat Beta(1, 1) on the share of each channel. Writes
bench/results/prior_sizes.json with the statistics of prior_options.json, per shape. It measures
recovery, not time, so the fits run in parallel. `smoke` as an argument runs a few short fits
and writes nothing.

Needs pymc and arviz (requirements.txt).
"""

from __future__ import annotations

import json
import sys
import time
from multiprocessing import Pool
import model_reference as model
import prior_options as po
import synthetic

SHAPES = {
    "10ch_156w": {"n_channels": 10, "weeks": 156},
    "3ch_52w": {"n_channels": 3, "weeks": 52},
    "10ch_52w": {"n_channels": 10, "weeks": 52},
    "3ch_26w": {"n_channels": 3, "weeks": 26},
}
LEVELS = po.COUNT_LEVELS
OPTIONS = ("paid_total_roi", "beta_1_9", "beta_1_1")


def make_dataset(shape: str, level: str, seed: int) -> dict:
    return synthetic.weekly_count(seed, paid_total=LEVELS[level], **SHAPES[shape])


def run(task: tuple[str, str, str, int, dict]) -> dict:
    shape, level, option, seed, settings = task
    started = time.perf_counter()
    dataset = make_dataset(shape, level, seed)
    # Every channel of weekly_count is paid. The slice sums them in the order of the recorded
    # results, which a mask does not (it copies the columns): the last digits would differ.
    fitted = po.fit(dataset, po.make_specs("count_kpi_paid", option, dataset), settings, paid=slice(None))
    print(f"{shape} {level} {option} {seed}: {time.perf_counter() - started:.0f} s", file=sys.stderr, flush=True)
    return {
        "shape": shape,
        "level": level,
        "option": option,
        "dataset_seed": seed,
        **fitted,
    }


def main() -> None:
    smoke = sys.argv[1:] == ["smoke"]
    settings = po.SMOKE_SETTINGS if smoke else po.SETTINGS
    seeds = po.DATASET_SEEDS[:1] if smoke else po.DATASET_SEEDS
    levels = ["medium"] if smoke else list(LEVELS)
    tasks = [
        (shape, level, option, seed, settings)
        for shape in SHAPES
        for level in levels
        for option in OPTIONS
        for seed in seeds
    ]
    started = time.perf_counter()
    with Pool(po.WORKERS) as pool:
        fits = pool.map(run, tasks, chunksize=1)
    paid_total_roi = {"share_mean": model.PAID_SHARE_MEAN, "share_sd": model.PAID_SHARE_SD}
    out = {
        **po.header(settings, seeds, paid_total_roi=paid_total_roi, workers=po.WORKERS),
        "fits": len(fits),
        "wall_minutes": round((time.perf_counter() - started) / 60.0, 1),
        "dataset": "weekly_count",
        "true_size": {level: LEVELS[level] for level in levels},
        "options": list(OPTIONS),
        "shapes": {},
    }
    for shape, size in SHAPES.items():
        mine = [f for f in fits if f["shape"] == shape]
        example = make_dataset(shape, levels[0], seeds[0])
        channels = example["channels"]
        out["shapes"][shape] = {
            **size,
            "config": example["config"],
            "summarised_channels": channels,
            "summary": {
                level: {
                    option: po.summary([f for f in mine if f["level"] == level and f["option"] == option], channels)
                    for option in OPTIONS
                }
                for level in levels
            },
            "fits": mine,
        }
    if smoke:
        print(json.dumps({name: s["summary"] for name, s in out["shapes"].items()}, indent=1))
        return
    path = po.BENCH / "results" / "prior_sizes.json"
    path.write_text(json.dumps(out, indent=1) + "\n")
    print("wrote", path)


if __name__ == "__main__":
    main()
