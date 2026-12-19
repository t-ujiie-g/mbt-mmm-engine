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

///|

///|
test "lower" {
  assert_eq(Level::High.lower(Medium), Medium)
  assert_eq(Level::Medium.lower(High), Medium)
  assert_eq(Level::Low.lower(High), Low)
  assert_eq(Level::High.lower(High), High)
  assert_eq(Level::Medium.lower(Low), Low)
}

///|
test "trades_off has its name" {
  assert_eq(Flag::TradesOff.name(), "trades_off")
  assert_false(Flag::TradesOff.lowers_to_low())
}
