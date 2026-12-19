///|
fn weekly(
  name : String,
  role : Role,
  first : Int32,
  values : Array[Double?],
) -> Source {
  {
    name,
    role,
    granularity: Weekly,
    days: Array::makei(values.length(), i => first + 7 * i),
    values,
  }
}

///|
test "interval_days sorts by first day, then merges what overlaps or touches" {
  assert_eq(interval_days("x", [(1, 10), (3, 4)]), [(1, 10)])
  assert_eq(interval_days("x", [(1, 10), (2, 4)]), [(1, 10)])
  assert_eq(interval_days("x", [(4, 5), (1, 3)]), [(1, 5)])
  assert_eq(interval_days("x", [(5, 6), (1, 3)]), [(1, 3), (5, 6)])
  assert_eq(interval_days("x", [(1, 4), (1, 2)]), [(1, 4)])
  assert_eq(interval_days("x", [(7, 7), (7, 7)]), [(7, 7)])
  assert_eq(interval_days("x", []), [])
}

///|
test "interval_variable counts the days of a period a range covers" {
  let monday = days_from_civil(2026, 3, 2)
  let starts = [monday, monday + 7]
  assert_eq(interval_variable([(monday, monday)], starts, Weekly), [
    1.0 / 7.0,
    0.0,
  ])
  assert_eq(interval_variable([(monday - 3, monday - 1)], starts, Weekly), [
    0.0, 0.0,
  ])
  assert_eq(interval_variable([(monday + 6, monday + 7)], starts, Weekly), [
    1.0 / 7.0,
    1.0 / 7.0,
  ])
  assert_eq(interval_variable([(monday, monday + 20)], starts, Weekly), [
    1.0, 1.0,
  ])
}

///|
test "check_source finds rows of one period at the very start" {
  let monday = days_from_civil(2026, 3, 2)
  let source = weekly("s", Spend, monday, [Some(1.0), Some(2.0), Some(3.0)])
  let twice = { ..source, days: [monday, monday, monday + 7], }
  let refused = try {
    check_source(twice)
    None
  } catch {
    e => Some(e)
  }
  guard refused is Some(error) else { fail("two rows of one week") }
  assert_eq((error.kind(), error.days()), (DuplicateDate, [monday]))
}

///|
test "a source on the model's periods is taken to the bit, and a missing week is 0" {
  let monday = days_from_civil(2026, 3, 2)
  let source = weekly("s", Media, monday, [Some(0.1), Some(0.3), Some(3.3)])
  let starts = [monday, monday + 7, monday + 14]
  assert_eq(to_periods(source, starts, Weekly, false), [0.1, 0.3, 3.3])
  let gap = { ..source, days: [monday, monday + 14, monday + 21], }
  assert_eq(to_periods(gap, starts, Weekly, false), [0.1, 0.0, 0.3])
}

///|
test "a weekly control averaged into months keeps its value" {
  let first = days_from_civil(2026, 1, 5)
  let source = weekly("c", Control, first, Array::make(9, Some(4.0)))
  let starts = [days_from_civil(2026, 2, 1)]
  assert_eq(to_periods(source, starts, Monthly, true), [4.0])
  assert_true(
    (to_periods(source, starts, Monthly, false)[0] - 16.0).abs() < 1.0e-12,
  )
}

///|
test "coverage reads a source of one row" {
  let monday = days_from_civil(2026, 3, 2)
  assert_eq(
    coverage(weekly("s", Spend, monday, [Some(1.0)])),
    (monday, monday + 7),
  )
  assert_eq(
    coverage({
      ..weekly("s", Spend, monday, [Some(1.0), Some(2.0)]),
      days: [monday + 7, monday],
    }),
    (monday, monday + 14),
  )
}

///|
test "next_month goes from December to January" {
  assert_eq(
    next_month(days_from_civil(2026, 12, 1)),
    days_from_civil(2027, 1, 1),
  )
  assert_eq(
    next_month(days_from_civil(2026, 2, 1)),
    days_from_civil(2026, 3, 1),
  )
}

///|
test "check_source finds a week missing after the first row of the sales" {
  let monday = days_from_civil(2026, 3, 2)
  let sales = {
    ..weekly("sales", Kpi, monday, [Some(1.0), Some(2.0), Some(3.0)]),
    days: [monday, monday + 14, monday + 21],
  }
  let refused = try {
    check_source(sales)
    None
  } catch {
    e => Some(e)
  }
  guard refused is Some(error) else { fail("a week is missing") }
  assert_eq((error.kind(), error.days()), (MissingKpi, [monday + 7]))
}

