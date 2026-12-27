///|
/// A KPI by day with a value on `days`, and None on `blank`.
fn daily_kpi(days : Array[Int32], blank : Array[Int32]) -> Source {
  {
    name: "sales",
    role: Kpi,
    granularity: Daily,
    days,
    values: days.map(day => if blank.contains(day) { None } else { Some(1.0) }),
  }
}

///|
/// The Mondays from day 4, the first after 1970-01-01.
fn mondays(count : Int32) -> Array[Int32] {
  Array::makei(count, i => 4 + 7 * i)
}

///|
test "missing_runs joins blanks and missing dates that touch, up to the last row" {
  let kpi = daily_kpi([0, 1, 4, 5, 9, 10], [4, 10])
  let runs = missing_runs(kpi.days, kpi.values, Daily).map(run => {
    (run.first(), run.end())
  })
  // 2 and 3 have no row, 4 is blank; 6 to 8 have no row; 10 is the last row.
  assert_eq(runs, [(2, 5), (6, 9), (10, 11)])
}

///|
test "missing_days names the runs shorter than a gap, all of them without gaps" {
  let days = [0, 13, 14, 29]
  let values : Array[Double?] = [Some(1.0), Some(1.0), Some(1.0), Some(1.0)]
  // 1 to 12 are 12 days, 15 to 28 are 14.
  assert_eq(missing_days(days, values, Daily, gaps=true), [1])
  assert_eq(missing_days(days, values, Daily, gaps=false), [1, 15])
}

///|
test "kpi_gaps are cut to the kept periods, and those outside are left out" {
  let gap_of = (from : Int32, until : Int32) => {
    let days = Array::makei(200, i => i).filter(day => {
      day < from || day >= until
    })
    daily_kpi(days, [])
  }
  // Three weeks from day 4 up to day 25.
  let starts = mondays(3)
  let gaps = (from : Int32, until : Int32) => {
    kpi_gaps(gap_of(from, until), starts, Weekly)
  }
  assert_eq(gaps(8, 22), [(8, 21)])
  assert_eq(gaps(1, 15), [(4, 14)])
  assert_eq(gaps(24, 60), [(24, 24)])
  assert_eq(gaps(25, 60), [])
  assert_eq(kpi_gaps(gap_of(1, 20), [25], Weekly), [])
  assert_eq(kpi_gaps(gap_of(1, 25), [25], Weekly), [])
  assert_eq(kpi_gaps(gap_of(1, 26), [25], Weekly), [(25, 25)])
  assert_eq(kpi_gaps(gap_of(1, 26), [], Weekly), [])
}

///|
test "a period has a record unless one of its days is in a gap" {
  let starts = mondays(4)
  let recorded = (gaps : Array[(Int32, Int32)]) => {
    recorded_periods(gaps, starts, Weekly)
  }
  assert_eq(recorded([]), [true, true, true, true])
  assert_eq(recorded([(10, 24)]), [false, false, false, true])
  assert_eq(recorded([(11, 25)]), [true, false, false, false])
}
