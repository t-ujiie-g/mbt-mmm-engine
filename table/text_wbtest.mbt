///|
/// The whole of a cell as `Cell::at` gives it.
fn normalised(text : String) -> String {
  let cell = Cell::new(text)
  let out = StringBuilder()
  for i in 0..<cell.length {
    out.write_char(cell.at(i).unsafe_to_char())
  }
  out.to_string()
}

///|
test "a cell read through Cell::at has no blanks at its ends and has full-width characters as ASCII" {
  assert_eq(normalised("　＋１２．５％　"), "+12.5%")
  assert_eq(normalised(" 2026／1／5 "), "2026/1/5")
  assert_eq(normalised("１　２"), "1　2")
  assert_eq(normalised("媒体−１"), "媒体-1")
  assert_eq(normalised(""), "")
}

///|
#derive(FromJson)
priv struct NormaliseCase {
  text : String
  out : String
}

///|
#derive(FromJson)
priv struct NormaliseGolden {
  normalise : Array[NormaliseCase]
}

///|
test "a cell read through Cell::at is the text of every case of text.json" {
  let golden : NormaliseGolden = @json.from_json(
    @json.parse(@testdata.text_golden),
  )
  for case in golden.normalise {
    assert_eq(normalised(case.text), case.out)
  }
}

///|
test "a cell read through Cell::at keeps the full-width characters it does not know" {
  assert_eq(normalised("：ー＝"), "：ー＝")
}
