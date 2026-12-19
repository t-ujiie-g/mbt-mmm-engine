///|
test "knot_design matches transforms.json within 1e-12" {
  let cases = golden().knot_design
  assert_eq(cases.length(), 4)
  for case_ in cases {
    let design = @transform.knot_design(case_.n_times, case_.n_knots)
    assert_true(rows_match(design, case_.rows))
  }
}

///|
test "each row of knot_design sums to 1" {
  let n_knots = 5
  let weights = @transform.knot_design(23, n_knots)
  for t in 0..<23 {
    let row = FixedArray::makei(n_knots, k => weights[t * n_knots + k])
    assert_true((@num.sum(row) - 1.0).abs() <= 1.0e-15)
  }
}

///|
test "knot_design refuses no knots and more knots than periods" {
  let none = Ok(@transform.knot_design(5, 0)) catch { e => Err(e) }
  assert_true(none is Err(KnotCount(n_times=5, n_knots=0)))
  let many = Ok(@transform.knot_design(5, 6)) catch { e => Err(e) }
  assert_true(many is Err(KnotCount(n_times=5, n_knots=6)))
  assert_eq(@transform.knot_design(5, 5).length(), 25)
}
