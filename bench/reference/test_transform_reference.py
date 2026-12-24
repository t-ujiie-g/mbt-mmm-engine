"""Checks of transform_reference.py."""

from __future__ import annotations

import unittest

import numpy as np

import model_reference as model
import post_reference as post
import synthetic
import transform_reference as transform
from reference_testing import golden, plain_model_data


class Transforms(unittest.TestCase):
    def test_adstock_of_a_constant_is_the_constant_after_max_lag(self):
        a = transform.adstock(np.full(30, 7.0), 0.6, model.MAX_LAG)
        np.testing.assert_allclose(a[model.MAX_LAG :], 7.0, rtol=1e-14)
        self.assertLess(a[0], 7.0)

    def test_a_series_of_one_decimal_is_constant(self):
        # The mean of 104 times 19.99 is not 19.99, which leaves a spread that is not 0.
        price = np.full(104, 19.99)
        self.assertGreater(price.std(), 0.0)
        self.assertEqual(transform.standardize(price).tolist(), [0.0] * 104)
        self.assertEqual(transform.standardize_like(np.array([17.99]), price).tolist(), [0.0])
        with self.assertRaises(ValueError):
            transform.scale_kpi(price)

    def test_media_too_far_apart_to_be_scaled_is_refused(self):
        with self.assertRaises(ValueError), np.errstate(over="ignore"):
            transform.scale_media(np.array([[1.0e300], [1.0e-10], [1.0e-10]]))

    def test_adstock_with_alpha_near_zero_is_the_input(self):
        x = np.arange(20, dtype=np.float64)
        np.testing.assert_allclose(transform.adstock(x, 1e-12, model.MAX_LAG), x, atol=1e-9)

    def test_adstock_derivative_matches_finite_differences(self):
        x = np.random.default_rng(1).lognormal(0.0, 1.0, 40)
        for alpha in (0.05, 0.4, 0.9):
            step = 1e-6
            numeric = (transform.adstock(x, alpha + step, model.MAX_LAG) - transform.adstock(x, alpha - step, model.MAX_LAG)) / (2 * step)
            np.testing.assert_allclose(transform.adstock_dalpha(x, alpha, model.MAX_LAG), numeric, rtol=1e-7, atol=1e-9)

    def test_knot_rows_sum_to_one(self):
        for n_knots in (1, 2, 4, 9):
            w = transform.knot_design(53, n_knots)
            np.testing.assert_allclose(w.sum(axis=1), 1.0, rtol=1e-14)
            self.assertEqual(w[0, 0], 1.0)
            self.assertAlmostEqual(w[-1, -1], 1.0, places=14)

    def test_scale_media_uses_the_median_of_non_zero_values(self):
        spend = np.array([[0.0, 4.0], [2.0, 0.0], [6.0, 8.0], [0.0, 0.0]])
        scaled, medians = transform.scale_media(spend)
        np.testing.assert_allclose(medians, [4.0, 6.0])
        np.testing.assert_allclose(scaled[2], [1.5, 8.0 / 6.0])

    def test_constrain_inverts_unconstrain(self):
        data = plain_model_data(synthetic.weekly_3ch())
        b = np.linspace(-0.2, 0.3, data.n_base)
        theta = model.unconstrain([2.0, 0.5, 1.1], [0.3, 0.8, 0.5], [0.5, 4.0, 9.0], b, 0.7, data)
        p = model.constrain(theta, data)
        np.testing.assert_allclose(p["roi"], [2.0, 0.5, 1.1])
        np.testing.assert_allclose(p["effect"], [2.0, 0.5, 1.1])
        np.testing.assert_allclose(p["alpha"], [0.3, 0.8, 0.5])
        np.testing.assert_allclose(p["ec"], [0.5, 4.0, 9.0])
        np.testing.assert_allclose(p["b"], b)
        np.testing.assert_allclose(p["sigma"], [0.7])
        np.testing.assert_allclose(p["slope"], 1.0)


