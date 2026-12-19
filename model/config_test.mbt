///|
test "the baseline of the goldens is what logp_grad.json records" {
  for case_ in cases() {
    let (dataset, expected) = case_
    let config = @testdata.fixture_config(
      dataset.kpi.length(),
      @testdata.weeks_per_year,
    )
    assert_eq(config.n_knots, expected.config.n_knots)
    assert_eq(config.fourier_order, expected.config.fourier_order)
    assert_eq(config.period, expected.config.period)
    assert_eq(config.max_lag, expected.config.max_lag)
  }
}

///|
test "default_config adds a knot per whole year and seasonality from one year" {
  let below = @model.default_config(51, @testdata.weeks_per_year)
  assert_eq((below.n_knots, below.fourier_order), (1, 0))
  let one_year = @model.default_config(52, @testdata.weeks_per_year)
  assert_eq((one_year.n_knots, one_year.fourier_order), (2, 8))
  let three_years = @model.default_config(156, @testdata.weeks_per_year)
  assert_eq((three_years.n_knots, three_years.fourier_order), (4, 8))
  assert_eq(three_years.max_lag, @model.MAX_LAG)
  assert_eq(
    (three_years.season_sd, three_years.season_power, three_years.group_rho),
    (1.0, 1.0, 0.5),
  )
  let monthly = @model.default_config(24, 12.0)
  assert_eq((monthly.n_knots, monthly.fourier_order), (3, 6))
  let short_months = @model.default_config(11, 12.0)
  assert_eq(short_months.fourier_order, 0)
  let days = @model.default_config(730, 365.25)
  assert_eq(days.fourier_order, @model.SEASON_ORDER)
}
