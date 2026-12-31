// A plan of future periods and what the pooled draws say of it: the forecast and the next move
// (MODEL.md "Forecast", "Next move").

///|
/// The number of f64s of a plan of `horizon` periods, in 64 bits so that a
/// large `horizon` does not wrap.
fn Analysis::plan_length(self : Analysis, horizon : Int32) -> Int64 {
  let k = self.b.controls.length().to_int64()
  (k + 2L * self.n_channels.to_int64()) * horizon.to_int64() + k
}

///|
/// Whether the engine can hold a plan of `horizon` periods: its baseline columns and, per pooled draw,
/// the KPI of each channel and mediator, of the baseline, expected and predicted.
fn Analysis::plan_fits(self : Analysis, horizon : Int32) -> Bool {
  let n_draws = self.draws.length().to_int64()
  let spec = self.b.model.spec()
  let per_period = spec.n_base().to_int64() +
    n_draws * (spec.n_channels() + 3).to_int64()
  horizon.to_int64() <= MAX_WORKING_VALUES / per_period
}

///|
/// The plan of `horizon` periods in `values` (FORMATS.md "Engine exports", `mmm_forecast`), or None
/// when it does not have that layout or is too long to hold.
fn Analysis::plan_input(
  self : Analysis,
  horizon : Int32,
  values : FixedArray[Double],
) -> (
  Array[FixedArray[Double]?],
  Array[FixedArray[Double]],
  Array[FixedArray[Double]],
)? {
  guard self.plan_fits(horizon) &&
    values.length().to_int64() == self.plan_length(horizon) else {
    return None
  }
  guard self.b.planned_controls(horizon, values) is Some(planned) else {
    return None
  }
  let c = self.n_channels
  let after = planned.length() * (1 + horizon)
  let series = (i : Int32) => {
    FixedArray::makei(horizon, h => values[after + i * horizon + h])
  }
  let media = Array::makei(c, series)
  let frequency = Array::makei(c, i => series(c + i))
  Some((planned, media, frequency))
}

///|
/// The planned controls at the start of a plan's `values`: per control 1 or 0 (at its mean) and
/// `horizon` values; `None` for another first number.
fn Built::planned_controls(
  self : Built,
  horizon : Int32,
  values : FixedArray[Double],
) -> Array[FixedArray[Double]?]? {
  let k = self.controls.length()
  for j in 0..<k {
    let marker = values[j * (1 + horizon)]
    guard marker == 0.0 || marker == 1.0 else { return None }
  }
  Some(
    Array::makei(k, j => {
      let at = j * (1 + horizon)
      if values[at] == 1.0 {
        Some(FixedArray::makei(horizon, h => values[at + 1 + h]))
      } else {
        None
      }
    }),
  )
}

///|
/// The baseline columns of the `horizon` periods after the data with the
/// `planned` controls, and the controls assumed at their mean.
fn Built::future_base(
  self : Built,
  horizon : Int32,
  planned : Array[FixedArray[Double]?],
) -> (Array[FixedArray[Double]], Array[Int32]) raise @post.PlanError {
  @post.future_base_design(
    self.kpi.length(),
    self.config,
    horizon,
    self.controls,
    planned,
  )
}

