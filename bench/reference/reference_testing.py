"""Helpers shared by the test modules of the reference."""

from __future__ import annotations

import json
import unittest

import numpy as np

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


def assert_quick_estimate(
    test: unittest.TestCase,
    entry: dict,
    data: model.ModelData,
    reference=model,
    theta_tolerance: float = 1e-3,
    logp_tolerance: float = 1e-6,
) -> None:
    """An entry of a golden of the quick estimate is what the reference finds on `data`; `reference`
    is the module of its model. The mode, when the entry has one, is compared within
    `logp_tolerance` and `theta_tolerance` (COMMANDS.md "Goldens")."""
    found = reference.quick_estimate(data)
    np.testing.assert_allclose(reference.quick_start(data), entry["start"], rtol=0, atol=1e-15)
    test.assertEqual(found["stop"], entry["stop"])
    if "theta" in entry:
        test.assertAlmostEqual(found["logp"], entry["logp"], delta=logp_tolerance)
        np.testing.assert_allclose(found["theta"], entry["theta"], rtol=0, atol=theta_tolerance)
    test.assertEqual(len(entry["path"]), 20)
    for step in entry["path"]:
        early = reference.quick_estimate(data, max_iterations=step["iterations"])
        test.assertEqual(early["stop"], "iterations")
        test.assertEqual(early["evaluations"], step["evaluations"])
        test.assertAlmostEqual(early["logp"], step["logp"], delta=1e-9 * abs(step["logp"]))
