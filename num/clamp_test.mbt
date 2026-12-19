///|
test "clamp keeps a value within its bounds and a NaN as a NaN" {
  assert_eq(@num.clamp(0.5, 0.0, 1.0), 0.5)
  assert_eq(@num.clamp(-2.0, 0.0, 1.0), 0.0)
  assert_eq(@num.clamp(3.0, 0.0, 1.0), 1.0)
  assert_eq(@num.clamp(1.0, 0.0, 1.0), 1.0)
  assert_true(@num.clamp(0.0 / 0.0, 0.0, 1.0).is_nan())
}
