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
/// The days from 0 to 199 but those of each range, a first day and the day after its last.
fn kpi_without(lost : Array[(Int32, Int32)]) -> Source {
  let days = Array::makei(200, i => i).filter(day => {
    !lost.iter().any(range => range.0 <= day && day < range.1)
  })
  daily_kpi(days, [])
}

///|
test "missing_days names the days outside the gaps" {
  let days = [0, 13, 14, 29]
  let values : Array[Double?] = [Some(1.0), Some(1.0), Some(1.0), Some(1.0)]
  // 1 to 12 and 15 to 28 have no row.
  assert_eq(missing_days(days, values, Daily, []), [1, 15])
  assert_eq(missing_days(days, values, Daily, [(15, 28)]), [1])
  assert_eq(missing_days(days, values, Daily, [(15, 27)]), [1, 28])
  assert_eq(missing_days(days, values, Daily, [(16, 28)]), [1, 15])
  assert_eq(missing_days(days, values, Daily, [(15, 20), (21, 24)]), [1, 25])
}

///|
test "a gap is the part that every record lacks, from MIN_GAP_DAYS on" {
  let gaps = (lost : Array[Array[(Int32, Int32)]]) => {
    kpi_gaps(lost.map(ranges => kpi_without(ranges)))
  }
  assert_eq(gaps([[(1, 14), (20, 34)]]), [(20, 33)])
  assert_eq(gaps([[(10, 30), (50, 64)], [(12, 40), (45, 70)]]), [
    (12, 29),
    (50, 63),
  ])
  assert_eq(gaps([[(10, 30)], [(17, 40)]]), [])
  assert_eq(gaps([[(10, 60)], [(10, 25), (26, 60)]]), [(10, 24), (26, 59)])
  assert_eq(gaps([[(10, 60)], []]), [])
}

///|
test "the gaps of a record are cut to the kept periods, and a period has none of their days" {
  let starts = mondays(12)
  let end = 4 + 7 * 12
  let record = (gaps : Array[(Int32, Int32)]) => {
    let { recorded, gaps, } = Record::new(gaps, starts, Weekly)
    let lost = []
    for i, known in recorded {
      if !known {
        lost.push(i)
      }
    }
    (lost, gaps)
  }
  assert_eq(record([]), ([], []))
  assert_eq(record([(8, 21)]), ([0, 1, 2], [(8, 21)]))
  assert_eq(record([(11, 24)]), ([1, 2], [(11, 24)]))
  assert_eq(record([(-20, 4)]), ([0], [(4, 4)]))
  assert_eq(record([(-20, 3)]), ([], []))
  assert_eq(record([(end - 1, 200)]), ([11], [(end - 1, end - 1)]))
  assert_eq(record([(end, 200)]), ([], []))
}

///|
test "a record needs MIN_PERIODS periods, and there is none without periods" {
  let few = (starts : Array[Int32]) => {
    try {
      ignore(Record::new([(4, 17)], starts, Weekly))
      false
    } catch {
      PrepareError(kind, ..) => kind is TooFewPeriods
    }
  }
  assert_true(few(mondays(MIN_PERIODS + 1)))
  assert_false(few(mondays(MIN_PERIODS + 2)))
  assert_true(few([]))
}
