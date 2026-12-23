///|
/// The inputs of a model of funnel.json whose channels are checked against it.
#derive(FromJson)
priv struct FunnelInputs {
  specs : Array[Json]
}

///|
/// A point of funnel.json; the `ec` of a linear channel is null.
#derive(FromJson)
priv struct FunnelPoint {
  theta : FixedArray[Double]
  logp : Double
  grad : Array[Double]
  ec : Array[Json]
}

///|
#derive(FromJson)
priv struct FunnelModel {
  inputs : FunnelInputs
  n_params : Int32
  n_ec : Int32
  start : Array[Double]
  points : Array[FunnelPoint]
}

///|
/// The `ec` of each channel at `theta`.
fn ec_of(
  theta : FixedArray[Double],
  model : @model.Model,
) -> FixedArray[Double] raise {
  match model {
    National(data) => @model.constrain(theta, data).ec
    Geo(data) => @model.geo_constrain(theta, data).ec
  }
}

///|
test "the models of a full funnel match funnel.json: value within 1e-10, gradient within 1e-8" {
  let mut linear = 0
  let cases = @testdata.funnel_cases()
  assert_eq(cases.length(), 6)
  for case_ in cases {
    let model = case_.model
    let want : FunnelModel = @json.from_json(case_.golden)
    let spec = model.spec()
    assert_eq(spec.n_channels(), want.inputs.specs.length())
    assert_eq((model.n_params(), spec.n_ec), (want.n_params, want.n_ec))
    assert_true(@testdata.all_within(start_of(model), want.start, 1.0e-12))
    for i in 0..<spec.n_channels() {
      let is_linear = want.inputs.specs[i] is { "variable": "linear", .. }
      assert_eq(
        (spec.is_linear[i], spec.is_straight(i)),
        (is_linear, is_linear),
      )
      if is_linear {
        linear += 1
      }
    }
    let density = model.density()
    let grad = FixedArray::make(model.n_params(), 0.0)
    for point in want.points {
      let logp = density(point.theta, grad)
      assert_true(@num.within(logp, point.logp, 1.0e-10))
      assert_true(@testdata.all_within(grad, point.grad, 1.0e-8))
      for i, ec in ec_of(point.theta, model) {
        match point.ec[i] {
          Number(value, ..) => assert_true(@num.within(ec, value, 1.0e-12))
          other => {
            assert_true(other is Null)
            assert_true(ec.is_nan())
          }
        }
      }
    }
  }
  assert_eq(linear, 4)
}

///|
test "unconstrain inverts constrain for a linear channel, which has no ec" {
  for case_ in @testdata.funnel_cases() {
    let want : FunnelModel = @json.from_json(case_.golden)
    for point in want.points {
      let theta = match case_.model {
        National(data) =>
          @model.unconstrain(@model.constrain(point.theta, data), data)
        Geo(data) =>
          @model.geo_unconstrain(@model.geo_constrain(point.theta, data), data)
      }
      assert_eq(theta.length(), point.theta.length())
      for i, value in point.theta {
        assert_true((theta[i] - value).abs() <= 1.0e-9)
      }
    }
  }
}

///|
/// weekly_3ch with a linear channel, whose `ec` prior lies outside its range,
/// between one of reach and frequency and one that saturates.
fn mixed_kinds() -> @model.ModelData raise {
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let far = { ..@model.Priors::default(variable=Linear), ec_mu: 100.0, }
  let seen = dataset.spend[0].map(x => {
    if x > 0.0 {
      2.0 + x / 500.0
    } else {
      0.0
    }
  })
  { ..dataset, frequency: [seen], kpi_value: Some(1.0), }.model(
    @testdata.fixture_config(dataset.kpi.length(), @testdata.weeks_per_year),
    channels=[
      @model.Channel::new(variable=ReachFrequency),
      @model.Channel::new(variable=Linear, priors=far),
      @model.Channel::new(),
    ],
  )
}

///|
test "each kind of channel keeps its coordinates beside a linear one: central differences within 1e-6" {
  let data = mixed_kinds()
  let k = data.n_base()
  let n = data.n_params()
  assert_eq(n, 3 + 3 + 2 + 1 + k + 1)
  let theta = FixedArray::makei(n, i => 0.1 + 0.05 * i.to_double())
  let params = @model.constrain(theta, data)
  assert_true(@num.within(params.ec[0], 0.1 + @num.exp(theta[6]), 1.0e-15))
  assert_true(params.ec[1].is_nan())
  assert_true(
    @num.within(params.ec[2], 0.1 + 9.9 * @num.sigmoid(theta[7]), 1.0e-15),
  )
  assert_true(@num.within(params.slope[0], @num.exp(theta[8]), 1.0e-15))
  assert_eq(params.b[0], theta[9])
  let work = @model.Workspace::new(data)
  let grad = FixedArray::make(n, 0.0)
  let scratch = FixedArray::make(n, 0.0)
  let logp = @model.logp_and_grad(theta, data, work, grad)
  assert_true(logp.is_finite())
  let step = 1.0e-5
  for i in 0..<n {
    let at = theta[i]
    theta[i] = at + step
    let above = @model.logp_and_grad(theta, data, work, scratch)
    theta[i] = at - step
    let below = @model.logp_and_grad(theta, data, work, scratch)
    theta[i] = at
    let slope = (above - below) / (2.0 * step)
    let size = if grad[i].abs() > 1.0 { grad[i].abs() } else { 1.0 }
    assert_true((slope - grad[i]).abs() <= 1.0e-6 * size)
  }
}
