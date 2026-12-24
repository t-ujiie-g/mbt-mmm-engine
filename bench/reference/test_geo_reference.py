"""Checks of geo_reference.py (MODEL.md "Geography"). The comparison with PyMC is skipped when
pymc is not installed."""

from __future__ import annotations

import math
import unittest

import numpy as np

import dataset_files
import dataset_models
import geo_reference as geo
import goldens_common
import model_reference as model
import synthetic
import synthetic_geo

try:
    import pymc_model
except ImportError:
    pymc_model = None

# Priors of their own, a share without spend and two log ROIs in a group: every path of the
# channels' priors under the hierarchy.
OWN_PRIORS = [
    {"roi_mu": 0.6, "roi_sd": 0.5, "alpha_a": 2.0, "alpha_b": 3.0, "ec_mu": 1.4, "ec_sd": 0.6},
    {"effect": "share", "share_a": 2.0, "share_b": 40.0},
    {},
]


def own_priors_data() -> geo.GeoData:
    dataset = synthetic_geo.geo_small()
    dataset = {**dataset, "group": [0, -1, 0], "config": {**dataset["config"], "group_rho": 0.5}}
    return dataset_models.geo_model_data(dataset, OWN_PRIORS, sigma_per_geo=True)


def random_point(rng: np.random.Generator, data: geo.GeoData) -> np.ndarray:
    return geo.quick_start(data) + rng.normal(0.0, 0.5, data.n_params)


def finite_differences(theta: np.ndarray, data: geo.GeoData) -> np.ndarray:
    """The gradient by the central differences of fourth order, whose error (about 1e-8 here) is
    far below that of second order at the step the national tests use."""
    f = lambda x: geo.logp_and_grad(x, data)[0]  # noqa: E731
    out = np.empty_like(theta)
    for i in range(theta.size):
        step = np.zeros_like(theta)
        step[i] = 1e-4 * max(1.0, abs(theta[i]))
        out[i] = (8.0 * (f(theta + step) - f(theta - step)) - (f(theta + 2 * step) - f(theta - 2 * step))) / (12.0 * step[i])
    return out


def one_geo(dataset: dict) -> dict:
    """A national dataset of channels of every kind written as a geo dataset of one geo: the first
    channel and the controls per geo, the other channels national."""
    per_geo = lambda x: np.asarray(x)[None, :]  # noqa: E731
    channels = range(len(dataset["channels"]))
    return {
        "kpi": per_geo(dataset["kpi"]),
        "spend": [per_geo(dataset["spend"][:, c]) if c == 0 else dataset["spend"][:, c] for c in channels],
        "media": [per_geo(dataset["media"][:, c]) if c == 0 else dataset["media"][:, c] for c in channels],
        "frequency": [dataset["frequency"][:, c] if s.get("variable") == "reach_frequency" else None for c, s in enumerate(dataset["specs"])],
        "controls": [per_geo(v) for v in dataset["controls"].values()],
    }


