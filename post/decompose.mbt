///|
/// The baseline and each channel's contribution in each period, in KPI units
/// (MODEL.md "Results"). Baseline plus contributions is the fitted KPI.
pub struct Decomposition {
  baseline : FixedArray[Double]
  contributions : Array[FixedArray[Double]]
}

///|
/// The total contribution of channel `channel` over the data, in KPI units:
/// its effect times its effect scale.
pub fn Draw::channel_total(self : Draw, channel : Int32) -> Double {
  self.effect[channel] * self.source.scales.effect_scale[channel]
}

///|
/// The shape of channel `channel` for the variable `x` and, for reach and frequency, the frequency
/// `f` and `log f` of each of its series, into `out`: the weighted sum over the series of
/// `hill(adstock(x))` or `adstock(x * hill(f))` (MODEL.md "Media transforms", "Results of a geo
/// model") in the last `out.length()` periods of `x`.
fn Draw::shape_of(
  self : Draw,
  channel : Int32,
  x : Array[FixedArray[Double]],
  f : Array[FixedArray[Double]],
  log_f : Array[FixedArray[Double]],
  out : FixedArray[Double],
) -> Unit {
  let alpha = self.alpha[channel]
  let ec = self.ec[channel]
  let max_lag = self.source.scales.max_lag
  let n = out.length()
  let a = FixedArray::make(n, 0.0)
  let h = FixedArray::make(n, 0.0)
  let reached = FixedArray::make(x[0].length(), 0.0)
  out.fill(0.0)
  for p, weight in self.weights[channel] {
    if self.source.scales.is_rf[channel] {
      @transform.frequency_hill(
        f[p],
        log_f[p],
        ec,
        self.slope[channel],
        reached,
      )
      for s in 0..<reached.length() {
        reached[s] = x[p][s] * reached[s]
      }
      @transform.adstock(reached, alpha, max_lag, h)
    } else {
      @transform.adstock(x[p], alpha, max_lag, a)
      @transform.hill(a, ec, h)
    }
    for s in 0..<n {
      out[s] += weight * h[s]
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
  let source = self.source
  if source.scales.is_rf[channel] {
    self.shape_of(
      channel,
      x,
      source.frequency[channel],
      source.log_frequency[channel],
      out,
    )
  } else {
    self.shape_of(channel, x, [], [], out)
  }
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
  let { y_std, y_mean, .. } = self.source.scales
  let kc = controls.length()
  FixedArray::makei(n, s => {
    let mut common = 0.0
    for j, column in shared {
      common += column[s] * self.b[j]
    }
    let mut sum = 0.0
    for g, pop in self.source.population {
      let mut fit = common + self.tau[g]
      for k, control in controls {
        fit += control[g][s] * self.gamma[g * kc + k]
      }
      sum += (fit * y_std + y_mean) * pop
    }
    sum
  })
}

///|
/// The decomposition of the draw: `baseline` and
/// `contribution[t, c] = total[c] h[t, c] / sum_t h[t, c]`.
pub fn Draw::decompose(self : Draw) -> Decomposition {
  let source = self.source
  let t = source.n_times
  let contributions = Array::makei(source.n_channels(), channel => {
    let h = FixedArray::make(t, 0.0)
    self.channel_shape(channel, h)
    let total = @num.sum(h)
    let gain = self.channel_total(channel)
    for s in 0..<t {
      h[s] = gain * h[s] / total
    }
    h
  })
  { baseline: self.baseline(source.shared, source.controls, t), contributions, }
}

///|
/// The adstocked variable of each series of a media channel in the periods of the KPI.
fn Draw::adstocked(self : Draw, channel : Int32) -> Array[FixedArray[Double]] {
  self.source.media[channel].map(x => {
    let a = FixedArray::make(self.source.n_times, 0.0)
    @transform.adstock(x, self.alpha[channel], self.source.scales.max_lag, a)
    a
  })
}

///|
/// `sum_t hill(m a[t], ec)` of each series `a` of a media channel, summed with
/// their weights.
fn Draw::saturated(
  self : Draw,
  channel : Int32,
  a : Array[FixedArray[Double]],
  m : Double,
) -> Double {
  let mut sum = 0.0
  for p, weight in self.weights[channel] {
    sum += weight * saturated_sum(a[p], m, self.ec[channel])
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
/// `sum_t hill(m a[t], ec)`, the saturated variable at multiplier `m`, summed
/// from the first period.
fn saturated_sum(a : FixedArray[Double], m : Double, ec : Double) -> Double {
  let mut sum = 0.0
  for x in a {
    let scaled = m * x
    sum += scaled / (scaled + ec)
  }
  sum
}

///|
/// The total contribution of a channel if its variable in every period (and geo), those before the
/// KPI included, were multiplied by each of `multipliers` (MODEL.md "Results"): `beta sum_t hill(m a[t], ec)` for a media
/// channel, the straight line `m total` for reach and frequency.
pub fn Draw::response_curve(
  self : Draw,
  channel : Int32,
  multipliers : FixedArray[Double],
) -> FixedArray[Double] {
  if self.source.scales.is_rf[channel] {
    let total = self.channel_total(channel)
    return FixedArray::makei(multipliers.length(), k => total * multipliers[k])
  }
  let a = self.adstocked(channel)
  let beta = self.beta(channel, a)
  FixedArray::makei(multipliers.length(), k => {
    beta * self.saturated(channel, a, multipliers[k])
  })
}

///|
/// The slope of the response curve at 1 times `v / S`, the KPI value of the last unit of spend
/// (MODEL.md "Results"): `beta sum_t a[t] ec / (a[t] + ec)^2` for a media channel, the total for
/// reach and frequency (its marginal ROI is its ROI). NaN for a channel without spend.
pub fn Draw::marginal_roi(self : Draw, channel : Int32) -> Double {
  let scales = self.source.scales
  let spend = scales.spend_total[channel]
  guard spend > 0.0 else { return @double.not_a_number }
  let slope = if scales.is_rf[channel] {
    self.channel_total(channel)
  } else {
    let series = self.adstocked(channel)
    let ec = self.ec[channel]
    let mut sum = 0.0
    for p, weight in self.weights[channel] {
      let mut part = 0.0
      for x in series[p] {
        let den = x + ec
        part += x * ec / (den * den)
      }
      sum += weight * part
    }
    self.beta(channel, series) * sum
  }
  slope * scales.kpi_value / spend
}
