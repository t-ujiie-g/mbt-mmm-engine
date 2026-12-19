///|
let ppf_a : FixedArray[Double] = [
  -3.969683028665376e01, 2.209460984245205e02, -2.759285104469687e02, 1.383577518672690e02,
  -3.066479806614716e01, 2.506628277459239e00,
]

///|
let ppf_b : FixedArray[Double] = [
  -5.447609879822406e01, 1.615858368580409e02, -1.556989798598866e02, 6.680131188771972e01,
  -1.328068155288572e01, 1.0,
]

///|
let ppf_c : FixedArray[Double] = [
  -7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e00, -2.549732539343734e00,
  4.374664141464968e00, 2.938163982698783e00,
]

///|
let ppf_d : FixedArray[Double] = [
  7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e00, 3.754408661907416e00,
  1.0,
]

///|
let ppf_low : Double = 0.02425

///|
fn horner(coef : FixedArray[Double], x : Double) -> Double {
  let mut acc = 0.0
  for c in coef {
    acc = acc * x + c
  }
  acc
}

///|
/// The inverse of the standard normal distribution function at `p`, for
/// `0 < p < 1`, by P. J. Acklam's rational approximation: relative error below
/// 1.2e-9 (MODEL.md "Diagnostics").
pub fn norm_ppf(p : Double) -> Double {
  if p < ppf_low {
    let q = (-2.0 * log(p)).sqrt()
    return horner(ppf_c, q) / horner(ppf_d, q)
  }
  if p > 1.0 - ppf_low {
    let q = (-2.0 * log(1.0 - p)).sqrt()
    return -horner(ppf_c, q) / horner(ppf_d, q)
  }
  let q = p - 0.5
  let r = q * q
  horner(ppf_a, r) * q / horner(ppf_b, r)
}
