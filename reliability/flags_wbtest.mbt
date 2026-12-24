///|
test "lower" {
  assert_eq(Level::High.lower(Medium), Medium)
  assert_eq(Level::Medium.lower(High), Medium)
  assert_eq(Level::Low.lower(High), Low)
  assert_eq(Level::High.lower(High), High)
  assert_eq(Level::Medium.lower(Low), Low)
}

///|
test "interval_flags: a ratio of exactly a bound is not above it" {
  assert_eq(interval_flags(INTERVAL_LOW + 0.001), [WideInterval])
  assert_eq(interval_flags(INTERVAL_LOW), [ModerateInterval])
  assert_eq(interval_flags(INTERVAL_MEDIUM), [])
}
