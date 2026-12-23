"""Checks of funnel_reference.py (MODEL.md "Full funnel") and of the variable `linear`. The
comparison with PyMC is skipped when pymc is not installed."""

from __future__ import annotations

import dataclasses
import unittest

import numpy as np

import funnel_reference as funnel
import geo_reference as geo
import model_reference as model
import post_reference as post
import synthetic
from transform_reference import adstock

try:
    import pymc_model
except ImportError:
    pymc_model = None

DATASETS = (synthetic.funnel_weekly, synthetic.funnel_geo)
MULTIPLIERS = np.array([0.0, 0.5, 1.0, 2.0])


def points(rng: np.random.Generator, data: model.ModelData, n: int = 1) -> np.ndarray:
    return geo.quick_start(data) + rng.normal(0.0, 0.4, (n, data.n_params))


def draws_of(models: funnel.Funnel, seed: int, n: int = 1) -> tuple[np.ndarray, list[np.ndarray]]:
    rng = np.random.default_rng(seed)
    return points(rng, models.outcome, n), [points(rng, m.data, n) for m in models.mediators]


def with_history(dataset: dict, n: int) -> dict:
    """The dataset with a KPI that starts `n` weeks later, its media and mediators as they were."""
    cut = lambda x: np.asarray(x)[..., n:]  # noqa: E731
    return {
        **dataset,
        "dates": dataset["dates"][n:],
        "kpi": cut(dataset["kpi"]),
        "media": dataset["spend"],
        "spend": [cut(x) for x in dataset["spend"]],
        "controls": {k: cut(v) for k, v in dataset["controls"].items()},
        "history": n,
    }


class Linear(unittest.TestCase):
    def cases(self) -> list[model.ModelData]:
        with_priors = synthetic.funnel_weekly()
        with_priors["specs"] = [{"alpha_a": 2.0, "alpha_b": 3.0}, {"variable": "linear"}, {"effect": "share"}, {}]
        return [synthetic.funnel_models(d).outcome for d in (with_priors, synthetic.funnel_geo())]

    def test_a_linear_channel_has_no_ec(self):
        national, geos = self.cases()
        self.assertEqual((national.n_channels, national.n_ec), (6, 3))
        self.assertEqual(national.n_params, 2 * 6 + 3 + national.n_base + 1)
        for data in (national, geos):
            theta = points(np.random.default_rng(1), data)[0]
            self.assertEqual(theta.size, geo.logp_and_grad(theta, data)[1].size)
            np.testing.assert_array_equal(np.isnan(geo.constrain(theta, data)["ec"]), data.is_linear)
        theta = points(np.random.default_rng(2), national)[0]
        p = model.constrain(theta, national)
        back = model.unconstrain(p["effect"], p["alpha"], p["ec"], p["b"], float(p["sigma"][0]), national)
        np.testing.assert_allclose(back, theta, rtol=1e-12, atol=1e-12)

    def test_the_gradient_matches_finite_differences(self):
        for data in self.cases():
            theta = points(np.random.default_rng(3), data)[0]
            _, grad = geo.logp_and_grad(theta, data)
            f = lambda x: geo.logp_and_grad(x, data)[0]  # noqa: E731
            for i in range(theta.size):
                step = np.zeros_like(theta)
                step[i] = 1e-4 * max(1.0, abs(theta[i]))
                slope = (8.0 * (f(theta + step) - f(theta - step)) - (f(theta + 2 * step) - f(theta - 2 * step))) / (12.0 * step[i])
                self.assertAlmostEqual(grad[i], slope, delta=3e-7 * abs(slope) + 1e-6)

    @unittest.skipIf(pymc_model is None, "pymc is not installed")
    def test_the_density_matches_pymc(self):
        for data, build in zip(self.cases(), (pymc_model.build, pymc_model.build_geo)):
            stated = build(data)
            for theta in points(np.random.default_rng(4), data, 3):
                lp, grad = geo.logp_and_grad(theta, data)
                lp_pymc, grad_pymc = pymc_model.logp_and_grad(stated, theta, data)
                self.assertAlmostEqual(lp, lp_pymc, delta=1e-9 * abs(lp_pymc))
                np.testing.assert_allclose(grad, grad_pymc, rtol=1e-8, atol=1e-8)

    def test_its_results_are_a_straight_line(self):
        for data in self.cases():
            theta = points(np.random.default_rng(5), data)[0]
            i = int(np.flatnonzero(data.is_linear)[0])
            total = float((geo.constrain(theta, data)["effect"] * data.effect_scale)[i])
            np.testing.assert_allclose(post.response_curve(theta, data, i, MULTIPLIERS), total * MULTIPLIERS, rtol=1e-12)
            np.testing.assert_allclose(post.decompose(theta, data)[1][:, i].sum(), total, rtol=1e-12)
        national = self.cases()[0]
        theta = points(np.random.default_rng(6), national)
        self.assertAlmostEqual(post.marginal_roi(theta[0], national, 1), model.constrain(theta[0], national)["roi"][1])
        curve = post.period_curves(theta, national, np.ones((156, 6)), range(20, 40), [0.0, 1.0, 3.0])[1]
        self.assertAlmostEqual(curve["curve"]["mean"][2], 3.0 * curve["curve"]["mean"][1])
        kept = post._Curves(theta, national, 1)
        self.assertAlmostEqual(kept.values(2.0)[0], 2.0 * kept.values(1.0)[0])


