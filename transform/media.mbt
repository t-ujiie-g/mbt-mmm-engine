///|
/// Geometric adstock with normalised weights (MODEL.md "Media transforms"),
/// written into `out`: `sum_s alpha^s x[t-s] / sum_s alpha^s` for `s = 0..max_lag`.
/// Spend before the first period is zero.
pub fn adstock(
  x : FixedArray[Double],
  alpha : Double,
  max_lag : Int32,
  out : FixedArray[Double],
) -> Unit {
  let mut den = 0.0
  let mut weight = 1.0
  for _ in 0..<=max_lag {
    den += weight
    weight *= alpha
  }
  for t in 0..<x.length() {
    let mut num = 0.0
    let mut weight = 1.0
    for lag in 0..<=max_lag {
      if lag > t {
        break
      }
      num += weight * x[t - lag]
      weight *= alpha
    }
    out[t] = num / den
  }
}

///|
/// `adstock` into `out` and its derivative with respect to `alpha` into
/// `out_dalpha`, in one pass: the log density needs both.
pub fn adstock_with_dalpha(
  x : FixedArray[Double],
  alpha : Double,
  max_lag : Int32,
  out : FixedArray[Double],
  out_dalpha : FixedArray[Double],
) -> Unit {
  let mut den = 0.0
  let mut dden = 0.0
  let mut weight = 1.0
  let mut dweight = 0.0
  for lag in 0..<=max_lag {
    den += weight
    dden += dweight
    dweight = (lag + 1).to_double() * weight
    weight *= alpha
  }
  for t in 0..<x.length() {
    let mut num = 0.0
    let mut dnum = 0.0
    let mut weight = 1.0
    let mut dweight = 0.0
    for lag in 0..<=max_lag {
      if lag > t {
        break
      }
      num += weight * x[t - lag]
      dnum += dweight * x[t - lag]
      dweight = (lag + 1).to_double() * weight
      weight *= alpha
    }
    out[t] = num / den
    out_dalpha[t] = (dnum * den - num * dden) / (den * den)
  }
}

///|
/// Hill saturation with slope 1, written into `out`: `a / (a + ec)`.
pub fn hill(
  a : FixedArray[Double],
  ec : Double,
  out : FixedArray[Double],
) -> Unit {
  for t in 0..<a.length() {
    out[t] = a[t] / (a[t] + ec)
  }
}

///|
/// `log f` for each frequency, 0 where there is none. The log density reads
/// it at every call, so a model computes it once.
pub fn log_frequency(frequency : FixedArray[Double]) -> FixedArray[Double] {
  FixedArray::makei(frequency.length(), t => {
    if frequency[t] > 0.0 {
      @num.log(frequency[t])
    } else {
      0.0
    }
  })
}

///|
/// Hill saturation of a frequency with a slope (MODEL.md "Media transforms"),
/// written into `out`: `f^slope / (f^slope + ec^slope)`, computed as
/// `1 / (1 + exp(slope * (log ec - log f)))`, and 0 where the frequency is 0.
/// `log_frequency` is `log_frequency(frequency)`.
pub fn frequency_hill(
  frequency : FixedArray[Double],
  log_frequency : FixedArray[Double],
  ec : Double,
  slope : Double,
  out : FixedArray[Double],
) -> Unit {
  let log_ec = @num.log(ec)
  for t in 0..<frequency.length() {
    out[t] = if frequency[t] > 0.0 {
      1.0 / (1.0 + @num.exp(slope * (log_ec - log_frequency[t])))
    } else {
      0.0
    }
  }
}
