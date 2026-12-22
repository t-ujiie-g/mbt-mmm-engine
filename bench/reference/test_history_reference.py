"""Checks of the media before the KPI in every module of the reference (MODEL.md "Media before the
KPI") and of the controls per capita (MODEL.md "Geography", "Scaling")."""

from __future__ import annotations

import json
import unittest

import numpy as np

import geo_post_reference as geo_post
import geo_reference as geo
import make_fixtures
import model_reference as model
import post_reference as post
import synthetic
import transform_reference as transform
from reference_testing import assert_quick_estimate, golden
from test_geo_reference import finite_differences

try:
    import pymc_model
except ImportError:
    pymc_model = None

NATIONAL = ("weekly_3ch", "weekly_mixed")
GEO = ("geo_small", "geo_skewed")


def build(dataset: dict) -> model.ModelData:
    return synthetic.geo_model_data(dataset) if "geos" in dataset else synthetic.model_data(dataset)


def before_the_kpi(dataset: dict, value: float) -> dict:
    """The dataset, cut or whole, with HISTORY_WEEKS periods of the reach or media `value` (frequency
    1 where it is above 0) in front of its first period of media."""
    n = make_fixtures.HISTORY_WEEKS
    axis = 1 if "geos" in dataset else 0

    def put(x, fill):
        shape = (n,) if x.ndim == 1 else (x.shape[0], n) if axis == 1 else (n, x.shape[1])
        return np.concatenate([np.full(shape, fill), x], axis=x.ndim - 1 if axis == 1 else 0)

    seen = 1.0 if value > 0.0 else 0.0
    out = {**dataset, "history": dataset.get("history", 0) + n}
    if axis == 1:
        frequency = [None if f is None else put(f, seen) for f in dataset["frequency"]]
        return {**out, "media": [put(x, value) for x in dataset["media"]], "frequency": frequency}
    media = dataset.get("media", dataset["spend"])
    frequency = put(dataset.get("frequency", np.zeros_like(media)), seen)
    return {**out, "media": put(media, value), "frequency": frequency}


def points(data: model.ModelData, n: int, seed: int) -> np.ndarray:
    rng = np.random.default_rng(seed)
    return geo.quick_start(data) + rng.normal(0.0, 0.3, (n, data.n_params))


def national(dataset: dict) -> tuple[np.ndarray, np.ndarray]:
    if "geos" not in dataset:
        return dataset["kpi"], dataset["spend"]
    return geo_post.national_series(dataset["kpi"]), np.column_stack([geo_post.national_series(x) for x in dataset["spend"]])


