"""Tests of next_move.py, the candidates for predicting the narrowing of an interval, and of the
continuation of a trial it is measured against."""

import math
import unittest

import numpy as np

import model_reference as model
import next_move
import post_reference as post
import reliability_reference as reliability
import transform_reference as transform
import trials


def trial_model(kind: str = "no_season") -> tuple[dict, model.ModelData, dict]:
    trial = trials.trial(kind, "large", 0)
    t = trial["kpi"].size
    config = model.default_config(t, trial["periods_per_year"])
    base = np.column_stack([transform.knot_design(t, config["n_knots"]), transform.fourier_design(t, config["period"], config["fourier_order"])])
    return trial, model.build_model_data(trial["kpi"], trial["spend"], base, config["max_lag"]), config


class NextMove(unittest.TestCase):
    def test_a_trial_continues_from_its_truth(self):
        trial = trials.trial("seasonal_spend", "large", 1)
        medians, factor = trial["process"]["medians"], trial["process"]["factor"]
        for c in range(3):
            shape = transform.hill(transform.adstock(trial["spend"][:, c] / medians[c], trials._TRIAL_ALPHA[c], model.MAX_LAG), trials._TRIAL_EC[c])
            np.testing.assert_allclose(factor[c] * shape, trial["contribution"][:, c], rtol=1e-12)
        plan = np.tile(trial["spend"][-52:].mean(axis=0), (13, 1))
        kpi = trials.continue_trial("seasonal_spend", "large", 1, plan, noise_seed=3)
        self.assertEqual(kpi.shape, (13,))
        np.testing.assert_array_equal(kpi, trials.continue_trial("seasonal_spend", "large", 1, plan, noise_seed=3))
        # Without spend the KPI falls back toward the baseline as the carryover wears off.
        paused = trials.continue_trial("seasonal_spend", "large", 1, np.zeros((13, 3)), noise_seed=3)
        self.assertLess(paused.sum(), kpi.sum())

    def test_log_width_weighs_its_values(self):
        rng = np.random.default_rng(1)
        values = rng.lognormal(0.0, 0.5, 4000)
        self.assertAlmostEqual(next_move.log_width(values), next_move.log_width(values, np.ones(4000)), places=12)
        self.assertAlmostEqual(next_move.log_width(values), 2 * 1.645 * 0.5, delta=0.05)
        # Weight on the middle half narrows it.
        middle = (values > np.quantile(values, 0.25)) & (values < np.quantile(values, 0.75))
        self.assertLess(next_move.log_width(values, middle + 1e-9), 0.5 * next_move.log_width(values))

    def test_plan_means_are_the_forecasts_expected_values(self):
        trial, data, config = trial_model()
        rng = np.random.default_rng(2)
        draws = model.quick_start(data) + rng.normal(0.0, 0.1, (5, data.n_params))
        plan = np.tile(trial["spend"][-52:].mean(axis=0), (13, 1))
        future_base, _ = post.future_base_design(data.n_times, config, 13, [], [])
        means, sds = next_move.plan_means(draws, data, future_base, plan)
        for s, theta in enumerate(draws):
            expected = post.forecast(theta[None, :], data, future_base, plan)["expected"]["mean"]
            np.testing.assert_allclose(means[s], expected, rtol=1e-12)
            self.assertAlmostEqual(sds[s], np.exp(theta[-1]) * data.y_std, places=9)

    def test_the_linear_updates_only_narrow(self):
        trial, data, config = trial_model()
        rng = np.random.default_rng(3)
        draws = model.quick_estimate(data)["theta"] + rng.normal(0.0, 0.05, (200, data.n_params))
        plan = np.tile(trial["spend"][-52:].mean(axis=0), (13, 1))
        plan[:, 0] = 0.0
        future_base, _ = post.future_base_design(data.n_times, config, 13, [], [])
        for method in (next_move.fisher_shrink(draws, data, future_base, plan, 5, seed=0), next_move.laplace_shrink(data, future_base, plan)):
            ratio = np.array(method["ratio"])
            self.assertTrue(np.all(ratio <= 1.0 + 1e-12) and np.all(ratio > 0.0))
        weighted = next_move.importance_shrink(draws, data, future_base, plan, 3, seed=0)
        self.assertEqual(len(weighted["ratio"]), 3)
        self.assertTrue(1.0 <= weighted["ess"] <= 200.0)

    def test_the_weighted_quantile_is_read_between_midpoints(self):
        # Midpoints 0.125, 0.375, 0.625, 0.875 under equal weights.
        values = np.exp(np.array([3.0, 1.0, 4.0, 2.0]))
        self.assertAlmostEqual(post.weighted_log_width(values, np.ones(4)), 3.0, places=12)
        # Weight 0 on the extremes: midpoints 0, 0.25, 0.75, 1 over the logs 1, 2, 3, 4.
        self.assertAlmostEqual(post.weighted_log_width(values, np.array([1.0, 0.0, 0.0, 1.0])), 3.8 - 1.2, places=12)
        self.assertEqual(post.weighted_quantile([1.0, 2.0], [0.25, 0.75], 0.1), 1.0)
        self.assertEqual(post.weighted_quantile([1.0, 2.0], [0.25, 0.75], 0.9), 2.0)
        self.assertEqual(post.weighted_quantile([1.0, 2.0], [0.25, 0.75], 0.5), 1.5)

    def test_a_plan_of_no_periods_changes_nothing(self):
        trial, data, config = trial_model()
        rng = np.random.default_rng(4)
        draws = model.quick_estimate(data)["theta"] + rng.normal(0.0, 0.05, (50, data.n_params))
        future_base, _ = post.future_base_design(data.n_times, config, 0, [], [])
        got = post.next_move(draws, data, future_base, np.zeros((0, 3)), seed=1, replications=3)
        self.assertEqual(got["ratio"], [1.0, 1.0, 1.0])
        self.assertEqual(got["effective_draws"], 50.0)
        self.assertEqual(got["draws"], 50)

    def test_the_next_move_follows_its_seed_and_refuses_a_bad_plan(self):
        trial, data, config = trial_model()
        rng = np.random.default_rng(5)
        draws = model.quick_estimate(data)["theta"] + rng.normal(0.0, 0.05, (100, data.n_params))
        future_base, _ = post.future_base_design(data.n_times, config, 4, [], [])
        plan = np.tile(trial["spend"][-52:].mean(axis=0), (4, 1))
        a = post.next_move(draws, data, future_base, plan, seed=7, replications=5)
        self.assertEqual(a, post.next_move(draws, data, future_base, plan, seed=7, replications=5))
        self.assertNotEqual(a, post.next_move(draws, data, future_base, plan, seed=8, replications=5))
        self.assertTrue(1.0 <= a["effective_draws"] <= 100.0)
        with self.assertRaises(ValueError):
            post.next_move(draws, data, future_base, -plan, seed=7)
        with self.assertRaises(ValueError):
            post.next_move(draws[:0], data, future_base, plan, seed=7)
        with self.assertRaises(ValueError):
            post.next_move(draws, data, future_base, plan, seed=7, replications=0)

    def test_the_label_of_a_next_move(self):
        self.assertEqual(reliability.next_move_flags(800.0, 2000, 156, 13, 52.18), [])
        self.assertEqual(reliability.next_move_flags(799.9, 2000, 156, 13, 52.18), ["few_effective_draws"])
        self.assertEqual(reliability.next_move_flags(2000.0, 2000, 39, 13, 52.18), ["form_changes"])
        self.assertEqual(reliability.next_move_flags(2000.0, 2000, 38, 13, 52.18), [])
        self.assertEqual(reliability.next_move_flags(20.0, 2000, 156, 13, 52.18, full_funnel=True), [])
        self.assertEqual(reliability.next_move_flags(19.9, 2000, 156, 13, 52.18, full_funnel=True), ["few_effective_draws"])
        self.assertEqual(reliability.next_move_flags(math.nan, 2000, 39, 13, 52.18, several_geos=True), ["form_changes", "several_geos"])
        self.assertEqual(reliability.next_move_label("high", ["few_effective_draws"]), "medium")
        self.assertEqual(reliability.next_move_label("high", ["several_geos"]), "medium")
        self.assertEqual(reliability.next_move_label("medium", ["few_effective_draws", "form_changes"]), "low")
        self.assertEqual(reliability.next_move_label("low", []), "low")


if __name__ == "__main__":
    unittest.main()
