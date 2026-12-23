"""Helpers shared by the test modules of the reference."""

from __future__ import annotations

import datetime as dt
import json
import unittest

import numpy as np

import dataset_models
import geo_reference as geo
import make_fixtures
import model_reference as model

# The day of 1970-01-01, from which the package counts days, as datetime numbers it.
EPOCH = dt.date(1970, 1, 1).toordinal()


def golden(name: str):
    return json.loads((make_fixtures.GOLDEN / name).read_text())


def plain_model_data(dataset: dict) -> model.ModelData:
    """The model of a dataset's spend with the default prior of every baseline column and no
    groups, unlike dataset_models.model_data, which reads the dataset's config and description."""
    base, _ = dataset_models.base_design(dataset)
    return model.build_model_data(dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"])


def assert_density(test: unittest.TestCase, points: list[dict], data: model.ModelData) -> None:
    """The log density and gradient of a national or geo model at each of the `points` of a golden
    are what the reference computes (the conditions of logp_grad.json, COMMANDS.md "Goldens")."""
    for point in points:
        lp, grad = geo.logp_and_grad(np.array(point["theta"]), data)
        test.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
        np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)


def assert_quick_estimate(
    test: unittest.TestCase,
    entry: dict,
    data: model.ModelData,
    reference=model,
    theta_tolerance: float = 1e-3,
    logp_tolerance: float = 1e-6,
) -> None:
    """An entry of a golden of the quick estimate is what `reference`, the module of its model, finds
    on `data`; the mode, when the entry has one, within the tolerances (COMMANDS.md "Goldens")."""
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


def assert_same(test: unittest.TestCase, got, want, at: str) -> None:
    """Two JSON values of one shape: numbers within 1e-11 relative or 1e-9, the rest equal."""
    if isinstance(want, dict):
        test.assertEqual(list(got), list(want), at)
        for key, value in want.items():
            assert_same(test, got[key], value, f"{at} {key}")
    elif isinstance(want, list):
        test.assertEqual(len(got), len(want), at)
        for i, value in enumerate(want):
            assert_same(test, got[i], value, f"{at} {i}")
    elif isinstance(want, float):
        np.testing.assert_allclose(got, want, rtol=1e-11, atol=1e-9, err_msg=at)
    else:
        test.assertEqual(got, want, at)
