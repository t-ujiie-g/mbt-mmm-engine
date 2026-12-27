///|
/// From the sources of a project to the model's table (FORMATS.md "Data preparation"; `prepare`
/// in `prepare_reference.py`, whose order of checks it keeps).
pub fn prepare(spec : Spec) -> Prepared raise PrepareError {
  let kpi = the_kpi(spec.sources)
  let (used, covered) = used_sources(spec, kpi)
  for source in used {
    check_source(source, gaps=true)
  }
  let period = period_of(spec, used)
  let starts = covered_starts(covered, period)
  let gaps = kpi_gaps(kpi, starts, period)
  let recorded = recorded_periods(gaps, starts, period)
  if recorded.iter().filter(known => known).count() < MIN_PERIODS {
    raise refuse(TooFewPeriods)
  }
  let kpi_values = finite(
    kpi.name,
    starts,
    to_periods(kpi, starts, period, false),
  ).mapi((t, value) => if recorded[t] { value } else { @double.not_a_number })
  let projects = [Project::{ geo: None, spec, }]
  let kept = []
  let left_out = []
  for channel in spec.channels {
    let series = channel_series(spec, channel, starts, period)
    match describe_channel(spec, channel, starts, series) {
      Some(prepared) => kept.push({ channel, prepared, projects, })
      None => left_out.push(channel.name)
    }
  }
  let mediators = spec.mediators.map(mediator => {
    KeptMediator::new(mediator, projects, kept, starts, period)
  })
  let (channels, mediators, history) = with_history(
    spec, kept, mediators, starts, period,
  )
  let controls = prepare_controls(spec, starts, period)
  assembled(
    spec,
    used,
    starts,
    period,
    history,
    kpi=kpi_values,
    recorded~,
    gaps~,
    channels~,
    controls~,
    mediators~,
    left_out~,
  )
}

///|
/// The table of the series prepared, with what is reported of the sources `used` (FORMATS.md
/// "Data preparation", 10); `history` as `with_history` gives it.
fn assembled(
  spec : Spec,
  used : Array[Source],
  starts : Array[Int32],
  period : Granularity,
  history : Array[(String, Int32)],
  kpi~ : Array[Double],
  recorded~ : Array[Bool],
  gaps~ : Array[(Int32, Int32)],
  channels~ : Array[PreparedChannel],
  controls~ : Array[PreparedControl],
  mediators~ : Array[PreparedMediator],
  left_out~ : Array[String],
) -> Prepared raise PrepareError {
  {
    period,
    periods_per_year: period.periods_per_year(),
    starts,
    kpi,
    recorded,
    gaps,
    channels,
    controls,
    mediators,
    left_out,
    dropped_days: dropped_days(used, starts, period, history),
    spread: spread(used, period),
    overlap_days: overlaps(spec),
  }
}

///|
/// The last source of the name, as a later source of the same name replaces an earlier one.
fn find(sources : Array[Source], name : String) -> Source raise PrepareError {
  for i = sources.length() - 1; i >= 0; i = i - 1 {
    if sources[i].name == name {
      return sources[i]
    }
  }
  raise refuse(UnknownSource, source=name)
}

///|
fn the_kpi(sources : Array[Source]) -> Source raise PrepareError {
  let kpis = sources.filter(source => source.role == Kpi)
  if kpis.length() != 1 {
    raise refuse(NoKpi)
  }
  kpis[0]
}

///|
/// The sources the channels, controls and mediators name, the KPI first, and the groups that bound the
/// kept periods: each source on its own, but the sources summed for one channel and role together.
fn used_sources(
  spec : Spec,
  kpi : Source,
) -> (Array[Source], Array[Array[Source]]) raise PrepareError {
  let used = [kpi]
  let covered = [[kpi]]
  let channels : Array[String] = []
  for channel in spec.channels {
    if channels.contains(channel.name) {
      raise refuse(BadChannel, source=channel.name)
    }
    channels.push(channel.name)
    for sources in channel_sources(spec.sources, channel) {
      if sources.length() > 0 {
        used.push_iter(sources.iter())
        covered.push(sources)
      }
    }
  }
  for control in spec.controls {
    let source = find(spec.sources, control.source)
    if source.role != Control {
      raise refuse(BadSource, source=control.source)
    }
    used.push(source)
    covered.push([source])
  }
  for mediator in spec.mediators {
    let source = mediator_source(spec, mediator)
    used.push(source)
    covered.push([source])
  }
  (used, covered)
}

///|
fn listed(name : String?) -> Array[String] {
  match name {
    Some(name) => [name]
    None => []
  }
}

///|
/// The sources of a channel by role (spend, media, reach, frequency), refused (`BadChannel`)
/// when the roles do not make a channel, a name repeats or a source has another role.
fn channel_sources(
  sources : Array[Source],
  channel : ChannelSpec,
) -> Array[Array[Source]] raise PrepareError {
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
  roles.map(entry => {
    let (names, role) = entry
    let found = []
    for i, name in names {
      if names[:i].contains(name) {
        raise refuse(BadChannel, source=channel.name)
      }
      let source = find(sources, name)
      if source.role != role {
        raise refuse(BadChannel, source=channel.name)
      }
      found.push(source)
    }
    found
  })
}

///|
fn period_of(
  spec : Spec,
  used : Array[Source],
) -> Granularity raise PrepareError {
  if !spec.daily {
    return model_period(used.map(source => source.granularity))
  }
  for source in used {
    if source.granularity != Daily {
      raise refuse(NotDaily, source=source.name)
    }
  }
  Daily
}

