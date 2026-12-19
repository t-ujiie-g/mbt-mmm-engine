///|
test "summarize takes the mean and NumPy's quantiles" {
  // 5 values: the quantiles sit at positions 0.2, 2 and 3.8.
  let got = @post.summarize([4.0, 1.0, 3.0, 2.0, 10.0])
  assert_eq(got.mean, 4.0)
  assert_eq(got.q05, 1.2)
  assert_eq(got.q50, 3.0)
  // NumPy's value: from the upper value, 10 - 6 (1 - 0.7999999999999998).
  assert_eq(got.q95, 8.799999999999999)
}

///|
test "summarize interpolates from the upper value from halfway on" {
  // 3 values: 5% at position 0.1, 95% at 1.9, 50% exactly on the middle one.
  let got = @post.summarize([0.0, 1.0, 1.0e16])
  assert_eq(got.q05, 0.1)
  assert_eq(got.q50, 1.0)
  // NumPy's value. Interpolated from the lower value it would be 9e15.
  assert_eq(got.q95, 8999999999999999.0)
}

///|
test "summarize of one value is that value" {
  let got = @post.summarize([2.5])
  assert_eq((got.mean, got.q05, got.q50, got.q95), (2.5, 2.5, 2.5, 2.5))
}

///|
test "summarize of no value or of a NaN is NaN throughout" {
  for values in [FixedArray::make(0, 0.0), [1.0, @double.not_a_number, 2.0]] {
    let got = @post.summarize(values)
    assert_true(got.mean.is_nan())
    assert_true(got.q05.is_nan())
    assert_true(got.q50.is_nan())
    assert_true(got.q95.is_nan())
  }
}

///|
test "summarize leaves its input in the order it was given" {
  let values : FixedArray[Double] = [3.0, 1.0, 2.0]
  let _ = @post.summarize(values)
  assert_eq(values, [3.0, 1.0, 2.0])
}

///|
test "summarize takes a quantile exactly halfway from the upper value" {
  // Two values: the median sits at position 0.5. NumPy's value is
  // 0.7 - 0.6 * 0.5; from the lower value, 0.1 + 0.6 * 0.5, it would be 0.4.
  let got = @post.summarize([0.7, 0.1])
  assert_eq(got.q50, 0.39999999999999997)
}

///|
test "Summary::missing is what summarize gives without draws" {
  let m = @post.Summary::missing()
  assert_true(
    m.mean.is_nan() && m.q05.is_nan() && m.q50.is_nan() && m.q95.is_nan(),
  )
  assert_eq(@post.summarize([]).mean.is_nan(), true)
}
