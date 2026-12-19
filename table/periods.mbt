///|
fn week_start(day : Int32) -> Int32 {
  day - weekday(day)
}

///|
fn month_start(day : Int32) -> Int32 {
  let (year, month, _) = civil_from_days(day)
  days_from_civil(year, month, 1)
}

///|
fn next_month(first : Int32) -> Int32 {
  let (year, month, _) = civil_from_days(first)
  if month == 12 {
    days_from_civil(year + 1, 1, 1)
  } else {
    days_from_civil(year, month + 1, 1)
  }
}

///|
/// The first day of the period of the given granularity that holds the day.
fn period_start(day : Int32, period : Granularity) -> Int32 {
  match period {
    Daily => day
    Weekly => week_start(day)
    Monthly => month_start(day)
  }
}

///|
/// The day after the last day of the period that starts on `start`.
fn period_end(start : Int32, granularity : Granularity) -> Int32 {
  match granularity {
    Daily => start + 1
    Weekly => start + 7
    Monthly => next_month(start)
  }
}

///|
/// The days in ascending order, without repeats.
fn distinct_sorted(days : Array[Int32]) -> Array[Int32] {
  let sorted = days.copy()
  sorted.sort()
  let out = []
  for day in sorted {
    if out.length() == 0 || out[out.length() - 1] != day {
      out.push(day)
    }
  }
  out
}

///|
/// What the rows of a date column are, from what `read_date` gave for each row: months when
/// every row is a month; weeks when there are at least two distinct dates and every step
/// between them is a multiple of 7 days; days otherwise. A column that mixes months and days is
/// refused (`MixedDates`). The user can override the answer.
pub fn detect_granularity(
  kinds : Array[DateKind],
  days : Array[Int32],
) -> Granularity raise PrepareError {
  let mut months = 0
  for kind in kinds {
    if kind == Month {
      months += 1
    }
  }
  if months == kinds.length() && months > 0 {
    return Monthly
  }
  if months > 0 {
    raise refuse(MixedDates)
  }
  let distinct = distinct_sorted(days)
  if distinct.length() < 2 {
    return Daily
  }
  for i in 1..<distinct.length() {
    if (distinct[i] - distinct[i - 1]) % 7 != 0 {
      return Daily
    }
  }
  Weekly
}
