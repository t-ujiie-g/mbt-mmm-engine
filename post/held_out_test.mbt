///|
/// What happened in each geo of `dataset` from period `n` on.
fn actual_after(dataset : @testdata.GeoDataset, n : Int32) -> @post.Actual {
  let later = (series : @model.GeoSeries) => {
    @testdata.each_row(series, row => after(row, n))
  }
  {
    controls: dataset.controls.map(later),
    media: dataset.media.map(later),
    frequency: dataset.frequency.map(series => {
      series.map_or(Nationwide([]), later)
    }),
  }
}

///|
test "a held-out control per capita is read as the model reads it" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let n = dataset.kpi[0].length() - 6
  let config = @testdata.fixture_config(n, @testdata.weeks_per_year)
  let held = (dataset : @testdata.GeoDataset) => {
    let train = dataset.head(n)
    let model = train.model()
    @post.held_out(
      [FixedArray::make(model.n_params(), 0.0)],
      model,
      config,
      train.controls,
      actual_after(dataset, n),
      6,
      per_capita=dataset.per_capita,
    )
  }
  guard dataset.controls[0] is PerGeo(rows) else { fail("not per geo") }
  let counts : @model.GeoSeries = PerGeo(
    rows.mapi((g, row) => row.map(x => x * dataset.population[g])),
  )
  let per_capita = {
    ..dataset,
    controls: [counts, dataset.controls[1]],
    per_capita: [true, false],
  }
  assert_true(
    all_close(held(per_capita), Array::from_fixed_array(held(dataset)), 1.0e-12),
  )
}

///|
test "held-out periods that do not fit the model are refused" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_skewed_fixture)
  let n = dataset.kpi[0].length() - 6
  let train = dataset.head(n)
  let model = train.model()
  let config = @testdata.fixture_config(n, @testdata.weeks_per_year)
  let draws = [FixedArray::make(model.n_params(), 0.0)]
  let actual = actual_after(dataset, n)
  let refused = (
    actual : @post.Actual,
    draws : Array[FixedArray[Double]],
    horizon : Int32,
  ) => {
    try {
      @post.held_out(draws, model, config, train.controls, actual, horizon)
      |> ignore
      None
    } catch {
      error => Some(error)
    }
  }
  assert_true(refused(actual, draws, 6) is None)
  assert_true(refused(actual, [], 6) is Some(@post.NoDraws))
  let fewer_knots = Ok(
    @post.held_out(
      draws,
      model,
      { ..config, n_knots: config.n_knots - 1, },
      train.controls,
      actual,
      6,
    ),
  ) catch {
    error => Err(error)
  }
  assert_true(fewer_knots is Err(@post.BaseColumns(..)))
  assert_true(refused(actual, draws, -1) is Some(@post.Horizon(horizon=-1)))
  assert_true(refused(actual, draws, 5) is Some(@post.ControlPlan(control=0)))
  let one = [actual.controls[0]]
  assert_true(
    refused({ ..actual, controls: one, }, draws, 6)
    is Some(@post.ControlPlan(control=1)),
  )
  assert_true(
    refused({ ..actual, media: [], }, draws, 6)
    is Some(@post.MediaPlan(channel=0)),
  )
  let national : @model.GeoSeries = Nationwide(FixedArray::make(6, 1.0))
  let with_first = (all : Array[@model.GeoSeries], i : Int32, series) => {
    all.mapi((j, own) => if j == i { series } else { own })
  }
  let nationwide = national_channels(model)
  let per_geo = [0, 1, 2, 3].iter().find_first(i => !nationwide[i]).unwrap()
  assert_true(
    refused(
      { ..actual, media: with_first(actual.media, per_geo, national), },
      draws,
      6,
    )
    is Some(@post.MediaPlan(channel=i)) &&
    i == per_geo,
  )
  let negative = @testdata.each_row(actual.media[per_geo], row => {
    row.map(x => -1.0 - x)
  })
  assert_true(
    refused(
      { ..actual, media: with_first(actual.media, per_geo, negative), },
      draws,
      6,
    )
    is Some(@post.MediaPlan(channel=i)) &&
    i == per_geo,
  )
  guard actual.media[per_geo] is PerGeo(rows) else { fail("not per geo") }
  let one_bad = @model.PerGeo(
    rows.mapi((g, row) => if g == 1 { row.map(x => -1.0 - x) } else { row }),
  )
  assert_true(
    refused(
      { ..actual, media: with_first(actual.media, per_geo, one_bad), },
      draws,
      6,
    )
    is Some(@post.MediaPlan(..)),
  )
  let rf = model.spec().is_rf.iter().take_while(x => !x).count()
  assert_true(
    refused(
      { ..actual, frequency: actual.frequency[:rf].to_owned(), },
      draws,
      6,
    )
    is Some(@post.FrequencyPlan(..)),
  )
  assert_true(
    refused({ ..actual, frequency: [], }, draws, 6)
    is Some(@post.FrequencyPlan(channel=i)) &&
    i == rf,
  )
  assert_true(
    refused(
      {
        ..actual,
        frequency: with_first(
          actual.frequency,
          rf,
          @testdata.each_row(actual.frequency[rf], row => row.map(_ => -1.0)),
        ),
      },
      draws,
      6,
    )
    is Some(@post.FrequencyPlan(channel=i)) &&
    i == rf,
  )
}

///|
/// Which channels of a model of geos are national.
fn national_channels(model : @model.Model) -> FixedArray[Bool] raise {
  guard model is Geo(data) else { fail("not a model of geos") }
  data.national
}
