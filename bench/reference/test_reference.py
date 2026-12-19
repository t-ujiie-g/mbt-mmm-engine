"""Checks of the reference implementation. Run: python3 -m unittest -v (in bench/reference/).

The PyMC comparison is skipped when pymc is not installed.
"""

from __future__ import annotations

import csv
import datetime as dt
import json
import math
import unittest
from pathlib import Path

import numpy as np

import make_fixtures
import mmm_reference as ref
import synthetic

try:
    import pymc_model
except ImportError:
    pymc_model = None


BENCH = Path(__file__).resolve().parent.parent


def golden(name: str):
    return json.loads((BENCH / "golden" / name).read_text())


def fixture(dataset: dict) -> dict:
    """The dataset parsed back from its committed CSV, as the engine reads it."""
    with (BENCH / "fixtures" / "synthetic" / f"{dataset['name']}.csv").open() as f:
        rows = list(csv.DictReader(f))
    out = dict(dataset)
    out["dates"] = [r["date"] for r in rows]
    out["kpi"] = np.array([float(r["kpi"]) for r in rows])
    out["spend"] = np.array([[float(r[c]) for c in dataset["channels"]] for r in rows])
    out["controls"] = {k: np.array([float(r[k]) for r in rows]) for k in dataset["controls"]}
    return out


