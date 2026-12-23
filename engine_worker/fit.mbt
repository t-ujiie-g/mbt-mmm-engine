// The fit of the pooled draws to the KPI, in the sample and on the periods held out (MODEL.md
// "Model comparison").

///|
/// Writes the mean expected KPI (the country's) of the pooled draws in each period, then the
/// fit metrics (MODEL.md "Model comparison"). Returns their number, or
/// `ERROR_INPUT`.
#export_name("mmm_fit")
pub fn fit() -> Int32 {
  guard built.val is Some(b) && pooled.length() > 0 else { return ERROR_INPUT }
  let found = try {
    let fitted = @post.fitted(pooled_draws(), b.model)
    (fitted, @post.fit_metrics(b.kpi, fitted))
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
/// R², MAPE, the periods MAPE leaves out and wMAPE.
fn metrics_of(m : @post.FitMetrics) -> Array[Double] {
  [m.r2, m.mape, m.mape_excluded.to_double(), m.wmape]
}

///|
/// The fit metrics of the input, the actual KPI then the fitted KPI: R², MAPE,
/// the periods MAPE leaves out and wMAPE. Returns 4, or `ERROR_INPUT`.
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
/// The mean expected KPI of the pooled draws in the `horizon` periods after the data, from what
/// happened in them (MODEL.md "Model comparison"): each control, then each channel's variable and
/// frequency, a row per series the model has of it. Returns `horizon`, or a negative `ERROR_*`.
#export_name("mmm_held_out")
pub fn held_out(horizon : Int32) -> Int32 {
  guard built.val is Some(b) && pooled.length() > 0 && horizon >= 1 else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  let of_channel = (i : Int32) => {
    match b.model {
      National(_) => true
      Geo(data) => data.national[i]
    }
  }
  let c = b.media.length()
  let n_geos = match b.model {
    National(_) => 1
    Geo(data) => data.population.length()
  }
  let rows = [
    ..b.controls.map(series => series is Nationwide(_)),
    ..Array::makei(2 * c, i => of_channel(i / 2)),
  ]
  let n_rows = rows.fold(init=0, (n, national) => {
    n + (if national { 1 } else { n_geos })
  })
  guard values.length().to_int64() == n_rows.to_int64() * horizon.to_int64() else {
    return ERROR_INPUT
  }
  let mut at = 0
  let series = rows.map(national => {
    let found = geo_series_at(values, at, horizon, national)
    at += horizon * (if national { 1 } else { n_geos })
    found
  })
  let k = b.controls.length()
  let actual : @post.Actual = {
    controls: Array::makei(k, j => series[j]),
    media: Array::makei(c, i => series[k + 2 * i]),
    frequency: Array::makei(c, i => series[k + 2 * i + 1]),
  }
  let found = @post.held_out(
    pooled_draws(),
    b.model,
    b.config,
    b.controls,
    actual,
    horizon,
    per_capita=b.per_capita,
  ) catch {
    error => return plan_error_code(error)
  }
  written(found)
}
