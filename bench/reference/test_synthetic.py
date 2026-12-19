"""Checks of the synthetic datasets of the measurements (synthetic.py)."""

from __future__ import annotations

import math
import unittest

import numpy as np

import reliability_reference as reliability
import synthetic
from reference_testing import golden


class Trials(unittest.TestCase):
    """The datasets bench/decisions/labels.mjs measures the labels on (synthetic.trial)."""

    def test_every_type_effect_and_seed_is_there_once(self):
        names = [d["name"] for d in synthetic.trials()]
        self.assertEqual(len(names), len(synthetic.TRIAL_KINDS) * len(synthetic.TRIAL_EFFECTS) * synthetic.TRIAL_SEEDS)
        self.assertEqual(len(set(names)), len(names))

    def test_a_trial_is_the_same_every_time_and_differs_by_seed(self):
        a, b = synthetic.trial("short", "large", 2), synthetic.trial("short", "large", 2)
        np.testing.assert_array_equal(a["kpi"], b["kpi"])
        np.testing.assert_array_equal(a["spend"], b["spend"])
        self.assertFalse(np.array_equal(a["kpi"], synthetic.trial("short", "large", 3)["kpi"]))

    def test_the_true_values_follow_the_type_and_the_effect(self):
        for kind, spec in synthetic.TRIAL_KINDS.items():
            for effect, share in synthetic.TRIAL_EFFECTS.items():
                d = synthetic.trial(kind, effect, 0)
                self.assertEqual(d["spend"].shape, (spec["periods"], 3))
                self.assertEqual(len(d["kpi"]), spec["periods"])
                self.assertEqual(len(d["dates"]), spec["periods"])
                # The noise and the rounding move the share of the KPI a little.
                self.assertAlmostEqual(sum(d["true"]["share"]), share, delta=0.01 * share + 0.002)
                contribution = np.array(d["true"]["roi"]) * d["spend"].sum(axis=0)
                np.testing.assert_allclose(contribution / d["kpi"].sum(), d["true"]["share"], rtol=1e-12)
                self.assertTrue(all(r > 0 for r in d["true"]["roi"]))
                if spec["count"]:
                    np.testing.assert_array_equal(d["kpi"], np.round(d["kpi"]))
        monthly = synthetic.trial("monthly", "large", 0)
        self.assertEqual(monthly["dates"][:2], ["2023-01-01", "2023-02-01"])
        self.assertEqual(monthly["dates"][-1], "2025-12-01")


class LayeredTrials(unittest.TestCase):
    """The datasets bench/decisions/layers.mjs measures the layers on (synthetic.layered_trial)."""

    def test_every_type_effect_and_seed_is_there_once(self):
        names = [d["name"] for d in synthetic.layered_trials()]
        self.assertEqual(len(names), len(synthetic.TRIAL_KINDS) * len(synthetic.TRIAL_EFFECTS) * synthetic.TRIAL_SEEDS)
        self.assertEqual(len(set(names)), len(names))

    def test_the_groups_are_the_trial_s_channels_and_its_advertising_total_is_kept(self):
        for kind in synthetic.TRIAL_KINDS:
            base, d = synthetic.trial(kind, "small", 1), synthetic.layered_trial(kind, "small", 1)
            t = len(d["kpi"])
            np.testing.assert_allclose(d["spend"].reshape(t, 3, 2).sum(axis=2), base["spend"], rtol=0, atol=1e-9)
            self.assertEqual(d["group_of"], [0, 0, 1, 1, 2, 2])
            total = d["true"]["total_roi"] * d["spend"].sum()
            self.assertAlmostEqual(total, base["contribution"].sum(), delta=1e-9 * total)
            # The KPI moves only by where the advertising lands in time, up to rounding.
            self.assertAlmostEqual(d["kpi"].sum(), base["kpi"].sum(), delta=t)

    def test_the_layers_add_up(self):
        for kind in synthetic.TRIAL_KINDS:
            d = synthetic.layered_trial(kind, "large", 0)
            spend = d["spend"].sum(axis=0)
            contrib = np.array(d["true"]["media_roi"]) * spend
            groups = contrib.reshape(3, 2).sum(axis=1) / spend.reshape(3, 2).sum(axis=1)
            np.testing.assert_allclose(groups, d["true"]["group_roi"], rtol=1e-12)
            self.assertAlmostEqual(contrib.sum() / spend.sum(), d["true"]["total_roi"], delta=1e-12 * d["true"]["total_roi"])
            roi = d["true"]["media_roi"]
            for g in range(3):
                self.assertAlmostEqual(roi[2 * g] / roi[2 * g + 1], synthetic.LAYER_ROI_RATIO, delta=1e-12)

    def test_a_layered_trial_is_the_same_every_time(self):
        a, b = synthetic.layered_trial("growing", "large", 3), synthetic.layered_trial("growing", "large", 3)
        np.testing.assert_array_equal(a["spend"], b["spend"])
        self.assertEqual(a["true"], b["true"])


