///|
#derive(FromJson)
priv struct NormaliseCase {
  text : String
  out : String
}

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
priv struct CalendarCase {
  day : Int32
  year : Int32
  month : Int32
  day_of_month : Int32
  weekday : Int32
  days_in_month : Int32
  text : String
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
  normalise : Array[NormaliseCase]
  numbers : Array[NumberCase]
  dates : Array[DateCase]
  calendar : Array[CalendarCase]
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
test "normalise gives the text of every case of text.json" {
  for case in cells_golden().normalise {
    assert_eq(@table.normalise(case.text), case.out)
  }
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
test "the calendar gives every case of text.json" {
  for case in cells_golden().calendar {
    assert_eq(
      @table.civil_from_days(case.day),
      (case.year, case.month, case.day_of_month),
    )
    assert_eq(
      @table.days_from_civil(case.year, case.month, case.day_of_month),
      case.day,
    )
    assert_eq(@table.weekday(case.day), case.weekday)
    // The month of the day has `days_in_month` days: its last day is that many days after its
    // first, and the next day starts a month.
    let first = @table.days_from_civil(case.year, case.month, 1)
    let last = first + case.days_in_month - 1
    assert_eq(
      @table.civil_from_days(last),
      (case.year, case.month, case.days_in_month),
    )
    assert_eq(@table.civil_from_days(last + 1).2, 1)
    assert_eq(@table.format_day(case.day), case.text)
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

///|
test "normalise leaves the full-width characters it does not know" {
  assert_eq(@table.normalise("：ー＝"), "：ー＝")
}
