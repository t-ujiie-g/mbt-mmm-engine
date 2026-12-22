///|
/// A quick estimate of history.json; no mode where it stops at the cap.
#derive(FromJson)
priv struct HistoryQuick {
  path : Array[QuickStep]
  theta : Array[Double]?
  logp : Double?
}

///|
#derive(FromJson)
priv struct HistoryGolden {
  history : Int32
  media_medians : Array[Double]
  points : Array[Point]
  quick : HistoryQuick
}

///|
/// The scaled inputs a model holds, of the national model or of the geos.
fn model_data(model : @model.Model) -> @model.ModelData {
  match model {
    National(data) => data
    Geo(data) => data.model
  }
}

///|
test "models with media before the KPI match history.json: value within 1e-10, gradient within 1e-8" {
  for case_ in @testdata.history_cases() {
    let model = case_.model
    let want : HistoryGolden = @json.from_json(case_.golden)
    let data = model_data(model)
    assert_eq((data.history, want.history), (@model.MAX_LAG, @model.MAX_LAG))
    assert_true(
      @testdata.all_within(data.media_median, want.media_medians, 1.0e-12),
    )
    let density = model.density()
    let grad = FixedArray::make(model.n_params(), 0.0)
    for point in want.points {
      let logp = density(point.theta, grad)
      assert_true(@num.within(logp, point.logp, 1.0e-10))
      assert_true(@testdata.all_within(grad, point.grad, 1.0e-8))
    }
  }
}

///|
test "the quick estimate with media before the KPI follows history.json" {
  for case_ in @testdata.history_cases() {
    let model = case_.model
    let want : HistoryGolden = @json.from_json(case_.golden)
    for step in want.quick.path {
      let early = model.quick_estimate(max_iterations=step.iterations)
      assert_eq(early.evaluations, step.evaluations)
      assert_true(@num.within(early.logp, step.logp, 1.0e-9))
    }
    guard (want.quick.logp, want.quick.theta)
      is (Some(want_logp), Some(want_theta)) else {
      continue
    }
    let found = model.quick_estimate()
    let (logp, theta) = if model is Geo(_) {
      (1.0e-5, 1.0e-2)
    } else {
      (1.0e-6, 1.0e-3)
    }
    assert_true((found.logp - want_logp).abs() <= logp)
    for i, value in want_theta {
      assert_true((found.theta[i] - value).abs() <= theta)
    }
  }
}

///|
/// `n` values of `value`, then `series`.
fn after_past(
  series : FixedArray[Double],
  n : Int32,
  value : Double,
) -> FixedArray[Double] {
  FixedArray::makei(n + series.length(), t => {
    if t < n {
      value
    } else {
      series[t - n]
    }
  })
}

///|
test "zeros before the KPI give the model without them bit for bit" {
  let national = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let config = @testdata.fixture_config(
    national.kpi.length(),
    @testdata.weeks_per_year,
  )
  let zeros = (x : FixedArray[Double]) => after_past(x, 5, 0.0)
  let geo = @testdata.GeoDataset::parse(@testdata.geo_skewed_fixture)
  let zero_rows = (series : @model.GeoSeries) => {
    @testdata.each_row(series, zeros)
  }
  let pairs : Array[(@model.Model, @model.Model)] = [
    (
      National(national.model(config)),
      National(
        {
          ..national,
          media: national.media.map(zeros),
          frequency: national.frequency.map(zeros),
          history: 5,
        }.model(config),
      ),
    ),
    (
      geo.model(),
      {
        ..geo,
        media: geo.media.map(zero_rows),
        frequency: geo.frequency.map(series => series.map(zero_rows)),
        history: 5,
      }.model(),
    ),
  ]
  for pair in pairs {
    let (without, with_zeros) = pair
    assert_eq(
      (model_data(without).history, model_data(with_zeros).history),
      (0, 5),
    )
    let theta = without.quick_estimate(max_iterations=3).theta
    let grad = FixedArray::make(theta.length(), 0.0)
    let grad_zeros = FixedArray::make(theta.length(), 0.0)
    assert_eq(
      without.density()(theta, grad),
      with_zeros.density()(theta, grad_zeros),
    )
    assert_eq(grad, grad_zeros)
  }
}

