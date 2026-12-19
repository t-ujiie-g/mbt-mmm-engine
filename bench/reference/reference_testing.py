"""Helpers shared by the test modules of the reference."""

from __future__ import annotations

import json

import make_fixtures
import model_reference as model
import synthetic


def golden(name: str):
    return json.loads((make_fixtures.GOLDEN / name).read_text())


def read_fixture(dataset: dict) -> dict:
    """The dataset parsed back from its committed CSV, as the engine reads it."""
    return make_fixtures.read_csv(make_fixtures.FIXTURES / f"{dataset['name']}.csv", dataset)


def plain_model_data(dataset: dict) -> model.ModelData:
    """The model of a dataset's spend with the default prior of every baseline column and no
    groups, unlike synthetic.model_data, which reads the dataset's config and description."""
    base, _ = synthetic.base_design(dataset)
    return model.build_model_data(dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"])