///|
/// The first days of the periods every group of sources covers.
fn covered_starts(
  covered : Array[Array[Source]],
  period : Granularity,
) -> Array[Int32] {
  let (from, until) = joined_coverage(covered[0])
  let mut first = from
  let mut end = until
  for sources in covered {
    let (from, until) = joined_coverage(sources)
    if from > first {
      first = from
    }
    if until < end {
      end = until
    }
  }
  if first < end {
    period_starts(first, end, period)
  } else {
    []
  }
}

///|
/// The spend and variable of a channel, one value a period, and the frequency of a
/// reach-and-frequency channel; the spend is 0 for a channel without spend.
priv struct ChannelSeries {
  spend : Array[Double]
  media : Array[Double]
  frequency : Array[Double]?
}

///|
/// The series of a channel on the kept periods.
fn channel_series(
  spec : Spec,
  channel : ChannelSpec,
  starts : Array[Int32],
  period : Granularity,
) -> ChannelSeries raise PrepareError {
  let sources = channel.spend.map(name => find(spec.sources, name))
  let spend = joined(channel.name, sources, starts, period)
  let (media, frequency) = variable_series(spec, channel, starts, period)
  { spend, media, frequency, }
}

///|
/// The variable of a channel in each period, and its frequency for reach and frequency.
fn variable_series(
  spec : Spec,
  channel : ChannelSpec,
  starts : Array[Int32],
  period : Granularity,
) -> (Array[Double], Array[Double]?) raise PrepareError {
  match variable_sources(spec, channel) {
    [[reach], [frequency]] => {
      let (media, times) = reach_and_frequency(reach, frequency, starts, period)
      (media, Some(times))
    }
    [summed, ..] => (joined(channel.name, summed, starts, period), None)
    [] => raise refuse(BadChannel, source=channel.name)
  }
}

///|
/// A channel of the table from its series, with its flags and reports, or `None` when its
/// variable is 0 throughout and it is left out.
fn describe_channel(
  spec : Spec,
  channel : ChannelSpec,
  starts : Array[Int32],
  series : ChannelSeries,
) -> PreparedChannel? raise PrepareError {
  let { spend, media, frequency, } = series
  if media.iter().all(value => value == 0.0) {
    return None
  }
  let paid = channel.spend.length() > 0
  if paid && spend.iter().all(value => value == 0.0) {
    raise refuse(SpendAllZero, source=channel.name)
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
  Some({
    name: channel.name,
    variable: if channel.reach is Some(_) {
      ReachFrequency
    } else {
      MediaVariable
    },
    effect: if paid {
      Roi
    } else {
      Share
    },
    spend,
    media,
    media_history: [],
    frequency,
    frequency_history: None,
    flags: input_flags(spec, channel),
    delivery_without_spend,
    spend_without_delivery,
  })
}

///|
fn input_flags(spec : Spec, channel : ChannelSpec) -> Array[InputFlag] {
  let searched = spec.controls.iter().any(control => control.search_volume)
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
  flags
}

///|
/// The controls on the kept periods: the sources, then the periods entered on a screen.
fn prepare_controls(
  spec : Spec,
  starts : Array[Int32],
  period : Granularity,
) -> Array[PreparedControl] raise PrepareError {
  let controls : Array[PreparedControl] = []
  for control in spec.controls {
    controls.push({
      name: control.source,
      values: control_series(spec, control, starts, period),
    })
  }
  controls.push_iter(interval_controls(spec, starts, period).iter())
  controls
}

///|
fn control_series(
  spec : Spec,
  control : ControlSpec,
  starts : Array[Int32],
  period : Granularity,
) -> Array[Double] raise PrepareError {
  let source = find(spec.sources, control.source)
  let values = to_periods(source, starts, period, control.mean)
  finite(control.source, starts, values)
}

///|
/// The periods entered on a screen, as controls.
fn interval_controls(
  spec : Spec,
  starts : Array[Int32],
  period : Granularity,
) -> Array[PreparedControl] raise PrepareError {
  let controls : Array[PreparedControl] = []
  for interval in spec.intervals {
    let ranges = interval_days(interval.name, interval.ranges)
    controls.push({
      name: interval.name,
      values: interval_variable(ranges, starts, period),
    })
  }
  controls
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
/// The days of each source, once per name, outside the kept periods and before the first day used
/// of it that `history` gives (`with_history`).
fn dropped_days(
  used : Array[Source],
  starts : Array[Int32],
  period : Granularity,
  history : Array[(String, Int32)],
) -> Array[(String, Int32)] {
  let last = period_end(starts[starts.length() - 1], period)
  let dropped_days : Array[(String, Int32)] = []
  for source in used {
    if dropped_days.iter().any(entry => entry.0 == source.name) {
      continue
    }
    let mut first = starts[0]
    for entry in history {
      if entry.0 == source.name && entry.1 < first {
        first = entry.1
      }
    }
    let (from, until) = coverage(source)
    let mut dropped = 0
    for day in from..<until {
      if day < first || day >= last {
        dropped += 1
      }
    }
    dropped_days.push((source.name, dropped))
  }
  dropped_days
}

///|
/// The weekly and monthly sources whose rows are not the model's periods, spread over days.
fn spread(used : Array[Source], period : Granularity) -> Array[String] {
  let spread = []
  for source in used {
    if !aligned(source, period) &&
      source.granularity != Daily &&
      !spread.contains(source.name) {
      spread.push(source.name)
    }
  }
  spread
}

///|
/// Per channel and role, the days two or more of the sources summed cover (only those above 0).
fn overlaps(spec : Spec) -> Array[(String, Role, Int32)] raise PrepareError {
  let overlaps = []
  for channel in spec.channels {
    for entry in [(channel.spend, Spend), (channel.media, Media)] {
      let days = overlap_days(entry.0.map(name => find(spec.sources, name)))
      if days > 0 {
        overlaps.push((channel.name, entry.1, days))
      }
    }
  }
  overlaps
}
