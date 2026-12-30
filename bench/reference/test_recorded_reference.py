"""Checks of a KPI with periods without a record (MODEL.md "Periods without a record")."""

from __future__ import annotations

import json
import math
import unittest

import numpy as np

import dataset_files
import geo_reference as geo
import goldens_geo
import goldens_recorded
import model_reference as model
import post_reference as post
import reliability_reference as reliability
import synthetic
from dataset_models import geo_model_data, model_data, with_gaps
from goldens_common import draws_near_start
from reference_testing import assert_same, finite_differences, golden
from synthetic_geo import geo_small

try:
    import pymc_model
except ImportError:
    pymc_model = None

WEEKS = 156
EVERY = [True] * WEEKS


def gapped(make=synthetic.weekly_mixed) -> dict:
    return with_gaps(make(), goldens_recorded.GAPS)


class Density(unittest.TestCase):
    def test_every_period_recorded_changes_no_bit(self):
        dataset = synthetic.weekly_mixed()
        plain, data = model_data(dataset), model_data({**dataset, "recorded": EVERY})
        self.assertEqual((plain.y_mean, plain.y_std, plain.kpi_total), (data.y_mean, data.y_std, data.kpi_total))
        for theta in draws_near_start(np.random.default_rng(1), data, 3):
            (lp, grad), (want, want_grad) = model.logp_and_grad(theta, data), model.logp_and_grad(theta, plain)
            self.assertEqual(lp, want)
            np.testing.assert_array_equal(grad, want_grad)

    def test_the_likelihood_and_the_scales_are_those_of_the_recorded_periods(self):
        dataset = gapped()
        data, known = model_data(dataset), dataset["recorded"]
        kpi = dataset["kpi"][known]
        self.assertEqual((data.y_mean, data.y_std), (float(kpi.mean()), float(kpi.std())))
        self.assertEqual(data.n_recorded, 131)
        self.assertAlmostEqual(data.kpi_total, WEEKS * float(kpi.mean()), delta=1e-9 * data.kpi_total)
        a, b = draws_near_start(np.random.default_rng(2), data, 2)
        one = model.logp_and_grad(a, data)[0]
        # What the recorded periods add: the density of theirs less that of a model with one fewer.
        t = int(np.flatnonzero(known)[-1])
        fewer = model_data(dataset)
        fewer.recorded = known.copy()
        fewer.recorded[t] = False
        baseline, contrib = post.decompose(a, data)
        sigma = math.exp(a[-1])
        z = (dataset["kpi"][t] - baseline[t] - contrib[t].sum()) / data.y_std / sigma
        added = -0.5 * z * z - math.log(sigma) - 0.5 * math.log(2.0 * math.pi)
        self.assertAlmostEqual(one - model.logp_and_grad(a, fewer)[0], added, delta=1e-9)

    def test_gradient_matches_finite_differences(self):
        data = model_data(gapped())
        for theta in draws_near_start(np.random.default_rng(3), data, 2):
            grad = model.logp_and_grad(theta, data)[1]
            np.testing.assert_allclose(grad, finite_differences(theta, data), rtol=1e-5, atol=1e-5)

    @unittest.skipIf(pymc_model is None, "pymc is not installed")
    def test_logp_and_gradient_match_pymc(self):
        data = model_data(gapped(synthetic.weekly_3ch))
        pm_model = pymc_model.build(data)
        for theta in draws_near_start(np.random.default_rng(4), data, 3):
            lp, grad = model.logp_and_grad(theta, data)
            lp_pymc, grad_pymc = pymc_model.logp_and_grad(pm_model, theta, data)
            self.assertAlmostEqual(lp, lp_pymc, delta=1e-9 * max(1.0, abs(lp_pymc)))
            np.testing.assert_allclose(grad, grad_pymc, rtol=1e-8, atol=1e-8)

    def test_what_cannot_be_a_record_is_refused(self):
        dataset = synthetic.weekly_3ch()
        for recorded in (EVERY[1:], [False] * WEEKS):
            with self.assertRaisesRegex(ValueError, "recorded"):
                model_data({**dataset, "recorded": recorded})
        with self.assertRaises(ValueError):  # the KPI of the gaps without saying where they are
            model_data({**gapped(), "recorded": None})
        flat = {**dataset, "kpi": np.where(np.arange(WEEKS) < 80, 5.0, dataset["kpi"]), "recorded": np.arange(WEEKS) < 80}
        with self.assertRaisesRegex(ValueError, "constant"):
            model_data(flat)
        geos = geo_small()
        for recorded in ([True] * 103, [False] * 104):
            with self.assertRaisesRegex(ValueError, "recorded"):
                geo_model_data({**geos, "recorded": recorded})
        with self.assertRaises(ValueError):
            geo_model_data({**gapped_geos(), "recorded": None})


def gapped_geos() -> dict:
    return with_gaps(geo_small(), goldens_recorded.GEO_GAPS)


