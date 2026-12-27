// Where a source has no value, and the gaps in the record of the KPI (FORMATS.md "Data
// preparation", 7).

///|
/// From this many days in a row without a KPI, its periods have no record; fewer are refused
/// (`MissingKpi`).
pub const MIN_GAP_DAYS : Int32 = 14

///|
/// Days in a row without a value: each blank row and each range of missing dates as its first day
/// and the day after its last.
priv struct MissingRun(Array[(Int32, Int32)])

///|
/// The days inside a source without a value (`_missing_runs` in `prepare_reference.py`), from its
/// rows in ascending order; blank rows and missing dates that touch are one run.
fn missing_runs(
  days : Array[Int32],
  values : Array[Double?],
  granularity : Granularity,
) -> Array[MissingRun] {
  let runs : Array[MissingRun] = []
  let add = (first : Int32, end : Int32) => {
    let last = runs.length() - 1
    if last >= 0 && runs[last].end() == first {
      runs[last].0.push((first, end))
    } else {
      runs.push(MissingRun([(first, end)]))
    }
  }
  for i, day in days {
    let end = period_end(day, granularity)
    if values[i] is None {
      add(day, end)
    }
    if i + 1 < days.length() && days[i + 1] > end {
      add(end, days[i + 1])
    }
  }
  runs
}

///|
/// The first day of the run.
fn MissingRun::first(self : MissingRun) -> Int32 {
  self.0[0].0
}

///|
/// The day after the last of the run.
fn MissingRun::end(self : MissingRun) -> Int32 {
  self.0[self.0.length() - 1].1
}

///|
/// Whether the run is long enough for its periods to have no record.
fn MissingRun::is_gap(self : MissingRun) -> Bool {
  self.end() - self.first() >= MIN_GAP_DAYS
}

///|
/// The first days of the blank rows and ranges of missing dates to refuse; with `gaps`, those too
/// short for a gap in the record.
fn missing_days(
  days : Array[Int32],
  values : Array[Double?],
  granularity : Granularity,
  gaps~ : Bool,
) -> Array[Int32] {
  let missing = []
  for run in missing_runs(days, values, granularity) {
    if !(gaps && run.is_gap()) {
      missing.push_iter(run.0.iter().map(span => span.0))
    }
  }
  missing
}

///|
/// The first and last day of each gap in the record of the KPI that reach into the kept periods,
/// cut to them.
fn kpi_gaps(
  kpi : Source,
  starts : Array[Int32],
  period : Granularity,
) -> Array[(Int32, Int32)] {
  guard starts.length() > 0 else { return [] }
  let (days, values) = sorted_rows(kpi)
  let first = starts[0]
  let end = period_end(starts[starts.length() - 1], period)
  missing_runs(days, values, kpi.granularity)
  .filter(run => run.is_gap() && run.end() > first && run.first() < end)
  .map(run => {
    let from = if run.first() > first { run.first() } else { first }
    let until = if run.end() < end { run.end() } else { end }
    (from, until - 1)
  })
}

///|
/// Whether each period has a record of the KPI: none of its days is in a gap.
fn recorded_periods(
  gaps : Array[(Int32, Int32)],
  starts : Array[Int32],
  period : Granularity,
) -> Array[Bool] {
  starts.map(start => {
    let end = period_end(start, period)
    !gaps.iter().any(gap => gap.0 < end && start <= gap.1)
  })
}
