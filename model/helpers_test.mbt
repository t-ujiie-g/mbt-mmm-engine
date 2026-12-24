///|
/// Whether `model` gives the log density of each of `points` within 1e-10 and
/// its gradient within 1e-8.
fn assert_density_matches(
  model : @model.Model,
  points : Array[Point],
) -> Unit raise {
  let density = model.density()
  let grad = FixedArray::make(model.n_params(), 0.0)
  for point in points {
    assert_eq(point.theta.length(), model.n_params())
    let logp = density(point.theta, grad)
    assert_true(@num.within(logp, point.logp, 1.0e-10))
    assert_true(@testdata.all_within(grad, point.grad, 1.0e-8))
  }
}

///|
/// The quick estimate of `model` stopped after each number of iterations of
/// `path`: evaluations equal, log density within 1e-9.
fn assert_follows_path(
  model : @model.Model,
  path : Array[QuickStep],
) -> Unit raise {
  for step in path {
    let early = model.quick_estimate(max_iterations=step.iterations)
    assert_true(early.stop is Iterations)
    assert_eq(early.iterations, step.iterations)
    assert_eq(early.evaluations, step.evaluations)
    assert_true(@num.within(early.logp, step.logp, 1.0e-9))
  }
}

///|
/// The gradient of `model` at `theta` is the slope of its log density: central
/// differences within 1e-6.
fn assert_gradient_is_slope(
  model : @model.Model,
  theta : FixedArray[Double],
) -> Unit raise {
  let density = model.density()
  let n = model.n_params()
  let grad = FixedArray::make(n, 0.0)
  let scratch = FixedArray::make(n, 0.0)
  assert_true(density(theta, grad).is_finite())
  let step = 1.0e-5
  for i in 0..<n {
    let moved = theta.copy()
    moved[i] = theta[i] + step
    let above = density(moved, scratch)
    moved[i] = theta[i] - step
    let below = density(moved, scratch)
    let slope = (above - below) / (2.0 * step)
    let size = if grad[i].abs() > 1.0 { grad[i].abs() } else { 1.0 }
    assert_true((slope - grad[i]).abs() <= 1.0e-6 * size)
  }
}

///|
/// The error `build` raises, if any.
fn[T] refusal(build : () -> T raise) -> Error? {
  try {
    let _ = build()
    None
  } catch {
    e => Some(e)
  }
}

///|
/// The number of reach-and-frequency channels of a model.
fn rf_count(spec : @model.ModelSpec) -> Int32 {
  spec.is_rf.fold(init=0, (n, is_rf) => if is_rf { n + 1 } else { n })
}
