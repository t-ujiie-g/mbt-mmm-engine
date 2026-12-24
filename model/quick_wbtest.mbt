///|
test "max_abs is the largest magnitude, and NaN when any value is NaN" {
  assert_eq(max_abs([1.0, -3.0, 2.0]), 3.0)
  assert_eq(max_abs([-5.0, 3.0]), 5.0)
  assert_eq(max_abs([]), 0.0)
  assert_true(max_abs([1.0, 0.0 / 0.0, 2.0]).is_nan())
  assert_true(max_abs([0.0 / 0.0, 2.0]).is_nan())
}

///|
test "descent_direction without pairs is the steepest descent" {
  let d = FixedArray::make(2, 0.0)
  descent_direction([4.0, -6.0], [], [], FixedArray::make(QUICK_MEMORY, 0.0), d)
  assert_eq(d, [-4.0, 6.0])
}

///|
test "descent_direction applies the secant pair and scales the rest by s.y / y.y" {
  let d = FixedArray::make(2, 0.0)
  descent_direction(
    [4.0, 6.0],
    [[1.0, 0.0]],
    [[2.0, 0.0]],
    FixedArray::make(QUICK_MEMORY, 0.0),
    d,
  )
  assert_eq(d, [-2.0, -3.0])
}

///|
test "descent_direction maps each y of its pairs back to its s" {
  let d = FixedArray::make(2, 0.0)
  let pairs_s : Array[FixedArray[Double]] = [[1.0, 0.0], [0.0, 1.0]]
  let pairs_y : Array[FixedArray[Double]] = [[2.0, 0.0], [0.0, 4.0]]
  let weights = FixedArray::make(QUICK_MEMORY, 0.0)
  descent_direction([4.0, 8.0], pairs_s, pairs_y, weights, d)
  assert_eq(d, [-2.0, -2.0])
  descent_direction([2.0, 0.0], pairs_s, pairs_y, weights, d)
  assert_eq(d, [-1.0, 0.0])
  descent_direction([0.0, 4.0], pairs_s, pairs_y, weights, d)
  assert_eq(d, [0.0, -1.0])
}

///|
test "quick_estimate returns its start when the density is not finite" {
  let not_a_number = 0.0 / 0.0
  let base = base_design(3, default_config(3, 52.0), [])
  let built = build_model_data([1.0, 3.0, 2.0], [[1.0, 2.0, 3.0]], base, 3)
  let data = { ..built, y: [0.0, not_a_number, 1.0], }
  let found = Model::National(data).quick_estimate()
  assert_true(found.stop is LineSearch)
  assert_eq(found.iterations, 0)
  assert_eq(found.evaluations, 1 + QUICK_MAX_HALVINGS)
  assert_eq(found.theta, quick_start(data.spec, data.n_params()))
}

///|
test "the settings of the quick estimate are MODEL.md's" {
  assert_eq(QUICK_MEMORY, 8)
  assert_eq(QUICK_MAX_ITERATIONS, 2000)
  assert_eq(QUICK_MAX_HALVINGS, 40)
  assert_eq(QUICK_GRADIENT_TOLERANCE, 1.0e-6)
  assert_eq(QUICK_IMPROVEMENT_TOLERANCE, 1.0e-12)
  assert_eq(QUICK_ARMIJO, 1.0e-4)
  assert_eq(QUICK_CURVATURE, 1.0e-10)
  assert_eq(EC_START_INSET, 0.01)
}