class VolumeTrials(unittest.TestCase):
    """The datasets bench/decisions/data_volume.mjs measures the data-volume rule on (synthetic.volume_trial)."""

    def test_every_type_effect_size_and_seed_is_there_once(self):
        names = [d["name"] for d in synthetic.volume_trials()]
        self.assertEqual(len(names), len(synthetic.VOLUME_KINDS) * len(synthetic.TRIAL_EFFECTS) * len(synthetic.VOLUME_GROUPS) * synthetic.TRIAL_SEEDS)
        self.assertEqual(len(set(names)), len(names))

    def test_two_years_of_weeks_with_two_media_per_group(self):
        for groups in synthetic.VOLUME_GROUPS:
            d = synthetic.volume_trial("seasonal_flat", "large", groups, 2)
            self.assertEqual(d["spend"].shape, (synthetic.VOLUME_PERIODS, 2 * groups))
            self.assertEqual(len(d["kpi"]), synthetic.VOLUME_PERIODS)
            self.assertEqual(d["group_of"], [g for g in range(groups) for _ in synthetic.LAYER_MEDIA])
            self.assertEqual(len(d["true"]["group_roi"]), groups)

    def test_the_layers_add_up_and_the_share_is_the_effect_s(self):
        for groups in synthetic.VOLUME_GROUPS:
            d = synthetic.volume_trial("growing", "small", groups, 0)
            spend = d["spend"].sum(axis=0)
            contrib = np.array(d["true"]["media_roi"]) * spend
            np.testing.assert_allclose(contrib.reshape(groups, 2).sum(axis=1) / spend.reshape(groups, 2).sum(axis=1), d["true"]["group_roi"], rtol=1e-12)
            self.assertAlmostEqual(contrib.sum() / spend.sum(), d["true"]["total_roi"], delta=1e-12 * d["true"]["total_roi"])
            self.assertAlmostEqual(contrib.sum() / d["kpi"].sum(), synthetic.TRIAL_EFFECTS["small"], delta=0.005)

    def test_a_volume_trial_is_the_same_every_time_and_differs_by_seed(self):
        a, b = synthetic.volume_trial("count", "large", 2, 1), synthetic.volume_trial("count", "large", 2, 1)
        np.testing.assert_array_equal(a["spend"], b["spend"])
        np.testing.assert_array_equal(a["kpi"], b["kpi"])
        self.assertFalse(np.array_equal(a["kpi"], synthetic.volume_trial("count", "large", 2, 2)["kpi"]))


