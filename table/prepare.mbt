///|
/// Fewer periods than this after preparation is an input error (MODEL.md "Input errors").
pub const MIN_PERIODS : Int32 = 8

///|
/// The periods of a year of weeks.
pub const WEEKS_PER_YEAR : Double = 52.17857142857143

///|
/// The periods of a year in a model of days (FORMATS.md "Data preparation").
pub const DAYS_PER_YEAR : Double = 365.25

///|
/// The kind of a channel that asks for the volume of search queries among the controls.
pub const SEARCH : String = "search"

///|
/// The kinds of a channel that harvest demand already there: searches for the
/// brand's own name and people who already visited (MODEL.md "Reliability
/// labels"). A channel of one of them has `DemandHarvesting`.
pub let demand_kinds : ReadOnlyArray[String] = ["brand_search", "retargeting"]

///|
/// The first day a source or a period entered on a screen may hold: 1900-01-01
/// (`days_from_civil(MIN_YEAR, 1, 1)`).
pub const FIRST_DAY : Int32 = -25567

///|
/// The last day a source or a period entered on a screen may hold: 2200-12-31
/// (`days_from_civil(MAX_YEAR, 12, 31)`).
pub const LAST_DAY : Int32 = 84370

///|
/// What the rows of a date column are, and the period of the model.
#derive(Eq, Debug)
pub(all) enum Granularity {
  Daily
  Weekly
  Monthly
}

///|
/// The role of a source (FORMATS.md "Column roles").
#derive(Eq, Debug)
pub(all) enum Role {
  Kpi
  Spend
  Media
  Reach
  Frequency
  Control
}

///|
/// One numeric column with the dates of its file: `days` are the first days of the periods of
/// its rows (any order), `values` their cells, `None` for a blank.
pub(all) struct Source {
  name : String
  role : Role
  granularity : Granularity
  days : Array[Int32]
  values : Array[Double?]
}

///|
/// A channel as the project describes it: the names of its sources (FORMATS.md "Channels"),
/// several `spend` or `media` sources being summed, its kind and whether its variable is an
/// outcome it reports.
pub(all) struct ChannelSpec {
  name : String
  spend : Array[String]
  media : Array[String]
  reach : String?
  frequency : String?
  kind : String
  outcome : Bool
}

///|
/// A control: the name of its source, whether it is averaged into periods rather than summed,
/// and whether it is the volume of search queries.
pub(all) struct ControlSpec {
  source : String
  mean : Bool
  search_volume : Bool
}

///|
/// A period entered on a screen: a name and ranges of days, first and last included.
pub(all) struct Interval {
  name : String
  ranges : Array[(Int32, Int32)]
}

///|
/// Everything `prepare` makes a table from.
pub(all) struct Spec {
  sources : Array[Source]
  channels : Array[ChannelSpec]
  controls : Array[ControlSpec]
  intervals : Array[Interval]
  /// The KPI is a count the channels report: every channel has `ReportedKpi`.
  kpi_outcome : Bool
  /// A model of days, for the evaluation of an event: every source must be daily.
  daily : Bool
}

///|
/// How a prepared channel is modelled (MODEL.md "Channels").
#derive(Eq, Debug)
pub(all) enum Variable {
  MediaVariable
  ReachFrequency
}

///|
/// The effect of a prepared channel: an ROI when it has spend, a share otherwise.
#derive(Eq, Debug)
pub(all) enum Effect {
  Roi
  Share
}

///|
/// A flag set from the inputs alone (MODEL.md "Reliability labels").
#derive(Eq, Debug)
pub(all) enum InputFlag {
  ReportedOutcome
  NoSearchVolume
  DemandHarvesting
  ReportedKpi
}

///|
/// A channel of the prepared table, one value a period. `frequency` is set for a
/// reach-and-frequency channel only; the last two list the periods with a variable and no
/// spend, and the reverse.
pub struct PreparedChannel {
  name : String
  variable : Variable
  effect : Effect
  spend : Array[Double]
  media : Array[Double]
  frequency : Array[Double]?
  flags : Array[InputFlag]
  delivery_without_spend : Array[Int32]
  spend_without_delivery : Array[Int32]
}

///|
/// A control of the prepared table: a source, or a period entered on a screen.
pub struct PreparedControl {
  name : String
  values : Array[Double]
}