class History(unittest.TestCase):
    def test_adstock_with_a_history_is_the_end_of_that_of_the_whole_series(self):
        x = np.random.default_rng(1).uniform(0.0, 3.0, 20)
        for f in (transform.adstock, transform.adstock_dalpha):
            np.testing.assert_array_equal(f(x, 0.7, 4, 6), f(x, 0.7, 4)[6:])

    def test_the_median_takes_the_history_and_activity_must_be_in_the_periods(self):
        scaled, medians = transform.scale_media(np.array([[9.0], [0.0], [1.0], [2.0]]), 2)
        self.assertEqual(medians[0], 2.0)
        np.testing.assert_array_equal(scaled[:, 0], [4.5, 0.0, 0.5, 1.0])
        with self.assertRaises(ValueError):
            transform.scale_media(np.array([[9.0], [0.0], [0.0]]), 1)

    def test_gradient_matches_finite_differences(self):
        for name in (*NATIONAL, *GEO):
            data = build(make_fixtures.history_dataset(name))
            self.assertEqual(data.history, 8)
            for theta in points(data, 2, 17):
                _, grad = geo.logp_and_grad(theta, data)
                np.testing.assert_allclose(grad, finite_differences(theta, data), rtol=3e-7, atol=1e-8, err_msg=name)

    def test_zeros_before_the_kpi_are_no_history_bit_for_bit(self):
        for name in (*NATIONAL, *GEO):
            plain = {**make_fixtures.history_dataset(name), "history": 0}
            plain["media"] = [x[..., 10:] for x in plain["media"]] if name in GEO else plain["media"][10:]
            plain["frequency"] = [None if f is None else f[..., 10:] for f in plain["frequency"]] if name in GEO else plain["frequency"][10:]
            without, zeros = build(plain), build(before_the_kpi(plain, 0.0))
            self.assertEqual((without.history, zeros.history), (0, 8))
            draws = points(without, 3, 19)
            for theta in draws:
                a, b = geo.logp_and_grad(theta, without), geo.logp_and_grad(theta, zeros)
                self.assertEqual(a[0], b[0])
                np.testing.assert_array_equal(a[1], b[1])
            a, b = (post.results(draws, data, np.array([0.5, 1.0])) for data in (without, zeros))
            np.testing.assert_array_equal(a["contribution"]["mean"], b["contribution"]["mean"])
            np.testing.assert_array_equal(a["response_curves"]["mean"], b["response_curves"]["mean"])

    def test_media_more_than_max_lag_before_the_kpi_is_not_read(self):
        for name in (*NATIONAL, *GEO):
            dataset = make_fixtures.history_dataset(name)
            data, more = build(dataset), build(before_the_kpi(dataset, 1e6))
            np.testing.assert_array_equal(data.media, more.media)
            np.testing.assert_array_equal(data.media_median, more.media_median)

    def test_the_shape_is_the_end_of_that_of_the_longer_series(self):
        dataset = make_fixtures.history_dataset("weekly_mixed")
        data = build(dataset)
        theta = points(data, 1, 23)[0]
        p = model.constrain(theta, data)
        _, contributions = post.decompose(theta, data)
        for c in range(data.n_channels):
            x = dataset["media"][:, c] / data.media_median[c]
            if data.is_rf[c]:
                h = transform.adstock(x * transform.frequency_hill(dataset["frequency"][:, c], p["ec"][c], p["slope"][c]), p["alpha"][c], data.max_lag)
            else:
                h = transform.hill(transform.adstock(x, p["alpha"][c], data.max_lag), p["ec"][c])
            total = p["effect"][c] * data.effect_scale[c]
            np.testing.assert_allclose(contributions[:, c], total * h[10:] / h[10:].sum(), rtol=1e-12)

    def test_a_channel_active_only_before_the_kpi_is_refused(self):
        for name in ("weekly_3ch", "geo_small"):
            dataset = make_fixtures.history_dataset(name)
            if name in GEO:
                dataset["media"][0] = np.where(np.arange(dataset["media"][0].shape[1]) < 10, 1.0, 0.0) * np.ones((5, 1))
            else:
                dataset["media"] = np.where(np.arange(len(dataset["media"])) < 10, 1.0, 0.0)[:, None] * np.ones(3)
            with self.assertRaises(ValueError):
                build(dataset)

    def test_the_media_must_be_as_long_as_the_kpi_and_its_history(self):
        for name in ("weekly_3ch", "geo_small"):
            for history in (0, 5, 11, -1):
                with self.assertRaises(ValueError):
                    build({**make_fixtures.history_dataset(name), "history": history})

    @unittest.skipIf(pymc_model is None, "pymc is not installed")
    def test_logp_and_gradient_match_pymc(self):
        for name in (*NATIONAL, *GEO):
            data = build(make_fixtures.history_dataset(name))
            pm_model = pymc_model.build_geo(data) if name in GEO else pymc_model.build(data)
            for theta in points(data, 3, 29):
                lp, grad = geo.logp_and_grad(theta, data)
                lp_pymc, grad_pymc = pymc_model.logp_and_grad(pm_model, theta, data)
                self.assertAlmostEqual(lp, lp_pymc, delta=1e-9 * max(1.0, abs(lp_pymc)))
                np.testing.assert_allclose(grad, grad_pymc, rtol=1e-8, atol=1e-8)


