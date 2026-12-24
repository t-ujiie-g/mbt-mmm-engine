///|
test "model data has the sizes logp_grad.json records" {
  for case_ in cases() {
    let (dataset, expected) = case_
    let config = @testdata.fixture_config(
      dataset.kpi.length(),
      @testdata.weeks_per_year,
    )
    let data = dataset.model(config)
    assert_eq(data.n_times(), expected.n_times)
    assert_eq(data.n_channels(), expected.n_channels)
    assert_eq(data.n_base(), expected.base_columns.length())
    assert_eq(data.n_params(), expected.n_params)
  }
}

///|
test "base_design puts knots, then seasonality, then standardized controls" {
  let config : @model.Config = {
    n_knots: 2,
    fourier_order: 1,
    period: 4.0,
    max_lag: 8,
    season_sd: @model.COEF_SD,
    season_power: 0.0,
    group_rho: 0.0,
    first_weekday: @transform.NO_WEEKDAY,
  }
  let base = @model.base_design(3, config, [[1.0, 1.0, 4.0]])
  assert_eq(base.length(), 5)
  assert_eq(base[0], [1.0, 0.5, 0.0])
  assert_eq(base[1], [0.0, 0.5, 1.0])
  assert_eq(base[2][0], 0.0)
  assert_true(@num.within(base[2][1], 1.0, 1.0e-15))
  assert_eq(base[3][0], 1.0)
  assert_true(@num.within(base[3][2], -1.0, 1.0e-15))
  let sd = 2.0.sqrt()
  assert_true(@num.within(base[4][0], -1.0 / sd, 1.0e-15))
  assert_true(@num.within(base[4][2], 2.0 / sd, 1.0e-15))
}

///|
test "base_design refuses more knots or seasonal columns than periods" {
  let config : @model.Config = {
    n_knots: 4,
    fourier_order: 0,
    period: 52.0,
    max_lag: 8,
    season_sd: @model.COEF_SD,
    season_power: 0.0,
    group_rho: 0.0,
    first_weekday: @transform.NO_WEEKDAY,
  }
  let base = refusal(() => @model.base_design(3, config, []))
  assert_true(base is Some(@transform.KnotCount(n_times=3, n_knots=4)))
  let seasonal = refusal(() => {
    @model.base_design(3, { ..config, n_knots: 1, fourier_order: 2, }, [])
  })
  assert_true(seasonal is Some(@transform.FourierOrder(n_times=3, order=2)))
}

///|
test "build_model_data scales the KPI and media and keeps the spend totals" {
  let data = @model.build_model_data(
    [1.0, 3.0],
    [[0.0, 8.0], [2.0, 6.0]],
    [[1.0, 1.0]],
    2,
  )
  assert_eq(data.y, [-1.0, 1.0])
  assert_eq((data.spec.y_mean, data.spec.y_std), (2.0, 1.0))
  assert_eq(data.media, [[0.0, 1.0], [0.5, 1.5]])
  assert_eq(data.spec.spend_total, [8.0, 8.0])
  assert_eq(data.spec.max_lag, 2)
  assert_eq(data.n_params(), 8)
}

///|
test "build_model_data refuses a constant KPI and a channel without spend" {
  let constant = refusal(() => {
    @model.build_model_data([2.0, 2.0], [[1.0, 2.0]], [], 2)
  })
  assert_true(constant is Some(@transform.ConstantKpi))
  let unspent = refusal(() => {
    @model.build_model_data([1.0, 2.0], [[0.0, 0.0]], [], 2)
  })
  assert_true(unspent is Some(@transform.NoSpend))
}

///|
test "media too far apart to be scaled is refused, national and by geo" {
  let far : FixedArray[Double] = [1.0e300, 1.0e-10, 1.0e-10]
  let national = refusal(() => {
    @model.build_model_data([1.0, 2.0, 4.0], [far], [], 2)
  })
  assert_true(national is Some(@model.NotFinite(Media(0))))
  let geos = refusal(() => {
    @model.build_geo_model(
      [[1.0, 2.0, 4.0], [2.0, 1.0, 3.0]],
      [10.0, 20.0],
      [PerGeo([far, far])],
      [],
      2,
      [@model.Channel::new()],
      media=[PerGeo([far, far])],
    )
    |> ignore
  })
  assert_true(geos is Some(@model.NotFinite(Media(0))))
}