class Geo(unittest.TestCase):
    def test_gradient_matches_finite_differences(self):
        cases = [(dataset_models.geo_model_data(make(), sigma_per_geo=per), 3) for make in dataset_files.GEO_DATASETS for per in (False, True)]
        cases.append((own_priors_data(), 3))
        for data, points in cases:
            rng = np.random.default_rng(17)
            for _ in range(points):
                theta = random_point(rng, data)
                _, grad = geo.logp_and_grad(theta, data)
                np.testing.assert_allclose(grad, finite_differences(theta, data), rtol=3e-7, atol=1e-8)

    def test_one_geo_is_the_national_model(self):
        dataset = dataset_files.read_csv(synthetic.weekly_mixed())
        national = dataset_models.model_data(dataset)
        g = one_geo(dataset)
        base = dataset_models.geo_shared_design(dataset)
        for population in (1.0, 3.7):
            data = geo.build_geo_data(
                g["kpi"], [population], g["spend"], base, g["controls"], dataset["config"]["max_lag"], dataset["specs"],
                g["media"], g["frequency"], dataset["kpi_value"], national.coef_sd, None, 0.0,
            )
            self.assertNotIsInstance(data, geo.GeoData)
            self.assertEqual(data.n_params, national.n_params)
            rng = np.random.default_rng(19)
            for _ in range(4):
                theta = goldens_common.theta_near_start(rng, national)
                lp, grad = geo.logp_and_grad(theta, data)
                lp0, grad0 = model.logp_and_grad(theta, national)
                self.assertEqual(lp, lp0)
                np.testing.assert_array_equal(grad, grad0)
                np.testing.assert_array_equal(geo.quick_start(data), model.quick_start(national))

    def test_the_geo_formulas_reduce_to_the_national_ones_at_one_geo(self):
        dataset = dataset_files.read_csv(synthetic.weekly_mixed())
        national = dataset_models.model_data(dataset)
        g = one_geo(dataset)
        base = dataset_models.geo_shared_design(dataset)
        c, kc = national.n_channels, len(g["controls"])
        for population in (1.0, 3.7):
            data = geo._geo(
                g["kpi"], [population], g["spend"], base, g["controls"], dataset["config"]["max_lag"], dataset["specs"],
                g["media"], g["frequency"], dataset["kpi_value"], national.coef_sd, None, 0.0, False, 0, [False] * len(g["controls"]),
            )
            self.assertIsInstance(data, geo.GeoData)
            self.assertEqual(data.n_params, national.n_params + 2 * c + 2 * kc)
            rng = np.random.default_rng(23)
            for _ in range(4):
                theta = goldens_common.theta_near_start(rng, national)
                log_eta, z, log_xi = rng.normal(0.0, 0.5, c), rng.normal(0.0, 1.0, c), rng.normal(0.0, 0.5, kc)
                lp, grad = geo.logp_and_grad(np.concatenate([theta, log_eta, z, log_xi, np.zeros(kc)]), data)
                lp0, grad0 = model.logp_and_grad(theta, national)
                eta, xi = np.exp(log_eta), np.exp(log_xi)
                half_normal = math.log(2.0) - 0.5 * model.LOG_2PI
                hierarchy = np.sum(half_normal - 0.5 * eta**2 + log_eta) + np.sum(-0.5 * z**2 - 0.5 * model.LOG_2PI)
                hierarchy += np.sum(half_normal - math.log(geo.XI_SD) - 0.5 * (xi / geo.XI_SD) ** 2 + log_xi) - 0.5 * kc * model.LOG_2PI
                self.assertAlmostEqual(lp - hierarchy, lp0, delta=1e-11 * abs(lp0))
                n = national.n_params
                np.testing.assert_allclose(grad[:n], grad0, rtol=1e-9, atol=1e-9)
                np.testing.assert_allclose(grad[n + c : n + 2 * c], -z, rtol=0, atol=1e-9)
                np.testing.assert_allclose(grad[n : n + c], 1.0 - eta**2, rtol=0, atol=1e-9)
                control_pull = grad0[n - 1 - kc : n - 1] + theta[n - 1 - kc : n - 1] / national.coef_sd[-kc:] ** 2
                np.testing.assert_allclose(grad[n + 2 * c + kc :], xi * control_pull, rtol=1e-9, atol=1e-9)
                np.testing.assert_allclose(grad[n + 2 * c : n + 2 * c + kc], 1.0 - xi**2 / geo.XI_SD**2, rtol=0, atol=1e-12)

    def test_contributions_sum_to_each_channels_total(self):
        for data in [dataset_models.geo_model_data(make()) for make in dataset_files.GEO_DATASETS] + [own_priors_data()]:
            rng = np.random.default_rng(29)
            for _ in range(5):
                theta = random_point(rng, data)
                p = geo.constrain(theta, data)
                contrib = geo.contributions(theta, data)
                self.assertEqual(contrib.shape, (data.n_geos, data.n_times, data.n_channels))
                np.testing.assert_allclose(contrib.sum(axis=(0, 1)), p["effect"] * data.effect_scale, rtol=1e-12)
                with_spend = data.spend_total > 0.0
                np.testing.assert_allclose(contrib.sum(axis=(0, 1))[with_spend], (p["roi"] * data.spend_total)[with_spend], rtol=1e-12)

    def test_the_mean_is_the_baseline_and_the_contributions_per_capita(self):
        data = own_priors_data()
        theta = random_point(np.random.default_rng(31), data)
        p = geo.constrain(theta, data)
        g, t, ks = data.n_geos, data.n_times, data.n_shared
        xc = data.controls.reshape(g, t, -1)
        mean = (data.base @ p["b"][:ks])[None, :] + p["tau"][:, None] + np.einsum("gtk,gk->gt", xc, p["gamma"])
        contrib = geo.contributions(theta, data).sum(axis=2)
        fitted = geo.baseline(theta, data) + contrib
        np.testing.assert_allclose(geo.baseline(theta, data), (mean * data.y_std + data.y_mean) * data.population[:, None], rtol=1e-13)
        mean += contrib / data.population[:, None] / data.y_std
        np.testing.assert_allclose(fitted, (mean * data.y_std + data.y_mean) * data.population[:, None], rtol=1e-12)
        resid = data.y.reshape(g, t) - mean
        lp, _ = geo.logp_and_grad(theta, data)
        # Only the likelihood depends on the mean: moving one observation moves it as Normal's would.
        moved = geo.GeoData(**{**data.__dict__, "y": data.y.copy()})
        moved.y[t + 3] += 0.1
        lp_moved, _ = geo.logp_and_grad(theta, moved)
        var = p["sigma"][1] ** 2
        expected = -0.5 * ((resid[1, 3] + 0.1) ** 2 - resid[1, 3] ** 2) / var
        self.assertAlmostEqual(lp_moved - lp, expected, delta=1e-9)

    def test_constrain_inverts_unconstrain(self):
        for data in [dataset_models.geo_model_data(make()) for make in dataset_files.GEO_DATASETS] + [own_priors_data()]:
            theta = random_point(np.random.default_rng(37), data)
            p = geo.constrain(theta, data)
            rf = data.is_rf
            back = geo.unconstrain(
                p["effect"], p["alpha"], p["ec"], p["b"], p["sigma"], p["eta"], p["z"], p["tau"], p["xi"], p["dev"], data, p["slope"][rf]
            )
            np.testing.assert_allclose(back, theta, rtol=0, atol=1e-12)
            self.assertEqual(p["tau"][data.baseline_geo], 0.0)
            np.testing.assert_allclose(p["gamma"], p["b"][data.n_shared :] + p["xi"] * p["dev"], rtol=1e-15)

    def test_scaling_per_capita(self):
        dataset = synthetic_geo.geo_skewed()
        data = dataset_models.geo_model_data(dataset)
        g, t = data.n_geos, data.n_times
        pop = dataset["population"]
        yp = (dataset["kpi"] / pop[:, None]).reshape(-1)
        np.testing.assert_array_equal(data.y, (yp - yp.mean()) / yp.std())
        self.assertEqual(data.kpi_total, float(dataset["kpi"].sum()))
        self.assertEqual(data.baseline_geo, 0)
        self.assertEqual(data.national.tolist(), [False, False, True, False])
        tv = dataset["media"][2] / geo.sum_in_order(pop)
        self.assertEqual(data.media_median[2], np.median(tv[tv > 0.0]))
        for i in range(g):
            np.testing.assert_array_equal(data.media[i * t : (i + 1) * t, 2], tv / data.media_median[2])
        search = dataset["media"][0] / pop[:, None]
        self.assertEqual(data.media_median[0], np.median(search[search > 0.0]))
        np.testing.assert_array_equal(data.media[:, 0], search.reshape(-1) / data.media_median[0])
        np.testing.assert_array_equal(data.frequency[:, 3], dataset["frequency"][3].reshape(-1))
        holiday = dataset["controls"]["holiday"]
        np.testing.assert_array_equal(data.controls[:t, 1], (holiday - holiday.mean()) / holiday.std())
        np.testing.assert_array_equal(data.controls[t:, 1], np.tile(data.controls[:t, 1], g - 1))
        np.testing.assert_array_equal(data.spend_total, [float(np.sum(s)) for s in dataset["spend"]])
        self.assertEqual(data.n_params, 3 * 4 + 1 + data.n_base + 1 + 4 + g * 4 + (g - 1) + 2 + g * 2)

    def test_the_baseline_geo_is_the_first_most_populous(self):
        dataset = synthetic_geo.geo_small()
        pop = np.array([1000.0, 3000.0, 2000.0, 3000.0, 500.0])
        data = dataset_models.geo_model_data({**dataset, "population": pop})
        self.assertEqual(data.baseline_geo, 1)
        theta = random_point(np.random.default_rng(41), data)
        tau = geo.constrain(theta, data)["tau"]
        self.assertEqual(tau[1], 0.0)
        np.testing.assert_array_equal(np.delete(tau, 1), geo.unpack(theta, data)["tau"])

    def test_quick_start(self):
        data = dataset_models.geo_model_data(synthetic_geo.geo_skewed(), sigma_per_geo=True)
        start = geo.quick_start(data)
        national = model.quick_start(data)
        self.assertEqual(start.size, data.n_params)
        np.testing.assert_array_equal(start[: national.size - 1], national[:-1])
        np.testing.assert_array_equal(start[national.size - 1 :], 0.0)

    def test_far_points_give_a_density_that_is_not_finite(self):
        # Where sigma underflows or overflows, and from far starts that reach such points.
        data = dataset_models.geo_model_data(synthetic_geo.geo_small())
        at_sigma = 3 * data.n_channels + data.n_rf + data.n_base
        with np.errstate(all="ignore"):
            for log_sigma in (-800.0, 800.0):
                theta = geo.quick_start(data)
                theta[at_sigma] = log_sigma
                self.assertFalse(math.isfinite(geo.logp_and_grad(theta, data)[0]))
            for seed in range(6):
                far = geo.quick_start(data) + np.random.default_rng(seed).normal(0.0, 5.0, data.n_params)
                found = geo.quick_estimate(data, far, max_iterations=50)
                self.assertIn(found["stop"], ("line_search", "iterations"))

    def test_input_errors(self):
        dataset = synthetic_geo.geo_small()
        base = dataset_models.geo_shared_design(dataset)
        controls = list(dataset["controls"].values())

        def build(**changes):
            args = {"kpi": dataset["kpi"], "population": dataset["population"], "spend": dataset["spend"], "base": base, "controls": controls}
            args.update(changes)
            return geo.build_geo_data(**args)

        self.assertIsInstance(build(), geo.GeoData)
        with np.errstate(over="ignore", invalid="ignore"):
            with self.assertRaisesRegex(ValueError, "too large to add up"):
                build(spend=[np.full((5, 104), 1e308), *dataset["spend"][1:]], media=dataset["spend"])
            with self.assertRaisesRegex(ValueError, "too large to be standardized"):
                build(controls=[np.tile([1e308, 1.5e308], (5, 52))])
        bad = [
            {"population": np.array([1.0, 2.0, 0.0, 3.0, 4.0])},
            {"population": np.array([1.0, 2.0, math.inf, 3.0, 4.0])},
            {"population": np.ones(4)},
            {"kpi": np.vstack([dataset["kpi"]] * 11)},
            {"kpi": dataset["population"][:, None] * np.ones((5, 104))},
            {"kpi": np.where(np.arange(104) == 3, math.nan, dataset["kpi"])},
            {"spend": [dataset["spend"][0], np.zeros((5, 104)), dataset["spend"][2]]},
            {"spend": [dataset["spend"][0][:, :50], dataset["spend"][1], dataset["spend"][2]]},
            {"spend": [-dataset["spend"][0], dataset["spend"][1], dataset["spend"][2]]},
            {"controls": [controls[0][:, :50]]},
            {"base": base[:50]},
        ]
        for changes in bad:
            with self.assertRaises(ValueError, msg=str(list(changes))):
                build(**changes)
        with self.assertRaises(ValueError):
            geo.build_geo_data(dataset["kpi"], dataset["population"], dataset["spend"], base, controls, media=[dataset["spend"][0], dataset["spend"][1][0], dataset["spend"][2]])
        with self.assertRaises(ValueError):
            geo.build_geo_data(dataset["kpi"], dataset["population"], dataset["spend"], base, controls, max_lag=105)
        with self.assertRaises(ValueError):
            geo.build_geo_data(dataset["kpi"], dataset["population"], dataset["spend"], base, controls, coef_sd=np.ones(3))
        with self.assertRaises(ValueError):
            geo.unpack(np.zeros(3), build())

    def test_the_fixtures_are_what_the_generators_make(self):
        for make in dataset_files.GEO_DATASETS:
            dataset = make()
            read = dataset_files.read_geo_csv(dataset)
            self.assertEqual(read["geos"], dataset["geos"])
            self.assertEqual(read["dates"], dataset["dates"])
            np.testing.assert_array_equal(read["population"], dataset["population"])
            np.testing.assert_array_equal(read["kpi"], dataset["kpi"])
            for kind in ("spend", "media", "frequency"):
                for got, want in zip(read[kind], dataset[kind]):
                    self.assertEqual(got is None, want is None)
                    if want is not None:
                        np.testing.assert_array_equal(got, want)
            for name, values in dataset["controls"].items():
                np.testing.assert_array_equal(read["controls"][name], values)