///|
/// The model's table (FORMATS.md "Data preparation"): the first day of each period, the KPI,
/// the channels and controls, and what was reported: the channels left out, the days of each
/// source outside the kept periods, the sources spread over days, and per channel and role the
/// days covered by two or more of the sources summed (only those above 0).
pub struct Prepared {
  period : Granularity
  periods_per_year : Double
  starts : Array[Int32]
  kpi : Array[Double]
  channels : Array[PreparedChannel]
  controls : Array[PreparedControl]
  left_out : Array[String]
  dropped_days : Array[(String, Int32)]
  spread : Array[String]
  overlap_days : Array[(String, Role, Int32)]
}

///|
/// The kinds of input a table cannot be made from (`KINDS` in `prepare_reference.py`).
#derive(Eq, Debug)
pub(all) enum PrepareKind {
  MixedDates
  DuplicateDate
  BadInterval
  BlankSplitValue
  TooManySplitValues
  NoKpi
  UnknownSource
  BadChannel
  MissingKpi
  MissingControl
  Negative
  ReachWithoutFrequency
  ReachFinerThanPeriod
  ReachOffPeriod
  TooFewPeriods
  SpendAllZero
  BadSource
  TooLarge
  NotDaily
}

///|
/// The name `prepare_reference.py` gives the kind, as FORMATS.md "Data
/// preparation" writes it.
pub fn PrepareKind::name(self : PrepareKind) -> String {
  match self {
    MixedDates => "mixed_dates"
    DuplicateDate => "duplicate_date"
    BadInterval => "bad_interval"
    BlankSplitValue => "blank_split_value"
    TooManySplitValues => "too_many_split_values"
    NoKpi => "no_kpi"
    UnknownSource => "unknown_source"
    BadChannel => "bad_channel"
    MissingKpi => "missing_kpi"
    MissingControl => "missing_control"
    Negative => "negative"
    ReachWithoutFrequency => "reach_without_frequency"
    ReachFinerThanPeriod => "reach_finer_than_period"
    ReachOffPeriod => "reach_off_period"
    TooFewPeriods => "too_few_periods"
    SpendAllZero => "spend_all_zero"
    BadSource => "bad_source"
    TooLarge => "too_large"
    NotDaily => "not_daily"
  }
}

///|
/// An input the table cannot be made from: its kind, the source, channel or interval it
/// concerns (or empty), the first `MAX_REPORTED_ROWS` of the days to show with it and the
/// number of all of them.
pub suberror PrepareError {
  PrepareError(
    PrepareKind,
    source~ : String,
    days~ : Array[Int32],
    count~ : Int32,
  )
}

///|
fn refuse(
  kind : PrepareKind,
  source~ : String = "",
  days~ : Array[Int32] = [],
) -> PrepareError {
  let count = days.length()
  let shown = if count > MAX_REPORTED_ROWS {
    days[:MAX_REPORTED_ROWS].to_owned()
  } else {
    days
  }
  PrepareError(kind, source~, days=shown, count~)
}

///|
/// The kind of the error.
pub fn PrepareError::kind(self : PrepareError) -> PrepareKind {
  match self {
    PrepareError(kind, ..) => kind
  }
}

///|
/// The source, channel or interval the error concerns, or the empty string.
pub fn PrepareError::source(self : PrepareError) -> String {
  match self {
    PrepareError(_, source~, ..) => source
  }
}

///|
/// The first `MAX_REPORTED_ROWS` of the days to show with the error.
pub fn PrepareError::days(self : PrepareError) -> Array[Int32] {
  match self {
    PrepareError(_, days~, ..) => days
  }
}

///|
/// The number of all the days to show with the error, those `days` leaves out included.
pub fn PrepareError::count(self : PrepareError) -> Int32 {
  match self {
    PrepareError(_, count~, ..) => count
  }
}

