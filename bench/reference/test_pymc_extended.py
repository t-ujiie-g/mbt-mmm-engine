"""The channels beyond spend with an ROI, checked against PyMC; skipped where it is not installed."""

from __future__ import annotations

import unittest

import numpy as np

import dataset_models
import model_reference as model
import synthetic

try:
    import pymc_model
except ImportError:
    pymc_model = None


def mixed_model() -> model.ModelData:
    """weekly_3ch as impressions with its own priors, reach and frequency, and a share without spend."""
    dataset = synthetic.weekly_3ch()
    base, _ = dataset_models.base_design(dataset)
    rng = np.random.default_rng(20261206)
    t = len(dataset["dates"])
    spend = dataset["spend"].copy()
    spend[:, 2] = 0.0
    impressions = np.round(spend[:, 0] * rng.lognormal(3.0, 0.3, t))
    reach = np.where(spend[:, 1] > 20.0, np.round(spend[:, 1] * rng.lognormal(4.0, 0.2, t)), 0.0)
    frequency = np.zeros((t, 3))
    frequency[:, 1] = np.where(reach > 0.0, 1.0 + rng.gamma(2.0, 1.5, t), 0.0)
    events = dataset["spend"][:, 2] / 300.0
    channels = [
        {"roi_mu": 0.6, "roi_sd": 0.5, "alpha_a": 2.0, "alpha_b": 3.0, "ec_mu": 1.4, "ec_sd": 0.6},
        {"variable": "reach_frequency", "ec_mu": 0.9, "ec_sd": 0.3, "slope_mu": 0.4, "slope_sd": 0.5},
        {"effect": "share", "share_a": 2.0, "share_b": 40.0, "alpha_a": 1.5, "alpha_b": 1.0},
    ]
    return model.build_model_data(
        dataset["kpi"],
        spend,
        base,
        dataset["config"]["max_lag"],
        channels=channels,
        media=np.column_stack([impressions, reach, events]),
        frequency=frequency,
        kpi_value=2.5,
    )


def share_model() -> model.ModelData:
    """weekly_3ch with every effect a share of the KPI total, under the default priors."""
    dataset = synthetic.weekly_3ch()
    base, _ = dataset_models.base_design(dataset)
    return model.build_model_data(
        dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"], channels=[{"effect": "share"}] * 3
    )


def reach_frequency_model() -> model.ModelData:
    """The reach-and-frequency channel of mixed_model() alone, with an ROI and the default priors."""
    mixed = mixed_model()
    return model.ModelData(
        y=mixed.y,
        media=mixed.media[:, 1:2],
        base=mixed.base,
        spend_total=mixed.spend_total[1:2],
        y_mean=mixed.y_mean,
        y_std=mixed.y_std,
        max_lag=mixed.max_lag,
        frequency=mixed.frequency[:, 1:2],
        is_rf=np.array([True]),
        kpi_total=mixed.kpi_total,
        kpi_value=0.4,
    )


def random_channel_theta(rng: np.random.Generator, data: model.ModelData) -> np.ndarray:
    c = data.n_channels
    return np.concatenate(
        [
            np.where(data.is_share, rng.normal(-3.0, 1.0, c), rng.normal(0.2, 0.5, c)),
            rng.normal(0.0, 1.0, c),
            np.where(data.is_rf, rng.normal(0.7, 0.5, c), rng.normal(-2.0, 1.0, c)),
            rng.normal(0.7, 0.4, data.n_rf),
            rng.normal(0.0, 0.5, data.n_base),
            rng.normal(-0.5, 0.3, 1),
        ]
    )


@unittest.skipIf(pymc_model is None, "pymc is not installed")
class PymcExtendedTest(unittest.TestCase):
    def assert_matches_pymc(self, data: model.ModelData, seed: int) -> None:
        pm_model = pymc_model.build(data)
        rng = np.random.default_rng(seed)
        for _ in range(5):
            theta = random_channel_theta(rng, data)
            lp, grad = model.logp_and_grad(theta, data)
            lp_pymc, grad_pymc = pymc_model.logp_and_grad(pm_model, theta, data)
            self.assertAlmostEqual(lp, lp_pymc, delta=1e-9 * max(1.0, abs(lp_pymc)))
            np.testing.assert_allclose(grad, grad_pymc, rtol=1e-8, atol=1e-8)

    def test_mixed_model_matches_pymc(self):
        data = mixed_model()
        self.assertEqual(data.is_rf.tolist(), [False, True, False])
        self.assertEqual(data.is_share.tolist(), [False, False, True])
        self.assertEqual(data.spend_total[2], 0.0)
        self.assertTrue(bool((data.frequency[:, 1] == 0.0).any()))
        np.testing.assert_array_equal(data.frequency[:, 1] == 0.0, data.media[:, 1] == 0.0)
        self.assert_matches_pymc(data, 21)

    def test_all_share_model_matches_pymc(self):
        data = share_model()
        self.assertTrue(bool(data.is_share.all()))
        self.assert_matches_pymc(data, 22)

    def test_reach_and_frequency_alone_matches_pymc(self):
        self.assert_matches_pymc(reach_frequency_model(), 23)

    def test_spend_alone_keeps_its_variable_names(self):
        dataset = synthetic.weekly_3ch()
        base, _ = dataset_models.base_design(dataset)
        data = model.build_model_data(dataset["kpi"], dataset["spend"], base, dataset["config"]["max_lag"])
        pm_model = pymc_model.build(data)
        self.assertEqual([v.name for v in pm_model.free_RVs], list(pymc_model.ORDER))
        self.assertEqual(
            [v.name for v in pm_model.value_vars], ["log_roi", "alpha_interval__", "ec_interval__", "b", "sigma_log__"]
        )


if __name__ == "__main__":
    unittest.main()
