///|
#derive(FromJson)
priv struct GeoColumnJson {
  geos : Json?
}

///|
#derive(FromJson)
priv struct PopulationJson {
  geos : Array[String]
  values : Array[Json]
}

///|
/// What a spec of prepare_geo.json holds besides the fields of `SpecJson`.
#derive(FromJson)
priv struct GeoFieldsJson {
  sources : Array[GeoColumnJson]
  population : PopulationJson
  groups : Array[Array[String]]
  country : Bool
}

///|
#derive(FromJson)
priv struct AbsentGeosJson {
  source : String
  geos : Array[String]
}

///|
#derive(FromJson)
priv struct PreparedGeoJson {
  geos : Array[String]
  population : Array[Double]
  ignored_population : Array[String]
  ignored_population_count : Int32
  absent_geos : Array[AbsentGeosJson]
  national_only : Array[Int32]
  table : PreparedJson
}

///|
#derive(FromJson)
priv struct GeoTableCase {
  spec : Json
  table : PreparedGeoJson
}

///|
#derive(FromJson)
priv struct GeoErrorCase {
  spec : Json
  error : String
  source : String
  days : Array[Int32]
  count : Int32
  geos : Array[String]
}

///|
#derive(FromJson)
priv struct GeoListCase {
  cells : Array[String]
  names : Array[String]?
  index : Array[Int32]?
  error : String?
}

///|
#derive(FromJson)
priv struct GeoRowsJson {
  days : Array[Int32]
  geos : Array[Int32]
  values : Array[Json]
}

///|
#derive(FromJson)
priv struct GeoSplitCase {
  days : Array[Int32]
  keys : Array[String]
  geos : Array[String]
  values : Array[Json]
  groups : Array[Array[String]]?
  names : Array[String]?
  geo_names : Array[String]?
  parts : Array[GeoRowsJson]?
  error : String?
}

///|
#derive(FromJson)
priv struct GeoGolden {
  max_geos : Int32
  tables : Map[String, GeoTableCase]
  errors : Map[String, GeoErrorCase]
  lists : Array[GeoListCase]
  splits : Array[GeoSplitCase]
}

///|
fn geo_cases() -> GeoGolden raise {
  @json.from_json(@json.parse(@testdata.prepare_geo_golden))
}

///|
fn geo_spec_of(json : Json) -> @table.GeoSpec raise {
  let fields : GeoFieldsJson = @json.from_json(json)
  {
    spec: spec_of(@json.from_json(json)),
    geos: fields.sources.map(source => {
      if source.geos is Some(Array(_)) {
        Some(strings(source.geos))
      } else {
        None
      }
    }),
    population: {
      geos: fields.population.geos,
      values: fields.population.values.map(number_or_none),
    },
    groups: fields.groups.map(pair => (pair[0], pair[1])),
    country: fields.country,
  }
}

///|
/// The spec of a table of prepare_geo.json.
fn geo_case(name : String) -> @table.GeoSpec raise {
  guard geo_cases().tables.get(name) is Some(case) else {
    fail("no table \{name}")
  }
  geo_spec_of(case.spec)
}

///|
/// The error `prepare_geo` refuses the spec with, or `None`.
fn geo_refusal(spec : @table.GeoSpec, max_geos : Int32) -> @table.PrepareError? {
  try {
    let _ = @table.prepare_geo(spec, max_geos~)
    None
  } catch {
    error => Some(error)
  }
}

///|
test "prepare_geo makes the tables of prepare_geo.json" {
  let golden = geo_cases()
  assert_eq(golden.tables.length(), 16)
  for name, case in golden.tables {
    let got = @table.prepare_geo(
      geo_spec_of(case.spec),
      max_geos=golden.max_geos,
    )
    assert_eq(got.geos, case.table.geos)
    assert_eq(got.population, case.table.population)
    assert_eq(got.ignored_population, case.table.ignored_population)
    assert_eq(got.ignored_population_count, case.table.ignored_population_count)
    assert_eq(
      got.absent_geos,
      case.table.absent_geos.map(absent => (absent.source, absent.geos)),
    )
    assert_eq(got.national_only, case.table.national_only)
    check_table(name, got.table, case.table.table)
  }
}

