///|
#derive(FromJson)
priv struct SourceJson {
  name : String
  role : String
  granularity : String
  days : Array[Int32]
  values : Array[Json]
}

///|
#derive(FromJson)
priv struct ChannelJson {
  name : String
  spend : Array[String]
  media : Array[String]
  reach : Json
  frequency : Json
  kind : String
  outcome : Bool
}

///|
#derive(FromJson)
priv struct ControlJson {
  source : String
  mean : Bool
  search_volume : Bool
}

///|
#derive(FromJson)
priv struct MediatorJson {
  source : String
  moved_by : Json
}

///|
#derive(FromJson)
priv struct IntervalJson {
  name : String
  ranges : Array[Array[Int32]]
}

///|
#derive(FromJson)
priv struct SpecJson {
  sources : Array[SourceJson]
  channels : Array[ChannelJson]
  controls : Array[ControlJson]
  mediators : Array[MediatorJson]?
  intervals : Array[IntervalJson]
  kpi_outcome : Bool
  daily : Bool?
}

///|
#derive(FromJson)
priv struct PreparedChannelJson {
  name : String
  variable : String
  effect : String
  spend : Array[Double]
  media : Array[Double]
  media_history : Array[Double]
  frequency : Json
  frequency_history : Json
  flags : Array[String]
  delivery_without_spend : Array[Int32]
  spend_without_delivery : Array[Int32]
}

///|
#derive(FromJson)
priv struct PreparedControlJson {
  name : String
  values : Array[Double]
}

///|
#derive(FromJson)
priv struct PreparedMediatorJson {
  name : String
  values : Array[Double]
  history : Array[Double]
  moved_by : Array[String]
}

///|
#derive(FromJson)
priv struct PreparedJson {
  period : String
  periods_per_year : Double
  starts : Array[Int32]
  kpi : Array[Json]
  recorded : Array[Bool]
  gaps : Array[(Int32, Int32)]
  channels : Array[PreparedChannelJson]
  controls : Array[PreparedControlJson]
  mediators : Array[PreparedMediatorJson]
  left_out : Array[String]
  dropped_days : Map[String, Int32]
  spread : Array[String]
  overlap_days : Array[OverlapJson]
}

///|
#derive(FromJson)
priv struct OverlapJson {
  channel : String
  role : String
  days : Int32
}

///|
#derive(FromJson)
priv struct TableCase {
  spec : SpecJson
  table : PreparedJson
}

///|
#derive(FromJson)
priv struct ErrorCase {
  spec : SpecJson
  error : String
  source : String
  days : Array[Int32]
  count : Int32
}

///|
#derive(FromJson)
priv struct PrepareGolden {
  min_periods : Int32
  min_gap_days : Int32
  max_split_channels : Int32
  tables : Map[String, TableCase]
  errors : Map[String, ErrorCase]
  max_split_values : Int32
  splits : Array[Json]
  split_lists : Array[Json]
  granularities : Array[Json]
}

///|
fn prepare_cases() -> PrepareGolden raise {
  @json.from_json(@json.parse(@testdata.prepare_golden))
}

///|
/// A JSON string, or `None` for anything else (`null`, a missing key).
fn string_or_none(json : Json?) -> String? {
  match json {
    Some(String(text)) => Some(text)
    _ => None
  }
}

///|
/// A JSON number, or `None` for anything else (`null`).
fn number_or_none(json : Json) -> Double? {
  match json {
    Number(x, ..) => Some(x)
    _ => None
  }
}

///|
/// A JSON array of numbers, or `None` for anything else (`null`, a missing key).
fn numbers_or_none(json : Json?) -> Array[Double]? {
  match json {
    Some(Array(items)) => Some(items.map(x => number_or_none(x).unwrap_or(0.0)))
    _ => None
  }
}

///|
fn ints(json : Json?) -> Array[Int32] {
  match json {
    Some(Array(items)) =>
      items.map(x => number_or_none(x).unwrap_or(0.0).to_int())
    _ => []
  }
}

///|
fn strings(json : Json?) -> Array[String] {
  match json {
    Some(Array(items)) => items.map(x => string_or_none(Some(x)).unwrap_or(""))
    _ => []
  }
}

