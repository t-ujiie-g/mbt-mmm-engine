"""Checks of reliability_reference.py."""

from __future__ import annotations

import math
import unittest

import numpy as np

import dataset_models
import model_reference as model
import num_reference as num
import post_reference as post
import reliability_reference as reliability
import synthetic
import transform_reference as transform
import trials
from reference_testing import plain_model_data


class RecurringPeaks(unittest.TestCase):
    def test_finds_the_peaks_of_the_trials_and_nothing_without_them(self):
        weeks = [(7, 2), (24, 2), (47, 3)]
        for kind, want in (("seasonal_flat", weeks), ("count", weeks), ("monthly", [(1, 1), (5, 1), (11, 1)]), ("no_season", []), ("growing", [])):
            d = trials.trial(kind, "large", 0)
            self.assertEqual(reliability.recurring_peaks(d["kpi"], d["periods_per_year"]), want, kind)

    def test_needs_two_years_and_a_spread(self):
        rng = np.random.default_rng(14)
        self.assertEqual(reliability.recurring_peaks(rng.normal(size=103), 52.18), [])
        self.assertEqual(reliability.recurring_peaks(np.ones(156), 52.18), [])
        self.assertEqual(reliability.recurring_peaks(rng.normal(size=520), 52.18), [])

    def test_a_peak_across_the_turn_of_the_year_is_one_run(self):
        y = 10.0 + np.random.default_rng(15).normal(0.0, 0.1, 156)
        for year in range(3):
            y[[52 * year + 51, 52 * year, 52 * year + 1]] += 5.0
        self.assertEqual(reliability.recurring_peaks(y, 52.18), [(51, 3)])
        y[[20, 72, 124]] += 5.0
        self.assertEqual(reliability.recurring_peaks(y, 52.18), [(20, 1), (51, 3)])
        # Two peak months fill most of a three-month window, so neither stands out from its median.
        months = 10.0 + np.random.default_rng(15).normal(0.0, 0.1, 36)
        months[[11, 23, 35, 0, 12, 24]] += 5.0
        self.assertEqual(reliability.recurring_peaks(months, 12.0), [])

    def test_a_peak_must_rise_in_every_year(self):
        y = 10.0 + np.random.default_rng(16).normal(0.0, 0.1, 104)
        y[[20, 72]] += 3.0
        y[30] += 3.0
        self.assertEqual(reliability.recurring_peaks(y, 52.18), [(20, 1)])

    def test_running_median(self):
        self.assertEqual(reliability.running_median([5.0, 1.0, 3.0, 2.0, 4.0], 1), [3.0, 3.0, 2.0, 3.0, 3.0])
        self.assertEqual(reliability.running_median([4.0, 1.0, 3.0], 2), [3.0, 3.0, 3.0])


