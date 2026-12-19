///|
test "logp_and_grad matches logp_grad.json: value within 1e-10, gradient within 1e-8" {
  for case_ in cases() {
    let (dataset, expected) = case_
    let data = model_data(dataset, {
      n_knots: expected.config.n_knots,
      fourier_order: expected.config.fourier_order,
      period: expected.config.period,
      max_lag: expected.config.max_lag,
      season_sd: @model.COEF_SD,
      season_power: 0.0,
      group_rho: 0.0,
      first_weekday: @transform.NO_WEEKDAY,
    })
    let work = @model.Workspace::new(data)
    let grad = FixedArray::make(data.n_params(), 0.0)
    assert_eq(expected.points.length(), 8)
    for point in expected.points {
      let logp = @model.logp_and_grad(point.theta, data, work, grad)
      assert_true(@num.within(logp, point.logp, 1.0e-10))
      assert_eq(grad.length(), point.grad.length())
      for i, value in point.grad {
        assert_true(@num.within(grad[i], value, 1.0e-8))
      }
    }
  }
}

///|
test "logp_and_grad gives the same answer when its workspace is reused" {
  let (dataset, expected) = cases()[0]
  let data = model_data(
    dataset,
    @testdata.fixture_config(dataset.kpi.length(), @testdata.weeks_per_year),
  )
  let work = @model.Workspace::new(data)
  let first = FixedArray::make(data.n_params(), 0.0)
  let again = FixedArray::make(data.n_params(), 0.0)
  let logp = @model.logp_and_grad(expected.points[0].theta, data, work, first)
  let _ = @model.logp_and_grad(expected.points[1].theta, data, work, again)
  let logp_again = @model.logp_and_grad(
    expected.points[0].theta,
    data,
    work,
    again,
  )
  assert_eq(logp_again, logp)
  assert_eq(again, first)
}
