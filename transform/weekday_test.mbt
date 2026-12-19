///|
#derive(FromJson)
priv struct WeekdayCase {
  n_times : Int32
  first_weekday : Int32
  start : Int32
  columns : Array[Array[Double]]
}

///|
#derive(FromJson)
priv struct DailyWeekdays {
  weekday_design : Array[WeekdayCase]
}

///|
test "weekday_design matches the reference" {
  let golden : DailyWeekdays = @json.from_json(@json.parse(daily_golden))
  for case in golden.weekday_design {
    let design = @transform.weekday_design(
      case.n_times,
      case.first_weekday,
      first=case.start,
    )
    let n_columns = @transform.weekday_columns(case.first_weekday)
    assert_eq(case.columns.length(), n_columns)
    assert_eq(design.length(), case.n_times * n_columns)
    for j in 0..<n_columns {
      for t in 0..<case.n_times {
        assert_eq(design[t * n_columns + j], case.columns[j][t])
      }
    }
  }
}

///|
test "every period but a Monday has exactly one weekday" {
  let design = @transform.weekday_design(21, 4)
  for t in 0..<21 {
    let mut ones = 0.0
    for j in 0..<6 {
      ones += design[t * 6 + j]
    }
    assert_eq(ones, if (4 + t) % 7 == 0 { 0.0 } else { 1.0 })
  }
}

///|
test "no weekday columns without a first weekday" {
  assert_eq(@transform.weekday_design(10, @transform.NO_WEEKDAY).length(), 0)
  assert_eq(@transform.weekday_columns(@transform.NO_WEEKDAY), 0)
  assert_eq(@transform.weekday_columns(0), @transform.WEEKDAYS - 1)
}

///|
test "check_first_weekday refuses a day out of range" {
  for w in [-1, 0, 6] {
    @transform.check_first_weekday(w)
  }
  let below = Ok(@transform.check_first_weekday(-2)) catch { e => Err(e) }
  assert_true(below is Err(FirstWeekday(first_weekday=-2)))
  let above = Ok(@transform.check_first_weekday(7)) catch { e => Err(e) }
  assert_true(above is Err(FirstWeekday(first_weekday=7)))
}
