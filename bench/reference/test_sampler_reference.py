"""Checks of sampler_reference.py."""

from __future__ import annotations

import math
import unittest

import numpy as np

import diagnostics_reference as diagnostics
import model_reference as model
import num_reference as num
import sampler_reference as sampler
import synthetic
from reference_testing import plain_model_data


class Sampler(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = plain_model_data(synthetic.weekly_short())
        cls.mode = model.quick_estimate(cls.data)["theta"]
        cls.out, cls.chain = sampler.sample_chain(cls.data, cls.mode, 11, 0, warmup=100, draws=30)

    def test_logaddexp(self):
        for a, b in [(0.0, 0.0), (-3.0, 2.5), (2.5, -3.0), (-700.0, -701.0)]:
            self.assertAlmostEqual(sampler.logaddexp(a, b), max(a, b) + math.log1p(math.exp(-abs(a - b))), delta=1e-15)
        self.assertEqual(sampler.logaddexp(1.5, -math.inf), 1.5)
        self.assertEqual(sampler.logaddexp(-math.inf, 1.5), 1.5)
        self.assertEqual(sampler.logaddexp(-math.inf, -math.inf), -math.inf)
        self.assertEqual(sampler.logaddexp(0.0, 2000.0), 2000.0)
        self.assertTrue(math.isnan(sampler.logaddexp(math.nan, 0.0)))

    def test_dual_average_follows_its_recurrence(self):
        dual = sampler.DualAverage(0.1)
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
        dual = sampler.DualAverage(1.0)
        for _ in range(50):
            dual.advance(1.0, 0.8)
        self.assertEqual(dual.log_step, math.log(sampler.STEP_MAX))

    def test_running_variance_adds_squares_around_the_previous_mean(self):
        v = sampler.RunningVariance(2)
        v.add(np.array([1.0, 10.0]))
        np.testing.assert_array_equal(v.squares, [0.0, 0.0])
        v.add(np.array([3.0, 10.0]))
        v.add(np.array([8.0, 13.0]))
        np.testing.assert_allclose(v.mean, [4.0, 11.0], rtol=1e-15)
        np.testing.assert_allclose(v.squares, [4.0 + 36.0, 9.0], rtol=1e-15)
        self.assertEqual(v.count, 3)

    def test_leapfrog_is_reversible_and_nearly_keeps_the_energy(self):
        chain = sampler.Chain(self.data, num.Rng(1), self.mode + 0.1, warmup=0)
        start = chain.momentum()
        there, error = chain.leapfrog(start, 1, 1e-3, start.energy)
        back, _ = chain.leapfrog(there, -1, 1e-3, start.energy)
        self.assertLess(abs(error), 1e-4)
        self.assertEqual((there.index, back.index), (1, 0))
        np.testing.assert_allclose(back.x, start.x, rtol=0, atol=1e-13)
        np.testing.assert_allclose(back.velocity, start.velocity, rtol=0, atol=1e-12)

    def test_a_step_into_nan_or_far_up_in_energy_diverges(self):
        self.assertTrue(sampler.Chain.diverged(math.nan))
        self.assertTrue(sampler.Chain.diverged(math.inf))
        self.assertTrue(sampler.Chain.diverged(1000.5))
        self.assertFalse(sampler.Chain.diverged(1000.0))
        self.assertFalse(sampler.Chain.diverged(-5000.0))
        chain = sampler.Chain(self.data, num.Rng(1), self.mode, warmup=0)
        start = chain.momentum()
        with np.errstate(over="ignore", invalid="ignore"):
            _, error = chain.leapfrog(start, 1, 1e6, start.energy)
        self.assertTrue(chain.diverged(error))

    def test_the_start_scale_is_one_over_the_root_of_the_gradient(self):
        start = self.mode + 0.5
        chain = sampler.Chain(self.data, num.Rng(1), start, warmup=10)
        _, grad = model.logp_and_grad(start, self.data)
        np.testing.assert_allclose(chain.scale, 1.0 / np.sqrt(np.abs(grad)), rtol=1e-15)
        unit = sampler.Chain(self.data, num.Rng(1), start, warmup=10, initial_scale="unit")
        np.testing.assert_array_equal(unit.scale, np.ones(len(start)))

    def test_the_scale_comes_from_the_draws_or_from_draws_and_gradients(self):
        for scale_from, expected in (("draws", [math.sqrt(40.0 / 3.0), 1.0]), ("draws_and_gradients", [math.sqrt(math.sqrt(40.0 / 10.0)), 1.0])):
            chain = sampler.Chain(self.data, num.Rng(1), self.mode, warmup=10, scale_from=scale_from)
            chain.n = 2
            chain.scale = np.ones(2)
            chain.draws, chain.grads = sampler.RunningVariance(2), sampler.RunningVariance(2)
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
                rng = num.Rng(5, k)
                chain = sampler.Chain(None, rng, sampler.chain_start(mu, rng), warmup=300, target_accept=0.8, density=density, scale_from=scale_from)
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
                self.assertLess(diagnostics.rhat(theta[:, :, i]), 1.01)
                self.assertGreater(diagnostics.ess_bulk(theta[:, :, i]), 1000.0)

    def test_is_turning_looks_along_the_scaled_span_in_trajectory_order(self):
        chain = sampler.Chain(self.data, num.Rng(1), self.mode, warmup=0)
        n = len(self.mode)
        chain.scale = np.full(n, 2.0)

        def state(x0, v0, index):
            x, v = np.zeros(n), np.zeros(n)
            x[0], v[0] = x0, v0
            return sampler.State(x, x, v, 0.0, 0.0, index)

        self.assertFalse(chain.is_turning(state(0.0, 1.0, 0), state(3.0, 1.0, 5)))
        self.assertTrue(chain.is_turning(state(0.0, 1.0, 0), state(3.0, -1.0, 5)))
        self.assertTrue(chain.is_turning(state(0.0, -1.0, 0), state(3.0, 1.0, 5)))
        self.assertFalse(chain.is_turning(state(3.0, 1.0, 5), state(0.0, 1.0, 0)))
        self.assertFalse(chain.is_turning(state(0.0, 1.0, -5), state(-3.0, 1.0, -9)))

    def test_every_transition_is_a_valid_tree(self):
        for o in self.out:
            self.assertTrue(np.all(np.isfinite(o["theta"])))
            self.assertLessEqual(o["depth"], sampler.SAMPLER_MAX_DEPTH)
            self.assertLessEqual(abs(o["index"]), 2 ** o["depth"] - 1)
            self.assertGreaterEqual(o["n_steps"], 2 ** o["depth"] - 1)
            self.assertLess(o["n_steps"], 2 ** (o["depth"] + 1))
            self.assertTrue(0.0 <= o["accept"] <= 1.0)
            self.assertTrue(0.0 <= o["accept_sym"] <= 1.0)
            self.assertEqual(o["logp"], model.logp_and_grad(o["theta"], self.data)[0])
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
        self.assertTrue(all(b - a >= sampler.WINDOW_EARLY for a, b in zip(early, early[1:])))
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
        again, _ = sampler.sample_chain(self.data, self.mode, 11, 0, warmup=100, draws=30)
        for a, b in zip(self.out, again):
            np.testing.assert_array_equal(a["theta"], b["theta"])
        other, _ = sampler.sample_chain(self.data, self.mode, 11, 1, warmup=20, draws=0)
        self.assertFalse(np.array_equal(other[0]["theta"], self.out[0]["theta"]))

    def test_chain_start_moves_every_coordinate_by_less_than_the_jitter(self):
        start = sampler.chain_start(self.mode, num.Rng(11, 2))
        self.assertTrue(np.all(np.abs(start - self.mode) <= sampler.SAMPLER_START_JITTER))
        self.assertEqual(len(set(np.round(start - self.mode, 12))), len(self.mode))

    def test_without_jitter_the_step_size_after_warmup_is_the_adapted_one(self):
        out, chain = sampler.sample_chain(self.data, self.mode, 11, 0, warmup=40, draws=5, step_jitter=0.0)
        adapted = math.exp(chain.dual.log_step_adapted)
        self.assertEqual([o["step"] for o in out[40:]], [adapted] * 5)


if __name__ == "__main__":
    unittest.main()
