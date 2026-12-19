///|
/// Reallocates the budget over the pooled draws (MODEL.md "Budget
/// reallocation"). `budget` NaN keeps the present total; the input is empty
/// for the default bounds, or each channel's lower bound then each channel's
/// upper bound, as multiples of its present spend scaled to the budget.
/// Writes the budget; the
/// spend of each channel before, then after, then the steps it took; the
/// summaries of each channel's contribution before, then after, then of its
/// ROI after; then the summaries of the total before, the total
/// after and the uplift. Returns their number, or a negative `ERROR_*`.
#export_name("mmm_reallocate")
pub fn reallocate(budget : Double, steps : Int32) -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  let bounds = @wasmio.input_f64s()
  let c = data.n_channels()
  guard bounds.length() == 0 || bounds.length() == 2 * c else {
    return ERROR_INPUT
  }
  let (lower, upper) = if bounds.length() == 0 {
    (None, None)
  } else {
    (
      Some(FixedArray::makei(c, i => bounds[i])),
      Some(FixedArray::makei(c, i => bounds[c + i])),
    )
  }
  let found = @post.reallocate(
    pooled_draws(),
    data,
    budget?=if budget.is_nan() { None } else { Some(budget) },
    lower?,
    upper?,
    steps~,
  ) catch {
    @post.BoundsLength(..)
    | @post.Bounds(..)
    | @post.Budget
    | @post.Steps(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = [found.budget]
  push_all(out, found.spend_before)
  push_all(out, found.spend_after)
  for taken in found.steps_taken {
    out.push(taken.to_double())
  }
  for
    summaries in [
      found.contribution_before,
      found.contribution_after,
      found.roi_after,
    ] {
    summaries.each(s => put(out, s))
  }
  put(out, found.total_before)
  put(out, found.total_after)
  put(out, found.uplift)
  written(FixedArray::from_array(out))
}

///|
/// The plan of `horizon` periods in `values` (the input), as `forecast` reads it: per
/// control 1 and its planned values or 0 and `horizon` values that are not
/// read; each channel's variable; each channel's frequency. None when the
/// input does not have that layout.
fn plan_input(
  data : @model.ModelData,
  horizon : Int32,
  values : FixedArray[Double],
) -> (
  Array[FixedArray[Double]?],
  Array[FixedArray[Double]],
  Array[FixedArray[Double]],
)? {
  let k = inputs.controls.length()
  let c = data.n_channels()
  // In 64 bits: a large `horizon` must not wrap to the length of the input.
  let expected = (k.to_int64() + 2L * c.to_int64()) * horizon.to_int64() +
    k.to_int64()
  guard values.length().to_int64() == expected else { return None }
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
/// The KPI over the `horizon` periods of a plan, from the pooled draws
/// (MODEL.md "Forecast"). The input is, per control, 1 if it is planned or 0
/// if it is assumed at its mean, then `horizon` values (read only when
/// planned); then each channel's planned variable and then each channel's
/// planned frequency, `horizon` values each (zeros for a channel without
/// reach and frequency). With `with_noise` 1, the predicted KPI is drawn
/// with the seed `noise_high * 2^32 + noise_low`. Writes, per control, 1 if
/// it was assumed at its mean; the summaries of the baseline, of each
/// channel's contributions and of the expected KPI in each period; of each
/// channel's total; of the uplift and of the expected total; then of the
/// predicted KPI in each period and of its total, NaN without `with_noise`.
/// Returns their number, or a negative `ERROR_*`.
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
    Some(
      (noise_high.reinterpret_as_uint().to_uint64() << 32) |
      noise_low.reinterpret_as_uint().to_uint64(),
    )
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
/// How much the interval of each channel's effect would narrow if the
/// `horizon` periods of a plan were observed, from the pooled draws (MODEL.md
/// "Next move"). The input is the plan as `mmm_forecast` reads it; the KPIs
/// are simulated with the seed `seed_high * 2^32 + seed_low`. Writes each
/// channel's ratio, the effective draws, the number of draws, the flags of
/// the next move as bits (`NextMoveFlag` in order) and the highest label they
/// allow (0 high, 1 medium, 2 low), which the channel's own label is lowered
/// to. Returns their number, or a negative `ERROR_*`.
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

///|
fn next_move_bit(flag : @reliability.NextMoveFlag) -> Int32 {
  match flag {
    FewEffectiveDraws => 0
    FormChanges => 1
  }
}

///|
/// The fit of the pooled draws to the KPI (MODEL.md "Model comparison"):
/// writes the mean expected KPI in each period, then R², MAPE, the periods
/// MAPE leaves out and wMAPE. Returns their number, or `ERROR_INPUT`.
#export_name("mmm_fit")
pub fn fit() -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  let found = try {
    let fitted = @post.fitted(pooled_draws(), data)
    (fitted, @post.fit_metrics(inputs.kpi, fitted))
  } catch {
    _ => return ERROR_INPUT
  }
  let (fitted, metrics) = found
  let out = []
  push_all(out, fitted)
  out.append(metrics_of(metrics))
  written(FixedArray::from_array(out))
}

///|
fn metrics_of(m : @post.FitMetrics) -> Array[Double] {
  [m.r2, m.mape, m.mape_excluded.to_double(), m.wmape]
}

///|
/// R², MAPE, the periods MAPE leaves out and wMAPE of a fit, from the input:
/// the actual KPI, then the fitted KPI, as many values each (MODEL.md "Model
/// comparison"). Used for the periods held out. Returns 4, or `ERROR_INPUT`.
#export_name("mmm_fit_metrics")
pub fn fit_metrics() -> Int32 {
  let values = @wasmio.input_f64s()
  let n = values.length() / 2
  guard n >= 1 && values.length() == 2 * n else { return ERROR_INPUT }
  let metrics = @post.fit_metrics(
    FixedArray::makei(n, t => values[t]),
    FixedArray::makei(n, t => values[n + t]),
  ) catch {
    _ => return ERROR_INPUT
  }
  written(FixedArray::from_array(metrics_of(metrics)))
}

///|
/// The number of last periods of `n_times` held out to compare models
/// (MODEL.md "Model comparison"), or `ERROR_INPUT` for fewer than 1.
#export_name("mmm_holdout_length")
pub fn holdout_length(n_times : Int32) -> Int32 {
  guard n_times >= 1 else { return ERROR_INPUT }
  @post.holdout_length(n_times)
}

///|
fn push_all(out : Array[Double], values : FixedArray[Double]) -> Unit {
  for value in values {
    out.push(value)
  }
}

///|
/// Writes the defaults of `mmm_reallocate` (MODEL.md "Budget reallocation"):
/// how far each channel may move from its present spend, as a fraction of
/// it, and the number of steps. Returns 2.
#export_name("mmm_default_reallocation")
pub fn default_reallocation() -> Int32 {
  written([@post.REALLOCATION_RANGE, @post.REALLOCATION_STEPS.to_double()])
}
