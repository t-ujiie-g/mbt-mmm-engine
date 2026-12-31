"""Checks of funnel_reference.py (MODEL.md "Full funnel") and of the variable `linear`. The
comparison with PyMC is skipped when pymc is not installed."""

from __future__ import annotations

import dataclasses
import unittest

import numpy as np

import funnel_reference as funnel
import geo_post_reference as geo_post
import geo_reference as geo
import model_reference as model
import post_reference as post
import synthetic_funnel
import synthetic_geo
from dataset_models import geo_model_data, geo_national_plan, with_gaps
from transform_reference import adstock

try:
    import pymc_model
except ImportError:
    pymc_model = None

DATASETS = (synthetic_funnel.funnel_weekly, synthetic_funnel.funnel_geo)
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
        "spend": [cut(x) for x in dataset["spend"]],
        "controls": {k: cut(v) for k, v in dataset["controls"].items()},
        "history": n,
    }


class Linear(unittest.TestCase):
    def cases(self) -> list[model.ModelData]:
        with_priors = synthetic_funnel.funnel_weekly()
        with_priors["specs"] = [{"alpha_a": 2.0, "alpha_b": 3.0}, {"variable": "linear"}, {"effect": "share"}, {}]
        return [synthetic_funnel.funnel_models(d).outcome for d in (with_priors, synthetic_funnel.funnel_geo())]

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
            models = synthetic_funnel.funnel_models(dataset)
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
            models = synthetic_funnel.funnel_models(make())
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
            models = synthetic_funnel.funnel_models(make())
            (theta,), mediators = draws_of(models, 9)
            at = [m[0] for m in mediators]
            total = funnel.decompose(theta, at, models).total.sum(axis=0)
            for c in range(models.n_channels):
                curve = funnel.response_curve(theta, at, models, c, steps)
                self.assertEqual(curve[0], 0.0)
                self.assertAlmostEqual(curve[4] / total[c], 1.0, places=11)
                self.assertTrue(bool((np.diff(curve) > 0.0).all()))
                bend = np.diff(curve, 2) / total[c]
                straight = models.outcome.is_straight[c]
                self.assertTrue(bool((np.abs(bend) < 1e-12).all() if straight else (bend < 0.0).all()))
                below, above = funnel.response_curve(theta, at, models, c, np.array([1.0 - 1e-5, 1.0 + 1e-5]))
                slope = (above - below) / 2e-5 / models.outcome.spend_total[c]
                self.assertAlmostEqual(funnel.marginal_roi(theta, at, models, c) / slope, 1.0, places=6)

    def test_results_summarise_the_draws(self):
        models = synthetic_funnel.funnel_models(synthetic_funnel.funnel_weekly())
        draws, mediators = draws_of(models, 10, 3)
        got = funnel.results(draws, mediators, models, MULTIPLIERS)
        parts = [funnel.decompose(theta, [m[d] for m in mediators], models) for d, theta in enumerate(draws)]
        total = np.array([x.total.sum(axis=0) for x in parts])
        np.testing.assert_allclose(got["contribution"]["q50"], np.median(total, axis=0), rtol=1e-12)
        np.testing.assert_allclose(got["roi_parts"]["mean"].sum(axis=1), got["roi"]["mean"], rtol=1e-12)
        np.testing.assert_allclose(got["roi_parts"]["mean"][:, 0], np.mean([model.constrain(x, models.outcome)["roi"][:4] for x in draws], axis=0), rtol=1e-12)
        outside = np.array([x.baseline.sum() + x.own.sum() for x in parts])
        self.assertAlmostEqual(float(got["baseline_share"]["mean"]), float(np.mean(outside / (outside + total.sum(axis=1)))))
        np.testing.assert_allclose(got["response_curves"]["mean"][:, 2], got["contribution"]["mean"], rtol=1e-11)
        with self.assertRaisesRegex(ValueError, "same number of draws"):
            funnel.results(draws, [mediators[0], mediators[1][:2]], models, MULTIPLIERS)

    def test_without_mediators_it_is_the_model_alone(self):
        dataset = synthetic_funnel.funnel_weekly()
        dataset["mediators"] = {}
        models = synthetic_funnel.funnel_models(dataset)
        draws, _ = draws_of(models, 11, 2)
        got, want = funnel.results(draws, [], models, MULTIPLIERS), post.results(draws, models.outcome, MULTIPLIERS)
        for key, summary in want.items():
            for name, value in summary.items():
                np.testing.assert_allclose(got[key][name], value, rtol=1e-12)

    def test_a_mediator_nothing_moves_and_a_channel_without_spend(self):
        dataset = synthetic_funnel.funnel_weekly()
        dataset["spend"][2] = np.zeros(156)
        dataset["specs"][2] = {"effect": "share"}
        dataset["mediators"]["searches"]["moved_by"] = []
        models = synthetic_funnel.funnel_models(dataset)
        self.assertEqual(models.mediators[0].data.n_channels, 0)
        self.assertEqual(models.mediators[1].data.is_share.tolist(), [False, True])
        draws, mediators = draws_of(models, 12, 2)
        got = funnel.results(draws, mediators, models, MULTIPLIERS)
        self.assertTrue(bool((got["contribution_parts"]["mean"][:, 1] == 0.0).all()) and got["contribution_parts"]["mean"][2, 2] > 0.0)
        for value in (got["roi"]["mean"], got["roi_parts"]["mean"][:, 0], got["marginal_roi"]["mean"]):
            np.testing.assert_array_equal(np.isnan(value), [False, False, True, False])

    def test_the_priors_of_a_mediators_model(self):
        dataset = synthetic_funnel.funnel_weekly()
        dataset["specs"][0] = {"roi_mu": 1.5, "roi_sd": 0.1, "alpha_a": 3.0}
        models = synthetic_funnel.funnel_models(dataset)
        spend = np.array([float(np.sum(x)) for x in dataset["spend"][:2]])
        searches = models.mediators[0].data
        mu, sd = model.paid_total_prior(float(dataset["mediators"]["searches"]["series"].sum()), spend)
        self.assertEqual((searches.roi_mu.tolist(), searches.roi_sd.tolist(), searches.alpha_a.tolist()), ([mu, mu], [sd, sd], [1.0, 1.0]))
        self.assertEqual(models.outcome.roi_mu[0], 1.5)
        self.assertEqual((models.outcome.share_a[4], models.outcome.share_b[4]), (model.SHARE_A, model.MEDIATOR_SHARE_B))

    def test_a_channel_for_the_country(self):
        reach = np.array([[100.0, 0.0, 50.0], [300.0, 0.0, 0.0]])
        frequency = np.array([[2.0, 0.0, 3.0], [4.0, 0.0, 0.0]])
        total, times = funnel.country_channel(reach, frequency)
        self.assertEqual((total.tolist(), times.tolist()), ([400.0, 0.0, 50.0], [3.5, 0.0, 3.0]))
        self.assertIs(funnel.country_channel(reach, None)[1], None)
        self.assertIs(funnel.country_channel(reach[0], frequency[0])[1].base, frequency)

    def test_models_that_do_not_belong_together_are_refused(self):
        weekly, geos = (synthetic_funnel.funnel_models(make()) for make in DATASETS)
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


