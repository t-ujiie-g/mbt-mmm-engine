"""Tests of next_move.py, the candidates for predicting the narrowing of an interval, and of the
continuation of a trial it is measured against."""

import unittest

import numpy as np

import mmm_reference as ref
import next_move
import synthetic


def trial_model(kind: str = "no_season") -> tuple[dict, ref.ModelData, dict]:
    trial = synthetic.trial(kind, "large", 0)
    t = trial["kpi"].size
    config = ref.default_config(t, trial["periods_per_year"])
    base = np.column_stack([ref.knot_design(t, config["n_knots"]), ref.fourier_design(t, config["period"], config["fourier_order"])])
    return trial, ref.build_model_data(trial["kpi"], trial["spend"], base, config["max_lag"]), config


class NextMove(unittest.TestCase):
    def test_a_trial_continues_from_its_truth(self):
        trial = synthetic.trial("seasonal_spend", "large", 1)
        medians, factor = trial["process"]["medians"], trial["process"]["factor"]
        for c in range(3):
            shape = ref.hill(ref.adstock(trial["spend"][:, c] / medians[c], synthetic._TRIAL_ALPHA[c]), synthetic._TRIAL_EC[c])
            np.testing.assert_allclose(factor[c] * shape, trial["contribution"][:, c], rtol=1e-12)
        plan = np.tile(trial["spend"][-52:].mean(axis=0), (13, 1))
        kpi = synthetic.continue_trial("seasonal_spend", "large", 1, plan, noise_seed=3)
        self.assertEqual(kpi.shape, (13,))
        np.testing.assert_array_equal(kpi, synthetic.continue_trial("seasonal_spend", "large", 1, plan, noise_seed=3))
        # Without spend the KPI falls back toward the baseline as the carryover wears off.
        paused = synthetic.continue_trial("seasonal_spend", "large", 1, np.zeros((13, 3)), noise_seed=3)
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
        draws = ref.quick_start(data) + rng.normal(0.0, 0.1, (5, data.n_params))
        plan = np.tile(trial["spend"][-52:].mean(axis=0), (13, 1))
        future_base, _ = ref.future_base_design(data.n_times, config, 13, [], [])
        means, sds = next_move.plan_means(draws, data, future_base, plan)
        for s, theta in enumerate(draws):
            expected = ref.forecast(theta[None, :], data, future_base, plan)["expected"]["mean"]
            np.testing.assert_allclose(means[s], expected, rtol=1e-12)
            self.assertAlmostEqual(sds[s], np.exp(theta[-1]) * data.y_std, places=9)

    def test_the_linear_updates_only_narrow(self):
        trial, data, config = trial_model()
        rng = np.random.default_rng(3)
        draws = ref.quick_estimate(data)["theta"] + rng.normal(0.0, 0.05, (200, data.n_params))
        plan = np.tile(trial["spend"][-52:].mean(axis=0), (13, 1))
        plan[:, 0] = 0.0
        future_base, _ = ref.future_base_design(data.n_times, config, 13, [], [])
        for method in (next_move.fisher_shrink(draws, data, future_base, plan, 5, seed=0), next_move.laplace_shrink(data, future_base, plan)):
            ratio = np.array(method["ratio"])
            self.assertTrue(np.all(ratio <= 1.0 + 1e-12) and np.all(ratio > 0.0))
        weighted = next_move.importance_shrink(draws, data, future_base, plan, 3, seed=0)
        self.assertEqual(len(weighted["ratio"]), 3)
        self.assertTrue(1.0 <= weighted["ess"] <= 200.0)

    def test_the_weighted_quantile_is_read_between_midpoints(self):
        # Midpoints 0.125, 0.375, 0.625, 0.875 under equal weights.
        values = np.exp(np.array([3.0, 1.0, 4.0, 2.0]))
        self.assertAlmostEqual(ref.weighted_log_width(values, np.ones(4)), 3.0, places=12)
        # Weight 0 on the extremes: midpoints 0, 0.25, 0.75, 1 over the logs 1, 2, 3, 4.
        self.assertAlmostEqual(ref.weighted_log_width(values, np.array([1.0, 0.0, 0.0, 1.0])), 3.8 - 1.2, places=12)
        self.assertEqual(ref.weighted_quantile([1.0, 2.0], [0.25, 0.75], 0.1), 1.0)
        self.assertEqual(ref.weighted_quantile([1.0, 2.0], [0.25, 0.75], 0.9), 2.0)
        self.assertEqual(ref.weighted_quantile([1.0, 2.0], [0.25, 0.75], 0.5), 1.5)

    def test_a_plan_of_no_periods_changes_nothing(self):
        trial, data, config = trial_model()
        rng = np.random.default_rng(4)
        draws = ref.quick_estimate(data)["theta"] + rng.normal(0.0, 0.05, (50, data.n_params))
        future_base, _ = ref.future_base_design(data.n_times, config, 0, [], [])
        got = ref.next_move(draws, data, future_base, np.zeros((0, 3)), seed=1, replications=3)
        self.assertEqual(got["ratio"], [1.0, 1.0, 1.0])
        self.assertEqual(got["effective_draws"], 50.0)
        self.assertEqual(got["draws"], 50)

    def test_the_next_move_follows_its_seed_and_refuses_a_bad_plan(self):
        trial, data, config = trial_model()
        rng = np.random.default_rng(5)
        draws = ref.quick_estimate(data)["theta"] + rng.normal(0.0, 0.05, (100, data.n_params))
        future_base, _ = ref.future_base_design(data.n_times, config, 4, [], [])
        plan = np.tile(trial["spend"][-52:].mean(axis=0), (4, 1))
        a = ref.next_move(draws, data, future_base, plan, seed=7, replications=5)
        self.assertEqual(a, ref.next_move(draws, data, future_base, plan, seed=7, replications=5))
        self.assertNotEqual(a, ref.next_move(draws, data, future_base, plan, seed=8, replications=5))
        self.assertTrue(1.0 <= a["effective_draws"] <= 100.0)
        with self.assertRaises(ValueError):
            ref.next_move(draws, data, future_base, -plan, seed=7)
        with self.assertRaises(ValueError):
            ref.next_move(draws[:0], data, future_base, plan, seed=7)
        with self.assertRaises(ValueError):
            ref.next_move(draws, data, future_base, plan, seed=7, replications=0)

    def test_the_label_of_a_next_move(self):
        self.assertEqual(ref.next_move_flags(800.0, 2000, 156, 13, 52.18), [])
        self.assertEqual(ref.next_move_flags(799.9, 2000, 156, 13, 52.18), ["few_effective_draws"])
        self.assertEqual(ref.next_move_flags(2000.0, 2000, 39, 13, 52.18), ["form_changes"])
        self.assertEqual(ref.next_move_flags(2000.0, 2000, 38, 13, 52.18), [])
        self.assertEqual(ref.next_move_label("high", ["few_effective_draws"]), "medium")
        self.assertEqual(ref.next_move_label("medium", ["few_effective_draws", "form_changes"]), "low")
        self.assertEqual(ref.next_move_label("low", []), "low")


if __name__ == "__main__":
    unittest.main()