@unittest.skipIf(pymc_model is None, "pymc is not installed")
class GeoPymc(unittest.TestCase):
    def assert_matches_pymc(self, data: geo.GeoData, seed: int) -> None:
        pm_model = pymc_model.build_geo(data)
        rng = np.random.default_rng(seed)
        for _ in range(3):
            theta = random_point(rng, data)
            lp, grad = geo.logp_and_grad(theta, data)
            lp_pymc, grad_pymc = pymc_model.logp_and_grad(pm_model, theta, data)
            self.assertAlmostEqual(lp, lp_pymc, delta=1e-9 * max(1.0, abs(lp_pymc)))
            np.testing.assert_allclose(grad, grad_pymc, rtol=1e-8, atol=1e-8)

    def test_geo_small_matches_pymc(self):
        self.assert_matches_pymc(dataset_models.geo_model_data(synthetic_geo.geo_small()), 43)

    def test_geo_skewed_with_a_sigma_per_geo_matches_pymc(self):
        self.assert_matches_pymc(dataset_models.geo_model_data(synthetic_geo.geo_skewed(), sigma_per_geo=True), 47)

    def test_a_share_and_priors_of_their_own_match_pymc(self):
        dataset = synthetic_geo.geo_small()
        self.assert_matches_pymc(dataset_models.geo_model_data(dataset, OWN_PRIORS, sigma_per_geo=True), 53)


if __name__ == "__main__":
    unittest.main()
