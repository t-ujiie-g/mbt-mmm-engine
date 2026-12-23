///|
test "correlation" {
  assert_true(
    @num.within(correlation([1.0, 2.0, 3.0], [3.0, 2.0, 1.0]), -1.0, 1.0e-15),
  )
  assert_true(
    @num.within(correlation([1.0, 2.0, 4.0], [1.0, 2.0, 4.0]), 1.0, 1.0e-15),
  )
  assert_true(correlation([1.0, 1.0, 1.0], [1.0, 2.0, 3.0]).is_nan())
  assert_true(correlation([1.0, 2.0], [5.0, 5.0]).is_nan())
}