///|
test "prepare_geo refuses every case of prepare_geo.json, naming the source, days and geos" {
  let golden = geo_cases()
  assert_eq(golden.errors.length(), 53)
  for name, case in golden.errors {
    guard geo_refusal(geo_spec_of(case.spec), golden.max_geos) is Some(error) else {
      fail("\{name} was not refused")
    }
    assert_eq(error.kind().name(), case.error, msg=name)
    assert_eq(error.source(), case.source, msg=name)
    assert_eq(error.days(), case.days, msg=name)
    assert_eq(error.count(), case.count, msg=name)
    assert_eq(error.geos(), case.geos, msg=name)
  }
}

///|
test "read_geos lists the columns of prepare_geo.json" {
  for case in geo_cases().lists {
    let read = Ok(@table.read_geos(case.cells)) catch { error => Err(error) }
    match (read, case.names, case.index) {
      (Ok(got), Some(names), Some(index)) => assert_eq(got, (names, index))
      (Err(error), None, None) =>
        assert_eq(Some(error.kind().name()), case.error)
      _ => fail("the list was not read as the reference reads it")
    }
  }
}

///|
test "split_geos gives the rows of prepare_geo.json" {
  for case in geo_cases().splits {
    let groups = case.groups.unwrap_or([]).map(pair => (pair[0], pair[1]))
    let split = Ok(
      @table.split_geos(
        case.days,
        @table.group_keys(case.keys, groups),
        case.geos,
        case.values.map(number_or_none),
      ),
    ) catch {
      error => Err(error)
    }
    match (split, case.names, case.geo_names, case.parts) {
      (Ok((names, geos, parts)), Some(want), Some(want_geos), Some(rows)) => {
        assert_eq((names, geos), (want, want_geos))
        assert_eq(parts.map(p => p.days), rows.map(p => p.days))
        assert_eq(parts.map(p => p.geos), rows.map(p => p.geos))
        assert_eq(
          parts.map(p => p.values),
          rows.map(p => p.values.map(number_or_none)),
        )
      }
      (Err(error), None, None, None) =>
        assert_eq(Some(error.kind().name()), case.error)
      _ => fail("the split was not read as the reference reads it")
    }
  }
}

///|
test "split_geos refuses lists of different lengths" {
  for lengths in [(2, 1, 1, 1), (1, 2, 1, 1), (1, 1, 2, 1), (1, 1, 1, 2)] {
    let (days, keys, geos, values) = lengths
    let split = Ok(
      @table.split_geos(
        Array::make(days, 0),
        Array::make(keys, "a"),
        Array::make(geos, "g"),
        Array::make(values, Some(1.0)),
      ),
    ) catch {
      error => Err(error)
    }
    assert_true(split is Err(error) && error.kind() is BadSource)
  }
}

///|
test "a national spend given to the geos adds up to the country's in every period" {
  let spec = geo_case("national_spend")
  let geo = @table.prepare_geo(spec, max_geos=50)
  let country = @table.prepare_geo({ ..spec, country: true, }, max_geos=50)
  let n_periods = geo.table.starts.length()
  for c in 0..<2 {
    let channel = geo.table.channels[c]
    let summed = Array::make(n_periods, 0.0)
    for i, value in channel.spend {
      summed[i % n_periods] += value
    }
    assert_true(close(summed, country.table.channels[c].spend))
  }
  // A week of the search is paid for and has no media in any geo.
  assert_eq(geo.table.channels[0].spend_without_delivery.length(), 1)
}

///|
test "a project without a geo column gives the table prepare makes, bit for bit" {
  let spec = geo_case("without_geos")
  let got = @table.prepare_geo(spec, max_geos=50)
  let want = @table.prepare(spec.spec)
  assert_eq(got.geos, [])
  assert_eq(got.table.kpi, want.kpi)
  assert_eq(
    got.table.channels.map(c => (c.spend, c.media, c.flags)),
    want.channels.map(c => (c.spend, c.media, c.flags)),
  )
}

///|
test "the geos are counted against max_geos after the mapping, and not for the country" {
  let regions = geo_case("regions")
  assert_true(geo_refusal(regions, 3) is None)
  assert_true(
    geo_refusal(regions, 2) is Some(error) && error.kind() is TooManyGeos,
  )
  assert_true(geo_refusal(geo_case("prefectures_to_areas"), 2) is None)
  assert_true(geo_refusal(geo_case("country"), 0) is None)
}

