// The evaluation of an event from a model fitted on the days before it (MODEL.md "Evaluation of
// an event"): its effect, its check windows, its label and the pace before it.

///|
/// The effect of an event from the pooled draws: the input is its plan, the
/// actual KPI, then the segments; the KPI is drawn with `seed_of(seed_high,
/// seed_low)`. Returns the number of f64s written, or a negative `ERROR_*`.
#export_name("mmm_event_effect")
pub fn event_effect(
  horizon : Int32,
  segments : Int32,
  seed_high : Int32,
  seed_low : Int32,
) -> Int32 {
  guard inputs.data is Some(data) &&
    inputs.config is Some(config) &&
    pooled.length() > 0 &&
    horizon >= 1 &&
    segments >= 1 else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  let plan = plan_length(data, horizon)
  guard values.length().to_int64() ==
    plan + horizon.to_int64() + 2L * segments.to_int64() else {
    return ERROR_INPUT
  }
  let n = plan.to_int()
  guard plan_input(data, horizon, FixedArray::makei(n, i => values[i]))
    is Some((planned, media, frequency)) else {
    return ERROR_INPUT
  }
  let actual = FixedArray::makei(horizon, h => values[n + h])
  guard pairs_of(values, n + horizon) is Some(parts) else { return ERROR_INPUT }
  let seed = seed_of(seed_high, seed_low)
  let found = try {
    let (base, _) = @post.future_base_design(
      data.n_times(),
      config,
      horizon,
      inputs.controls,
      planned,
    )
    @post.event_effect(
      pooled_draws(),
      data,
      base,
      media,
      actual,
      parts,
      seed,
      frequency~,
    )
  } catch {
    @post.Horizon(..)
    | @post.ControlPlan(..)
    | @post.MediaPlan(..)
    | @post.FrequencyPlan(..)
    | @post.BaseColumns(..)
    | @post.ActualKpi
    | @post.Segment(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = []
  for effect in found {
    out.push(effect.first.to_double())
    out.push(effect.days.to_double())
    out.push(effect.actual)
    put(out, effect.baseline)
    put(out, effect.multiplier)
    put(out, effect.uplift)
  }
  written(FixedArray::from_array(out))
}

///|
/// The check windows of the event of `length` days from day `start`; the input
/// is the declared periods. Writes the first day of each, the latest first.
/// Returns their number, or a negative `ERROR_*`.
#export_name("mmm_check_windows")
pub fn check_windows(
  start : Int32,
  length : Int32,
  periods_per_year : Double,
) -> Int32 {
  guard start >= 0 && periods_per_year >= 1.0 else { return ERROR_INPUT }
  guard pairs_of(@wasmio.input_f64s(), 0) is Some(declared) else {
    return ERROR_INPUT
  }
  let starts = @post.check_windows(start, length, declared, periods_per_year) catch {
    _ => return ERROR_PLAN
  }
  written(FixedArray::makei(starts.length(), i => starts[i].to_double()))
}

///|
/// The label of an event fitted on `n_times` periods (MODEL.md "Reliability
/// labels"); the input is the 5% and 95% points of each check window's
/// multiplier. Writes the level, the flag word and the windows off; returns 3.
#export_name("mmm_event_label")
pub fn event_label(
  n_times : Int32,
  periods_per_year : Double,
  kpi_like : Int32,
) -> Int32 {
  let values = @wasmio.input_f64s()
  guard values.length() % 2 == 0 &&
    n_times >= 0 &&
    periods_per_year >= 1.0 &&
    (kpi_like == 0 || kpi_like == 1) else {
    return ERROR_INPUT
  }
  let checks = Array::makei(values.length() / 2, j => {
    (values[2 * j], values[2 * j + 1])
  })
  let found = @reliability.event_label(
    n_times,
    periods_per_year,
    checks,
    kpi_like=kpi_like == 1,
  )
  let mut bits = 0
  for flag in found.flags {
    bits = bits | (1 << event_bit(flag))
  }
  written([level_code(found.level), bits.to_double(), found.off.to_double()])
}

///|
/// The pace of the input series before day `start` (`@post.event_pace`).
/// Returns 1, or `ERROR_INPUT` for a negative `start`.
#export_name("mmm_event_pace")
pub fn event_pace(start : Int32) -> Int32 {
  guard start >= 0 else { return ERROR_INPUT }
  written([@post.event_pace(@wasmio.input_f64s(), start)])
}
