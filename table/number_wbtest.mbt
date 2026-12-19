///|
test "the constants of numbers are the reference's" {
  assert_eq(MANTISSA_DIGITS, 18)
  assert_eq(MAX_EXACT_POWER, 22)
  assert_eq((MAX_DECIMAL_EXPONENT, MIN_DECIMAL_EXPONENT), (308, -326))
  assert_eq(MIN_NORMAL, 2.2250738585072014e-308)
  assert_eq(EXPONENT_CAP, 20000)
}

///|
test "decimal_to_double multiplies or divides once on the exact path" {
  assert_eq(decimal_to_double(0L, 400), 0.0)
  assert_eq(decimal_to_double(3L, 0), 3.0)
  assert_eq(decimal_to_double(125L, -3), 0.125)
  assert_eq(decimal_to_double(9007199254740991L, 22), 9007199254740991.0e22)
  assert_eq(decimal_to_double(3L, -22), 3.0e-22)
  assert_eq(decimal_to_double(1L, 23), 1.0e23)
  assert_eq(decimal_to_double(9007199254740992L, 0), 9007199254740992.0)
}

///|
test "decimal_to_double refuses what is too large or too small" {
  let refused = (mantissa : Int64, exponent : Int32) => {
    try {
      let _ = decimal_to_double(mantissa, exponent)
      None
    } catch {
      e => Some(e)
    }
  }
  assert_true(refused(1L, 309) is Some(TooLarge))
  assert_true(refused(18L, 307) is Some(TooLarge))
  assert_true(refused(1L, 308) is None)
  assert_true(refused(999999999999999999L, -326) is Some(TooSmall))
  assert_true(refused(1L, -308) is Some(TooSmall))
  assert_true(refused(22250738585072014L, -324) is None)
  assert_true(refused(1L, -307) is None)
}