class Reliability(unittest.TestCase):
    def flags(self, dataset: dict) -> tuple[dict, dict]:
        base, _ = dataset_models.base_design(dataset)
        flags = reliability.data_flags(dataset["spend"], base.shape[1], dataset["kpi"], dataset["config"]["period"])
        return flags, dict(zip(dataset["channels"], flags["channels"]))

    def test_default_config_follows_the_length(self):
        weeks = synthetic.WEEKS_PER_YEAR
        self.assertEqual(model.default_config(156, weeks)["n_knots"], 4)
        self.assertEqual(model.default_config(156, weeks)["fourier_order"], 8)
        self.assertEqual(model.default_config(52, weeks)["fourier_order"], 8)
        self.assertEqual(model.default_config(52, weeks)["n_knots"], 2)
        self.assertEqual(
            model.default_config(51, weeks),
            {"n_knots": 1, "fourier_order": 0, "period": weeks, "max_lag": 8, "season_sd": 1.0, "season_power": 1.0, "group_rho": 0.5, "first_weekday": -1},
        )
        self.assertEqual(model.default_config(36, 12.0)["n_knots"], 4)
        self.assertEqual(model.default_config(36, 12.0)["fourier_order"], 6)
        self.assertEqual(model.default_config(11, 12.0)["fourier_order"], 0)
        self.assertEqual(model.default_config(730, 365.25)["fourier_order"], 8)

    def test_the_datasets_keep_their_own_baseline(self):
        weeks = synthetic.WEEKS_PER_YEAR
        self.assertEqual(
            synthetic.fixture_config(156, weeks),
            {"n_knots": 4, "fourier_order": 2, "period": weeks, "max_lag": 8, "season_sd": 5.0, "season_power": 0.0, "group_rho": 0.0},
        )
        self.assertEqual(synthetic.fixture_config(103, weeks)["fourier_order"], 1)
        self.assertEqual(synthetic.fixture_config(51, weeks)["fourier_order"], 0)
        # The flat seasonal prior.
        config = synthetic.fixture_config(156, weeks)
        np.testing.assert_array_equal(model.coef_sd(config, 4 + 4), np.full(8, model.COEF_SD))

    def test_a_config_without_the_prior_keys_takes_the_defaults(self):
        config = {"n_knots": 1, "fourier_order": 2, "period": 52.0, "max_lag": 8}
        np.testing.assert_allclose(model.coef_sd(config, 1 + 4), [model.COEF_SD, 1.0, 1.0, 0.5, 0.5], rtol=1e-15)
        dataset = synthetic.weekly_mixed()
        dataset = {**dataset, "group": [0] * len(dataset["channels"]), "config": {k: v for k, v in dataset["config"].items() if k != "group_rho"}}
        self.assertEqual(dataset_models.model_data(dataset).group_rho, model.GROUP_RHO)

    def test_the_seasonal_columns_are_at_most_the_periods(self):
        self.assertEqual(transform.fourier_design(8, 52.0, 4).shape, (8, 8))
        for order in (5, -1):
            with self.assertRaises(ValueError):
                transform.fourier_design(8, 52.0, order)

    def test_weekly_3ch_is_flagged_only_for_its_season(self):
        # Its search spend follows the KPI's yearly season, its social spend runs in the same weeks
        # every year without following it, and video runs in short bursts.
        flags, by_name = self.flags(synthetic.weekly_3ch())
        self.assertEqual(flags["data_level"], "medium")
        self.assertGreater(flags["kpi_calendar_share"], reliability.KPI_SEASON_SHARE)
        self.assertLess(by_name["search"]["calendar_share"], reliability.CHANNEL_SEASON_SHARE)
        self.assertGreater(by_name["search"]["season_correlation"], reliability.SEASON_CORRELATION)
        self.assertGreater(by_name["social"]["calendar_share"], reliability.CHANNEL_SEASON_SHARE)
        self.assertLess(by_name["social"]["season_correlation"], reliability.SEASON_CORRELATION)
        self.assertEqual(by_name["search"]["flags"], ["seasonal_overlap"])
        self.assertEqual(by_name["social"]["flags"], ["seasonal_overlap"])
        self.assertEqual(by_name["video"]["flags"], [])

    def test_weekly_low_is_flagged(self):
        flags, by_name = self.flags(synthetic.weekly_low())
        self.assertEqual(flags["data_level"], "medium")
        self.assertEqual(by_name["display"]["flags"], ["collinear", "season_unchecked"])
        self.assertEqual(by_name["social"]["flags"], ["collinear", "season_unchecked"])
        self.assertEqual(by_name["search"]["flags"], ["low_variation", "season_unchecked"])
        self.assertEqual(by_name["video"]["flags"], ["few_active_periods", "season_unchecked"])
        self.assertEqual(by_name["affiliate"]["flags"], ["season_unchecked"])
        self.assertTrue(math.isnan(flags["kpi_calendar_share"]))
        self.assertTrue(all(math.isnan(ch[k]) for ch in by_name.values() for k in ("calendar_share", "season_correlation")))

    def test_calendar_share(self):
        rng = np.random.default_rng(12)
        year = np.sin(2.0 * math.pi * np.arange(52) / 52.0)
        self.assertAlmostEqual(reliability.calendar_share(np.tile(year, 3), 52.18), 1.0, places=12)
        noise = [reliability.calendar_share(rng.normal(size=104), 52.18) for _ in range(200)]
        self.assertLess(abs(float(np.mean(noise))), 0.05)
        self.assertTrue(math.isnan(reliability.calendar_share(np.ones(156), 52.18)))
        self.assertTrue(math.isnan(reliability.calendar_share(rng.normal(size=103), 52.18)))
        self.assertFalse(math.isnan(reliability.calendar_share(rng.normal(size=24), 12.0)))
        # By its definition: profile means per bin, sums from the first period.
        x = rng.normal(size=30)
        p = 12
        profile = [x[b::p].mean() for b in range(p)]
        ssr = sum((x[i] - profile[i % p]) ** 2 for i in range(30))
        sst = sum((x - x.mean()) ** 2)
        self.assertAlmostEqual(reliability.calendar_share(x, 12.0), 1.0 - (ssr / 18) / (sst / 29), places=12)

    def test_season_correlation(self):
        rng = np.random.default_rng(14)
        year = np.sin(2.0 * math.pi * np.arange(12) / 12.0)
        season = np.tile(year, 3)
        r = lambda x, y, p=12.0: reliability.season_correlation(np.asarray(x), np.asarray(y), p)
        self.assertAlmostEqual(r(season, 5.0 + 2.0 * season), 1.0, places=12)
        self.assertAlmostEqual(r(season, -season), -1.0, places=12)
        # By its definition, the months after the last whole year left out.
        x, y = rng.normal(size=41), rng.normal(size=41)
        pairs = [np.corrcoef(x[12 * a : 12 * a + 12], y[12 * b : 12 * b + 12])[0, 1] for a in range(3) for b in range(3) if a != b]
        self.assertAlmostEqual(r(x, y, 12.9), float(np.mean(pairs)), places=12)
        # What the two share within a year alone does not count.
        self.assertLess(abs(np.mean([r(z, z) for z in rng.normal(size=(200, 36))])), 0.05)
        # A year without spend counts as 0: here 1 of the 2 pairs is left.
        self.assertAlmostEqual(r(np.concatenate([year, np.zeros(12)]), season[:24]), 0.5, places=12)
        self.assertTrue(math.isnan(r(season[:23], season[:23])))
        self.assertTrue(math.isnan(r(np.full(24, 19.99), season[:24])))
        self.assertTrue(math.isnan(r(season[:24], np.full(24, 19.99))))
        self.assertTrue(math.isnan(r(season, season, 0.5)))

    def test_season_overlaps_raises_the_flag_by_the_shares_or_by_the_correlation(self):
        rng = np.random.default_rng(15)
        week = np.arange(156)
        season = np.sin(2.0 * math.pi * week / 52.0)
        kpi = 100.0 + 15.0 * season + rng.normal(size=156)
        # Follows the season under much noise: a low calendar share, a high season correlation.
        noisy = (1.0 + 0.5 * season) * rng.lognormal(0.0, 0.3, 156)
        # The same six weeks of every quarter: a high calendar share, no season correlation.
        flights = np.where(week % 52 % 13 < 6, 8.0, 0.4) * rng.lognormal(0.0, 0.1, 156)
        apart = rng.lognormal(0.0, 0.3, 156)
        a, b, c = reliability.season_overlaps(kpi, [noisy, flights, apart], 52.18)
        self.assertLess(a["calendar_share"], reliability.CHANNEL_SEASON_SHARE)
        self.assertGreater(a["season_correlation"], reliability.SEASON_CORRELATION)
        self.assertGreater(b["calendar_share"], reliability.CHANNEL_SEASON_SHARE)
        self.assertLess(b["season_correlation"], reliability.SEASON_CORRELATION)
        self.assertEqual([s["overlaps"] for s in (a, b, c)], [True, True, False])
        # Flights matter only where the KPI has a season itself.
        self.assertEqual([s["overlaps"] for s in reliability.season_overlaps(apart, [flights], 52.18)], [False])
        self.assertEqual([s["overlaps"] for s in reliability.season_overlaps(kpi[:103], [noisy[:103]], 52.18)], [False])

    def test_a_calendar_share_overlaps_only_under_a_kpi_with_a_season(self):
        t = np.arange(156)
        peaks = (t % 52 < 4).astype(float)
        rng = np.random.default_rng(13)
        flat = rng.lognormal(0.0, 0.3, 156)
        seasonal = 1.0 + 3.0 * peaks + 0.1 * rng.normal(size=156)
        spend = np.column_stack([seasonal, flat])
        with_season = reliability.data_flags(spend, 5, 10.0 + 5.0 * peaks + rng.normal(size=156), 52.18)
        self.assertGreater(with_season["kpi_calendar_share"], reliability.KPI_SEASON_SHARE)
        self.assertEqual(with_season["channels"][0]["flags"], ["seasonal_overlap"])
        self.assertEqual(with_season["channels"][1]["flags"], [])
        without = reliability.data_flags(spend, 5, 10.0 + rng.normal(size=156), 52.18)
        self.assertLess(without["kpi_calendar_share"], reliability.KPI_SEASON_SHARE)
        self.assertEqual(without["channels"][0]["flags"], [])
        short = reliability.data_flags(spend[:103], 5, 10.0 + 5.0 * peaks[:103], 52.18)
        self.assertEqual([ch["flags"] for ch in short["channels"]], [["season_unchecked"]] * 2)
        monthly = reliability.data_flags(spend[:24], 2, 10.0 + rng.normal(size=24), 12.0)
        self.assertNotIn("season_unchecked", monthly["channels"][0]["flags"])

    def test_effect_flags(self):
        self.assertEqual(reliability.effect_flags(0.0199), ["small_effect"])
        self.assertEqual(reliability.effect_flags(reliability.MIN_EFFECT_SHARE), [])
        self.assertEqual(reliability.effect_flags(0.3), [])
        self.assertEqual(reliability.effect_flags(math.nan), [])

    def test_weekly_short_has_too_little_data(self):
        flags, _ = self.flags(synthetic.weekly_short())
        self.assertEqual(flags["data_level"], "low")
        self.assertLess(flags["points_per_effect"], reliability.RATIO_LOW)

    def one_channel(self, **spec) -> model.ModelData:
        """A model of one channel whose description is `spec`; only its priors matter here."""
        dataset = synthetic.weekly_mixed()
        return model.build_model_data(
            dataset["kpi"],
            dataset["spend"][:, :1],
            dataset_models.base_design(dataset)[0],
            dataset["config"]["max_lag"],
            [spec],
            dataset["media"][:, :1],
            dataset["frequency"][:, :1],
            dataset["kpi_value"],
        )

    def test_posterior_flags(self):
        rng = np.random.default_rng(9)
        tight = rng.normal(1.0, 0.1, (4, 500, 1))
        moderate = rng.normal(0.0, 0.45, (4, 500, 1))
        wide = rng.normal(0.0, 0.7, (4, 500, 1))
        prior = rng.normal(model.ROI_MU, model.ROI_SD, (4, 500, 1))
        stuck = rng.normal(0.0, 0.1, (4, 500, 1))
        stuck[0] += 0.5
        data = self.one_channel()
        got = [reliability.posterior_flags(d, data)[0]["flags"] for d in (tight, moderate, wide, prior, stuck)]
        self.assertEqual(got[0], [])
        self.assertEqual(got[1], ["moderate_interval"])
        self.assertEqual(got[2], ["wide_interval"])
        self.assertEqual(got[3], ["prior_dominated", "wide_interval"])
        self.assertIn("not_converged", got[4])

    def test_contraction_is_against_the_channels_own_prior(self):
        draws = np.random.default_rng(10).normal(0.0, 0.5, (4, 500, 1))
        wide_prior = reliability.posterior_flags(draws, self.one_channel(roi_sd=1.0))[0]
        narrow_prior = reliability.posterior_flags(draws, self.one_channel(roi_sd=0.5))[0]
        variance = float(draws.var())
        self.assertAlmostEqual(wide_prior["contraction"], 1.0 - variance, places=12)
        self.assertAlmostEqual(narrow_prior["contraction"], 1.0 - variance / 0.25, places=12)
        self.assertNotIn("prior_dominated", wide_prior["flags"])
        self.assertIn("prior_dominated", narrow_prior["flags"])

    def test_a_share_is_flagged_on_the_share(self):
        data = self.one_channel(effect="share")
        self.assertTrue(data.is_share[0])
        prior = num.trigamma(model.SHARE_A) + num.trigamma(model.SHARE_B)
        self.assertAlmostEqual(reliability.effect_prior_variance(data)[0], prior, places=14)
        draws = np.random.default_rng(11).normal(-3.0, 0.4, (4, 500, 1))
        got = reliability.posterior_flags(draws, data)[0]
        lo, hi = np.quantile(draws.reshape(-1), [0.05, 0.95])
        share = lambda v: 1.0 / (1.0 + math.exp(-v))
        self.assertAlmostEqual(got["interval_ratio"], share(hi) / share(lo), places=12)
        self.assertLess(got["interval_ratio"], math.exp(hi - lo))
        self.assertAlmostEqual(got["contraction"], 1.0 - float(draws.var()) / prior, places=12)

    def test_a_chain_that_never_moved_is_not_converged(self):
        stuck = np.full((4, 500, 1), 0.3)
        got = reliability.posterior_flags(stuck, self.one_channel())[0]
        self.assertTrue(math.isnan(got["rhat"]))
        self.assertIn("not_converged", got["flags"])

    def test_trigamma(self):
        self.assertAlmostEqual(num.trigamma(1.0), math.pi**2 / 6.0, delta=1e-15)
        self.assertAlmostEqual(num.trigamma(0.5), math.pi**2 / 2.0, delta=1e-14)
        self.assertAlmostEqual(num.trigamma(2.0), math.pi**2 / 6.0 - 1.0, delta=1e-15)
        for x in (0.3, 7.5, 20.0, 99.0, 1e4):
            self.assertAlmostEqual(num.trigamma(x), num.trigamma(x + 1.0) + 1.0 / x**2, delta=1e-14 * num.trigamma(x))

    def test_baseline_flags(self):
        self.assertEqual(reliability.baseline_flags(-0.01), ["negative_baseline"])
        self.assertEqual(reliability.baseline_flags(0.0), [])
        self.assertEqual(reliability.baseline_flags(0.7), [])
        self.assertEqual(reliability.baseline_flags(math.nan), [])

    def test_run_flags(self):
        self.assertEqual(reliability.run_flags(0, 1000), [])
        self.assertEqual(reliability.run_flags(1, 1000), ["divergent_transitions"])
        self.assertEqual(reliability.run_flags(9, 1000), ["divergent_transitions"])
        self.assertEqual(reliability.run_flags(10, 1000), ["divergent_transitions", "many_divergent_transitions"])
        self.assertEqual(reliability.label("high", reliability.run_flags(1, 1000)), "medium")
        self.assertEqual(reliability.label("high", reliability.run_flags(10, 1000)), "low")

    def test_data_flags_read_the_channels_variable(self):
        dataset = synthetic.weekly_mixed()
        base, _ = dataset_models.base_design(dataset)
        posts = dataset["channels"].index("posts")
        args = (base.shape[1], dataset["kpi"], dataset["config"]["period"])
        on_variable = reliability.data_flags(dataset["media"], *args)["channels"][posts]["flags"]
        on_spend = reliability.data_flags(dataset["spend"], *args)["channels"][posts]["flags"]
        self.assertEqual(on_variable, [])
        self.assertIn("few_active_periods", on_spend)

    def test_label_rules(self):
        self.assertEqual(reliability.label("high", []), "high")
        self.assertEqual(reliability.label("medium", []), "high")
        self.assertEqual(reliability.label("high", ["collinear"]), "medium")
        self.assertEqual(reliability.label("medium", ["moderate_interval", "low_variation"]), "medium")
        self.assertEqual(reliability.label("high", ["wide_interval"]), "low")
        self.assertEqual(reliability.label("high", ["prior_dominated"]), "low")
        self.assertEqual(reliability.label("high", ["not_converged"]), "low")
        self.assertEqual(reliability.label("high", ["reported_outcome"]), "low")
        self.assertEqual(reliability.label("high", ["reported_kpi"]), "low")
        self.assertEqual(reliability.label("high", ["demand_harvesting"]), "medium")
        self.assertEqual(reliability.label("high", ["negative_baseline"]), "low")
        self.assertEqual(reliability.label("high", ["no_search_volume"]), "medium")
        self.assertEqual(reliability.label("high", ["divergent_transitions"]), "medium")
        self.assertEqual(reliability.label("high", ["many_divergent_transitions"]), "low")
        self.assertEqual(reliability.label("high", ["seasonal_overlap"]), "low")
        self.assertEqual([reliability.daily_flags(p) for p in (12.0, 365.25 / 7.0, 53.0, 260.0, 365.25)], [[], [], [], ["daily_carryover"], ["daily_carryover"]])
        self.assertEqual(reliability.label("high", ["daily_carryover"]), "low")
        self.assertEqual(reliability.label("high", ["season_unchecked"]), "low")
        self.assertEqual(reliability.label("high", ["small_effect"]), "low")
        self.assertEqual(reliability.label("low", []), "low")


