///|
/// The KPI over the periods of a plan (MODEL.md "Forecast") over the draws, per period (channel by
/// period) and over the plan, the uplift being all channels together. `own` is what each mediator
/// brings without the advertising; `predicted` and its total are set with a noise seed only.
pub struct Forecast {
  baseline : Array[Summary]
  own : Array[Array[Summary]]
  contributions : Array[Array[Summary]]
  expected : Array[Summary]
  predicted : Array[Summary]?
  own_totals : Array[Summary]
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
  Array::makei(media.length(), i => {
    let median = self.spec.media_median[i]
    Array::from_fixed_array(self.per_capita(i)).map(share => {
      media[i].map(x => x * share / median)
    })
  })
}

///|
/// Each series of channel `channel` over its median and, for reach and frequency, its frequency:
/// the data's followed by the `later` ones.
fn Source::extended(
  self : Source,
  channel : Int32,
  later : Later,
) -> (Array[FixedArray[Double]], Array[FixedArray[Double]]) {
  let followed = (
    series : Array[FixedArray[Double]],
    by : Array[FixedArray[Double]],
  ) => series.mapi((p, data) => joined(data, by[p]))
  let f = if self.spec.is_rf[channel] {
    followed(self.frequency[channel], later.frequency[channel])
  } else {
    []
  }
  (followed(self.media[channel], later.scaled[channel]), f)
}

///|
/// The shape of channel `channel` over the data's periods and the `later` ones, before it is divided
/// by its sum over the data's.
fn Draw::extended_shape(
  self : Draw,
  channel : Int32,
  later : Later,
) -> FixedArray[Double] {
  let (x, f) = self.source.extended(channel, later)
  let out = FixedArray::make(self.source.n_times + later.horizon, 0.0)
  self.shape_of(channel, x, f, f.map(@transform.log_frequency), out)
  out
}

///|
/// `data` followed by `plan`.
fn joined(
  data : FixedArray[Double],
  plan : FixedArray[Double],
) -> FixedArray[Double] {
  let n = data.length()
  FixedArray::makei(n + plan.length(), s => {
    if s < n {
      data[s]
    } else {
      plan[s - n]
    }
  })
}

///|
/// The periods after the data as a draw reads them: the baseline's `shared` columns and the
/// standardized `controls`, control by geo, and per channel each of its series' variable over the
/// median and, for reach and frequency, its frequency.
priv struct Later {
  horizon : Int32
  shared : Array[FixedArray[Double]]
  controls : Array[Array[FixedArray[Double]]]
  scaled : Array[Array[FixedArray[Double]]]
  frequency : Array[Array[FixedArray[Double]]]
}

///|
/// The periods of a plan of the country (MODEL.md "Results of a geo model", "Forecast"): each
/// channel's `media` allocated to its series, the frequency and the controls the same in every geo.
fn Source::planned(
  self : Source,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency : Array[FixedArray[Double]],
  horizon : Int32,
) -> Later {
  let n_shared = self.shared.length()
  {
    horizon,
    shared: Array::makei(n_shared, j => future_base[j]),
    controls: Array::makei(self.controls.length(), k => {
      Array::make(self.population.length(), future_base[n_shared + k])
    }),
    scaled: self.plan(media),
    frequency: Array::makei(media.length(), i => {
      if self.spec.is_rf[i] {
        Array::make(self.media[i].length(), frequency[i])
      } else {
        []
      }
    }),
  }
}

///|
/// The contribution of channel `i` in the data's periods and the `later` ones,
/// from period `first` of them on (MODEL.md "Forecast").
fn Draw::extended_contribution(
  self : Draw,
  i : Int32,
  later : Later,
  first : Int32,
) -> FixedArray[Double] {
  let shape = self.extended_shape(i, later)
  let past = self.over_periods(shape)
  let total = self.channel_total(i)
  FixedArray::makei(shape.length() - first, s => total * shape[first + s] / past)
}

