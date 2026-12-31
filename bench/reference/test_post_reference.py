"""Checks of post_reference.py."""

from __future__ import annotations

import json
import itertools
import math
import unittest

import numpy as np

import dataset_files
import dataset_models
import goldens_common
import make_fixtures
import model_reference as model
import post_reference as post
import reliability_reference as reliability
import synthetic
import trials
from reference_testing import golden, plain_model_data


class Results(unittest.TestCase):
    def test_summarize_is_numpys_mean_and_quantiles(self):
        values = np.random.default_rng(4).normal(size=(37, 3))
        got = post.summarize(values)
        np.testing.assert_array_equal(got["mean"], values.mean(axis=0))
        for name, q in zip(("q05", "q50", "q95"), post.SUMMARY_QUANTILES):
            np.testing.assert_array_equal(got[name], np.quantile(values, q, axis=0))

    def test_summarize_is_nan_where_a_draw_is(self):
        values = np.array([[1.0, 2.0], [np.nan, 3.0], [2.0, 4.0]])
        got = post.summarize(values)
        for stat in got.values():
            self.assertTrue(np.isnan(stat[0]))
            self.assertFalse(np.isnan(stat[1]))

    def test_marginal_roi_is_the_slope_of_the_response_curve(self):
        dataset = synthetic.weekly_mixed()
        data = dataset_models.model_data(dataset)
        theta = goldens_common.theta_near_start(np.random.default_rng(5), data)
        p = model.constrain(theta, data)
        h = 1e-5
        for c in range(data.n_channels):
            got = post.marginal_roi(theta, data, c)
            if data.spend_total[c] == 0.0:
                self.assertTrue(math.isnan(got))
                continue
            lo, hi = post.response_curve(theta, data, c, np.array([1.0 - h, 1.0 + h]))
            self.assertAlmostEqual(got, (hi - lo) / (2 * h) * data.kpi_value / data.spend_total[c], delta=1e-7 * got)
            if data.is_rf[c]:
                self.assertAlmostEqual(got, p["roi"][c], delta=1e-13 * got)
            else:
                self.assertLess(got, p["roi"][c])

    def test_results_follow_the_draws(self):
        dataset = synthetic.weekly_count()
        data = dataset_models.model_data(dataset)
        rng = np.random.default_rng(6)
        draws = np.array([goldens_common.theta_near_start(rng, data) for _ in range(5)])
        got = post.results(draws, data, np.array([0.0, 1.0]))
        totals = np.array([model.constrain(t, data)["effect"] * data.effect_scale for t in draws])
        np.testing.assert_allclose(got["contribution"]["mean"], totals.mean(axis=0), rtol=1e-14)
        np.testing.assert_allclose(got["response_curves"]["q50"][:, 1], np.median(totals, axis=0), rtol=1e-12)
        np.testing.assert_array_equal(got["response_curves"]["q95"][:, 0], 0.0)
        self.assertEqual(got["contributions"]["mean"].shape, (data.n_times, data.n_channels))
        shares = []
        for t, total in zip(draws, totals):
            baseline, contrib = post.decompose(t, data)
            np.testing.assert_allclose(contrib.sum(axis=0), total, rtol=1e-12)
            shares.append(baseline.sum() / (baseline.sum() + total.sum()))
        np.testing.assert_allclose(got["baseline_share"]["q50"], np.median(shares), rtol=1e-12)

    def test_baseline_share(self):
        self.assertEqual(post.baseline_share([3.0, 1.0], [1.0, 3.0]), 0.5)
        self.assertEqual(post.baseline_share([-1.0, 0.0], [2.0]), -1.0)
        self.assertEqual(post.baseline_share([2.0], []), 1.0)


class Reallocation(unittest.TestCase):
    def draws(self, make, n: int = 9) -> tuple[model.ModelData, np.ndarray]:
        data = dataset_models.model_data(make())
        rng = np.random.default_rng(12)
        return data, np.array([goldens_common.theta_near_start(rng, data) for _ in range(n)])

    def test_the_present_budget_does_no_worse_than_the_present_spend(self):
        data, draws = self.draws(synthetic.weekly_3ch)
        got = post.reallocate(draws, data)
        self.assertAlmostEqual(got["budget"], float(data.spend_total.sum()), delta=1e-9)
        self.assertGreaterEqual(got["uplift"]["mean"], 0.0)
        self.assertEqual(sum(got["steps_taken"]), post.REALLOCATION_STEPS)
        lower, upper = 1.0 - post.REALLOCATION_RANGE, 1.0 + post.REALLOCATION_RANGE
        self.assertTrue(np.all(got["spend_after"] >= lower * data.spend_total - 1e-9))
        self.assertTrue(np.all(got["spend_after"] <= upper * data.spend_total))

    def test_no_room_to_move_moves_nothing(self):
        data, draws = self.draws(synthetic.weekly_mixed)
        ones = np.ones(data.n_channels)
        got = post.reallocate(draws, data, lower=ones, upper=ones)
        np.testing.assert_allclose(got["spend_after"], data.spend_total, rtol=1e-12)
        self.assertAlmostEqual(got["uplift"]["mean"], 0.0, delta=1e-9)
        self.assertTrue(np.isnan(got["roi_after"]["mean"][3]))

    def test_the_bounds_follow_the_budget(self):
        # Meridian's bounds: (1 -+ range) x budget x present share.
        data, draws = self.draws(synthetic.weekly_3ch, 3)
        spend = data.spend_total
        for scale in [0.5, 1.5, 10.0]:
            got = post.reallocate(draws, data, budget=scale * spend.sum(), steps=50)
            self.assertAlmostEqual(got["budget"], scale * spend.sum(), delta=1e-9 * scale * spend.sum())
            self.assertTrue(np.all(got["spend_after"] >= 0.7 * scale * spend * (1 - 1e-12)))
            self.assertTrue(np.all(got["spend_after"] <= 1.3 * scale * spend * (1 + 1e-12)))
        zero = post.reallocate(draws, data, budget=0.0, steps=50)
        self.assertEqual(zero["budget"], 0.0)
        np.testing.assert_array_equal(zero["spend_after"], np.zeros(3))
        self.assertEqual(zero["steps_taken"], [0, 0, 0])

    def test_a_budget_the_bounds_leave_out_is_brought_to_the_nearer_end(self):
        data, draws = self.draws(synthetic.weekly_3ch, 3)
        spend = data.spend_total
        ones = np.ones(data.n_channels)
        above = post.reallocate(draws, data, budget=2 * spend.sum(), lower=1.2 * ones, upper=1.5 * ones, steps=50)
        self.assertAlmostEqual(above["budget"], 1.2 * 2 * spend.sum(), delta=1e-6)
        np.testing.assert_allclose(above["spend_after"], 1.2 * 2 * spend, rtol=1e-12)
        below = post.reallocate(draws, data, lower=0.2 * ones, upper=0.5 * ones, steps=50)
        self.assertAlmostEqual(below["budget"], 0.5 * spend.sum(), delta=1e-6)

    def test_the_steps_go_where_the_mean_curve_gains_most(self):
        # Against every split of 20 steps between two channels, the third held at its bound.
        data, draws = self.draws(synthetic.weekly_3ch, 4)
        spend = data.spend_total
        lower = np.array([0.5, 0.5, 1.0])
        upper = np.array([2.0, 2.0, 1.0])
        budget = float(0.5 * spend[0] + 0.5 * spend[1] + spend[2] + 0.6 * (spend[0] + spend[1]))
        got = post.reallocate(draws, data, budget, lower, upper, steps=20)
        step = 0.6 * (spend[0] + spend[1]) / 20

        def mean_total(k: int) -> float:
            m0 = (0.5 * spend[0] + k * step) / spend[0]
            m1 = (0.5 * spend[1] + (20 - k) * step) / spend[1]
            if m0 > 2.0 or m1 > 2.0:
                return -math.inf
            return float(
                np.mean([post.response_curve(t, data, 0, np.array([m0]))[0] + post.response_curve(t, data, 1, np.array([m1]))[0] for t in draws])
            )

        best = max(range(21), key=mean_total)
        self.assertEqual(got["steps_taken"][:2], [best, 20 - best])