class Layers(unittest.TestCase):
    """MODEL.md "Layers": the pooled ROI, trade-offs and labels across layers."""

    def test_the_pooled_roi_of_one_channel_is_its_roi_and_of_several_weighs_by_spend(self):
        data = plain_model_data(synthetic.weekly_3ch())
        rng = np.random.default_rng(3)
        draws = np.array([rng.normal(0.0, 0.3, data.n_params) for _ in range(20)])
        rois = np.array([model.constrain(t, data)["roi"] for t in draws])
        one = post.pooled_roi(draws, data, [1])
        self.assertAlmostEqual(one["q50"], float(np.quantile(rois[:, 1], 0.5)), delta=1e-12)
        both = post.pooled_roi(draws, data, [0, 2])
        s = data.spend_total
        expected = (rois[:, 0] * s[0] + rois[:, 2] * s[2]) / (s[0] + s[2])
        self.assertAlmostEqual(both["mean"], float(expected.mean()), delta=1e-12)

    def test_a_channel_without_spend_is_left_out_of_the_pooled_roi(self):
        data = dataset_models.model_data(synthetic.weekly_mixed())
        self.assertTrue(data.is_share.any())
        share = [c for c in range(data.n_channels) if data.is_share[c]]
        paid = [c for c in range(data.n_channels) if not data.is_share[c]]
        draws = np.zeros((4, data.n_params))
        self.assertTrue(math.isnan(post.pooled_roi(draws, data, share)["q50"]))
        self.assertEqual(post.pooled_roi(draws, data, paid)["q50"], post.pooled_roi(draws, data, paid + share)["q50"])

    def test_correlation(self):
        self.assertAlmostEqual(reliability.correlation([1, 2, 3], [3, 2, 1]), -1.0, delta=1e-15)
        self.assertAlmostEqual(reliability.correlation([1, 2, 4], [1, 2, 4]), 1.0, delta=1e-15)
        self.assertTrue(math.isnan(reliability.correlation([1, 1, 1], [1, 2, 3])))
        a, b = np.random.default_rng(1).normal(size=(2, 50))
        self.assertAlmostEqual(reliability.correlation(a, b), float(np.corrcoef(a, b)[0, 1]), delta=1e-12)

    def test_trade_offs_flag_pairs_of_one_group_that_move_against_each_other(self):
        rng = np.random.default_rng(7)
        a = rng.normal(size=(2, 100))
        noise = rng.normal(size=(4, 2, 100))
        effect = np.stack([a, -a + 0.1 * noise[0], a + noise[1], -a + 0.1 * noise[2], noise[3]], axis=2)
        out = reliability.trade_offs(effect, [0, 0, 1, 2, -1])
        self.assertEqual([o["trades_off"] for o in out], [True, True, False, False, False])
        self.assertEqual([o["partner"] for o in out], [1, 0, -1, -1, -1])
        self.assertTrue(all(math.isnan(o["correlation"]) for o in out[2:]))
        # Channel 2 joins the group: channel 0 keeps its lowest pair, 2 is its own lowest with 1.
        out = reliability.trade_offs(effect, [0, 0, 0, -1, -1])
        self.assertEqual(out[0]["partner"], 1)
        self.assertEqual(out[2]["partner"], 1)
        self.assertLess(out[2]["correlation"], reliability.TRADE_OFF_CORRELATION)

    def test_a_tie_goes_to_the_first_and_a_constant_channel_is_passed_over(self):
        a = np.array([[1.0, 2.0, 3.0, 5.0]])
        effect = np.stack([a, -a, -a, np.ones_like(a)], axis=2)
        out = reliability.trade_offs(effect, [0, 0, 0, 0])
        self.assertEqual(out[0]["partner"], 1)
        self.assertEqual(out[3]["partner"], -1)
        self.assertFalse(out[3]["trades_off"])

    def test_a_series_of_one_decimal_neither_correlates_nor_repeats(self):
        price, moving = np.full(104, 19.99), np.arange(104.0) ** 2
        self.assertTrue(math.isnan(reliability.calendar_share(price, 52.0)))
        self.assertTrue(math.isnan(reliability.correlation(price, moving)))
        self.assertTrue(math.isnan(reliability.control_correlations(moving, [price])[0]))
        channels = reliability.data_flags(np.column_stack([price, moving]), 3, moving, 52.0)["channels"]
        self.assertEqual([c["max_correlation_with"] for c in channels], [-1, -1])

    def test_lower_label(self):
        self.assertEqual(reliability.lower_label("high", "medium"), "medium")
        self.assertEqual(reliability.lower_label("low", "high"), "low")
        self.assertEqual(reliability.lower_label("high"), "high")
        self.assertEqual(reliability.lower_label(), "low")