///|
fn granularity_of(name : String) -> @table.Granularity {
  match name {
    "day" => Daily
    "week" => Weekly
    _ => Monthly
  }
}

///|
fn role_of(name : String) -> @table.Role {
  match name {
    "kpi" => Kpi
    "spend" => Spend
    "media" => Media
    "reach" => Reach
    "frequency" => Frequency
    "mediator" => Mediator
    _ => Control
  }
}

///|
fn spec_of(json : SpecJson) -> @table.Spec {
  {
    sources: json.sources.map(s => {
      name: s.name,
      role: role_of(s.role),
      granularity: granularity_of(s.granularity),
      days: s.days,
      values: s.values.map(number_or_none),
    }),
    channels: json.channels.map(c => {
      name: c.name,
      spend: c.spend,
      media: c.media,
      reach: string_or_none(Some(c.reach)),
      frequency: string_or_none(Some(c.frequency)),
      kind: c.kind,
      outcome: c.outcome,
    }),
    controls: json.controls.map(c => {
      source: c.source,
      mean: c.mean,
      search_volume: c.search_volume,
    }),
    mediators: json.mediators
    .unwrap_or([])
    .map(m => {
      source: m.source,
      moved_by: if m.moved_by is Array(_) {
        Some(strings(Some(m.moved_by)))
      } else {
        None
      },
    }),
    intervals: json.intervals.map(i => {
      name: i.name,
      ranges: i.ranges.map(r => (r[0], r[1])),
    }),
    kpi_outcome: json.kpi_outcome,
    daily: json.daily.unwrap_or(false),
  }
}

///|
/// Whether two series agree within 1e-12 relative (COMMANDS.md, `prepare.json`).
fn close(got : Array[Double], want : Array[Double]) -> Bool {
  got.length() == want.length() &&
  got.mapi((i, x) => @num.within(x, want[i], 1.0e-12)).iter().all(ok => ok)
}

///|
fn flag_name(flag : @table.InputFlag) -> String {
  match flag {
    ReportedOutcome => "reported_outcome"
    NoSearchVolume => "no_search_volume"
    DemandHarvesting => "demand_harvesting"
    ReportedKpi => "reported_kpi"
  }
}

///|
/// Checks a table against the reference's: exact but for the series, within 1e-12.
fn check_table(
  name : String,
  got : @table.Prepared,
  want : PreparedJson,
) -> Unit raise {
  assert_eq(got.period, granularity_of(want.period))
  assert_eq(got.periods_per_year, want.periods_per_year)
  assert_eq(got.starts, want.starts)
  let known = got.kpi.map(value => {
    if value.is_nan() {
      None
    } else {
      Some(value)
    }
  })
  let want_kpi = want.kpi.map(number_or_none)
  assert_eq(known.map(value => value is None), want_kpi.map(v => v is None))
  assert_true(
    close(known.filter_map(value => value), want_kpi.filter_map(value => value)),
    msg="\{name}: kpi",
  )
  assert_eq(got.recorded, want.recorded)
  assert_eq(got.gaps, want.gaps)
  assert_eq(got.left_out, want.left_out)
  assert_eq(got.spread, want.spread)
  assert_eq(got.dropped_days, want.dropped_days.to_array())
  assert_eq(
    got.overlap_days,
    want.overlap_days.map(o => (o.channel, role_of(o.role), o.days)),
  )
  assert_eq(got.channels.length(), want.channels.length())
  for i, channel in got.channels {
    let expected = want.channels[i]
    assert_eq(channel.name, expected.name)
    assert_eq(
      channel.variable,
      if expected.variable == "reach_frequency" {
        ReachFrequency
      } else {
        MediaVariable
      },
    )
    assert_eq(
      channel.effect,
      if expected.effect == "roi" {
        Roi
      } else {
        Share
      },
    )
    assert_true(close(channel.spend, expected.spend), msg="\{name}: spend")
    assert_true(close(channel.media, expected.media), msg="\{name}: media")
    assert_true(
      close(channel.media_history, expected.media_history),
      msg="\{name}: media_history",
    )
    for
      pair in [
        (channel.frequency, expected.frequency),
        (channel.frequency_history, expected.frequency_history),
      ] {
      match (pair.0, numbers_or_none(Some(pair.1))) {
        (Some(got), Some(want)) => assert_true(close(got, want))
        (None, None) => ()
        _ => fail("\{name}: frequency")
      }
    }
    assert_eq(channel.flags.map(flag_name), expected.flags)
    assert_eq(channel.delivery_without_spend, expected.delivery_without_spend)
    assert_eq(channel.spend_without_delivery, expected.spend_without_delivery)
  }
  assert_eq(got.controls.length(), want.controls.length())
  for i, control in got.controls {
    assert_eq(control.name, want.controls[i].name)
    assert_true(
      close(control.values, want.controls[i].values),
      msg=control.name,
    )
  }
  assert_eq(got.mediators.length(), want.mediators.length())
  for j, mediator in got.mediators {
    let expected = want.mediators[j]
    assert_eq(mediator.name, expected.name)
    assert_eq(mediator.moved_by, expected.moved_by)
    assert_true(close(mediator.values, expected.values), msg=expected.name)
    assert_true(close(mediator.history, expected.history), msg=expected.name)
  }
}

