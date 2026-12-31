"""Checks of the national results of a geo model: geo_post_reference.py and what post_reference.py
summarises from it (MODEL.md "Results of a geo model")."""

from __future__ import annotations

import math
import unittest

import numpy as np

import dataset_files
import dataset_models
import geo_post_reference as geo_post
import geo_reference as geo
import goldens_common
import goldens_geo
import post_reference as post
import reliability_reference as reliability
import synthetic
import synthetic_geo
from num_reference import Rng
from reference_testing import national, own_priors_data

DATASETS = (synthetic_geo.geo_small, synthetic_geo.geo_skewed)


def cases(seed: int, n: int = 3) -> list[tuple[dict, geo.GeoData, np.ndarray]]:
    """Each geo dataset with its model and `n` points standing in for draws."""
    rng = np.random.default_rng(seed)
    out = []
    for make in DATASETS:
        dataset = make()
        data = dataset_models.geo_model_data(dataset, sigma_per_geo=make is synthetic_geo.geo_skewed)
        out.append((dataset, data, np.array([goldens_common.theta_near_start(rng, data) for _ in range(n)])))
    return out


class GeoResults(unittest.TestCase):
    def test_the_decomposition_is_the_sum_over_the_geos(self):
        for _, data, draws in cases(1):
            for theta in draws:
                baseline, contrib = post.decompose(theta, data)
                np.testing.assert_allclose(baseline, geo.baseline(theta, data).sum(axis=0), rtol=1e-12)
                np.testing.assert_allclose(contrib, geo.contributions(theta, data).sum(axis=0), rtol=1e-12, atol=1e-12)

    def test_baseline_plus_contributions_is_the_fit_the_density_reads(self):
        for _, data, draws in cases(2):
            theta = draws[0]
            baseline, contrib = post.decompose(theta, data)
            # At sigma = 1 the gradient in tau[g] and the residuals of the density: sum_t (y - mean).
            at = 3 * data.n_channels + data.n_rf + data.n_base
            unit = theta.copy()
            unit[at : at + data.n_sigma] = 0.0
            _, grad = geo.logp_and_grad(unit, data)
            tau = geo.unpack(unit, data)["tau"]
            first_tau = at + data.n_sigma + data.n_channels + data.n_geos * data.n_channels
            resid = grad[first_tau : first_tau + data.n_geos - 1] + tau / geo.TAU_SD**2
            others = np.delete(np.arange(data.n_geos), data.baseline_geo)
            y = data.y.reshape(data.n_geos, data.n_times)
            fit = geo.baseline(theta, data) + geo.contributions(theta, data).sum(axis=2)
            scaled = (fit / data.population[:, None] - data.y_mean) / data.y_std
            np.testing.assert_allclose((y - scaled).sum(axis=1)[others], resid, rtol=1e-9, atol=1e-9)
            np.testing.assert_allclose(baseline + contrib.sum(axis=1), fit.sum(axis=0), rtol=1e-12)
            np.testing.assert_allclose(post.fitted(draws[:1], data), fit.sum(axis=0), rtol=1e-12)

    def test_contributions_sum_to_the_totals(self):
        points = [(data, theta) for _, data, draws in cases(3) for theta in draws]
        own = own_priors_data()
        points.append((own, goldens_common.theta_near_start(np.random.default_rng(4), own)))
        for data, theta in points:
            p = geo.constrain(theta, data)
            _, contrib = post.decompose(theta, data)
            total = p["effect"] * data.effect_scale
            np.testing.assert_allclose(contrib.sum(axis=0), total, rtol=1e-12)
            np.testing.assert_allclose(total, p["roi"] * data.spend_total / data.kpi_value, rtol=1e-12)
            for c in range(data.n_channels):
                curve = post.response_curve(theta, data, c, np.array([0.0, 1.0]))
                self.assertEqual(curve[0], 0.0)
                self.assertAlmostEqual(curve[1], total[c], delta=1e-12 * total[c])

    def test_marginal_roi_is_the_slope_of_the_response_curve(self):
        for _, data, draws in cases(5):
            for c in range(data.n_channels):
                h = 1e-5
                lo, hi = post.response_curve(draws[0], data, c, np.array([1.0 - h, 1.0 + h]))
                got = post.marginal_roi(draws[0], data, c)
                self.assertAlmostEqual(got, (hi - lo) / (2 * h) * data.kpi_value / data.spend_total[c], delta=1e-7 * got)

    def test_a_change_saturates_in_each_geo(self):
        _, data, draws = cases(6)[0]
        p = geo.constrain(draws[0], data)
        x = data.media[:, 0].reshape(data.n_geos, data.n_times)
        shape = np.array([post.hill(2.0 * post.adstock(x[g], p["alpha"][0], data.max_lag), p["ec"][0]) for g in range(data.n_geos)])
        weights = data.population * np.exp(p["eta"][0] * p["z"][:, 0])
        want = p["effect"][0] * data.effect_scale[0] * (weights @ shape.sum(axis=1)) / geo_post.national_shape(p, data, 0).sum()
        self.assertAlmostEqual(post.response_curve(draws[0], data, 0, [2.0])[0], want, delta=1e-12 * want)

    def test_a_span_of_the_whole_data_gives_the_totals(self):
        for dataset, data, draws in cases(7):
            kpi, spend = national(dataset)
            whole = post.spans(draws, data, kpi, spend, [(0, data.n_times)])[0]
            results = post.results(draws, data, np.array([1.0]))
            for stat in ("mean", "q05", "q50", "q95"):
                np.testing.assert_allclose(whole["contribution"][stat], results["contribution"][stat], rtol=1e-11)
                np.testing.assert_allclose(whole["activity"][stat], results["contribution"][stat], rtol=1e-11)
                np.testing.assert_allclose(whole["roi"][stat], results["roi"][stat], rtol=1e-11)
                np.testing.assert_allclose(whole["share"][stat], results["share"][stat], rtol=1e-11)

    def test_period_curves_agree_with_the_curves_of_the_run_and_the_spans(self):
        for dataset, data, draws in cases(8):
            kpi, spend = national(dataset)
            one, m = draws[:1], (0.0, 0.5, 1.0, 2.0)
            whole = post.period_curves(one, data, spend, range(data.n_times), m)
            some = post.period_curves(one, data, spend, range(8, 14), (0.0, 1.0))
            span = post.spans(one, data, kpi, spend, [(8, 6)])[0]
            for curve in whole:
                c = curve["channel"]
                self.assertAlmostEqual(curve["boundary"], 1.0, delta=1e-15)
                np.testing.assert_allclose(curve["curve"]["mean"], post.response_curve(one[0], data, c, m), rtol=1e-11)
                self.assertAlmostEqual(curve["marginal"]["mean"][2], post.marginal_roi(one[0], data, c), delta=1e-11)
            self.assertTrue(some)
            for curve in some:
                self.assertEqual(curve["curve"]["mean"][0], 0.0)
                activity = span["activity"]["mean"][curve["channel"]]
                self.assertAlmostEqual(curve["curve"]["mean"][1], activity, delta=1e-10 * activity)

    def test_the_spend_seen_reads_the_series_of_the_country(self):
        for dataset, data, draws in cases(9, 1):
            _, spend = national(dataset)
            for curve in post.period_curves(draws, data, spend, range(60, 64), (1.0,)):
                x = geo_post.national_series(dataset["media"][curve["channel"]])
                self.assertAlmostEqual(curve["boundary"], x.max() / x[60:64].max(), delta=1e-12 * curve["boundary"])

    def test_a_reallocation_that_moves_nothing_gives_the_present(self):
        for _, data, draws in cases(10):
            ones = np.ones(data.n_channels)
            got = post.reallocate(draws, data, None, ones, ones)
            np.testing.assert_allclose(got["contribution_after"]["mean"], got["contribution_before"]["mean"], rtol=1e-12)
            moved = post.reallocate(draws, data)
            self.assertGreater(moved["uplift"]["mean"], 0.0)
            for c in range(data.n_channels):
                want = [post.response_curve(t, data, c, [moved["spend_after"][c] / data.spend_total[c]])[0] for t in draws]
                self.assertAlmostEqual(moved["contribution_after"]["mean"][c], np.mean(want), delta=1e-10 * np.mean(want))

    def test_a_plan_is_allocated_by_the_shares_of_the_history(self):
        for dataset, data, draws in cases(11, 1):
            for c in np.flatnonzero(~data.national):
                x = dataset["media"][c]
                np.testing.assert_allclose(geo_post.geo_shares(data, c), x.sum(axis=1) / x.sum(), rtol=1e-13)

    def test_a_forecast_is_what_the_model_of_the_longer_data_gives(self):
        # The plan is the country's; per geo the same periods appended by hand to every series.
        dataset, data, draws = cases(12, 1)[1]
        p = geo.constrain(draws[0], data)
        h, t = 6, data.n_times
        media, frequency = dataset_models.geo_national_plan(dataset, t - h)
        controls = list(dataset["controls"].values())
        planned = [None, controls[1][-h:]]
        base, assumed = post.future_base_design(t, dataset["config"], h, controls, planned)
        self.assertEqual(assumed, [0])
        got = post.forecast(draws, data, base, media, frequency)
        for c, x in enumerate(dataset["media"]):
            total = 0.0
            past = 0.0
            for g, pop in enumerate(data.population):
                own = x / data.population.sum() if x.ndim == 1 else x[g] / pop
                share = pop / data.population.sum() if x.ndim == 1 else x[g].sum() / x.sum()
                series = np.concatenate([own, media[:, c] * share / pop]) / data.media_median[c]
                if data.is_rf[c]:
                    f = np.concatenate([dataset["frequency"][c][g], frequency[:, c]])
                    shape = post.adstock(series * post.frequency_hill(f, p["ec"][c], p["slope"][c]), p["alpha"][c], data.max_lag)
                else:
                    shape = post.hill(post.adstock(series, p["alpha"][c], data.max_lag), p["ec"][c])
                w = pop * math.exp(p["eta"][c] * p["z"][g, c])
                past += w * shape[:t].sum()
                total = total + w * shape[t:]
            want = p["effect"][c] * data.effect_scale[c] * total / past
            np.testing.assert_allclose(got["contributions"]["mean"][:, c], want, rtol=1e-11, atol=1e-11)
        want = np.zeros(h)
        for g, pop in enumerate(data.population):
            level = base[:, : data.n_shared] @ p["b"][: data.n_shared] + p["tau"][g] + base[:, -1] * p["gamma"][g, 1]
            want += (level * data.y_std + data.y_mean) * pop
        np.testing.assert_allclose(got["baseline"]["mean"], want, rtol=1e-12)

    def held_out_case(self, i: int) -> tuple:
        """A dataset, the model of all but its last 6 periods, a draw, the shared columns of those
        periods, the controls before them and what each geo had in them."""
        dataset, n = cases(15, 1)[i][0], 98
        data = dataset_models.geo_model_data(dataset_models.geo_head(dataset, n))
        draws = goldens_common.theta_near_start(np.random.default_rng(15), data)[None, :]
        shared, _ = post.future_base_design(n, dataset["config"], 6, [], [])
        controls = list(dataset["controls"].values())
        later = {
            "controls": [x[..., n:] for x in controls],
            "media": [x[..., n:] for x in dataset["media"]],
            "frequency": [None if f is None else f[..., n:] for f in dataset["frequency"]],
        }
        return dataset, data, draws, shared, [x[..., :n] for x in controls], later

    def test_the_held_out_periods_are_those_each_geo_had(self):
        dataset, data, draws, shared, controls, later = self.held_out_case(1)
        p, n = geo.constrain(draws[0], data), data.n_times
        want = np.zeros(6)
        for g, pop in enumerate(data.population):
            level = shared @ p["b"][: data.n_shared] + p["tau"][g]
            for k, (past, future) in enumerate(zip(controls, later["controls"])):
                own = future if future.ndim == 1 else future[g]
                level = level + (own - past.mean()) / past.std() * p["gamma"][g, k]
            want += (level * data.y_std + data.y_mean) * pop
        for c, x in enumerate(dataset["media"]):
            past, total = 0.0, np.zeros(6)
            for g, pop in enumerate(data.population):
                series = (x / data.population.sum() if x.ndim == 1 else x[g] / pop) / data.media_median[c]
                if data.is_rf[c]:
                    hill = post.frequency_hill(dataset["frequency"][c][g], p["ec"][c], p["slope"][c])
                    shape = post.adstock(series * hill, p["alpha"][c], data.max_lag)
                else:
                    shape = post.hill(post.adstock(series, p["alpha"][c], data.max_lag), p["ec"][c])
                w = pop * math.exp(p["eta"][c] * p["z"][g, c])
                past += w * shape[:n].sum()
                total += w * shape[n:]
            want += p["effect"][c] * data.effect_scale[c] * total / past
        np.testing.assert_allclose(geo_post.held_out(draws, data, shared, controls, later), want, rtol=1e-12)

    def test_held_out_periods_that_follow_the_plan_are_its_forecast(self):
        dataset, data, draws, shared, controls, later = self.held_out_case(0)
        media, frequency = dataset_models.geo_national_plan(dataset, data.n_times)
        shares = [None if x.ndim == 1 else geo_post.geo_shares(data, c)[:, None] for c, x in enumerate(later["media"])]
        planned = [media[:, c] if s is None else s * media[:, c] for c, s in enumerate(shares)]
        at_mean = [x if x.ndim == 1 else np.full(x.shape, controls[k].mean()) for k, x in enumerate(later["controls"])]
        got = geo_post.held_out(draws, data, shared, controls, {**later, "controls": at_mean, "media": planned})
        plan = [x if x.ndim == 1 else None for x in later["controls"]]
        base, _ = post.future_base_design(data.n_times, dataset["config"], 6, controls, plan)
        want = post.forecast(draws, data, base, media, frequency)["expected"]["mean"]
        np.testing.assert_allclose(got, want, rtol=1e-12)

    def test_a_held_out_control_per_capita_is_read_as_the_model_reads_it(self):
        _, data, draws, shared, controls, later = self.held_out_case(0)
        people = data.population[:, None]
        counts = [controls[0] * people, controls[1]]
        later_counts = {**later, "controls": [later["controls"][0] * people, later["controls"][1]]}
        got = geo_post.held_out(draws, data, shared, counts, later_counts, [True, False])
        np.testing.assert_allclose(got, geo_post.held_out(draws, data, shared, controls, later), rtol=1e-12)

    def test_the_noise_is_drawn_draw_by_draw_then_geo_by_geo(self):
        for dataset, data, draws in cases(13, 2):
            h = 3
            media, frequency = dataset_models.geo_national_plan(dataset, data.n_times - h)
            controls = list(dataset["controls"].values())
            base, _ = post.future_base_design(data.n_times, dataset["config"], h, controls, [])
            got = post.forecast(draws, data, base, media, frequency, 5)
            rng = Rng(5, 0)
            totals = []
            for theta in draws:
                fit = post.forecast(theta[None, :], data, base, media, frequency)["expected"]["mean"]
                sigma = np.broadcast_to(geo.constrain(theta, data)["sigma"], (data.n_geos,))
                z = np.array([[rng.normal() for _ in range(h)] for _ in range(data.n_geos)])
                totals.append((fit + (sigma * data.y_std * data.population) @ z).sum())
            self.assertAlmostEqual(got["predicted_total"]["mean"], np.mean(totals), delta=1e-10 * abs(np.mean(totals)))

    def test_what_a_geo_model_refuses(self):
        dataset, data, draws = cases(14, 1)[0]
        controls = list(dataset["controls"].values())
        base, _ = post.future_base_design(data.n_times, dataset["config"], 2, controls, [])
        media = np.ones((2, data.n_channels))
        with self.assertRaisesRegex(ValueError, "national model"):
            post.next_move(draws, data, base, media)
        with self.assertRaisesRegex(ValueError, "national model"):
            post.event_effect(draws, data, base, media, None, [1.0, 1.0], [(0, 2)], 1)
        with self.assertRaisesRegex(ValueError, "series per geo"):
            post.future_base_design(data.n_times, dataset["config"], 2, controls, [np.zeros(2), None])


