///|
/// What the rows of a date column are, and the period of the model.
#derive(Eq, Debug)
pub(all) enum Granularity {
  Daily
  Weekly
  Monthly
}

///|
/// The periods of a year of weeks.
pub const WEEKS_PER_YEAR : Double = 52.17857142857143

///|
/// The periods of a year in a model of days (FORMATS.md "Data preparation").
pub const DAYS_PER_YEAR : Double = 365.25

///|
/// The periods of a year in a model of months.
pub const MONTHS_PER_YEAR : Double = 12.0

///|
/// The periods of a year in a model of this period (`PERIODS_PER_YEAR` in `prepare_reference.py`).
fn Granularity::periods_per_year(self : Granularity) -> Double {
  match self {
    Daily => DAYS_PER_YEAR
    Weekly => WEEKS_PER_YEAR
    Monthly => MONTHS_PER_YEAR
  }
}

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
    Weekly => start + DAYS_PER_WEEK
    Monthly => next_month(start)
  }
}

///|
/// The period of the model: the coarsest among the sources, never finer than a week.
fn model_period(granularities : Array[Granularity]) -> Granularity {
  if granularities.contains(Monthly) {
    Monthly
  } else {
    Weekly
  }
}

///|
/// The first days of the periods that lie wholly within the days `first` to `end - 1`.
fn period_starts(
  first : Int32,
  end : Int32,
  period : Granularity,
) -> Array[Int32] {
  let mut start = period_start(first, period)
  if start < first {
    start = period_end(start, period)
  }
  let starts = []
  while period_end(start, period) <= end {
    starts.push(start)
    start = period_end(start, period)
  }
  starts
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
/// What the rows of a date column are: months when every row is a month, weeks when two or more
/// distinct days are all whole weeks apart, days otherwise; months mixed with days are refused
/// (`MixedDates`). The user can override the answer.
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
    if (distinct[i] - distinct[i - 1]) % DAYS_PER_WEEK != 0 {
      return Daily
    }
  }
  Weekly
}