def model_data(dataset: dict) -> ref.ModelData:
    base, _ = synthetic.base_design(dataset)
    return ref.build_model_data(dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"])


def random_theta(rng: np.random.Generator, data: ref.ModelData) -> np.ndarray:
    c, k = data.n_channels, data.n_base
    return np.concatenate(
        [
            rng.normal(0.2, 0.5, c),
            rng.normal(0.0, 1.0, c),
            rng.normal(-2.0, 1.0, c),
            rng.normal(0.0, 0.5, k),
            rng.normal(-0.5, 0.3, 1),
        ]
    )


class Transforms(unittest.TestCase):
    def test_adstock_of_a_constant_is_the_constant_after_max_lag(self):
        a = ref.adstock(np.full(30, 7.0), 0.6)
        np.testing.assert_allclose(a[ref.MAX_LAG :], 7.0, rtol=1e-14)
        self.assertLess(a[0], 7.0)

    def test_adstock_with_alpha_near_zero_is_the_input(self):
        x = np.arange(20, dtype=np.float64)
        np.testing.assert_allclose(ref.adstock(x, 1e-12), x, atol=1e-9)

    def test_adstock_derivative_matches_finite_differences(self):
        x = np.random.default_rng(1).lognormal(0.0, 1.0, 40)
        for alpha in (0.05, 0.4, 0.9):
            step = 1e-6
            numeric = (ref.adstock(x, alpha + step) - ref.adstock(x, alpha - step)) / (2 * step)
            np.testing.assert_allclose(ref.adstock_dalpha(x, alpha), numeric, rtol=1e-7, atol=1e-9)

    def test_knot_rows_sum_to_one(self):
        for n_knots in (1, 2, 4, 9):
            w = ref.knot_design(53, n_knots)
            np.testing.assert_allclose(w.sum(axis=1), 1.0, rtol=1e-14)
            self.assertEqual(w[0, 0], 1.0)
            self.assertAlmostEqual(w[-1, -1], 1.0, places=14)

    def test_scale_media_uses_the_median_of_non_zero_values(self):
        spend = np.array([[0.0, 4.0], [2.0, 0.0], [6.0, 8.0], [0.0, 0.0]])
        scaled, medians = ref.scale_media(spend)
        np.testing.assert_allclose(medians, [4.0, 6.0])
        np.testing.assert_allclose(scaled[2], [1.5, 8.0 / 6.0])

    def test_constrain_inverts_unconstrain(self):
        data = model_data(synthetic.weekly_3ch())
        b = np.linspace(-0.2, 0.3, data.n_base)
        theta = ref.unconstrain([2.0, 0.5, 1.1], [0.3, 0.8, 0.5], [0.5, 4.0, 9.0], b, 0.7, data)
        p = ref.constrain(theta, data)
        np.testing.assert_allclose(p["roi"], [2.0, 0.5, 1.1])
        np.testing.assert_allclose(p["effect"], [2.0, 0.5, 1.1])
        np.testing.assert_allclose(p["alpha"], [0.3, 0.8, 0.5])
        np.testing.assert_allclose(p["ec"], [0.5, 4.0, 9.0])
        np.testing.assert_allclose(p["b"], b)
        np.testing.assert_allclose(p["sigma"], [0.7])
        np.testing.assert_allclose(p["slope"], 1.0)


class Model(unittest.TestCase):
    def test_gradient_matches_finite_differences(self):
        for make in (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short):
            data = model_data(make())
            rng = np.random.default_rng(7)
            for _ in range(5):
                theta = random_theta(rng, data)
                _, grad = ref.logp_and_grad(theta, data)
                numeric = np.empty_like(theta)
                for i in range(theta.size):
                    step = 1e-6 * max(1.0, abs(theta[i]))
                    up, down = theta.copy(), theta.copy()
                    up[i] += step
                    down[i] -= step
                    numeric[i] = (ref.logp_and_grad(up, data)[0] - ref.logp_and_grad(down, data)[0]) / (2 * step)
                np.testing.assert_allclose(grad, numeric, rtol=2e-6, atol=1e-6)

    def test_a_seasonal_prior_that_shrinks_with_order(self):
        config = {"n_knots": 2, "fourier_order": 3, "season_sd": 0.5, "season_power": 2.0}
        np.testing.assert_allclose(
            ref.coef_sd(config, 8), [5.0, 5.0, 0.5, 0.5, 0.125, 0.125, 0.5 / 9, 0.5 / 9], rtol=1e-15
        )
        flat = {"n_knots": 2, "fourier_order": 3, "season_sd": ref.COEF_SD, "season_power": 0.0}
        self.assertTrue(np.all(ref.coef_sd(flat, 9) == ref.COEF_SD))
        for bad in ({"season_sd": 0.0}, {"season_sd": math.inf}, {"season_power": -1.0}, {"season_power": math.nan}):
            with self.assertRaises(ValueError):
                ref.coef_sd({**config, **bad}, 8)
        with self.assertRaises(ValueError):
            ref.coef_sd(config, 7)

        dataset = synthetic.weekly_3ch()
        dataset["config"] = {**dataset["config"], "fourier_order": 6, "season_sd": 0.5, "season_power": 1.0}
        data = synthetic.model_data(dataset)
        default = model_data(dataset)
        rng = np.random.default_rng(11)
        theta = random_theta(rng, data)
        b = ref.constrain(theta, data)["b"]
        lp, grad = ref.logp_and_grad(theta, data)
        lp0, grad0 = ref.logp_and_grad(theta, default)
        prior = lambda sd: float(np.sum(-0.5 * (b / sd) ** 2 - np.log(sd) - 0.5 * math.log(2 * math.pi)))
        self.assertAlmostEqual(lp - lp0, prior(data.coef_sd) - prior(np.full(b.size, ref.COEF_SD)), places=9)
        numeric = np.empty_like(theta)
        for i in range(theta.size):
            step = 1e-6 * max(1.0, abs(theta[i]))
            up, down = theta.copy(), theta.copy()
            up[i] += step
            down[i] -= step
            numeric[i] = (ref.logp_and_grad(up, data)[0] - ref.logp_and_grad(down, data)[0]) / (2 * step)
        np.testing.assert_allclose(grad, numeric, rtol=2e-6, atol=1e-6)
        self.assertFalse(np.allclose(grad, grad0))
        with self.assertRaises(ValueError):
            ref.build_model_data(dataset["kpi"], dataset["spend"], synthetic.base_design(dataset)[0], 8, coef_sd=np.ones(3))

    def test_the_log_rois_of_a_group_share_a_correlated_prior(self):
        rng = np.random.default_rng(13)
        # The density of one group against the multivariate normal written out.
        x, mu, sd = rng.normal(0.0, 1.0, 3), np.array([0.2, 0.5, -0.1]), np.array([0.9, 0.4, 1.3])
        for rho in (0.0, 0.3, 0.9):
            cov = np.outer(sd, sd) * ((1.0 - rho) * np.eye(3) + rho)
            _, logdet = np.linalg.slogdet(cov)
            d = x - mu
            expected = -0.5 * float(d @ np.linalg.solve(cov, d)) - 0.5 * logdet - 1.5 * math.log(2 * math.pi)
            lp, grad = ref.group_roi_prior(x, mu, sd, rho)
            self.assertAlmostEqual(lp, expected, places=12)
            np.testing.assert_allclose(grad, -np.linalg.solve(cov, d), rtol=1e-12, atol=1e-14)

        dataset = synthetic.weekly_3ch()
        base, _ = synthetic.base_design(dataset)
        build = lambda **more: ref.build_model_data(dataset["kpi"], dataset["spend"], base, 8, **more)
        plain = build()
        theta = random_theta(rng, plain)
        lp0, grad0 = ref.logp_and_grad(theta, plain)
        # rho 0 is the independent prior exactly.
        lp, grad = ref.logp_and_grad(theta, build(group=[0, 0, -1], group_rho=0.0))
        self.assertEqual(lp, lp0)
        np.testing.assert_array_equal(grad, grad0)
        # Two media of one group: only their prior terms change, by the joint density.
        grouped = build(group=[0, 0, -1], group_rho=0.6)
        self.assertEqual(ref.grouped_roi(grouped), [[0, 1]])
        lp, grad = ref.logp_and_grad(theta, grouped)
        x = theta[:2]
        own = float(np.sum(-0.5 * ((x - ref.ROI_MU) / ref.ROI_SD) ** 2 - math.log(ref.ROI_SD) - 0.5 * math.log(2 * math.pi)))
        joint, joint_grad = ref.group_roi_prior(x, np.full(2, ref.ROI_MU), np.full(2, ref.ROI_SD), 0.6)
        self.assertAlmostEqual(lp - lp0, joint - own, places=9)
        np.testing.assert_allclose(grad[2:], grad0[2:], rtol=0, atol=0)
        np.testing.assert_allclose(grad[:2] - grad0[:2], joint_grad + (x - ref.ROI_MU) / ref.ROI_SD**2, rtol=1e-9, atol=1e-12)
        # A group of one, and groups numbered apart, pool nothing more.
        self.assertEqual(ref.grouped_roi(build(group=[0, 1, 1], group_rho=0.6)), [[1, 2]])
        self.assertEqual(ref.grouped_roi(build(group=[3, -1, 1], group_rho=0.6)), [])
        # A share in a group keeps its own prior; the gradient holds with reach and frequency.
        extended = extended_data()
        extended.group, extended.group_rho = np.array([0, 0, 0]), 0.5
        self.assertEqual(ref.grouped_roi(extended), [[0, 1]])
        for data in (grouped, extended):
            point = ref.quick_start(data) + rng.normal(0.0, 0.5, data.n_params)
            _, g = ref.logp_and_grad(point, data)
            numeric = np.empty_like(point)
            for i in range(point.size):
                step = 1e-6 * max(1.0, abs(point[i]))
                up, down = point.copy(), point.copy()
                up[i] += step
                down[i] -= step
                numeric[i] = (ref.logp_and_grad(up, data)[0] - ref.logp_and_grad(down, data)[0]) / (2 * step)
            np.testing.assert_allclose(g, numeric, rtol=2e-6, atol=1e-6)
        for bad in ({"group_rho": -0.1}, {"group_rho": 1.0}, {"group_rho": math.nan}, {"group": [0, 0]}, {"group": [0, -2, 0]}, {"group": [0, 0.5, 0]}):
            with self.assertRaises(ValueError):
                build(**bad)

    def test_quick_estimate_finds_one_mode_from_any_start(self):
        for make in (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short):
            data = model_data(make())
            start = ref.quick_start(data)
            found = ref.quick_estimate(data)
            self.assertIn(found["stop"], ("gradient", "improvement"))
            self.assertGreater(found["logp"], ref.logp_and_grad(start, data)[0])
            self.assertLess(float(np.max(np.abs(ref.logp_and_grad(found["theta"], data)[1]))), 1e-2)
            rng = np.random.default_rng(3)
            for _ in range(5):
                other = ref.quick_estimate(data, start + rng.normal(0.0, 1.0, start.size))
                self.assertAlmostEqual(other["logp"], found["logp"], delta=1e-6)
                np.testing.assert_allclose(other["theta"], found["theta"], rtol=0, atol=1e-3)

    def test_quick_start_is_the_centre_of_the_priors(self):
        data = model_data(synthetic.weekly_3ch())
        p = ref.constrain(ref.quick_start(data), data)
        np.testing.assert_allclose(np.log(p["roi"]), ref.ROI_MU, atol=1e-15)
        np.testing.assert_allclose(p["alpha"], 0.5, atol=1e-15)
        np.testing.assert_allclose(p["ec"], ref.EC_MU, atol=1e-15)
        np.testing.assert_allclose(p["b"], 0.0, atol=0)
        self.assertEqual(float(p["sigma"][0]), 1.0)

    @unittest.skipIf(pymc_model is None, "pymc is not installed")
    def test_logp_and_gradient_match_pymc(self):
        for make in (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short):
            data = model_data(make())
            model = pymc_model.build(data)
            rng = np.random.default_rng(11)
            for _ in range(5):
                theta = random_theta(rng, data)
                lp, grad = ref.logp_and_grad(theta, data)
                lp_pymc, grad_pymc = pymc_model.logp_and_grad(model, theta, data)
                self.assertAlmostEqual(lp, lp_pymc, delta=1e-9 * max(1.0, abs(lp_pymc)))
                np.testing.assert_allclose(grad, grad_pymc, rtol=1e-8, atol=1e-8)

    def test_contributions_and_baseline_sum_to_the_fit(self):
        dataset = synthetic.weekly_3ch()
        data = model_data(dataset)
        theta = random_theta(np.random.default_rng(3), data)
        baseline, contrib = ref.decompose(theta, data)
        p = ref.constrain(theta, data)
        h = ref.media_shapes(data, p["alpha"], p["ec"])
        gain = p["roi"] * data.spend_total / data.y_std
        fit = (data.base @ p["b"] + (gain * h / h.sum(axis=0)).sum(axis=1)) * data.y_std + data.y_mean
        np.testing.assert_allclose(baseline + contrib.sum(axis=1), fit, rtol=1e-12)
        np.testing.assert_allclose(contrib.sum(axis=0), p["roi"] * data.spend_total, rtol=1e-12)

    def test_response_curve_at_the_actual_spend_is_roi_times_spend(self):
        data = model_data(synthetic.weekly_3ch())
        theta = random_theta(np.random.default_rng(5), data)
        p = ref.constrain(theta, data)
        for c in range(data.n_channels):
            curve = ref.response_curve(theta, data, c, np.array([0.0, 0.5, 1.0, 2.0]))
            self.assertEqual(curve[0], 0.0)
            self.assertAlmostEqual(curve[2], p["roi"][c] * data.spend_total[c], delta=1e-9 * curve[2])
            self.assertTrue(curve[1] < curve[2] < curve[3] < 2.0 * curve[2])


def extended_data(kpi_value: float = 1.0) -> ref.ModelData:
    """weekly_3ch with its channels changed: impressions with priors of their own, reach and
    frequency, and a channel without spend whose effect is a share of the KPI."""
    dataset = synthetic.weekly_3ch()
    base, _ = synthetic.base_design(dataset)
    rng = np.random.default_rng(20261209)
    spend = dataset["spend"].copy()
    n_times = spend.shape[0]
    media = spend.copy()
    media[:, 0] = spend[:, 0] * rng.uniform(50.0, 150.0, n_times)
    on_air = spend[:, 1] > 0.0
    media[:, 1] = np.where(on_air, rng.uniform(1.0e4, 5.0e4, n_times), 0.0)
    frequency = np.zeros_like(spend)
    frequency[:, 1] = np.where(on_air, rng.uniform(1.2, 6.0, n_times), 0.0)
    spend[:, 2] = 0.0
    channels = [
        {"roi_mu": 0.5, "roi_sd": 0.4, "alpha_a": 2.0, "alpha_b": 3.0, "ec_mu": 1.5, "ec_sd": 0.5},
        {"variable": "reach_frequency", "slope_mu": 0.5, "slope_sd": 0.3, "ec_mu": 0.9, "ec_sd": 0.5},
        {"effect": "share", "share_a": 2.0, "share_b": 50.0},
    ]
    return ref.build_model_data(
        dataset["kpi"], spend, base, dataset["config"]["max_lag"], channels, media, frequency, kpi_value
    )


class Channels(unittest.TestCase):
    def test_default_channels_are_spend_with_an_roi(self):
        dataset = synthetic.weekly_3ch()
        base, _ = synthetic.base_design(dataset)
        plain = model_data(dataset)
        described = ref.build_model_data(
            dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"], [{}, {}, {}]
        )
        theta = random_theta(np.random.default_rng(2), plain)
        lp, grad = ref.logp_and_grad(theta, plain)
        lp_described, grad_described = ref.logp_and_grad(theta, described)
        self.assertEqual(lp, lp_described)
        np.testing.assert_array_equal(grad, grad_described)
        self.assertEqual(plain.n_params, 3 * 3 + plain.n_base + 1)
        np.testing.assert_array_equal(plain.effect_scale, plain.spend_total)

    def test_parameter_count_adds_a_slope_per_reach_and_frequency_channel(self):
        data = extended_data()
        self.assertEqual(data.n_rf, 1)
        self.assertEqual(data.n_params, 3 * 3 + 1 + data.n_base + 1)
        with self.assertRaises(ValueError):
            ref.unpack(np.zeros(data.n_params - 1), data)

    def test_gradient_matches_finite_differences(self):
        for kpi_value in (1.0, 2500.0):
            data = extended_data(kpi_value)
            rng = np.random.default_rng(7)
            for _ in range(5):
                theta = ref.quick_start(data) + rng.normal(0.0, 0.5, data.n_params)
                _, grad = ref.logp_and_grad(theta, data)
                numeric = np.empty_like(theta)
                for i in range(theta.size):
                    step = np.zeros_like(theta)
                    step[i] = 1e-6
                    numeric[i] = (ref.logp_and_grad(theta + step, data)[0] - ref.logp_and_grad(theta - step, data)[0]) / 2e-6
                np.testing.assert_allclose(grad, numeric, rtol=2e-6, atol=2e-6)

    def test_priors_are_normalised_densities_of_the_parameters(self):
        # Every term is written out again here from the densities, Jacobians included.
        data = extended_data()
        theta = ref.quick_start(data) + np.random.default_rng(4).normal(0.0, 0.4, data.n_params)
        p = ref.unpack(theta, data)
        q = ref.constrain(theta, data)

        def normal(x, mu, sd):
            return -0.5 * ((x - mu) / sd) ** 2 - math.log(sd) - 0.5 * math.log(2.0 * math.pi)

        def beta_logit(x, a, b):
            return a * math.log(x) + b * math.log1p(-x) - (math.lgamma(a) + math.lgamma(b) - math.lgamma(a + b))

        def phi(z):
            return 0.5 * (1.0 + math.erf(z / math.sqrt(2.0)))

        prior = normal(p["log_roi"][0], 0.5, 0.4) + normal(p["log_roi"][1], ref.ROI_MU, ref.ROI_SD)
        prior += beta_logit(q["effect"][2], 2.0, 50.0)
        prior += beta_logit(q["alpha"][0], 2.0, 3.0) + sum(beta_logit(q["alpha"][c], 1.0, 1.0) for c in (1, 2))
        for c, (mu, sd) in ((0, (1.5, 0.5)), (2, (ref.EC_MU, ref.EC_SD))):
            frac = (q["ec"][c] - ref.EC_LO) / (ref.EC_HI - ref.EC_LO)
            prior += normal(q["ec"][c], mu, sd) - math.log(phi((ref.EC_HI - mu) / sd) - phi((ref.EC_LO - mu) / sd))
            prior += math.log(ref.EC_HI - ref.EC_LO) + math.log(frac) + math.log1p(-frac)
        prior += normal(p["ec_raw"][1], 0.9, 0.5) + normal(p["log_slope"][0], 0.5, 0.3)
        prior += sum(normal(v, 0.0, ref.COEF_SD) for v in p["b"])
        sigma = float(q["sigma"][0])
        prior += math.log(2.0) + normal(sigma, 0.0, ref.SIGMA_SD) + math.log(sigma)
        h = ref.media_shapes(data, q["alpha"], q["ec"], q["slope"])
        mean = data.base @ q["b"] + (q["effect"] * data.effect_scale / data.y_std * h / h.sum(axis=0)).sum(axis=1)
        likelihood = sum(normal(y, m, sigma) for y, m in zip(data.y, mean))
        lp, _ = ref.logp_and_grad(theta, data)
        self.assertAlmostEqual(lp, prior + likelihood, delta=1e-9 * abs(lp))

    def test_constrain_inverts_unconstrain(self):
        data = extended_data()
        theta = ref.quick_start(data) + np.random.default_rng(5).normal(0.0, 0.5, data.n_params)
        p = ref.constrain(theta, data)
        back = ref.unconstrain(
            p["effect"], p["alpha"], p["ec"], p["b"], float(p["sigma"][0]), data, p["slope"][data.is_rf]
        )
        np.testing.assert_allclose(back, theta, rtol=0, atol=1e-12)
        self.assertEqual(p["slope"][0], 1.0)
        self.assertTrue(p["ec"][1] > ref.RF_EC_SHIFT)

    def test_quick_start_is_the_centre_of_the_priors(self):
        data = extended_data()
        p = ref.constrain(ref.quick_start(data), data)
        np.testing.assert_allclose(np.log(p["effect"][:2]), [0.5, ref.ROI_MU], atol=1e-15)
        self.assertAlmostEqual(p["effect"][2], 2.0 / 52.0, places=15)
        np.testing.assert_allclose(p["alpha"], [0.4, 0.5, 0.5], atol=1e-15)
        np.testing.assert_allclose(p["ec"], [1.5, ref.RF_EC_SHIFT + math.exp(0.9), ref.EC_MU], atol=1e-14)
        np.testing.assert_allclose(p["slope"], [1.0, math.exp(0.5), 1.0], atol=1e-15)

    def test_roi_and_share_describe_the_same_contribution(self):
        for kpi_value in (1.0, 2500.0):
            data = extended_data(kpi_value)
            theta = ref.quick_start(data) + np.random.default_rng(6).normal(0.0, 0.5, data.n_params)
            p = ref.constrain(theta, data)
            baseline, contrib = ref.decompose(theta, data)
            total = contrib.sum(axis=0)
            np.testing.assert_allclose(total[:2] * kpi_value / data.spend_total[:2], p["effect"][:2], rtol=1e-12)
            np.testing.assert_allclose(p["roi"][:2], p["effect"][:2], rtol=1e-12)
            self.assertTrue(math.isnan(p["roi"][2]))
            np.testing.assert_allclose(total / data.kpi_total, p["share"], rtol=1e-12)
            self.assertAlmostEqual(p["share"][2], p["effect"][2], places=14)
            h = ref.media_shapes(data, p["alpha"], p["ec"], p["slope"])
            scaled = (p["effect"] * data.effect_scale / data.y_std * h / h.sum(axis=0)).sum(axis=1)
            fit = (data.base @ p["b"] + scaled) * data.y_std + data.y_mean
            np.testing.assert_allclose(baseline + contrib.sum(axis=1), fit, rtol=1e-12)

    def test_frequency_hill_is_half_at_ec_and_zero_without_delivery(self):
        g = ref.frequency_hill(np.array([0.0, 1.0, 2.0, 4.0]), 2.0, 3.0)
        np.testing.assert_allclose(g, [0.0, 1.0 / 9.0, 0.5, 8.0 / 9.0], rtol=1e-14)
        np.testing.assert_allclose(
            ref.frequency_hill(np.array([1.0, 3.0]), 1.5, 1.0), [1.0 / 2.5, 3.0 / 4.5], rtol=1e-14
        )

    def test_reach_and_frequency_shape_is_the_adstock_of_reach_times_saturation(self):
        data = extended_data()
        shape = ref.channel_shape(data, 1, 0.6, 2.0, 1.5)
        g = ref.frequency_hill(data.frequency[:, 1], 2.0, 1.5)
        np.testing.assert_array_equal(shape, ref.adstock(data.media[:, 1] * g, 0.6, data.max_lag))
        media = ref.channel_shape(data, 0, 0.6, 2.0)
        np.testing.assert_array_equal(media, ref.hill(ref.adstock(data.media[:, 0], 0.6, data.max_lag), 2.0))

    def test_response_curve_of_reach_is_a_line_and_of_media_saturates(self):
        data = extended_data()
        theta = ref.quick_start(data)
        p = ref.constrain(theta, data)
        total = p["effect"] * data.effect_scale
        multipliers = np.array([0.0, 0.5, 1.0, 2.0])
        np.testing.assert_allclose(ref.response_curve(theta, data, 1, multipliers), total[1] * multipliers, rtol=1e-14)
        for c in (0, 2):
            curve = ref.response_curve(theta, data, c, multipliers)
            self.assertEqual(curve[0], 0.0)
            self.assertAlmostEqual(curve[2], total[c], delta=1e-9 * total[c])
            self.assertTrue(curve[1] < curve[2] < curve[3] < 2.0 * curve[2])

    def test_paid_total_prior_puts_the_paid_channels_at_its_share_of_the_kpi(self):
        spend_total = np.array([3000.0, 1000.0, 500.0])
        mu, sigma = ref.paid_total_prior(20000.0, spend_total)
        mean, variance = math.exp(mu + 0.5 * sigma * sigma), (math.exp(sigma * sigma) - 1.0) * math.exp(2.0 * mu + sigma * sigma)
        self.assertAlmostEqual(mean * spend_total.sum() / 20000.0, ref.PAID_SHARE_MEAN, places=14)
        share_sd = math.sqrt(variance * float(np.sum(spend_total**2))) / 20000.0
        self.assertAlmostEqual(share_sd, ref.PAID_SHARE_SD, places=14)
        data = synthetic.model_data(synthetic.weekly_count())
        np.testing.assert_array_equal(data.is_share, [False, False, False])
        np.testing.assert_allclose(data.roi_mu, ref.paid_total_prior(data.kpi_total, data.spend_total)[0])

    def test_a_range_of_roi_is_the_middle_of_its_lognormal(self):
        mu, sd = ref.roi_prior_from_range(0.5, 3.0)
        self.assertAlmostEqual(math.exp(mu - ref.RANGE_Z * sd), 0.5, places=14)
        self.assertAlmostEqual(math.exp(mu + ref.RANGE_Z * sd), 3.0, places=14)
        self.assertAlmostEqual(math.exp(mu), math.sqrt(1.5), places=14)
        self.assertAlmostEqual(ref.roi_prior_above(mu, sd, 0.5), 0.5 + 0.5 * ref.PRIOR_RANGE_MASS, places=12)
        self.assertAlmostEqual(ref.roi_prior_above(mu, sd, 3.0), 0.5 - 0.5 * ref.PRIOR_RANGE_MASS, places=12)
        self.assertAlmostEqual(ref.roi_prior_above(ref.ROI_MU, ref.ROI_SD), 0.5879, places=4)
        for low, high in ((0.0, 1.0), (2.0, 2.0), (3.0, 1.0), (-1.0, 1.0), (1.0, math.inf), (math.nan, 1.0)):
            with self.assertRaises(ValueError):
                ref.roi_prior_from_range(low, high)
        with self.assertRaises(ValueError):
            ref.roi_prior_from_range(1.0e10, math.nextafter(1.0e10, math.inf))
        low, high = ref.roi_prior_range(mu, sd)
        self.assertAlmostEqual(low, 0.5, places=14)
        self.assertAlmostEqual(high, 3.0, places=14)
        low, high = ref.roi_prior_range(ref.ROI_MU, ref.ROI_SD)
        self.assertAlmostEqual(low, 0.28, places=2)
        self.assertAlmostEqual(high, 5.4, places=1)
        for mu_, sd_ in ((0.0, 0.0), (0.0, -1.0), (math.nan, 1.0), (0.0, math.inf)):
            self.assertTrue(all(math.isnan(v) for v in ref.roi_prior_range(mu_, sd_)))
        self.assertTrue(math.isnan(ref.roi_prior_above(0.0, 0.0)))
        self.assertTrue(math.isnan(ref.roi_prior_above(0.0, 1.0, 0.0)))

    def test_an_estimate_of_roi_is_the_mean_and_sd_of_its_lognormal(self):
        mu, sd = ref.roi_prior_from_estimate(1.8, 0.6)
        mean = math.exp(mu + 0.5 * sd * sd)
        variance = (math.exp(sd * sd) - 1.0) * math.exp(2.0 * mu + sd * sd)
        self.assertAlmostEqual(mean, 1.8, places=14)
        self.assertAlmostEqual(math.sqrt(variance), 0.6, places=14)
        for estimate, error in ((0.0, 1.0), (-1.0, 1.0), (1.0, 0.0), (1.0, -1.0), (math.inf, 1.0), (1.0, math.nan)):
            with self.assertRaises(ValueError):
                ref.roi_prior_from_estimate(estimate, error)
        self.assertAlmostEqual(ref.roi_prior_from_estimate(1.0, 1.0e-9)[1] / 1.0e-9, 1.0, places=12)

    def test_weeks_to_half_is_where_the_adstock_weights_reach_a_half(self):
        for alpha in (0.05, 0.5, 0.9):
            h = ref.weeks_to_half(alpha)
            weights = alpha ** np.arange(ref.MAX_LAG + 1)
            cumulative = np.cumsum(weights) / weights.sum()
            whole = int(math.floor(h))
            arrived = (cumulative[whole - 1] if whole > 0 else 0.0) + (1.0 - alpha ** (h - whole)) / (1.0 - alpha) * alpha**whole / weights.sum()
            self.assertAlmostEqual(arrived, 0.5, places=12)
        self.assertAlmostEqual(ref.weeks_to_half(0.5), 0.9972, places=4)
        self.assertLess(ref.weeks_to_half(0.999), 0.5 * (ref.MAX_LAG + 1))
        self.assertEqual((ref.ALPHA_QUICK_A, ref.ALPHA_QUICK_B, ref.ALPHA_LASTING_A, ref.ALPHA_LASTING_B), (1.0, 3.0, 3.0, 2.0))
        self.assertEqual((ref.EC_EARLY_MU, ref.EC_EARLY_SD, ref.EC_LATE_MU, ref.EC_LATE_SD), (0.4, 0.4, 2.0, 1.0))
        for alpha in (0.0, 1.0, -0.5, 1.5, math.nan):
            self.assertTrue(math.isnan(ref.weeks_to_half(alpha)))

    def test_quick_start_keeps_ec_inside_its_range(self):
        dataset = synthetic.weekly_3ch()
        base, _ = synthetic.base_design(dataset)
        specs = [{"ec_mu": -1.0, "ec_sd": 1.0}, {"ec_mu": 10.5, "ec_sd": 1.0}, {"ec_mu": 0.15}]
        data = ref.build_model_data(dataset["kpi"], dataset["spend"], base, 8, specs)
        start = ref.quick_start(data)
        ec = ref.constrain(start, data)["ec"]
        span = ref.EC_HI - ref.EC_LO
        np.testing.assert_allclose(ec, [ref.EC_LO + 0.01 * span, ref.EC_HI - 0.01 * span, ref.EC_LO + 0.01 * span], rtol=1e-12)
        self.assertTrue(np.all(np.isfinite(start)))
        value, grad = ref.logp_and_grad(start, data)
        self.assertTrue(math.isfinite(value) and np.all(np.isfinite(grad)))
        self.assertEqual(ref.EC_START_INSET, 0.01)

    def test_ec_log_norm_is_the_mass_of_the_default_prior_of_ec(self):
        data = model_data(synthetic.weekly_3ch())
        np.testing.assert_allclose(data.ec_log_norm, ref.EC_LOG_NORM, rtol=1e-14, atol=0.0)

    def test_prior_parameters_out_of_range_are_refused(self):
        dataset = synthetic.weekly_3ch()
        base, _ = synthetic.base_design(dataset)

        def build(spec):
            return ref.build_model_data(dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"], [{}, spec, {}])

        build({"roi_mu": -3.0, "ec_mu": -1.0, "ec_sd": 1.0, "alpha_a": 0.5})
        for key in ref.PRIOR_KEYS:
            for value in (math.nan, math.inf):
                with self.assertRaisesRegex(ValueError, "channel 1"):
                    build({key: value})
            if key not in ("roi_mu", "ec_mu", "slope_mu"):
                for value in (0.0, -1.0):
                    with self.assertRaisesRegex(ValueError, "channel 1"):
                        build({key: value})
        with self.assertRaisesRegex(ValueError, "outside its range"):
            build({"ec_mu": 30.0, "ec_sd": 1.0})
        with self.assertRaisesRegex(ValueError, "outside its range"):
            build({"ec_mu": -5.0, "ec_sd": 1.0})

    def test_inputs_that_cannot_be_modelled_are_refused(self):
        dataset = synthetic.weekly_3ch()
        base, _ = synthetic.base_design(dataset)
        spend = dataset["spend"].copy()
        with self.assertRaises(ValueError):
            ref.build_model_data(dataset["kpi"], spend, base, 8, [{}, {}])
        with self.assertRaises(ValueError):
            ref.build_model_data(dataset["kpi"], spend, base, 8, [{}, {"variable": "reach_frequency"}, {}])
        media = spend.copy()
        spend[:, 2] = 0.0
        with self.assertRaises(ValueError):
            ref.build_model_data(dataset["kpi"], spend, base, 8, [{}, {}, {}], media)

    def test_broken_series_and_settings_are_refused(self):
        dataset = synthetic.weekly_3ch()
        base, _ = synthetic.base_design(dataset)
        kpi, spend = dataset["kpi"], dataset["spend"]

        def changed(array, at, value):
            out = np.array(array, dtype=np.float64)
            out[at] = value
            return out

        ref.build_model_data(kpi, spend, base, 0)
        ref.build_model_data(kpi, spend, base, len(kpi))
        broken = [
            (changed(kpi, 3, math.nan), spend, base, 8, {}),
            (changed(kpi, 3, math.inf), spend, base, 8, {}),
            (kpi[:0], spend[:0], base[:0], 8, {}),
            (kpi, spend[:-1], base, 8, {}),
            (kpi, changed(spend, (5, 1), math.nan), base, 8, {}),
            (kpi, changed(spend, (5, 1), -1.0), base, 8, {}),
            (kpi, spend, base[:-1], 8, {}),
            (kpi, spend, changed(base, (2, 0), math.inf), 8, {}),
            (kpi, spend, base, -1, {}),
            (kpi, spend, base, len(kpi) + 1, {}),
            (kpi, spend, base, 8, {"media": spend[:, :2]}),
            (kpi, spend, base, 8, {"media": changed(spend, (0, 0), math.nan)}),
            (kpi, spend, base, 8, {"media": changed(spend, (0, 0), -2.0)}),
            (kpi, spend, base, 8, {"kpi_value": 0.0}),
            (kpi, spend, base, 8, {"kpi_value": -3.0}),
            (kpi, spend, base, 8, {"kpi_value": math.nan}),
            (kpi, spend, base, 8, {"kpi_value": math.inf}),
        ]
        for k, s, b, lag, more in broken:
            with self.assertRaises(ValueError):
                ref.build_model_data(k, s, b, lag, **more)

    def test_a_frequency_that_does_not_fit_its_reach_is_refused(self):
        dataset = synthetic.weekly_mixed()
        base, _ = synthetic.base_design(dataset)
        video = 2
        reach = dataset["media"][:, video]
        on, off = int(np.flatnonzero(reach > 0.0)[0]), int(np.flatnonzero(reach == 0.0)[0])

        def build(frequency):
            return ref.build_model_data(
                dataset["kpi"], dataset["spend"], base, 8, dataset["specs"], dataset["media"], frequency, dataset["kpi_value"]
            )

        build(dataset["frequency"])
        for at, value in ((on, 0.0), (off, 1.5), (on, -1.0), (on, math.nan), (on, math.inf)):
            frequency = dataset["frequency"].copy()
            frequency[at, video] = value
            with self.assertRaises(ValueError):
                build(frequency)
        with self.assertRaises(ValueError):
            build(dataset["frequency"][:-1])

    def test_a_share_needs_a_positive_kpi_total_and_priors_that_give_finite_constants(self):
        dataset = synthetic.weekly_3ch()
        base, _ = synthetic.base_design(dataset)
        kpi = dataset["kpi"] - dataset["kpi"].mean()
        with self.assertRaises(ValueError):
            ref.build_model_data(kpi - 1.0, dataset["spend"], base, 8, [{}, {"effect": "share"}, {}])
        for spec in ({"alpha_a": 1.0e306}, {"share_b": 1.0e306}, {"roi_sd": 1.0e-170}, {"ec_sd": 1.0e-170}, {"slope_sd": 1.0e-170}):
            with self.assertRaises(ValueError):
                ref.build_model_data(dataset["kpi"], dataset["spend"], base, 8, [{}, spec, {}])
        for kpi_total, spend_total in ((0.0, [1.0]), (-1.0, [1.0]), (10.0, []), (10.0, [1.0, 0.0]), (math.nan, [1.0]), (10.0, [math.inf])):
            with self.assertRaises(ValueError):
                ref.paid_total_prior(kpi_total, np.array(spend_total))


class Random(unittest.TestCase):
    def test_splitmix64_gives_its_published_outputs(self):
        state, got = 0, []
        for _ in range(3):
            state, out = ref.splitmix64(state)
            got.append(out)
        self.assertEqual(got, [0xE220A8397B1DCDAF, 0x6E789E6AA1B965F4, 0x06C45D188009454F])

    def test_jump_is_2_to_the_128_steps(self):
        # The state changes linearly over GF(2): row i of `step` is the image of the state with only
        # bit i set, as a 256-bit integer. Squaring it 128 times gives 2^128 steps.
        def pack(s):
            return s[0] | (s[1] << 64) | (s[2] << 128) | (s[3] << 192)

        def unit(i):
            rng = ref.Rng(0)
            rng.s = [(1 << i >> (64 * w)) & ref.MASK64 for w in range(4)]
            return rng

        def apply(matrix, vector):
            out, i = 0, 0
            while vector:
                if vector & 1:
                    out ^= matrix[i]
                vector >>= 1
                i += 1
            return out

        step = []
        for i in range(256):
            rng = unit(i)
            rng.next_u64()
            step.append(pack(rng.s))
        power = step
        for _ in range(128):
            power = [apply(power, row) for row in power]
        for i in range(256):
            rng = unit(i)
            rng.jump()
            self.assertEqual(pack(rng.s), power[i])

    def test_chains_are_different_streams_of_one_seed(self):
        first = [ref.Rng(7, k).next_u64() for k in range(4)]
        self.assertEqual(len(set(first)), 4)
        jumped = ref.Rng(7)
        jumped.jump()
        jumped.jump()
        self.assertEqual(jumped.next_u64(), first[2])
        self.assertEqual(ref.Rng(7 + 2**64).next_u64(), first[0])

    def test_uniform_is_in_the_unit_interval_and_flat(self):
        rng = ref.Rng(3)
        draws = np.array([rng.uniform() for _ in range(20000)])
        self.assertTrue(np.all((draws >= 0.0) & (draws < 1.0)))
        # mean 1/2 with sd 0.0020, variance 1/12 with sd 0.00053: five sd each
        self.assertAlmostEqual(draws.mean(), 0.5, delta=0.0102)
        self.assertAlmostEqual(draws.var(), 1.0 / 12.0, delta=0.0027)

    def test_normal_has_the_moments_of_a_standard_normal(self):
        rng = ref.Rng(3, 1)
        draws = np.array([rng.normal() for _ in range(20001)])
        # five sd each: mean 0.0071, variance 0.010, third moment 0.0274, fourth 0.0693
        self.assertAlmostEqual(draws.mean(), 0.0, delta=0.036)
        self.assertAlmostEqual(draws.var(), 1.0, delta=0.05)
        self.assertAlmostEqual((draws**3).mean(), 0.0, delta=0.137)
        self.assertAlmostEqual((draws**4).mean(), 3.0, delta=0.347)
        pairs = np.corrcoef(draws[:-1:2], draws[1::2])[0, 1]
        self.assertAlmostEqual(pairs, 0.0, delta=0.05)

    def test_normal_uses_two_outputs_for_two_values(self):
        a, b = ref.Rng(5), ref.Rng(5)
        a.normal()
        a.normal()
        b.next_u64()
        b.next_u64()
        self.assertEqual(a.next_u64(), b.next_u64())


class Sampler(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = model_data(synthetic.weekly_short())
        cls.mode = ref.quick_estimate(cls.data)["theta"]
        cls.out, cls.chain = ref.sample_chain(cls.data, cls.mode, 11, 0, warmup=100, draws=30)

    def test_logaddexp(self):
        for a, b in [(0.0, 0.0), (-3.0, 2.5), (2.5, -3.0), (-700.0, -701.0)]:
            self.assertAlmostEqual(ref.logaddexp(a, b), max(a, b) + math.log1p(math.exp(-abs(a - b))), delta=1e-15)
        self.assertEqual(ref.logaddexp(1.5, -math.inf), 1.5)
        self.assertEqual(ref.logaddexp(-math.inf, 1.5), 1.5)
        self.assertEqual(ref.logaddexp(-math.inf, -math.inf), -math.inf)
        self.assertEqual(ref.logaddexp(0.0, 2000.0), 2000.0)
        self.assertTrue(math.isnan(ref.logaddexp(math.nan, 0.0)))

    def test_dual_average_follows_its_recurrence(self):
        dual = ref.DualAverage(0.1)
        self.assertEqual((dual.log_step, dual.mu, dual.count), (math.log(0.1), math.log(1.0), 1))
        dual.advance(0.6, 0.8)
        hbar = 0.2 / 11.0
        self.assertAlmostEqual(dual.hbar, hbar, delta=1e-16)
        self.assertAlmostEqual(dual.log_step, -hbar / 0.05, delta=1e-15)
        self.assertAlmostEqual(dual.log_step_adapted, dual.log_step, delta=1e-15)
        first = dual.log_step
        dual.advance(1.0, 0.8)
        hbar = (11.0 / 12.0) * hbar + (-0.2) / 12.0
        self.assertAlmostEqual(dual.hbar, hbar, delta=1e-16)
        self.assertAlmostEqual(dual.log_step, -hbar * math.sqrt(2.0) / 0.05, delta=1e-15)
        mk = 2.0**-0.75
        self.assertAlmostEqual(dual.log_step_adapted, mk * dual.log_step + (1.0 - mk) * first, delta=1e-15)
        before = dual.hbar
        dual.restart_at(2.0)
        self.assertEqual((dual.log_step, dual.log_step_adapted, dual.mu), (math.log(2.0), math.log(2.0), math.log(20.0)))
        self.assertEqual((dual.hbar, dual.count), (before, 3))

    def test_dual_average_never_exceeds_the_largest_step(self):
        dual = ref.DualAverage(1.0)
        for _ in range(50):
            dual.advance(1.0, 0.8)
        self.assertEqual(dual.log_step, math.log(ref.STEP_MAX))

    def test_running_variance_adds_squares_around_the_previous_mean(self):
        v = ref.RunningVariance(2)
        v.add(np.array([1.0, 10.0]))
        np.testing.assert_array_equal(v.squares, [0.0, 0.0])
        v.add(np.array([3.0, 10.0]))
        v.add(np.array([8.0, 13.0]))
        np.testing.assert_allclose(v.mean, [4.0, 11.0], rtol=1e-15)
        np.testing.assert_allclose(v.squares, [4.0 + 36.0, 9.0], rtol=1e-15)
        self.assertEqual(v.count, 3)

    def test_leapfrog_is_reversible_and_nearly_keeps_the_energy(self):
        chain = ref.Chain(self.data, ref.Rng(1), self.mode + 0.1, warmup=0)
        start = chain.momentum()
        there, error = chain.leapfrog(start, 1, 1e-3, start.energy)
        back, _ = chain.leapfrog(there, -1, 1e-3, start.energy)
        self.assertLess(abs(error), 1e-4)
        self.assertEqual((there.index, back.index), (1, 0))
        np.testing.assert_allclose(back.x, start.x, rtol=0, atol=1e-13)
        np.testing.assert_allclose(back.velocity, start.velocity, rtol=0, atol=1e-12)

    def test_a_step_into_nan_or_far_up_in_energy_diverges(self):
        self.assertTrue(ref.Chain.diverged(math.nan))
        self.assertTrue(ref.Chain.diverged(math.inf))
        self.assertTrue(ref.Chain.diverged(1000.5))
        self.assertFalse(ref.Chain.diverged(1000.0))
        self.assertFalse(ref.Chain.diverged(-5000.0))
        chain = ref.Chain(self.data, ref.Rng(1), self.mode, warmup=0)
        start = chain.momentum()
        with np.errstate(over="ignore", invalid="ignore"):
            _, error = chain.leapfrog(start, 1, 1e6, start.energy)
        self.assertTrue(chain.diverged(error))

    def test_the_start_scale_is_one_over_the_root_of_the_gradient(self):
        start = self.mode + 0.5
        chain = ref.Chain(self.data, ref.Rng(1), start, warmup=10)
        _, grad = ref.logp_and_grad(start, self.data)
        np.testing.assert_allclose(chain.scale, 1.0 / np.sqrt(np.abs(grad)), rtol=1e-15)
        unit = ref.Chain(self.data, ref.Rng(1), start, warmup=10, initial_scale="unit")
        np.testing.assert_array_equal(unit.scale, np.ones(len(start)))

    def test_the_scale_comes_from_the_draws_or_from_draws_and_gradients(self):
        for scale_from, expected in (("draws", [math.sqrt(40.0 / 3.0), 1.0]), ("draws_and_gradients", [math.sqrt(math.sqrt(40.0 / 10.0)), 1.0])):
            chain = ref.Chain(self.data, ref.Rng(1), self.mode, warmup=10, scale_from=scale_from)
            chain.n = 2
            chain.scale = np.ones(2)
            chain.draws, chain.grads = ref.RunningVariance(2), ref.RunningVariance(2)
            for x, g in (([1.0, 5.0], [0.0, 1.0]), ([3.0, 5.0], [1.0, 1.0])):
                chain.draws.add(np.array(x))
                chain.grads.add(np.array(g))
            self.assertFalse(chain.update_scale())
            chain.draws.add(np.array([8.0, 5.0]))
            chain.grads.add(np.array([3.5, 1.0]))
            self.assertTrue(chain.update_scale())
            # the second coordinate never moved: its scale stays as it was
            np.testing.assert_allclose(chain.scale, expected, rtol=1e-15)

    def test_a_normal_distribution_is_recovered_with_its_scales(self):
        sd = np.array([0.01, 1.0, 30.0, 2.0, 0.5])
        mu = np.array([3.0, -1.0, 0.0, 10.0, 0.2])

        def density(x):
            return float(-0.5 * np.sum(((x - mu) / sd) ** 2)), -(x - mu) / sd**2

        for scale_from in ("draws", "draws_and_gradients"):
            chains = []
            for k in range(4):
                rng = ref.Rng(5, k)
                chain = ref.Chain(None, rng, ref.chain_start(mu, rng), warmup=300, target_accept=0.8, density=density, scale_from=scale_from)
                out = [chain.transition() for _ in range(800)]
                self.assertEqual(sum(o["diverging"] for o in out[300:]), 0)
                np.testing.assert_allclose(chain.scale, sd, rtol=0.25)
                chains.append(np.array([o["theta"] for o in out[300:]]))
            theta = np.stack(chains)
            flat = theta.reshape(-1, 5)
            # 2,000 draws: the mean within 0.1 sd, the sd within 8%, as an effective size above 1,000 gives
            self.assertLess(np.max(np.abs(flat.mean(axis=0) - mu) / sd), 0.1)
            np.testing.assert_allclose(flat.std(axis=0), sd, rtol=0.08)
            for i in range(5):
                self.assertLess(ref.rhat(theta[:, :, i]), 1.01)
                self.assertGreater(ref.ess_bulk(theta[:, :, i]), 1000.0)

    def test_is_turning_looks_along_the_scaled_span_in_trajectory_order(self):
        chain = ref.Chain(self.data, ref.Rng(1), self.mode, warmup=0)
        n = len(self.mode)
        chain.scale = np.full(n, 2.0)

        def state(x0, v0, index):
            x, v = np.zeros(n), np.zeros(n)
            x[0], v[0] = x0, v0
            return ref.State(x, x, v, 0.0, 0.0, index)

        self.assertFalse(chain.is_turning(state(0.0, 1.0, 0), state(3.0, 1.0, 5)))
        self.assertTrue(chain.is_turning(state(0.0, 1.0, 0), state(3.0, -1.0, 5)))
        self.assertTrue(chain.is_turning(state(0.0, -1.0, 0), state(3.0, 1.0, 5)))
        self.assertFalse(chain.is_turning(state(3.0, 1.0, 5), state(0.0, 1.0, 0)))
        self.assertFalse(chain.is_turning(state(0.0, 1.0, -5), state(-3.0, 1.0, -9)))

    def test_every_transition_is_a_valid_tree(self):
        for o in self.out:
            self.assertTrue(np.all(np.isfinite(o["theta"])))
            self.assertLessEqual(o["depth"], ref.SAMPLER_MAX_DEPTH)
            self.assertLessEqual(abs(o["index"]), 2 ** o["depth"] - 1)
            self.assertGreaterEqual(o["n_steps"], 2 ** o["depth"] - 1)
            self.assertLess(o["n_steps"], 2 ** (o["depth"] + 1))
            self.assertTrue(0.0 <= o["accept"] <= 1.0)
            self.assertTrue(0.0 <= o["accept_sym"] <= 1.0)
            self.assertEqual(o["logp"], ref.logp_and_grad(o["theta"], self.data)[0])
        self.assertEqual([o["warmup"] for o in self.out], [True] * 100 + [False] * 30)

    def test_warmup_follows_its_schedule(self):
        # 100 warm-up draws: early until 30, the step size alone from 85.
        events = self.chain.events
        self.assertEqual(events[0][1], "step_search")
        self.assertLessEqual(events[0][0], 3)
        self.assertEqual(sum(1 for _, kind in events if kind == "step_search"), 1)
        switches = [draw for draw, kind in events if kind == "switch"]
        early = [d for d in switches if d < 30]
        self.assertGreaterEqual(len(early), 2)
        self.assertTrue(all(b - a >= ref.WINDOW_EARLY for a, b in zip(early, early[1:])))
        self.assertTrue(all(d < 85 for d in switches))
        late = [draw for draw, kind in events if kind == "late"]
        self.assertEqual(len(late), 1)
        self.assertTrue(all(d < late[0] for d in switches if d >= 30))
        steps = [o["step"] for o in self.out]
        self.assertEqual(len(set(steps[:100])), 100)
        adapted = math.exp(self.chain.dual.log_step_adapted)
        self.assertEqual(self.chain.dual.count, 101)
        for step in steps[100:]:
            self.assertTrue(0.9 * adapted <= step < 1.1 * adapted)

    def test_the_same_seed_gives_the_same_draws_and_chains_differ(self):
        again, _ = ref.sample_chain(self.data, self.mode, 11, 0, warmup=100, draws=30)
        for a, b in zip(self.out, again):
            np.testing.assert_array_equal(a["theta"], b["theta"])
        other, _ = ref.sample_chain(self.data, self.mode, 11, 1, warmup=20, draws=0)
        self.assertFalse(np.array_equal(other[0]["theta"], self.out[0]["theta"]))

    def test_chain_start_moves_every_coordinate_by_less_than_the_jitter(self):
        start = ref.chain_start(self.mode, ref.Rng(11, 2))
        self.assertTrue(np.all(np.abs(start - self.mode) <= ref.SAMPLER_START_JITTER))
        self.assertEqual(len(set(np.round(start - self.mode, 12))), len(self.mode))

    def test_without_jitter_the_step_size_after_warmup_is_the_adapted_one(self):
        out, chain = ref.sample_chain(self.data, self.mode, 11, 0, warmup=40, draws=5, step_jitter=0.0)
        adapted = math.exp(chain.dual.log_step_adapted)
        self.assertEqual([o["step"] for o in out[40:]], [adapted] * 5)


class Diagnostics(unittest.TestCase):
    def chains(self) -> list[np.ndarray]:
        rng = np.random.default_rng(5)
        ar = np.empty((4, 301))
        ar[:, 0] = rng.normal(size=4)
        for t in range(1, 301):
            ar[:, t] = 0.9 * ar[:, t - 1] + rng.normal(size=4)
        shifted = rng.normal(size=(3, 120))
        shifted[1] += 1.0
        return [rng.normal(size=(4, 200)), ar, shifted, np.round(rng.normal(size=(2, 80)), 0), rng.lognormal(size=(6, 50))]

    def test_norm_ppf_matches_scipy(self):
        try:
            from scipy.stats import norm
        except ImportError:
            self.skipTest("scipy is not installed")
        for p in (1e-300, 1e-20, 1e-9, 1e-4, 0.01, 0.02425, 0.075, 0.2, 0.5, 0.8, 0.925, 0.97575, 0.99, 1 - 1e-9):
            expected = float(norm.ppf(p))
            self.assertAlmostEqual(ref.norm_ppf(p), expected, delta=1.2e-9 * max(1.0, abs(expected)))

    def test_rhat_and_ess_match_arviz(self):
        try:
            import arviz as az
        except ImportError:
            self.skipTest("arviz is not installed")
        for chains in self.chains():
            self.assertAlmostEqual(ref.rhat(chains), float(az.rhat(chains)), delta=1e-7)
            expected = float(az.ess(chains))
            self.assertAlmostEqual(ref.ess_bulk(chains), expected, delta=1e-6 * expected)


class RecurringPeaks(unittest.TestCase):
    def test_finds_the_peaks_of_the_trials_and_nothing_without_them(self):
        weeks = [(7, 2), (24, 2), (47, 3)]
        for kind, want in (("seasonal_flat", weeks), ("count", weeks), ("monthly", [(1, 1), (5, 1), (11, 1)]), ("no_season", []), ("growing", [])):
            d = synthetic.trial(kind, "large", 0)
            self.assertEqual(ref.recurring_peaks(d["kpi"], d["periods_per_year"]), want, kind)

    def test_needs_two_years_and_a_spread(self):
        rng = np.random.default_rng(14)
        self.assertEqual(ref.recurring_peaks(rng.normal(size=103), 52.18), [])
        self.assertEqual(ref.recurring_peaks(np.ones(156), 52.18), [])
        self.assertEqual(ref.recurring_peaks(rng.normal(size=520), 52.18), [])

    def test_a_peak_across_the_turn_of_the_year_is_one_run(self):
        y = 10.0 + np.random.default_rng(15).normal(0.0, 0.1, 156)
        for year in range(3):
            y[[52 * year + 51, 52 * year, 52 * year + 1]] += 5.0
        self.assertEqual(ref.recurring_peaks(y, 52.18), [(51, 3)])
        y[[20, 72, 124]] += 5.0
        self.assertEqual(ref.recurring_peaks(y, 52.18), [(20, 1), (51, 3)])
        # Two peak months fill most of a three-month window, so neither stands out from its median.
        months = 10.0 + np.random.default_rng(15).normal(0.0, 0.1, 36)
        months[[11, 23, 35, 0, 12, 24]] += 5.0
        self.assertEqual(ref.recurring_peaks(months, 12.0), [])

    def test_a_peak_must_rise_in_every_year(self):
        y = 10.0 + np.random.default_rng(16).normal(0.0, 0.1, 104)
        y[[20, 72]] += 3.0
        y[30] += 3.0
        self.assertEqual(ref.recurring_peaks(y, 52.18), [(20, 1)])

    def test_running_median(self):
        self.assertEqual(ref.running_median([5.0, 1.0, 3.0, 2.0, 4.0], 1), [3.0, 3.0, 2.0, 3.0, 3.0])
        self.assertEqual(ref.running_median([4.0, 1.0, 3.0], 2), [3.0, 3.0, 3.0])


class Reliability(unittest.TestCase):
    def flags(self, dataset: dict) -> tuple[dict, dict]:
        base, _ = synthetic.base_design(dataset)
        flags = ref.data_flags(dataset["spend"], base.shape[1], dataset["kpi"], dataset["config"]["period"])
        return flags, dict(zip(dataset["channels"], flags["channels"]))

    def test_default_config_follows_the_length(self):
        weeks = synthetic.WEEKS_PER_YEAR
        self.assertEqual(ref.default_config(156, weeks)["n_knots"], 4)
        self.assertEqual(ref.default_config(156, weeks)["fourier_order"], 8)
        self.assertEqual(ref.default_config(52, weeks)["fourier_order"], 8)
        self.assertEqual(ref.default_config(52, weeks)["n_knots"], 2)
        self.assertEqual(
            ref.default_config(51, weeks),
            {"n_knots": 1, "fourier_order": 0, "period": weeks, "max_lag": 8, "season_sd": 1.0, "season_power": 1.0, "group_rho": 0.5, "first_weekday": -1},
        )
        self.assertEqual(ref.default_config(36, 12.0)["n_knots"], 4)
        self.assertEqual(ref.default_config(36, 12.0)["fourier_order"], 6)
        self.assertEqual(ref.default_config(11, 12.0)["fourier_order"], 0)
        self.assertEqual(ref.default_config(730, 365.25)["fourier_order"], 8)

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
        np.testing.assert_array_equal(ref.coef_sd(config, 4 + 4), np.full(8, ref.COEF_SD))

    def test_a_config_without_the_prior_keys_takes_the_defaults(self):
        config = {"n_knots": 1, "fourier_order": 2, "period": 52.0, "max_lag": 8}
        np.testing.assert_allclose(ref.coef_sd(config, 1 + 4), [ref.COEF_SD, 1.0, 1.0, 0.5, 0.5], rtol=1e-15)
        dataset = synthetic.weekly_mixed()
        dataset = {**dataset, "group": [0] * len(dataset["channels"]), "config": {k: v for k, v in dataset["config"].items() if k != "group_rho"}}
        self.assertEqual(synthetic.model_data(dataset).group_rho, ref.GROUP_RHO)

    def test_the_seasonal_columns_are_at_most_the_periods(self):
        self.assertEqual(ref.fourier_design(8, 52.0, 4).shape, (8, 8))
        for order in (5, -1):
            with self.assertRaises(ValueError):
                ref.fourier_design(8, 52.0, order)

    def test_weekly_3ch_is_flagged_only_for_its_season(self):
        # Its search and social spend follow the KPI's yearly season; video runs in short bursts.
        flags, by_name = self.flags(synthetic.weekly_3ch())
        self.assertEqual(flags["data_level"], "medium")
        self.assertGreater(flags["kpi_calendar_share"], ref.SEASON_OVERLAP)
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
        self.assertTrue(all(math.isnan(ch["calendar_share"]) for ch in by_name.values()))

    def test_calendar_share(self):
        rng = np.random.default_rng(12)
        year = np.sin(2.0 * math.pi * np.arange(52) / 52.0)
        self.assertAlmostEqual(ref.calendar_share(np.tile(year, 3), 52.18), 1.0, places=12)
        noise = [ref.calendar_share(rng.normal(size=104), 52.18) for _ in range(200)]
        self.assertLess(abs(float(np.mean(noise))), 0.05)
        self.assertTrue(math.isnan(ref.calendar_share(np.ones(156), 52.18)))
        self.assertTrue(math.isnan(ref.calendar_share(rng.normal(size=103), 52.18)))
        self.assertFalse(math.isnan(ref.calendar_share(rng.normal(size=24), 12.0)))
        # By its definition: profile means per bin, sums from the first period.
        x = rng.normal(size=30)
        p = 12
        profile = [x[b::p].mean() for b in range(p)]
        ssr = sum((x[i] - profile[i % p]) ** 2 for i in range(30))
        sst = sum((x - x.mean()) ** 2)
        self.assertAlmostEqual(ref.calendar_share(x, 12.0), 1.0 - (ssr / 18) / (sst / 29), places=12)

    def test_seasonal_overlap_needs_both_series(self):
        t = np.arange(156)
        peaks = (t % 52 < 4).astype(float)
        rng = np.random.default_rng(13)
        flat = rng.lognormal(0.0, 0.3, 156)
        seasonal = 1.0 + 3.0 * peaks + 0.1 * rng.normal(size=156)
        spend = np.column_stack([seasonal, flat])
        with_season = ref.data_flags(spend, 5, 10.0 + 5.0 * peaks + rng.normal(size=156), 52.18)
        self.assertGreater(with_season["kpi_calendar_share"], ref.SEASON_OVERLAP)
        self.assertEqual(with_season["channels"][0]["flags"], ["seasonal_overlap"])
        self.assertEqual(with_season["channels"][1]["flags"], [])
        without = ref.data_flags(spend, 5, 10.0 + rng.normal(size=156), 52.18)
        self.assertLess(without["kpi_calendar_share"], ref.SEASON_OVERLAP)
        self.assertEqual(without["channels"][0]["flags"], [])
        short = ref.data_flags(spend[:103], 5, 10.0 + 5.0 * peaks[:103], 52.18)
        self.assertEqual([ch["flags"] for ch in short["channels"]], [["season_unchecked"]] * 2)
        monthly = ref.data_flags(spend[:24], 2, 10.0 + rng.normal(size=24), 12.0)
        self.assertNotIn("season_unchecked", monthly["channels"][0]["flags"])

    def test_effect_flags(self):
        self.assertEqual(ref.effect_flags(0.0199), ["small_effect"])
        self.assertEqual(ref.effect_flags(ref.MIN_EFFECT_SHARE), [])
        self.assertEqual(ref.effect_flags(0.3), [])
        self.assertEqual(ref.effect_flags(math.nan), [])

    def test_weekly_short_has_too_little_data(self):
        flags, _ = self.flags(synthetic.weekly_short())
        self.assertEqual(flags["data_level"], "low")
        self.assertLess(flags["points_per_effect"], ref.RATIO_LOW)

    def one_channel(self, **spec) -> ref.ModelData:
        """A model of one channel whose description is `spec`; only its priors matter here."""
        dataset = synthetic.weekly_mixed()
        return ref.build_model_data(
            dataset["kpi"],
            dataset["spend"][:, :1],
            synthetic.base_design(dataset)[0],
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
        prior = rng.normal(ref.ROI_MU, ref.ROI_SD, (4, 500, 1))
        stuck = rng.normal(0.0, 0.1, (4, 500, 1))
        stuck[0] += 0.5
        data = self.one_channel()
        got = [ref.posterior_flags(d, data)[0]["flags"] for d in (tight, moderate, wide, prior, stuck)]
        self.assertEqual(got[0], [])
        self.assertEqual(got[1], ["moderate_interval"])
        self.assertEqual(got[2], ["wide_interval"])
        self.assertEqual(got[3], ["prior_dominated", "wide_interval"])
        self.assertIn("not_converged", got[4])

    def test_contraction_is_against_the_channels_own_prior(self):
        draws = np.random.default_rng(10).normal(0.0, 0.5, (4, 500, 1))
        wide_prior = ref.posterior_flags(draws, self.one_channel(roi_sd=1.0))[0]
        narrow_prior = ref.posterior_flags(draws, self.one_channel(roi_sd=0.5))[0]
        variance = float(draws.var())
        self.assertAlmostEqual(wide_prior["contraction"], 1.0 - variance, places=12)
        self.assertAlmostEqual(narrow_prior["contraction"], 1.0 - variance / 0.25, places=12)
        self.assertNotIn("prior_dominated", wide_prior["flags"])
        self.assertIn("prior_dominated", narrow_prior["flags"])

    def test_a_share_is_flagged_on_the_share(self):
        data = self.one_channel(effect="share")
        self.assertTrue(data.is_share[0])
        prior = ref.trigamma(ref.SHARE_A) + ref.trigamma(ref.SHARE_B)
        self.assertAlmostEqual(ref.effect_prior_variance(data)[0], prior, places=14)
        draws = np.random.default_rng(11).normal(-3.0, 0.4, (4, 500, 1))
        got = ref.posterior_flags(draws, data)[0]
        lo, hi = np.quantile(draws.reshape(-1), [0.05, 0.95])
        share = lambda v: 1.0 / (1.0 + math.exp(-v))
        self.assertAlmostEqual(got["interval_ratio"], share(hi) / share(lo), places=12)
        self.assertLess(got["interval_ratio"], math.exp(hi - lo))
        self.assertAlmostEqual(got["contraction"], 1.0 - float(draws.var()) / prior, places=12)

    def test_a_chain_that_never_moved_is_not_converged(self):
        stuck = np.full((4, 500, 1), 0.3)
        got = ref.posterior_flags(stuck, self.one_channel())[0]
        self.assertTrue(math.isnan(got["rhat"]))
        self.assertIn("not_converged", got["flags"])

    def test_trigamma(self):
        self.assertAlmostEqual(ref.trigamma(1.0), math.pi**2 / 6.0, delta=1e-15)
        self.assertAlmostEqual(ref.trigamma(0.5), math.pi**2 / 2.0, delta=1e-14)
        self.assertAlmostEqual(ref.trigamma(2.0), math.pi**2 / 6.0 - 1.0, delta=1e-15)
        for x in (0.3, 7.5, 20.0, 99.0, 1e4):
            self.assertAlmostEqual(ref.trigamma(x), ref.trigamma(x + 1.0) + 1.0 / x**2, delta=1e-14 * ref.trigamma(x))

    def test_baseline_flags(self):
        self.assertEqual(ref.baseline_flags(-0.01), ["negative_baseline"])
        self.assertEqual(ref.baseline_flags(0.0), [])
        self.assertEqual(ref.baseline_flags(0.7), [])
        self.assertEqual(ref.baseline_flags(math.nan), [])

    def test_run_flags(self):
        self.assertEqual(ref.run_flags(0, 1000), [])
        self.assertEqual(ref.run_flags(1, 1000), ["divergent_transitions"])
        self.assertEqual(ref.run_flags(9, 1000), ["divergent_transitions"])
        self.assertEqual(ref.run_flags(10, 1000), ["divergent_transitions", "many_divergent_transitions"])
        self.assertEqual(ref.label("high", ref.run_flags(1, 1000)), "medium")
        self.assertEqual(ref.label("high", ref.run_flags(10, 1000)), "low")

    def test_data_flags_read_the_channels_variable(self):
        dataset = synthetic.weekly_mixed()
        base, _ = synthetic.base_design(dataset)
        posts = dataset["channels"].index("posts")
        args = (base.shape[1], dataset["kpi"], dataset["config"]["period"])
        on_variable = ref.data_flags(dataset["media"], *args)["channels"][posts]["flags"]
        on_spend = ref.data_flags(dataset["spend"], *args)["channels"][posts]["flags"]
        self.assertEqual(on_variable, [])
        self.assertIn("few_active_periods", on_spend)

    def test_label_rules(self):
        self.assertEqual(ref.label("high", []), "high")
        self.assertEqual(ref.label("medium", []), "high")
        self.assertEqual(ref.label("high", ["collinear"]), "medium")
        self.assertEqual(ref.label("medium", ["moderate_interval", "low_variation"]), "medium")
        self.assertEqual(ref.label("high", ["wide_interval"]), "low")
        self.assertEqual(ref.label("high", ["prior_dominated"]), "low")
        self.assertEqual(ref.label("high", ["not_converged"]), "low")
        self.assertEqual(ref.label("high", ["reported_outcome"]), "low")
        self.assertEqual(ref.label("high", ["reported_kpi"]), "low")
        self.assertEqual(ref.label("high", ["demand_harvesting"]), "medium")
        self.assertEqual(ref.label("high", ["negative_baseline"]), "low")
        self.assertEqual(ref.label("high", ["no_search_volume"]), "medium")
        self.assertEqual(ref.label("high", ["divergent_transitions"]), "medium")
        self.assertEqual(ref.label("high", ["many_divergent_transitions"]), "low")
        self.assertEqual(ref.label("high", ["seasonal_overlap"]), "low")
        self.assertEqual(ref.label("high", ["season_unchecked"]), "low")
        self.assertEqual(ref.label("high", ["small_effect"]), "low")
        self.assertEqual(ref.label("low", []), "low")


class Results(unittest.TestCase):
    def test_summarize_is_numpys_mean_and_quantiles(self):
        values = np.random.default_rng(4).normal(size=(37, 3))
        got = ref.summarize(values)
        np.testing.assert_array_equal(got["mean"], values.mean(axis=0))
        for name, q in zip(("q05", "q50", "q95"), ref.SUMMARY_QUANTILES):
            np.testing.assert_array_equal(got[name], np.quantile(values, q, axis=0))

    def test_summarize_is_nan_where_a_draw_is(self):
        values = np.array([[1.0, 2.0], [np.nan, 3.0], [2.0, 4.0]])
        got = ref.summarize(values)
        for stat in got.values():
            self.assertTrue(np.isnan(stat[0]))
            self.assertFalse(np.isnan(stat[1]))

    def test_marginal_roi_is_the_slope_of_the_response_curve(self):
        dataset = synthetic.weekly_mixed()
        data = synthetic.model_data(dataset)
        theta = make_fixtures.theta_near_start(np.random.default_rng(5), data)
        p = ref.constrain(theta, data)
        h = 1e-5
        for c in range(data.n_channels):
            got = ref.marginal_roi(theta, data, c)
            if data.spend_total[c] == 0.0:
                self.assertTrue(math.isnan(got))
                continue
            lo, hi = ref.response_curve(theta, data, c, np.array([1.0 - h, 1.0 + h]))
            self.assertAlmostEqual(got, (hi - lo) / (2 * h) * data.kpi_value / data.spend_total[c], delta=1e-7 * got)
            if data.is_rf[c]:
                self.assertAlmostEqual(got, p["roi"][c], delta=1e-13 * got)
            else:
                self.assertLess(got, p["roi"][c])

    def test_results_follow_the_draws(self):
        dataset = synthetic.weekly_count()
        data = synthetic.model_data(dataset)
        rng = np.random.default_rng(6)
        draws = np.array([make_fixtures.theta_near_start(rng, data) for _ in range(5)])
        got = ref.results(draws, data, np.array([0.0, 1.0]))
        totals = np.array([ref.constrain(t, data)["effect"] * data.effect_scale for t in draws])
        np.testing.assert_allclose(got["contribution"]["mean"], totals.mean(axis=0), rtol=1e-14)
        np.testing.assert_allclose(got["response_curves"]["q50"][:, 1], np.median(totals, axis=0), rtol=1e-12)
        np.testing.assert_array_equal(got["response_curves"]["q95"][:, 0], 0.0)
        self.assertEqual(got["contributions"]["mean"].shape, (data.n_times, data.n_channels))
        shares = []
        for t, total in zip(draws, totals):
            baseline, contrib = ref.decompose(t, data)
            np.testing.assert_allclose(contrib.sum(axis=0), total, rtol=1e-12)
            shares.append(baseline.sum() / (baseline.sum() + total.sum()))
        np.testing.assert_allclose(got["baseline_share"]["q50"], np.median(shares), rtol=1e-12)

    def test_baseline_share(self):
        self.assertEqual(ref.baseline_share([3.0, 1.0], [1.0, 3.0]), 0.5)
        self.assertEqual(ref.baseline_share([-1.0, 0.0], [2.0]), -1.0)
        self.assertEqual(ref.baseline_share([2.0], []), 1.0)


class Reallocation(unittest.TestCase):
    def draws(self, make, n: int = 9) -> tuple[ref.ModelData, np.ndarray]:
        data = synthetic.model_data(make())
        rng = np.random.default_rng(12)
        return data, np.array([make_fixtures.theta_near_start(rng, data) for _ in range(n)])

    def test_the_present_budget_does_no_worse_than_the_present_spend(self):
        data, draws = self.draws(synthetic.weekly_3ch)
        got = ref.reallocate(draws, data)
        self.assertAlmostEqual(got["budget"], float(data.spend_total.sum()), delta=1e-9)
        self.assertGreaterEqual(got["uplift"]["mean"], 0.0)
        self.assertEqual(sum(got["steps_taken"]), ref.REALLOCATION_STEPS)
        lower, upper = 1.0 - ref.REALLOCATION_RANGE, 1.0 + ref.REALLOCATION_RANGE
        self.assertTrue(np.all(got["spend_after"] >= lower * data.spend_total - 1e-9))
        self.assertTrue(np.all(got["spend_after"] <= upper * data.spend_total))

    def test_no_room_to_move_moves_nothing(self):
        data, draws = self.draws(synthetic.weekly_mixed)
        ones = np.ones(data.n_channels)
        got = ref.reallocate(draws, data, lower=ones, upper=ones)
        np.testing.assert_allclose(got["spend_after"], data.spend_total, rtol=1e-12)
        self.assertAlmostEqual(got["uplift"]["mean"], 0.0, delta=1e-9)
        self.assertTrue(np.isnan(got["roi_after"]["mean"][3]))

    def test_the_bounds_follow_the_budget(self):
        # Meridian's bounds: (1 -+ range) x budget x present share.
        data, draws = self.draws(synthetic.weekly_3ch, 3)
        spend = data.spend_total
        for scale in [0.5, 1.5, 10.0]:
            got = ref.reallocate(draws, data, budget=scale * spend.sum(), steps=50)
            self.assertAlmostEqual(got["budget"], scale * spend.sum(), delta=1e-9 * scale * spend.sum())
            self.assertTrue(np.all(got["spend_after"] >= 0.7 * scale * spend * (1 - 1e-12)))
            self.assertTrue(np.all(got["spend_after"] <= 1.3 * scale * spend * (1 + 1e-12)))
        zero = ref.reallocate(draws, data, budget=0.0, steps=50)
        self.assertEqual(zero["budget"], 0.0)
        np.testing.assert_array_equal(zero["spend_after"], np.zeros(3))
        self.assertEqual(zero["steps_taken"], [0, 0, 0])

    def test_a_budget_the_bounds_leave_out_is_brought_to_the_nearer_end(self):
        data, draws = self.draws(synthetic.weekly_3ch, 3)
        spend = data.spend_total
        ones = np.ones(data.n_channels)
        above = ref.reallocate(draws, data, budget=2 * spend.sum(), lower=1.2 * ones, upper=1.5 * ones, steps=50)
        self.assertAlmostEqual(above["budget"], 1.2 * 2 * spend.sum(), delta=1e-6)
        np.testing.assert_allclose(above["spend_after"], 1.2 * 2 * spend, rtol=1e-12)
        below = ref.reallocate(draws, data, lower=0.2 * ones, upper=0.5 * ones, steps=50)
        self.assertAlmostEqual(below["budget"], 0.5 * spend.sum(), delta=1e-6)

    def test_the_steps_go_where_the_mean_curve_gains_most(self):
        # Against every split of 20 steps between two channels, the third held at its bound.
        data, draws = self.draws(synthetic.weekly_3ch, 4)
        spend = data.spend_total
        lower = np.array([0.5, 0.5, 1.0])
        upper = np.array([2.0, 2.0, 1.0])
        budget = float(0.5 * spend[0] + 0.5 * spend[1] + spend[2] + 0.6 * (spend[0] + spend[1]))
        got = ref.reallocate(draws, data, budget, lower, upper, steps=20)
        step = 0.6 * (spend[0] + spend[1]) / 20

        def mean_total(k: int) -> float:
            m0 = (0.5 * spend[0] + k * step) / spend[0]
            m1 = (0.5 * spend[1] + (20 - k) * step) / spend[1]
            if m0 > 2.0 or m1 > 2.0:
                return -math.inf
            return float(
                np.mean([ref.response_curve(t, data, 0, np.array([m0]))[0] + ref.response_curve(t, data, 1, np.array([m1]))[0] for t in draws])
            )

        best = max(range(21), key=mean_total)
        self.assertEqual(got["steps_taken"][:2], [best, 20 - best])


class ReallocationRefusals(unittest.TestCase):
    def test_bounds_budget_and_steps_it_cannot_use_are_refused(self):
        data = synthetic.model_data(synthetic.weekly_3ch())
        draws = np.array([make_fixtures.theta_near_start(np.random.default_rng(15), data)])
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
        ]
        for kwargs in bad:
            with self.subTest(**{k: str(v) for k, v in kwargs.items()}), self.assertRaises(ValueError):
                ref.reallocate(draws, data, **kwargs)
        ref.reallocate(draws, data, lower=0.0 * ones, upper=ones, steps=1)


class Forecast(unittest.TestCase):
    def setUp(self):
        self.data = synthetic.model_data(synthetic.weekly_3ch())
        rng = np.random.default_rng(13)
        self.draws = np.array([make_fixtures.theta_near_start(rng, self.data) for _ in range(5)])

    def plan(self, horizon: int, scale: float = 1.0) -> tuple[np.ndarray, np.ndarray]:
        data = self.data
        base = np.zeros((horizon, data.n_base))
        media = data.media[-horizon:] * data.media_median * scale if scale else np.zeros((horizon, data.n_channels))
        return base, media

    def test_future_base_design_holds_the_trend_and_standardises_planned_controls(self):
        config = {"n_knots": 3, "fourier_order": 1, "period": 4.0, "max_lag": 0}
        controls = [np.array([1.0, 3.0, 1.0, 3.0]), np.array([5.0, 5.0, 5.0, 5.0])]
        base, assumed = ref.future_base_design(4, config, 2, controls, [None, np.array([7.0, 5.0])])
        self.assertEqual(assumed, [0])
        np.testing.assert_array_equal(base[:, :3], [[0.0, 0.0, 1.0], [0.0, 0.0, 1.0]])
        np.testing.assert_allclose(base[:, 3:5], [[0.0, 1.0], [1.0, 0.0]], atol=1e-15)
        np.testing.assert_array_equal(base[:, 5:], 0.0)
        planned, _ = ref.future_base_design(4, config, 1, controls, [np.array([4.0]), None])
        self.assertEqual(planned[0, 5], 2.0)
        with self.assertRaises(ValueError):
            ref.future_base_design(4, config, 2, controls, [np.array([1.0]), None])
        with self.assertRaises(ValueError):
            ref.future_base_design(4, config, -1, controls, [])
        with self.assertRaises(ValueError):
            ref.future_base_design(4, config, 2, controls, [None, None, np.zeros(2)])
        short, assumed = ref.future_base_design(4, config, 2, controls, [])
        self.assertEqual((short.shape, assumed), ((2, 7), [0, 1]))

    def test_expected_is_baseline_plus_contributions(self):
        base, media = self.plan(13)
        got = ref.forecast(self.draws[:1], self.data, base, media)
        fit = got["baseline"]["mean"] + got["contributions"]["mean"].sum(axis=1)
        np.testing.assert_allclose(got["expected"]["mean"], fit, rtol=1e-12)
        self.assertAlmostEqual(got["uplift"]["mean"], got["channel_totals"]["mean"].sum(), delta=1e-9)
        self.assertNotIn("predicted", got)

    def test_without_planned_spend_the_carryover_ends_after_max_lag(self):
        base, media = self.plan(20, scale=0.0)
        got = ref.forecast(self.draws[:1], self.data, base, media)
        contributions = got["contributions"]["mean"]
        np.testing.assert_array_equal(contributions[self.data.max_lag :], 0.0)
        self.assertTrue(np.all(np.diff(contributions, axis=0) <= 0.0))

    def test_the_noise_seed_fixes_the_predicted_kpi(self):
        base, media = self.plan(13)
        one = ref.forecast(self.draws, self.data, base, media, noise_seed=1)
        again = ref.forecast(self.draws, self.data, base, media, noise_seed=1)
        other = ref.forecast(self.draws, self.data, base, media, noise_seed=2)
        self.assertEqual(one["predicted_total"]["mean"], again["predicted_total"]["mean"])
        self.assertNotEqual(one["predicted_total"]["mean"], other["predicted_total"]["mean"])

    def test_a_plan_it_cannot_use_is_refused(self):
        base, media = self.plan(13)
        bad = media.copy()
        bad[2, 0] = -1.0
        for plan_base, plan_media in ((base, media[:5]), (base, bad), (base[:, 1:], media)):
            with self.assertRaises(ValueError):
                ref.forecast(self.draws[:1], self.data, plan_base, plan_media)


class Comparison(unittest.TestCase):
    def test_holdout_length_is_a_tenth_rounded_up(self):
        got = [ref.holdout_length(t) for t in (1, 9, 10, 11, 104, 130, 156)]
        self.assertEqual(got, [1, 1, 1, 2, 11, 13, 16])

    def test_mape_leaves_out_the_periods_with_no_kpi(self):
        got = ref.fit_metrics(np.array([0.0, 2.0, 4.0, 0.0, 5.0]), np.array([1.0, 2.0, 3.0, 0.0, 6.0]))
        self.assertAlmostEqual(got["r2"], 1.0 - 3.0 / 20.8, delta=1e-15)
        self.assertAlmostEqual(got["mape"], 0.45 / 3.0, delta=1e-15)
        self.assertEqual(got["mape_excluded"], 2)
        self.assertAlmostEqual(got["wmape"], 3.0 / 11.0, delta=1e-15)

    def test_nan_where_there_is_nothing_to_divide_by(self):
        constant = ref.fit_metrics(np.array([2.0, 2.0]), np.array([1.0, 3.0]))
        self.assertTrue(math.isnan(constant["r2"]))
        zeros = ref.fit_metrics(np.array([0.0, 0.0]), np.array([1.0, 0.0]))
        self.assertTrue(all(math.isnan(zeros[k]) for k in ("r2", "mape", "wmape")))
        with self.assertRaises(ValueError):
            ref.fit_metrics(np.array([1.0, 2.0]), np.array([1.0]))

    def test_fitted_is_baseline_plus_contributions(self):
        data = synthetic.model_data(synthetic.weekly_3ch())
        theta = make_fixtures.theta_near_start(np.random.default_rng(14), data)
        baseline, contrib = ref.decompose(theta, data)
        np.testing.assert_allclose(ref.fitted(theta[None, :], data), baseline + contrib.sum(axis=1), rtol=1e-12)


class Preparation(unittest.TestCase):
    def test_weekly_sums_keep_whole_weeks_only(self):
        dataset = synthetic.daily_2ch()
        table = np.column_stack([dataset["kpi"], dataset["spend"]])
        starts, weekly, dropped = ref.resample_weekly(dataset["dates"], table)
        self.assertTrue(all(dt.date.fromisoformat(s).weekday() == 0 for s in starts))
        self.assertEqual(len(starts) * 7 + dropped, len(dataset["dates"]))
        self.assertEqual(dropped, 5 + 3)
        first = dataset["dates"].index(starts[0])
        np.testing.assert_allclose(weekly[0], table[first : first + 7].sum(axis=0), rtol=1e-14)
        np.testing.assert_allclose(weekly.sum(axis=0), table[first : first + 7 * len(starts)].sum(axis=0), rtol=1e-12)

    def test_gaps_are_rejected(self):
        with self.assertRaises(ValueError):
            ref.resample_weekly(["2026-01-05", "2026-01-07"], np.ones((2, 1)))


def assert_quick_estimate(test: unittest.TestCase, entry: dict, data: ref.ModelData) -> None:
    """An entry of a golden of the quick estimate is what the reference finds on `data`."""
    found = ref.quick_estimate(data)
    np.testing.assert_allclose(ref.quick_start(data), entry["start"], rtol=0, atol=1e-15)
    test.assertEqual(found["stop"], entry["stop"])
    test.assertAlmostEqual(found["logp"], entry["logp"], delta=1e-6)
    np.testing.assert_allclose(found["theta"], entry["theta"], rtol=0, atol=1e-3)
    test.assertEqual(len(entry["path"]), 20)
    for step in entry["path"]:
        early = ref.quick_estimate(data, max_iterations=step["iterations"])
        test.assertEqual(early["stop"], "iterations")
        test.assertEqual(early["evaluations"], step["evaluations"])
        test.assertAlmostEqual(early["logp"], step["logp"], delta=1e-9 * abs(step["logp"]))


class Goldens(unittest.TestCase):
    """The committed fixtures and goldens are what the reference computes today."""

    MODELLED = (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short)

    def test_fixtures_match_the_generators(self):
        for make in (*self.MODELLED, synthetic.daily_2ch, synthetic.weekly_10ch):
            dataset = make()
            read = fixture(dataset)
            self.assertEqual(read["dates"], dataset["dates"])
            np.testing.assert_allclose(read["kpi"], dataset["kpi"], rtol=0, atol=0.005)
            np.testing.assert_allclose(read["spend"], dataset["spend"], rtol=0, atol=0.005)

    def test_embedded_copies_are_current(self):
        for path, source in make_fixtures.embedded().items():
            self.assertEqual(path.read_text(), source, path.name)

    def test_transforms(self):
        g = golden("transforms.json")
        for case in g["adstock"]:
            x = np.array(case["x"])
            np.testing.assert_allclose(ref.adstock(x, case["alpha"], case["max_lag"]), case["out"], rtol=1e-13)
            np.testing.assert_allclose(
                ref.adstock_dalpha(x, case["alpha"], case["max_lag"]), case["dalpha"], rtol=1e-12, atol=1e-15
            )
        for case in g["hill"]:
            np.testing.assert_allclose(ref.hill(np.array(case["a"]), case["ec"]), case["out"], rtol=1e-14)
        for case in g["knot_design"]:
            np.testing.assert_allclose(ref.knot_design(case["n_times"], case["n_knots"]), case["rows"], atol=1e-15)
        for case in g["fourier_design"]:
            np.testing.assert_allclose(
                ref.fourier_design(case["n_times"], case["period"], case["order"]), case["rows"], atol=1e-14
            )

    def test_quick_estimate(self):
        g = golden("quick.json")
        for make in self.MODELLED:
            dataset = fixture(make())
            assert_quick_estimate(self, g[dataset["name"]], model_data(dataset))

    def test_sampler(self):
        # A trace is chaotic: a difference in the last bit grows about tenfold every few
        # transitions (measured: a start moved by 1e-15 is 4e-10 away after 25 transitions and
        # on another path after 50). Python's log, sin and cos differ in the last bit between
        # macOS and Linux, so only the first transitions can be recomputed on both.
        compared = 20
        g = golden("sampler.json")
        settings = g["settings"]
        total = settings["warmup"] + settings["draws"]
        self.assertEqual(
            [(t["dataset"], t["scale_from"]) for t in g["traces"]], [tuple(t) for t in make_fixtures.SAMPLER_TRACES]
        )
        makers = {make.__name__: make for make in self.MODELLED}

        def close(got, want):
            np.testing.assert_allclose(got, want, rtol=1e-6, atol=1e-6)

        for entry in g["traces"]:
            data = model_data(fixture(makers[entry["dataset"]]()))
            mode = np.array(entry["mode"])
            np.testing.assert_allclose(ref.quick_estimate(data)["theta"], mode, rtol=0, atol=1e-3)
            self.assertEqual(len(entry["transitions"]), total)
            self.assertEqual([t["warmup"] for t in entry["transitions"]], [i < settings["warmup"] for i in range(total)])
            self.assertEqual(len(entry["final_scale"]), data.n_params)
            trace = make_fixtures.sampler_trace(
                data, mode, entry["scale_from"], settings["warmup"], settings["draws"], transitions=compared
            )
            close(trace["start"], entry["start"])
            close(trace["initial_scale"], entry["initial_scale"])
            close(trace["initial_step"], entry["initial_step"])
            for got, want in zip(trace["transitions"], entry["transitions"]):
                for key, value in want.items():
                    if isinstance(value, (bool, int)):
                        self.assertEqual(got[key], value, key)
                    else:
                        close(got[key], value)

    def test_logp_and_gradient(self):
        g = golden("logp_grad.json")
        for make in self.MODELLED:
            dataset = fixture(make())
            entry = g[dataset["name"]]
            data = model_data(dataset)
            self.assertEqual(entry["n_params"], data.n_params)
            for point in entry["points"]:
                lp, grad = ref.logp_and_grad(np.array(point["theta"]), data)
                self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
                np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_a_seasonal_prior(self):
        g = golden("season_prior.json")
        dataset = fixture(synthetic.weekly_3ch())
        dataset["config"] = {**dataset["config"], **make_fixtures.SEASON_CONFIG}
        self.assertEqual(g["config"], dataset["config"])
        data = synthetic.model_data(dataset)
        np.testing.assert_allclose(data.coef_sd, g["coef_sd"], rtol=1e-15)
        for point in g["points"]:
            lp, grad = ref.logp_and_grad(np.array(point["theta"]), data)
            self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
            np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_a_prior_of_a_group(self):
        g = golden("group_prior.json")
        mixed = synthetic.weekly_mixed()
        dataset = make_fixtures.read_csv(BENCH / "fixtures" / "synthetic" / f"{mixed['name']}.csv", mixed)
        dataset["group"] = g["group"]
        dataset["config"] = {**dataset["config"], "group_rho": make_fixtures.GROUP_RHO}
        self.assertEqual(g["config"], dataset["config"])
        data = synthetic.model_data(dataset)
        self.assertEqual(ref.grouped_roi(data), g["pooled"])
        self.assertEqual(data.n_params, g["n_params"])
        for point in g["points"]:
            lp, grad = ref.logp_and_grad(np.array(point["theta"]), data)
            self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
            np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_decomposition(self):
        g = golden("decompose.json")
        data = model_data(fixture(synthetic.weekly_3ch()))
        theta = np.array(g["theta"])
        baseline, contrib = ref.decompose(theta, data)
        np.testing.assert_allclose(baseline, g["baseline"], rtol=1e-11)
        np.testing.assert_allclose(contrib, g["contributions"], rtol=1e-11, atol=1e-11)
        for c, curve in enumerate(g["response_curves"]):
            np.testing.assert_allclose(
                ref.response_curve(theta, data, c, np.array(g["multipliers"])), curve, rtol=1e-11
            )

    def test_results(self):
        g = golden("results.json")
        datasets = [fixture(synthetic.weekly_3ch())] + [
            make_fixtures.read_csv(BENCH / "fixtures" / "synthetic" / f"{make.__name__}.csv", make())
            for make in make_fixtures.CHANNEL_DATASETS
        ]
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            draws = np.array(entry["draws"])
            self.assertEqual(draws.shape, (make_fixtures.RESULTS_DRAWS, data.n_params))
            got = ref.results(draws, data, np.array(entry["multipliers"]))
            for name, summary in got.items():
                for stat, values in summary.items():
                    want = np.array(entry[name][stat], dtype=np.float64)
                    np.testing.assert_allclose(values, want, rtol=1e-11, atol=1e-11, err_msg=f"{name} {stat}")
            first = [ref.marginal_roi(draws[0], data, c) for c in range(data.n_channels)]
            np.testing.assert_allclose(first, np.array(entry["marginal_roi_first"], dtype=np.float64), rtol=1e-11)

    def test_reallocation(self):
        g = golden("reallocation.json")
        datasets = [fixture(synthetic.weekly_3ch())] + [
            make_fixtures.read_csv(BENCH / "fixtures" / "synthetic" / f"{make.__name__}.csv", make())
            for make in make_fixtures.CHANNEL_DATASETS[:1]
        ]
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            draws = np.array(entry["draws"])
            self.assertEqual([c["name"] for c in entry["cases"]], [c["name"] for c in make_fixtures.REALLOCATION_CASES])
            for case in entry["cases"]:
                lower = np.array(case["lower"]) if "lower" in case else None
                upper = np.array(case["upper"]) if "upper" in case else None
                got = ref.reallocate(draws, data, case.get("budget_asked"), lower, upper)
                self.assertEqual(got["steps_taken"], case["steps_taken"])
                self.assertAlmostEqual(got["budget"], case["budget"], delta=1e-9)
                np.testing.assert_allclose(got["spend_after"], case["spend_after"], rtol=1e-12)
                for name in ("contribution_before", "contribution_after", "roi_after", "total_before", "total_after", "uplift"):
                    for stat, values in got[name].items():
                        want = np.array(case[name][stat], dtype=np.float64)
                        np.testing.assert_allclose(values, want, rtol=1e-11, atol=1e-9, err_msg=f"{name} {stat}")

    def test_next_move(self):
        g = golden("next_move.json")
        self.assertEqual(g["ess_share"], ref.NEXT_MOVE_ESS_SHARE)
        datasets = [fixture(synthetic.weekly_3ch())] + [
            make_fixtures.read_csv(BENCH / "fixtures" / "synthetic" / f"{make.__name__}.csv", make())
            for make in make_fixtures.CHANNEL_DATASETS[:1]
        ]
        self.assertEqual(sorted(g["datasets"]), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g["datasets"][dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            frequency = np.array(entry["frequency"]) if "frequency" in entry else None
            for case in entry["cases"]:
                got = ref.next_move(
                    np.array(entry["draws"]), data, np.array(entry["future_base"]), np.array(case["media"]), frequency, entry["seed"]
                )
                np.testing.assert_allclose(got["ratio"], case["ratio"], rtol=1e-12)
                self.assertAlmostEqual(got["effective_draws"], case["effective_draws"], delta=1e-9)
                self.assertEqual(got["draws"], case["draws"])
        for case in g["labels"]:
            ess = math.nan if case["effective_draws"] is None else case["effective_draws"]
            flags = ref.next_move_flags(ess, case["draws"], case["n_times"], case["horizon"], case["periods_per_year"])
            self.assertEqual(flags, case["flags"])
            self.assertEqual(ref.next_move_label(case["channel_label"], flags), case["label"])

    def test_forecast(self):
        g = golden("forecast.json")
        datasets = [fixture(synthetic.weekly_3ch())] + [
            make_fixtures.read_csv(BENCH / "fixtures" / "synthetic" / f"{make.__name__}.csv", make())
            for make in make_fixtures.CHANNEL_DATASETS[:1]
        ]
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            np.testing.assert_allclose(data.media_median, entry["media_median"], rtol=1e-15)
            controls = [np.asarray(v, dtype=np.float64) for v in dataset["controls"].values()]
            frequency = np.array(entry["frequency"]) if "frequency" in entry else None
            for case in entry["cases"]:
                h = len(case["future_base"])
                planned = case.get("controls_future", [None] * len(controls))
                planned = [None if v is None else np.array(v) for v in planned]
                base, assumed = ref.future_base_design(data.n_times, entry["config"], h, controls, planned)
                self.assertEqual(assumed, case["assumed"])
                np.testing.assert_allclose(base, case["future_base"], rtol=1e-12, atol=1e-15)
                got = ref.forecast(
                    np.array(entry["draws"]), data, base, np.array(entry["media"]), frequency, case.get("noise_seed")
                )
                inputs = ("name", "future_base", "assumed", "noise_seed", "controls_future")
                self.assertEqual(sorted(got), sorted(k for k in case if k not in inputs))
                for name, summary in got.items():
                    for stat, values in summary.items():
                        want = np.array(case[name][stat], dtype=np.float64)
                        np.testing.assert_allclose(values, want, rtol=1e-11, atol=1e-9, err_msg=f"{name} {stat}")

    def test_fit(self):
        g = golden("fit.json")
        datasets = [fixture(synthetic.weekly_3ch())] + [
            make_fixtures.read_csv(BENCH / "fixtures" / "synthetic" / f"{make.__name__}.csv", make())
            for make in make_fixtures.CHANNEL_DATASETS[:1]
        ]
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            kpi = np.asarray(dataset["kpi"], dtype=np.float64)
            got = ref.fitted(np.array(entry["draws"]), data)
            np.testing.assert_allclose(got, entry["fitted"], rtol=1e-11)
            self.assertEqual(ref.fit_metrics(kpi, got)["mape_excluded"], entry["in_sample"]["mape_excluded"])
            h = ref.holdout_length(data.n_times)
            self.assertEqual(h, entry["holdout"]["length"])
            n = data.n_times - h
            train = make_fixtures.model_data(make_fixtures.head(dataset, n))[0]
            self.assertEqual(train.n_times, n)
            controls = [np.asarray(v, dtype=np.float64) for v in dataset["controls"].values()]
            base, _ = ref.future_base_design(n, entry["config"], h, [v[:n] for v in controls], [v[n:] for v in controls])
            media = np.asarray(dataset.get("media", dataset["spend"]), dtype=np.float64)[n:]
            frequency = np.asarray(dataset["frequency"], dtype=np.float64)[n:] if "frequency" in dataset else None
            held = ref.forecast(np.array(entry["holdout"]["draws"]), train, base, media, frequency)["expected"]["mean"]
            np.testing.assert_allclose(held, entry["holdout"]["fitted"], rtol=1e-11)
            pairs = ((ref.fit_metrics(kpi, got), entry["in_sample"]), (ref.fit_metrics(kpi[n:], held), entry["holdout"]["metrics"]))
            for got_metrics, want in pairs:
                for key in ("r2", "mape", "wmape"):
                    self.assertAlmostEqual(got_metrics[key], want[key], delta=1e-10 * abs(want[key]))

    def test_resample(self):
        g = golden("resample.json")
        daily = fixture(synthetic.daily_2ch())
        starts, weekly, dropped = ref.resample_weekly(daily["dates"], np.column_stack([daily["kpi"], daily["spend"]]))
        self.assertEqual(starts, g["week_starts"])
        self.assertEqual(dropped, g["dropped_days"])
        np.testing.assert_allclose(weekly, g["rows"], rtol=0, atol=0.006)

    def test_diagnostics(self):
        g = golden("diagnostics.json")
        for case in g["norm_ppf"]:
            self.assertAlmostEqual(ref.norm_ppf(case["p"]), case["z"], delta=1e-14 * max(1.0, abs(case["z"])))
        for case in g["cases"].values():
            chains = np.array(case["chains"])
            self.assertAlmostEqual(ref.rhat(chains), case["rhat"], delta=1e-12)
            self.assertAlmostEqual(ref.ess_bulk(chains), case["ess_bulk"], delta=1e-9 * case["ess_bulk"])

    def test_random(self):
        kept, now = golden("random.json")["streams"], make_fixtures.random_golden()["streams"]
        self.assertEqual(len(kept), len(now))
        for a, b in zip(kept, now):
            for key in ("seed", "chain", "u64", "uniform", "after"):
                self.assertEqual(a[key], b[key])
            # log, sin and cos differ in the last bit from one C library to another
            np.testing.assert_allclose(a["normal"], b["normal"], rtol=0, atol=1e-14)

    def test_reliability(self):
        g = golden("reliability.json")
        channel_datasets = [
            make_fixtures.read_csv(BENCH / "fixtures" / "synthetic" / f"{make.__name__}.csv", make())
            for make in make_fixtures.CHANNEL_DATASETS
        ]
        datasets = [fixture(make()) for make in self.MODELLED] + channel_datasets
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            flags = ref.data_flags(
                dataset.get("media", dataset["spend"]), entry["n_base"], dataset["kpi"], entry["periods_per_year"]
            )
            self.assertEqual(flags["data_level"], entry["data"]["data_level"])
            draws = np.array(entry["effect_draws"])
            post = ref.posterior_flags(draws, data)
            shares = make_fixtures.share_medians(draws, data)
            np.testing.assert_allclose(shares, entry["share_q50"], rtol=1e-12, atol=0)
            effect = [ref.effect_flags(m) for m in shares]
            self.assertEqual(effect, entry["effect"])
            for i, channel in enumerate(entry["data"]["channels"]):
                self.assertEqual(flags["channels"][i]["flags"], channel["flags"])
                self.assertEqual(post[i]["flags"], entry["posterior"][i]["flags"])
                self.assertAlmostEqual(post[i]["interval_ratio"], entry["posterior"][i]["interval_ratio"], places=10)
                self.assertAlmostEqual(post[i]["contraction"], entry["posterior"][i]["contraction"], places=10)
            self.assertEqual([run["divergent"] for run in entry["runs"]][:2], [0, 1])
            for run in entry["runs"]:
                self.assertEqual(ref.run_flags(run["divergent"], run["draws"]), run["flags"])
                labels = [
                    ref.label(flags["data_level"], channel["flags"] + post[i]["flags"] + effect[i] + run["flags"])
                    for i, channel in enumerate(entry["data"]["channels"])
                ]
                self.assertEqual(labels, run["labels"])

    def test_peaks(self):
        g = golden("peaks.json")
        self.assertEqual([c["name"] for c in g["cases"][: len(make_fixtures.PEAK_TRIALS)]], [f"{k}_{e}_{s}" for k, e, s in make_fixtures.PEAK_TRIALS])
        for case in g["cases"]:
            p = int(math.floor(case["periods_per_year"]))
            self.assertEqual(ref.running_median(case["kpi"], max(3, (p // 4) | 1) // 2), case["running_median"])
            self.assertEqual([list(r) for r in ref.recurring_peaks(case["kpi"], case["periods_per_year"])], case["runs"])

    def test_posterior_golden_is_usable(self):
        g = golden("posterior.json")
        for entry in g.values():
            self.assertEqual(entry["divergences"], 0)
            for name in ("log_roi", "alpha", "ec", "b"):
                for stat in entry["parameters"][name]:
                    self.assertLess(stat["rhat"], 1.01)
                    self.assertGreater(stat["ess_bulk"], 1000.0)


class Values:
    """Stands for a variable of a PyMC posterior: only its values."""

    def __init__(self, values: np.ndarray):
        self.values = values


class ChannelGoldens(unittest.TestCase):
    """The same for the datasets whose channels are more than spend with an ROI."""

    DATASETS = make_fixtures.CHANNEL_DATASETS

    @staticmethod
    def read(make) -> dict:
        dataset = make()
        return make_fixtures.read_csv(BENCH / "fixtures" / "synthetic" / f"{dataset['name']}.csv", dataset)

    def test_fixtures_hold_the_values_of_the_generators(self):
        headers = {
            "weekly_mixed": "date,kpi,search,display_spend,display_impressions,video_spend,video_reach,"
            "video_frequency,posts,promo",
            "weekly_count": "date,kpi,search,social,video",
        }
        for make in self.DATASETS:
            dataset = make()
            read = self.read(make)
            path = BENCH / "fixtures" / "synthetic" / f"{dataset['name']}.csv"
            self.assertEqual(path.read_text().split("\n")[0], headers[dataset["name"]])
            self.assertEqual(read["dates"], dataset["dates"])
            for key in ("kpi", "spend", "media", "frequency"):
                np.testing.assert_array_equal(read[key], dataset[key], key)
            self.assertEqual(list(read["controls"]), list(dataset["controls"]))
            for name, values in dataset["controls"].items():
                np.testing.assert_array_equal(read["controls"][name], values)

    def test_a_file_has_a_column_for_every_series_a_channel_needs(self):
        for make in self.DATASETS:
            dataset = make()
            columns = make_fixtures.CHANNEL_COLUMNS[dataset["name"]]
            self.assertEqual(len(columns), len(dataset["channels"]))
            for c, (spec, named) in enumerate(zip(dataset["specs"], columns)):
                has_spend = bool((dataset["spend"][:, c] > 0.0).any())
                differs = not np.array_equal(dataset["media"][:, c], dataset["spend"][:, c])
                self.assertEqual("spend" in named, has_spend)
                self.assertEqual("media" in named, differs)
                self.assertEqual("frequency" in named, spec.get("variable") == "reach_frequency")
                if "frequency" not in named:
                    self.assertFalse(dataset["frequency"][:, c].any())

    def test_embedded_dataset_has_every_series(self):
        for make in self.DATASETS:
            read = self.read(make)
            value = json.loads(make_fixtures.dataset_json(read))
            self.assertEqual(value["columns"], make_fixtures.CHANNEL_COLUMNS[read["name"]])
            self.assertEqual(value["specs"], read["specs"])
            self.assertEqual(value["kpi_value"], read["kpi_value"])
            for key in ("spend", "media", "frequency"):
                np.testing.assert_array_equal(np.array(value[key]).T, read[key])

    def test_model_description(self):
        g = golden("channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            _, names = synthetic.base_design(dataset)
            self.assertEqual(entry["base_columns"], names)
            self.assertEqual(entry["config"], dataset["config"])
            for key in ("n_times", "n_channels", "n_rf", "n_params"):
                self.assertEqual(entry[key], getattr(data, key))
            self.assertEqual([ch["name"] for ch in entry["channels"]], dataset["channels"])
            self.assertEqual([ch["variable"] == "reach_frequency" for ch in entry["channels"]], data.is_rf.tolist())
            self.assertEqual([ch["effect"] == "share" for ch in entry["channels"]], data.is_share.tolist())
            self.assertEqual(
                [ch["columns"] for ch in entry["channels"]], make_fixtures.CHANNEL_COLUMNS[dataset["name"]]
            )
            for key in ref.PRIOR_KEYS:
                self.assertEqual([ch["priors"][key] for ch in entry["channels"]], getattr(data, key).tolist())
            self.assertEqual(entry["kpi_value"], data.kpi_value)
            _, medians = ref.scale_media(dataset["media"])
            np.testing.assert_allclose(medians, entry["media_medians"], rtol=1e-13)
            np.testing.assert_allclose(data.spend_total, entry["spend_total"], rtol=1e-13)
            np.testing.assert_allclose(data.effect_scale, entry["effect_scale"], rtol=1e-13)
            np.testing.assert_allclose(data.ec_log_norm, entry["ec_log_norm"], rtol=1e-12)
            np.testing.assert_allclose(
                [data.kpi_total, data.y_mean, data.y_std],
                [entry["kpi_total"], entry["kpi_mean"], entry["kpi_std"]],
                rtol=1e-13,
            )
            np.testing.assert_allclose(ref.quick_start(data), entry["start"], rtol=0, atol=1e-15)

    def test_logp_and_gradient(self):
        g = golden("channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            rng = np.random.default_rng(make_fixtures.POINT_SEED)
            self.assertEqual(len(entry["points"]), make_fixtures.N_POINTS)
            for point in entry["points"]:
                theta = np.array(point["theta"])
                np.testing.assert_allclose(make_fixtures.theta_near_start(rng, data), theta, rtol=0, atol=1e-13)
                lp, grad = ref.logp_and_grad(theta, data)
                self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
                np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_constrained_values(self):
        g = golden("channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            for point in entry["points"]:
                kept = point["constrained"]
                p = ref.constrain(np.array(point["theta"]), data)
                self.assertEqual(sorted(kept), sorted(p))
                self.assertEqual([v is None for v in kept["roi"]], (data.spend_total <= 0.0).tolist())
                for name, values in p.items():
                    want = np.array(kept[name], dtype=np.float64).reshape(values.shape)
                    np.testing.assert_allclose(values, want, rtol=1e-12, err_msg=name)
                back = ref.unconstrain(
                    kept["effect"], kept["alpha"], kept["ec"], kept["b"], kept["sigma"], data,
                    np.array(kept["slope"])[data.is_rf],
                )
                np.testing.assert_allclose(back, point["theta"], rtol=1e-9, atol=1e-9)

    def test_decomposition(self):
        g = golden("channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            kept = entry["decomposition"]
            point = entry["points"][kept["point"]]
            theta = np.array(point["theta"])
            p = ref.constrain(theta, data)
            np.testing.assert_allclose(
                ref.media_shapes(data, p["alpha"], p["ec"], p["slope"]), kept["shapes"], rtol=1e-11, atol=1e-11
            )
            baseline, contrib = ref.decompose(theta, data)
            np.testing.assert_allclose(baseline, kept["baseline"], rtol=1e-11)
            np.testing.assert_allclose(contrib, kept["contributions"], rtol=1e-11, atol=1e-11)
            np.testing.assert_allclose(contrib.sum(axis=0), kept["contribution_totals"], rtol=1e-11)
            np.testing.assert_allclose(
                kept["contribution_totals"], np.array(point["constrained"]["effect"]) * entry["effect_scale"], rtol=1e-11
            )
            self.assertEqual(kept["multipliers"], make_fixtures.MULTIPLIERS)
            for c, curve in enumerate(kept["response_curves"]):
                np.testing.assert_allclose(
                    ref.response_curve(theta, data, c, np.array(kept["multipliers"])), curve, rtol=1e-11, atol=1e-11
                )

    def test_quick_estimate(self):
        g = golden("quick_channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            assert_quick_estimate(self, g[dataset["name"]], synthetic.model_data(dataset))

    def test_draws_of_pymc_become_the_unconstrained_vector(self):
        for make in self.DATASETS:
            data = synthetic.model_data(make())
            rng = np.random.default_rng(5)
            theta = np.array([[make_fixtures.theta_near_start(rng, data) for _ in range(3)] for _ in range(2)])
            constrained = [ref.constrain(row, data) for row in theta.reshape(-1, data.n_params)]

            def of(name: str, keep: np.ndarray, shift: float = 0.0) -> Values:
                return Values(np.array([p[name][keep] - shift for p in constrained]).reshape(2, 3, -1))

            everything = np.ones(data.n_channels, dtype=bool)
            post = {
                "log_roi": Values(theta[:, :, : data.n_channels][:, :, ~data.is_share]),
                "share": of("effect", data.is_share),
                "alpha": of("alpha", everything),
                "ec": of("ec", ~data.is_rf),
                "ec_rf_excess": of("ec", data.is_rf, ref.RF_EC_SHIFT),
                "slope": of("slope", data.is_rf),
                "b": Values(np.array([p["b"] for p in constrained]).reshape(2, 3, -1)),
                "sigma": Values(np.array([p["sigma"][0] for p in constrained]).reshape(2, 3)),
            }
            np.testing.assert_allclose(make_fixtures.unconstrained_draws(post, data), theta, rtol=1e-9, atol=1e-9)

    def test_posterior_golden_is_usable(self):
        g = golden("posterior_channels.json")
        self.assertEqual(list(g), [make.__name__ for make in self.DATASETS])
        for make in self.DATASETS:
            dataset = make()
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            _, names = synthetic.base_design(dataset)
            self.assertEqual(entry["sampler"], {**make_fixtures.SAMPLER, "seed": make_fixtures.POSTERIOR_SEED})
            self.assertEqual(entry["coordinates"], make_fixtures.coordinate_names(data, dataset["channels"], names))
            self.assertEqual(len(entry["unconstrained"]), data.n_params)
            self.assertEqual([r is None for r in entry["roi"]], (data.spend_total <= 0.0).tolist())
            self.assertEqual([s is None for s in entry["slope"]], (~data.is_rf).tolist())
            self.assertEqual(entry["divergences"], 0)
            for stat in entry["unconstrained"]:
                self.assertLess(stat["rhat"], 1.01)
                self.assertGreater(stat["ess_bulk"], 1000.0)


class TimedChannelDatasets(unittest.TestCase):
    """The committed files of the datasets that are only timed are what the reference writes."""

    FIXTURES = BENCH / "fixtures" / "synthetic"

    def test_fixture_holds_the_values_of_the_generator(self):
        self.assertEqual([make.__name__ for make in make_fixtures.TIMED_CHANNEL_DATASETS], ["weekly_10ch_mixed"])
        header = (
            "date,kpi,search,shopping,social,outdoor,affiliate,display_spend,display_impressions,native_spend,"
            "native_impressions,video_spend,video_reach,video_frequency,tv_spend,tv_reach,tv_frequency,posts,promo"
        )
        for make in make_fixtures.TIMED_CHANNEL_DATASETS:
            dataset = make()
            path = self.FIXTURES / f"{dataset['name']}.csv"
            read = make_fixtures.read_csv(path, dataset)
            self.assertEqual(path.read_text().split("\n")[0], header)
            self.assertEqual(read["dates"], dataset["dates"])
            for key in ("kpi", "spend", "media", "frequency"):
                np.testing.assert_array_equal(read[key], dataset[key], key)
            self.assertEqual(list(read["controls"]), list(dataset["controls"]))
            for name, values in dataset["controls"].items():
                np.testing.assert_array_equal(read["controls"][name], values)

    def test_file_has_a_column_for_every_series_a_channel_needs(self):
        for make in make_fixtures.TIMED_CHANNEL_DATASETS:
            dataset = make()
            columns = make_fixtures.CHANNEL_COLUMNS[dataset["name"]]
            self.assertEqual(len(columns), len(dataset["channels"]))
            for c, (spec, named) in enumerate(zip(dataset["specs"], columns)):
                differs = not np.array_equal(dataset["media"][:, c], dataset["spend"][:, c])
                self.assertEqual("spend" in named, bool((dataset["spend"][:, c] > 0.0).any()))
                self.assertEqual("media" in named, differs)
                self.assertEqual("frequency" in named, spec.get("variable") == "reach_frequency")
                if "frequency" not in named:
                    self.assertFalse(dataset["frequency"][:, c].any())

    def test_description_is_what_the_model_reads(self):
        for make in make_fixtures.TIMED_CHANNEL_DATASETS:
            dataset = make()
            read = make_fixtures.read_csv(self.FIXTURES / f"{dataset['name']}.csv", dataset)
            kept = json.loads((self.FIXTURES / f"{dataset['name']}.json").read_text())
            self.assertEqual(kept, make_fixtures.timed_description(read))
            data = synthetic.model_data(read)
            self.assertEqual(kept["n_params"], data.n_params)
            self.assertEqual([ch["variable"] == "reach_frequency" for ch in kept["channels"]], data.is_rf.tolist())
            self.assertEqual([ch["effect"] == "share" for ch in kept["channels"]], data.is_share.tolist())

    def test_weekly_10ch_mixed_has_ten_channels_of_every_kind(self):
        dataset = synthetic.weekly_10ch_mixed()
        columns = make_fixtures.CHANNEL_COLUMNS["weekly_10ch_mixed"]
        self.assertEqual(dataset["spend"].shape, (156, 10))
        self.assertEqual(sum(set(named) == {"spend"} for named in columns), 5)
        self.assertEqual(sum(set(named) == {"spend", "media"} for named in columns), 2)
        self.assertEqual(sum("frequency" in named for named in columns), 2)
        self.assertEqual(sum("spend" not in named for named in columns), 1)
        self.assertEqual(list(dataset["controls"]), ["promo"])
        data = synthetic.model_data(dataset)
        self.assertEqual((data.n_rf, int(data.is_share.sum()), data.n_params), (2, 1, 42))
        self.assertTrue(np.isfinite(ref.logp_and_grad(ref.quick_start(data), data)[0]))
        np.testing.assert_array_equal(synthetic.weekly_10ch_mixed()["kpi"], dataset["kpi"])


class Trials(unittest.TestCase):
    """The datasets bench/labels.mjs measures the labels on (synthetic.trial)."""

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


class Layers(unittest.TestCase):
    """MODEL.md "Layers": the pooled ROI, trade-offs and labels across layers."""

    def test_the_pooled_roi_of_one_channel_is_its_roi_and_of_several_weighs_by_spend(self):
        data = model_data(synthetic.weekly_3ch())
        rng = np.random.default_rng(3)
        draws = np.array([rng.normal(0.0, 0.3, data.n_params) for _ in range(20)])
        rois = np.array([ref.constrain(t, data)["roi"] for t in draws])
        one = ref.pooled_roi(draws, data, [1])
        self.assertAlmostEqual(one["q50"], float(np.quantile(rois[:, 1], 0.5)), delta=1e-12)
        both = ref.pooled_roi(draws, data, [0, 2])
        s = data.spend_total
        expected = (rois[:, 0] * s[0] + rois[:, 2] * s[2]) / (s[0] + s[2])
        self.assertAlmostEqual(both["mean"], float(expected.mean()), delta=1e-12)

    def test_a_channel_without_spend_is_left_out_of_the_pooled_roi(self):
        data = synthetic.model_data(synthetic.weekly_mixed())
        self.assertTrue(data.is_share.any())
        share = [c for c in range(data.n_channels) if data.is_share[c]]
        paid = [c for c in range(data.n_channels) if not data.is_share[c]]
        draws = np.zeros((4, data.n_params))
        self.assertTrue(math.isnan(ref.pooled_roi(draws, data, share)["q50"]))
        self.assertEqual(ref.pooled_roi(draws, data, paid)["q50"], ref.pooled_roi(draws, data, paid + share)["q50"])

    def test_correlation(self):
        self.assertAlmostEqual(ref.correlation([1, 2, 3], [3, 2, 1]), -1.0, delta=1e-15)
        self.assertAlmostEqual(ref.correlation([1, 2, 4], [1, 2, 4]), 1.0, delta=1e-15)
        self.assertTrue(math.isnan(ref.correlation([1, 1, 1], [1, 2, 3])))
        a, b = np.random.default_rng(1).normal(size=(2, 50))
        self.assertAlmostEqual(ref.correlation(a, b), float(np.corrcoef(a, b)[0, 1]), delta=1e-12)

    def test_trade_offs_flag_pairs_of_one_group_that_move_against_each_other(self):
        rng = np.random.default_rng(7)
        a = rng.normal(size=(2, 100))
        noise = rng.normal(size=(4, 2, 100))
        effect = np.stack([a, -a + 0.1 * noise[0], a + noise[1], -a + 0.1 * noise[2], noise[3]], axis=2)
        out = ref.trade_offs(effect, [0, 0, 1, 2, -1])
        self.assertEqual([o["trades_off"] for o in out], [True, True, False, False, False])
        self.assertEqual([o["partner"] for o in out], [1, 0, -1, -1, -1])
        self.assertTrue(all(math.isnan(o["correlation"]) for o in out[2:]))
        # Channel 2 joins the group: channel 0 keeps its lowest pair, 2 is its own lowest with 1.
        out = ref.trade_offs(effect, [0, 0, 0, -1, -1])
        self.assertEqual(out[0]["partner"], 1)
        self.assertEqual(out[2]["partner"], 1)
        self.assertLess(out[2]["correlation"], ref.TRADE_OFF_CORRELATION)

    def test_a_tie_goes_to_the_first_and_a_constant_channel_is_passed_over(self):
        a = np.array([[1.0, 2.0, 3.0, 5.0]])
        effect = np.stack([a, -a, -a, np.ones_like(a)], axis=2)
        out = ref.trade_offs(effect, [0, 0, 0, 0])
        self.assertEqual(out[0]["partner"], 1)
        self.assertEqual(out[3]["partner"], -1)
        self.assertFalse(out[3]["trades_off"])

    def test_lower_label(self):
        self.assertEqual(ref.lower_label("high", "medium"), "medium")
        self.assertEqual(ref.lower_label("low", "high"), "low")
        self.assertEqual(ref.lower_label("high"), "high")
        self.assertEqual(ref.lower_label(), "low")


class LayeredTrials(unittest.TestCase):
    """The datasets bench/layers.mjs measures the layers on (synthetic.layered_trial)."""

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
    """The datasets bench/data_volume.mjs measures the data-volume rule on (synthetic.volume_trial)."""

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


class Weekdays(unittest.TestCase):
    """The weekday columns of a model of days, and models without channels (MODEL.md "Baseline",
    "Channels")."""

    def test_monday_is_the_reference_and_the_columns_follow_the_days(self):
        w = ref.weekday_design(14, 3)
        self.assertEqual(w.shape, (14, 6))
        day = (3 + np.arange(14)) % 7
        np.testing.assert_array_equal(w.sum(axis=1), (day != 0).astype(float))
        for j in range(1, 7):
            np.testing.assert_array_equal(w[:, j - 1], (day == j).astype(float))

    def test_no_columns_without_a_first_weekday_and_none_by_default(self):
        self.assertEqual(ref.weekday_design(10, ref.NO_WEEKDAY).shape, (10, 0))
        self.assertEqual(ref.default_config(730, 365.25)["first_weekday"], ref.NO_WEEKDAY)
        self.assertEqual(ref.first_weekday({}), ref.NO_WEEKDAY)

    def test_a_first_weekday_out_of_range_is_refused(self):
        for bad in (-2, 7, 1.5, True, "1"):
            with self.assertRaises(ValueError):
                ref.first_weekday({"first_weekday": bad})
        with self.assertRaises(ValueError):
            ref.weekday_design(10, 7)

    def test_the_future_continues_the_days(self):
        config = {"n_knots": 2, "fourier_order": 1, "period": 365.25, "first_weekday": 5}
        future, _ = ref.future_base_design(30, config, 9, [], [])
        np.testing.assert_array_equal(future[:, 4:], ref.weekday_design(39, 5)[30:])
        np.testing.assert_array_equal(future[:, 4:], ref.weekday_design(9, 5, 30))

    def test_a_model_without_channels_has_a_baseline_and_its_noise(self):
        g = golden("daily.json")
        d = g["dataset"]
        dataset = {"name": "x", "dates": d["dates"], "kpi": np.array(d["kpi"]), "spend": np.zeros((len(d["kpi"]), 0)), "controls": {}, "config": d["config"]}
        data = model_data(dataset)
        self.assertEqual(data.n_channels, 0)
        self.assertEqual(data.n_params, data.n_base + 1)
        rng = np.random.default_rng(3)
        theta = rng.normal(0.0, 0.3, data.n_params)
        lp, grad = ref.logp_and_grad(theta, data)
        numeric = np.empty_like(theta)
        for i in range(theta.size):
            up, down = theta.copy(), theta.copy()
            up[i] += 1e-6
            down[i] -= 1e-6
            numeric[i] = (ref.logp_and_grad(up, data)[0] - ref.logp_and_grad(down, data)[0]) / 2e-6
        np.testing.assert_allclose(grad, numeric, rtol=2e-6, atol=1e-6)
        baseline, contrib = ref.decompose(theta, data)
        self.assertEqual(contrib.shape, (data.n_times, 0))
        found = ref.results(np.array([theta, theta]), data, np.array([1.0]))
        self.assertEqual(np.shape(found["roi"]["q50"]), (0,))
        np.testing.assert_allclose(found["baseline_share"]["q50"], 1.0, rtol=1e-15)
        np.testing.assert_allclose(found["baseline"]["q50"], baseline, rtol=1e-12)

    def test_the_daily_golden(self):
        # As the other goldens are checked: the log density within 1e-11 of its value, since the
        # sums over the days may end in other last bits on another machine.
        g = golden("daily.json")
        for case in g["weekday_design"]:
            columns = ref.weekday_design(case["n_times"], case["first_weekday"], case["start"]).T
            self.assertEqual(columns.tolist(), case["columns"])
        d = g["dataset"]
        spend = np.array(d["spend"])[:, None]
        for name, channels in (("no_channels", spend[:, :0]), ("one_channel", spend)):
            entry = g["models"][name]
            dataset = {"name": name, "dates": d["dates"], "kpi": np.array(d["kpi"]), "spend": channels, "controls": {}, "config": d["config"]}
            data = model_data(dataset)
            np.testing.assert_allclose(data.base.T, entry["base"], rtol=0, atol=1e-14)
            np.testing.assert_allclose(data.coef_sd, entry["coef_sd"], rtol=1e-15)
            self.assertEqual(entry["n_params"], data.n_params)
            for point in entry["points"]:
                lp, grad = ref.logp_and_grad(np.array(point["theta"]), data)
                self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
                np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)
            f = entry["forecast"]
            base, _ = ref.future_base_design(data.n_times, d["config"], len(f["future_base"]), [], [])
            np.testing.assert_allclose(base, f["future_base"], rtol=0, atol=1e-12)
            media = np.array(f["media"], dtype=np.float64).T.reshape(len(base), data.n_channels)
            got = ref.forecast(np.array(f["draws"]), data, base, media, None, f["noise_seed"])
            for key in ("expected_total", "predicted_total", "uplift"):
                for stat in ("mean", "q05", "q50", "q95"):
                    self.assertAlmostEqual(got[key][stat], f[key][stat], delta=1e-10 * max(1.0, abs(f[key][stat])), msg=f"{name} {key} {stat}")


class Spans(unittest.TestCase):
    """What a run says about spans of its periods (MODEL.md "Results over a span")."""

    def setUp(self):
        self.d = synthetic.weekly_3ch()
        self.data = model_data(self.d)
        rng = np.random.default_rng(1)
        theta = ref.quick_estimate(self.data)["theta"]
        self.draws = theta + rng.normal(0.0, 0.02, (5, self.data.n_params))

    def test_the_contributions_in_spans_that_cover_the_data_add_up_to_the_totals(self):
        t = self.data.n_times
        parts = ref.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], [(0, 50), (50, 60), (110, t - 110)])
        totals = ref.results(self.draws, self.data, np.array([1.0]))["contribution"]
        np.testing.assert_allclose(sum(np.array(p["contribution"]["mean"]) for p in parts), totals["mean"], rtol=1e-12)
        self.assertAlmostEqual(sum(p["kpi"] for p in parts), float(np.sum(self.d["kpi"])), delta=1e-6)

    def test_the_whole_data_as_one_span_gives_the_totals_and_the_rois(self):
        t = self.data.n_times
        (whole,) = ref.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], [(0, t)])
        found = ref.results(self.draws, self.data, np.array([1.0]))
        for key in ("mean", "q05", "q50", "q95"):
            np.testing.assert_allclose(whole["contribution"][key], found["contribution"][key], rtol=1e-12)
            np.testing.assert_allclose(whole["activity"][key], found["contribution"][key], rtol=1e-12)
            np.testing.assert_allclose(whole["roi"][key], found["roi"][key], rtol=1e-12)

    def test_the_activity_of_a_span_carries_over_past_it(self):
        # A span's activity counts the carryover into the next periods; what falls in it counts
        # the carryover from before. A channel without spend in the span brought nothing by it,
        # though the carryover of its earlier spend falls in it.
        (span,) = ref.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], [(60, 4)])
        within, activity = np.array(span["contribution"]["mean"]), np.array(span["activity"]["mean"])
        spent = np.asarray(self.d["spend"])[60:64].sum(axis=0) > 0
        np.testing.assert_array_equal(activity > 0, spent)
        self.assertTrue(np.all(within >= 0))
        self.assertFalse(np.allclose(within[spent], activity[spent]))

    def test_the_spans_golden(self):
        g = golden("spans.json")
        for make in (synthetic.weekly_3ch, synthetic.weekly_mixed):
            dataset = make_fixtures.read_csv(make_fixtures.FIXTURES / f"{make.__name__}.csv", make())
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            found = ref.spans(np.array(entry["draws"]), data, dataset["kpi"], dataset["spend"], [(sp["first"], sp["periods"]) for sp in entry["spans"]])
            for got, want in zip(found, entry["spans"], strict=True):
                self.assertEqual((got["first"], got["periods"]), (want["first"], want["periods"]))
                self.assertAlmostEqual(got["kpi"], want["kpi"], delta=1e-9 * abs(want["kpi"]))
                np.testing.assert_allclose(got["spend"], want["spend"], rtol=1e-12)
                for key in ("baseline", "contribution", "activity", "roi", "share"):
                    for stat in ("mean", "q05", "q50", "q95"):
                        w = np.array(want[key][stat], dtype=np.float64)
                        np.testing.assert_allclose(np.array(got[key][stat], dtype=np.float64), w, rtol=1e-10, atol=1e-10, err_msg=f"{key} {stat}")

    def test_the_truth_of_a_trial_over_spans(self):
        trial = synthetic.trial("seasonal_flat", "large", 0)
        t = len(trial["kpi"])
        whole, quarter = synthetic.span_truth(trial, [(0, t), (13, 13)])
        for i, row in enumerate(whole["channels"]):
            self.assertAlmostEqual(row["roi"], trial["true"]["roi"][i], delta=1e-9)
            self.assertAlmostEqual(row["activity"], row["within"], delta=1e-6 * row["within"])
        spend = np.asarray(trial["spend"])[13:26].sum(axis=0)
        for i, row in enumerate(quarter["channels"]):
            self.assertAlmostEqual(row["spend"], spend[i], delta=1e-9)
            self.assertEqual(row["roi"] is None, spend[i] == 0.0)

    def test_no_roi_without_spend_and_spans_outside_the_data_refused(self):
        mixed = synthetic.weekly_mixed()
        data = synthetic.model_data(mixed)
        theta = ref.quick_start(data)
        (span,) = ref.spans(np.array([theta, theta]), data, mixed["kpi"], mixed["spend"], [(10, 20)])
        spend = np.asarray(mixed["spend"])[10:30].sum(axis=0)
        for i, s in enumerate(spend):
            self.assertEqual(math.isnan(span["roi"]["q50"][i]), s == 0.0)
        for bad in ([(0, 0)], [(-1, 3)], [(self.data.n_times - 2, 3)]):
            with self.assertRaises(ValueError):
                ref.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], bad)


class EventEvaluation(unittest.TestCase):
    """The evaluation of an event and its label (MODEL.md "Evaluation of an event", "Reliability labels")."""

    def test_the_pace_is_the_mean_of_the_days_before(self):
        x = np.arange(1.0, 101.0)
        self.assertEqual(ref.event_pace(x, 60), float(np.mean(x[4:60])))
        self.assertEqual(ref.event_pace(x, 10), float(np.mean(x[:10])))
        self.assertEqual(ref.event_pace(x, 0), 0.0)

    def test_the_check_windows_are_the_latest_with_a_year_before_them_and_clear_of_declared_periods(self):
        n = 14
        self.assertEqual(ref.check_windows(730, n, [], 365.25), [716, 702, 688, 674])
        # Too little history: only the windows with a year before them.
        self.assertEqual(ref.check_windows(365 + 2 * n, n, [], 365.25), [365 + n, 365])
        self.assertEqual(ref.check_windows(365 + n - 1, n, [], 365.25), [])
        # A declared period pushes the next window before it.
        self.assertEqual(ref.check_windows(730, n, [(700, 7)], 365.25), [716, 686, 672, 658])
        self.assertEqual(ref.check_windows(730, n, [(700, 7), (690, 3)], 365.25), [716, 676, 662, 648])
        # A declared period that begins before the data still keeps the windows clear of it.
        self.assertEqual(ref.check_windows(730, n, [(-5, 720)], 365.25), [716])
        with self.assertRaises(ValueError):
            ref.check_windows(730, 0, [], 365.25)

    def test_the_effect_of_an_event_is_the_forecast_against_what_happened(self):
        g = golden("daily.json")
        d, f = g["dataset"], g["models"]["one_channel"]["forecast"]
        dataset = {"name": "x", "dates": d["dates"], "kpi": np.array(d["kpi"]), "spend": np.array(d["spend"])[:, None], "controls": {}, "config": d["config"]}
        data = model_data(dataset)
        base = np.array(f["future_base"])
        media = np.array(f["media"]).T
        draws = np.array(f["draws"])
        actual = np.linspace(1000.0, 1300.0, len(base))
        whole, head, tail = ref.event_effect(draws, data, base, media, None, actual, [(0, len(base)), (0, 4), (4, len(base) - 4)], f["noise_seed"])
        forecast = ref.forecast(draws, data, base, media, None, f["noise_seed"])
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
        negative = ref.event_effect(draws, data, base - 1e6, media, None, actual, [(0, 2)], f["noise_seed"])[0]
        self.assertLessEqual(float(negative["baseline"]["q05"]), 0.0)
        self.assertTrue(math.isnan(negative["multiplier"]["mean"]))
        self.assertEqual(negative["multiplier"]["q95"], math.inf)
        for segments, kpi in (([(0, 0)], actual), ([(5, len(base))], actual), ([(-1, 2)], actual), ([(0, 2)], actual[:-1]), ([(0, 2)], np.where(np.arange(len(base)) == 3, np.nan, actual))):
            with self.assertRaises(ValueError):
                ref.event_effect(draws, data, base, media, None, kpi, segments, f["noise_seed"])

    def test_event_multiplier(self):
        def multiplier(actual, b):
            b = np.array(b, dtype=np.float64)
            return ref.event_multiplier(actual, b, {k: float(v) for k, v in ref.summarize(b).items()})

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
        self.assertEqual(ref.event_label(800, 365.25, [(1.05, math.inf)] * 4), ("medium", ["check_windows_wide"], 0))
        self.assertEqual(ref.event_label(800, 365.25, [(1.2, math.inf), (math.nan, math.nan)])[2], 2)

    def test_the_event_fixture_is_the_trial(self):
        read = json.loads((make_fixtures.FIXTURES / make_fixtures.EVENT_FIXTURE).read_text())
        d = synthetic.event_trial("base", "large", 0)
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
        data = model_data(dataset)
        self.assertAlmostEqual(ref.event_pace(np.array(d["spend"]), len(d["spend"])), g["pace"], delta=1e-12 * g["pace"])
        base = np.array(g["future_base"])
        found = ref.event_effect(np.array(g["draws"]), data, base, np.array(g["media"])[:, None], None, g["actual"], [tuple(x) for x in g["segments"]], g["noise_seed"])
        for got, want in zip(found, g["segments_found"], strict=True):
            self.assertAlmostEqual(got["actual"], want["actual"], delta=1e-9 * abs(want["actual"]))
            for key in ("baseline", "multiplier", "uplift"):
                for stat in ("mean", "q05", "q50", "q95"):
                    self.assertAlmostEqual(float(got[key][stat]), want[key][stat], delta=1e-10 * max(1.0, abs(want[key][stat])), msg=f"{key} {stat}")
        for case in g["check_windows"]:
            self.assertEqual(ref.check_windows(case["start"], case["length"], [tuple(p) for p in case["declared"]], 365.25), case["starts"])
        for case in g["labels"]:
            checks = [tuple(math.nan if v is None else v for v in c) for c in case["checks"]]
            self.assertEqual(ref.event_label(case["n_times"], 365.25, checks, case["kpi_like"]), (case["label"], case["flags"], case["off"]))

    def test_a_control_moved_with_the_event_when_its_usual_level_changes_the_multiplier_by_5_percent(self):
        self.assertEqual(ref.EVENT_USUAL_CHANGE, 0.05)
        for multiplier, usual, moved in [(2.0, 2.11, True), (2.11, 2.0, True), (2.0, 2.09, False), (2.09, 2.0, False), (1.0, 1.05, True), (2.0, 2.0, False)]:
            self.assertEqual(ref.moved_with_event(multiplier, usual), moved, (multiplier, usual))
        for bad in (math.nan, math.inf, 0.0, -1.0):
            self.assertFalse(ref.moved_with_event(2.0, bad))
            self.assertFalse(ref.moved_with_event(bad, 2.0))

    def test_the_label_of_an_event(self):
        good = [(0.95, 1.05)] * 4
        self.assertEqual(ref.event_label(730, 365.25, good), ("high", [], 0))
        self.assertEqual(ref.event_label(364, 365.25, []), ("low", ["short_history", "no_check_windows"], 0))
        self.assertEqual(ref.event_label(400, 365.25, []), ("medium", ["no_check_windows"], 0))
        self.assertEqual(ref.event_label(730, 365.25, [(1.11, 1.3)] + good[1:]), ("medium", ["check_windows_off"], 1))
        self.assertEqual(ref.event_label(730, 365.25, [(0.7, 0.89), (1.11, 1.3)] + good[2:]), ("low", ["check_windows_off"], 2))
        # On the band itself a window is not off.
        self.assertEqual(ref.event_label(730, 365.25, [(1.1, 1.3), (0.7, 0.9)]), ("high", [], 0))
        # A window whose multiplier is not a number is off: its baseline is the least to be trusted.
        self.assertEqual(ref.event_label(730, 365.25, [(math.nan, math.nan), (0.95, 1.05)]), ("medium", ["check_windows_off"], 1))
        # Check windows of which none is as narrow as 1.25 cannot tell: medium at most.
        self.assertEqual(ref.EVENT_CHECK_WIDTH, 1.25)
        self.assertEqual(ref.event_label(730, 365.25, [(0.8, 1.2)] * 4), ("medium", ["check_windows_wide"], 0))
        self.assertEqual(ref.event_label(730, 365.25, [(0.8, 1.0), (0.8, 1.2)]), ("high", [], 0))
        self.assertEqual(ref.event_label(730, 365.25, [(0.8, 1.01), (0.7, math.inf)]), ("medium", ["check_windows_wide"], 0))
        # A control that is the KPI again makes it low, whatever the check windows say.
        self.assertEqual(ref.event_label(730, 365.25, good, True), ("low", ["kpi_like_control"], 0))
        self.assertEqual(ref.event_label(400, 365.25, [], True), ("low", ["no_check_windows", "kpi_like_control"], 0))
        self.assertEqual(ref.event_label(730, 365.25, [(0.5, 0.8), (1.2, 1.9)]), ("low", ["check_windows_off", "check_windows_wide"], 2))
        self.assertEqual(ref.event_label(730, 365.25, [(1.2, 1.4), (0.6, 1.5)]), ("medium", ["check_windows_off"], 1))
        self.assertEqual(ref.event_label(364, 365.25, [(0.6, 1.5)]), ("low", ["short_history", "check_windows_wide"], 0))
        self.assertEqual(ref.event_label(730, 365.25, [(math.nan, math.nan)]), ("medium", ["check_windows_off", "check_windows_wide"], 1))
        self.assertEqual(ref.event_label(730, 365.25, [(-0.2, -0.1)]), ("medium", ["check_windows_off", "check_windows_wide"], 1))


class EventTrials(unittest.TestCase):
    """The datasets bench/event.mjs measures the evaluation of an event on (synthetic.event_trial)."""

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
        n = synthetic.EVENT_LENGTH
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



class PeriodCurves(unittest.TestCase):
    """Response curves over sets of periods (MODEL.md "Response curves over periods")."""

    def setUp(self):
        self.d = make_fixtures.read_csv(make_fixtures.FIXTURES / "weekly_mixed.csv", synthetic.weekly_mixed())
        self.data = make_fixtures.model_data(self.d)[0]
        rng = np.random.default_rng(2)
        theta = ref.quick_estimate(self.data)["theta"]
        self.draws = theta + rng.normal(0.0, 0.02, (5, self.data.n_params))
        self.ms = [0.0, 0.5, 1.0, 1.5, 2.0, 3.0]

    def curves(self, periods, ms=None):
        return ref.period_curves(self.draws, self.data, self.d["spend"], periods, self.ms if ms is None else ms)

    def test_nothing_at_zero_and_over_every_period_the_response_curve_and_marginal_roi(self):
        t = self.data.n_times
        found = ref.results(self.draws, self.data, np.array(self.ms))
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
        (span,) = ref.spans(self.draws, self.data, self.d["kpi"], self.d["spend"], [(60, 4)])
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
        one = ref.period_curves(self.draws[:1], self.data, self.d["spend"], periods, [1.5 - h, 1.5, 1.5 + h])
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
        media = self.data.media
        zero = [t for t in range(self.data.n_times) if media[t, 0] == 0.0]
        if zero:
            spend[zero[0], 0] = 1.0
            (got,) = [c for c in ref.period_curves(self.draws, self.data, spend, [zero[0]], [0.0, 1.0, 2.0]) if c["channel"] == 0]
            self.assertEqual(got["boundary"], math.inf)
            np.testing.assert_array_equal(got["curve"]["mean"], [0.0, 0.0, 0.0])

    def test_channels_without_spend_in_the_set_are_left_out_and_bad_sets_refused(self):
        spend = np.asarray(self.d["spend"])
        quiet = [t for t in range(self.data.n_times) if spend[t, 0] == 0.0][:3]
        if quiet:
            self.assertNotIn(0, [c["channel"] for c in self.curves(quiet)])
        for periods in ([], [-1], [self.data.n_times]):
            with self.assertRaises(ValueError):
                self.curves(periods)
        for ms in ([-0.5], [math.nan], [math.inf]):
            with self.assertRaises(ValueError):
                self.curves([1, 2], ms)

    def test_a_trial_changes_nothing_at_the_present_spend_and_sums_its_changes_draw_by_draw(self):
        periods = list(range(10, 14)) + list(range(60, 64))
        c = self.data.n_channels
        same = ref.period_trial(self.draws, self.data, self.d["spend"], periods, [1.0] * c)
        for ch in same["channels"]:
            self.assertEqual(ch["change"]["q50"], 0.0)
        self.assertEqual(same["total"]["q50"], 0.0)
        ms = [0.5, 2.0, 3.0, 1.5][:c]
        trial = ref.period_trial(self.draws, self.data, self.d["spend"], periods, ms)
        curves = self.curves(periods, sorted(set(ms + [1.0])))
        for x in trial["channels"]:
            y = next(z for z in curves if z["channel"] == x["channel"])
            k = sorted(set(ms + [1.0])).index(x["multiplier"])
            self.assertEqual(x["multiplier"], ms[x["channel"]])
            self.assertAlmostEqual(x["curve"]["mean"], y["curve"]["mean"][k], delta=1e-12 * max(1.0, abs(x["curve"]["mean"])))
            self.assertAlmostEqual(x["marginal"]["mean"], y["marginal"]["mean"][k], delta=1e-12 * max(1.0, abs(x["marginal"]["mean"])))
        # One draw: the total is the sum of the changes.
        one = ref.period_trial(self.draws[:1], self.data, self.d["spend"], periods, ms)
        self.assertAlmostEqual(one["total"]["q50"], sum(x["change"]["q50"] for x in one["channels"]), delta=1e-9)
        # The means add up too; the medians need not.
        self.assertAlmostEqual(trial["total"]["mean"], sum(x["change"]["mean"] for x in trial["channels"]), delta=1e-9 * abs(trial["total"]["mean"]))
        self.assertAlmostEqual(trial["spend"], sum(x["spend"] for x in trial["channels"]), delta=1e-9)
        self.assertAlmostEqual(trial["tried"], sum(x["multiplier"] * x["spend"] for x in trial["channels"]), delta=1e-9)
        # A channel without spend in the set is left out whatever its multiplier.
        free = [i for i in range(c) if not self.data.spend_total[i] > 0]
        if free:
            other = [5.0 if i in free else 1.0 for i in range(c)]
            self.assertNotIn(free[0], [x["channel"] for x in ref.period_trial(self.draws, self.data, self.d["spend"], periods, other)["channels"]])
        # A reach-and-frequency channel's change is a straight line: (m - 1) times its curve at 1.
        for x in trial["channels"]:
            if self.data.is_rf[x["channel"]]:
                at_one = next(z for z in curves if z["channel"] == x["channel"])["curve"]["mean"][sorted(set(ms + [1.0])).index(1.0)]
                self.assertAlmostEqual(x["change"]["mean"], (x["multiplier"] - 1.0) * at_one, delta=1e-9 * max(1.0, abs(at_one)))
        with self.assertRaises(ValueError):
            ref.period_trial(self.draws, self.data, self.d["spend"], periods, ms[:-1])
        with self.assertRaises(ValueError):
            ref.period_trial(self.draws, self.data, self.d["spend"], periods, [-1.0] * c)

    def test_the_period_curves_golden(self):
        g = golden("period_curves.json")
        for make in (synthetic.weekly_3ch, synthetic.weekly_mixed):
            dataset = make_fixtures.read_csv(make_fixtures.FIXTURES / f"{make.__name__}.csv", make())
            data = make_fixtures.model_data(dataset)[0]
            case = g[dataset["name"]]
            draws = np.array(case["draws"])
            for s in case["sets"]:
                got = ref.period_curves(draws, data, dataset["spend"], s["periods"], case["multipliers"])
                self.assertEqual([c["channel"] for c in got], [c["channel"] for c in s["channels"]])
                for x, y in zip(got, s["channels"]):
                    self.assertAlmostEqual(x["spend"], y["spend"], delta=1e-12 * y["spend"])
                    self.assertAlmostEqual(x["boundary"], y["boundary"], delta=1e-12 * y["boundary"])
                    for key in ("curve", "marginal"):
                        for stat in ("mean", "q05", "q50", "q95"):
                            np.testing.assert_allclose(x[key][stat], y[key][stat], rtol=1e-12, atol=1e-12)
            for tr in case["trials"]:
                got = ref.period_trial(draws, data, dataset["spend"], tr["periods"], tr["multipliers"])
                self.assertEqual([c["channel"] for c in got["channels"]], [c["channel"] for c in tr["channels"]])
                for x, y in zip(got["channels"], tr["channels"]):
                    self.assertEqual(x["multiplier"], y["multiplier"])
                    for key in ("curve", "change", "marginal"):
                        for stat in ("mean", "q05", "q50", "q95"):
                            self.assertAlmostEqual(x[key][stat], y[key][stat], delta=1e-12 * max(1.0, abs(y[key][stat])))
                for stat in ("mean", "q05", "q50", "q95"):
                    self.assertAlmostEqual(got["total"][stat], tr["total"][stat], delta=1e-12 * max(1.0, abs(tr["total"][stat])))
                self.assertEqual((got["spend"], got["tried"]), (tr["spend"], tr["tried"]))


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
        self.assertEqual(ref.KPI_LIKE_CORRELATION, 0.95)
        kpi = np.array([10.0, 12.0, 9.0, 15.0, 11.0, 14.0])
        noise = np.array([0.3, -0.2, 0.1, -0.4, 0.2, 0.0])
        controls = [kpi, 2.0 * kpi + 1.0, kpi + noise, -kpi, np.full(6, 4.0), np.array([1.0, 0, 1, 0, 1, 0])]
        r = ref.control_correlations(kpi, controls)
        self.assertAlmostEqual(r[0], 1.0, delta=1e-12)
        self.assertAlmostEqual(r[3], -1.0, delta=1e-12)
        self.assertTrue(math.isnan(r[4]))
        self.assertEqual(ref.kpi_like_controls(kpi, controls), [k for k in (0, 1, 2) if r[k] >= 0.95])
        self.assertEqual(ref.kpi_like_controls(kpi, controls)[:2], [0, 1])
        self.assertEqual(ref.control_flags(kpi, controls), ["kpi_like_control"])
        self.assertEqual(ref.control_flags(kpi, controls[3:]), [])
        self.assertEqual(ref.control_flags(kpi, []), [])
        self.assertIn("kpi_like_control", ref.LOW_FLAGS)
        self.assertEqual(ref.label("high", ["kpi_like_control"]), "low")

    def test_the_golden_of_the_controls(self):
        g = golden("controls.json")
        self.assertEqual(g["threshold"], ref.KPI_LIKE_CORRELATION)
        for case in g["cases"]:
            got = ref.control_correlations(case["kpi"], case["controls"])
            for a, b in zip(got, case["correlations"], strict=True):
                if b is None:
                    self.assertTrue(math.isnan(a))
                else:
                    self.assertAlmostEqual(a, b, delta=1e-12)
            self.assertEqual(ref.kpi_like_controls(case["kpi"], case["controls"]), case["kpi_like"])
            self.assertEqual(ref.control_flags(case["kpi"], case["controls"]), case["flags"])
        weekly = g["cases"][0]
        # The KPI plus noise at 0.999 and 0.99, and the KPI itself; not at 0.95 here (0.945), nor
        # the true peaks, a constant or the KPI upside down.
        self.assertEqual(weekly["kpi_like"], [0, 1, 8])


if __name__ == "__main__":
    unittest.main()