///|
/// The KPI over the `horizon` periods of the plan in the input, from the pooled
/// draws (MODEL.md "Forecast"); with `with_noise` 1 the predicted KPI is drawn
/// with `seed_of(noise_high, noise_low)`. Returns the number of f64s, or `ERROR_*`.
#export_name("mmm_forecast")
pub fn forecast(
  horizon : Int32,
  with_noise : Int32,
  noise_high : Int32,
  noise_low : Int32,
) -> Int32 {
  guard analysis() is Some(a) && horizon >= 1 && with_noise is (0 | 1) else {
    return ERROR_INPUT
  }
  let { b, draws, mediators, .. } = a
  guard a.plan_input(horizon, @wasmio.input_f64s())
    is Some((planned, media, frequency)) else {
    return ERROR_INPUT
  }
  let k = b.controls.length()
  let noise_seed = if with_noise == 1 {
    Some(seed_of(noise_high, noise_low))
  } else {
    None
  }
  let found = try {
    let (base, assumed) = b.future_base(horizon, planned)
    let found = @post.forecast(
      draws,
      b.model,
      base,
      media,
      frequency~,
      noise_seed?,
      mediators~,
    )
    (found, assumed)
  } catch {
    error => return plan_error_code(error)
  }
  let (found, assumed) = found
  let out = Array::makei(k, j => if assumed.contains(j) { 1.0 } else { 0.0 })
  found.baseline.each(s => put(out, s))
  for series in found.contributions {
    series.each(s => put(out, s))
  }
  found.expected.each(s => put(out, s))
  found.channel_totals.each(s => put(out, s))
  put(out, found.uplift)
  put(out, found.expected_total)
  let missing = @post.Summary::missing()
  match (found.predicted, found.predicted_total) {
    (Some(predicted), Some(total)) => {
      predicted.each(s => put(out, s))
      put(out, total)
    }
    _ =>
      for _ in 0..<=horizon {
        put(out, missing)
      }
  }
  for series in found.own {
    series.each(s => put(out, s))
  }
  found.own_totals.each(s => put(out, s))
  written(FixedArray::from_array(out))
}

///|
/// The `NextMove` of the plan of `horizon` periods in `values`, for a model of geos one per geo
/// (MODEL.md "Next move", "Next move of a geo model"; FORMATS.md "Engine exports"); `None` for
/// another layout, a plan too long to hold and a full funnel of geos.
fn Analysis::next_move(
  self : Analysis,
  horizon : Int32,
  values : FixedArray[Double],
  seed : UInt64,
) -> @post.NextMove? raise {
  let { b, draws, mediators, n_channels: c, .. } = self
  match b.model {
    National(data) => {
      guard self.plan_input(horizon, values)
        is Some((planned, media, frequency)) else {
        return None
      }
      let (base, _) = b.future_base(horizon, planned)
      Some(
        @post.next_move(draws, data, base, media, frequency~, seed~, mediators~),
      )
    }
    Geo(data) => {
      // The KPI of every geo and period in each draw, and their covariance.
      let known = data.population.length().to_int64() * horizon.to_int64()
      guard mediators.is_empty() &&
        known <= @post.MAX_GEO_PLAN.to_int64() &&
        known + draws.length().to_int64() <= MAX_WORKING_VALUES / known else {
        return None
      }
      let mut n_series = 0
      for rows in b.media_rows {
        n_series += rows
      }
      let after = b.controls.length() * (1 + horizon)
      guard values.length() == after + 2 * n_series * horizon &&
        b.planned_controls(horizon, values) is Some(planned) else {
        return None
      }
      let (base, _) = b.future_base(horizon, planned)
      let (media, frequency) = b.media_at(values, after, c, horizon)
      Some(@post.geo_next_move(draws, data, base, media, frequency~))
    }
  }
}

///|
/// How much each channel's interval would narrow if the plan in the input were observed
/// (`Analysis::next_move`), simulated with `seed_of(seed_high, seed_low)` for a national model.
/// Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_next_move")
pub fn next_move(horizon : Int32, seed_high : Int32, seed_low : Int32) -> Int32 {
  guard analysis() is Some(a) && horizon >= 1 else { return ERROR_INPUT }
  let { b, mediators, .. } = a
  let seed = seed_of(seed_high, seed_low)
  let found = a.next_move(horizon, @wasmio.input_f64s(), seed) catch {
    error => return plan_error_code(error)
  }
  guard found is Some(found) else { return ERROR_INPUT }
  let flags = @reliability.next_move_flags(
    found.effective_draws,
    found.draws,
    b.kpi.length(),
    horizon,
    b.config.period,
    full_funnel=!mediators.is_empty(),
    several_geos=b.model is Geo(_),
  )
  let out = []
  push_all(out, found.ratio)
  out.push(found.effective_draws)
  out.push(found.draws.to_double())
  out.push(flag_word(flags, next_move_bit))
  out.push(level_code(@reliability.next_move_label(High, flags)))
  if !mediators.is_empty() {
    push_all(out, found.direct_ratio)
  }
  written(FixedArray::from_array(out))
}