class EventTrials(unittest.TestCase):
    """The datasets bench/decisions/event.mjs measures the evaluation of an event on (synthetic.event_trial)."""

    def test_every_type_lift_and_seed_is_there_once(self):
        names = [d["name"] for d in synthetic.event_trials()]
        self.assertEqual(len(names), len(synthetic.EVENT_KINDS) * len(synthetic.EVENT_LIFTS) * synthetic.EVENT_SEEDS)
        self.assertEqual(len(set(names)), len(names))

    def test_the_history_ends_the_day_before_the_event(self):
        for kind, spec in synthetic.EVENT_KINDS.items():
            d = synthetic.event_trial(kind, "small", 0)
            s = spec["history"]
            self.assertEqual(len(d["kpi"]), s + synthetic.EVENT_LENGTH + synthetic.EVENT_AFTER)
            self.assertEqual(d["dates"][s], synthetic.EVENT_START.isoformat())
            self.assertEqual(d["event"], {"start": s, "length": synthetic.EVENT_LENGTH, "truth": d["event"]["truth"]})
            for w in d["windows"]:
                self.assertGreaterEqual(w["start"], synthetic.EVENT_MIN_HISTORY)
                self.assertLessEqual(w["start"] + w["length"], s)
                self.assertFalse(any(e["start"] < w["start"] + w["length"] and w["start"] < e["start"] + e["length"] for e in d["declared"]))

    def test_the_truth_grows_with_the_lift(self):
        truths = [synthetic.event_trial("no_ad_boost", lift, 1)["event"]["truth"] for lift in synthetic.EVENT_LIFTS]
        self.assertGreater(truths[0], truths[1])
        self.assertGreater(truths[1], truths[2])
        # Without a lift or more advertising, the KPI expected is the baseline's, up to the
        # flights of the window against the pace of the advertising before it.
        self.assertAlmostEqual(truths[2], 1.0, delta=0.05)

    def test_without_a_lift_the_truth_is_the_extra_advertising(self):
        boosted = synthetic.event_trial("base", "none", 1)["event"]["truth"]
        self.assertGreater(boosted, 1.0)
        self.assertLess(boosted, 1.0 + synthetic._EVENT_AD_SHARE)

    def test_undeclared_events_stay_clear_of_the_others(self):
        d = synthetic.event_trial("undeclared", "large", 2)
        events = sorted(d["true"]["events"], key=lambda e: e["start"])
        self.assertEqual(sum(not e["declared"] and not e["main"] for e in events), synthetic.EVENT_KINDS["undeclared"]["undeclared"])
        for a, b in zip(events, events[1:]):
            self.assertLessEqual(a["start"] + a["length"], b["start"])

    def test_the_check_windows_are_the_latest_with_a_year_before_them_and_clear_of_declared_events(self):
        for kind in synthetic.EVENT_KINDS:
            d = synthetic.event_trial(kind, "none", 0)
            for c in d["checks"]:
                self.assertGreaterEqual(c["start"], 365)
                self.assertLessEqual(c["start"] + c["length"], d["event"]["start"])

    def test_a_shift_of_the_level_and_an_event_nobody_declared_just_before(self):
        flat, shifted = synthetic.event_trial("base", "none", 0), synthetic.event_trial("level_shift", "none", 0)
        s = shifted["event"]["start"]
        spec = synthetic.EVENT_KINDS["level_shift"]
        self.assertAlmostEqual(np.mean(shifted["kpi"][s - spec["shift_before"] : s]) / np.mean(shifted["kpi"][s - 2 * spec["shift_before"] : s - spec["shift_before"]]), 1.25, delta=0.1)
        near = synthetic.event_trial("undeclared_near", "none", 0)
        events = [e for e in near["true"]["events"] if not e["declared"] and not e["main"]]
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0]["start"] + events[0]["length"], s - synthetic.EVENT_KINDS["undeclared_near"]["near"])
        self.assertEqual(len(flat["kpi"]), len(shifted["kpi"]))

    def test_the_noisy_types_jump_around_the_same_expected_kpi(self):
        names = [d["name"] for d in synthetic.event_noisy_trials()]
        self.assertEqual(len(names), len(synthetic.EVENT_NOISY_KINDS) * len(synthetic.EVENT_LIFTS) * synthetic.EVENT_SEEDS)
        self.assertEqual(len(set(names)), len(names))
        self.assertFalse(set(synthetic.EVENT_NOISY_KINDS) & set(synthetic.EVENT_KINDS))
        base = synthetic.event_trial("base", "none", 0)
        s = base["event"]["start"]
        for kind, spec in synthetic.EVENT_NOISY_KINDS.items():
            d = synthetic.event_trial(kind, "none", 0)
            self.assertEqual(len(d["kpi"]), len(base["kpi"]))
            self.assertTrue(np.all(d["kpi"] >= 0.0))
            self.assertEqual(len(d["checks"]), 4)
            # The noise is a factor of mean 1: the level stays, the days spread by `noise`.
            quiet = slice(0, s - 60)
            self.assertAlmostEqual(np.mean(d["kpi"][quiet]) / np.mean(base["kpi"][quiet]), 1.0, delta=0.1)
            ratio = np.log(d["kpi"][quiet]) - np.log(base["kpi"][quiet])
            self.assertAlmostEqual(np.std(ratio), spec["noise"], delta=0.15 * spec["noise"] + 0.07)
        plain, shifted = synthetic.event_trial("noise_30", "large", 1), synthetic.event_trial("noise_30_shift", "large", 1)
        self.assertGreater(plain["event"]["truth"], 2.0)
        self.assertAlmostEqual(shifted["event"]["truth"], plain["event"]["truth"], delta=0.15)

    def test_an_event_trial_is_the_same_every_time(self):
        a, b = synthetic.event_trial("history_182", "small", 1), synthetic.event_trial("history_182", "small", 1)
        np.testing.assert_array_equal(a["kpi"], b["kpi"])
        self.assertEqual(a["windows"], b["windows"])