///|
test "prepare makes the tables of prepare.json" {
  let golden = prepare_cases()
  assert_eq(golden.tables.length(), 8)
  for name, case in golden.tables {
    check_table(name, @table.prepare(spec_of(case.spec)), case.table)
  }
}

///|
test "prepare refuses every case of prepare.json for its reason, naming the source and days" {
  let golden = prepare_cases()
  assert_eq(golden.errors.length(), 47)
  for name, case in golden.errors {
    let refused : @table.PrepareError? = try {
      let _ = @table.prepare(spec_of(case.spec))
      None
    } catch {
      e => Some(e)
    }
    guard refused is Some(error) else { fail("\{name} was not refused") }
    assert_eq(error.kind().name(), case.error)
    assert_eq(error.source(), case.source)
    assert_eq(error.days(), case.days)
    assert_eq(error.count(), case.count)
  }
}

///|
test "split_sum gives the series of prepare.json" {
  for case in prepare_cases().splits {
    guard case is Object(c) else { fail("malformed case") }
    let values = match c.get("values") {
      Some(Array(items)) => items.map(number_or_none)
      _ => []
    }
    let groups = match c.get("groups") {
      Some(Array(pairs)) =>
        pairs.map(pair => {
          let both = strings(Some(pair))
          (both[0], both[1])
        })
      _ => []
    }
    let got = Ok(
      {
        let keys = @table.group_keys(strings(c.get("keys")), groups)
        @table.split_sum(ints(c.get("days")), keys, values)
      },
    ) catch {
      e => Err(e)
    }
    match (got, string_or_none(c.get("error"))) {
      (Ok((names, days, series)), None) => {
        assert_eq(names, strings(c.get("names")))
        assert_eq(days, ints(c.get("sorted_days")))
        let want = match c.get("series") {
          Some(Array(rows)) =>
            rows.map(row => numbers_or_none(Some(row)).unwrap_or([]))
          _ => []
        }
        assert_eq(series, want)
      }
      (Err(PrepareError(kind, ..)), Some(error)) =>
        assert_eq(kind.name(), error)
      _ => fail("a split was not read as prepare.json says")
    }
  }
}

///|
test "detect_granularity gives the granularity of prepare.json" {
  for case in prepare_cases().granularities {
    guard case is Object(c) else { fail("malformed case") }
    let kinds : Array[@table.DateKind] = strings(c.get("kinds")).map(kind => {
      if kind == "month" {
        Month
      } else {
        Day
      }
    })
    let got = Ok(@table.detect_granularity(kinds, ints(c.get("days")))) catch {
      e => Err(e)
    }
    match
      (
        got,
        string_or_none(c.get("granularity")),
        string_or_none(c.get("error")),
      ) {
      (Ok(granularity), Some(want), _) =>
        assert_eq(granularity, granularity_of(want))
      (Err(PrepareError(kind, ..)), _, Some(error)) =>
        assert_eq(kind.name(), error)
      _ => fail("a date column was not read as prepare.json says")
    }
  }
}

