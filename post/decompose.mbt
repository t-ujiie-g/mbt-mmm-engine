///|
/// The baseline and each channel's contribution in each period, in KPI units
/// (MODEL.md "Results"). Baseline plus contributions is the fitted KPI.
pub struct Decomposition {
  baseline : FixedArray[Double]
  contributions : Array[FixedArray[Double]]
}

///|
/// The expected KPI in each period: the baseline plus every contribution.
fn Decomposition::expected(self : Decomposition) -> FixedArray[Double] {
  sum_of([self.baseline, ..self.contributions])
}

///|
/// The sum of the `series`, value by value.
fn sum_of(series : Array[FixedArray[Double]]) -> FixedArray[Double] {
  let sum = FixedArray::make(series[0].length(), 0.0)
  for values in series {
    for s, x in values {
      sum[s] += x
    }
  }
  sum
}

///|
/// The total contribution of channel `channel` over the data, in KPI units:
/// its effect times its effect scale.
pub fn Draw::channel_total(self : Draw, channel : Int32) -> Double {
  self.total[channel]
}

///|
/// The sum over the periods of the data of `h`, the last ones counted for `tail`.
fn Draw::over_periods(self : Draw, h : FixedArray[Double]) -> Double {
  let n = self.source.n_times
  let whole = n - self.tail.length()
  let mut sum = 0.0
  for s in 0..<whole {
    sum += h[s]
  }
  for s in whole..<n {
    sum += self.tail[s - whole] * h[s]
  }
  sum
}

///|
/// The shape of channel `channel` into `out`, in the last `out.length()` periods of its series `x`:
/// the weighted sum over them of `hill(adstock(x))`, `adstock(x)` for a linear channel or, reading
/// `f` and `log_f`, `adstock(x * hill(f))` for reach and frequency (MODEL.md "Media transforms").
fn Draw::shape_of(
  self : Draw,
  channel : Int32,
  x : Array[FixedArray[Double]],
  f : Array[FixedArray[Double]],
  log_f : Array[FixedArray[Double]],
  out : FixedArray[Double],
) -> Unit {
  let h = FixedArray::make(out.length(), 0.0)
  let work = FixedArray::make(x[0].length(), 0.0)
  out.fill(0.0)
  for p, weight in self.weights[channel] {
    self.series_shape(channel, p, x, f, log_f, work, h)
    for s in 0..<h.length() {
      out[s] += weight * h[s]
    }
  }
}

///|
/// The shape of series `p` of channel `channel`, as `shape_of` weighs and sums them; `work` is as long
/// as the series.
fn Draw::series_shape(
  self : Draw,
  channel : Int32,
  p : Int32,
  x : Array[FixedArray[Double]],
  f : Array[FixedArray[Double]],
  log_f : Array[FixedArray[Double]],
  work : FixedArray[Double],
  out : FixedArray[Double],
) -> Unit {
  let { is_rf, is_linear, max_lag, .. } = self.source.spec
  let alpha = self.alpha[channel]
  let ec = self.ec[channel]
  if is_rf[channel] {
    @transform.frequency_hill(f[p], log_f[p], ec, self.slope[channel], work)
    for s in 0..<work.length() {
      work[s] = x[p][s] * work[s]
    }
    @transform.adstock(work, alpha, max_lag, out)
  } else {
    @transform.adstock(x[p], alpha, max_lag, out)
    if !is_linear[channel] {
      @transform.hill(out, ec, out)
    }
  }
}

///|
/// The shape of channel `channel` when the variable of its series is `x`, at
/// the data's frequency, written into `out`.
fn Draw::shape_with(
  self : Draw,
  channel : Int32,
  x : Array[FixedArray[Double]],
  out : FixedArray[Double],
) -> Unit {
  let { frequency, log_frequency, .. } = self.source
  self.shape_of(channel, x, frequency[channel], log_frequency[channel], out)
}

