"""Checks of model_reference.py. The comparison with PyMC is skipped when pymc is not installed."""

from __future__ import annotations

import math
import unittest

import numpy as np

import dataset_models
import goldens_common
import model_reference as model
import post_reference as post
import synthetic
import transform_reference as transform
from reference_testing import plain_model_data

try:
    import pymc_model
except ImportError:
    pymc_model = None


class Model(unittest.TestCase):
    def test_gradient_matches_finite_differences(self):
        for make in (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short):
            data = plain_model_data(make())
            rng = np.random.default_rng(7)
            for _ in range(5):
                theta = goldens_common.random_theta(rng, data)
                _, grad = model.logp_and_grad(theta, data)
                numeric = np.empty_like(theta)
                for i in range(theta.size):
                    step = 1e-6 * max(1.0, abs(theta[i]))
                    up, down = theta.copy(), theta.copy()
                    up[i] += step
                    down[i] -= step
                    numeric[i] = (model.logp_and_grad(up, data)[0] - model.logp_and_grad(down, data)[0]) / (2 * step)
                np.testing.assert_allclose(grad, numeric, rtol=2e-6, atol=1e-6)

    def test_a_seasonal_prior_that_shrinks_with_order(self):
        config = {"n_knots": 2, "fourier_order": 3, "season_sd": 0.5, "season_power": 2.0}
        np.testing.assert_allclose(
            model.coef_sd(config, 8), [5.0, 5.0, 0.5, 0.5, 0.125, 0.125, 0.5 / 9, 0.5 / 9], rtol=1e-15
        )
        flat = {"n_knots": 2, "fourier_order": 3, "season_sd": model.COEF_SD, "season_power": 0.0}
        self.assertTrue(np.all(model.coef_sd(flat, 9) == model.COEF_SD))
        for bad in ({"season_sd": 0.0}, {"season_sd": math.inf}, {"season_power": -1.0}, {"season_power": math.nan}):
            with self.assertRaises(ValueError):
                model.coef_sd({**config, **bad}, 8)
        with self.assertRaises(ValueError):
            model.coef_sd(config, 7)

        dataset = synthetic.weekly_3ch()
        dataset["config"] = {**dataset["config"], "fourier_order": 6, "season_sd": 0.5, "season_power": 1.0}
        data = dataset_models.model_data(dataset)
        default = plain_model_data(dataset)
        rng = np.random.default_rng(11)
        theta = goldens_common.random_theta(rng, data)
        b = model.constrain(theta, data)["b"]
        lp, grad = model.logp_and_grad(theta, data)
        lp0, grad0 = model.logp_and_grad(theta, default)
        prior = lambda sd: float(np.sum(-0.5 * (b / sd) ** 2 - np.log(sd) - 0.5 * math.log(2 * math.pi)))
        self.assertAlmostEqual(lp - lp0, prior(data.coef_sd) - prior(np.full(b.size, model.COEF_SD)), places=9)
        numeric = np.empty_like(theta)
        for i in range(theta.size):
            step = 1e-6 * max(1.0, abs(theta[i]))
            up, down = theta.copy(), theta.copy()
            up[i] += step
            down[i] -= step
            numeric[i] = (model.logp_and_grad(up, data)[0] - model.logp_and_grad(down, data)[0]) / (2 * step)
        np.testing.assert_allclose(grad, numeric, rtol=2e-6, atol=1e-6)
        self.assertFalse(np.allclose(grad, grad0))
        with self.assertRaises(ValueError):
            model.build_model_data(dataset["kpi"], dataset["spend"], dataset_models.base_design(dataset)[0], 8, coef_sd=np.ones(3))

    def test_the_log_rois_of_a_group_share_a_correlated_prior(self):
        rng = np.random.default_rng(13)
        # The density of one group against the multivariate normal written out.
        x, mu, sd = rng.normal(0.0, 1.0, 3), np.array([0.2, 0.5, -0.1]), np.array([0.9, 0.4, 1.3])
        for rho in (0.0, 0.3, 0.9):
            cov = np.outer(sd, sd) * ((1.0 - rho) * np.eye(3) + rho)
            _, logdet = np.linalg.slogdet(cov)
            d = x - mu
            expected = -0.5 * float(d @ np.linalg.solve(cov, d)) - 0.5 * logdet - 1.5 * math.log(2 * math.pi)
            lp, grad = model.group_roi_prior(x, mu, sd, rho)
            self.assertAlmostEqual(lp, expected, places=12)
            np.testing.assert_allclose(grad, -np.linalg.solve(cov, d), rtol=1e-12, atol=1e-14)

        dataset = synthetic.weekly_3ch()
        base, _ = dataset_models.base_design(dataset)
        build = lambda **more: model.build_model_data(dataset["kpi"], dataset["spend"], base, 8, **more)
        plain = build()
        theta = goldens_common.random_theta(rng, plain)
        lp0, grad0 = model.logp_and_grad(theta, plain)
        # rho 0 is the independent prior exactly.
        lp, grad = model.logp_and_grad(theta, build(group=[0, 0, -1], group_rho=0.0))
        self.assertEqual(lp, lp0)
        np.testing.assert_array_equal(grad, grad0)
        # Two media of one group: only their prior terms change, by the joint density.
        grouped = build(group=[0, 0, -1], group_rho=0.6)
        self.assertEqual(model.grouped_roi(grouped), [[0, 1]])
        lp, grad = model.logp_and_grad(theta, grouped)
        x = theta[:2]
        own = float(np.sum(-0.5 * ((x - model.ROI_MU) / model.ROI_SD) ** 2 - math.log(model.ROI_SD) - 0.5 * math.log(2 * math.pi)))
        joint, joint_grad = model.group_roi_prior(x, np.full(2, model.ROI_MU), np.full(2, model.ROI_SD), 0.6)
        self.assertAlmostEqual(lp - lp0, joint - own, places=9)
        np.testing.assert_allclose(grad[2:], grad0[2:], rtol=0, atol=0)
        np.testing.assert_allclose(grad[:2] - grad0[:2], joint_grad + (x - model.ROI_MU) / model.ROI_SD**2, rtol=1e-9, atol=1e-12)
        # A group of one, and groups numbered apart, pool nothing more.
        self.assertEqual(model.grouped_roi(build(group=[0, 1, 1], group_rho=0.6)), [[1, 2]])
        self.assertEqual(model.grouped_roi(build(group=[3, -1, 1], group_rho=0.6)), [])
        # A share in a group keeps its own prior; the gradient holds with reach and frequency.
        extended = extended_data()
        extended.group, extended.group_rho = np.array([0, 0, 0]), 0.5
        self.assertEqual(model.grouped_roi(extended), [[0, 1]])
        for data in (grouped, extended):
            point = model.quick_start(data) + rng.normal(0.0, 0.5, data.n_params)
            _, g = model.logp_and_grad(point, data)
            numeric = np.empty_like(point)
            for i in range(point.size):
                step = 1e-6 * max(1.0, abs(point[i]))
                up, down = point.copy(), point.copy()
                up[i] += step
                down[i] -= step
                numeric[i] = (model.logp_and_grad(up, data)[0] - model.logp_and_grad(down, data)[0]) / (2 * step)
            np.testing.assert_allclose(g, numeric, rtol=2e-6, atol=1e-6)
        for bad in ({"group_rho": -0.1}, {"group_rho": 1.0}, {"group_rho": math.nan}, {"group": [0, 0]}, {"group": [0, -2, 0]}, {"group": [0, 0.5, 0]}):
            with self.assertRaises(ValueError):
                build(**bad)

    def test_quick_estimate_finds_one_mode_from_any_start(self):
        for make in (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short):
            data = plain_model_data(make())
            start = model.quick_start(data)
            found = model.quick_estimate(data)
            self.assertIn(found["stop"], ("gradient", "improvement"))
            self.assertGreater(found["logp"], model.logp_and_grad(start, data)[0])
            self.assertLess(float(np.max(np.abs(model.logp_and_grad(found["theta"], data)[1]))), 1e-2)
            rng = np.random.default_rng(3)
            for _ in range(5):
                other = model.quick_estimate(data, start + rng.normal(0.0, 1.0, start.size))
                self.assertAlmostEqual(other["logp"], found["logp"], delta=1e-6)
                np.testing.assert_allclose(other["theta"], found["theta"], rtol=0, atol=1e-3)

    def test_a_sigma_out_of_range_gives_a_density_that_is_not_finite(self):
        # As the engine's arithmetic: no Python error where sigma underflows to 0 or overflows,
        # and the quick estimate refuses every step from such a start (MODEL.md "Sampler").
        data = plain_model_data(synthetic.weekly_3ch())
        for log_sigma in (-800.0, 800.0):
            theta = model.quick_start(data)
            theta[-1] = log_sigma
            with np.errstate(all="ignore"):
                lp, _ = model.logp_and_grad(theta, data)
                found = model.quick_estimate(data, theta)
            self.assertFalse(math.isfinite(lp))
            self.assertEqual(found["stop"], "line_search")
            self.assertEqual(found["iterations"], 0)

    def test_quick_start_is_the_centre_of_the_priors(self):
        data = plain_model_data(synthetic.weekly_3ch())
        p = model.constrain(model.quick_start(data), data)
        np.testing.assert_allclose(np.log(p["roi"]), model.ROI_MU, atol=1e-15)
        np.testing.assert_allclose(p["alpha"], 0.5, atol=1e-15)
        np.testing.assert_allclose(p["ec"], model.EC_MU, atol=1e-15)
        np.testing.assert_allclose(p["b"], 0.0, atol=0)
        self.assertEqual(float(p["sigma"][0]), 1.0)

    @unittest.skipIf(pymc_model is None, "pymc is not installed")
    def test_logp_and_gradient_match_pymc(self):
        for make in (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short):
            data = plain_model_data(make())
            pm_model = pymc_model.build(data)
            rng = np.random.default_rng(11)
            for _ in range(5):
                theta = goldens_common.random_theta(rng, data)
                lp, grad = model.logp_and_grad(theta, data)
                lp_pymc, grad_pymc = pymc_model.logp_and_grad(pm_model, theta, data)
                self.assertAlmostEqual(lp, lp_pymc, delta=1e-9 * max(1.0, abs(lp_pymc)))
                np.testing.assert_allclose(grad, grad_pymc, rtol=1e-8, atol=1e-8)

    def test_contributions_and_baseline_sum_to_the_fit(self):
        dataset = synthetic.weekly_3ch()
        data = plain_model_data(dataset)
        theta = goldens_common.random_theta(np.random.default_rng(3), data)
        baseline, contrib = post.decompose(theta, data)
        p = model.constrain(theta, data)
        h = post.media_shapes(data, p["alpha"], p["ec"])
        gain = p["roi"] * data.spend_total / data.y_std
        fit = (data.base @ p["b"] + (gain * h / h.sum(axis=0)).sum(axis=1)) * data.y_std + data.y_mean
        np.testing.assert_allclose(baseline + contrib.sum(axis=1), fit, rtol=1e-12)
        np.testing.assert_allclose(contrib.sum(axis=0), p["roi"] * data.spend_total, rtol=1e-12)

    def test_response_curve_at_the_actual_spend_is_roi_times_spend(self):
        data = plain_model_data(synthetic.weekly_3ch())
        theta = goldens_common.random_theta(np.random.default_rng(5), data)
        p = model.constrain(theta, data)
        for c in range(data.n_channels):
            curve = post.response_curve(theta, data, c, np.array([0.0, 0.5, 1.0, 2.0]))
            self.assertEqual(curve[0], 0.0)
            self.assertAlmostEqual(curve[2], p["roi"][c] * data.spend_total[c], delta=1e-9 * curve[2])
            self.assertTrue(curve[1] < curve[2] < curve[3] < 2.0 * curve[2])


