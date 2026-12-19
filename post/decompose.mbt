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
pub fn channel_total(
  params : @model.Params,
  data : @model.ModelData,
  channel : Int32,
) -> Double {
  params.effect[channel] * data.effect_scale[channel]
}

///|
/// The shape of channel `channel` over time, before it is divided by its sum
/// (MODEL.md "Media transforms"), for its variable `x` and, for reach and
/// frequency, its frequency `f` and `log f`, written into `out`:
/// `hill(adstock(x))`, or `adstock(x * hill(f))` for reach and frequency.
fn shape_of(
  params : @model.Params,
  data : @model.ModelData,
  channel : Int32,
  x : FixedArray[Double],
  f : FixedArray[Double],
  log_f : FixedArray[Double],
  out : FixedArray[Double],
) -> Unit {
  let alpha = params.alpha[channel]
  let ec = params.ec[channel]
  let a = FixedArray::make(x.length(), 0.0)
  if data.is_rf[channel] {
    @transform.frequency_hill(f, log_f, ec, params.slope[channel], a)
    for s in 0..<x.length() {
      a[s] = x[s] * a[s]
    }
    @transform.adstock(a, alpha, data.max_lag, out)
  } else {
    @transform.adstock(x, alpha, data.max_lag, a)
    @transform.hill(a, ec, out)
  }
}

///|
/// The shape of channel `channel` over the data, written into `out`.
fn channel_shape(
  params : @model.Params,
  data : @model.ModelData,
  channel : Int32,
  out : FixedArray[Double],
) -> Unit {
  let (f, log_f) = if data.is_rf[channel] {
    (data.frequency[channel], data.log_frequency[channel])
  } else {
    ([], [])
  }
  shape_of(params, data, channel, data.media[channel], f, log_f, out)
}

///|
/// The decomposition at the parameters `params` of a model of `data`:
/// `baseline[t] = (base b)[t] sd(y) + mean(y)` and
/// `contribution[t, c] = total[c] h[t, c] / sum_t h[t, c]`.
pub fn decompose(
  params : @model.Params,
  data : @model.ModelData,
) -> Decomposition {
  let t = data.n_times()
  let baseline = FixedArray::make(t, 0.0)
  for s in 0..<t {
    let mut fit = 0.0
    for j, column in data.base {
      fit += column[s] * params.b[j]
    }
    baseline[s] = fit * data.y_std + data.y_mean
  }
  let contributions = Array::makei(data.n_channels(), channel => {
    let h = FixedArray::make(t, 0.0)
    channel_shape(params, data, channel, h)
    let total = @num.sum(h)
    let gain = channel_total(params, data, channel)
    for s in 0..<t {
      h[s] = gain * h[s] / total
    }
    h
  })
  { baseline, contributions, }
}

///|
/// The adstocked variable of a media channel and `beta = total / sum_t hill`,
/// the factor that turns its saturated series into KPI units.
fn media_scale(
  params : @model.Params,
  data : @model.ModelData,
  channel : Int32,
) -> (FixedArray[Double], Double) {
  let a = FixedArray::make(data.n_times(), 0.0)
  @transform.adstock(
    data.media[channel],
    params.alpha[channel],
    data.max_lag,
    a,
  )
  let saturated = saturated_sum(a, 1.0, params.ec[channel])
  (a, channel_total(params, data, channel) / saturated)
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
/// The total contribution of channel `channel` if its variable in every
/// period were multiplied by each of `multipliers` (MODEL.md "Results"): for
/// a media channel `beta sum_t hill(m a[t], ec)`, for reach and frequency the
/// straight line `m total`, the reach being multiplied at the frequency of
/// the data.
pub fn response_curve(
  params : @model.Params,
  data : @model.ModelData,
  channel : Int32,
  multipliers : FixedArray[Double],
) -> FixedArray[Double] {
  if data.is_rf[channel] {
    let total = channel_total(params, data, channel)
    return FixedArray::makei(multipliers.length(), k => total * multipliers[k])
  }
  let (a, beta) = media_scale(params, data, channel)
  let ec = params.ec[channel]
  FixedArray::makei(multipliers.length(), k => {
    beta * saturated_sum(a, multipliers[k], ec)
  })
}

///|
/// The slope of the response curve at a multiplier of 1 times `v / S`, the
/// KPI value of the last unit of spend (MODEL.md "Results"): for a media
/// channel `beta sum_t a[t] ec / (a[t] + ec)^2`, for reach and frequency the
/// total, so that its marginal ROI is its ROI. NaN for a channel without
/// spend.
pub fn marginal_roi(
  params : @model.Params,
  data : @model.ModelData,
  channel : Int32,
) -> Double {
  let spend = data.spend_total[channel]
  guard spend > 0.0 else { return @double.not_a_number }
  let slope = if data.is_rf[channel] {
    channel_total(params, data, channel)
  } else {
    let (a, beta) = media_scale(params, data, channel)
    let ec = params.ec[channel]
    let mut sum = 0.0
    for x in a {
      let den = x + ec
      sum += x * ec / (den * den)
    }
    beta * sum
  }
  slope * data.kpi_value / spend
}