class ReallocationOverPeriods(unittest.TestCase):
    """reallocate_periods() (MODEL.md "Budget reallocation", "Over a set of periods")."""

    def setUp(self):
        self.d = dataset_files.read_csv(synthetic.weekly_mixed())
        self.data = dataset_models.model_data(self.d)
        rng = np.random.default_rng(16)
        self.draws = np.array([goldens_common.theta_near_start(rng, self.data) for _ in range(3)])
        self.spend = np.asarray(self.d["spend"], dtype=np.float64)

    def over(self, periods, spend=None, **asked) -> dict:
        return post.reallocate_periods(self.draws, self.data, self.spend if spend is None else spend, periods, **asked)

    def test_every_period_without_history_is_the_whole_data(self):
        got, whole = self.over(range(self.data.n_times), steps=40), post.reallocate(self.draws, self.data, steps=40)
        self.assertEqual(got["steps_taken"], whole["steps_taken"])
        self.assertAlmostEqual(got["budget"], whole["budget"], delta=1e-9 * whole["budget"])
        np.testing.assert_allclose(got["uplift"]["mean"], whole["uplift"]["mean"], rtol=1e-9)
        paid = self.data.spend_total > 0.0
        np.testing.assert_array_equal(got["boundary"][paid], 1.0)
        self.assertTrue(np.isnan(got["boundary"][~paid]).all())

    def test_the_uplift_is_the_trial_of_the_new_amounts(self):
        periods = [60, 61, 62, 63, 90]
        got = self.over(periods, steps=40, budget=1.3 * self.spend[periods].sum())
        before = got["spend_before"]
        np.testing.assert_allclose(before, self.spend[periods].sum(axis=0), rtol=1e-12)
        multipliers = np.divide(got["spend_after"], before, out=np.ones_like(before), where=before > 0.0)
        trial = post.period_trial(self.draws, self.data, self.spend, periods, multipliers)
        for key in ("mean", "q05", "q50", "q95"):
            np.testing.assert_allclose(got["uplift"][key], trial["total"][key], rtol=1e-9)
        for c in trial["channels"]:
            self.assertEqual(got["boundary"][c["channel"]], c["boundary"])

    def test_a_channel_without_spend_in_the_set_brings_nothing_and_stays(self):
        spend = self.spend.copy()
        spend[20:24, 1] = 0.0
        got = self.over(range(20, 24), spend, steps=10)
        self.assertEqual((got["spend_before"][1], got["spend_after"][1], got["steps_taken"][1]), (0.0, 0.0, 0))
        self.assertEqual((got["contribution_before"]["mean"][1], got["contribution_after"]["mean"][1]), (0.0, 0.0))
        self.assertTrue(math.isnan(got["boundary"][1]) and math.isnan(got["roi_after"]["mean"][1]))
        # No channel with spend: nothing to give out.
        spend[20:24] = 0.0
        none = self.over(range(20, 24), spend, steps=10)
        self.assertEqual((none["budget"], none["uplift"]["mean"], none["steps_taken"]), (0.0, 0.0, [0] * self.data.n_channels))

    def test_the_split_is_the_best_of_every_split(self):
        periods, steps = [60, 61, 62, 63], 12
        moving = [i for i in range(self.data.n_channels) if self.spend[periods, i].sum() > 0.0]
        spent = self.spend[periods].sum(axis=0)
        lower, upper = np.full(len(spent), 0.5), np.full(len(spent), 1.6)
        got = self.over(periods, steps=steps, lower=lower, upper=upper)
        step = 0.5 * spent.sum() / steps
        curves = {
            i: [np.mean([post._period_draw(t, self.data, i, self.inside(periods), 1.0, [0.5 + k * step / spent[i]])[0][0] for t in self.draws]) if 0.5 * spent[i] + k * step <= 1.6 * spent[i] else -math.inf for k in range(steps + 1)]
            for i in moving
        }
        splits = [ks for ks in itertools.product(range(steps + 1), repeat=len(moving)) if sum(ks) == steps]
        best = max(splits, key=lambda ks: sum(curves[i][k] for i, k in zip(moving, ks)))
        self.assertEqual([got["steps_taken"][i] for i in moving], list(best))

    def inside(self, periods) -> np.ndarray:
        mask = np.zeros(self.data.n_times, dtype=bool)
        mask[periods] = True
        return mask

    def test_a_set_it_cannot_use_is_refused(self):
        for periods in ([], [-1], [self.data.n_times], [4, 5, 4]):
            with self.assertRaises(ValueError):
                self.over(periods, steps=1)
        with self.assertRaises(ValueError):
            self.over([4], steps=1, budget=-1.0)