///|
/// The shape of channel `channel` over the data, written into `out`.
fn Draw::channel_shape(
  self : Draw,
  channel : Int32,
  out : FixedArray[Double],
) -> Unit {
  self.shape_with(channel, self.source.media[channel], out)
}

///|
/// The baseline of the country in `n` periods, in KPI units, for the columns `shared` by the geos
/// and `controls`, control by geo (MODEL.md "Results of a geo model"). A national model has every
/// column in `shared`, which makes it `(base b)[t] sd(y) + mean(y)`.
fn Draw::baseline(
  self : Draw,
  shared : Array[FixedArray[Double]],
  controls : Array[Array[FixedArray[Double]]],
  n : Int32,
) -> FixedArray[Double] {
  FixedArray::makei(n, s => {
    let common = self.common(shared, s)
    let mut sum = 0.0
    for g in 0..<self.people.length() {
      sum += self.geo_baseline(g, common, controls, s)
    }
    sum
  })
}

///|
/// What the columns `shared` by the geos give in period `s`.
fn Draw::common(
  self : Draw,
  shared : Array[FixedArray[Double]],
  s : Int32,
) -> Double {
  let mut common = 0.0
  for j, column in shared {
    common += column[s] * self.b[j]
  }
  common
}

///|
/// The baseline of geo `g` in period `s`, in KPI units, where the columns shared by the geos give
/// `common`.
fn Draw::geo_baseline(
  self : Draw,
  g : Int32,
  common : Double,
  controls : Array[Array[FixedArray[Double]]],
  s : Int32,
) -> Double {
  let { y_std, y_mean, .. } = self.source.spec
  let kc = controls.length()
  let mut fit = common + self.tau[g]
  for k, control in controls {
    fit += control[g][s] * self.gamma[g * kc + k]
  }
  (fit * y_std + y_mean) * self.people[g]
}

///|
/// The decomposition of the draw: `baseline` and
/// `contribution[t, c] = total[c] h[t, c] / sum_t h[t, c]`.
pub fn Draw::decompose(self : Draw) -> Decomposition {
  let source = self.source
  {
    baseline: self.baseline(source.shared, source.controls, source.n_times),
    contributions: Array::makei(source.n_channels(), i => self.contribution(i)),
  }
}

///|
/// The contribution of channel `channel` in each period.
fn Draw::contribution(self : Draw, channel : Int32) -> FixedArray[Double] {
  let h = FixedArray::make(self.source.n_times, 0.0)
  self.channel_shape(channel, h)
  let sum = self.over_periods(h)
  let total = self.channel_total(channel)
  h.map(x => total * x / sum)
}

///|
/// Each series of `variable`, a media channel's, adstocked in the periods of the KPI.
fn Draw::adstocked(
  self : Draw,
  channel : Int32,
  variable : Array[FixedArray[Double]],
) -> Array[FixedArray[Double]] {
  variable.map(x => {
    let a = FixedArray::make(self.source.n_times, 0.0)
    @transform.adstock(x, self.alpha[channel], self.source.spec.max_lag, a)
    a
  })
}

///|
/// `sum_t hill(m a[t], ec)` of each series `a` of a media channel, summed
/// with their weights.
fn Draw::saturated(
  self : Draw,
  channel : Int32,
  a : Array[FixedArray[Double]],
  m : Double,
) -> Double {
  let mut sum = 0.0
  for p, weight in self.weights[channel] {
    sum += weight * saturated_sum(a[p], m, self.ec[channel], self.tail)
  }
  sum
}

///|
/// `added_sum` of each series of a media channel, summed with their weights.
fn Draw::saturated_over(
  self : Draw,
  channel : Int32,
  a : Array[FixedArray[Double]],
  rest : Array[FixedArray[Double]],
  m : Double,
) -> Double {
  let mut sum = 0.0
  for p, weight in self.weights[channel] {
    sum += weight * added_sum(a[p], rest[p], m, self.ec[channel], self.tail)
  }
  sum
}