class FullFunnelTest(unittest.TestCase):
    """MODEL.md "Reliability labels of a full funnel"."""

    def test_a_mediator_that_is_the_kpi_again_makes_every_channel_low(self):
        kpi = np.array([10.0, 12.0, 9.0, 15.0, 11.0, 14.0])
        flags = reliability.mediator_flags(kpi, [np.arange(6.0), 0.2 * kpi])
        self.assertEqual((flags, reliability.label("high", flags)), (["kpi_like_mediator"], "low"))
        self.assertEqual(reliability.mediator_flags(kpi, [np.arange(6.0), -kpi, np.ones(6)]), [])
        self.assertEqual(reliability.mediator_flags(kpi, []), [])

    def test_a_mediator_the_channels_are_given_more_of_than_there_is_is_low(self):
        self.assertEqual((reliability.own_flags(-0.1), reliability.label("high", ["negative_own"])), (["negative_own"], "low"))
        self.assertEqual((reliability.own_flags(0.0), reliability.own_flags(math.nan)), ([], []))

    def test_the_total_leaves_what_is_about_one_part(self):
        of_one_part = ["prior_dominated", "wide_interval", "moderate_interval", "small_effect"]
        self.assertEqual(reliability.total_flags(of_one_part, [[*of_one_part, "negative_own", "collinear"]], 2.0, 0.1), [])
        self.assertEqual(reliability.total_flags(["collinear"], [], 6.5, 0.01), ["collinear", "wide_interval", "small_effect"])
        self.assertEqual(reliability.total_flags([], [], 3.5, 0.1), ["moderate_interval"])

    def test_the_total_takes_what_the_runs_of_its_paths_say_once(self):
        paths = [["not_converged"], ["not_converged", "divergent_transitions"]]
        self.assertEqual(reliability.total_flags(["divergent_transitions"], paths, 2.0, 0.1), ["divergent_transitions", "not_converged"])


class GeoLabel(unittest.TestCase):
    """geo_label(): MODEL.md "Results per geo"."""

    def test_it_is_the_channels_at_most_medium_and_low_past_the_wide_interval_or_without_an_effect(self):
        of = lambda channel, q05, q95: reliability.geo_label(channel, {"q05": q05, "q95": q95})  # noqa: E731
        self.assertEqual([of("high", 1.0, 1.1), of("medium", 1.0, reliability.INTERVAL_LOW)], ["medium", "medium"])
        self.assertEqual([of("high", 1.0, 6.1), of("low", 1.0, 1.1), of("high", 0.0, 0.0), of("high", float("nan"), float("nan"))], ["low"] * 4)


if __name__ == "__main__":
    unittest.main()
