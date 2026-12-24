///|
/// The rows of a source in ascending order of their days, equal days kept in file order.
fn sorted_rows(source : Source) -> (Array[Int32], Array[Double?]) {
  let order = Array::makei(source.days.length(), i => i)
  order.sort_by((a, b) => {
    let by_day = source.days[a].compare(source.days[b])
    if by_day != 0 {
      by_day
    } else {
      a.compare(b)
    }
  })
  (order.map(i => source.days[i]), order.map(i => source.values[i]))
}

///|
/// Refuses a source whose arrays cannot be read as rows, or with a day outside `FIRST_DAY` to
/// `LAST_DAY` (`BadSource`), or a value that is not finite (`TooLarge`) (`check_shape` in
/// `prepare_reference.py`). Only a source rebuilt from a stored project can fail here.
fn check_shape(source : Source) -> Unit raise PrepareError {
  if source.days.length() == 0 || source.days.length() != source.values.length() {
    raise refuse(BadSource, source=source.name)
  }
  let outside = source.days.filter(day => day < FIRST_DAY || day > LAST_DAY)
  if outside.length() > 0 {
    raise refuse(BadSource, source=source.name, days=outside)
  }
  let infinite = []
  for i, day in source.days {
    if source.values[i] is Some(value) && !value.is_finite() {
      infinite.push(day)
    }
  }
  if infinite.length() > 0 {
    raise refuse(TooLarge, source=source.name, days=infinite)
  }
}

///|
/// Refuses a source the table cannot use (`check_source` in `prepare_reference.py`): the shape
/// `check_shape` checks, rows of overlapping periods, a negative spend, variable, reach or
/// frequency, for the KPI and a control a blank cell or a date missing inside the source, and for a
/// mediator all of these.
fn check_source(source : Source) -> Unit raise PrepareError {
  check_shape(source)
  let (days, values) = sorted_rows(source)
  let overlapping = []
  for i in 1..<days.length() {
    if days[i] < period_end(days[i - 1], source.granularity) {
      overlapping.push(days[i])
    }
  }
  if overlapping.length() > 0 {
    raise refuse(DuplicateDate, source=source.name, days=overlapping)
  }
  if !(source.role is (Kpi | Control)) {
    let negative = []
    for i, day in days {
      if values[i] is Some(value) && value < 0.0 {
        negative.push(day)
      }
    }
    if negative.length() > 0 {
      raise refuse(Negative, source=source.name, days=negative)
    }
  }
  guard source.role.missing() is Some(kind) else { return }
  let missing = []
  for i, day in days {
    if values[i] is None {
      missing.push(day)
    }
  }
  for i in 1..<days.length() {
    let end = period_end(days[i - 1], source.granularity)
    if days[i] > end {
      missing.push(end)
    }
  }
  if missing.length() > 0 {
    missing.sort()
    raise refuse(kind, source=source.name, days=missing)
  }
}

///|
/// The refusal of a blank or a missing date in a source of the role, or `None` where it is zero
/// activity (FORMATS.md "Data preparation", 7).
fn Role::missing(self : Role) -> PrepareKind? {
  match self {
    Kpi => Some(MissingKpi)
    Control => Some(MissingControl)
    Mediator => Some(MissingMediator)
    Spend | Media | Reach | Frequency => None
  }
}

///|
/// Whether every row of the source is one period of the model already.
fn aligned(source : Source, period : Granularity) -> Bool {
  if source.granularity != period {
    return false
  }
  for day in source.days {
    if day != period_start(day, period) {
      return false
    }
  }
  true
}

///|
/// A checked source put on days: its first day and one value a day up to the last day of its
/// last row. A weekly or monthly value is spread evenly over its days, or with `mean` given to
/// each of them; a blank and a missing date are 0.
fn daily(source : Source, mean : Bool) -> (Int32, Array[Double]) {
  let (days, values) = sorted_rows(source)
  let granularity = source.granularity
  let first = days[0]
  let out = Array::make(
    period_end(days[days.length() - 1], granularity) - first,
    0.0,
  )
  for i, start in days {
    guard values[i] is Some(value) else { continue }
    let end = period_end(start, granularity)
    let share = if mean || granularity == Daily {
      value
    } else {
      value / (end - start).to_double()
    }
    for day in start..<end {
      out[day - first] = share
    }
  }
  (first, out)
}

