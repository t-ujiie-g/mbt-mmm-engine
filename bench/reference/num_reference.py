"""Reference of the package `num`: special functions, sums in the engine's order and random numbers
(MODEL.md "Random numbers": xoshiro256++ 1.0 and its jump by David Blackman and Sebastiano Vigna,
public domain, https://prng.di.unimi.it/, seeded by splitmix64 as they recommend)."""

from __future__ import annotations

import math

import numpy as np


def sigmoid(v: np.ndarray) -> np.ndarray:
    return 1.0 / (1.0 + np.exp(-v))


def norm_cdf(z: float) -> float:
    return 0.5 * (1.0 + math.erf(z / math.sqrt(2.0)))


def is_constant(x) -> bool:
    """Whether every value is the first one. The mean of 19.99 repeated is not always 19.99, so a
    spread around the mean does not tell."""
    x = np.asarray(x, dtype=np.float64)
    return bool(np.all(x == x.flat[0])) if x.size > 0 else True


# trigamma(x) is shifted up to this argument by the recurrence before its asymptotic series is
# used: the first term left out of the series is then below 1e-15 of the value.
TRIGAMMA_SHIFT = 20.0


def trigamma(x: float) -> float:
    """The derivative of the digamma function, for x > 0, by the recurrence and series of MODEL.md
    "Reliability labels" (`prior_variance`); not a number for any other x."""
    if not x > 0.0:
        return math.nan
    total = 0.0
    while x < TRIGAMMA_SHIFT:
        total += 1.0 / (x * x)
        x += 1.0
    inv = 1.0 / x
    inv2 = inv * inv
    series = inv * (1.0 + inv * (0.5 + inv * (1.0 / 6.0 + inv2 * (-1.0 / 30.0 + inv2 * (1.0 / 42.0 - inv2 / 30.0)))))
    return total + series


def log_beta(a: float, b: float) -> float:
    return math.lgamma(a) + math.lgamma(b) - math.lgamma(a + b)


_PPF_A = (-3.969683028665376e01, 2.209460984245205e02, -2.759285104469687e02,
          1.383577518672690e02, -3.066479806614716e01, 2.506628277459239e00)
_PPF_B = (-5.447609879822406e01, 1.615858368580409e02, -1.556989798598866e02,
          6.680131188771972e01, -1.328068155288572e01, 1.0)
_PPF_C = (-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e00,
          -2.549732539343734e00, 4.374664141464968e00, 2.938163982698783e00)
_PPF_D = (7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e00, 3.754408661907416e00, 1.0)
_PPF_LOW = 0.02425


def _horner(coef: tuple, x: float) -> float:
    acc = 0.0
    for c in coef:
        acc = acc * x + c
    return acc


def norm_ppf(p: float) -> float:
    """Inverse of the standard normal CDF by P. J. Acklam's rational approximation: its relative
    error, below 1.2e-9, is ample for the rank normalisation it serves."""
    if p < _PPF_LOW:
        q = math.sqrt(-2.0 * math.log(p))
        return _horner(_PPF_C, q) / _horner(_PPF_D, q)
    if p > 1.0 - _PPF_LOW:
        q = math.sqrt(-2.0 * math.log(1.0 - p))
        return -_horner(_PPF_C, q) / _horner(_PPF_D, q)
    q = p - 0.5
    r = q * q
    return _horner(_PPF_A, r) * q / _horner(_PPF_B, r)


def sum_from_first(values: list[float]) -> float:
    """The sum of `values` added one by one from the first, as the engine adds them."""
    total = 0.0
    for v in values:
        total += v
    return total


MASK64 = (1 << 64) - 1
XOSHIRO_JUMP = (0x180EC6D33CFD0ABA, 0xD5A61266F0C9392C, 0xA9582618E03FC9AA, 0x39ABDC4529B1661C)
TWO_PI = 6.283185307179586


def splitmix64(state: int) -> tuple[int, int]:
    """The next state and the output of splitmix64."""
    state = (state + 0x9E3779B97F4A7C15) & MASK64
    z = state
    z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
    z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK64
    return state, z ^ (z >> 31)


def _rotl(x: int, k: int) -> int:
    return ((x << k) | (x >> (64 - k))) & MASK64


class Rng:
    """The stream of chain `chain` for `seed`: xoshiro256++ seeded by splitmix64, jumped `chain` times."""

    def __init__(self, seed: int, chain: int = 0):
        state = seed & MASK64
        self.s = [0, 0, 0, 0]
        for i in range(4):
            state, self.s[i] = splitmix64(state)
        self.spare: float | None = None
        for _ in range(chain):
            self.jump()

    def next_u64(self) -> int:
        s = self.s
        result = (_rotl((s[0] + s[3]) & MASK64, 23) + s[0]) & MASK64
        t = (s[1] << 17) & MASK64
        s[2] ^= s[0]
        s[3] ^= s[1]
        s[1] ^= s[2]
        s[0] ^= s[3]
        s[2] ^= t
        s[3] = _rotl(s[3], 45)
        return result

    def jump(self) -> None:
        """Advances by 2^128 outputs."""
        acc = [0, 0, 0, 0]
        for word in XOSHIRO_JUMP:
            for bit in range(64):
                if (word >> bit) & 1:
                    for i in range(4):
                        acc[i] ^= self.s[i]
                self.next_u64()
        self.s = acc

    def uniform(self) -> float:
        """In [0, 1): the top 53 bits of one output."""
        return (self.next_u64() >> 11) * 2.0**-53

    def normal(self) -> float:
        """Standard normal by Box-Muller: two outputs give two values, returned one after the other."""
        if self.spare is not None:
            value, self.spare = self.spare, None
            return value
        u1 = ((self.next_u64() >> 11) + 1) * 2.0**-53
        u2 = (self.next_u64() >> 11) * 2.0**-53
        r = math.sqrt(-2.0 * math.log(u1))
        angle = TWO_PI * u2
        self.spare = r * math.sin(angle)
        return r * math.cos(angle)
