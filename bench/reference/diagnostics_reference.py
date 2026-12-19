"""Reference of the package `diagnostics` (MODEL.md "Diagnostics"): rank-normalised split R-hat
and bulk effective sample size of Vehtari, Gelman, Simpson, Carpenter and Buerkner (2021), computed
the way Stan and ArviZ compute them. Inputs are chains x draws."""

from __future__ import annotations

import math

import numpy as np

from num_reference import norm_ppf


def _split(chains: np.ndarray) -> np.ndarray:
    """Each chain cut into its first and last half (the middle draw of an odd count is dropped)."""
    half = chains.shape[1] // 2
    return np.concatenate([chains[:, :half], chains[:, chains.shape[1] - half :]], axis=0)


def _rank_normalize(chains: np.ndarray) -> np.ndarray:
    """Replaces every draw by the normal score of its rank over all chains; ties share a rank."""
    flat = chains.reshape(-1)
    order = np.argsort(flat, kind="stable")
    ranks = np.empty(flat.size)
    i = 0
    while i < flat.size:
        j = i
        while j + 1 < flat.size and flat[order[j + 1]] == flat[order[i]]:
            j += 1
        ranks[order[i : j + 1]] = 0.5 * (i + j) + 1.0
        i = j + 1
    z = np.array([norm_ppf((r - 0.375) / (flat.size + 0.25)) for r in ranks])
    return z.reshape(chains.shape)


def _rhat_plain(chains: np.ndarray) -> float:
    n = chains.shape[1]
    within = float(chains.var(axis=1, ddof=1).mean())
    between = n * float(chains.mean(axis=1).var(ddof=1))
    return math.sqrt(((n - 1.0) / n * within + between / n) / within)


def rhat(chains: np.ndarray) -> float:
    """Rank-normalised split R-hat: the larger of the bulk and the folded (tail) value."""
    split = _split(np.asarray(chains, dtype=np.float64))
    folded = np.abs(split - np.median(split))
    return max(_rhat_plain(_rank_normalize(split)), _rhat_plain(_rank_normalize(folded)))


def _autocovariance(x: np.ndarray) -> np.ndarray:
    """Biased autocovariance of one chain at lags 0..n-1 (sums divided by n)."""
    n = x.size
    d = x - x.mean()
    return np.array([float(d[: n - lag] @ d[lag:]) / n for lag in range(n)])


def _ess(chains: np.ndarray) -> float:
    m, n = chains.shape
    acov = np.array([_autocovariance(chain) for chain in chains]).mean(axis=0)
    mean_var = acov[0] * n / (n - 1.0)
    var_plus = acov[0]
    if m > 1:
        var_plus += float(chains.mean(axis=1).var(ddof=1))
    rho = np.zeros(n)
    rho_even = 1.0
    rho[0] = rho_even
    rho_odd = 1.0 - (mean_var - acov[1]) / var_plus
    rho[1] = rho_odd
    t = 1
    while t < n - 3 and rho_even + rho_odd > 0.0:
        rho_even = 1.0 - (mean_var - acov[t + 1]) / var_plus
        rho_odd = 1.0 - (mean_var - acov[t + 2]) / var_plus
        if rho_even + rho_odd >= 0.0:
            rho[t + 1] = rho_even
            rho[t + 2] = rho_odd
        t += 2
    max_t = t - 2
    if rho_even > 0.0:
        rho[max_t + 1] = rho_even
    t = 1
    while t <= max_t - 2:
        if rho[t + 1] + rho[t + 2] > rho[t - 1] + rho[t]:
            rho[t + 1] = 0.5 * (rho[t - 1] + rho[t])
            rho[t + 2] = rho[t + 1]
        t += 2
    total = m * n
    tau = -1.0 + 2.0 * float(rho[: max_t + 1].sum()) + float(rho[max_t + 1 : max_t + 2].sum())
    return total / max(tau, 1.0 / math.log10(total))


def ess_bulk(chains: np.ndarray) -> float:
    """Bulk effective sample size: the ESS of the rank-normalised split chains."""
    return _ess(_rank_normalize(_split(np.asarray(chains, dtype=np.float64))))
