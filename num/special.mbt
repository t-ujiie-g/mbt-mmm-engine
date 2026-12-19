///|
const SQRT_2 : Double = 1.4142135623730951

///|
const SQRT_PI : Double = 1.7724538509055159

///|
/// Below this the tail `1 - erf(x)` is taken from the series, where it still
/// has 14 digits; from it on, from the continued fraction.
const ERF_SERIES_BELOW : Double = 1.5

///|
/// The depth of the continued fraction of `erfc`: enough for full precision
/// from `ERF_SERIES_BELOW` on.
const ERFC_FRACTION_DEPTH : Int32 = 120

///|
/// The coefficients of the Lanczos approximation of the gamma function with
/// `g = 7` and 9 terms.
let lanczos : FixedArray[Double] = [
  0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313,
  -176.61502916214059, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6,
  1.5056327351493116e-7,
]

///|
/// `log(sqrt(2 pi))`, the normalising constant of the standard normal density.
pub const LOG_SQRT_2PI : Double = 0.9189385332046727

///|
/// `trigamma(x)` is shifted up to this argument by the recurrence before its
/// asymptotic series is used: the first term left out of the series is then
/// below 1e-15 of the value.
const TRIGAMMA_SHIFT : Double = 20.0

///|
/// `erf(x)` for `0 <= x < ERF_SERIES_BELOW` by the series
/// `2 / sqrt(pi) * exp(-x^2) * sum_n 2^n x^(2n+1) / (1 * 3 * ... * (2n+1))`,
/// whose terms are all positive, so nothing cancels.
fn erf_series(x : Double) -> Double {
  let mut term = x
  let mut total = x
  let mut n = 0
  while term > total * 1.0e-17 {
    n += 1
    term = term * 2.0 * x * x / (2 * n + 1).to_double()
    total += term
  }
  2.0 / SQRT_PI * exp(-x * x) * total
}

///|
/// `erfc(x)` for `x >= ERF_SERIES_BELOW` by its continued fraction
/// `exp(-x^2) / sqrt(pi) / (x + (1/2) / (x + 1 / (x + (3/2) / (x + ...))))`,
/// evaluated from a fixed depth upwards.
fn erfc_fraction(x : Double) -> Double {
  let mut tail = x
  for k = ERFC_FRACTION_DEPTH; k >= 1; k = k - 1 {
    tail = x + 0.5 * k.to_double() / tail
  }
  exp(-x * x) / SQRT_PI / tail
}

///|
/// The standard normal distribution function at `z`. Small tails keep their
/// relative precision: `norm_cdf(-8)` is 6.2e-16, not 0.
pub fn norm_cdf(z : Double) -> Double {
  let x = z.abs() / SQRT_2
  let tail = if x < ERF_SERIES_BELOW {
    0.5 * (1.0 - erf_series(x))
  } else {
    0.5 * erfc_fraction(x)
  }
  if z < 0.0 {
    tail
  } else {
    1.0 - tail
  }
}

///|
/// The logarithm of the gamma function for `x > 0`, by the Lanczos
/// approximation. It is exactly 0 at 1 and at 2, so that the normalising
/// constant of a Beta(1, 1) prior is exactly 0. NaN for `x <= 0`.
fn log_gamma(x : Double) -> Double {
  if !(x > 0.0) {
    return @double.not_a_number
  }
  if x == 1.0 || x == 2.0 {
    return 0.0
  }
  if x < 0.5 {
    return log_gamma(x + 1.0) - log(x)
  }
  let y = x - 1.0
  let mut series = lanczos[0]
  for i in 1..<lanczos.length() {
    series += lanczos[i] / (y + i.to_double())
  }
  let t = y + 7.5
  LOG_SQRT_2PI + (y + 0.5) * log(t) - t + log(series)
}

///|
/// The logarithm of the beta function, `log_gamma(a) + log_gamma(b) -
/// log_gamma(a + b)`: the normalising constant of a Beta(a, b) density.
pub fn log_beta(a : Double, b : Double) -> Double {
  log_gamma(a) + log_gamma(b) - log_gamma(a + b)
}

///|
/// The derivative of the digamma function, for `x > 0`: the variance of
/// `log(G)` for `G ~ Gamma(x)`, so that `trigamma(a) + trigamma(b)` is the
/// variance of `logit(p)` for `p ~ Beta(a, b)` (MODEL.md "Reliability
/// labels"). `trigamma(x) = trigamma(x + 1) + 1 / x^2` up to `TRIGAMMA_SHIFT`,
/// then `1/x + 1/(2x^2) + 1/(6x^3) - 1/(30x^5) + 1/(42x^7) - 1/(30x^9)`.
pub fn trigamma(x : Double) -> Double {
  let mut x = x
  let mut total = 0.0
  while x < TRIGAMMA_SHIFT {
    total += 1.0 / (x * x)
    x += 1.0
  }
  let inv = 1.0 / x
  let inv2 = inv * inv
  let series = inv *
    (
      1.0 +
      inv *
      (
        0.5 +
        inv *
        (1.0 / 6.0 + inv2 * (-1.0 / 30.0 + inv2 * (1.0 / 42.0 - inv2 / 30.0)))
      )
    )
  total + series
}