class Results(unittest.TestCase):
    def test_curves_scale_the_history_with_the_periods(self):
        for name in (*NATIONAL, *GEO):
            data = build(make_fixtures.history_dataset(name))
            theta = points(data, 1, 31)[0]
            total = post.decompose(theta, data)[1].sum(axis=0)
            for c in range(data.n_channels):
                zero, one = post.response_curve(theta, data, c, np.array([0.0, 1.0]))
                self.assertEqual(zero, 0.0)
                self.assertAlmostEqual(one, total[c], delta=1e-11 * total[c])
                if data.spend_total[c] > 0.0:
                    lo, hi = post.response_curve(theta, data, c, np.array([1.0 - 1e-5, 1.0 + 1e-5]))
                    slope = (hi - lo) / 2e-5 * data.kpi_value / data.spend_total[c]
                    self.assertAlmostEqual(post.marginal_roi(theta, data, c), slope, delta=1e-7 * slope)

    def test_a_reallocation_that_moves_nothing_gives_the_present(self):
        for name in ("weekly_3ch", "geo_small"):
            data = build(make_fixtures.history_dataset(name))
            draws = points(data, 2, 37)
            ones = np.ones(data.n_channels)
            got = post.reallocate(draws, data, None, ones, ones)
            np.testing.assert_allclose(got["contribution_after"]["mean"], got["contribution_before"]["mean"], rtol=1e-11)
            total = np.mean([post.decompose(theta, data)[1].sum(axis=0) for theta in draws], axis=0)
            np.testing.assert_allclose(got["contribution_before"]["mean"], total, rtol=1e-11)

    def test_the_activity_of_a_span_leaves_out_the_history(self):
        for name in (*NATIONAL, *GEO):
            dataset = make_fixtures.history_dataset(name)
            data = build(dataset)
            draws = points(data, 1, 41)
            kpi, spend = national(dataset)
            whole = post.spans(draws, data, kpi, spend, [(0, data.n_times)])[0]
            curves = post.period_curves(draws, data, spend, range(data.n_times), (0.0, 1.0))
            carried = 0
            for c in range(data.n_channels):
                self.assertLessEqual(whole["activity"]["mean"][c], whole["contribution"]["mean"][c] * (1.0 + 1e-12))
                carried += whole["activity"]["mean"][c] < whole["contribution"]["mean"][c] * (1.0 - 1e-6)
            self.assertGreater(carried, 0)
            for curve in curves:
                activity = whole["activity"]["mean"][curve["channel"]]
                self.assertEqual(curve["curve"]["mean"][0], 0.0)
                self.assertAlmostEqual(curve["curve"]["mean"][1], activity, delta=1e-10 * activity)


class PerCapita(unittest.TestCase):
    def test_a_control_per_capita_is_the_control_divided_by_hand(self):
        dataset = {**synthetic.geo_small(), "per_capita": [True, False]}
        first, *rest = dataset["controls"]
        divided = {first: dataset["controls"][first] / dataset["population"][:, None], **{k: dataset["controls"][k] for k in rest}}
        asked, by_hand = build(dataset), build({**dataset, "per_capita": None, "controls": divided})
        plain = build({**dataset, "per_capita": None})
        theta = points(plain, 1, 43)[0]
        got, want = geo.logp_and_grad(theta, asked), geo.logp_and_grad(theta, by_hand)
        self.assertEqual(got[0], want[0])
        np.testing.assert_array_equal(got[1], want[1])
        self.assertNotEqual(got[0], geo.logp_and_grad(theta, plain)[0])

    def test_a_national_control_cannot_be_per_capita(self):
        with self.assertRaisesRegex(ValueError, "national"):
            build({**synthetic.geo_small(), "per_capita": [False, True]})
        with self.assertRaises(ValueError):
            build({**synthetic.geo_small(), "per_capita": [True]})


class Golden(unittest.TestCase):
    def test_history_json_is_what_the_reference_makes(self):
        kept = golden("history.json")
        self.assertEqual(list(kept), list(make_fixtures.HISTORY_DATASETS))
        for name, want in kept.items():
            got = json.loads(json.dumps(make_fixtures.history_golden(name), default=np.ndarray.tolist))
            self.assertEqual(list(got), list(want))
            del got["quick"]
            quick = want.pop("quick")
            self.assert_same(got, want, name)
            data = build(make_fixtures.history_dataset(name))
            if name in GEO:
                assert_quick_estimate(self, quick, data, geo, theta_tolerance=1e-2, logp_tolerance=1e-5)
            else:
                assert_quick_estimate(self, quick, data)

    def assert_same(self, got, want, at: str) -> None:
        """Two JSON values of one shape: numbers within 1e-11 relative or 1e-9, the rest equal."""
        if isinstance(want, dict):
            self.assertEqual(list(got), list(want), at)
            for key, value in want.items():
                self.assert_same(got[key], value, f"{at} {key}")
        elif isinstance(want, list):
            self.assertEqual(len(got), len(want), at)
            for i, value in enumerate(want):
                self.assert_same(got[i], value, f"{at} {i}")
        elif isinstance(want, float):
            np.testing.assert_allclose(got, want, rtol=1e-11, atol=1e-9, err_msg=at)
        else:
            self.assertEqual(got, want, at)


if __name__ == "__main__":
    unittest.main()
