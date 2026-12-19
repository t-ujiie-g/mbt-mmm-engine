///|
test "is_leap_year and days_in_month follow the Gregorian calendar" {
  assert_true(is_leap_year(2024))
  assert_false(is_leap_year(2026))
  assert_false(is_leap_year(1900))
  assert_true(is_leap_year(2000))
  assert_eq(days_in_month(2024, 2), 29)
  assert_eq(days_in_month(1900, 2), 28)
  for month in [4, 6, 9, 11] {
    assert_eq(days_in_month(2026, month), 30)
  }
  for month in [1, 3, 5, 7, 8, 10, 12] {
    assert_eq(days_in_month(2026, month), 31)
  }
}

///|
test "civil_from_days gives the last day of each month" {
  for month in 1..<=12 {
    let last = days_in_month(2026, month)
    let day = days_from_civil(2026, month, last)
    assert_eq(civil_from_days(day), (2026, month, last))
    assert_eq(civil_from_days(day + 1).2, 1)
  }
  assert_eq(civil_from_days(days_from_civil(2024, 2, 29)), (2024, 2, 29))
}

///|
test "FIRST_DAY and LAST_DAY are the first and last days of the years a date may have" {
  assert_eq(FIRST_DAY, days_from_civil(MIN_YEAR, 1, 1))
  assert_eq(LAST_DAY, days_from_civil(MAX_YEAR, 12, 31))
}