///|
/// The ranges of a period entered on a screen, in ascending order with overlapping and
/// touching ranges merged; a range that ends before it starts, or that reaches outside
/// `FIRST_DAY` to `LAST_DAY`, is refused (`BadInterval`).
fn interval_days(
  name : String,
  ranges : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] raise PrepareError {
  for range in ranges {
    if range.1 < range.0 || range.0 < FIRST_DAY || range.1 > LAST_DAY {
      raise refuse(BadInterval, source=name, days=[range.0, range.1])
    }
  }
  let sorted = ranges.copy()
  sorted.sort_by((a, b) => {
    if a.0 != b.0 {
      a.0.compare(b.0)
    } else {
      a.1.compare(b.1)
    }
  })
  let merged : Array[(Int32, Int32)] = []
  for range in sorted {
    let last = merged.length() - 1
    if last >= 0 && range.0 <= merged[last].1 + 1 {
      let end = if merged[last].1 > range.1 { merged[last].1 } else { range.1 }
      merged[last] = (merged[last].0, end)
    } else {
      merged.push(range)
    }
  }
  merged
}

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
/// Refuses a source whose arrays cannot be read as rows (`check_shape` in
/// `prepare_reference.py`): no row, `days` and `values` of different lengths, or a day outside
/// `FIRST_DAY` to `LAST_DAY` (`BadSource`), and a value that is not finite (`TooLarge`: a
/// `split` summed past the largest double). A source made from the columns of a file meets none
/// of these; one rebuilt from a stored project may.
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
/// frequency, and for the KPI and a control a blank cell or a date missing inside the source.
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
  match source.role {
    Spend | Media | Reach | Frequency => {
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
    Kpi | Control => {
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
        let kind = if source.role == Kpi { MissingKpi } else { MissingControl }
        raise refuse(kind, source=source.name, days=missing)
      }
    }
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
/// A period entered on a screen as a control: the share of each period's days its merged
/// ranges cover.
fn interval_variable(
  ranges : Array[(Int32, Int32)],
  starts : Array[Int32],
  period : Granularity,
) -> Array[Double] {
  starts.map(start => {
    let end = period_end(start, period)
    let mut inside = 0
    for range in ranges {
      let from = if range.0 > start { range.0 } else { start }
      let until = if range.1 + 1 < end { range.1 + 1 } else { end }
      if until > from {
        inside += until - from
      }
    }
    inside.to_double() / (end - start).to_double()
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

///|
fn listed(name : String?) -> Array[String] {
  match name {
    Some(name) => [name]
    None => []
  }
}

///|
/// From the sources of a project to the model's table (FORMATS.md "Data preparation"; `prepare`
/// in `prepare_reference.py`, whose order of checks it keeps, so that the same input is
/// refused for the same reason).
pub fn prepare(spec : Spec) -> Prepared raise PrepareError {
  let find = (name : String) => {
    for i = spec.sources.length() - 1; i >= 0; i = i - 1 {
      if spec.sources[i].name == name {
        return spec.sources[i]
      }
    }
    raise refuse(UnknownSource, source=name)
  }
  let kpis = spec.sources.filter(source => source.role == Kpi)
  if kpis.length() != 1 {
    raise refuse(NoKpi)
  }
  let kpi = kpis[0]
  let used = [kpi]
  // What bounds the kept periods: each source on its own, but the sources summed for one
  // channel and role together.
  let covered = [[kpi]]
  for channel in spec.channels {
    let has_reach = channel.reach is Some(_)
    if has_reach != (channel.frequency is Some(_)) ||
      (has_reach && channel.media.length() > 0) {
      raise refuse(BadChannel, source=channel.name)
    }
    if !has_reach && channel.media.is_empty() && channel.spend.is_empty() {
      raise refuse(BadChannel, source=channel.name)
    }
    let roles = [
      (channel.spend, Spend),
      (channel.media, Media),
      (listed(channel.reach), Reach),
      (listed(channel.frequency), Frequency),
    ]
    for entry in roles {
      let sources = []
      for i, name in entry.0 {
        if entry.0[:i].contains(name) {
          raise refuse(BadChannel, source=channel.name)
        }
        let source = find(name)
        if source.role != entry.1 {
          raise refuse(BadChannel, source=channel.name)
        }
        sources.push(source)
      }
      if sources.length() > 0 {
        used.push_iter(sources.iter())
        covered.push(sources)
      }
    }
  }
  for control in spec.controls {
    let source = find(control.source)
    if source.role != Control {
      raise refuse(BadSource, source=control.source)
    }
    used.push(source)
    covered.push([source])
  }
  for source in used {
    check_source(source)
  }
  let period = if spec.daily {
    for source in used {
      if source.granularity != Daily {
        raise refuse(NotDaily, source=source.name)
      }
    }
    Daily
  } else {
    model_period(used.map(source => source.granularity))
  }
  let mut first = coverage(used[0]).0
  let mut end = coverage(used[0]).1
  for sources in covered {
    let (from, until) = joined_coverage(sources)
    if from > first {
      first = from
    }
    if until < end {
      end = until
    }
  }
  let starts = if first < end { period_starts(first, end, period) } else { [] }
  if starts.length() < MIN_PERIODS {
    raise refuse(TooFewPeriods)
  }
  let last = period_end(starts[starts.length() - 1], period)
  let kpi_values = finite(
    kpi.name,
    starts,
    to_periods(kpi, starts, period, false),
  )
  let searched = spec.controls.iter().any(control => control.search_volume)
  let channels = []
  let left_out = []
  for channel in spec.channels {
    let spend = joined(channel.name, channel.spend.map(find), starts, period)
    let mut frequency = None
    let mut variable = MediaVariable
    let media = match (channel.reach, channel.frequency, channel.media) {
      (Some(reach), Some(times), _) => {
        let (people, per_person) = reach_and_frequency(
          find(reach),
          find(times),
          starts,
          period,
        )
        frequency = Some(per_person)
        variable = ReachFrequency
        people
      }
      _ if channel.media.length() > 0 =>
        joined(channel.name, channel.media.map(find), starts, period)
      _ => spend
    }
    if media.iter().all(value => value == 0.0) {
      left_out.push(channel.name)
      continue
    }
    let paid = channel.spend.length() > 0
    if paid && spend.iter().all(value => value == 0.0) {
      raise refuse(SpendAllZero, source=channel.name)
    }
    let flags = []
    if channel.outcome {
      flags.push(ReportedOutcome)
    }
    if channel.kind == SEARCH && !searched {
      flags.push(NoSearchVolume)
    }
    if demand_kinds.contains(channel.kind) {
      flags.push(DemandHarvesting)
    }
    if spec.kpi_outcome {
      flags.push(ReportedKpi)
    }
    let delivery_without_spend = []
    let spend_without_delivery = []
    if paid {
      for i, start in starts {
        if media[i] > 0.0 && spend[i] == 0.0 {
          delivery_without_spend.push(start)
        }
        if spend[i] > 0.0 && media[i] == 0.0 {
          spend_without_delivery.push(start)
        }
      }
    }
    channels.push({
      name: channel.name,
      variable,
      effect: if paid {
        Roi
      } else {
        Share
      },
      spend,
      media,
      frequency,
      flags,
      delivery_without_spend,
      spend_without_delivery,
    })
  }
  let controls : Array[PreparedControl] = []
  for control in spec.controls {
    let values = to_periods(find(control.source), starts, period, control.mean)
    controls.push({
      name: control.source,
      values: finite(control.source, starts, values),
    })
  }
  for interval in spec.intervals {
    let ranges = interval_days(interval.name, interval.ranges)
    controls.push({
      name: interval.name,
      values: interval_variable(ranges, starts, period),
    })
  }
  let dropped_days : Array[(String, Int32)] = []
  for source in used {
    if dropped_days.iter().any(entry => entry.0 == source.name) {
      continue
    }
    let (from, until) = coverage(source)
    let mut dropped = 0
    for day in from..<until {
      if day < starts[0] || day >= last {
        dropped += 1
      }
    }
    dropped_days.push((source.name, dropped))
  }
  let spread = []
  for source in used {
    if !aligned(source, period) &&
      source.granularity != Daily &&
      !spread.contains(source.name) {
      spread.push(source.name)
    }
  }
  let overlaps = []
  for channel in spec.channels {
    for entry in [(channel.spend, Spend), (channel.media, Media)] {
      let days = overlap_days(entry.0.map(find))
      if days > 0 {
        overlaps.push((channel.name, entry.1, days))
      }
    }
  }
  {
    period,
    periods_per_year: match period {
      Monthly => 12.0
      Weekly => WEEKS_PER_YEAR
      Daily => DAYS_PER_YEAR
    },
    starts,
    kpi: kpi_values,
    channels,
    controls,
    left_out,
    dropped_days,
    spread,
    overlap_days: overlaps,
  }
}
