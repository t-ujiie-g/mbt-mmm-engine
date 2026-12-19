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
  let golden : DailyWeekdays = @json.from_json(
    @json.parse(@testdata.daily_golden),
  )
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

///|
test "knot_design matches transforms.json within 1e-12" {
  let cases = golden().knot_design
  assert_eq(cases.length(), 4)
  for case_ in cases {
    let design = @transform.knot_design(case_.n_times, case_.n_knots)
    assert_true(rows_match(design, case_.rows))
  }
}

///|
test "each row of knot_design sums to 1" {
  let n_knots = 5
  let weights = @transform.knot_design(23, n_knots)
  for t in 0..<23 {
    let row = FixedArray::makei(n_knots, k => weights[t * n_knots + k])
    assert_true((@num.sum(row) - 1.0).abs() <= 1.0e-15)
  }
}

///|
test "knot_design refuses no knots and more knots than periods" {
  let none = Ok(@transform.knot_design(5, 0)) catch { e => Err(e) }
  assert_true(none is Err(KnotCount(n_times=5, n_knots=0)))
  let many = Ok(@transform.knot_design(5, 6)) catch { e => Err(e) }
  assert_true(many is Err(KnotCount(n_times=5, n_knots=6)))
  assert_eq(@transform.knot_design(5, 5).length(), 25)
}

///|
test "fourier_design matches transforms.json within 1e-12" {
  let cases = golden().fourier_design
  assert_eq(cases.length(), 1)
  for case_ in cases {
    let design = @transform.fourier_design(
      case_.n_times,
      case_.period,
      case_.order,
    )
    assert_true(rows_match(design, case_.rows))
  }
}

///|
test "fourier_design of order 0 has no columns" {
  assert_eq(@transform.fourier_design(10, 52.0, 0).length(), 0)
}

///|
test "fourier_design from a later first period is the tail of a longer design" {
  let whole = @transform.fourier_design(12, 52.0, 2)
  let tail = @transform.fourier_design(4, 52.0, 2, first=8)
  for i in 0..<tail.length() {
    assert_eq(tail[i], whole[8 * 4 + i])
  }
}

///|
test "check_fourier_order allows at most as many seasonal columns as periods" {
  @transform.check_fourier_order(8, 0)
  @transform.check_fourier_order(8, 4)
  @transform.check_fourier_order(9, 4)
  let more = Ok(@transform.check_fourier_order(9, 5)) catch { e => Err(e) }
  assert_true(more is Err(FourierOrder(n_times=9, order=5)))
  let negative = Ok(@transform.check_fourier_order(9, -1)) catch { e => Err(e) }
  assert_true(negative is Err(FourierOrder(n_times=9, order=-1)))
}