///|
/// The value of a checked source in each period: the sum of its days, or their mean. A source
/// whose rows are the model's periods already gives its values untouched. Days the source does
/// not cover count 0 (one of several sources summed for a channel covers part of the periods).
fn to_periods(
  source : Source,
  starts : Array[Int32],
  period : Granularity,
  mean : Bool,
) -> Array[Double] {
  if aligned(source, period) {
    let (days, values) = sorted_rows(source)
    let out = []
    let mut row = 0
    for start in starts {
      while row < days.length() && days[row] < start {
        row += 1
      }
      let value = if row < days.length() && days[row] == start {
        values[row].unwrap_or(0.0)
      } else {
        0.0
      }
      out.push(value)
    }
    return out
  }
  let (first, per_day) = daily(source, mean)
  let covered = first + per_day.length()
  starts.map(start => {
    let end = period_end(start, period)
    let mut total = 0.0
    let from = if start > first { start } else { first }
    let until = if end < covered { end } else { covered }
    for day in from..<until {
      total += per_day[day - first]
    }
    if mean {
      total / (end - start).to_double()
    } else {
      total
    }
  })
}

///|
/// The values of a source in the periods, refused (`TooLarge`) where a sum passed the largest
/// double.
fn finite(
  name : String,
  starts : Array[Int32],
  values : Array[Double],
) -> Array[Double] raise PrepareError {
  let infinite = []
  for i, start in starts {
    if !values[i].is_finite() {
      infinite.push(start)
    }
  }
  if infinite.length() > 0 {
    raise refuse(TooLarge, source=name, days=infinite)
  }
  values
}

///|
/// The first day a source covers and the day after the last.
fn coverage(source : Source) -> (Int32, Int32) {
  let mut first = source.days[0]
  let mut last = source.days[0]
  for day in source.days {
    if day < first {
      first = day
    }
    if day > last {
      last = day
    }
  }
  (first, period_end(last, source.granularity))
}

///|
/// The days several sources summed for one channel cover together: from the first day of any
/// of them to the day after the last.
fn joined_coverage(sources : Array[Source]) -> (Int32, Int32) {
  let mut first = coverage(sources[0]).0
  let mut end = coverage(sources[0]).1
  for source in sources {
    let (from, until) = coverage(source)
    if from < first {
      first = from
    }
    if until > end {
      end = until
    }
  }
  (first, end)
}

///|
/// The number of days that two or more of `sources` cover.
fn overlap_days(sources : Array[Source]) -> Int32 {
  if sources.length() < 2 {
    return 0
  }
  let (first, end) = joined_coverage(sources)
  let count = Array::make(end - first, 0)
  for source in sources {
    let (from, until) = coverage(source)
    for day in from..<until {
      count[day - first] += 1
    }
  }
  count.iter().filter(n => n > 1).count()
}

///|
/// The sum of several sources of one channel and role in each period, in their order; a
/// period's sum past the largest double is refused (`TooLarge`) with the channel's name.
fn joined(
  name : String,
  sources : Array[Source],
  starts : Array[Int32],
  period : Granularity,
) -> Array[Double] raise PrepareError {
  let total = Array::make(starts.length(), 0.0)
  for source in sources {
    let values = finite(
      source.name,
      starts,
      to_periods(source, starts, period, false),
    )
    for i, value in values {
      total[i] = total[i] + value
    }
  }
  finite(name, starts, total)
}

///|
/// The reach and frequency of a channel in each period, taken as they are: both sources must
/// have the model's period already, and the frequency is above 0 exactly where the reach is.
fn reach_and_frequency(
  reach : Source,
  frequency : Source,
  starts : Array[Int32],
  period : Granularity,
) -> (Array[Double], Array[Double]) raise PrepareError {
  for source in [reach, frequency] {
    if source.granularity != period {
      raise refuse(ReachFinerThanPeriod, source=source.name)
    }
    if !aligned(source, period) {
      let off = source.days.filter(day => day != period_start(day, period))
      raise refuse(ReachOffPeriod, source=source.name, days=off)
    }
  }
  let people = to_periods(reach, starts, period, false)
  let times = to_periods(frequency, starts, period, false)
  let unpaired = []
  for i, start in starts {
    if (people[i] > 0.0) != (times[i] > 0.0) {
      unpaired.push(start)
    }
  }
  if unpaired.length() > 0 {
    raise refuse(ReachWithoutFrequency, source=reach.name, days=unpaired)
  }
  (people, times)
}