def all_cases() -> list[tuple[dict, funnel.Funnel]]:
    """The two datasets, and again with media before the KPI."""
    datasets = [*(make() for make in DATASETS), *(with_history(make(), 10) for make in DATASETS)]
    return [(d, synthetic_funnel.funnel_models(d)) for d in datasets]


def plan(dataset: dict, horizon: int) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """The baseline columns of the periods after the data, and the last media again, a little more of
    them at the same frequency."""
    base, _ = post.future_base_design(len(dataset["dates"]), dataset["config"], horizon, list(dataset["controls"].values()), [])
    media, frequency = geo_national_plan(dataset, -horizon)
    return base, 1.1 * media, frequency


def country(dataset: dict) -> tuple[np.ndarray, np.ndarray]:
    """The KPI of the country (T) and the spend of its channels (T x C)."""
    return geo_post.national_series(dataset["kpi"]), geo_post.national_columns(dataset["spend"])


class Combined(unittest.TestCase):
    """The results that change the media or go on after the data."""

    def test_spans(self):
        for dataset, models in all_cases():
            draws, mediators = draws_of(models, 21, 2)
            t = models.outcome.n_times
            whole, first, rest = funnel.spans(draws[:1], [m[:1] for m in mediators], models, *country(dataset), [(0, t), (0, 40), (40, t - 40)])
            for key in ("contribution", "contribution_parts", "own", "baseline"):
                np.testing.assert_allclose(first[key]["mean"] + rest[key]["mean"], whole[key]["mean"], rtol=1e-11, atol=1e-6)
            np.testing.assert_allclose(whole["activity_parts"]["mean"].sum(axis=1), whole["activity"]["mean"], rtol=1e-12)
            np.testing.assert_allclose(whole["roi"]["mean"] * whole["spend"], whole["activity"]["mean"], rtol=1e-12)
            if models.outcome.history == 0:
                np.testing.assert_allclose(whole["activity_parts"]["mean"], whole["contribution_parts"]["mean"], rtol=1e-9, atol=1e-6)

    def test_period_curves_and_a_trial(self):
        for dataset, models in all_cases():
            draws, mediators = draws_of(models, 22, 1)
            _, spend = country(dataset)
            t = models.outcome.n_times
            curves = funnel.period_curves(draws, mediators, models, spend, range(20, 40), [0.0, 1.0 - 1e-5, 1.0, 1.0 + 1e-5, 2.0])
            self.assertEqual([c["channel"] for c in curves], list(range(models.n_channels)))
            span = funnel.spans(draws, mediators, models, country(dataset)[0], spend, [(20, 20)])[0]
            for c, got in enumerate(curves):
                zero, below, now, above, _ = got["curve"]["mean"]
                self.assertEqual(zero, 0.0)
                self.assertAlmostEqual(now / span["activity"]["mean"][c], 1.0, places=9)
                self.assertAlmostEqual((above - below) / 2e-5 / got["spend"] / got["marginal"]["mean"][2], 1.0, places=5)
            if models.outcome.history == 0:
                whole = funnel.period_curves(draws, mediators, models, spend, range(t), [0.5])
                want = [funnel.response_curve(draws[0], [m[0] for m in mediators], models, c, np.array([0.5]))[0] for c in range(models.n_channels)]
                np.testing.assert_allclose([c["curve"]["mean"][0] for c in whole], want, rtol=1e-11)
            (totals,) = funnel.period_totals(draws, mediators, models, spend, [range(20, 40)], [0.0, 2.0])
            self.assertEqual(totals["channels"], list(range(models.n_channels)))
            self.assertAlmostEqual(totals["total"]["mean"][1] / sum(c["curve"]["mean"][4] for c in curves), 1.0, places=9)
            trial = funnel.period_trial(draws, mediators, models, spend, range(20, 40), [2.0] * models.n_channels)
            self.assertAlmostEqual(trial["total"]["mean"] / sum(c["curve"]["mean"][4] - c["curve"]["mean"][2] for c in curves), 1.0, places=9)

    def test_reallocation(self):
        for dataset, models in all_cases()[:2]:
            draws, mediators = draws_of(models, 23, 2)
            got = funnel.reallocate(draws, mediators, models, steps=20)
            self.assertEqual(got["spend_after"].size, models.n_channels)
            self.assertGreaterEqual(got["uplift"]["mean"], 0.0)
            multipliers = got["spend_after"] / got["spend_before"]
            at = lambda ms: np.mean([[funnel.response_curve(x, [m[d] for m in mediators], models, c, [v])[0] for c, v in enumerate(ms)] for d, x in enumerate(draws)], axis=0)  # noqa: E731
            np.testing.assert_allclose(got["contribution_after"]["mean"], at(multipliers), rtol=1e-12)
            np.testing.assert_allclose(got["contribution_before"]["mean"], at(np.ones(models.n_channels)), rtol=1e-12)

    def test_a_reallocation_over_periods(self):
        for dataset, models in all_cases():
            draws, mediators = draws_of(models, 25, 2)
            _, spend = country(dataset)
            asked = (draws, mediators, models, spend)
            got = funnel.reallocate_periods(*asked, range(20, 30), steps=10)
            before = got["spend_before"]
            multipliers = np.divide(got["spend_after"], before, out=np.ones_like(before), where=before > 0.0)
            trial = funnel.period_trial(*asked, range(20, 30), multipliers)
            self.assertAlmostEqual(got["uplift"]["mean"], trial["total"]["mean"], delta=1e-9 * abs(got["total_before"]["mean"]))
            every = funnel.reallocate_periods(*asked, range(models.outcome.n_times), steps=10)
            whole = funnel.reallocate(draws, mediators, models, steps=10)
            if models.outcome.history == 0:
                self.assertEqual(every["steps_taken"], whole["steps_taken"])
                np.testing.assert_allclose(every["uplift"]["mean"], whole["uplift"]["mean"], rtol=1e-8)
            else:
                # The media before the KPI stay, so the periods bring less than the whole did.
                self.assertTrue(every["total_before"]["mean"] < whole["total_before"]["mean"])

    def test_a_forecast_is_that_of_the_outcome_model_given_the_mediators(self):
        horizon = 6
        for dataset, models in all_cases():
            draws, mediators = draws_of(models, 24, 1)
            base, media, frequency = plan(dataset, horizon)
            got = funnel.forecast(draws, mediators, models, base, media, frequency)
            parts = got["baseline"]["mean"] + got["contributions"]["mean"].sum(axis=1) + got["own"]["mean"].sum(axis=1)
            np.testing.assert_allclose(parts, got["expected"]["mean"], rtol=1e-12)
            self.assertAlmostEqual(got["uplift"]["mean"] / got["contributions"]["mean"].sum(), 1.0)
            if not isinstance(models.outcome, geo.GeoData):
                its = [post.forecast(m, x.data, base, media[:, x.moved_by], frequency[:, x.moved_by])["expected"]["mean"] for m, x in zip(mediators, models.mediators)]
                want = post.forecast(draws, models.outcome, base, np.column_stack([media, *its]), np.hstack([frequency, np.zeros((horizon, 2))]))
                np.testing.assert_allclose(got["expected"]["mean"], want["expected"]["mean"], rtol=1e-12)

    def test_the_noise_of_a_forecast_reads_every_model(self):
        for dataset, models in all_cases()[:2]:
            draws, mediators = draws_of(models, 25, 1)
            base, media, frequency = plan(dataset, 5)
            many = np.repeat(draws, 3000, axis=0), [np.repeat(m, 3000, axis=0) for m in mediators]
            # Every row is the same draw, so the spread of the first period is the noise alone.
            got = funnel.forecast(*many, models, base, media, frequency, noise_seed=3)
            wide = (got["predicted"]["q95"][0] - got["predicted"]["q05"][0]) / (2.0 * 1.6448536)
            p = geo.constrain(draws[0], models.outcome)
            variance = float(np.sum(np.square(post._noise_scales(p, models.outcome))))
            for j, (m, (draw,)) in enumerate(zip(models.mediators, mediators)):
                scales = post._noise_scales(geo.constrain(draw, m.data), m.data)
                for g, scale in enumerate(scales):
                    unit = np.zeros((len(scales), models.outcome.n_times))
                    unit[g, -1] = scale
                    of_geos = isinstance(m.data, geo.GeoData)
                    variance += float(funnel.through(models, p, j, unit if of_geos else unit[0])[-1] ** 2)
            self.assertAlmostEqual(wide / np.sqrt(variance), 1.0, delta=0.05)

    def test_a_holdout_predicts_the_mediators(self):
        dataset = synthetic_funnel.funnel_weekly()
        models = synthetic_funnel.funnel_models(dataset)
        draws, mediators = draws_of(models, 26, 2)
        base, media, frequency = plan(dataset, 4)
        every = np.hstack([media, np.full((4, 2), 1e9)])
        laters = [funnel.planned(models.outcome, base, every, np.hstack([frequency, np.zeros((4, 2))]))]
        laters += [funnel.planned(m.data, base, media[:, m.moved_by], frequency[:, m.moved_by]) for m in models.mediators]
        want = funnel.forecast(draws, mediators, models, base, media, frequency)["expected"]["mean"]
        np.testing.assert_allclose(funnel.held_out(draws, mediators, models, laters), want, rtol=1e-12)

    def test_the_next_move(self):
        dataset = synthetic_funnel.funnel_weekly()
        models = synthetic_funnel.funnel_models(dataset)
        rng = np.random.default_rng(27)
        near = lambda data: geo.quick_start(data) + rng.normal(0.0, 0.05, (60, data.n_params))  # noqa: E731
        draws, mediators = near(models.outcome), [near(m.data) for m in models.mediators]
        base, media, frequency = plan(dataset, 6)
        got = funnel.next_move(draws, mediators, models, base, media, frequency, seed=5, replications=8)
        self.assertTrue(bool((got["ratio"] > 0.0).all() and (got["ratio"] < 1.5).all()))
        self.assertTrue(1.0 <= got["effective_draws"] <= 60.0)
        still = [c for c in range(4) if all(c not in m.moved_by for m in models.mediators)]
        np.testing.assert_array_equal(got["ratio"][still], got["direct_ratio"][still])
        # Draws that are all one have no width to narrow.
        one = funnel.next_move(np.repeat(draws[:1], 5, axis=0), [np.repeat(m[:1], 5, axis=0) for m in mediators], models, base, media, frequency, seed=5, replications=2)
        self.assertTrue(np.isnan(one["ratio"]).all() and np.isnan(one["direct_ratio"]).all())
        with self.assertRaisesRegex(ValueError, "national model"):
            geos = synthetic_funnel.funnel_models(synthetic_funnel.funnel_geo())
            funnel.next_move(*draws_of(geos, 1), geos, base, media)

    def test_without_mediators_they_are_those_of_the_model_alone(self):
        dataset = synthetic_funnel.funnel_weekly()
        dataset["mediators"] = {}
        models = synthetic_funnel.funnel_models(dataset)
        data, (draws, _) = models.outcome, draws_of(models, 28, 3)
        kpi, spend = country(dataset)
        base, media, frequency = plan(dataset, 5)
        cases = [
            (funnel.spans(draws, [], models, kpi, spend, [(3, 9)])[0], post.spans(draws, data, kpi, spend, [(3, 9)])[0]),
            (funnel.period_trial(draws, [], models, spend, [4, 5], [2.0] * 4), post.period_trial(draws, data, spend, [4, 5], [2.0] * 4)),
            (funnel.reallocate(draws, [], models, steps=50), post.reallocate(draws, data, steps=50)),
            (funnel.forecast(draws, [], models, base, media, frequency, noise_seed=2), post.forecast(draws, data, base, media, frequency, noise_seed=2)),
            (funnel.next_move(draws, [], models, base, media, frequency, seed=2), post.next_move(draws, data, base, media, frequency, seed=2)),
        ]
        for got, want in cases:
            self.assert_same(got, want)
        want = post.pooled_roi(draws, data, [0, 2])
        self.assert_same(funnel.pooled_roi(draws, [], models, [0, 2]), want)

    def assert_same(self, got, want):
        """Every value of `want`, whatever holds it, is in `got`."""
        if isinstance(want, dict):
            for key, value in want.items():
                self.assert_same(got[key], value)
        elif isinstance(want, list) and want and isinstance(want[0], dict):
            for a, b in zip(got, want, strict=True):
                self.assert_same(a, b)
        else:
            np.testing.assert_allclose(got, want, rtol=1e-10, atol=1e-7)

    def test_the_pooled_roi_is_that_of_the_total(self):
        models = synthetic_funnel.funnel_models(synthetic_funnel.funnel_weekly())
        draws, mediators = draws_of(models, 29, 2)
        roi = funnel.results(draws, mediators, models, MULTIPLIERS)["roi"]
        np.testing.assert_allclose(funnel.pooled_roi(draws, mediators, models, [1])["mean"], roi["mean"][1], rtol=1e-12)