def extended_data(kpi_value: float = 1.0) -> model.ModelData:
    """weekly_3ch with its channels changed: impressions with priors of their own, reach and
    frequency, and a channel without spend whose effect is a share of the KPI."""
    dataset = synthetic.weekly_3ch()
    base, _ = dataset_models.base_design(dataset)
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
    return model.build_model_data(
        dataset["kpi"], spend, base, dataset["config"]["max_lag"], channels, media, frequency, kpi_value
    )


class Channels(unittest.TestCase):
    def test_default_channels_are_spend_with_an_roi(self):
        dataset = synthetic.weekly_3ch()
        base, _ = dataset_models.base_design(dataset)
        plain = plain_model_data(dataset)
        described = model.build_model_data(
            dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"], [{}, {}, {}]
        )
        theta = goldens_common.random_theta(np.random.default_rng(2), plain)
        lp, grad = model.logp_and_grad(theta, plain)
        lp_described, grad_described = model.logp_and_grad(theta, described)
        self.assertEqual(lp, lp_described)
        np.testing.assert_array_equal(grad, grad_described)
        self.assertEqual(plain.n_params, 3 * 3 + plain.n_base + 1)
        np.testing.assert_array_equal(plain.effect_scale, plain.spend_total)

    def test_parameter_count_adds_a_slope_per_reach_and_frequency_channel(self):
        data = extended_data()
        self.assertEqual(data.n_rf, 1)
        self.assertEqual(data.n_params, 3 * 3 + 1 + data.n_base + 1)
        with self.assertRaises(ValueError):
            model.unpack(np.zeros(data.n_params - 1), data)

    def test_gradient_matches_finite_differences(self):
        for kpi_value in (1.0, 2500.0):
            data = extended_data(kpi_value)
            rng = np.random.default_rng(7)
            for _ in range(5):
                theta = model.quick_start(data) + rng.normal(0.0, 0.5, data.n_params)
                _, grad = model.logp_and_grad(theta, data)
                numeric = np.empty_like(theta)
                for i in range(theta.size):
                    step = np.zeros_like(theta)
                    step[i] = 1e-6
                    numeric[i] = (model.logp_and_grad(theta + step, data)[0] - model.logp_and_grad(theta - step, data)[0]) / 2e-6
                np.testing.assert_allclose(grad, numeric, rtol=2e-6, atol=2e-6)

    def test_priors_are_normalised_densities_of_the_parameters(self):
        # Every term is written out again here from the densities, Jacobians included.
        data = extended_data()
        theta = model.quick_start(data) + np.random.default_rng(4).normal(0.0, 0.4, data.n_params)
        p = model.unpack(theta, data)
        q = model.constrain(theta, data)

        def normal(x, mu, sd):
            return -0.5 * ((x - mu) / sd) ** 2 - math.log(sd) - 0.5 * math.log(2.0 * math.pi)

        def beta_logit(x, a, b):
            return a * math.log(x) + b * math.log1p(-x) - (math.lgamma(a) + math.lgamma(b) - math.lgamma(a + b))

        def phi(z):
            return 0.5 * (1.0 + math.erf(z / math.sqrt(2.0)))

        prior = normal(p["log_roi"][0], 0.5, 0.4) + normal(p["log_roi"][1], model.ROI_MU, model.ROI_SD)
        prior += beta_logit(q["effect"][2], 2.0, 50.0)
        prior += beta_logit(q["alpha"][0], 2.0, 3.0) + sum(beta_logit(q["alpha"][c], 1.0, 1.0) for c in (1, 2))
        for c, (mu, sd) in ((0, (1.5, 0.5)), (2, (model.EC_MU, model.EC_SD))):
            frac = (q["ec"][c] - model.EC_LO) / (model.EC_HI - model.EC_LO)
            prior += normal(q["ec"][c], mu, sd) - math.log(phi((model.EC_HI - mu) / sd) - phi((model.EC_LO - mu) / sd))
            prior += math.log(model.EC_HI - model.EC_LO) + math.log(frac) + math.log1p(-frac)
        prior += normal(p["ec_raw"][1], 0.9, 0.5) + normal(p["log_slope"][0], 0.5, 0.3)
        prior += sum(normal(v, 0.0, model.COEF_SD) for v in p["b"])
        sigma = float(q["sigma"][0])
        prior += math.log(2.0) + normal(sigma, 0.0, model.SIGMA_SD) + math.log(sigma)
        h = post.media_shapes(data, q["alpha"], q["ec"], q["slope"])
        mean = data.base @ q["b"] + (q["effect"] * data.effect_scale / data.y_std * h / h.sum(axis=0)).sum(axis=1)
        likelihood = sum(normal(y, m, sigma) for y, m in zip(data.y, mean))
        lp, _ = model.logp_and_grad(theta, data)
        self.assertAlmostEqual(lp, prior + likelihood, delta=1e-9 * abs(lp))

    def test_constrain_inverts_unconstrain(self):
        data = extended_data()
        theta = model.quick_start(data) + np.random.default_rng(5).normal(0.0, 0.5, data.n_params)
        p = model.constrain(theta, data)
        back = model.unconstrain(
            p["effect"], p["alpha"], p["ec"], p["b"], float(p["sigma"][0]), data, p["slope"][data.is_rf]
        )
        np.testing.assert_allclose(back, theta, rtol=0, atol=1e-12)
        self.assertEqual(p["slope"][0], 1.0)
        self.assertTrue(p["ec"][1] > model.RF_EC_SHIFT)

    def test_quick_start_is_the_centre_of_the_priors(self):
        data = extended_data()
        p = model.constrain(model.quick_start(data), data)
        np.testing.assert_allclose(np.log(p["effect"][:2]), [0.5, model.ROI_MU], atol=1e-15)
        self.assertAlmostEqual(p["effect"][2], 2.0 / 52.0, places=15)
        np.testing.assert_allclose(p["alpha"], [0.4, 0.5, 0.5], atol=1e-15)
        np.testing.assert_allclose(p["ec"], [1.5, model.RF_EC_SHIFT + math.exp(0.9), model.EC_MU], atol=1e-14)
        np.testing.assert_allclose(p["slope"], [1.0, math.exp(0.5), 1.0], atol=1e-15)

    def test_roi_and_share_describe_the_same_contribution(self):
        for kpi_value in (1.0, 2500.0):
            data = extended_data(kpi_value)
            theta = model.quick_start(data) + np.random.default_rng(6).normal(0.0, 0.5, data.n_params)
            p = model.constrain(theta, data)
            baseline, contrib = post.decompose(theta, data)
            total = contrib.sum(axis=0)
            np.testing.assert_allclose(total[:2] * kpi_value / data.spend_total[:2], p["effect"][:2], rtol=1e-12)
            np.testing.assert_allclose(p["roi"][:2], p["effect"][:2], rtol=1e-12)
            self.assertTrue(math.isnan(p["roi"][2]))
            np.testing.assert_allclose(total / data.kpi_total, p["share"], rtol=1e-12)
            self.assertAlmostEqual(p["share"][2], p["effect"][2], places=14)
            h = post.media_shapes(data, p["alpha"], p["ec"], p["slope"])
            scaled = (p["effect"] * data.effect_scale / data.y_std * h / h.sum(axis=0)).sum(axis=1)
            fit = (data.base @ p["b"] + scaled) * data.y_std + data.y_mean
            np.testing.assert_allclose(baseline + contrib.sum(axis=1), fit, rtol=1e-12)

    def test_frequency_hill_is_half_at_ec_and_zero_without_delivery(self):
        g = transform.frequency_hill(np.array([0.0, 1.0, 2.0, 4.0]), 2.0, 3.0)
        np.testing.assert_allclose(g, [0.0, 1.0 / 9.0, 0.5, 8.0 / 9.0], rtol=1e-14)
        np.testing.assert_allclose(
            transform.frequency_hill(np.array([1.0, 3.0]), 1.5, 1.0), [1.0 / 2.5, 3.0 / 4.5], rtol=1e-14
        )

    def test_reach_and_frequency_shape_is_the_adstock_of_reach_times_saturation(self):
        data = extended_data()
        shape = post.channel_shape(data, 1, 0.6, 2.0, 1.5)
        g = transform.frequency_hill(data.frequency[:, 1], 2.0, 1.5)
        np.testing.assert_array_equal(shape, transform.adstock(data.media[:, 1] * g, 0.6, data.max_lag))
        media = post.channel_shape(data, 0, 0.6, 2.0)
        np.testing.assert_array_equal(media, transform.hill(transform.adstock(data.media[:, 0], 0.6, data.max_lag), 2.0))

    def test_response_curve_of_reach_is_a_line_and_of_media_saturates(self):
        data = extended_data()
        theta = model.quick_start(data)
        p = model.constrain(theta, data)
        total = p["effect"] * data.effect_scale
        multipliers = np.array([0.0, 0.5, 1.0, 2.0])
        np.testing.assert_allclose(post.response_curve(theta, data, 1, multipliers), total[1] * multipliers, rtol=1e-14)
        for c in (0, 2):
            curve = post.response_curve(theta, data, c, multipliers)
            self.assertEqual(curve[0], 0.0)
            self.assertAlmostEqual(curve[2], total[c], delta=1e-9 * total[c])
            self.assertTrue(curve[1] < curve[2] < curve[3] < 2.0 * curve[2])

    def test_paid_total_prior_puts_the_paid_channels_at_its_share_of_the_kpi(self):
        spend_total = np.array([3000.0, 1000.0, 500.0])
        mu, sigma = model.paid_total_prior(20000.0, spend_total)
        mean, variance = math.exp(mu + 0.5 * sigma * sigma), (math.exp(sigma * sigma) - 1.0) * math.exp(2.0 * mu + sigma * sigma)
        self.assertAlmostEqual(mean * spend_total.sum() / 20000.0, model.PAID_SHARE_MEAN, places=14)
        share_sd = math.sqrt(variance * float(np.sum(spend_total**2))) / 20000.0
        self.assertAlmostEqual(share_sd, model.PAID_SHARE_SD, places=14)
        data = dataset_models.model_data(synthetic.weekly_count())
        np.testing.assert_array_equal(data.is_share, [False, False, False])
        np.testing.assert_allclose(data.roi_mu, model.paid_total_prior(data.kpi_total, data.spend_total)[0])

    def test_a_range_of_roi_is_the_middle_of_its_lognormal(self):
        mu, sd = model.roi_prior_from_range(0.5, 3.0)
        self.assertAlmostEqual(math.exp(mu - model.RANGE_Z * sd), 0.5, places=14)
        self.assertAlmostEqual(math.exp(mu + model.RANGE_Z * sd), 3.0, places=14)
        self.assertAlmostEqual(math.exp(mu), math.sqrt(1.5), places=14)
        self.assertAlmostEqual(model.roi_prior_above(mu, sd, 0.5), 0.5 + 0.5 * model.PRIOR_RANGE_MASS, places=12)
        self.assertAlmostEqual(model.roi_prior_above(mu, sd, 3.0), 0.5 - 0.5 * model.PRIOR_RANGE_MASS, places=12)
        self.assertAlmostEqual(model.roi_prior_above(model.ROI_MU, model.ROI_SD), 0.5879, places=4)
        for low, high in ((0.0, 1.0), (2.0, 2.0), (3.0, 1.0), (-1.0, 1.0), (1.0, math.inf), (math.nan, 1.0)):
            with self.assertRaises(ValueError):
                model.roi_prior_from_range(low, high)
        with self.assertRaises(ValueError):
            model.roi_prior_from_range(1.0e10, math.nextafter(1.0e10, math.inf))
        low, high = model.roi_prior_range(mu, sd)
        self.assertAlmostEqual(low, 0.5, places=14)
        self.assertAlmostEqual(high, 3.0, places=14)
        low, high = model.roi_prior_range(model.ROI_MU, model.ROI_SD)
        self.assertAlmostEqual(low, 0.28, places=2)
        self.assertAlmostEqual(high, 5.4, places=1)
        for mu_, sd_ in ((0.0, 0.0), (0.0, -1.0), (math.nan, 1.0), (0.0, math.inf)):
            self.assertTrue(all(math.isnan(v) for v in model.roi_prior_range(mu_, sd_)))
        self.assertTrue(math.isnan(model.roi_prior_above(0.0, 0.0)))
        self.assertTrue(math.isnan(model.roi_prior_above(0.0, 1.0, 0.0)))

    def test_an_estimate_of_roi_is_the_mean_and_sd_of_its_lognormal(self):
        mu, sd = model.roi_prior_from_estimate(1.8, 0.6)
        mean = math.exp(mu + 0.5 * sd * sd)
        variance = (math.exp(sd * sd) - 1.0) * math.exp(2.0 * mu + sd * sd)
        self.assertAlmostEqual(mean, 1.8, places=14)
        self.assertAlmostEqual(math.sqrt(variance), 0.6, places=14)
        for estimate, error in ((0.0, 1.0), (-1.0, 1.0), (1.0, 0.0), (1.0, -1.0), (math.inf, 1.0), (1.0, math.nan)):
            with self.assertRaises(ValueError):
                model.roi_prior_from_estimate(estimate, error)
        self.assertAlmostEqual(model.roi_prior_from_estimate(1.0, 1.0e-9)[1] / 1.0e-9, 1.0, places=12)

    def test_weeks_to_half_is_where_the_adstock_weights_reach_a_half(self):
        for alpha in (0.05, 0.5, 0.9):
            h = model.weeks_to_half(alpha)
            weights = alpha ** np.arange(model.MAX_LAG + 1)
            cumulative = np.cumsum(weights) / weights.sum()
            whole = int(math.floor(h))
            arrived = (cumulative[whole - 1] if whole > 0 else 0.0) + (1.0 - alpha ** (h - whole)) / (1.0 - alpha) * alpha**whole / weights.sum()
            self.assertAlmostEqual(arrived, 0.5, places=12)
        self.assertAlmostEqual(model.weeks_to_half(0.5), 0.9972, places=4)
        self.assertLess(model.weeks_to_half(0.999), 0.5 * (model.MAX_LAG + 1))
        self.assertEqual((model.ALPHA_QUICK_A, model.ALPHA_QUICK_B, model.ALPHA_LASTING_A, model.ALPHA_LASTING_B), (1.0, 3.0, 3.0, 2.0))
        self.assertEqual((model.EC_EARLY_MU, model.EC_EARLY_SD, model.EC_LATE_MU, model.EC_LATE_SD), (0.4, 0.4, 2.0, 1.0))
        for alpha in (0.0, 1.0, -0.5, 1.5, math.nan):
            self.assertTrue(math.isnan(model.weeks_to_half(alpha)))

    def test_quick_start_keeps_ec_inside_its_range(self):
        dataset = synthetic.weekly_3ch()
        base, _ = dataset_models.base_design(dataset)
        specs = [{"ec_mu": -1.0, "ec_sd": 1.0}, {"ec_mu": 10.5, "ec_sd": 1.0}, {"ec_mu": 0.15}]
        data = model.build_model_data(dataset["kpi"], dataset["spend"], base, 8, specs)
        start = model.quick_start(data)
        ec = model.constrain(start, data)["ec"]
        span = model.EC_HI - model.EC_LO
        np.testing.assert_allclose(ec, [model.EC_LO + 0.01 * span, model.EC_HI - 0.01 * span, model.EC_LO + 0.01 * span], rtol=1e-12)
        self.assertTrue(np.all(np.isfinite(start)))
        value, grad = model.logp_and_grad(start, data)
        self.assertTrue(math.isfinite(value) and np.all(np.isfinite(grad)))
        self.assertEqual(model.EC_START_INSET, 0.01)

    def test_ec_log_norm_is_the_mass_of_the_default_prior_of_ec(self):
        data = plain_model_data(synthetic.weekly_3ch())
        np.testing.assert_allclose(data.ec_log_norm, model.EC_LOG_NORM, rtol=1e-14, atol=0.0)

    def test_prior_parameters_out_of_range_are_refused(self):
        dataset = synthetic.weekly_3ch()
        base, _ = dataset_models.base_design(dataset)

        def build(spec):
            return model.build_model_data(dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"], [{}, spec, {}])

        build({"roi_mu": -3.0, "ec_mu": -1.0, "ec_sd": 1.0, "alpha_a": 0.5})
        for key in model.PRIOR_KEYS:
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
        base, _ = dataset_models.base_design(dataset)
        spend = dataset["spend"].copy()
        with self.assertRaises(ValueError):
            model.build_model_data(dataset["kpi"], spend, base, 8, [{}, {}])
        with self.assertRaises(ValueError):
            model.build_model_data(dataset["kpi"], spend, base, 8, [{}, {"variable": "reach_frequency"}, {}])
        media = spend.copy()
        spend[:, 2] = 0.0
        with self.assertRaises(ValueError):
            model.build_model_data(dataset["kpi"], spend, base, 8, [{}, {}, {}], media)

    def test_broken_series_and_settings_are_refused(self):
        dataset = synthetic.weekly_3ch()
        base, _ = dataset_models.base_design(dataset)
        kpi, spend = dataset["kpi"], dataset["spend"]

        def changed(array, at, value):
            out = np.array(array, dtype=np.float64)
            out[at] = value
            return out

        model.build_model_data(kpi, spend, base, 0)
        model.build_model_data(kpi, spend, base, len(kpi))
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
                model.build_model_data(k, s, b, lag, **more)
        with np.errstate(over="ignore"), self.assertRaisesRegex(ValueError, "too large to add up"):
            model.build_model_data(kpi, np.full_like(spend, 1e308), base, 8, media=spend)

    def test_a_frequency_that_does_not_fit_its_reach_is_refused(self):
        dataset = synthetic.weekly_mixed()
        base, _ = dataset_models.base_design(dataset)
        video = 2
        reach = dataset["media"][:, video]
        on, off = int(np.flatnonzero(reach > 0.0)[0]), int(np.flatnonzero(reach == 0.0)[0])

        def build(frequency):
            return model.build_model_data(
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
        base, _ = dataset_models.base_design(dataset)
        kpi = dataset["kpi"] - dataset["kpi"].mean()
        with self.assertRaises(ValueError):
            model.build_model_data(kpi - 1.0, dataset["spend"], base, 8, [{}, {"effect": "share"}, {}])
        for spec in ({"alpha_a": 1.0e306}, {"share_b": 1.0e306}, {"roi_sd": 1.0e-170}, {"ec_sd": 1.0e-170}, {"slope_sd": 1.0e-170}):
            with self.assertRaises(ValueError):
                model.build_model_data(dataset["kpi"], dataset["spend"], base, 8, [{}, spec, {}])
        for kpi_total, spend_total in ((0.0, [1.0]), (-1.0, [1.0]), (10.0, []), (10.0, [1.0, 0.0]), (math.nan, [1.0]), (10.0, [math.inf]), (1.0, [1.0e200])):
            with self.assertRaises(ValueError):
                model.paid_total_prior(kpi_total, np.array(spend_total))


if __name__ == "__main__":
    unittest.main()