///|
/// The baseline and the contribution of each channel `later` has in each of its
/// periods.
fn Draw::later_parts(self : Draw, later : Later) -> Decomposition {
  let t = self.source.n_times
  {
    baseline: self.baseline(later.shared, later.controls, later.horizon),
    contributions: Array::makei(later.scaled.length(), i => {
      self.extended_contribution(i, later, t)
    }),
  }
}

///|
/// What a mediator is expected to be in the `later` periods, and what each of its
/// channels adds to it from the first period of the data on.
fn Draw::later_mediator(
  self : Draw,
  later : Later,
) -> (FixedArray[Double], Array[FixedArray[Double]]) {
  let t = self.source.n_times
  let expected = self.baseline(later.shared, later.controls, later.horizon)
  let paths = Array::makei(self.source.n_channels(), k => {
    let path = self.extended_contribution(k, later, 0)
    for h in 0..<later.horizon {
      expected[h] += path[t + h]
    }
    path
  })
  (expected, paths)
}

///|
/// The linear channel `i` in units of the KPI before its adstock, from the
/// history on.
fn Draw::incoming(self : Draw, i : Int32) -> FixedArray[Double] {
  let gain = self.total[i] / self.shape_sum(i)
  let out = FixedArray::make(self.source.media[i][0].length(), 0.0)
  for s, weight in self.weights[i] {
    for t, x in self.source.media[i][s] {
      out[t] += gain * weight * x
    }
  }
  out
}

///|
/// The split of the expected KPI in the periods after the data, `later` as each model reads them:
/// a mediator is its own model's expected value there, never an observed one (MODEL.md "Results of
/// a full funnel", "Forecast").
fn FunnelDraw::ahead(self : FunnelDraw, later : Array[Later]) -> Split {
  let outcome = self.parts[0]
  let { baseline, contributions, } = outcome.later_parts(later[0])
  let added = []
  for j in 0..<self.funnel.mediators.length() {
    let i = self.funnel.n_channels() + j
    let (expected, paths) = self.parts[1 + j].later_mediator(later[1 + j])
    let brought = FixedArray::make(baseline.length(), 0.0)
    outcome.carry(i, joined(outcome.incoming(i), expected), brought)
    contributions.push(brought)
    added.push(paths)
  }
  self.split({ baseline, contributions, }, added)
}

///|
/// The number of periods of a plan, after checking it as `forecast` does: one series of the same
/// length per baseline column of the model, and one non-negative finite value per period for each
/// variable of its first `c` channels and each frequency of those of reach and frequency.
fn check_plan(
  spec : @model.ModelSpec,
  c : Int32,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency : Array[FixedArray[Double]],
) -> Int32 raise PlanError {
  let k = spec.n_base()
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
    if spec.is_rf[i] {
      guard i < frequency.length() && usable_plan(frequency[i], horizon) else {
        raise FrequencyPlan(channel=i)
      }
    }
  }
  horizon
}

///|
/// A plan of the country as each model reads it, the outcome model's first, once
/// it is checked.
fn Funnel::planned(
  self : Funnel,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency : Array[FixedArray[Double]],
) -> Array[Later] raise PlanError {
  let c = self.n_channels()
  let spec = self.sources[0].spec
  let horizon = check_plan(spec, c, future_base, media, frequency)
  let media = Array::makei(c, i => media[i])
  let later = [self.sources[0].planned(future_base, media, frequency, horizon)]
  for j, mediator in self.mediators {
    let source = self.sources[1 + j]
    let media = mediator.moved_by.map(i => media[i])
    let frequency = mediator.moved_by.map(i => {
      if spec.is_rf[i] {
        frequency[i]
      } else {
        []
      }
    })
    ignore(
      check_plan(source.spec, media.length(), future_base, media, frequency),
    )
    later.push(source.planned(future_base, media, frequency, horizon))
  }
  later
}

