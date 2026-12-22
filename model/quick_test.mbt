///|
#derive(FromJson)
priv struct QuickStep {
  iterations : Int32
  logp : Double
  evaluations : Int32
}

///|
#derive(FromJson)
priv struct QuickCase {
  start : Array[Double]
  path : Array[QuickStep]
  theta : Array[Double]
  logp : Double
}

///|
#derive(FromJson)
priv struct QuickGolden {
  weekly_3ch : QuickCase
  weekly_low : QuickCase
  weekly_short : QuickCase
}

///|
/// The model of each dataset under its default settings, with its entry of quick.json.
fn quick_cases() -> Array[(@model.ModelData, QuickCase)] raise {
  let golden : QuickGolden = @json.from_json(
    @json.parse(@testdata.quick_golden),
  )
  let expected = [golden.weekly_3ch, golden.weekly_low, golden.weekly_short]
  let out = []
  for i, case_ in cases() {
    let (dataset, _) = case_
    let config = @testdata.fixture_config(
      dataset.kpi.length(),
      @testdata.weeks_per_year,
    )
    out.push((dataset.model(config), expected[i]))
  }
  out
}

///|
/// Where the quick estimate of `model` starts.
fn start_of(model : @model.Model) -> FixedArray[Double] {
  model.quick_estimate(max_iterations=0).theta
}

///|
test "quick_start is the centre of the priors and matches quick.json" {
  for case_ in quick_cases() {
    let (data, expected) = case_
    let start = start_of(National(data))
    assert_eq(start.length(), expected.start.length())
    for i, value in expected.start {
      assert_true((start[i] - value).abs() <= 1.0e-15)
    }
    let params = @model.constrain(start, data)
    for c in 0..<data.n_channels() {
      assert_true(
        @num.within(params.effect[c], @num.exp(@model.ROI_MU), 1.0e-15),
      )
      assert_eq(params.alpha[c], 0.5)
      assert_true(@num.within(params.ec[c], @model.EC_MU, 1.0e-15))
    }
    assert_eq(params.b, FixedArray::make(data.n_base(), 0.0))
    assert_eq(params.sigma, 1.0)
  }
}

///|
test "quick_estimate matches quick.json: logp within 1e-6, parameters within 1e-3" {
  for case_ in quick_cases() {
    let (data, expected) = case_
    let found = @model.quick_estimate(data)
    assert_true(found.stop is (Gradient | Improvement))
    assert_true((found.logp - expected.logp).abs() <= 1.0e-6)
    assert_eq(found.theta.length(), expected.theta.length())
    for i, value in expected.theta {
      assert_true((found.theta[i] - value).abs() <= 1.0e-3)
    }
  }
}

///|
test "quick_estimate reports the log density of the point it returns" {
  let (data, _) = quick_cases()[2]
  let found = @model.quick_estimate(data)
  let grad = FixedArray::make(data.n_params(), 0.0)
  let logp = @model.logp_and_grad(
    found.theta,
    data,
    @model.Workspace::new(data),
    grad,
  )
  assert_eq(found.logp, logp)
  assert_true(found.evaluations > found.iterations)
  assert_true(
    found.iterations > 0 && found.iterations <= @model.QUICK_MAX_ITERATIONS,
  )
  for g in grad {
    assert_true(g.abs() <= 1.0e-2)
  }
}

///|
test "quick_estimate follows the path of quick.json: evaluations equal, logp within 1e-9" {
  for case_ in quick_cases() {
    let (data, expected) = case_
    assert_eq(expected.path.length(), 20)
    for step in expected.path {
      let early = @model.quick_estimate(data, max_iterations=step.iterations)
      assert_true(early.stop is Iterations)
      assert_eq(early.iterations, step.iterations)
      assert_eq(early.evaluations, step.evaluations)
      assert_true(@num.within(early.logp, step.logp, 1.0e-9))
    }
  }
}

///|
test "the settings of the quick estimate are MODEL.md's" {
  assert_eq(@model.QUICK_MEMORY, 8)
  assert_eq(@model.QUICK_MAX_ITERATIONS, 2000)
  assert_eq(@model.QUICK_MAX_HALVINGS, 40)
  assert_eq(@model.QUICK_GRADIENT_TOLERANCE, 1.0e-6)
  assert_eq(@model.QUICK_IMPROVEMENT_TOLERANCE, 1.0e-12)
  assert_eq(@model.QUICK_ARMIJO, 1.0e-4)
  assert_eq(@model.QUICK_CURVATURE, 1.0e-10)
}

///|
test "quick_estimate counts the iterations it took" {
  let (data, _) = quick_cases()[2]
  let found = @model.quick_estimate(data)
  assert_true(found.stop is Improvement)
  let same = @model.quick_estimate(data, max_iterations=found.iterations)
  assert_true(same.stop is Improvement)
  assert_eq(same.theta, found.theta)
  let short = @model.quick_estimate(data, max_iterations=found.iterations - 1)
  assert_true(short.stop is Iterations)
  assert_eq(short.iterations, found.iterations - 1)
}

///|
test "quick_estimate stops at a gradient within its tolerance, at the mode of the reference" {
  let data = @model.build_model_data(
    [9.0, 26.0, 28.0, 6.0, 13.0],
    [[2.0, 4.0, 8.0, 1.0, 2.0]],
    [[1.0, 1.0, 1.0, 1.0, 1.0]],
    2,
  )
  let found = @model.quick_estimate(data)
  assert_true(found.stop is Gradient)
  assert_true(@num.within(found.logp, -13.960223772668309, 1.0e-9))
  let mode : Array[Double] = [
    0.4860425357219268, -0.3244327471130925, -1.9465017025076576, -0.6121064008160985,
    0.011688346843281952,
  ]
  for i, value in mode {
    assert_true((found.theta[i] - value).abs() <= 1.0e-5)
  }
  let grad = FixedArray::make(data.n_params(), 0.0)
  let _ = @model.logp_and_grad(
    found.theta,
    data,
    @model.Workspace::new(data),
    grad,
  )
  for g in grad {
    assert_true(g.abs() <= @model.QUICK_GRADIENT_TOLERANCE)
  }
}