///|
/// `weekly_3ch` with 12 weeks of media before the KPI and `change` applied.
fn build_with_history(
  change : (@testdata.Dataset) -> @testdata.Dataset,
) -> @model.ModelData raise {
  let whole = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let config = @testdata.fixture_config(
    whole.kpi.length(),
    @testdata.weeks_per_year,
  )
  change(whole.with_history(12)).model(config)
}

///|
test "the model reads the last max_lag periods before the KPI and no earlier ones" {
  let data = build_with_history(dataset => dataset)
  assert_eq(data.history, @model.MAX_LAG)
  assert_eq(data.media[0].length(), @model.MAX_LAG + data.n_times())
  assert_eq(data.in_periods(data.media[0]).length(), data.n_times())
  let changed = build_with_history(dataset => {
    ..dataset,
    media: dataset.media.map(x => {
      x.mapi((t, value) => if t < 4 { -1.0 } else { value })
    }),
  })
  assert_eq(changed.media, data.media)
}

///|
test "media before the KPI that is no series of the model is refused" {
  let refused = (change : (@testdata.Dataset) -> @testdata.Dataset) => {
    let built = Ok(build_with_history(change)) catch { e => Err(e) }
    match built {
      Err(e) => Some(e)
      Ok(_) => None
    }
  }
  assert_true(
    refused(dataset => { ..dataset, history: -1, }) is Some(@model.History(-1)),
  )
  assert_true(
    refused(dataset => { ..dataset, history: 11, })
    is Some(@model.SeriesLength(Media(0))),
  )
  assert_true(
    refused(dataset => {
      ..dataset,
      media: dataset.media.map(x => {
        x.mapi((t, value) => if t == 11 { -1.0 } else { value })
      }),
    })
    is Some(@model.Negative(Media(0))),
  )
  // Active only before the KPI.
  assert_true(
    refused(dataset => {
      ..dataset,
      media: dataset.media.map(x => {
        x.mapi((t, _) => if t < 12 { 1.0 } else { 0.0 })
      }),
    })
    is Some(@transform.NoSpend),
  )
  let geo = @testdata.GeoDataset::parse(@testdata.geo_small_fixture).with_history(
    12,
  )
  let early = {
    ..geo,
    media: geo.media.map(series => {
      @testdata.each_row(series, x => {
        x.mapi((t, _) => if t < 12 { 1.0 } else { 0.0 })
      })
    }),
  }
  assert_true(
    (Ok(early.model()) catch { e => Err(e) }) is Err(@transform.NoSpend),
  )
}

///|
test "a control per capita is that of its values over the population of their geo" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  guard dataset.controls is [PerGeo(rows), national] else {
    fail("geo_small has a control per geo and a national one")
  }
  let by_hand = rows.mapi((g, row) => row.map(x => x / dataset.population[g]))
  let asked = { ..dataset, per_capita: [true, false], }.model()
  let divided = { ..dataset, controls: [PerGeo(by_hand), national], }.model()
  let theta = asked.quick_estimate(max_iterations=3).theta
  let grad = FixedArray::make(theta.length(), 0.0)
  let grad_by_hand = FixedArray::make(theta.length(), 0.0)
  let logp = asked.density()(theta, grad)
  assert_eq(logp, divided.density()(theta, grad_by_hand))
  assert_eq(grad, grad_by_hand)
  assert_not_eq(logp, dataset.model().density()(theta, grad))
  assert_true(
    (Ok({ ..dataset, per_capita: [false, true], }.model()) catch {
      e => Err(e)
    })
    is Err(@model.NationalPerCapita(control=1)),
  )
}