class Weekdays(unittest.TestCase):
    """The weekday columns of a model of days, and models without channels (MODEL.md "Baseline",
    "Channels")."""

    def test_monday_is_the_reference_and_the_columns_follow_the_days(self):
        w = transform.weekday_design(14, 3)
        self.assertEqual(w.shape, (14, 6))
        day = (3 + np.arange(14)) % 7
        np.testing.assert_array_equal(w.sum(axis=1), (day != 0).astype(float))
        for j in range(1, 7):
            np.testing.assert_array_equal(w[:, j - 1], (day == j).astype(float))

    def test_no_columns_without_a_first_weekday_and_none_by_default(self):
        self.assertEqual(transform.weekday_design(10, transform.NO_WEEKDAY).shape, (10, 0))
        self.assertEqual(model.default_config(730, 365.25)["first_weekday"], transform.NO_WEEKDAY)
        self.assertEqual(transform.first_weekday({}), transform.NO_WEEKDAY)

    def test_a_first_weekday_out_of_range_is_refused(self):
        for bad in (-2, 7, 1.5, True, "1"):
            with self.assertRaises(ValueError):
                transform.first_weekday({"first_weekday": bad})
        with self.assertRaises(ValueError):
            transform.weekday_design(10, 7)

    def test_the_future_continues_the_days(self):
        config = {"n_knots": 2, "fourier_order": 1, "period": 365.25, "first_weekday": 5}
        future, _ = post.future_base_design(30, config, 9, [], [])
        np.testing.assert_array_equal(future[:, 4:], transform.weekday_design(39, 5)[30:])
        np.testing.assert_array_equal(future[:, 4:], transform.weekday_design(9, 5, 30))

    def test_a_model_without_channels_has_a_baseline_and_its_noise(self):
        g = golden("daily.json")
        d = g["dataset"]
        dataset = {"name": "x", "dates": d["dates"], "kpi": np.array(d["kpi"]), "spend": np.zeros((len(d["kpi"]), 0)), "controls": {}, "config": d["config"]}
        data = plain_model_data(dataset)
        self.assertEqual(data.n_channels, 0)
        self.assertEqual(data.n_params, data.n_base + 1)
        rng = np.random.default_rng(3)
        theta = rng.normal(0.0, 0.3, data.n_params)
        lp, grad = model.logp_and_grad(theta, data)
        numeric = np.empty_like(theta)
        for i in range(theta.size):
            up, down = theta.copy(), theta.copy()
            up[i] += 1e-6
            down[i] -= 1e-6
            numeric[i] = (model.logp_and_grad(up, data)[0] - model.logp_and_grad(down, data)[0]) / 2e-6
        np.testing.assert_allclose(grad, numeric, rtol=2e-6, atol=1e-6)
        baseline, contrib = post.decompose(theta, data)
        self.assertEqual(contrib.shape, (data.n_times, 0))
        found = post.results(np.array([theta, theta]), data, np.array([1.0]))
        self.assertEqual(np.shape(found["roi"]["q50"]), (0,))
        np.testing.assert_allclose(found["baseline_share"]["q50"], 1.0, rtol=1e-15)
        np.testing.assert_allclose(found["baseline"]["q50"], baseline, rtol=1e-12)

    def test_the_daily_golden(self):
        # As the other goldens are checked: the log density within 1e-11 of its value, since the
        # sums over the days may end in other last bits on another machine.
        g = golden("daily.json")
        for case in g["weekday_design"]:
            columns = transform.weekday_design(case["n_times"], case["first_weekday"], case["start"]).T
            self.assertEqual(columns.tolist(), case["columns"])
        d = g["dataset"]
        spend = np.array(d["spend"])[:, None]
        for name, channels in (("no_channels", spend[:, :0]), ("one_channel", spend)):
            entry = g["models"][name]
            dataset = {"name": name, "dates": d["dates"], "kpi": np.array(d["kpi"]), "spend": channels, "controls": {}, "config": d["config"]}
            data = plain_model_data(dataset)
            np.testing.assert_allclose(data.base.T, entry["base"], rtol=0, atol=1e-14)
            np.testing.assert_allclose(data.coef_sd, entry["coef_sd"], rtol=1e-15)
            self.assertEqual(entry["n_params"], data.n_params)
            for point in entry["points"]:
                lp, grad = model.logp_and_grad(np.array(point["theta"]), data)
                self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
                np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)
            f = entry["forecast"]
            base, _ = post.future_base_design(data.n_times, d["config"], len(f["future_base"]), [], [])
            np.testing.assert_allclose(base, f["future_base"], rtol=0, atol=1e-12)
            media = np.array(f["media"], dtype=np.float64).T.reshape(len(base), data.n_channels)
            got = post.forecast(np.array(f["draws"]), data, base, media, None, f["noise_seed"])
            for key in ("expected_total", "predicted_total", "uplift"):
                for stat in ("mean", "q05", "q50", "q95"):
                    self.assertAlmostEqual(got[key][stat], f[key][stat], delta=1e-10 * max(1.0, abs(f[key][stat])), msg=f"{name} {key} {stat}")


if __name__ == "__main__":
    unittest.main()
