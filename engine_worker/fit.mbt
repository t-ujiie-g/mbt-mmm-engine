// The fit of the pooled draws to the KPI, in the sample and on the periods held out (MODEL.md
// "Model comparison").

///|
/// Writes the mean expected KPI (the country's) of the pooled draws in each period, then the
/// fit metrics over those with a record (MODEL.md "Model comparison"). Returns their number, or
/// `ERROR_INPUT`.
#export_name("mmm_fit")
pub fn fit() -> Int32 {
  guard sampled() is Some(run) else { return ERROR_INPUT }
  let found = try {
    let b = run.built
    let fitted = @post.fitted(run.draws(), b.model)
    (fitted, @post.fit_metrics(b.on_record(b.kpi), b.on_record(fitted)))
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
/// The number of last periods held out to compare models (MODEL.md "Model comparison"), from the
/// input of `mmm_set_recorded`, or `ERROR_INPUT` for another.
#export_name("mmm_holdout_length")
pub fn holdout_length() -> Int32 {
  guard input_flags_of_periods() is Some(recorded) else { return ERROR_INPUT }
  @post.holdout_length(recorded)
}

///|
/// The number of f64s of what happened in `horizon` periods to `c` channels of a model and its
/// controls, in 64 bits so that a large `horizon` does not wrap.
fn Built::happened_length(self : Built, c : Int32, horizon : Int32) -> Int64 {
  let mut rows = 0
  for series in self.controls {
    rows += n_rows(series)
  }
  for n in self.media_rows[:c] {
    rows += 2 * n
  }
  rows.to_int64() * horizon.to_int64()
}

///|
/// What happened to the controls and the first `c` channels of a model, in `values` from `at`: each
/// control, then each channel's variable and frequency, a row per series the model has of it.
fn Built::happened(
  self : Built,
  values : FixedArray[Double],
  at : Int32,
  c : Int32,
  horizon : Int32,
) -> @post.Actual {
  let mut at = at
  let next = (rows : Int32) => {
    let series = series_at(values, at, horizon, rows)
    at += horizon * rows
    series
  }
  let controls = self.controls.map(series => next(n_rows(series)))
  let (media, frequency) = self.media_at(values, at, c, horizon)
  { controls, media, frequency, }
}

///|
/// The variable and the frequency of each of the first `c` channels over `horizon` periods, in
/// `values` from `at`: channel by channel, a row per series the model has of it.
fn Built::media_at(
  self : Built,
  values : FixedArray[Double],
  at : Int32,
  c : Int32,
  horizon : Int32,
) -> (Array[@model.GeoSeries], Array[@model.GeoSeries]) {
  let mut at = at
  let media = []
  let frequency = []
  for rows in self.media_rows[:c] {
    let one = horizon * rows
    media.push(series_at(values, at, horizon, rows))
    frequency.push(series_at(values, at + one, horizon, rows))
    at += 2 * one
  }
  (media, frequency)
}

///|
/// The mean expected KPI of the pooled draws in the `horizon` periods after the data, from what
/// happened in them (MODEL.md "Model comparison"): that of the outcome model (`Built::happened`),
/// then of the model of each mediator kept. Returns `horizon`, or a negative `ERROR_*`.
#export_name("mmm_held_out")
pub fn held_out(horizon : Int32) -> Int32 {
  guard analysis() is Some(run) && horizon >= 1 && run.plan_fits(horizon) else {
    return ERROR_INPUT
  }
  let { b, draws, mediators, n_channels: c, .. } = run
  let values = @wasmio.input_f64s()
  let models = [(b, c), ..kept.map(m => (m.run.built, m.moved_by.length()))]
  let lengths = models.map(m => m.0.happened_length(m.1, horizon))
  let total = lengths.fold(init=0L, (sum, n) => sum + n)
  guard values.length().to_int64() == total else { return ERROR_INPUT }
  let mut at = 0
  let actual = models.mapi((k, m) => {
    let happened = m.0.happened(values, at, m.1, horizon)
    at += lengths[k].to_int()
    happened
  })
  let of_mediators = mediators.mapi((j, mediator) => {
    let its = kept[j].run.built
    let of_model : @post.MediatorActual = {
      controls: its.controls,
      per_capita: its.per_capita,
      actual: actual[1 + j],
    }
    (mediator, of_model)
  })
  let found = @post.held_out(
    draws,
    b.model,
    b.config,
    b.controls,
    actual[0],
    horizon,
    per_capita=b.per_capita,
    mediators=of_mediators,
  ) catch {
    error => return plan_error_code(error)
  }
  written(found)
}