class CurveTruth(unittest.TestCase):
    """The true response curve of a trial over a set of periods (synthetic.curve_truth)."""

    def test_the_curve_is_nothing_at_zero_the_contribution_over_all_and_the_span_at_one(self):
        d = synthetic.trial("seasonal_spend", "large", 0)
        t = len(d["kpi"])
        whole = synthetic.curve_truth(d, range(t), [0.0, 1.0])
        for c, (zero, one) in enumerate(whole):
            self.assertEqual(zero, 0.0)
            self.assertAlmostEqual(one, float(d["contribution"][:, c].sum()), delta=1e-9 * one)
        span = synthetic.span_truth(d, [(20, 6)])[0]["channels"]
        for c, (zero, one) in enumerate(synthetic.curve_truth(d, range(20, 26), [0.0, 1.0])):
            self.assertAlmostEqual(one, span[c]["activity"], delta=1e-9 * max(1.0, abs(one)))

    def test_the_curve_grows_and_bends_and_periods_apart_do_not_add_up(self):
        d = synthetic.trial("no_season", "large", 0)
        ms = [0.0, 0.5, 1.0, 1.5, 2.0, 3.0]
        for curve in synthetic.curve_truth(d, [10, 11, 12, 40, 41], ms):
            steps = np.diff(curve) / np.diff(ms)
            self.assertTrue((steps >= 0).all() and (np.diff(steps) <= 1e-9).all(), curve)
        # Two sets at once are not each on its own, added: carryover and saturation overlap.
        a = synthetic.curve_truth(d, [10, 11], [2.0])
        b = synthetic.curve_truth(d, [12, 13], [2.0])
        ab = synthetic.curve_truth(d, [10, 11, 12, 13], [2.0])
        for c in range(len(ab)):
            if ab[c][0] > 0.0:
                self.assertGreater(abs(ab[c][0] - a[c][0] - b[c][0]), 1e-3 * ab[c][0])