class NextMove(unittest.TestCase):
    """next_move() of a geo model, with a plan per geo (MODEL.md "Next move of a geo model")."""

    def plan(self, dataset: dict, data: geo.GeoData, horizon: int) -> tuple:
        last = lambda series: [None if x is None else np.asarray(x)[..., -horizon:] for x in series]  # noqa: E731
        controls = list(dataset["controls"].values())
        base, _ = post.future_base_design(data.n_times, dataset["config"], horizon, controls, [None] * len(controls))
        return base, last(dataset["media"]), last(dataset["frequency"])

    def test_more_periods_tell_more_and_a_plan_of_one_geo_moves_the_answer(self):
        for dataset, data, draws in cases(31, 40):
            base, media, frequency = self.plan(dataset, data, 12)
            whole = geo_post.next_move(draws, data, base, media, frequency)
            half = geo_post.next_move(draws, data, base[:6], [x[..., :6] for x in media], [None if f is None else f[..., :6] for f in frequency])
            self.assertTrue(all(0.0 < a <= b <= 1.0 for a, b in zip(whole, half)), (whole, half))
            paused = [x.copy() for x in media]
            paused[0][..., 0, :] = 0.0
            self.assertNotEqual(whole, geo_post.next_move(draws, data, base, paused, frequency))

    def test_it_is_the_conditional_variance_of_the_joint_normal(self):
        dataset, data, draws = cases(32, 60)[0]
        base, media, frequency = self.plan(dataset, data, 3)
        totals = np.log([[geo_post._total(geo.constrain(d, data), data, c) for c in range(data.n_channels)] for d in draws])
        controls = np.broadcast_to(base[:, data.n_shared :], (data.n_geos, 3, data.n_controls))
        parts = (base[:, : data.n_shared], controls, *geo_post.per_geo_media(data, media, frequency, 3))
        # The KPI of the country is the sum of the geos', whose noise is that of forecast().
        country = np.array([sum(x if x.ndim == 1 else x.sum(axis=1) for x in geo_post._later_parts(geo.constrain(d, data), data, *parts)) for d in draws])
        noise = np.mean([(geo_post.noise_scales(geo.constrain(d, data), data) ** 2).sum() for d in draws])
        joint = np.cov(np.hstack([country, totals]).T, bias=True)
        joint[:3, :3] += noise * np.eye(3)
        summed = joint[3:, 3:] - joint[3:, :3] @ np.linalg.solve(joint[:3, :3], joint[:3, 3:])
        by_geo = geo_post.next_move(draws, data, base, media, frequency)
        for c, ratio in enumerate(by_geo):
            self.assertLessEqual(ratio, math.sqrt(summed[c, c] / joint[3 + c, 3 + c]) + 1e-12)

    def test_what_it_refuses(self):
        dataset, data, draws = cases(33)[0]
        base, media, frequency = self.plan(dataset, data, 4)
        for bad in (media[1:], [media[0][:1], *media[1:]], [-media[0] - 1.0, *media[1:]], [media[0] * math.nan, *media[1:]]):
            with self.assertRaises(ValueError):
                geo_post.next_move(draws, data, base, bad, frequency[: len(bad)])
        with self.assertRaises(ValueError):
            geo_post.next_move(draws[:0], data, base, media, frequency)
        with self.assertRaises(ValueError):
            geo_post.next_move(draws, data, base[:, 1:], media, frequency)
        # One draw, or one draw repeated, has no width: the mean of equal logs may differ from them.
        for n in (1, 20):
            same = np.repeat(draws[:1], n, axis=0)
            self.assertTrue(all(math.isnan(r) for r in geo_post.next_move(same, data, base, media, frequency)), n)