///|
test "the constants of prepare.json are the package's" {
  let golden = prepare_cases()
  assert_eq(golden.min_periods, @table.MIN_PERIODS)
  assert_eq(golden.min_gap_days, @table.MIN_GAP_DAYS)
  assert_eq(golden.max_split_channels, @table.MAX_SPLIT_CHANNELS)
  assert_eq((@table.MIN_PERIODS, @table.MAX_SPLIT_CHANNELS), (8, 50))
  assert_eq(@table.WEEKS_PER_YEAR, 365.25 / 7.0)
  assert_eq(@table.DAYS_PER_YEAR, 365.25)
  assert_eq(@table.MONTHS_PER_YEAR, 12.0)
  assert_eq(@table.SEARCH, "search")
  assert_eq(@table.demand_kinds.length(), 2)
  assert_true(@table.demand_kinds.contains("brand_search"))
  assert_true(@table.demand_kinds.contains("retargeting"))
}

///|
/// Weekly sources from 2026-03-02: sales of `weeks` weeks, a spend from week `from` to `until`
/// used by two channels.
fn weeks_spec(weeks : Int32, from : Int32, until : Int32) -> @table.Spec raise {
  let monday = day_of("2026-03-02")
  let rows = (first : Int32, last : Int32) => {
    Array::makei(last - first, i => monday + 7 * (first + i))
  }
  {
    sources: [
      {
        name: "spend",
        role: Spend,
        granularity: Weekly,
        days: rows(from, until),
        values: Array::makei(until - from, i => Some((i % 3 + 1).to_double())),
      },
      {
        name: "sales",
        role: Kpi,
        granularity: Weekly,
        days: rows(0, weeks),
        values: Array::makei(weeks, i => Some((i + 10).to_double())),
      },
    ],
    channels: [
      {
        name: "tv",
        spend: ["spend"],
        media: [],
        reach: None,
        frequency: None,
        kind: "tv",
        outcome: false,
      },
      {
        name: "tv again",
        spend: ["spend"],
        media: [],
        reach: None,
        frequency: None,
        kind: "tv",
        outcome: false,
      },
    ],
    controls: [],
    mediators: [],
    intervals: [],
    kpi_outcome: false,
    daily: false,
  }
}

///|
test "prepare keeps the periods every source covers, eight at least" {
  let monday = day_of("2026-03-02")
  let table = @table.prepare(weeks_spec(14, 3, 11))
  assert_eq(table.starts, Array::makei(8, i => monday + 7 * (i + 3)))
  assert_eq(table.kpi[0], 13.0)
  assert_eq(table.dropped_days, [("sales", 42), ("spend", 0)])
  assert_eq(table.channels[0].media, table.channels[0].spend)
  assert_eq(table.channels[1].spend, table.channels[0].spend)
  let seven_weeks = weeks_spec(14, 3, 10)
  let short = try {
    let _ = @table.prepare(seven_weeks)
    None
  } catch {
    e => Some(e)
  }
  guard short is Some(error) else { fail("seven weeks are too few") }
  assert_eq(error.kind(), TooFewPeriods)
  assert_eq((error.source(), error.days()), ("", []))
}

///|
test "detect_granularity reads one month, two weeks and an uneven step" {
  let day = day_of("2026-06-01")
  let months : Array[@table.DateKind] = [Month]
  assert_eq(@table.detect_granularity(months, [day]), Monthly)
  let days : Array[@table.DateKind] = [Day, Day, Day]
  assert_eq(@table.detect_granularity(days, [day, day + 7, day + 14]), Weekly)
  assert_eq(@table.detect_granularity([Day, Day], [day + 7, day]), Weekly)
  assert_eq(@table.detect_granularity(days, [day, day + 3, day + 10]), Daily)
  assert_eq(@table.detect_granularity(days, [day, day + 7, day + 10]), Daily)
}

///|
test "split_sum refuses arrays of different lengths" {
  let lengths : Array[(Array[Int32], Array[String], Array[Double?])] = [
    ([1, 2], ["a"], [Some(1.0), Some(2.0)]),
    ([1], ["a"], [Some(1.0), Some(2.0)]),
  ]
  for case in lengths {
    let (days, keys, values) = case
    let got = try {
      let _ = @table.split_sum(days, keys, values)
      None
    } catch {
      e => Some(e.kind())
    }
    assert_eq(got, Some(BadSource))
  }
}