class ReallocationRefusals(unittest.TestCase):
    def test_bounds_budget_and_steps_it_cannot_use_are_refused(self):
        data = dataset_models.model_data(synthetic.weekly_3ch())
        draws = np.array([goldens_common.theta_near_start(np.random.default_rng(15), data)])
        ones = np.ones(data.n_channels)
        bad = [
            {"lower": ones[:2]},
            {"lower": -0.1 * ones},
            {"lower": 1.2 * ones, "upper": ones},
            {"upper": np.full(data.n_channels, math.inf)},
            {"lower": np.full(data.n_channels, math.nan)},
            {"budget": math.nan},
            {"budget": math.inf},
            {"budget": -1.0},
            {"steps": 0},
            {"steps": post.MAX_REALLOCATION_STEPS + 1},
        ]
        for kwargs in bad:
            with self.subTest(**{k: str(v) for k, v in kwargs.items()}), self.assertRaises(ValueError):
                post.reallocate(draws, data, **kwargs)
        with self.assertRaises(ValueError):
            post.reallocate(draws[:0], data)
        post.reallocate(draws, data, lower=0.0 * ones, upper=ones, steps=1)


class Forecast(unittest.TestCase):
    def setUp(self):
        self.data = dataset_models.model_data(synthetic.weekly_3ch())
        rng = np.random.default_rng(13)
        self.draws = np.array([goldens_common.theta_near_start(rng, self.data) for _ in range(5)])

    def plan(self, horizon: int, scale: float = 1.0) -> tuple[np.ndarray, np.ndarray]:
        data = self.data
        base = np.zeros((horizon, data.n_base))
        media = data.media[-horizon:] * data.media_median * scale if scale else np.zeros((horizon, data.n_channels))
        return base, media

    def test_future_base_design_holds_the_trend_and_standardises_planned_controls(self):
        config = {"n_knots": 3, "fourier_order": 1, "period": 4.0, "max_lag": 0}
        controls = [np.array([1.0, 3.0, 1.0, 3.0]), np.array([5.0, 5.0, 5.0, 5.0])]
        base, assumed = post.future_base_design(4, config, 2, controls, [None, np.array([7.0, 5.0])])
        self.assertEqual(assumed, [0])
        np.testing.assert_array_equal(base[:, :3], [[0.0, 0.0, 1.0], [0.0, 0.0, 1.0]])
        np.testing.assert_allclose(base[:, 3:5], [[0.0, 1.0], [1.0, 0.0]], atol=1e-15)
        np.testing.assert_array_equal(base[:, 5:], 0.0)
        planned, _ = post.future_base_design(4, config, 1, controls, [np.array([4.0]), None])
        self.assertEqual(planned[0, 5], 2.0)
        with self.assertRaises(ValueError):
            post.future_base_design(4, config, 2, controls, [np.array([1.0]), None])
        with self.assertRaises(ValueError):
            post.future_base_design(4, config, -1, controls, [])
        with self.assertRaises(ValueError):
            post.future_base_design(4, config, 2, controls, [None, None, np.zeros(2)])
        short, assumed = post.future_base_design(4, config, 2, controls, [])
        self.assertEqual((short.shape, assumed), ((2, 7), [0, 1]))

    def test_expected_is_baseline_plus_contributions(self):
        base, media = self.plan(13)
        got = post.forecast(self.draws[:1], self.data, base, media)
        fit = got["baseline"]["mean"] + got["contributions"]["mean"].sum(axis=1)
        np.testing.assert_allclose(got["expected"]["mean"], fit, rtol=1e-12)
        self.assertAlmostEqual(got["uplift"]["mean"], got["channel_totals"]["mean"].sum(), delta=1e-9)
        self.assertNotIn("predicted", got)

    def test_without_planned_spend_the_carryover_ends_after_max_lag(self):
        base, media = self.plan(20, scale=0.0)
        got = post.forecast(self.draws[:1], self.data, base, media)
        contributions = got["contributions"]["mean"]
        np.testing.assert_array_equal(contributions[self.data.max_lag :], 0.0)
        self.assertTrue(np.all(np.diff(contributions, axis=0) <= 0.0))

    def test_the_noise_seed_fixes_the_predicted_kpi(self):
        base, media = self.plan(13)
        one = post.forecast(self.draws, self.data, base, media, noise_seed=1)
        again = post.forecast(self.draws, self.data, base, media, noise_seed=1)
        other = post.forecast(self.draws, self.data, base, media, noise_seed=2)
        self.assertEqual(one["predicted_total"]["mean"], again["predicted_total"]["mean"])
        self.assertNotEqual(one["predicted_total"]["mean"], other["predicted_total"]["mean"])

    def test_a_plan_it_cannot_use_is_refused(self):
        base, media = self.plan(13)
        bad = media.copy()
        bad[2, 0] = -1.0
        for plan_base, plan_media in ((base, media[:5]), (base, bad), (base[:, 1:], media)):
            with self.assertRaises(ValueError):
                post.forecast(self.draws[:1], self.data, plan_base, plan_media)


class Comparison(unittest.TestCase):
    def test_holdout_length_is_a_tenth_rounded_up(self):
        got = [post.holdout_length([True] * t) for t in (1, 9, 10, 11, 104, 130, 156)]
        self.assertEqual(got, [1, 1, 1, 2, 11, 13, 16])

    def test_mape_leaves_out_the_periods_with_no_kpi(self):
        got = post.fit_metrics(np.array([0.0, 2.0, 4.0, 0.0, 5.0]), np.array([1.0, 2.0, 3.0, 0.0, 6.0]))
        self.assertAlmostEqual(got["r2"], 1.0 - 3.0 / 20.8, delta=1e-15)
        self.assertAlmostEqual(got["mape"], 0.45 / 3.0, delta=1e-15)
        self.assertEqual(got["mape_excluded"], 2)
        self.assertAlmostEqual(got["wmape"], 3.0 / 11.0, delta=1e-15)

    def test_nan_where_there_is_nothing_to_divide_by(self):
        constant = post.fit_metrics(np.array([2.0, 2.0]), np.array([1.0, 3.0]))
        self.assertTrue(math.isnan(constant["r2"]))
        price = np.full(104, 19.99)
        self.assertTrue(math.isnan(post.fit_metrics(price, price + 1.0)["r2"]))
        zeros = post.fit_metrics(np.array([0.0, 0.0]), np.array([1.0, 0.0]))
        self.assertTrue(all(math.isnan(zeros[k]) for k in ("r2", "mape", "wmape")))
        with self.assertRaises(ValueError):
            post.fit_metrics(np.array([1.0, 2.0]), np.array([1.0]))

    def test_fitted_is_baseline_plus_contributions(self):
        data = dataset_models.model_data(synthetic.weekly_3ch())
        theta = goldens_common.theta_near_start(np.random.default_rng(14), data)
        baseline, contrib = post.decompose(theta, data)
        np.testing.assert_allclose(post.fitted(theta[None, :], data), baseline + contrib.sum(axis=1), rtol=1e-12)


