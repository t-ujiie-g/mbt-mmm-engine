// Checks of the data before a model is built, for the messages of a page (MODEL.md
// "Reliability labels", "Recurring peaks of the KPI"). A value that is not a number is a period
// without a record of the KPI.

///|
/// Which periods of a series have a record.
fn periods_known(series : FixedArray[Double]) -> FixedArray[Bool] {
  series.map(value => !value.is_nan())
}

///|
/// Takes the KPI and writes the runs of the year in which it rises every year
/// (MODEL.md "Recurring peaks of the KPI"), 2 f64s each: first bin, bins.
/// Returns the number of f64s, or `ERROR_INPUT`.
#export_name("mmm_recurring_peaks")
pub fn recurring_peaks(periods_per_year : Double) -> Int32 {
  guard is_year(periods_per_year) else { return ERROR_INPUT }
  let kpi = @wasmio.input_f64s()
  let out : Array[Double] = []
  let recorded = periods_known(kpi)
  for run in @reliability.recurring_peaks(kpi, periods_per_year, recorded~) {
    out.push(run.first.to_double())
    out.push(run.length.to_double())
  }
  written(FixedArray::from_array(out))
}

///|
/// Takes a series and writes how much of it repeats with the calendar (MODEL.md
/// "Reliability labels", `calendar_share`). Returns 1, or `ERROR_INPUT`.
#export_name("mmm_calendar_share")
pub fn calendar_share(periods_per_year : Double) -> Int32 {
  guard is_year(periods_per_year) else { return ERROR_INPUT }
  let x = @wasmio.input_f64s()
  let recorded = periods_known(x)
  written([@reliability.calendar_share(x, periods_per_year, recorded~)])
}

///|
/// Takes the KPI then the variable of each channel, `n_times` f64s each, and writes per channel its
/// calendar share, its season correlation with the KPI and 1 when they raise `seasonal_overlap`, else 0
/// (`season_overlaps`). Returns their number, or `ERROR_INPUT`.
#export_name("mmm_season_overlaps")
pub fn season_overlaps(n_times : Int32, periods_per_year : Double) -> Int32 {
  guard is_year(periods_per_year) else { return ERROR_INPUT }
  guard input_series(n_times) is Some((kpi, variables)) else {
    return ERROR_INPUT
  }
  let out = []
  let seasons = @reliability.season_overlaps(
    kpi,
    variables,
    periods_per_year,
    recorded=periods_known(kpi),
  )
  for season in seasons {
    out.push(season.calendar_share)
    out.push(season.correlation)
    out.push(if season.overlaps { 1.0 } else { 0.0 })
  }
  written(FixedArray::from_array(out))
}

///|
/// The input as series of `n_times` f64s: the KPI and those after it; none
/// when it does not divide into them.
fn input_series(
  n_times : Int32,
) -> (FixedArray[Double], Array[FixedArray[Double]])? {
  let values = @wasmio.input_f64s()
  guard n_times >= 2 &&
    values.length() >= n_times &&
    values.length() % n_times == 0 else {
    return None
  }
  let series = (j : Int32) => {
    FixedArray::makei(n_times, t => values[j * n_times + t])
  }
  Some(
    (series(0), Array::makei(values.length() / n_times - 1, k => series(k + 1))),
  )
}

///|
/// Takes the KPI then each control, `n_times` f64s each, and writes per control
/// its correlation with the KPI and 1 when it is mostly the KPI again, else 0
/// (`kpi_like_controls`). Returns their number, or `ERROR_INPUT`.
#export_name("mmm_control_correlations")
pub fn control_correlations(n_times : Int32) -> Int32 {
  guard input_series(n_times) is Some((kpi, controls)) else {
    return ERROR_INPUT
  }
  let recorded = periods_known(kpi)
  let controls = controls.map(series => @num.select(series, recorded))
  let kpi = @num.select(kpi, recorded)
  let r = @reliability.control_correlations(kpi, controls)
  let like = @reliability.kpi_like_controls(kpi, controls)
  let out = []
  for k, v in r {
    out.push(v)
    out.push(if like.contains(k) { 1.0 } else { 0.0 })
  }
  written(FixedArray::from_array(out))
}
