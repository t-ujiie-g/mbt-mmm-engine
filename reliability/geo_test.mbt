///|
#derive(FromJson)
priv struct GeoChannelGolden {
  flags : Array[String]
  points_per_effect : Double
  data_level : String
}

///|
#derive(FromJson)
priv struct GeoFlagsGolden {
  points_per_effect : Double
  data_level : String
  channels : Array[GeoChannelGolden]
}

///|
#derive(FromJson)
priv struct GeoLabelCase {
  data_flags : GeoFlagsGolden
}

///|
#derive(FromJson)
priv struct GeoControlsGolden {
  mean : Array[Bool]
  correlations : Array[Double]
}

///|
#derive(FromJson)
priv struct GeoControlsCase {
  controls : GeoControlsGolden
}

///|
#derive(FromJson)
priv struct GeoControlsFile {
  geo_small : GeoControlsCase
  geo_skewed : GeoControlsCase
}

///|
test "the controls of the country, a mean averaged by population, correlate with the KPI as in geo_results.json" {
  let golden : GeoControlsFile = @json.from_json(
    @json.parse(@testdata.geo_results_golden),
  )
  for
    case_ in [
      (@testdata.geo_small_fixture, golden.geo_small),
      (@testdata.geo_skewed_fixture, golden.geo_skewed),
    ] {
    let (fixture, { controls: want, }) = case_
    let dataset = @testdata.GeoDataset::parse(fixture)
    let controls = dataset.controls.mapi((k, series) => {
      if want.mean[k] {
        series.average(dataset.population)
      } else {
        series.national()
      }
    })
    let kpi = @model.GeoSeries::PerGeo(dataset.kpi).national()
    let got = @reliability.control_correlations(kpi, controls)
    assert_eq(got.length(), want.correlations.length())
    for k, r in got {
      assert_true(@num.within(r, want.correlations[k], 1.0e-12))
    }
  }
}

///|
#derive(FromJson)
priv struct GeoLabelsGolden {
  geo_small : GeoLabelCase
  geo_skewed : GeoLabelCase
}

///|
/// The flags of the inputs of a geo dataset, read on `media` instead of its own when given.
fn geo_flags(
  dataset : @testdata.GeoDataset,
  media~ : Array[@model.GeoSeries] = dataset.media,
) -> @reliability.DataFlags raise {
  let dataset = { ..dataset, media, }
  guard dataset.model() is Geo(data) else { fail("not a model of geos") }
  let country = @reliability.data_flags(
    media.map(series => series.national()),
    data.n_base(),
    @model.GeoSeries::PerGeo(dataset.kpi).national(),
    52.18,
    recorded=dataset.recorded,
  )
  @reliability.geo_data_flags(country, data)
}

///|
test "geo_data_flags match geo_results.json: flags and levels identical, points within 1e-9" {
  let golden : GeoLabelsGolden = @json.from_json(
    @json.parse(@testdata.geo_results_golden),
  )
  for
    case_ in [
      (@testdata.geo_small_fixture, golden.geo_small),
      (@testdata.geo_skewed_fixture, golden.geo_skewed),
    ] {
    let (fixture, { data_flags: want, }) = case_
    check_flags(geo_flags(@testdata.GeoDataset::parse(fixture)), want)
  }
}

///|
#derive(FromJson)
priv struct RecordedGeoLabels {
  results : GeoLabelCase
}

///|
test "geo_data_flags read the periods with a record alone, as in recorded.json" {
  let (dataset, entry) = @testdata.recorded_geo()
  let { results, } : RecordedGeoLabels = @json.from_json(entry)
  check_flags(geo_flags(dataset), results.data_flags)
}

///|
/// Checks flags against a golden's: identical but for the points, within 1e-9.
fn check_flags(
  got : @reliability.DataFlags,
  want : GeoFlagsGolden,
) -> Unit raise {
  assert_eq(got.data_level.name(), want.data_level)
  assert_true(
    @num.within(got.points_per_effect, want.points_per_effect, 1.0e-9),
  )
  assert_eq(got.channels.length(), want.channels.length())
  for i, channel in got.channels {
    assert_eq(names(channel.flags), want.channels[i].flags)
    assert_eq(channel.data_level.name(), want.channels[i].data_level)
    assert_true(
      @num.within(
        channel.points_per_effect,
        want.channels[i].points_per_effect,
        1.0e-9,
      ),
    )
  }
}

///|
test "geo_data_flags read the periods of the KPI, not the media before it, as history.json has them" {
  for case_ in @testdata.history_cases() {
    guard case_.model is Geo(data) else { continue }
    let { data_flags: want, } : GeoLabelCase = @json.from_json(case_.golden)
    let country = @reliability.data_flags(
      case_.media,
      data.n_base(),
      case_.kpi,
      @testdata.weeks_per_year,
    )
    check_flags(@reliability.geo_data_flags(country, data), want)
  }
}

///|
test "geo_data_flags: a series in proportion to the population, or that never varies, adds no points" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let country = dataset.media[0].national()
  let n_times = country.length()
  let proportional = @model.GeoSeries::PerGeo(
    dataset.kpi.mapi((g, _) => country.map(x => x * dataset.population[g])),
  )
  let constant = @model.GeoSeries::PerGeo(
    dataset.kpi.map(_ => FixedArray::make(n_times, 5.0)),
  )
  let national = geo_flags(dataset).channels[2].points_per_effect
  for media in [proportional, constant] {
    let channel = geo_flags(dataset, media=[
        media,
        dataset.media[1],
        dataset.media[2],
      ]).channels[0]
    assert_true(channel.flags.contains(NoGeoVariation))
    assert_true(@num.within(channel.points_per_effect, national, 1.0e-9))
  }
}

///|
test "geo_data_flags: geos that cancel out in the country clear low_variation, a flat channel keeps it" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let n_times = dataset.kpi[0].length()
  let swinging = (size : Double) => {
    @model.GeoSeries::PerGeo(
      dataset.kpi.mapi((g, _) => {
        FixedArray::makei(n_times, t => {
          let up = if t % 2 == g % 2 { 1.0 } else { -1.0 }
          dataset.population[g] + (if g < 2 { size * up } else { 0.0 })
        })
      }),
    )
  }
  for
    case_ in [
      (swinging(0.5 * dataset.population[0]), false),
      (swinging(0.0), true),
    ] {
    let (media, flat) = case_
    let channel = geo_flags(dataset, media=[
        media,
        dataset.media[1],
        dataset.media[2],
      ]).channels[0]
    assert_eq(channel.flags.contains(LowVariation), flat)
  }
}

///|
test "geo_data_flags: geos that vary apart a little add points but leave low_variation" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let n_times = dataset.kpi[0].length()
  // Every geo swings by 1% together, the first two by 1% against each other as well: 2 / 7 of
  // the variation is their own, between MIN_LOCAL_SHARE and LOCAL_VARIATION_SHARE.
  let media = @model.GeoSeries::PerGeo(
    dataset.kpi.mapi((g, _) => {
      FixedArray::makei(n_times, t => {
        let together = if t % 4 < 2 { 0.01 } else { -0.01 }
        let own = if g >= 2 { 0.0 } else if t % 2 == g { 0.01 } else { -0.01 }
        dataset.population[g] * (1.0 + together + own)
      })
    }),
  )
  let flags = geo_flags(dataset, media=[
    media,
    dataset.media[1],
    dataset.media[2],
  ])
  let channel = flags.channels[0]
  assert_true(channel.flags.contains(LowVariation))
  assert_false(channel.flags.contains(NoGeoVariation))
  assert_true(channel.points_per_effect > flags.channels[2].points_per_effect)
}