class GeoLabels(unittest.TestCase):
    """MODEL.md "Reliability labels of a geo model"."""

    def test_a_control_that_is_a_mean_is_averaged_by_population(self):
        population = np.array([3.0, 1.0])
        series = np.array([[10.0, 20.0], [30.0, 0.0]])
        np.testing.assert_array_equal(geo_post.country_control(series, population, True), [15.0, 15.0])
        np.testing.assert_array_equal(geo_post.country_control(series, population, False), [40.0, 20.0])
        np.testing.assert_array_equal(geo_post.country_control(series[0], population, True), series[0])

    def test_local_share(self):
        rng = np.random.default_rng(1)
        shared = rng.gamma(2.0, 1.0, 60)
        alike = np.array([3.0 + shared, 7.0 + shared])
        self.assertLess(reliability.local_share(alike), 1e-20)
        self.assertEqual(reliability.local_share(np.outer([0.1, 0.7, 1.0 / 3.0], np.ones(60))), 0.0)
        # Two geos that move by turns, in opposite directions, share nothing.
        self.assertAlmostEqual(reliability.local_share(np.array([[1.0, 2.0] * 30, [2.0, 1.0] * 30])), 1.0, places=12)

    def test_the_geos_add_points_as_far_as_they_vary_apart(self):
        dataset = synthetic_geo.geo_small()
        data = dataset_models.geo_model_data(dataset)
        flags = goldens_geo.geo_data_flags(dataset, data)
        national = data.n_times / (data.n_channels + data.n_base)
        pop = dataset["population"]
        most = national * pop.sum() ** 2 / (pop**2).sum()
        search, social, tv = flags["channels"]
        self.assertTrue(national < search["points_per_effect"] < social["points_per_effect"] < most)
        self.assertEqual((tv["local_share"], tv["points_per_effect"]), (0.0, national))
        self.assertEqual(flags["points_per_effect"], social["points_per_effect"])
        self.assertEqual([("no_geo_variation" in c["flags"]) for c in flags["channels"]], [False, False, True])
        self.assertEqual(reliability.label("high", ["no_geo_variation"]), "medium")

    def test_a_series_in_proportion_to_the_population_has_no_geo_variation(self):
        dataset = synthetic_geo.geo_small()
        pop = dataset["population"]
        dataset["media"][0] = np.outer(pop / pop.sum(), geo_post.national_series(dataset["media"][0]))
        flags = goldens_geo.geo_data_flags(dataset, dataset_models.geo_model_data(dataset))
        self.assertIn("no_geo_variation", flags["channels"][0]["flags"])

    def test_geos_that_cancel_out_in_the_country_clear_low_variation(self):
        dataset = synthetic_geo.geo_small()
        pop = dataset["population"]
        turns = np.where(np.arange(dataset["kpi"].shape[1]) % 2 == 0, 1.0, -1.0)
        for size, flat in [(0.5 * pop.min(), False), (0.0, True)]:
            dataset["media"][0] = pop[:, None] + size * np.outer([1.0, -1.0, 0.0, 0.0, 0.0], turns)
            flags = goldens_geo.geo_data_flags(dataset, dataset_models.geo_model_data(dataset))
            self.assertEqual("low_variation" in flags["channels"][0]["flags"], flat)