///|
test "a source spread for two channels is reported once" {
  let months = Array::makei(10, m => day_of("2026-\{m + 1}"))
  let monday = day_of("2025-12-29")
  let spec = weeks_spec(14, 3, 11)
  let spend : @table.Source = {
    name: "spend",
    role: Spend,
    granularity: Weekly,
    days: Array::makei(45, i => monday + 7 * i),
    values: Array::makei(45, i => Some((i % 4).to_double())),
  }
  let sales : @table.Source = {
    name: "sales",
    role: Kpi,
    granularity: Monthly,
    days: months,
    values: months.map(_ => Some(100.0)),
  }
  let table = @table.prepare({ ..spec, sources: [spend, sales], })
  assert_eq(table.period, Monthly)
  assert_eq(table.channels.length(), 2)
  assert_eq(table.spread, ["spend"])
  assert_eq(table.dropped_days.map(entry => entry.0), ["sales", "spend"])
}

///|
test "split_values lists each value of prepare.json with its total" {
  for case in prepare_cases().split_lists {
    guard case is Object(c) else { fail("malformed case") }
    let values = match c.get("values") {
      Some(Array(items)) => items.map(number_or_none)
      _ => []
    }
    let got = Ok(@table.split_values(strings(c.get("keys")), values)) catch {
      e => Err(e)
    }
    match (got, string_or_none(c.get("error"))) {
      (Ok((names, totals)), None) => {
        assert_eq(names, strings(c.get("names")))
        assert_eq(Some(totals), numbers_or_none(c.get("totals")))
      }
      (Err(PrepareError(kind, ..)), Some(error)) =>
        assert_eq(kind.name(), error)
      _ => fail("a column of names was not listed as prepare.json says")
    }
  }
  assert_eq(prepare_cases().max_split_values, @table.MAX_SPLIT_VALUES)
}

///|
test "group_keys puts several values in one channel, the first pair of a value counting" {
  let keys = ["検索_ブランド", "検索_一般", "GDN", "その他"]
  let groups = [
    ("検索_ブランド", "Google 検索"),
    ("検索_一般", "Google 検索"),
    ("GDN", "Google ディスプレイ"),
    ("GDN", "使われない"),
  ]
  assert_eq(@table.group_keys(keys, groups), [
    "Google 検索", "Google 検索", "Google ディスプレイ", "その他",
  ])
  assert_eq(@table.group_keys(keys, []), keys)
  let refused = try {
    let _ = @table.group_keys(keys, [("GDN", "")])
    None
  } catch {
    e => Some(e)
  }
  guard refused is Some(PrepareError(BlankSplitValue, ..)) else {
    fail("a blank channel name is refused")
  }
  let mismatched = try {
    let _ = @table.split_values(["a"], [])
    None
  } catch {
    e => Some(e)
  }
  guard mismatched is Some(PrepareError(BadSource, ..)) else {
    fail("lists of different lengths are refused")
  }
}

///|
test "PrepareKind::name gives the name of every kind as prepare_reference.py does" {
  let kinds : Array[(@table.PrepareKind, String)] = [
    (MixedDates, "mixed_dates"),
    (DuplicateDate, "duplicate_date"),
    (BadInterval, "bad_interval"),
    (BlankSplitValue, "blank_split_value"),
    (TooManySplitValues, "too_many_split_values"),
    (NoKpi, "no_kpi"),
    (UnknownSource, "unknown_source"),
    (BadChannel, "bad_channel"),
    (MissingKpi, "missing_kpi"),
    (MissingControl, "missing_control"),
    (Negative, "negative"),
    (ReachWithoutFrequency, "reach_without_frequency"),
    (ReachFinerThanPeriod, "reach_finer_than_period"),
    (ReachOffPeriod, "reach_off_period"),
    (TooFewPeriods, "too_few_periods"),
    (SpendAllZero, "spend_all_zero"),
    (BadSource, "bad_source"),
    (TooLarge, "too_large"),
  ]
  for entry in kinds {
    assert_eq(entry.0.name(), entry.1)
  }
}

