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
test "a source on the model's periods is 0 in the periods after its last row" {
  let monday = days_from_civil(2026, 3, 2)
  let source = weekly("s", Media, monday, [Some(0.1), Some(0.3)])
  let starts = [monday, monday + 7, monday + 14, monday + 21]
  assert_eq(to_periods(source, starts, Weekly, false), [0.1, 0.3, 0.0, 0.0])
}
