///|
/// The KPI over the periods of a plan (MODEL.md "Forecast"), summarised over
/// the draws: in each period the baseline, each channel's contribution
/// (channel by period), the expected KPI and, with a noise seed, the
/// predicted KPI; over the plan each channel's total contribution, the
/// uplift (all channels together) and the expected and predicted totals.
pub struct Forecast {
  baseline : Array[Summary]
  contributions : Array[Array[Summary]]
  expected : Array[Summary]
  predicted : Array[Summary]?
  channel_totals : Array[Summary]
  uplift : Summary
  expected_total : Summary
  predicted_total : Summary?
}

///|
/// Whether every value is finite and not negative.
fn usable_plan(values : FixedArray[Double], horizon : Int32) -> Bool {
  values.length() == horizon &&
  values.iter().all(v => v.is_finite() && v >= 0.0)
}

///|
/// The shape of channel `channel` over the history and the plan, before it
/// is divided by its sum over the history: its history followed by `scaled`,
/// its planned variable over its median, and for reach and frequency its
/// frequency followed by the planned `frequency`.
fn extended_shape(
  params : @model.Params,
  data : @model.ModelData,
  channel : Int32,
  scaled : FixedArray[Double],
  frequency : FixedArray[Double],
) -> FixedArray[Double] {
  let t = data.n_times()
  let n = t + scaled.length()
  let joined = (history : FixedArray[Double], plan : FixedArray[Double]) => {
    FixedArray::makei(n, s => if s < t { history[s] } else { plan[s - t] })
  }
  let x = joined(data.media[channel], scaled)
  let f = if data.is_rf[channel] {
    joined(data.frequency[channel], frequency)
  } else {
    []
  }
  let out = FixedArray::make(n, 0.0)
  shape_of(params, data, channel, x, f, @transform.log_frequency(f), out)
  out
}

///|
/// The baseline and each channel's contribution in each period of a plan, at
/// the parameters `params` (MODEL.md "Forecast"): `scaled` is each channel's
/// planned variable over its median, `frequency` the planned frequency of
/// each reach-and-frequency channel.
fn plan_parts(
  params : @model.Params,
  data : @model.ModelData,
  future_base : Array[FixedArray[Double]],
  scaled : Array[FixedArray[Double]],
  frequency : Array[FixedArray[Double]],
  horizon : Int32,
) -> (FixedArray[Double], Array[FixedArray[Double]]) {
  let t = data.n_times()
  let baseline = FixedArray::makei(horizon, h => {
    let mut fit = 0.0
    for j, column in future_base {
      fit += column[h] * params.b[j]
    }
    fit * data.y_std + data.y_mean
  })
  let contributions = Array::makei(data.n_channels(), i => {
    let frequency_i = if data.is_rf[i] { frequency[i] } else { [] }
    let shape = extended_shape(params, data, i, scaled[i], frequency_i)
    let past = @num.sum(FixedArray::makei(t, s => shape[s]))
    let total = channel_total(params, data, i)
    FixedArray::makei(horizon, h => total * shape[t + h] / past)
  })
  (baseline, contributions)
}

///|
/// The number of periods of a plan, after checking it as `forecast` does:
/// one series of the same length per baseline column of the model, and one
/// non-negative finite value per period for each channel's variable and
/// each reach-and-frequency channel's frequency.
fn check_plan(
  data : @model.ModelData,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency : Array[FixedArray[Double]],
) -> Int32 raise PlanError {
  let c = data.n_channels()
  let k = data.n_base()
  guard future_base.length() == k else {
    raise BaseColumns(expected=k, got=future_base.length())
  }
  let horizon = if k > 0 { future_base[0].length() } else { 0 }
  for column in future_base {
    guard column.length() == horizon else {
      raise BaseColumns(expected=horizon, got=column.length())
    }
  }
  for i in 0..<c {
    guard i < media.length() && usable_plan(media[i], horizon) else {
      raise MediaPlan(channel=i)
    }
    if data.is_rf[i] {
      guard i < frequency.length() && usable_plan(frequency[i], horizon) else {
        raise FrequencyPlan(channel=i)
      }
    }
  }
  horizon
}

///|
/// The KPI over the periods of a plan, from the unconstrained `draws` of a
/// model of `data` (MODEL.md "Forecast"). `future_base` holds the baseline
/// columns of the plan's periods, as `future_base_design` gives them; `media`
/// each channel's planned variable in the data's units, one value per
/// period; `frequency` the planned frequency of each reach-and-frequency
/// channel (read for those channels only). With `noise_seed` the predicted
/// KPI is also given. Raises on a plan that is not one non-negative finite
/// value per period for each channel, on baseline columns that are not the
/// model's, and on a draw that does not have `data.n_params()` values.
pub fn forecast(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency~ : Array[FixedArray[Double]] = [],
  noise_seed? : UInt64,
) -> Forecast raise {
  let c = data.n_channels()
  let horizon = check_plan(data, future_base, media, frequency)
  let n = draws.length()
  let scaled = Array::makei(c, i => {
    FixedArray::makei(horizon, h => media[i][h] / data.media_median[i])
  })
  let rng = noise_seed.map(seed => @num.Rng::new(seed, chain=0))
  let baselines = Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  let contributions = Array::makei(c, _ => {
    Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  })
  let expected = Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  let predicted = Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  let channel_totals = Array::makei(c, _ => FixedArray::make(n, 0.0))
  let uplift = FixedArray::make(n, 0.0)
  let expected_total = FixedArray::make(n, 0.0)
  let predicted_total = FixedArray::make(n, 0.0)
  for d, theta in draws {
    let params = @model.constrain(theta, data)
    let (baseline, parts) = plan_parts(
      params, data, future_base, scaled, frequency, horizon,
    )
    for h in 0..<horizon {
      baselines[h][d] = baseline[h]
      expected[h][d] = baseline[h]
    }
    for i in 0..<c {
      let mut sum = 0.0
      for h in 0..<horizon {
        let value = parts[i][h]
        contributions[i][h][d] = value
        expected[h][d] += value
        sum += value
      }
      channel_totals[i][d] = sum
    }
    for h in 0..<horizon {
      expected_total[d] += expected[h][d]
    }
    for i in 0..<c {
      uplift[d] += channel_totals[i][d]
    }
    if rng is Some(rng) {
      let noise = params.sigma * data.y_std
      for h in 0..<horizon {
        predicted[h][d] = expected[h][d] + noise * rng.normal()
        predicted_total[d] += predicted[h][d]
      }
    }
  }
  {
    baseline: baselines.map(summarize),
    contributions: contributions.map(series => series.map(summarize)),
    expected: expected.map(summarize),
    predicted: rng.map(_ => predicted.map(summarize)),
    channel_totals: channel_totals.map(summarize),
    uplift: summarize(uplift),
    expected_total: summarize(expected_total),
    predicted_total: rng.map(_ => summarize(predicted_total)),
  }
}