///|
/// The kind, source, days and count of the error `check`, or `None` when it raises none.
fn refusal(
  check : () -> Unit raise PrepareError,
) -> (PrepareKind, String, Array[Int32], Int32)? {
  check() catch {
    e => return Some((e.kind(), e.source(), e.days(), e.count()))
  }
  None
}

///|
test "FIRST_DAY and LAST_DAY are the first and last days of the years a date may have" {
  assert_eq(FIRST_DAY, days_from_civil(MIN_YEAR, 1, 1))
  assert_eq(LAST_DAY, days_from_civil(MAX_YEAR, 12, 31))
}

///|
test "check_shape refuses arrays that are not rows and values that are not finite" {
  let monday = days_from_civil(2026, 3, 2)
  let good = weekly("s", Spend, monday, [Some(1.0), None])
  check_shape(good)
  check_shape({ ..good, days: [FIRST_DAY, LAST_DAY], })
  let cases : Array[(Source, PrepareKind, Array[Int32])] = [
    ({ ..good, days: [], values: [], }, BadSource, []),
    ({ ..good, values: [Some(1.0)], }, BadSource, []),
    ({ ..good, values: [Some(1.0), None, None], }, BadSource, []),
    (
      { ..good, days: [LAST_DAY + 1, FIRST_DAY - 1], },
      BadSource,
      [LAST_DAY + 1, FIRST_DAY - 1],
    ),
    (
      { ..good, days: [2147483647, -2147483648], },
      BadSource,
      [2147483647, -2147483648],
    ),
    ({ ..good, values: [Some(@double.infinity), None], }, TooLarge, [monday]),
    (
      { ..good, values: [Some(1.0), Some(@double.not_a_number)], },
      TooLarge,
      [monday + 7],
    ),
  ]
  for case in cases {
    let (source, kind, days) = case
    assert_eq(
      refusal(() => check_source(source)),
      Some((kind, "s", days, days.length())),
    )
  }
}

///|
test "finite refuses the periods whose sum passed the largest double" {
  let starts = [7, 14, 21]
  assert_eq(finite("s", starts, [1.0, 2.0, 3.0]), [1.0, 2.0, 3.0])
  let got = refusal(() => {
    let _ = finite("s", starts, [@double.infinity, 2.0, @double.neg_infinity])
  })
  assert_eq(got, Some((TooLarge, "s", [7, 21], 2)))
}

///|
test "an error keeps the first MAX_REPORTED_ROWS days and counts them all" {
  let days = Array::makei(MAX_REPORTED_ROWS + 5, i => i)
  let error = refuse(MissingKpi, source="sales", days~)
  assert_eq(error.days(), days[:MAX_REPORTED_ROWS].to_owned())
  assert_eq(error.count(), MAX_REPORTED_ROWS + 5)
  let exact = Array::makei(MAX_REPORTED_ROWS, i => i)
  assert_eq(refuse(MissingKpi, days=exact).days(), exact)
  assert_eq(refuse(NoKpi).count(), 0)
}

///|
test "interval_days refuses a range outside FIRST_DAY to LAST_DAY, without overflow" {
  assert_eq(interval_days("x", [(FIRST_DAY, LAST_DAY)]), [(FIRST_DAY, LAST_DAY)])
  let outside : Array[(Int32, Int32)] = [
    (FIRST_DAY - 1, FIRST_DAY),
    (LAST_DAY, LAST_DAY + 1),
    (0, 2147483647),
  ]
  for range in outside {
    assert_eq(
      refusal(() => {
        let _ = interval_days("sale", [(5, 6), range])
      }),
      Some((BadInterval, "sale", [range.0, range.1], 2)),
    )
  }
}

///|
test "period_start of each granularity" {
  let thursday = days_from_civil(2026, 1, 8)
  assert_eq(period_start(thursday, Daily), thursday)
  assert_eq(period_start(thursday, Weekly), days_from_civil(2026, 1, 5))
  assert_eq(period_start(thursday, Monthly), days_from_civil(2026, 1, 1))
}

///|
test "a source on the model's periods is 0 in the periods after its last row" {
  let monday = days_from_civil(2026, 3, 2)
  let source = weekly("s", Media, monday, [Some(0.1), Some(0.3)])
  let starts = [monday, monday + 7, monday + 14, monday + 21]
  assert_eq(to_periods(source, starts, Weekly, false), [0.1, 0.3, 0.0, 0.0])
}
