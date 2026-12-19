///|
test "within is relative to the expected value" {
  assert_true(@num.within(1000.0 + 0.5e-9, 1000.0, 1.0e-12))
  assert_true(!@num.within(1000.0 + 2.0e-9, 1000.0, 1.0e-12))
  assert_true(!@num.within(1.0e-6 + 1.0e-15, 1.0e-6, 1.0e-12))
  assert_true(@num.within(-2.0, -2.0, 0.0))
}

///|
test "within is absolute when 0 is expected" {
  assert_true(@num.within(0.5e-12, 0.0, 1.0e-12))
  assert_true(!@num.within(-2.0e-12, 0.0, 1.0e-12))
}
