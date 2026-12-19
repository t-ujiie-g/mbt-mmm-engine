"""Checks of diagnostics_reference.py."""

from __future__ import annotations

import unittest

import numpy as np

import diagnostics_reference as diagnostics
import num_reference as num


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
            self.assertAlmostEqual(num.norm_ppf(p), expected, delta=1.2e-9 * max(1.0, abs(expected)))

    def test_rhat_and_ess_match_arviz(self):
        try:
            import arviz as az
        except ImportError:
            self.skipTest("arviz is not installed")
        for chains in self.chains():
            self.assertAlmostEqual(diagnostics.rhat(chains), float(az.rhat(chains)), delta=1e-7)
            expected = float(az.ess(chains))
            self.assertAlmostEqual(diagnostics.ess_bulk(chains), expected, delta=1e-6 * expected)


if __name__ == "__main__":
    unittest.main()