class Geos(unittest.TestCase):
    def test_every_period_recorded_changes_no_bit(self):
        dataset = geo_small()
        plain, data = geo_model_data(dataset), geo_model_data({**dataset, "recorded": [True] * 104})
        self.assertEqual((plain.y_mean, plain.y_std, plain.kpi_total), (data.y_mean, data.y_std, data.kpi_total))
        theta = draws_near_start(np.random.default_rng(1), data, 1)[0]
        (lp, grad), (want, want_grad) = geo.logp_and_grad(theta, data), geo.logp_and_grad(theta, plain)
        self.assertEqual(lp, want)
        np.testing.assert_array_equal(grad, want_grad)
        self.assertEqual(goldens_geo.geo_data_flags(dataset, data), goldens_geo.geo_data_flags(dataset, plain))

    def test_the_scales_are_those_of_the_recorded_periods(self):
        dataset = gapped_geos()
        data = geo_model_data(dataset)
        kpi = dataset["kpi"][:, dataset["recorded"]]
        per_capita = kpi / dataset["population"][:, None]
        self.assertEqual(data.n_recorded, 81)
        np.testing.assert_allclose([data.y_mean, data.y_std], [per_capita.mean(), per_capita.std()], rtol=1e-12)
        self.assertAlmostEqual(data.kpi_total, 104 / 81 * kpi.sum(), delta=1e-9 * data.kpi_total)

    def test_a_period_adds_the_density_of_every_geo(self):
        dataset = gapped_geos()
        for per_geo in (False, True):
            data = geo_model_data(dataset, sigma_per_geo=per_geo)
            theta = draws_near_start(np.random.default_rng(2), data, 1)[0]
            fewer = geo_model_data(dataset, sigma_per_geo=per_geo)
            t = int(np.flatnonzero(data.recorded)[-1])
            fewer.recorded = data.recorded.copy()
            fewer.recorded[t] = False
            fit = geo.baseline(theta, data)[:, t] + geo.contributions(theta, data)[:, t].sum(axis=1)
            sigma = np.broadcast_to(geo.constrain(theta, data)["sigma"], (data.n_geos,))
            z = (dataset["kpi"][:, t] - fit) / data.population / data.y_std / sigma
            added = np.sum(-0.5 * z * z - np.log(sigma) - 0.5 * math.log(2.0 * math.pi))
            self.assertAlmostEqual(geo.logp_and_grad(theta, data)[0] - geo.logp_and_grad(theta, fewer)[0], added, delta=1e-8)

    def test_gradient_matches_finite_differences(self):
        for per_geo in (False, True):
            data = geo_model_data(gapped_geos(), sigma_per_geo=per_geo)
            theta = draws_near_start(np.random.default_rng(3), data, 1)[0]
            np.testing.assert_allclose(geo.logp_and_grad(theta, data)[1], finite_differences(theta, data), rtol=1e-5, atol=1e-5)

    @unittest.skipIf(pymc_model is None, "pymc is not installed")
    def test_logp_and_gradient_match_pymc(self):
        data = geo_model_data(gapped_geos())
        pm_model = pymc_model.build_geo(data)
        theta = draws_near_start(np.random.default_rng(4), data, 1)[0]
        lp, grad = geo.logp_and_grad(theta, data)
        lp_pymc, grad_pymc = pymc_model.logp_and_grad(pm_model, theta, data)
        self.assertAlmostEqual(lp, lp_pymc, delta=1e-9 * max(1.0, abs(lp_pymc)))
        np.testing.assert_allclose(grad, grad_pymc, rtol=1e-8, atol=1e-8)

    def test_the_labels_do_not_read_a_period_without_a_record(self):
        dataset = gapped_geos()
        want = goldens_geo.geo_data_flags(dataset, geo_model_data(dataset))
        data = geo_model_data(dataset)
        lost = ~dataset["recorded"]
        data.media = data.media.copy()
        for c in np.flatnonzero(~data.national):
            data.by_geo(data.media[:, c])[:, lost] = 1.0e6
        moved = {**dataset, "media": [np.where(lost, 1.0e9, x) for x in dataset["media"]]}
        self.assertEqual(goldens_geo.geo_data_flags(moved, data), want)
        full = goldens_geo.geo_data_flags(geo_small(), geo_model_data(geo_small()))
        tv = -1  # national: its points are the periods alone
        ratio = want["channels"][tv]["points_per_effect"] / full["channels"][tv]["points_per_effect"]
        self.assertAlmostEqual(ratio, 81 / 104, places=12)


