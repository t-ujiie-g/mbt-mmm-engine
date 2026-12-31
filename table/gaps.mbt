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
/// The days inside a source without a value (`missing_runs` in `prepare_reference.py`), from its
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
/// The first and last day of each gap in the record of the KPI, given as a source per geo: the days
/// that every one of them lacks, `MIN_GAP_DAYS` or more in a row.
fn kpi_gaps(kpis : Array[Source]) -> Array[(Int32, Int32)] {
  let long = (run : (Int32, Int32)) => run.1 - run.0 >= MIN_GAP_DAYS
  // Only the long runs of each, so that many short ones cost no time.
  let runs_of = (kpi : Source) => {
    let (days, values) = sorted_rows(kpi)
    missing_runs(days, values, kpi.granularity)
    .map(run => (run.first(), run.end()))
    .filter(long)
  }
  let mut common = runs_of(kpis[0])
  for kpi in kpis[1:] {
    common = overlaps_of(common, runs_of(kpi))
  }
  common.filter(long).map(run => (run.0, run.1 - 1))
}

///|
/// What two lists of ranges, each a first day and the day after the last, have in common.
fn overlaps_of(
  a : Array[(Int32, Int32)],
  b : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] {
  let out = []
  for x in a {
    for y in b {
      let first = if x.0 > y.0 { x.0 } else { y.0 }
      let end = if x.1 < y.1 { x.1 } else { y.1 }
      if first < end {
        out.push((first, end))
      }
    }
  }
  out
}

///|
/// The first day outside `gaps`, which ascend, of each blank row and range of missing dates.
fn missing_days(
  days : Array[Int32],
  values : Array[Double?],
  granularity : Granularity,
  gaps : Array[(Int32, Int32)],
) -> Array[Int32] {
  missing_runs(days, values, granularity)
  .iter()
  .flat_map(run => run.0.iter())
  .filter_map(span => {
    let day = gaps
      .iter()
      .fold(init=span.0, (day, gap) => {
        if gap.0 <= day && day <= gap.1 {
          gap.1 + 1
        } else {
          day
        }
      })
    if day < span.1 {
      Some(day)
    } else {
      None
    }
  })
  .to_array()
}

///|
/// The record of the KPI in the kept periods: whether each has one, that is none of its days is in
/// a gap, and the gaps cut to them.
priv struct Record {
  recorded : Array[Bool]
  gaps : Array[(Int32, Int32)]
}

///|
/// The record that `gaps` leave, refused with fewer than `MIN_PERIODS` periods.
fn Record::new(
  gaps : Array[(Int32, Int32)],
  starts : Array[Int32],
  period : Granularity,
) -> Record raise PrepareError {
  let kept = starts.map(start => (start, period_end(start, period)))
  let recorded = kept.map(days => {
    !gaps.iter().any(gap => gap.0 < days.1 && days.0 <= gap.1)
  })
  if recorded.iter().filter(known => known).count() < MIN_PERIODS {
    raise refuse(TooFewPeriods)
  }
  let whole = [(kept[0].0, kept[kept.length() - 1].1)]
  let gaps = overlaps_of(gaps.map(gap => (gap.0, gap.1 + 1)), whole)
  { recorded, gaps: gaps.map(gap => (gap.0, gap.1 - 1)), }
}

///|
/// `kpi`, a value per period, not a number where there is no record.
fn Record::known(self : Record, kpi : Array[Double]) -> Array[Double] {
  kpi.mapi((t, value) => {
    if self.recorded[t] {
      value
    } else {
      @double.not_a_number
    }
  })
}