class Spans(unittest.TestCase):
    """What a run says about spans of its periods (MODEL.md "Results over a span")."""

    def setUp(self):
        self.d = synthetic.weekly_3ch()
        self.data = plain_model_data(self.d)
        rng = np.random.default_rng(1)
        theta = model.quick_estimate(self.data)["theta"]
        self.draws = theta + rng.normal(0.0, 0.02, (5, self.data.n_params))

    def test_the_contributions_in_spans_that_cover_the_data_add_up_to_the_totals(self):
        t = self.data.n_times
        parts = post.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], [(0, 50), (50, 60), (110, t - 110)])
        totals = post.results(self.draws, self.data, np.array([1.0]))["contribution"]
        np.testing.assert_allclose(sum(np.array(p["contribution"]["mean"]) for p in parts), totals["mean"], rtol=1e-12)
        self.assertAlmostEqual(sum(p["kpi"] for p in parts), float(np.sum(self.d["kpi"])), delta=1e-6)

    def test_the_whole_data_as_one_span_gives_the_totals_and_the_rois(self):
        t = self.data.n_times
        (whole,) = post.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], [(0, t)])
        found = post.results(self.draws, self.data, np.array([1.0]))
        for key in ("mean", "q05", "q50", "q95"):
            np.testing.assert_allclose(whole["contribution"][key], found["contribution"][key], rtol=1e-12)
            np.testing.assert_allclose(whole["activity"][key], found["contribution"][key], rtol=1e-12)
            np.testing.assert_allclose(whole["roi"][key], found["roi"][key], rtol=1e-12)

    def test_a_span_whose_kpi_sums_to_zero_has_no_share(self):
        kpi = np.array(self.d["kpi"], dtype=np.float64)
        kpi[10:14] = [5.0, -5.0, 0.0, 0.0]
        (empty, next_one) = post.spans(self.draws, self.data, kpi, self.d["spend"], [(10, 4), (14, 4)])
        self.assertEqual(empty["kpi"], 0.0)
        self.assertTrue(np.isnan(empty["share"]["mean"]).all() and np.isfinite(empty["contribution"]["mean"]).all())
        self.assertTrue(np.isfinite(next_one["share"]["mean"]).all())

    def test_the_activity_of_a_span_carries_over_past_it(self):
        # A span's activity counts the carryover into the next periods; what falls in it counts
        # the carryover from before. A channel without spend in the span brought nothing by it,
        # though the carryover of its earlier spend falls in it.
        (span,) = post.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], [(60, 4)])
        within, activity = np.array(span["contribution"]["mean"]), np.array(span["activity"]["mean"])
        spent = np.asarray(self.d["spend"])[60:64].sum(axis=0) > 0
        np.testing.assert_array_equal(activity > 0, spent)
        self.assertTrue(np.all(within >= 0))
        self.assertFalse(np.allclose(within[spent], activity[spent]))

    def test_the_spans_golden(self):
        g = golden("spans.json")
        for make in (synthetic.weekly_3ch, synthetic.weekly_mixed):
            dataset = dataset_files.read_csv(make())
            entry = g[dataset["name"]]
            data = dataset_models.model_data(dataset)
            found = post.spans(np.array(entry["draws"]), data, dataset["kpi"], dataset["spend"], [(sp["first"], sp["periods"]) for sp in entry["spans"]])
            for got, want in zip(found, entry["spans"], strict=True):
                self.assertEqual((got["first"], got["periods"]), (want["first"], want["periods"]))
                self.assertAlmostEqual(got["kpi"], want["kpi"], delta=1e-9 * abs(want["kpi"]))
                np.testing.assert_allclose(got["spend"], want["spend"], rtol=1e-12)
                for key in ("baseline", "contribution", "activity", "roi", "share"):
                    for stat in ("mean", "q05", "q50", "q95"):
                        w = np.array(want[key][stat], dtype=np.float64)
                        np.testing.assert_allclose(np.array(got[key][stat], dtype=np.float64), w, rtol=1e-10, atol=1e-10, err_msg=f"{key} {stat}")

    def test_the_truth_of_a_trial_over_spans(self):
        trial = trials.trial("seasonal_flat", "large", 0)
        t = len(trial["kpi"])
        whole, quarter = trials.span_truth(trial, [(0, t), (13, 13)])
        for i, row in enumerate(whole["channels"]):
            self.assertAlmostEqual(row["roi"], trial["true"]["roi"][i], delta=1e-9)
            self.assertAlmostEqual(row["activity"], row["within"], delta=1e-6 * row["within"])
        spend = np.asarray(trial["spend"])[13:26].sum(axis=0)
        for i, row in enumerate(quarter["channels"]):
            self.assertAlmostEqual(row["spend"], spend[i], delta=1e-9)
            self.assertEqual(row["roi"] is None, spend[i] == 0.0)

    def test_no_roi_without_spend_and_spans_outside_the_data_refused(self):
        mixed = synthetic.weekly_mixed()
        data = dataset_models.model_data(mixed)
        theta = model.quick_start(data)
        (span,) = post.spans(np.array([theta, theta]), data, mixed["kpi"], mixed["spend"], [(10, 20)])
        spend = np.asarray(mixed["spend"])[10:30].sum(axis=0)
        for i, s in enumerate(spend):
            self.assertEqual(math.isnan(span["roi"]["q50"][i]), s == 0.0)
        for bad in ([(0, 0)], [(-1, 3)], [(self.data.n_times - 2, 3)]):
            with self.assertRaises(ValueError):
                post.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], bad)


