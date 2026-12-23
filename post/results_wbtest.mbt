///|
test "the baseline share is the baseline over baseline and contributions" {
  assert_eq(baseline_share([3.0, 1.0], [], [1.0, 3.0]), 0.5)
  assert_eq(baseline_share([-1.0, 0.0], [], [2.0]), -1.0)
  assert_eq(baseline_share([2.0], [], []), 1.0)
  assert_eq(baseline_share([1.0], [2.0, -1.0], [2.0]), 0.5)
}
