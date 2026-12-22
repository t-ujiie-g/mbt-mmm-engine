///|
#derive(FromJson)
priv struct NumberCase {
  text : String
  bits : String?
  blank : Bool?
  error : Bool?
}

///|
#derive(FromJson)
priv struct DateCase {
  text : String
  kind : String?
  day : Int32?
  error : Bool?
}

///|
#derive(FromJson)
priv struct CellsLimits {
  min_year : Int32
  max_year : Int32
}

///|
#derive(FromJson)
priv struct CellsGolden {
  limits : CellsLimits
  numbers : Array[NumberCase]
  dates : Array[DateCase]
}

///|
fn cells_golden() -> CellsGolden raise {
  @json.from_json(@json.parse(@testdata.text_golden))
}

///|
/// The 64 bits of a double as 16 lower-case hexadecimal digits, as text.json writes them.
fn hex_bits(value : Double) -> String {
  let bits = value.reinterpret_as_uint64()
  let digits = "0123456789abcdef"
  let out = StringBuilder()
  for i in 0..<16 {
    let nibble = ((bits >> (60 - 4 * i)) & 15UL).to_int()
    out.write_view(digits[nibble:nibble + 1])
  }
  out.to_string()
}

///|
test "hex_bits writes the bits as text.json does" {
  assert_eq(hex_bits(0.0), "0000000000000000")
  assert_eq(hex_bits(7.0), "401c000000000000")
  assert_eq(hex_bits(-0.0), "8000000000000000")
}

///|
test "read_number gives the bits, the blank or the refusal of every case of text.json" {
  let golden = cells_golden()
  assert_true(golden.numbers.length() > 100)
  for case in golden.numbers {
    let read = Ok(@table.read_number(case.text)) catch { e => Err(e) }
    match (case.bits, case.blank, read) {
      (Some(bits), _, Ok(Some(value))) => assert_eq(hex_bits(value), bits)
      (_, Some(true), Ok(None)) => ()
      (None, None, Err(_)) => assert_eq(case.error, Some(true))
      _ => fail("\{case.text} was not read as text.json says")
    }
  }
}

///|
test "read_date gives the kind and day, or the refusal, of every case of text.json" {
  let golden = cells_golden()
  assert_true(golden.dates.length() > 90)
  for case in golden.dates {
    let read = Ok(@table.read_date(case.text)) catch { e => Err(e) }
    match (case.kind, case.day, read) {
      (Some("day"), Some(day), Ok((Day, got))) => assert_eq(got, day)
      (Some("month"), Some(day), Ok((Month, got))) => assert_eq(got, day)
      (None, None, Err(_)) => assert_eq(case.error, Some(true))
      _ => fail("\{case.text} was not read as text.json says")
    }
  }
}

///|
test "the limits of text.json are the constants" {
  let limits = cells_golden().limits
  assert_eq(
    (limits.min_year, limits.max_year),
    (@table.MIN_YEAR, @table.MAX_YEAR),
  )
}