class KpiLikeControls(unittest.TestCase):
    """A control that is the KPI again (synthetic.kpi_like_control, control_measures)."""

    def test_the_control_follows_the_kpi_as_closely_as_asked_and_the_same_every_time(self):
        d = synthetic.trial("seasonal_flat", "large", 0)
        for r in synthetic.KPI_LIKE_CORRELATIONS:
            x = synthetic.kpi_like_control(d["kpi"], r, 0)
            np.testing.assert_array_equal(x, synthetic.kpi_like_control(d["kpi"], r, 0))
            self.assertTrue((x >= 0).all())
            self.assertAlmostEqual(float(np.corrcoef(d["kpi"], x)[0, 1]), r, delta=0.05)
        self.assertFalse(np.array_equal(synthetic.kpi_like_control(d["kpi"], 0.9, 0), synthetic.kpi_like_control(d["kpi"], 0.9, 1)))

    def test_the_measures_of_the_kpi_itself_are_one_and_of_a_constant_not_a_number(self):
        d = synthetic.trial("no_season", "small", 0)
        same = synthetic.control_measures(d["kpi"], d["kpi"], d["periods_per_year"])
        for m in ("level", "log", "change", "rest"):
            self.assertAlmostEqual(same[m], 1.0, delta=1e-12)
        flat = synthetic.control_measures(d["kpi"], np.ones(len(d["kpi"])), d["periods_per_year"])
        self.assertTrue(math.isnan(flat["level"]) and math.isnan(flat["change"]))
        e = synthetic.event_trial("base", "none", 0)
        days = synthetic.control_measures(e["kpi"], e["kpi"] * 2.0, 365.25, 3)
        self.assertAlmostEqual(days["rest"], 1.0, delta=1e-9)

    def test_an_unrelated_control_is_reproducible_and_far_from_the_kpi(self):
        d = synthetic.event_trial("base", "large", 0)
        for season in (0.0, 0.3):
            x = synthetic.unrelated_control(len(d["kpi"]), 0, season)
            np.testing.assert_array_equal(x, synthetic.unrelated_control(len(d["kpi"]), 0, season))
            self.assertLess(abs(np.corrcoef(x, d["kpi"])[0, 1]), 0.5)
        self.assertFalse(np.array_equal(synthetic.unrelated_control(100, 0), synthetic.unrelated_control(100, 1)))

    def test_a_control_correlated_with_the_kpi_from_the_threshold_on_is_kpi_like(self):
        self.assertEqual(reliability.KPI_LIKE_CORRELATION, 0.95)
        kpi = np.array([10.0, 12.0, 9.0, 15.0, 11.0, 14.0])
        noise = np.array([0.3, -0.2, 0.1, -0.4, 0.2, 0.0])
        controls = [kpi, 2.0 * kpi + 1.0, kpi + noise, -kpi, np.full(6, 4.0), np.array([1.0, 0, 1, 0, 1, 0])]
        r = reliability.control_correlations(kpi, controls)
        self.assertAlmostEqual(r[0], 1.0, delta=1e-12)
        self.assertAlmostEqual(r[3], -1.0, delta=1e-12)
        self.assertTrue(math.isnan(r[4]))
        self.assertEqual(reliability.kpi_like_controls(kpi, controls), [k for k in (0, 1, 2) if r[k] >= 0.95])
        self.assertEqual(reliability.kpi_like_controls(kpi, controls)[:2], [0, 1])
        self.assertEqual(reliability.control_flags(kpi, controls), ["kpi_like_control"])
        self.assertEqual(reliability.control_flags(kpi, controls[3:]), [])
        self.assertEqual(reliability.control_flags(kpi, []), [])
        self.assertIn("kpi_like_control", reliability.LOW_FLAGS)
        self.assertEqual(reliability.label("high", ["kpi_like_control"]), "low")

    def test_the_golden_of_the_controls(self):
        g = golden("controls.json")
        self.assertEqual(g["threshold"], reliability.KPI_LIKE_CORRELATION)
        for case in g["cases"]:
            got = reliability.control_correlations(case["kpi"], case["controls"])
            for a, b in zip(got, case["correlations"], strict=True):
                if b is None:
                    self.assertTrue(math.isnan(a))
                else:
                    self.assertAlmostEqual(a, b, delta=1e-12)
            self.assertEqual(reliability.kpi_like_controls(case["kpi"], case["controls"]), case["kpi_like"])
            self.assertEqual(reliability.control_flags(case["kpi"], case["controls"]), case["flags"])
        weekly = g["cases"][0]
        # The KPI plus noise at 0.999 and 0.99, and the KPI itself; not at 0.95 here (0.945), nor
        # the true peaks, a constant or the KPI upside down.
        self.assertEqual(weekly["kpi_like"], [0, 1, 8])


if __name__ == "__main__":
    unittest.main()
