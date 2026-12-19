///|
/// The evaluation of an event from the pooled draws of a model fitted on the
/// days before it (MODEL.md "Evaluation of an event"). The input is the plan
/// of its `horizon` periods as `mmm_forecast` reads it, then the actual KPI of
/// those periods, then each of the `segments` segments as its first period
/// and its number of periods; the predicted KPI is drawn with the seed
/// `seed_high * 2^32 + seed_low`. Writes, per segment, its first period, its
/// number of periods, the actual KPI over them and the summaries of the
/// baseline, the multiplier and the uplift. Returns their number, or a
/// negative `ERROR_*`.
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
  let k = inputs.controls.length()
  let c = data.n_channels()
  // In 64 bits: a large `horizon` or `segments` must not wrap.
  let plan = (k.to_int64() + 2L * c.to_int64()) * horizon.to_int64() +
    k.to_int64()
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
  let seed = (seed_high.reinterpret_as_uint().to_uint64() << 32) |
    seed_low.reinterpret_as_uint().to_uint64()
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
/// The check windows of the event of `length` days from day `start` (MODEL.md
/// "Evaluation of an event"). The input is the declared periods, each its
/// first day and its number of days. Writes the first day of each check
/// window, the latest first. Returns their number, or a negative `ERROR_*`.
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
/// The label of an event evaluated on `n_times` periods (MODEL.md
/// "Reliability labels"). The input is the 5% and 95% points of the
/// multiplier of each of its check windows; `kpi_like` is 1 when a control of
/// the event's model is mostly the KPI again (`mmm_control_correlations` over
/// the days fitted), else 0. Writes the label (0 high, 1 medium, 2 low), its
/// flags as bits (`EventFlag` in order) and the number of check windows that
/// are off. Returns their number, or a negative `ERROR_*`.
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
/// What the pooled draws say about spans of the data (MODEL.md "Results over a
/// span"). The input is each span as its first period and its number of
/// periods. Writes, per span, its first period, its periods, its KPI, each
/// channel's spend in it, the summary of the baseline in it, and per channel
/// the summaries of the contribution in it, of the contribution of its
/// activity, of its ROI and of its share. Returns their number, or a negative
/// `ERROR_*`.
#export_name("mmm_spans")
pub fn spans() -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  guard pairs_of(@wasmio.input_f64s(), 0) is Some(parts) && parts.length() > 0 else {
    return ERROR_INPUT
  }
  let found = @post.spans(pooled_draws(), data, inputs.kpi, inputs.spend, parts) catch {
    @post.Segment(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = []
  for span in found {
    out.push(span.first.to_double())
    out.push(span.periods.to_double())
    out.push(span.kpi)
    push_all(out, span.spend)
    put(out, span.baseline)
    for i in 0..<data.n_channels() {
      put(out, span.contribution[i])
      put(out, span.activity[i])
      put(out, span.roi[i])
      put(out, span.share[i])
    }
  }
  written(FixedArray::from_array(out))
}

///|
/// The response curves of the pooled draws over a set of periods (MODEL.md
/// "Response curves over periods"). The input is the `periods` periods of the
/// set (whole numbers), then the multipliers. Writes, per channel with spend
/// in the set, its index, its spend in the set and the end of the spend seen,
/// then per multiplier the summaries of the curve and of the next unit's
/// return. Returns their number, or a negative `ERROR_*`: `ERROR_PLAN` for a
/// set that is empty or reaches outside the data, or a multiplier below 0 or
/// not finite; `ERROR_INPUT` for a period that is not a whole number or more
/// periods than the input holds.
#export_name("mmm_period_curves")
pub fn period_curves(periods : Int32) -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  guard periods >= 0 && periods <= values.length() else { return ERROR_INPUT }
  guard whole_ints(values, periods) is Some(set) else { return ERROR_INPUT }
  let multipliers = FixedArray::makei(values.length() - periods, k => {
    values[periods + k]
  })
  let found = @post.period_curves(
    pooled_draws(),
    data,
    inputs.spend,
    set,
    multipliers,
  ) catch {
    @post.PeriodSet(..) | @post.Multiplier(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = []
  for c in found {
    out.push(c.channel.to_double())
    out.push(c.spend)
    out.push(c.boundary)
    for k in 0..<multipliers.length() {
      put(out, c.curve[k])
      put(out, c.marginal[k])
    }
  }
  written(FixedArray::from_array(out))
}

///|
/// New amounts tried with the pooled draws over a set of periods (MODEL.md
/// "Response curves over periods", "Trying amounts"). The input is the
/// `periods` periods of the set (whole numbers), then one multiplier per
/// channel. Writes, per channel with spend in the set, its index, its spend in
/// the set, the end of the spend seen and its multiplier, then the summaries
/// of its curve, its change and its next unit's return; then the summary of
/// the total change, and the present and tried spend of those channels
/// together. Returns their number, or a negative `ERROR_*`:
/// `ERROR_PLAN` for a set that is empty or reaches outside the data, or a
/// multiplier below 0 or not finite; `ERROR_INPUT` for a period that is not a
/// whole number or not one multiplier per channel.
#export_name("mmm_period_trial")
pub fn period_trial(periods : Int32) -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  guard periods >= 0 && values.length() - periods == data.n_channels() else {
    return ERROR_INPUT
  }
  guard whole_ints(values, periods) is Some(set) else { return ERROR_INPUT }
  let multipliers = FixedArray::makei(data.n_channels(), k => {
    values[periods + k]
  })
  let found = @post.period_trial(
    pooled_draws(),
    data,
    inputs.spend,
    set,
    multipliers,
  ) catch {
    @post.PeriodSet(..) | @post.Multiplier(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = []
  for c in found.channels {
    out.push(c.channel.to_double())
    out.push(c.spend)
    out.push(c.boundary)
    out.push(c.multiplier)
    put(out, c.curve)
    put(out, c.change)
    put(out, c.marginal)
  }
  put(out, found.total)
  out.push(found.spend)
  out.push(found.tried)
  written(FixedArray::from_array(out))
}

///|
/// The bit of each flag of an evaluated event in the word `mmm_event_label`
/// writes: the order of `EventFlag`.
fn event_bit(flag : @reliability.EventFlag) -> Int32 {
  match flag {
    ShortHistory => 0
    NoCheckWindows => 1
    CheckWindowsOff => 2
    CheckWindowsWide => 3
    KpiLikeControl => 4
  }
}

///|
/// The first `count` values as whole numbers that an `Int32` holds; None when
/// one is not.
fn whole_ints(values : FixedArray[Double], count : Int32) -> Array[Int32]? {
  let out = []
  for j in 0..<count {
    guard is_whole(values[j]) else { return None }
    out.push(values[j].to_int())
  }
  Some(out)
}

///|
/// Whether `v` is a whole number that an `Int32` holds.
fn is_whole(v : Double) -> Bool {
  v.is_finite() && v.floor() == v && v >= INT32_MIN && v <= INT32_MAX
}

///|
/// The pairs of whole numbers from `values[from]` to its end (first, then
/// count): a segment, a span or a declared period each. None when the values
/// left are odd in number or one is not a whole number that an `Int32` holds.
fn pairs_of(
  values : FixedArray[Double],
  from : Int32,
) -> Array[(Int32, Int32)]? {
  let n = values.length() - from
  guard n >= 0 && n % 2 == 0 else { return None }
  let out = []
  for j in 0..<(n / 2) {
    let a = values[from + 2 * j]
    let b = values[from + 2 * j + 1]
    guard is_whole(a) && is_whole(b) else { return None }
    out.push((a.to_int(), b.to_int()))
  }
  Some(out)
}

///|
/// The smallest and largest values an `Int32` holds, as doubles.
const INT32_MIN : Double = -2147483648.0

///|
const INT32_MAX : Double = 2147483647.0

///|
/// The pace of a series before day `start` (MODEL.md "Evaluation of an
/// event", `@post.event_pace`). The input is the series. Writes the pace.
/// Returns 1, or `ERROR_INPUT` for a negative `start`.
#export_name("mmm_event_pace")
pub fn event_pace(start : Int32) -> Int32 {
  guard start >= 0 else { return ERROR_INPUT }
  written([@post.event_pace(@wasmio.input_f64s(), start)])
}