///|
test "the populations are not read for a country without a control that is a mean" {
  let spec = geo_case("country_of_days")
  let population : @table.Population = { geos: ["a"], values: [], }
  assert_true(geo_refusal({ ..spec, population, }, 50) is None)
  let averaged = { ..geo_case("country"), population, }
  assert_true(
    geo_refusal(averaged, 50) is Some(error) && error.kind() is BadPopulation,
  )
}

///|
test "the populations ignored are the first MAX_REPORTED_ROWS names and the count of all" {
  let spec = geo_case("populations_of_a_country")
  let got = @table.prepare_geo(spec, max_geos=50)
  let ignored = spec.population.geos.filter(geo => !got.geos.contains(geo))
  assert_eq(got.ignored_population_count, 23)
  assert_eq(
    got.ignored_population,
    ignored[:@table.MAX_REPORTED_ROWS].to_owned(),
  )
}

///|
test "a list of geo columns that is not one per source is refused" {
  let spec = geo_case("regions")
  let n = spec.geos.length()
  for geos in [spec.geos[1:].to_owned(), spec.geos[:n - 1].to_owned()] {
    assert_true(
      geo_refusal({ ..spec, geos, }, 50) is Some(error) &&
      error.kind() is BadSource,
    )
  }
}

///|
test "an error names the first MAX_REPORTED_ROWS geos" {
  let monday = day_of("2026-03-02")
  let names = Array::makei(@table.MAX_REPORTED_ROWS + 5, g => "geo \{g}")
  let source = (name : String, role : @table.Role, geos : Array[String]) => {
    let source : @table.Source = {
      name,
      role,
      granularity: Weekly,
      days: geos.map(_ => monday),
      values: geos.map(_ => Some(1.0)),
    }
    source
  }
  let spec : @table.GeoSpec = {
    spec: {
      sources: [source("sales", Kpi, ["a", "b"]), source("ads", Spend, names)],
      channels: [
        {
          name: "ads",
          spend: ["ads"],
          media: [],
          reach: None,
          frequency: None,
          kind: "other",
          outcome: false,
        },
      ],
      controls: [],
      mediators: [],
      intervals: [],
      kpi_outcome: false,
      daily: false,
    },
    geos: [Some(["a", "b"]), Some(names)],
    population: { geos: [], values: [], },
    groups: [],
    country: false,
  }
  guard geo_refusal(spec, 50) is Some(error) else { fail("not refused") }
  assert_true(error.kind() is UnknownGeo)
  assert_eq(error.geos(), names[:@table.MAX_REPORTED_ROWS].to_owned())
}

///|
/// Rows of eight weeks in turn, enough for a sort that does not keep equal rows in order to move
/// some, with values whose sum depends on their order; and the sum of each day in file order.
fn many_rows(first : Int32) -> (Array[Int32], Array[Double?], Array[Double]) {
  let sums = Array::make(8, 0.0)
  let days = []
  let values = []
  for i in 0..<800 {
    let value = @num.exp((i * 7 % 41).to_double())
    days.push(first + 7 * (i % 8))
    values.push(Some(value))
    sums[i % 8] += value
  }
  (days, values, sums)
}

///|
test "the rows of one geo and day are summed in file order, however many they are" {
  let (days, values, sums) = many_rows(day_of("2026-03-02"))
  let n = days.length()
  let (_, _, parts) = @table.split_geos(
    days,
    Array::make(n, "ads"),
    Array::make(n, "a"),
    values,
  )
  assert_eq(parts[0].values, sums.map(sum => Some(sum)))
  let spec = geo_case("country_of_days")
  let rows = (name : String, role : @table.Role) => {
    let source : @table.Source = {
      name,
      role,
      granularity: Weekly,
      days,
      values,
    }
    source
  }
  let got = @table.prepare_geo(
    {
      ..spec,
      spec: {
        ..spec.spec,
        sources: [rows("sales", Kpi), rows("ads", Spend)],
        channels: [
          {
            name: "ads",
            spend: ["ads"],
            media: [],
            reach: None,
            frequency: None,
            kind: "other",
            outcome: false,
          },
        ],
        daily: false,
      },
      geos: [Some(Array::make(n, "a")), Some(Array::make(n, "a"))],
      country: true,
    },
    max_geos=50,
  )
  assert_eq(got.table.channels[0].spend, sums)
}
