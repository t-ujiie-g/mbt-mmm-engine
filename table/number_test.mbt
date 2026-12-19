///|
/// The error `read_number` raises for `text`, if any.
fn number_refusal(text : String) -> @table.NumberError? {
  try {
    let _ = @table.read_number(text)
    None
  } catch {
    e => Some(e)
  }
}

///|
test "read_number says why a cell is not a number" {
  for text in ["-", "1,00", "1e", "12a", "¥¥1", "100円%", "¥100円", "(1)"] {
    assert_true(number_refusal(text) is Some(NotANumber))
  }
  assert_true(number_refusal("1e309") is Some(TooLarge))
  assert_true(number_refusal("-1.8e308") is Some(TooLarge))
  assert_true(number_refusal("1e-400") is Some(TooSmall))
  assert_true(number_refusal("12.5%") is None)
}

///|
test "read_number reads signs, currency, separators, yen and blanks" {
  assert_eq(@table.read_number(""), None)
  assert_eq(@table.read_number(" \t　"), None)
  assert_eq(@table.read_number("-¥ 1,234.5"), Some(-1234.5))
  assert_eq(@table.read_number("$+5"), Some(5.0))
  assert_eq(@table.read_number("１，２００円"), Some(1200.0))
  assert_eq(@table.read_number("−4.5e1"), Some(-45.0))
  assert_eq(@table.read_number("12.5％"), Some(12.5))
  assert_eq(@table.read_number(".5"), Some(0.5))
  assert_eq(@table.read_number("0012"), Some(12.0))
  assert_true(number_refusal("1e99999999999") is Some(TooLarge))
  assert_true(number_refusal("1e-99999999999") is Some(TooSmall))
  guard @table.read_number("-0") is Some(zero) else { fail("-0 is a number") }
  assert_eq(zero.reinterpret_as_uint64(), 0x8000000000000000UL)
}

///|
test "normalise trims blanks at the ends and turns full-width characters to ASCII" {
  assert_eq(@table.normalise("　＋１２．５％　"), "+12.5%")
  assert_eq(@table.normalise(" 2026／1／5 "), "2026/1/5")
  assert_eq(@table.normalise("１　２"), "1　2")
  assert_eq(@table.normalise("媒体−１"), "媒体-1")
  assert_eq(@table.normalise("😀１"), "😀1")
  assert_eq(@table.normalise(""), "")
}

///|
test "read_number keeps 18 significant digits, skips leading zeros and checks every separator" {
  assert_eq(
    @table.read_number("100000000000000009"),
    Some(100000000000000016.0),
  )
  assert_eq(@table.read_number("0000000000000000000001234"), Some(1234.0))
  assert_eq(
    @table.read_number("0.1234567890123456789012345"),
    Some(0.12345678901234568),
  )
  assert_eq(@table.read_number("123,456"), Some(123456.0))
  assert_true(number_refusal("1,23,456") is Some(NotANumber))
  assert_true(number_refusal("1234,567") is Some(NotANumber))
  assert_true(number_refusal("1e4294967296") is Some(TooLarge))
  assert_true(number_refusal("1e-4294967296") is Some(TooSmall))
}
