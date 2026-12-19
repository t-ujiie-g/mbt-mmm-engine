///|
test "constrain maps each block of theta to its own scale" {
  let data = @model.build_model_data(
    [1.0, 3.0],
    [[2.0, 6.0]],
    [[1.0, 1.0], [0.0, 1.0]],
    2,
  )
  let theta : FixedArray[Double] = [0.0, 0.0, 0.0, 1.5, -2.5, 0.0]
  let params = @model.constrain(theta, data)
  assert_eq(params.effect, [1.0])
  assert_eq(params.roi, [1.0])
  assert_eq(params.share, [2.0])
  assert_eq(params.alpha, [0.5])
  assert_eq(params.ec, [@model.EC_LO + (@model.EC_HI - @model.EC_LO) * 0.5])
  assert_eq(params.slope, [1.0])
  assert_eq(params.b, [1.5, -2.5])
  assert_eq(params.sigma, 1.0)
}

///|
test "unconstrain inverts constrain" {
  for case_ in cases() {
    let (dataset, expected) = case_
    let data = model_data(
      dataset,
      @testdata.fixture_config(dataset.kpi.length(), @testdata.weeks_per_year),
    )
    for point in expected.points {
      let params = @model.constrain(point.theta, data)
      let theta = @model.unconstrain(params, data)
      assert_eq(theta.length(), point.theta.length())
      for i, value in point.theta {
        assert_true((theta[i] - value).abs() <= 1.0e-12)
      }
    }
  }
}

///|
test "constrain refuses a theta of the wrong length" {
  let data = @model.build_model_data(
    [1.0, 3.0],
    [[2.0, 6.0]],
    [[1.0, 1.0], [0.0, 1.0]],
    2,
  )
  let short = Ok(@model.constrain([0.0, 0.0, 0.0], data)) catch { e => Err(e) }
  assert_true(short is Err(ThetaLength(expected=6, got=3)))
}