class EventEvaluation(unittest.TestCase):
    """The evaluation of an event and its label (MODEL.md "Evaluation of an event", "Reliability labels")."""

    def test_the_pace_is_the_mean_of_the_days_before(self):
        x = np.arange(1.0, 101.0)
        self.assertEqual(post.event_pace(x, 60), float(np.mean(x[4:60])))
        self.assertEqual(post.event_pace(x, 10), float(np.mean(x[:10])))
        self.assertEqual(post.event_pace(x, 0), 0.0)

    def test_the_check_windows_are_the_latest_with_a_year_before_them_and_clear_of_declared_periods(self):
        n = 14
        self.assertEqual(post.check_windows(730, n, [], 365.25), [716, 702, 688, 674])
        # Too little history: only the windows with a year before them.
        self.assertEqual(post.check_windows(365 + 2 * n, n, [], 365.25), [365 + n, 365])
        self.assertEqual(post.check_windows(365 + n - 1, n, [], 365.25), [])
        # A declared period pushes the next window before it.
        self.assertEqual(post.check_windows(730, n, [(700, 7)], 365.25), [716, 686, 672, 658])
        self.assertEqual(post.check_windows(730, n, [(700, 7), (690, 3)], 365.25), [716, 676, 662, 648])
        # A declared period that begins before the data still keeps the windows clear of it.
        self.assertEqual(post.check_windows(730, n, [(-5, 720)], 365.25), [716])
        with self.assertRaises(ValueError):
            post.check_windows(730, 0, [], 365.25)

    def test_the_effect_of_an_event_is_the_forecast_against_what_happened(self):
        g = golden("daily.json")
        d, f = g["dataset"], g["models"]["one_channel"]["forecast"]
        dataset = {"name": "x", "dates": d["dates"], "kpi": np.array(d["kpi"]), "spend": np.array(d["spend"])[:, None], "controls": {}, "config": d["config"]}
        data = plain_model_data(dataset)
        base = np.array(f["future_base"])
        media = np.array(f["media"]).T
        draws = np.array(f["draws"])
        actual = np.linspace(1000.0, 1300.0, len(base))
        whole, head, tail = post.event_effect(draws, data, base, media, None, actual, [(0, len(base)), (0, 4), (4, len(base) - 4)], f["noise_seed"])
        forecast = post.forecast(draws, data, base, media, None, f["noise_seed"])
        for stat in ("mean", "q05", "q50", "q95"):
            self.assertAlmostEqual(float(whole["baseline"][stat]), float(forecast["predicted_total"][stat]), delta=1e-9)
        self.assertAlmostEqual(whole["actual"], float(actual.sum()), delta=1e-9)
        self.assertAlmostEqual(head["actual"] + tail["actual"], whole["actual"], delta=1e-9)
        # The uplift mirrors the baseline: q05 of A - B is A minus q95 of B.
        self.assertAlmostEqual(float(head["uplift"]["q05"]), head["actual"] - float(head["baseline"]["q95"]), delta=1e-9)
        self.assertAlmostEqual(float(head["uplift"]["q50"]), head["actual"] - float(head["baseline"]["q50"]), delta=1e-9)
        self.assertGreater(float(head["multiplier"]["q95"]), float(head["multiplier"]["q05"]))
        # The multiplier's quantiles are the actual over the baseline's, the other way round.
        for part in (whole, head, tail):
            m, b = part["multiplier"], part["baseline"]
            self.assertEqual([m["q05"], m["q50"], m["q95"]], [part["actual"] / float(b[q]) for q in ("q95", "q50", "q05")])
        # A baseline whose 5% point is not above 0 leaves the multiplier without a mean or an upper bound.
        negative = post.event_effect(draws, data, base - 1e6, media, None, actual, [(0, 2)], f["noise_seed"])[0]
        self.assertLessEqual(float(negative["baseline"]["q05"]), 0.0)
        self.assertTrue(math.isnan(negative["multiplier"]["mean"]))
        self.assertEqual(negative["multiplier"]["q95"], math.inf)
        for segments, kpi in (([(0, 0)], actual), ([(5, len(base))], actual), ([(-1, 2)], actual), ([(0, 2)], actual[:-1]), ([(0, 2)], np.where(np.arange(len(base)) == 3, np.nan, actual))):
            with self.assertRaises(ValueError):
                post.event_effect(draws, data, base, media, None, kpi, segments, f["noise_seed"])

    def test_event_multiplier(self):
        def multiplier(actual, b):
            b = np.array(b, dtype=np.float64)
            return post.event_multiplier(actual, b, {k: float(v) for k, v in post.summarize(b).items()})

        # Every draw above 0: the quantiles from the baseline's, the mean over the draws.
        b = np.linspace(50.0, 150.0, 101)
        self.assertEqual(multiplier(200.0, b), {"mean": float(np.mean(200.0 / b)), "q05": 200.0 / 145.0, "q50": 2.0, "q95": 200.0 / 55.0})
        # A negative actual KPI exchanges the ends.
        m = multiplier(-200.0, b)
        self.assertEqual([m["q05"], m["q50"], m["q95"]], [-200.0 / 55.0, -2.0, -200.0 / 145.0])
        self.assertEqual(multiplier(0.0, b), {"mean": 0.0, "q05": 0.0, "q50": 0.0, "q95": 0.0})
        # One draw of 101 not above 0: no mean, the quantiles as they are.
        some = np.concatenate([[-5.0], np.linspace(51.0, 150.0, 100)])
        m = multiplier(200.0, some)
        self.assertTrue(math.isnan(m["mean"]))
        self.assertEqual([m["q05"], m["q50"], m["q95"]], [200.0 / 145.0, 2.0, 200.0 / 55.0])
        # The 5% point not above 0, the median above: no upper bound.
        wide = np.linspace(-20.0, 180.0, 101)
        m = multiplier(200.0, wide)
        self.assertTrue(math.isnan(m["mean"]))
        self.assertEqual([m["q05"], m["q50"], m["q95"]], [200.0 / 170.0, 200.0 / 80.0, math.inf])
        # Nothing to say: the median not above 0, or an actual KPI not above 0 with such a 5% point.
        for actual, values in ((200.0, np.linspace(-150.0, 50.0, 101)), (0.0, wide), (-200.0, wide), (200.0, np.linspace(-10.0, 10.0, 101))):
            self.assertTrue(all(math.isnan(v) for v in multiplier(actual, values).values()), (actual, values[0]))
        # An infinite 95% point does not make a check window off; a multiplier that is not a number does.
        self.assertEqual(reliability.event_label(800, 365.25, [(1.05, math.inf)] * 4), ("medium", ["check_windows_wide"], 0))
        self.assertEqual(reliability.event_label(800, 365.25, [(1.2, math.inf), (math.nan, math.nan)])[2], 2)

    def test_the_event_fixture_is_the_trial(self):
        read = json.loads((dataset_files.FIXTURES / make_fixtures.EVENT_FIXTURE).read_text())
        d = trials.event_trial("base", "large", 0)
        self.assertEqual(read["declared"], d["declared"])
        self.assertEqual(read["event"]["start"], d["event"]["start"])
        self.assertAlmostEqual(read["event"]["truth"], d["event"]["truth"], delta=1e-12)
        np.testing.assert_allclose(read["kpi"], d["kpi"], rtol=0, atol=0)
        np.testing.assert_allclose(read["spend"], d["spend"], rtol=0, atol=0)
        self.assertEqual(len(read["days"]), len(d["dates"]))

    def test_the_event_golden(self):
        g = golden("event.json")
        d = golden("daily.json")["dataset"]
        dataset = {"name": "x", "dates": d["dates"], "kpi": np.array(d["kpi"]), "spend": np.array(d["spend"])[:, None], "controls": {}, "config": d["config"]}
        data = plain_model_data(dataset)
        self.assertAlmostEqual(post.event_pace(np.array(d["spend"]), len(d["spend"])), g["pace"], delta=1e-12 * g["pace"])
        base = np.array(g["future_base"])
        found = post.event_effect(np.array(g["draws"]), data, base, np.array(g["media"])[:, None], None, g["actual"], [tuple(x) for x in g["segments"]], g["noise_seed"])
        for got, want in zip(found, g["segments_found"], strict=True):
            self.assertAlmostEqual(got["actual"], want["actual"], delta=1e-9 * abs(want["actual"]))
            for key in ("baseline", "multiplier", "uplift"):
                for stat in ("mean", "q05", "q50", "q95"):
                    self.assertAlmostEqual(float(got[key][stat]), want[key][stat], delta=1e-10 * max(1.0, abs(want[key][stat])), msg=f"{key} {stat}")
        for case in g["check_windows"]:
            self.assertEqual(post.check_windows(case["start"], case["length"], [tuple(p) for p in case["declared"]], 365.25), case["starts"])
        for case in g["labels"]:
            checks = [tuple(math.nan if v is None else v for v in c) for c in case["checks"]]
            self.assertEqual(reliability.event_label(case["n_times"], 365.25, checks, case["kpi_like"]), (case["label"], case["flags"], case["off"]))

    def test_a_control_moved_with_the_event_when_its_usual_level_changes_the_multiplier_by_5_percent(self):
        self.assertEqual(reliability.EVENT_USUAL_CHANGE, 0.05)
        for multiplier, usual, moved in [(2.0, 2.11, True), (2.11, 2.0, True), (2.0, 2.09, False), (2.09, 2.0, False), (1.0, 1.05, True), (2.0, 2.0, False)]:
            self.assertEqual(reliability.moved_with_event(multiplier, usual), moved, (multiplier, usual))
        for bad in (math.nan, math.inf, 0.0, -1.0):
            self.assertFalse(reliability.moved_with_event(2.0, bad))
            self.assertFalse(reliability.moved_with_event(bad, 2.0))

    def test_the_label_of_an_event(self):
        good = [(0.95, 1.05)] * 4
        self.assertEqual(reliability.event_label(730, 365.25, good), ("high", [], 0))
        self.assertEqual(reliability.event_label(364, 365.25, []), ("low", ["short_history", "no_check_windows"], 0))
        self.assertEqual(reliability.event_label(400, 365.25, []), ("medium", ["no_check_windows"], 0))
        self.assertEqual(reliability.event_label(730, 365.25, [(1.11, 1.3)] + good[1:]), ("medium", ["check_windows_off"], 1))
        self.assertEqual(reliability.event_label(730, 365.25, [(0.7, 0.89), (1.11, 1.3)] + good[2:]), ("low", ["check_windows_off"], 2))
        # On the band itself a window is not off.
        self.assertEqual(reliability.event_label(730, 365.25, [(1.1, 1.3), (0.7, 0.9)]), ("high", [], 0))
        # A window whose multiplier is not a number is off: its baseline is the least to be trusted.
        self.assertEqual(reliability.event_label(730, 365.25, [(math.nan, math.nan), (0.95, 1.05)]), ("medium", ["check_windows_off"], 1))
        # Check windows of which none is as narrow as 1.25 cannot tell: medium at most.
        self.assertEqual(reliability.EVENT_CHECK_WIDTH, 1.25)
        self.assertEqual(reliability.event_label(730, 365.25, [(0.8, 1.2)] * 4), ("medium", ["check_windows_wide"], 0))
        self.assertEqual(reliability.event_label(730, 365.25, [(0.8, 1.0), (0.8, 1.2)]), ("high", [], 0))
        self.assertEqual(reliability.event_label(730, 365.25, [(0.8, 1.01), (0.7, math.inf)]), ("medium", ["check_windows_wide"], 0))
        # A control that is the KPI again makes it low, whatever the check windows say.
        self.assertEqual(reliability.event_label(730, 365.25, good, True), ("low", ["kpi_like_control"], 0))
        self.assertEqual(reliability.event_label(400, 365.25, [], True), ("low", ["no_check_windows", "kpi_like_control"], 0))
        self.assertEqual(reliability.event_label(730, 365.25, [(0.5, 0.8), (1.2, 1.9)]), ("low", ["check_windows_off", "check_windows_wide"], 2))
        self.assertEqual(reliability.event_label(730, 365.25, [(1.2, 1.4), (0.6, 1.5)]), ("medium", ["check_windows_off"], 1))
        self.assertEqual(reliability.event_label(364, 365.25, [(0.6, 1.5)]), ("low", ["short_history", "check_windows_wide"], 0))
        self.assertEqual(reliability.event_label(730, 365.25, [(math.nan, math.nan)]), ("medium", ["check_windows_off", "check_windows_wide"], 1))
        self.assertEqual(reliability.event_label(730, 365.25, [(-0.2, -0.1)]), ("medium", ["check_windows_off", "check_windows_wide"], 1))


