// Checks of the data before a model is built, for the messages of a page (MODEL.md
// "Reliability labels", "Recurring peaks of the KPI").

///|
/// Takes the KPI and writes the runs of the year in which it rises every year
/// (MODEL.md "Recurring peaks of the KPI"), 2 f64s each: first bin, bins.
/// Returns the number of f64s, or `ERROR_INPUT`.
#export_name("mmm_recurring_peaks")
pub fn recurring_peaks(periods_per_year : Double) -> Int32 {
  guard is_year(periods_per_year) else { return ERROR_INPUT }
  let kpi = @wasmio.input_f64s()
  let out : Array[Double] = []
  for run in @reliability.recurring_peaks(kpi, periods_per_year) {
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
  written([@reliability.calendar_share(x, periods_per_year)])
}

///|
/// Takes the KPI then each control, `n_times` f64s each, and writes per control
/// its correlation with the KPI and 1 when it is mostly the KPI again, else 0
/// (`kpi_like_controls`). Returns their number, or `ERROR_INPUT`.
#export_name("mmm_control_correlations")
pub fn control_correlations(n_times : Int32) -> Int32 {
  let values = @wasmio.input_f64s()
  guard n_times >= 2 &&
    values.length() >= n_times &&
    values.length() % n_times == 0 else {
    return ERROR_INPUT
  }
  let series = (j : Int32) => {
    FixedArray::makei(n_times, t => values[j * n_times + t])
  }
  let kpi = series(0)
  let controls = Array::makei(values.length() / n_times - 1, k => series(k + 1))
  let r = @reliability.control_correlations(kpi, controls)
  let like = @reliability.kpi_like_controls(kpi, controls)
  let out = []
  for k, v in r {
    out.push(v)
    out.push(if like.contains(k) { 1.0 } else { 0.0 })
  }
  written(FixedArray::from_array(out))
}
