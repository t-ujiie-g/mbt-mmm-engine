"""What is made of a dataset of synthetic.py, synthetic_geo.py or trials.py: its model, the names of
the model's coordinates, the dataset cut in time, and a plan of the country."""

from __future__ import annotations

import numpy as np

import geo_post_reference as geo_post
import geo_reference as geo
import model_reference as model
import transform_reference as transform


def model_data(dataset: dict, specs: list[dict] | None = None) -> model.ModelData:
    """The model of a dataset; `specs` replaces the dataset's own description of its channels.
    Its `group` (-1 for none) and its config's `group_rho` give the prior of the groups of media, its
    `history` the periods of media before the KPI, its `recorded` which periods have a KPI."""
    base, _ = base_design(dataset)
    more = {
        "coef_sd": model.coef_sd(dataset["config"], base.shape[1]),
        "group": dataset.get("group"),
        "group_rho": dataset["config"].get("group_rho", model.GROUP_RHO),
        "history": dataset.get("history", 0),
        "recorded": dataset.get("recorded"),
    }
    if "specs" not in dataset:
        return model.build_model_data(dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"], media=dataset.get("media"), **more)
    return model.build_model_data(
        dataset["kpi"],
        dataset["spend"],
        base,
        dataset["config"]["max_lag"],
        dataset["specs"] if specs is None else specs,
        dataset["media"],
        dataset["frequency"],
        dataset["kpi_value"],
        **more,
    )


def geo_shared_design(dataset: dict) -> np.ndarray:
    """The shared baseline columns of a geo dataset: base_design() without the controls."""
    return base_design({**dataset, "controls": {}})[0]


def geo_model_data(dataset: dict, specs: list[dict] | None = None, sigma_per_geo: bool = False) -> model.ModelData:
    """The geo model of a geo dataset (geo_reference.build_geo_data), with its config's baseline
    and prior widths; `specs` replaces the dataset's description of its channels, its `history` the
    periods of its media before the KPI and `per_capita` which controls are per capita."""
    base = geo_shared_design(dataset)
    return geo.build_geo_data(
        dataset["kpi"],
        dataset["population"],
        dataset["spend"],
        base,
        list(dataset["controls"].values()),
        dataset["config"]["max_lag"],
        dataset["specs"] if specs is None else specs,
        dataset["media"],
        dataset["frequency"],
        dataset["kpi_value"],
        model.coef_sd(dataset["config"], base.shape[1] + len(dataset["controls"])),
        dataset.get("group"),
        dataset["config"].get("group_rho", model.GROUP_RHO),
        sigma_per_geo,
        dataset.get("history", 0),
        dataset.get("per_capita"),
        dataset.get("recorded"),
    )


def model_of(dataset: dict) -> model.ModelData:
    """The model of a national or geo dataset."""
    return geo_model_data(dataset) if "geos" in dataset else model_data(dataset)


def base_design(dataset: dict) -> tuple[np.ndarray, list[str]]:
    """Knot, seasonality, weekday and control columns of a dataset, in that order, with their names."""
    cfg = dataset["config"]
    t = len(dataset["dates"])
    knots = transform.knot_design(t, cfg["n_knots"])
    fourier = transform.fourier_design(t, cfg["period"], cfg["fourier_order"])
    weekdays = transform.weekday_design(t, transform.first_weekday(cfg))
    controls = [transform.standardize(v) for v in dataset["controls"].values()]
    names = [f"knot_{i}" for i in range(cfg["n_knots"])]
    for k in range(1, cfg["fourier_order"] + 1):
        names += [f"sin_{k}", f"cos_{k}"]
    names += [f"weekday_{j}" for j in range(1, weekdays.shape[1] + 1)]
    names += list(dataset["controls"])
    cols = [knots, fourier, weekdays] + [c[:, None] for c in controls]
    return np.column_stack(cols), names


def coordinate_names(data: model.ModelData, channels: list[str], base_columns: list[str]) -> list[str]:
    """A name for every coordinate of the unconstrained vector, in its order."""
    effect = [f"{'logit_share' if data.is_share[c] else 'log_roi'}[{name}]" for c, name in enumerate(channels)]
    alpha = [f"logit_alpha[{name}]" for name in channels]
    ec = [f"{'log_ec_excess' if data.is_rf[c] else 'ec_raw'}[{name}]" for c, name in enumerate(channels) if not data.is_linear[c]]
    slope = [f"log_slope[{name}]" for c, name in enumerate(channels) if data.is_rf[c]]
    return [*effect, *alpha, *ec, *slope, *(f"b[{name}]" for name in base_columns), "log_sigma"]


def geo_coordinate_names(dataset: dict, data: geo.GeoData) -> list[str]:
    """A name for every coordinate of a geo model's unconstrained vector, in its order."""
    channels, geos, controls = dataset["channels"], dataset["geos"], list(dataset["controls"])
    shared = base_design({**dataset, "controls": {}})[1]
    names = coordinate_names(data, channels, shared + controls)[:-1]
    names += [f"log_sigma[{g}]" for g in geos] if data.sigma_per_geo else ["log_sigma"]
    names += [f"log_eta[{c}]" for c in channels]
    names += [f"z[{g},{c}]" for g in geos for c in channels]
    names += [f"tau[{g}]" for i, g in enumerate(geos) if i != data.baseline_geo]
    names += [f"log_xi[{k}]" for k in controls]
    names += [f"dev[{g},{k}]" for g in geos for k in controls]
    return names


def with_history(dataset: dict, n: int) -> dict:
    """A national or geo dataset whose KPI, spend and controls start `n` periods later: its media of
    those periods come before the KPI (MODEL.md "Media before the KPI")."""
    out = {**dataset, "dates": dataset["dates"][n:], "history": n}
    out["controls"] = {k: np.asarray(v)[..., n:] for k, v in dataset["controls"].items()}
    if "geos" in dataset:
        return {**out, "kpi": dataset["kpi"][:, n:], "spend": [x[..., n:] for x in dataset["spend"]]}
    media = dataset.get("media", dataset["spend"])
    return {**out, "kpi": dataset["kpi"][n:], "spend": dataset["spend"][n:], "media": media, "frequency": dataset.get("frequency", np.zeros_like(media))}


def with_gaps(dataset: dict, runs: list[tuple[int, int]]) -> dict:
    """A national or geo dataset without the KPI of each of `runs` (first period, number of periods)
    (MODEL.md "Periods without a record")."""
    recorded = np.ones(len(dataset["dates"]), dtype=bool)
    for first, periods in runs:
        recorded[first : first + periods] = False
    return {**dataset, "recorded": recorded, "kpi": np.where(recorded, dataset["kpi"], np.nan)}


def head(dataset: dict, n: int) -> dict:
    """The dataset cut to its first n periods: every series along time, the rest as it is."""
    out = dict(dataset)
    out["dates"] = dataset["dates"][:n]
    out["kpi"] = np.asarray(dataset["kpi"])[:n]
    out["controls"] = {k: np.asarray(v)[:n] for k, v in dataset["controls"].items()}
    for key in ("spend", "media", "frequency", "recorded"):
        if key in dataset:
            out[key] = np.asarray(dataset[key])[:n]
    return out


def geo_head(dataset: dict, n: int) -> dict:
    """The geo dataset cut to its first n periods in every geo."""
    cut = lambda x: None if x is None else np.asarray(x)[..., :n]  # noqa: E731
    out = {**dataset, "dates": dataset["dates"][:n], "kpi": cut(dataset["kpi"])}
    out["controls"] = {k: cut(v) for k, v in dataset["controls"].items()}
    out.update({key: [cut(x) for x in dataset[key]] for key in ("spend", "media", "frequency")})
    return {**out, "recorded": cut(dataset.get("recorded"))}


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
