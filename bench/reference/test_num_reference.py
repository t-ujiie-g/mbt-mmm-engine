"""Checks of num_reference.py."""

from __future__ import annotations

import math
import unittest

import numpy as np

import num_reference as num


class Random(unittest.TestCase):
    def test_splitmix64_gives_its_published_outputs(self):
        state, got = 0, []
        for _ in range(3):
            state, out = num.splitmix64(state)
            got.append(out)
        self.assertEqual(got, [0xE220A8397B1DCDAF, 0x6E789E6AA1B965F4, 0x06C45D188009454F])

    def test_jump_is_2_to_the_128_steps(self):
        # The state changes linearly over GF(2): row i of `step` is the image of the state with only
        # bit i set, as a 256-bit integer. Squaring it 128 times gives 2^128 steps.
        def pack(s):
            return s[0] | (s[1] << 64) | (s[2] << 128) | (s[3] << 192)

        def unit(i):
            rng = num.Rng(0)
            rng.s = [(1 << i >> (64 * w)) & num.MASK64 for w in range(4)]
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
        first = [num.Rng(7, k).next_u64() for k in range(4)]
        self.assertEqual(len(set(first)), 4)
        jumped = num.Rng(7)
        jumped.jump()
        jumped.jump()
        self.assertEqual(jumped.next_u64(), first[2])
        self.assertEqual(num.Rng(7 + 2**64).next_u64(), first[0])

    def test_uniform_is_in_the_unit_interval_and_flat(self):
        rng = num.Rng(3)
        draws = np.array([rng.uniform() for _ in range(20000)])
        self.assertTrue(np.all((draws >= 0.0) & (draws < 1.0)))
        # mean 1/2 with sd 0.0020, variance 1/12 with sd 0.00053: five sd each
        self.assertAlmostEqual(draws.mean(), 0.5, delta=0.0102)
        self.assertAlmostEqual(draws.var(), 1.0 / 12.0, delta=0.0027)

    def test_normal_has_the_moments_of_a_standard_normal(self):
        rng = num.Rng(3, 1)
        draws = np.array([rng.normal() for _ in range(20001)])
        # five sd each: mean 0.0071, variance 0.010, third moment 0.0274, fourth 0.0693
        self.assertAlmostEqual(draws.mean(), 0.0, delta=0.036)
        self.assertAlmostEqual(draws.var(), 1.0, delta=0.05)
        self.assertAlmostEqual((draws**3).mean(), 0.0, delta=0.137)
        self.assertAlmostEqual((draws**4).mean(), 3.0, delta=0.347)
        pairs = np.corrcoef(draws[:-1:2], draws[1::2])[0, 1]
        self.assertAlmostEqual(pairs, 0.0, delta=0.05)

    def test_is_constant_compares_the_values(self):
        self.assertTrue(num.is_constant(np.full(104, 19.99)))
        self.assertTrue(num.is_constant([]))
        self.assertFalse(num.is_constant([1.0, 1.0, 2.0]))

    def test_trigamma_is_not_a_number_below_0(self):
        for x in (0.0, -1.5, -math.inf, math.nan):
            self.assertTrue(math.isnan(num.trigamma(x)))

    def test_normal_uses_two_outputs_for_two_values(self):
        a, b = num.Rng(5), num.Rng(5)
        a.normal()
        a.normal()
        b.next_u64()
        b.next_u64()
        self.assertEqual(a.next_u64(), b.next_u64())


if __name__ == "__main__":
    unittest.main()