///|
/// The observation noise of the KPI of the country in `horizon` periods: the outcome model's, geo
/// by geo, then each mediator's through its adstock (MODEL.md "Results of a full funnel").
fn FunnelDraw::noise(
  self : FunnelDraw,
  rng : @num.Rng,
  horizon : Int32,
) -> FixedArray[Double] {
  let sum = FixedArray::make(horizon, 0.0)
  for part, draw in self.parts {
    let drawn = FixedArray::make(horizon, 0.0)
    for noise in draw.noise {
      for h in 0..<horizon {
        drawn[h] += noise * rng.normal()
      }
    }
    let carried = if part == 0 {
      drawn
    } else {
      let out = FixedArray::make(horizon, 0.0)
      self.parts[0].carry(self.funnel.n_channels() + part - 1, drawn, out)
      out
    }
    for h in 0..<horizon {
      sum[h] += carried[h]
    }
  }
  sum
}

///|
/// The `Forecast` of a plan from the unconstrained `draws` of `model` (MODEL.md "Forecast"):
/// `future_base` of `future_base_design`, `media` and `frequency` the country's plan of each channel
/// in the data's units, the `mediators` left out. Raises `PlanError`, `ParamsError`, `FunnelError`.
pub fn forecast(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency~ : Array[FixedArray[Double]] = [],
  noise_seed? : UInt64,
  mediators~ : Array[Mediator] = [],
) -> Forecast raise {
  let funnel = Funnel::new(draws, model, mediators)
  let c = funnel.n_channels()
  let later = funnel.planned(future_base, media, frequency)
  let horizon = later[0].horizon
  let n = draws.length()
  let rng = noise_seed.map(seed => @num.Rng::new(seed, chain=0))
  let baselines = Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  let contributions = Array::makei(c, _ => {
    Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  })
  let own = Array::makei(mediators.length(), _ => {
    Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  })
  let own_totals = Array::makei(mediators.length(), _ => {
    FixedArray::make(n, 0.0)
  })
  let expected = Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  let predicted = Array::makei(horizon, _ => FixedArray::make(n, 0.0))
  let channel_totals = Array::makei(c, _ => FixedArray::make(n, 0.0))
  let uplift = FixedArray::make(n, 0.0)
  let expected_total = FixedArray::make(n, 0.0)
  let predicted_total = FixedArray::make(n, 0.0)
  for d in 0..<n {
    let draw = funnel.draw(d)
    let split = draw.ahead(later)
    for h in 0..<horizon {
      baselines[h][d] = split.baseline[h]
      expected[h][d] = split.baseline[h]
    }
    let add = (
      series : FixedArray[Double],
      by_period : Array[FixedArray[Double]],
      total : FixedArray[Double],
    ) => {
      for h, value in series {
        by_period[h][d] = value
        expected[h][d] += value
        total[d] += value
      }
    }
    for i in 0..<c {
      add(split.total(i), contributions[i], channel_totals[i])
    }
    for j, series in split.own {
      add(series, own[j], own_totals[j])
    }
    for h in 0..<horizon {
      expected_total[d] += expected[h][d]
    }
    for i in 0..<c {
      uplift[d] += channel_totals[i][d]
    }
    if rng is Some(rng) {
      let noise = draw.noise(rng, horizon)
      for h in 0..<horizon {
        predicted[h][d] = expected[h][d] + noise[h]
        predicted_total[d] += predicted[h][d]
      }
    }
  }
  {
    baseline: baselines.map(summarize),
    own: own.map(series => series.map(summarize)),
    contributions: contributions.map(series => series.map(summarize)),
    expected: expected.map(summarize),
    predicted: rng.map(_ => predicted.map(summarize)),
    own_totals: own_totals.map(summarize),
    channel_totals: channel_totals.map(summarize),
    uplift: summarize(uplift),
    expected_total: summarize(expected_total),
    predicted_total: rng.map(_ => summarize(predicted_total)),
  }
}
