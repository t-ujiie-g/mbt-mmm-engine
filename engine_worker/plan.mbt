// A plan of future periods and what the pooled draws say of it: the forecast and the next move
// (MODEL.md "Forecast", "Next move").

///|
/// The number of f64s of a plan of `horizon` periods, in 64 bits so that a
/// large `horizon` does not wrap.
fn plan_length(data : @model.ModelData, horizon : Int32) -> Int64 {
  let k = inputs.controls.length().to_int64()
  (k + 2L * data.n_channels().to_int64()) * horizon.to_int64() + k
}

///|
/// The plan of `horizon` periods in `values` (FORMATS.md "Engine exports",
/// `mmm_forecast`), or None when it does not have that layout.
fn plan_input(
  data : @model.ModelData,
  horizon : Int32,
  values : FixedArray[Double],
) -> (
  Array[FixedArray[Double]?],
  Array[FixedArray[Double]],
  Array[FixedArray[Double]],
)? {
  guard values.length().to_int64() == plan_length(data, horizon) else {
    return None
  }
  let k = inputs.controls.length()
  let c = data.n_channels()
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
  guard inputs.data is Some(data) &&
    inputs.config is Some(config) &&
    pooled.length() > 0 &&
    horizon >= 1 &&
    with_noise is (0 | 1) else {
    return ERROR_INPUT
  }
  guard plan_input(data, horizon, @wasmio.input_f64s())
    is Some((planned, media, frequency)) else {
    return ERROR_INPUT
  }
  let k = inputs.controls.length()
  let noise_seed = if with_noise == 1 {
    Some(seed_of(noise_high, noise_low))
  } else {
    None
  }
  let found = try {
    let (base, assumed) = @post.future_base_design(
      data.n_times(),
      config,
      horizon,
      inputs.controls,
      planned,
    )
    let found = @post.forecast(
      pooled_draws(),
      data,
      base,
      media,
      frequency~,
      noise_seed?,
    )
    (found, assumed)
  } catch {
    @post.Horizon(..)
    | @post.ControlPlan(..)
    | @post.MediaPlan(..)
    | @post.FrequencyPlan(..)
    | @post.BaseColumns(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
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
  written(FixedArray::from_array(out))
}

///|
/// How much each channel's interval would narrow if the plan in the input were
/// observed (MODEL.md "Next move"), simulated with `seed_of(seed_high,
/// seed_low)`. Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_next_move")
pub fn next_move(horizon : Int32, seed_high : Int32, seed_low : Int32) -> Int32 {
  guard inputs.data is Some(data) &&
    inputs.config is Some(config) &&
    pooled.length() > 0 &&
    horizon >= 1 else {
    return ERROR_INPUT
  }
  guard plan_input(data, horizon, @wasmio.input_f64s())
    is Some((planned, media, frequency)) else {
    return ERROR_INPUT
  }
  let seed = seed_of(seed_high, seed_low)
  let found = try {
    let (base, _) = @post.future_base_design(
      data.n_times(),
      config,
      horizon,
      inputs.controls,
      planned,
    )
    @post.next_move(pooled_draws(), data, base, media, frequency~, seed~)
  } catch {
    @post.Horizon(..)
    | @post.ControlPlan(..)
    | @post.MediaPlan(..)
    | @post.FrequencyPlan(..)
    | @post.BaseColumns(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let flags = @reliability.next_move_flags(
    found.effective_draws,
    found.draws,
    data.n_times(),
    horizon,
    config.period,
  )
  let mut bits = 0
  for flag in flags {
    bits = bits | (1 << next_move_bit(flag))
  }
  let out = []
  push_all(out, found.ratio)
  out.push(found.effective_draws)
  out.push(found.draws.to_double())
  out.push(bits.to_double())
  out.push(level_code(@reliability.next_move_label(High, flags)))
  written(FixedArray::from_array(out))
}