class FullFunnel(unittest.TestCase):
    def test_the_parts_add_up_to_the_fit(self):
        for dataset in (*(make() for make in DATASETS), *(with_history(make(), 10) for make in DATASETS)):
            models = synthetic.funnel_models(dataset)
            self.assertEqual(models.outcome.history, 8 if "history" in dataset else 0)
            (theta,), mediators = draws_of(models, 7)
            parts = funnel.decompose(theta, [m[0] for m in mediators], models)
            baseline, contrib = post.decompose(theta, models.outcome)
            np.testing.assert_allclose(parts.baseline + parts.total.sum(axis=1) + parts.own.sum(axis=1), baseline + contrib.sum(axis=1), rtol=1e-12)
            self.assertTrue(bool((parts.indirect >= 0.0).all()))
            for j, mediator in enumerate(models.mediators):
                still = [c for c in range(models.n_channels) if c not in mediator.moved_by]
                self.assertTrue(bool((parts.indirect[j][:, still] == 0.0).all()))
                self.assertTrue(bool((parts.indirect[j][:, mediator.moved_by].sum(axis=0) > 0.0).all()))

    def test_the_indirect_effect_is_kappa_times_the_adstock_of_the_contribution(self):
        for make in DATASETS:
            models = synthetic.funnel_models(make())
            (theta,), mediators = draws_of(models, 8)
            parts = funnel.decompose(theta, [m[0] for m in mediators], models)
            data = models.outcome
            p = geo.constrain(theta, data)
            for j, (mediator, (draw,)) in enumerate(zip(models.mediators, mediators)):
                i = models.n_channels + j
                alpha, lags = p["alpha"][i], data.max_lag
                pop = data.population if isinstance(data, geo.GeoData) else np.ones(1)
                w = np.exp(p["eta"][i] * p["z"][:, i]) if isinstance(data, geo.GeoData) else np.ones(1)
                xs = np.atleast_2d(models.series(j))
                spread = sum(pop[g] * w[g] * adstock(xs[g], alpha, lags).sum() for g in range(pop.size))
                kappa = p["effect"][i] * data.effect_scale[i] / (spread * data.media_median[i])
                if isinstance(mediator.data, geo.GeoData):
                    contrib = geo.contributions(draw, mediator.data)
                else:
                    contrib = post.decompose(draw, mediator.data)[1][None, :, :]
                    w = np.array([(pop * w).sum() / pop.sum()])
                tail = np.array([sum(alpha**s for s in range(min(data.n_times - 1 - t, lags) + 1)) for t in range(data.n_times)])
                tail /= sum(alpha**s for s in range(lags + 1))
                for k, c in enumerate(mediator.moved_by):
                    want = sum(kappa * w[g] * adstock(contrib[g, :, k], alpha, lags) for g in range(w.size))
                    np.testing.assert_allclose(parts.indirect[j, :, c], want, rtol=1e-11, atol=1e-6)
                    self.assertAlmostEqual(want.sum() / sum(kappa * w[g] * (tail * contrib[g, :, k]).sum() for g in range(w.size)), 1.0, places=11)

    def test_curves_bend_down_and_meet_the_total(self):
        steps = np.arange(0.0, 2.01, 0.25)
        for make in DATASETS:
            models = synthetic.funnel_models(make())
            (theta,), mediators = draws_of(models, 9)
            at = [m[0] for m in mediators]
            total = funnel.decompose(theta, at, models).total.sum(axis=0)
            for c in range(models.n_channels):
                curve = funnel.response_curve(theta, at, models, c, steps)
                self.assertEqual(curve[0], 0.0)
                self.assertAlmostEqual(curve[4] / total[c], 1.0, places=11)
                self.assertTrue(bool((np.diff(curve) > 0.0).all()) and bool((np.diff(curve, 2) < 0.0).all()))
                below, above = funnel.response_curve(theta, at, models, c, np.array([1.0 - 1e-5, 1.0 + 1e-5]))
                slope = (above - below) / 2e-5 / models.outcome.spend_total[c]
                self.assertAlmostEqual(funnel.marginal_roi(theta, at, models, c) / slope, 1.0, places=6)

    def test_results_summarise_the_draws(self):
        models = synthetic.funnel_models(synthetic.funnel_weekly())
        draws, mediators = draws_of(models, 10, 3)
        got = funnel.results(draws, mediators, models, MULTIPLIERS)
        parts = [funnel.decompose(theta, [m[d] for m in mediators], models) for d, theta in enumerate(draws)]
        total = np.array([x.total.sum(axis=0) for x in parts])
        np.testing.assert_allclose(got["contribution"]["q50"], np.median(total, axis=0), rtol=1e-12)
        np.testing.assert_allclose(got["direct_roi"]["mean"] + got["indirect_roi"]["mean"].sum(axis=0), got["roi"]["mean"], rtol=1e-12)
        np.testing.assert_allclose(got["direct_roi"]["mean"], np.mean([model.constrain(x, models.outcome)["roi"][:4] for x in draws], axis=0), rtol=1e-12)
        outside = np.array([x.baseline.sum() + x.own.sum() for x in parts])
        self.assertAlmostEqual(float(got["baseline_share"]["mean"]), float(np.mean(outside / (outside + total.sum(axis=1)))))
        np.testing.assert_allclose(got["response_curves"]["mean"][:, 2], got["contribution"]["mean"], rtol=1e-11)
        with self.assertRaisesRegex(ValueError, "same number of draws"):
            funnel.results(draws, [mediators[0], mediators[1][:2]], models, MULTIPLIERS)

    def test_without_mediators_it_is_the_model_alone(self):
        dataset = synthetic.funnel_weekly()
        dataset["mediators"] = {}
        models = synthetic.funnel_models(dataset)
        draws, _ = draws_of(models, 11, 2)
        got, want = funnel.results(draws, [], models, MULTIPLIERS), post.results(draws, models.outcome, MULTIPLIERS)
        for key, summary in want.items():
            for name, value in summary.items():
                np.testing.assert_allclose(got[key][name], value, rtol=1e-12)

    def test_a_mediator_nothing_moves_and_a_channel_without_spend(self):
        dataset = synthetic.funnel_weekly()
        dataset["media"] = list(dataset["spend"])
        dataset["spend"][2] = np.zeros(156)
        dataset["specs"][2] = {"effect": "share"}
        dataset["mediators"]["searches"]["moved_by"] = []
        models = synthetic.funnel_models(dataset)
        self.assertEqual(models.mediators[0].data.n_channels, 0)
        self.assertEqual(models.mediators[1].data.is_share.tolist(), [False, True])
        draws, mediators = draws_of(models, 12, 2)
        got = funnel.results(draws, mediators, models, MULTIPLIERS)
        self.assertTrue(bool((got["indirect"]["mean"][0] == 0.0).all()) and got["indirect"]["mean"][1][2] > 0.0)
        for key in ("roi", "direct_roi", "marginal_roi"):
            np.testing.assert_array_equal(np.isnan(got[key]["mean"]), [False, False, True, False])

    def test_the_priors_of_a_mediators_model(self):
        dataset = synthetic.funnel_weekly()
        dataset["specs"][0] = {"roi_mu": 1.5, "roi_sd": 0.1, "alpha_a": 3.0}
        models = synthetic.funnel_models(dataset)
        spend = np.array([float(np.sum(x)) for x in dataset["spend"][:2]])
        searches = models.mediators[0].data
        mu, sd = model.paid_total_prior(float(dataset["mediators"]["searches"]["series"].sum()), spend)
        self.assertEqual((searches.roi_mu.tolist(), searches.roi_sd.tolist(), searches.alpha_a.tolist()), ([mu, mu], [sd, sd], [1.0, 1.0]))
        self.assertEqual(models.outcome.roi_mu[0], 1.5)
        self.assertEqual((models.outcome.share_a[4], models.outcome.share_b[4]), (model.SHARE_A, model.SHARE_B))

    def test_a_channel_for_the_country(self):
        reach = np.array([[100.0, 0.0, 50.0], [300.0, 0.0, 0.0]])
        frequency = np.array([[2.0, 0.0, 3.0], [4.0, 0.0, 0.0]])
        total, times = funnel.country_channel(reach, frequency)
        self.assertEqual((total.tolist(), times.tolist()), ([400.0, 0.0, 50.0], [3.5, 0.0, 3.0]))
        self.assertIs(funnel.country_channel(reach, None)[1], None)
        self.assertIs(funnel.country_channel(reach[0], frequency[0])[1].base, frequency)

    def test_models_that_do_not_belong_together_are_refused(self):
        weekly, geos = (synthetic.funnel_models(make()) for make in DATASETS)
        first, second = weekly.mediators
        cases = [
            ([second, first], "not the series"),
            ([first, dataclasses.replace(second, moved_by=[0])], "one channel of the outcome model"),
            ([first, dataclasses.replace(second, moved_by=[0, 0])], "one channel of the outcome model"),
            ([first, dataclasses.replace(second, moved_by=[0, 4])], "not a channel"),
            ([first, second, first], "not a linear channel"),
        ]
        for mediators, message in cases:
            with self.assertRaisesRegex(ValueError, message):
                funnel.Funnel(weekly.outcome, mediators)
        with self.assertRaisesRegex(ValueError, "per geo in one model"):
            funnel.Funnel(geos.outcome, [geos.mediators[1], geos.mediators[1]])


class Datasets(unittest.TestCase):
    def test_the_truths_add_up(self):
        for make in DATASETS:
            dataset = make()
            true, names = dataset["true"], dataset["channels"]
            for key, m in dataset["mediators"].items():
                self.assertEqual(list(true["indirect"][key]), m["moved_by"])
                self.assertGreater(true["own"][key], 0.0)
                people = float(np.sum(dataset.get("population", 10000.0)))
                sales = 100.0 * people * len(dataset["dates"])
                whole = true["own"][key] + sum(true["indirect"][key].values())
                self.assertAlmostEqual(whole / sales, synthetic._FUNNEL_MEDIATORS[key]["effect"])
            for name, spend in zip(names, dataset["spend"]):
                roi = synthetic._FUNNEL_DIRECT[name][1]
                self.assertAlmostEqual(true["direct"][name] / float(np.sum(spend)), roi, places=3)

    def test_the_quick_estimate_of_every_model_ends(self):
        models = synthetic.funnel_models(synthetic.funnel_weekly())
        for data in (models.outcome, *(m.data for m in models.mediators)):
            self.assertEqual(geo.quick_estimate(data)["stop"], "improvement")


if __name__ == "__main__":
    unittest.main()