///|
/// `sum_t hill(m a[t] + rest[t], ec) - hill(rest[t], ec)`, summed as `saturated_sum`: what
/// multiplying `a` by `m` adds to `rest` (MODEL.md "Budget reallocation", "Over a set of periods").
fn added_sum(
  a : FixedArray[Double],
  rest : FixedArray[Double],
  m : Double,
  ec : Double,
  tail : FixedArray[Double],
) -> Double {
  let whole = a.length() - tail.length()
  let mut sum = 0.0
  for s, reached in a {
    if reached > 0.0 {
      let scaled = m * reached
      let still = rest[s] + ec
      let h = ec * scaled / ((scaled + still) * still)
      sum += if s < whole { h } else { tail[s - whole] * h }
    }
  }
  sum
}

///|
/// `beta = total / sum_t hill` of a media channel whose adstocked series are `a`, the factor that
/// turns its saturated series into KPI units.
fn Draw::beta(
  self : Draw,
  channel : Int32,
  a : Array[FixedArray[Double]],
) -> Double {
  self.channel_total(channel) / self.saturated(channel, a, 1.0)
}

///|
/// `sum_t hill(m a[t], ec)`, the saturated variable at multiplier `m`, summed from the first
/// period, the last ones counted for `tail`.
fn saturated_sum(
  a : FixedArray[Double],
  m : Double,
  ec : Double,
  tail : FixedArray[Double],
) -> Double {
  let n = a.length()
  let whole = n - tail.length()
  let mut sum = 0.0
  for s in 0..<whole {
    let scaled = m * a[s]
    sum += scaled / (scaled + ec)
  }
  for s in whole..<n {
    let scaled = m * a[s]
    sum += tail[s - whole] * (scaled / (scaled + ec))
  }
  sum
}

///|
/// The total contribution of a channel if its variable in every period (and geo), those before the
/// KPI included, were multiplied by each `m` of `multipliers` (MODEL.md "Results"):
/// `beta sum_t hill(m a[t], ec)`, or `m total` for a channel whose curve is a straight line.
pub fn Draw::response_curve(
  self : Draw,
  channel : Int32,
  multipliers : FixedArray[Double],
) -> FixedArray[Double] {
  if self.source.spec.is_straight(channel) {
    let total = self.channel_total(channel)
    return FixedArray::makei(multipliers.length(), k => total * multipliers[k])
  }
  let a = self.adstocked(channel, self.source.media[channel])
  let beta = self.beta(channel, a)
  FixedArray::makei(multipliers.length(), k => {
    beta * self.saturated(channel, a, multipliers[k])
  })
}

///|
/// `sum_t moving[t] ec / (a[t] + ec)^2`, the derivative of the saturated variable of the adstocked
/// `a` along `moving`, summed as `over_periods` does.
fn Draw::slope_sum(
  self : Draw,
  a : FixedArray[Double],
  moving : FixedArray[Double],
  ec : Double,
) -> Double {
  let n = a.length()
  let whole = n - self.tail.length()
  let mut sum = 0.0
  for s in 0..<n {
    let den = a[s] + ec
    let slope = moving[s] * ec / (den * den)
    sum += if s < whole { slope } else { self.tail[s - whole] * slope }
  }
  sum
}

///|
/// The slope of the response curve at 1 (MODEL.md "Results"): `beta sum_t a[t] ec / (a[t] + ec)^2`,
/// or the total when the curve is a straight line.
fn Draw::curve_slope(self : Draw, channel : Int32) -> Double {
  if self.source.spec.is_straight(channel) {
    return self.channel_total(channel)
  }
  let series = self.adstocked(channel, self.source.media[channel])
  let ec = self.ec[channel]
  let mut sum = 0.0
  for p, weight in self.weights[channel] {
    sum += weight * self.slope_sum(series[p], series[p], ec)
  }
  self.beta(channel, series) * sum
}