class Results(unittest.TestCase):
    def test_a_span_has_the_kpi_and_the_share_of_its_recorded_periods(self):
        dataset = gapped()
        data = model_data(dataset)
        draws = draws_near_start(np.random.default_rng(5), data, 1)
        contrib = post.decompose(draws[0], data)[1]
        partly, none, whole = post.spans(draws, data, dataset["kpi"], dataset["spend"], [(50, 10), (58, 6), (0, WEEKS)])
        self.assertAlmostEqual(partly["kpi"], dataset["kpi"][50:57].sum(), delta=1e-6)
        np.testing.assert_allclose(partly["share"]["mean"], contrib[50:57].sum(axis=0) / dataset["kpi"][50:57].sum(), rtol=1e-12)
        np.testing.assert_allclose(partly["contribution"]["mean"], contrib[50:60].sum(axis=0), rtol=1e-12)
        self.assertTrue(np.isnan(none["kpi"]))
        self.assertTrue(np.isnan(none["share"]["mean"]).all())
        np.testing.assert_allclose(whole["contribution"]["mean"], contrib.sum(axis=0), rtol=1e-12)

    def test_the_holdout_starts_at_a_recorded_period(self):
        self.assertEqual(post.holdout_length(gapped()["recorded"]), 20)  # 14 recorded and 6 after them
        self.assertEqual(post.holdout_length([True] * 5 + [False] * 5), 6)
        self.assertEqual(post.holdout_length([True] * 10 + [False] * 3 + [True]), 4 + 1)


class Inputs(unittest.TestCase):
    def test_every_period_recorded_changes_no_bit(self):
        dataset = synthetic.weekly_mixed()
        kpi, x, period = dataset["kpi"], dataset["media"], 52.1775
        self.assertEqual(reliability.data_flags(x, 9, kpi, period), reliability.data_flags(x, 9, kpi, period, EVERY))
        self.assertEqual(reliability.recurring_peaks(kpi, period), reliability.recurring_peaks(kpi, period, EVERY))

    def test_what_lies_in_a_period_without_a_record_is_not_read(self):
        dataset = gapped()
        recorded, x = dataset["recorded"], dataset["media"]
        moved = np.where(recorded[:, None], x, 1.0e9)
        noise = np.where(recorded, dataset["kpi"], -7.0)
        self.assertEqual(
            reliability.data_flags(x, 9, dataset["kpi"], 52.1775, recorded), reliability.data_flags(moved, 9, noise, 52.1775, recorded)
        )

    def test_a_season_needs_its_bins_twice(self):
        x = [1.0, 5.0, 2.0, 9.0] * 3
        self.assertAlmostEqual(reliability.calendar_share(x, 4.0), 1.0)
        both = [t % 4 < 2 for t in range(12)]
        self.assertAlmostEqual(reliability.calendar_share(x, 4.0, both), 1.0)
        once = [t < 4 or t == 5 for t in range(12)]
        self.assertTrue(math.isnan(reliability.calendar_share(x, 4.0, once)))
        self.assertIn("season_unchecked", reliability.data_flags(np.array([x]).T, 1, x, 4.0, once)["channels"][0]["flags"])
        # Bins 0 and 1 with three periods each: SSR over T_R - P_R = 4, SST over T_R - 1 = 5.
        y = [1.0, 5.0, 0.0, 0.0, 2.0, 6.0, 0.0, 0.0, 3.0, 4.0, 0.0, 0.0]
        self.assertAlmostEqual(reliability.calendar_share(y, 4.0, both), 1.0 - (4.0 / 4.0) / (17.5 / 5.0))

    def test_a_pair_of_years_is_read_where_both_have_a_record(self):
        x, kpi = [1.0, 2.0, 4.0, 3.0, 5.0, 1.0], [2.0, 1.0, 5.0, 1.0, 3.0, 0.0]
        recorded = [True, True, True, True, True, False]
        self.assertAlmostEqual(reliability.season_correlation(x, kpi, 3.0, recorded), (1.0 - 1.0) / 2.0)
        self.assertTrue(math.isnan(reliability.season_correlation(x, kpi, 3.0, [True, True, True, True, False, False])))

    def test_a_peak_is_recorded_twice(self):
        peaks = goldens_recorded.inputs(gapped())["peaks"]
        self.assertEqual([tuple(run) for run in peaks], [(9, 1), (20, 1)])


class Goldens(unittest.TestCase):
    def test_the_golden_is_current(self):
        got = json.loads(json.dumps(goldens_recorded.recorded_golden(), default=lambda x: x.tolist()))
        want = golden("recorded.json")
        for name, quick in want["quick"].items():
            for estimate in (got["quick"][name], quick):  # the mode is found within its own tolerance
                estimate["theta"], estimate["logp"] = np.round(estimate["theta"], 2).tolist(), round(estimate["logp"], 5)
                del estimate["path"][5:], estimate["iterations"], estimate["evaluations"]
        assert_same(self, got, want, "recorded.json")

    def test_the_posterior_is_usable(self):
        for name, entry in golden("posterior_recorded.json").items():
            self.assertEqual(entry["divergences"], 0, name)
            self.assertTrue(all(s["rhat"] < 1.01 and s["ess_bulk"] > 1000 for s in entry["unconstrained"]), name)

    def test_the_file_holds_the_values_of_the_generator(self):
        rows = dataset_files.csv_file(goldens_recorded.GAPPED_FUNNEL).read_text().splitlines()
        self.assertEqual(rows, goldens_recorded.gapped_funnel_rows())
        self.assertEqual(sum(",," in row for row in rows), 25)


if __name__ == "__main__":
    unittest.main()
