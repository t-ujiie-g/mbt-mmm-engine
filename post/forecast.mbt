///|
/// The KPI over the periods of a plan (MODEL.md "Forecast"), summarised over the draws: per period
/// (channel by period for contributions) and over the plan, the uplift being all channels together.
/// `predicted` and its total are set with a noise seed only.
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
/// The planned variable `media` of each channel over its median, as each of
/// the channel's series has it (`Source::per_capita`).
fn Source::plan(
  self : Source,
  media : Array[FixedArray[Double]],
) -> Array[Array[FixedArray[Double]]] {
  Array::makei(self.n_channels(), i => {
    let median = self.scales.media_median[i]
    Array::from_fixed_array(self.per_capita(i)).map(share => {
      media[i].map(x => x * share / median)
    })
  })
}

///|
/// The shape of channel `channel` over the data's periods and the plan's, before it is divided by
/// its sum over the data's: each series of the data followed by `scaled`, its planned variable over
/// its median, and for reach and frequency its frequency followed by the planned `frequency`.
fn Draw::extended_shape(
  self : Draw,
  channel : Int32,
  scaled : Array[FixedArray[Double]],
  frequency : FixedArray[Double],
) -> FixedArray[Double] {
  let source = self.source
  let joined = (data : FixedArray[Double], plan : FixedArray[Double]) => {
    let n = data.length()
    FixedArray::makei(n + plan.length(), s => {
      if s < n {
        data[s]
      } else {
        plan[s - n]
      }
    })
  }
  let x = source.media[channel].mapi((p, data) => joined(data, scaled[p]))
  let f = if source.scales.is_rf[channel] {
    source.frequency[channel].map(data => joined(data, frequency))
  } else {
    []
  }
  let out = FixedArray::make(source.n_times + scaled[0].length(), 0.0)
  self.shape_of(channel, x, f, f.map(@transform.log_frequency), out)
  out
}

///|
/// The baseline and each channel's contribution in each period of a plan (MODEL.md "Forecast"):
/// `scaled` is the planned variable as `Source::plan` gives it, `frequency` the planned frequency of
/// each reach-and-frequency channel, the same in every geo as the planned controls are.
fn Draw::plan_parts(
  self : Draw,
  future_base : Array[FixedArray[Double]],
  scaled : Array[Array[FixedArray[Double]]],
  frequency : Array[FixedArray[Double]],
  horizon : Int32,
) -> (FixedArray[Double], Array[FixedArray[Double]]) {
  let source = self.source
  let t = source.n_times
  let n_shared = source.shared.length()
  let shared = Array::makei(n_shared, j => future_base[j])
  let controls = Array::makei(source.controls.length(), k => {
    Array::make(source.population.length(), future_base[n_shared + k])
  })
  let contributions = Array::makei(source.n_channels(), i => {
    let frequency_i = if source.scales.is_rf[i] { frequency[i] } else { [] }
    let shape = self.extended_shape(i, scaled[i], frequency_i)
    let past = @num.sum(FixedArray::makei(t, s => shape[s]))
    let total = self.channel_total(i)
    FixedArray::makei(horizon, h => total * shape[t + h] / past)
  })
  (self.baseline(shared, controls, horizon), contributions)
}

///|
/// The number of periods of a plan, after checking it as `forecast` does: one series of the same
/// length per baseline column of the model, and one non-negative finite value per period for each
/// channel's variable and each reach-and-frequency channel's frequency.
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
/// The `Forecast` of a plan from the unconstrained `draws` of `model` (MODEL.md "Forecast"):
/// `future_base` as `future_base_design` gives it, `media` each channel's planned variable (that of
/// the country) and `frequency` that of each reach-and-frequency channel, in the data's units.
pub fn forecast(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency~ : Array[FixedArray[Double]] = [],
  noise_seed? : UInt64,
) -> Forecast raise {
  let source = Source::new(model)
  let c = source.n_channels()
  let horizon = check_plan(source.scales, future_base, media, frequency)
  let n = draws.length()
  let scaled = source.plan(media)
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
    let draw = source.draw(theta)
    let (baseline, parts) = draw.plan_parts(
      future_base, scaled, frequency, horizon,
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
      for h in 0..<horizon {
        predicted[h][d] = expected[h][d]
      }
      for noise in draw.noise {
        for h in 0..<horizon {
          predicted[h][d] += noise * rng.normal()
        }
      }
      for h in 0..<horizon {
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