class PerGeo(unittest.TestCase):
    """geo_results(), with mediators and without, with a history and with gaps in the record."""

    def cases(self) -> list[tuple]:
        of_funnel = synthetic_funnel.funnel_geo()
        inputs = synthetic_funnel.funnel_inputs(with_history(synthetic_funnel.funnel_geo(), 10))[0]
        gapped = with_gaps(synthetic_geo.geo_small(), ((20, 30),))
        return [
            (synthetic_funnel.funnel_inputs(of_funnel)[0], synthetic_funnel.funnel_models(of_funnel)),
            (inputs, synthetic_funnel.funnel_models(with_history(of_funnel, 10))),
            (gapped, funnel.Funnel(geo_model_data(gapped), [])),
        ]

    def test_the_geos_add_up_to_the_country_in_every_draw(self):
        for dataset, models in self.cases():
            run = draws_of(models, 31)
            c = models.n_channels
            kpi, spend = geo_post.national_series(dataset["kpi"]), geo_post.national_columns(dataset["spend"])[:, :c]
            for span in ((0, models.outcome.n_times), (12, 13)):
                geos = funnel.geo_results(*run, models, dataset["kpi"], dataset["spend"][:c], span)
                (country,) = funnel.spans(*run, models, kpi, spend, [span])
                for key in ("baseline", "contribution", "activity", "own"):
                    if key in country:
                        np.testing.assert_allclose(sum(g[key]["mean"] for g in geos), country[key]["mean"], rtol=1e-11)
                np.testing.assert_allclose(sum(g["kpi"] for g in geos), country["kpi"], rtol=1e-12)
                paid = np.array([np.ndim(x) == 2 for x in dataset["spend"][:c]]) & (country["spend"] > 0.0)
                spent = np.array([g["spend"] for g in geos])
                weighted = sum(np.where(s > 0.0, s, 0.0) * np.nan_to_num(g["roi"]["mean"]) for s, g in zip(spent, geos)) / country["spend"]
                np.testing.assert_allclose(weighted[paid], country["roi"]["mean"][paid], rtol=1e-11)
                self.assertTrue(np.isnan(spent[:, ~paid]).all())

    def test_the_parts_of_a_geo_are_its_fit(self):
        for dataset, models in self.cases():
            (theta,), mediators = draws_of(models, 32)
            c, data = models.n_channels, models.outcome
            geos = funnel.geo_results(np.array([theta]), mediators, models, dataset["kpi"], dataset["spend"][:c], (3, 40))
            fit = geo.baseline(theta, data) + geo.contributions(theta, data).sum(axis=2)
            for g, one in enumerate(geos):
                parts = one["baseline"]["mean"] + one["contribution"]["mean"].sum() + one["own"]["mean"].sum()
                self.assertAlmostEqual(parts, fit[g, 3:43].sum(), delta=1e-10 * abs(parts))

    def test_above_the_country_counts_the_draws(self):
        dataset, models = self.cases()[0]
        draws, mediators = draws_of(models, 33, 4)
        ask = lambda at: funnel.geo_results(draws[at], [m[at] for m in mediators], models, dataset["kpi"], dataset["spend"][: models.n_channels], (0, 94))  # noqa: E731
        geos, alone = ask(slice(None)), [ask(slice(d, d + 1)) for d in range(4)]
        spend = np.array([one["spend"] for one in geos])
        rois = np.array([[one["roi"]["mean"] for one in each] for each in alone])
        national = (rois * spend).sum(axis=1) / spend.sum(axis=0)
        with np.errstate(invalid="ignore"):
            want = np.where(np.isnan(rois[0]), np.nan, (rois > national[:, None]).mean(axis=0))
        np.testing.assert_array_equal([one["above"] for one in geos], want)

    def test_a_geo_with_all_the_spend_has_no_country_to_compare_with(self):
        dataset, models = self.cases()[2]
        spend = [np.array(x, copy=True) for x in dataset["spend"]]
        c = next(i for i, x in enumerate(spend) if x.ndim == 2)
        spend[c][1:] = 0.0
        geos = funnel.geo_results(*draws_of(models, 34), models, dataset["kpi"], spend, (0, 50))
        self.assertTrue(np.isfinite(geos[0]["roi"]["mean"][c]))
        self.assertTrue(np.isnan([one["above"][c] for one in geos]).all())
        self.assertTrue(np.isnan([one["roi"]["mean"][c] for one in geos[1:]]).all())

    def test_what_is_refused(self):
        dataset, models = self.cases()[2]
        run = (*draws_of(models, 35), models, dataset["kpi"], dataset["spend"])
        for span in ((0, 0), (-1, 5), (100, 5)):
            with self.assertRaises(ValueError):
                funnel.geo_results(*run, span)
        national = synthetic_funnel.funnel_models(synthetic_funnel.funnel_weekly())
        with self.assertRaises(ValueError):
            funnel.geo_results(*draws_of(national, 36), national, dataset["kpi"], dataset["spend"], (0, 5))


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
                self.assertAlmostEqual(whole / sales, synthetic_funnel._FUNNEL_MEDIATORS[key]["effect"])
            for name, spend in zip(names, dataset["spend"]):
                roi = synthetic_funnel._FUNNEL_DIRECT[name][1]
                self.assertAlmostEqual(true["direct"][name] / float(np.sum(spend)), roi, places=3)

    def test_the_quick_estimate_of_every_model_ends(self):
        models = synthetic_funnel.funnel_models(synthetic_funnel.funnel_weekly())
        for data in (models.outcome, *(m.data for m in models.mediators)):
            self.assertEqual(geo.quick_estimate(data)["stop"], "improvement")


if __name__ == "__main__":
    unittest.main()
