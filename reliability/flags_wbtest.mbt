///|
test "lower" {
  assert_eq(Level::High.lower(Medium), Medium)
  assert_eq(Level::Medium.lower(High), Medium)
  assert_eq(Level::Low.lower(High), Low)
  assert_eq(Level::High.lower(High), High)
  assert_eq(Level::Medium.lower(Low), Low)
}
