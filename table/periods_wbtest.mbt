///|
test "next_month goes from December to January" {
  assert_eq(
    next_month(days_from_civil(2026, 12, 1)),
    days_from_civil(2027, 1, 1),
  )
  assert_eq(
    next_month(days_from_civil(2026, 2, 1)),
    days_from_civil(2026, 3, 1),
  )
}

///|
test "period_start of each granularity" {
  let thursday = days_from_civil(2026, 1, 8)
  assert_eq(period_start(thursday, Daily), thursday)
  assert_eq(period_start(thursday, Weekly), days_from_civil(2026, 1, 5))
  assert_eq(period_start(thursday, Monthly), days_from_civil(2026, 1, 1))
}