///|
test "prepare makes a table of the KPI alone" {
  let spec = weeks_spec(9, 0, 9)
  let table = @table.prepare({
    ..spec,
    sources: [spec.sources[1]],
    channels: [],
  })
  let monday = day_of("2026-03-02")
  assert_eq(table.starts, Array::makei(9, i => monday + 7 * i))
  assert_eq(table.kpi, Array::makei(9, i => (i + 10).to_double()))
  assert_eq(table.channels.length(), 0)
  assert_eq(table.dropped_days, [("sales", 0)])
}

///|
/// A monthly KPI of ten months from January of `year`, and one channel of the spend `spend`.
fn monthly_kpi_spec(year : Int32, spend : @table.Source) -> @table.Spec raise {
  let months = Array::makei(10, m => day_of("\{year}-\{m + 1}"))
  let sales : @table.Source = {
    name: "sales",
    role: Kpi,
    granularity: Monthly,
    days: months,
    values: months.map(_ => Some(100.0)),
  }
  let spec = weeks_spec(14, 3, 11)
  { ..spec, sources: [spend, sales], channels: [spec.channels[0]], }
}

///|
test "prepare spreads a weekly spend dated before 1970 over the days of each month" {
  let monday = day_of("1968-12-30")
  let spend : @table.Source = {
    name: "spend",
    role: Spend,
    granularity: Weekly,
    days: Array::makei(45, i => monday + 7 * i),
    values: Array::make(45, Some(7.0)),
  }
  let table = @table.prepare(monthly_kpi_spec(1969, spend))
  assert_eq(table.starts[0], day_of("1969-01-01"))
  assert_eq(table.channels[0].spend, [
    31.0, 28.0, 31.0, 30.0, 31.0, 30.0, 31.0, 31.0, 30.0, 31.0,
  ])
  assert_eq(table.spread, ["spend"])
}

///|
test "a weekly source whose rows fall on first days of months is still spread into months" {
  let spend : @table.Source = {
    name: "spend",
    role: Spend,
    granularity: Weekly,
    days: [day_of("2026-01-01"), day_of("2026-10-01")],
    values: [Some(7.0), Some(7.0)],
  }
  let table = @table.prepare(monthly_kpi_spec(2026, spend))
  assert_eq(table.channels[0].spend, [7.0, 0, 0, 0, 0, 0, 0, 0, 0])
  assert_eq(table.spread, ["spend"])
}

///|
test "two files of one channel that share a single day report that day, whichever comes first" {
  let monday = day_of("2026-03-02")
  let spec = weeks_spec(14, 0, 14)
  let daily = (name : String, first : Int32, days : Int32) => {
    let source : @table.Source = {
      name,
      role: Spend,
      granularity: Daily,
      days: Array::makei(days, i => monday + first + i),
      values: Array::make(days, Some(1.0)),
    }
    source
  }
  let early = daily("early", 0, 43)
  let late = daily("late", 42, 56)
  let table = @table.prepare({
    ..spec,
    sources: [late, early, spec.sources[1]],
    channels: [{ ..spec.channels[0], spend: ["late", "early"], }],
  })
  assert_eq(table.overlap_days, [("tv", Spend, 1)])
  assert_eq(table.channels[0].spend[6], 8.0)
  assert_eq(table.channels[0].spend[5], 7.0)
}

///|
test "a channel of reach and frequency refuses a single media source" {
  let spec = weeks_spec(14, 0, 14)
  let as_role = (name : String, role : @table.Role) => {
    let source : @table.Source = { ..spec.sources[0], name, role, }
    source
  }
  let sources = [
    as_role("impressions", Media),
    as_role("reach", Reach),
    as_role("frequency", Frequency),
    spec.sources[1],
  ]
  let channel = {
    ..spec.channels[0],
    spend: [],
    media: [],
    reach: Some("reach"),
    frequency: Some("frequency"),
  }
  let accepted = @table.prepare({ ..spec, sources, channels: [channel], })
  assert_eq(accepted.channels.length(), 1)
  let got = try {
    let _ = @table.prepare({
      ..spec,
      sources,
      channels: [{ ..channel, media: ["impressions"], }],
    })
    None
  } catch {
    e => Some((e.kind(), e.source()))
  }
  assert_eq(got, Some((BadChannel, "tv")))
}
