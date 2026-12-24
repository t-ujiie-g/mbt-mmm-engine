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
  let k = self.b.controls.length()
  let c = self.n_channels
  let series = (start : Int32) => {
    FixedArray::makei(horizon, h => values[start + h])
  }
  for j in 0..<k {
    let marker = values[j * (1 + horizon)]
    guard marker == 0.0 || marker == 1.0 else { return None }
  }
  let planned : Array[FixedArray[Double]?] = Array::makei(k, j => {
    let at = j * (1 + horizon)
    if values[at] == 1.0 {
      Some(series(at + 1))
    } else {
      None
    }
  })
  let after = k * (1 + horizon)
  let media = Array::makei(c, i => series(after + i * horizon))
  let frequency = Array::makei(c, i => series(after + (c + i) * horizon))
  Some((planned, media, frequency))
}

///|
/// The baseline columns of the `horizon` periods after the data with the
/// `planned` controls, and the controls assumed at their mean.
fn Built::future_base(
  self : Built,
  horizon : Int32,
  planned : Array[FixedArray[Double]?],
) -> (Array[FixedArray[Double]], Array[Int32]) raise @post.PlanError {
  @post.geo_future_base_design(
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
/// How much each channel's interval would narrow if the plan in the input were observed (MODEL.md
/// "Next move"), simulated with `seed_of(seed_high, seed_low)`; national models only (`ERROR_INPUT`
/// for one of geos). Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_next_move")
pub fn next_move(horizon : Int32, seed_high : Int32, seed_low : Int32) -> Int32 {
  guard analysis() is Some(a) && a.b.national() is Some(data) && horizon >= 1 else {
    return ERROR_INPUT
  }
  let { b, draws, mediators, .. } = a
  guard a.plan_input(horizon, @wasmio.input_f64s())
    is Some((planned, media, frequency)) else {
    return ERROR_INPUT
  }
  let seed = seed_of(seed_high, seed_low)
  let found = try {
    let (base, _) = b.future_base(horizon, planned)
    @post.next_move(draws, data, base, media, frequency~, seed~, mediators~)
  } catch {
    error => return plan_error_code(error)
  }
  let flags = @reliability.next_move_flags(
    found.effective_draws,
    found.draws,
    data.n_times(),
    horizon,
    b.config.period,
    full_funnel=!mediators.is_empty(),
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
