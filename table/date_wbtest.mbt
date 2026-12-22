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

///|
test "the calendar counts from 1970-01-01, a Thursday" {
  assert_eq(days_from_civil(1970, 1, 1), 0)
  assert_eq(civil_from_days(-1), (1969, 12, 31))
  assert_eq(weekday(0), 3)
  assert_eq(weekday(-4), 6)
  assert_eq(weekday(4), 0)
  assert_eq(format_day(0), "1970-01-01")
  assert_eq(format_day(days_from_civil(5, 3, 7)), "0005-03-07")
  for day in -800000..<120000 {
    let (y, m, d) = civil_from_days(day)
    assert_eq(days_from_civil(y, m, d), day)
  }
}

///|
#derive(FromJson)
priv struct CalendarCase {
  day : Int32
  year : Int32
  month : Int32
  day_of_month : Int32
  weekday : Int32
  days_in_month : Int32
  text : String
}

///|
#derive(FromJson)
priv struct CalendarGolden {
  calendar : Array[CalendarCase]
}

///|
test "the calendar gives every case of text.json" {
  let golden : CalendarGolden = @json.from_json(
    @json.parse(@testdata.text_golden),
  )
  for case in golden.calendar {
    assert_eq(
      civil_from_days(case.day),
      (case.year, case.month, case.day_of_month),
    )
    assert_eq(
      days_from_civil(case.year, case.month, case.day_of_month),
      case.day,
    )
    assert_eq(weekday(case.day), case.weekday)
    // The month of the day has `days_in_month` days: its last day is that many days after its
    // first, and the next day starts a month.
    let first = days_from_civil(case.year, case.month, 1)
    let last = first + case.days_in_month - 1
    assert_eq(
      civil_from_days(last),
      (case.year, case.month, case.days_in_month),
    )
    assert_eq(civil_from_days(last + 1).2, 1)
    assert_eq(format_day(case.day), case.text)
  }
}