class OneGeo(unittest.TestCase):
    """A geo model of one geo is the national one: the same object through build_geo_data(), and
    the formulas of geo_post_reference evaluated at one geo."""

    def setUp(self):
        dataset = dataset_files.read_csv(synthetic.weekly_mixed())
        self.dataset = dataset
        self.national = dataset_models.model_data(dataset)
        per_geo = lambda x: np.asarray(x)[None, :]  # noqa: E731
        channels = range(self.national.n_channels)
        self.inputs = {
            "kpi": per_geo(dataset["kpi"]),
            "spend": [per_geo(dataset["spend"][:, c]) for c in channels],
            "base": dataset_models.geo_shared_design(dataset),
            "controls": [per_geo(v) for v in dataset["controls"].values()],
            "max_lag": dataset["config"]["max_lag"],
            "channels": dataset["specs"],
            "media": [per_geo(dataset["media"][:, c]) for c in channels],
            "frequency": [per_geo(dataset["frequency"][:, c]) if self.national.is_rf[c] else None for c in channels],
            "kpi_value": dataset["kpi_value"],
            "coef_sd": self.national.coef_sd,
            "group": None,
            "group_rho": 0.0,
        }
        rng = np.random.default_rng(15)
        self.draws = np.array([goldens_common.theta_near_start(rng, self.national) for _ in range(3)])

    def everything(self, data, draws) -> list:
        """Every result of the national exports, as a flat list of arrays."""
        d, h = self.dataset, 5
        controls = [np.asarray(v, dtype=np.float64) for v in d["controls"].values()]
        base, _ = post.future_base_design(data.n_times, d["config"], h, controls, [v[-h:] for v in controls])
        found = [
            post.results(draws, data, np.array([0.0, 0.7, 1.0, 2.0])),
            post.spans(draws, data, d["kpi"], d["spend"], [(0, 20), (30, 7)]),
            post.period_curves(draws, data, d["spend"], [3, 4, 60], (0.0, 1.0, 1.6)),
            post.period_trial(draws, data, d["spend"], [3, 4, 60], [0.5] * data.n_channels),
            post.reallocate(draws, data, steps=50),
            post.forecast(draws, data, base, d["media"][-h:], d["frequency"][-h:], 9),
            post.fitted(draws, data),
            post.pooled_roi(draws, data, [0, 1]),
        ]
        out = []

        def walk(value):
            if isinstance(value, dict):
                for v in value.values():
                    walk(v)
            elif isinstance(value, list):
                for v in value:
                    walk(v)
            else:
                out.append(np.asarray(value, dtype=np.float64))

        walk(found)
        return out

    def test_one_geo_gives_the_national_results_bit_for_bit(self):
        data = geo.build_geo_data(population=[3.7], **self.inputs)
        self.assertNotIsInstance(data, geo.GeoData)
        for got, want in zip(self.everything(data, self.draws), self.everything(self.national, self.draws), strict=True):
            np.testing.assert_array_equal(got, want)

    def test_the_formulas_reduce_to_the_national_ones_at_one_geo(self):
        i = self.inputs
        data = geo._geo(
            i["kpi"], [3.7], i["spend"], i["base"], i["controls"], i["max_lag"], i["channels"], i["media"], i["frequency"],
            i["kpi_value"], i["coef_sd"], None, 0.0, False, 0, [False] * len(i["controls"]), self.national.recorded,
        )
        c, kc = data.n_channels, data.n_controls
        rng = np.random.default_rng(16)
        hierarchy = np.concatenate([rng.normal(0.0, 0.5, c), rng.normal(0.0, 1.0, c), rng.normal(0.0, 0.5, kc), np.zeros(kc)])
        draws = np.array([np.concatenate([theta, hierarchy]) for theta in self.draws])
        for got, want in zip(self.everything(data, draws), self.everything(self.national, self.draws), strict=True):
            np.testing.assert_allclose(got, want, rtol=1e-9, atol=1e-6)


if __name__ == "__main__":
    unittest.main()
