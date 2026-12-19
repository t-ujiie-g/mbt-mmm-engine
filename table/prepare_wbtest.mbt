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
