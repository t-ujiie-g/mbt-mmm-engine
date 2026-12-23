///|
test "logp_and_grad matches logp_grad.json: value within 1e-10, gradient within 1e-8" {
  for case_ in cases() {
    let (dataset, expected) = case_
    assert_eq(expected.points.length(), 8)
    let data = dataset.model(expected.config.model_config())
    assert_density_matches(National(data), expected.points)
  }
}

///|
test "logp_and_grad gives the same answer when its workspace is reused" {
  let (dataset, expected) = cases()[0]
  let data = dataset.fixture_model()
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