class PeriodCurves(unittest.TestCase):
    """Response curves over sets of periods (MODEL.md "Response curves over periods")."""

    PAUSED = 2  # video, the channel of weekly_mixed with weeks without spend

    def setUp(self):
        self.d = dataset_files.read_csv(synthetic.weekly_mixed())
        self.data = dataset_models.model_data(self.d)
        rng = np.random.default_rng(2)
        theta = model.quick_estimate(self.data)["theta"]
        self.draws = theta + rng.normal(0.0, 0.02, (5, self.data.n_params))
        self.ms = [0.0, 0.5, 1.0, 1.5, 2.0, 3.0]

    def curves(self, periods, ms=None):
        return post.period_curves(self.draws, self.data, self.d["spend"], periods, self.ms if ms is None else ms)

    def test_nothing_at_zero_and_over_every_period_the_response_curve_and_marginal_roi(self):
        t = self.data.n_times
        found = post.results(self.draws, self.data, np.array(self.ms))
        paid = [i for i in range(self.data.n_channels) if self.data.spend_total[i] > 0]
        whole = self.curves(range(t))
        self.assertEqual([c["channel"] for c in whole], paid)
        for c in whole:
            i = c["channel"]
            self.assertAlmostEqual(c["boundary"], 1.0, delta=1e-15)
            self.assertAlmostEqual(c["spend"], float(self.data.spend_total[i]), delta=1e-9 * c["spend"])
            for key in ("mean", "q05", "q50", "q95"):
                self.assertEqual(c["curve"][key][0], 0.0)
                np.testing.assert_allclose(c["curve"][key], found["response_curves"][key][i], rtol=1e-10, atol=1e-9)
            np.testing.assert_allclose(c["marginal"]["mean"][2], found["marginal_roi"]["mean"][i], rtol=1e-10)

    def test_at_one_the_activity_of_a_span_and_the_curves_rise_and_bend(self):
        (span,) = post.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], [(60, 4)])
        for c in self.curves(range(60, 64)):
            i = c["channel"]
            self.assertAlmostEqual(c["curve"]["mean"][2], span["activity"]["mean"][i], delta=1e-9 * max(1.0, abs(span["activity"]["mean"][i])))
            curve = np.array(c["curve"]["mean"])
            steps = np.diff(curve) / np.diff(self.ms)
            self.assertTrue((steps > 0).all())
            if self.data.is_rf[i]:
                np.testing.assert_allclose(np.diff(steps), 0.0, atol=1e-9 * curve[-1])
                np.testing.assert_allclose(c["marginal"]["mean"], c["marginal"]["mean"][0], rtol=1e-12)
            else:
                self.assertTrue((np.diff(steps) < 0).all())
                self.assertTrue((np.diff(c["marginal"]["mean"]) < 0).all())

    def test_the_slope_is_the_curve_s_and_sets_apart_do_not_add_up(self):
        h = 1e-6
        periods = list(range(10, 14)) + list(range(60, 64))
        # One draw: the slope of its own curve.
        one = post.period_curves(self.draws[:1], self.data, self.d["spend"], periods, [1.5 - h, 1.5, 1.5 + h])
        for c in one:
            q = c["curve"]["q50"]
            numeric = (q[2] - q[0]) / (2 * h) * self.data.kpi_value / c["spend"]
            self.assertAlmostEqual(c["marginal"]["q50"][1], numeric, delta=1e-4 * abs(numeric))
        # Sets within the carryover of each other do not add up; sets farther apart than MAX_LAG do.
        a, b = self.curves(range(10, 14), [2.0]), self.curves(range(14, 18), [2.0])
        both = self.curves(range(10, 18), [2.0])
        self.assertTrue(all(abs(x["curve"]["mean"][0] - y["curve"]["mean"][0] - z["curve"]["mean"][0]) > 1e-6 for x, y, z in zip(both, a, b)))
        a, b = self.curves(range(10, 14), [2.0]), self.curves(range(60, 64), [2.0])
        both = self.curves(periods, [2.0])
        for x, y, z in zip(both, a, b):
            self.assertAlmostEqual(x["curve"]["mean"][0], y["curve"]["mean"][0] + z["curve"]["mean"][0], delta=1e-9 * x["curve"]["mean"][0])

    def test_the_spend_seen_ends_where_a_period_of_the_set_passes_the_largest(self):
        for c in self.curves(range(60, 64)):
            x = self.data.media[:, c["channel"]]
            self.assertAlmostEqual(c["boundary"], float(x.max() / x[60:64].max()), delta=1e-12)
            self.assertGreaterEqual(c["boundary"], 1.0)

    def test_a_period_twice_counts_once_and_a_set_without_the_variable_has_no_end(self):
        once = self.curves([60, 61])
        twice = self.curves([61, 60, 61])
        for a, b in zip(once, twice, strict=True):
            self.assertEqual(a["spend"], b["spend"])
            np.testing.assert_array_equal(a["curve"]["mean"], b["curve"]["mean"])
        # A channel with spend in the set but its variable 0 there: its spend seen never ends, and
        # its spend there brings nothing.
        spend = np.asarray(self.d["spend"], dtype=np.float64).copy()
        zero = int(np.flatnonzero(self.data.media[:, self.PAUSED] == 0.0)[0])
        spend[zero, self.PAUSED] = 1.0
        (got,) = [c for c in post.period_curves(self.draws, self.data, spend, [zero], [0.0, 1.0, 2.0]) if c["channel"] == self.PAUSED]
        self.assertEqual(got["boundary"], math.inf)
        np.testing.assert_array_equal(got["curve"]["mean"], [0.0, 0.0, 0.0])

    def test_channels_without_spend_in_the_set_are_left_out_and_bad_sets_refused(self):
        spend = np.asarray(self.d["spend"])
        quiet = np.flatnonzero(spend[:, self.PAUSED] == 0.0)[:3].tolist()
        self.assertEqual(len(quiet), 3)
        self.assertNotIn(self.PAUSED, [c["channel"] for c in self.curves(quiet)])
        for periods in ([], [-1], [self.data.n_times]):
            with self.assertRaises(ValueError):
                self.curves(periods)
        for ms in ([-0.5], [math.nan], [math.inf]):
            with self.assertRaises(ValueError):
                self.curves([1, 2], ms)

    def test_a_trial_changes_nothing_at_the_present_spend_and_sums_its_changes_draw_by_draw(self):
        periods = list(range(10, 14)) + list(range(60, 64))
        c = self.data.n_channels
        same = post.period_trial(self.draws, self.data, self.d["spend"], periods, [1.0] * c)
        for ch in same["channels"]:
            self.assertEqual(ch["change"]["q50"], 0.0)
        self.assertEqual(same["total"]["q50"], 0.0)
        ms = [0.5, 2.0, 3.0, 1.5][:c]
        trial = post.period_trial(self.draws, self.data, self.d["spend"], periods, ms)
        curves = self.curves(periods, sorted(set(ms + [1.0])))
        for x in trial["channels"]:
            y = next(z for z in curves if z["channel"] == x["channel"])
            k = sorted(set(ms + [1.0])).index(x["multiplier"])
            self.assertEqual(x["multiplier"], ms[x["channel"]])
            self.assertAlmostEqual(x["curve"]["mean"], y["curve"]["mean"][k], delta=1e-12 * max(1.0, abs(x["curve"]["mean"])))
            self.assertAlmostEqual(x["marginal"]["mean"], y["marginal"]["mean"][k], delta=1e-12 * max(1.0, abs(x["marginal"]["mean"])))
        # One draw: the total is the sum of the changes.
        one = post.period_trial(self.draws[:1], self.data, self.d["spend"], periods, ms)
        self.assertAlmostEqual(one["total"]["q50"], sum(x["change"]["q50"] for x in one["channels"]), delta=1e-9)
        # The means add up too; the medians need not.
        self.assertAlmostEqual(trial["total"]["mean"], sum(x["change"]["mean"] for x in trial["channels"]), delta=1e-9 * abs(trial["total"]["mean"]))
        self.assertAlmostEqual(trial["spend"], sum(x["spend"] for x in trial["channels"]), delta=1e-9)
        self.assertAlmostEqual(trial["tried"], sum(x["multiplier"] * x["spend"] for x in trial["channels"]), delta=1e-9)
        # A channel without spend in the set is left out whatever its multiplier.
        free = [i for i in range(c) if not self.data.spend_total[i] > 0]
        other = [5.0 if i in free else 1.0 for i in range(c)]
        self.assertNotIn(free[0], [x["channel"] for x in post.period_trial(self.draws, self.data, self.d["spend"], periods, other)["channels"]])
        # A reach-and-frequency channel's change is a straight line: (m - 1) times its curve at 1.
        for x in trial["channels"]:
            if self.data.is_rf[x["channel"]]:
                at_one = next(z for z in curves if z["channel"] == x["channel"])["curve"]["mean"][sorted(set(ms + [1.0])).index(1.0)]
                self.assertAlmostEqual(x["change"]["mean"], (x["multiplier"] - 1.0) * at_one, delta=1e-9 * max(1.0, abs(at_one)))
        with self.assertRaises(ValueError):
            post.period_trial(self.draws, self.data, self.d["spend"], periods, ms[:-1])
        with self.assertRaises(ValueError):
            post.period_trial(self.draws, self.data, self.d["spend"], periods, [-1.0] * c)

    def test_the_totals_are_the_sums_of_the_curves_draw_by_draw(self):
        periods, ms = [10, 11, 12, 13, 60, 61], [0.0, 0.5, 1.0, 3.0]
        value = self.data.kpi_value
        spend = np.asarray(self.d["spend"], dtype=np.float64)
        for draws in (self.draws[:1], self.draws):
            (got,) = post.period_totals(draws, self.data, spend, [periods], ms)
            curves = post.period_curves(draws, self.data, spend, periods, ms)
            self.assertEqual(got["channels"], [c["channel"] for c in curves])
            self.assertAlmostEqual(got["spend"], sum(c["spend"] for c in curves), delta=1e-9 * got["spend"])
            self.assertEqual(got["boundary"], min(c["boundary"] for c in curves))
            np.testing.assert_allclose(got["total"]["mean"], sum(c["curve"]["mean"] for c in curves), rtol=1e-12)
            np.testing.assert_allclose(got["marginal"]["mean"] * got["spend"], sum(c["marginal"]["mean"] * c["spend"] for c in curves), rtol=1e-12)
            for key in ("mean", "q05", "q50", "q95"):
                self.assertTrue(math.isnan(got["roas"][key][0]))
                np.testing.assert_allclose(got["roas"][key][1:] * np.array(ms[1:]) * got["spend"] / value, got["total"][key][1:], rtol=1e-12)
        # The interval of the total is narrower than the channels' intervals added.
        width = lambda s: s["q95"] - s["q05"]  # noqa: E731
        self.assertLess(width(got["total"])[2], sum(width(c["curve"])[2] for c in curves))

    def test_the_totals_of_one_channel_are_its_curve_and_sets_stand_alone(self):
        spend = np.asarray(self.d["spend"], dtype=np.float64).copy()
        spend[20:24, 1:] = 0.0
        spend[30:34] = 0.0
        one, none, whole = post.period_totals(self.draws, self.data, spend, [range(20, 24), range(30, 34), range(156)], self.ms)
        (curve,) = post.period_curves(self.draws, self.data, spend, range(20, 24), self.ms)
        self.assertEqual((one["channels"], one["spend"], one["boundary"]), ([0], curve["spend"], curve["boundary"]))
        for key in ("mean", "q05", "q50", "q95"):
            np.testing.assert_array_equal(one["total"][key], curve["curve"][key])
            np.testing.assert_array_equal(one["marginal"][key], curve["marginal"][key])
            for name in ("total", "roas", "marginal"):
                self.assertTrue(np.isnan(none[name][key]).all())
        self.assertEqual((none["channels"], none["spend"]), ([], 0.0))
        self.assertTrue(math.isnan(none["boundary"]))
        (alone,) = post.period_totals(self.draws, self.data, spend, [range(156)], self.ms)
        np.testing.assert_array_equal(whole["total"]["q50"], alone["total"]["q50"])
        for sets, ms in (([[1], []], [1.0]), ([[self.data.n_times]], [1.0]), ([[1]], [-1.0]), ([[1]], [math.nan])):
            with self.assertRaises(ValueError):
                post.period_totals(self.draws, self.data, spend, sets, ms)

    def test_the_period_curves_golden(self):
        g = golden("period_curves.json")
        for make in (synthetic.weekly_3ch, synthetic.weekly_mixed):
            dataset = dataset_files.read_csv(make())
            data = dataset_models.model_data(dataset)
            case = g[dataset["name"]]
            draws = np.array(case["draws"])
            for s in case["sets"]:
                got = post.period_curves(draws, data, dataset["spend"], s["periods"], case["multipliers"])
                self.assertEqual([c["channel"] for c in got], [c["channel"] for c in s["channels"]])
                for x, y in zip(got, s["channels"]):
                    self.assertAlmostEqual(x["spend"], y["spend"], delta=1e-12 * y["spend"])
                    self.assertAlmostEqual(x["boundary"], y["boundary"], delta=1e-12 * y["boundary"])
                    for key in ("curve", "marginal"):
                        for stat in ("mean", "q05", "q50", "q95"):
                            np.testing.assert_allclose(x[key][stat], y[key][stat], rtol=1e-12, atol=1e-12)
            for tr in case["trials"]:
                got = post.period_trial(draws, data, dataset["spend"], tr["periods"], tr["multipliers"])
                self.assertEqual([c["channel"] for c in got["channels"]], [c["channel"] for c in tr["channels"]])
                for x, y in zip(got["channels"], tr["channels"]):
                    self.assertEqual(x["multiplier"], y["multiplier"])
                    for key in ("curve", "change", "marginal"):
                        for stat in ("mean", "q05", "q50", "q95"):
                            self.assertAlmostEqual(x[key][stat], y[key][stat], delta=1e-12 * max(1.0, abs(y[key][stat])))
                for stat in ("mean", "q05", "q50", "q95"):
                    self.assertAlmostEqual(got["total"][stat], tr["total"][stat], delta=1e-12 * max(1.0, abs(tr["total"][stat])))
                self.assertEqual((got["spend"], got["tried"]), (tr["spend"], tr["tried"]))


if __name__ == "__main__":
    unittest.main()
