///|
/// The error `read_csv` raises, or `None` when it reads the text.
fn read_error(
  text : String,
  delimiter? : Char,
  max_file_bytes? : Int32,
  max_rows? : Int32,
  max_columns? : Int32,
  max_field_length? : Int32,
  max_cells? : Int32,
) -> @table.CsvError? {
  let _ = @table.read_csv(
    text,
    delimiter?,
    max_file_bytes?,
    max_rows?,
    max_columns?,
    max_field_length?,
    max_cells?,
  ) catch {
    e => return Some(e)
  }
  None
}

///|
fn golden_section(name : String) -> Array[Json] raise {
  guard @json.parse(@testdata.text_golden) is Object(golden) &&
    golden.get(name) is Some(Array(cases)) else {
    fail("no section " + name + " in text.json")
  }
  cases
}

///|
fn json_string(json : Json?) -> String raise {
  guard json is Some(String(s)) else { fail("not a string") }
  s
}

///|
fn json_int(json : Json?) -> Int32 raise {
  guard json is Some(Number(x, ..)) else { fail("not a number") }
  x.to_int()
}

///|
fn json_char(s : String) -> Char raise {
  guard s.length() == 1 else { fail("not one character") }
  s.get_char(0).unwrap()
}

///|
fn json_rows(json : Json?) -> Array[Array[String]] raise {
  guard json is Some(Array(rows)) else { fail("no rows") }
  rows.map(row => {
    guard row is Array(cells) else { fail("not a row") }
    cells.map(cell => json_string(Some(cell)))
  })
}

///|
test "read_csv matches every csv case of text.json" {
  let cases = golden_section("csv")
  assert_true(cases.length() > 0)
  for case_ in cases {
    guard case_ is Object(c) && c.get("limits") is Some(Object(limits)) else {
      fail("malformed case")
    }
    let text = json_string(c.get("text"))
    let delimiter = match c.get("delimiter") {
      Some(Null) => None
      d => Some(json_char(json_string(d)))
    }
    let max_file_bytes = json_int(limits.get("max_file_bytes"))
    let max_rows = json_int(limits.get("max_rows"))
    let max_columns = json_int(limits.get("max_columns"))
    let max_field_length = json_int(limits.get("max_field_length"))
    let max_cells = json_int(limits.get("max_cells"))
    let read = () => {
      @table.read_csv(
        text,
        delimiter?,
        max_file_bytes~,
        max_rows~,
        max_columns~,
        max_field_length~,
        max_cells~,
      )
    }
    match (c.get("table"), c.get("error")) {
      (Some(Object(t)), None) => {
        let table = read()
        let msg = "text \{text}"
        assert_eq(
          table.delimiter,
          json_char(json_string(t.get("delimiter"))),
          msg~,
        )
        assert_eq(table.rows, json_rows(t.get("rows")), msg~)
        assert_eq(table.skipped_lines, json_int(t.get("skipped_lines")), msg~)
        assert_eq(table.padded_rows, json_int(t.get("padded_rows")), msg~)
        assert_eq(table.trimmed_rows, json_int(t.get("trimmed_rows")), msg~)
      }
      (None, Some(Object(e))) => {
        let error = try read() catch {
          e => e
        } noraise {
          _ => fail("text \{text}: no error")
        }
        assert_eq(error.kind(), json_string(e.get("kind")), msg="text \{text}")
        assert_eq(error.row(), json_int(e.get("row")), msg="text \{text}")
      }
      _ => fail("malformed case")
    }
  }
}

///|
test "the limits are those of FORMATS.md and text.json" {
  assert_eq(@table.MAX_FILE_BYTES, 50 * 1024 * 1024)
  assert_eq(@table.MAX_ROWS, 1_000_000)
  assert_eq(@table.MAX_COLUMNS, 500)
  assert_eq(@table.MAX_FIELD_LENGTH, 10_000)
  assert_eq(@table.MAX_CELLS, 10_000_000)
  assert_eq(@table.DELIMITER_LINES, 10)
  guard @json.parse(@testdata.text_golden) is Object(golden) &&
    golden.get("limits") is Some(Object(limits)) else {
    fail("no limits in text.json")
  }
  assert_eq(json_int(limits.get("max_file_bytes")), @table.MAX_FILE_BYTES)
  assert_eq(json_int(limits.get("max_rows")), @table.MAX_ROWS)
  assert_eq(json_int(limits.get("max_columns")), @table.MAX_COLUMNS)
  assert_eq(json_int(limits.get("max_field_length")), @table.MAX_FIELD_LENGTH)
  assert_eq(json_int(limits.get("max_cells")), @table.MAX_CELLS)
  assert_eq(json_int(limits.get("delimiter_lines")), @table.DELIMITER_LINES)
}

///|
test "read_csv applies the default limits" {
  // A field of exactly @table.MAX_FIELD_LENGTH passes and one more unit fails.
  let long = "x".repeat(@table.MAX_FIELD_LENGTH)
  let ok = @table.read_csv("a\n\{long}\n")
  assert_eq(ok.rows[1][0].length(), @table.MAX_FIELD_LENGTH)
  assert_true(read_error("a\n\{long}x\n") is Some(FieldTooLong(row=2)))
  // @table.MAX_COLUMNS cells pass, one more fails.
  let header = Array::make(@table.MAX_COLUMNS, "c").join(",")
  assert_eq(
    @table.read_csv("\{header}\n1\n").rows[0].length(),
    @table.MAX_COLUMNS,
  )
  assert_true(read_error("\{header},c\n1\n") is Some(TooManyColumns(row=1)))
}

///|
test "read_csv: the cell limit counts short rows as wide as the header" {
  let text = "a,b,c\n1\n\n2\n"
  assert_eq(@table.read_csv(text, max_cells=9).rows, [
    ["a", "b", "c"],
    ["1", "", ""],
    ["2", "", ""],
  ])
  assert_true(read_error(text, max_cells=8) is Some(TooManyCells(row=4)))
  assert_true(
    read_error("a,b\n1,2\n", max_cells=3) is Some(TooManyCells(row=2)),
  )
  // A cell beyond the header is refused as such before the cells are counted.
  assert_true(
    read_error("a,b\n1,2,3\n", max_cells=2) is Some(ExtraCells(row=2)),
  )
  let error = read_error("a,b\n1,2\n", max_cells=3).unwrap()
  assert_eq((error.kind(), error.row()), ("too_many_cells", 2))
}

///|
test "read_csv: the default cell limit refuses short rows under a wide header" {
  let header = Array::make(@table.MAX_COLUMNS, "c").join(",")
  let rows = @table.MAX_CELLS / @table.MAX_COLUMNS
  let fits = "\{header}\n" + "x\n".repeat(rows - 1)
  assert_eq(@table.read_csv(fits).rows.length(), rows)
  assert_true(
    read_error(fits + "x\n") is Some(TooManyCells(row=r)) && r == rows + 1,
  )
}

///|
test "read_csv: the size limit at exactly the limit and one above" {
  let text = "a\n1\n"
  assert_eq(@table.read_csv(text, max_file_bytes=4).rows, [["a"], ["1"]])
  assert_true(read_error(text, max_file_bytes=3) is Some(TooLarge))
}

///|
test "read_csv: the row limit counts the header" {
  let text = "a\n1\n2\n"
  assert_eq(@table.read_csv(text, max_rows=3).rows.length(), 3)
  assert_true(read_error(text, max_rows=2) is Some(TooManyRows(row=3)))
}

///|
test "read_csv: the column limit at exactly the limit and one above" {
  let text = "a,b\n1,2\n"
  assert_eq(@table.read_csv(text, max_columns=2).rows[1], ["1", "2"])
  assert_true(read_error(text, max_columns=1) is Some(TooManyColumns(row=1)))
}

///|
test "read_csv: the field limit, quoted and unquoted, at the limit and one above" {
  assert_eq(@table.read_csv("abc\n1\n", max_field_length=3).rows[0], ["abc"])
  assert_true(
    read_error("abc\n1\n", max_field_length=2) is Some(FieldTooLong(row=1)),
  )
  // `""` counts as one quote.
  assert_eq(@table.read_csv("\"a\"\"b\"\n1\n", max_field_length=3).rows[0], [
    "a\"b",
  ])
  assert_true(
    read_error("\"a\"\"b\"\n1\n", max_field_length=2)
    is Some(FieldTooLong(row=1)),
  )
  assert_true(
    read_error("a\n1\n\"xy\"\"\n", max_field_length=2)
    is Some(FieldTooLong(row=3)),
  )
}

///|
test "read_csv: every error path" {
  assert_true(read_error("a\n\"1\n") is Some(UnclosedQuote(row=2)))
  assert_true(read_error("a\n\"1\"x\n") is Some(AfterQuote(row=2)))
  assert_true(read_error("a\n1,2\n") is Some(ExtraCells(row=2)))
  assert_true(read_error("a,b\n") is Some(NoRows))
  assert_true(read_error("") is Some(NoRows))
  assert_true(
    read_error("a\n1\n", delimiter='|') is Some(UnsupportedDelimiter('|')),
  )
}

///|
test "read_csv: an explicit delimiter overrides detection" {
  let text = "a;b,c\n1;2,3\n"
  assert_eq(@table.read_csv(text).delimiter, ',')
  let t = @table.read_csv(text, delimiter=';')
  assert_eq(t.delimiter, ';')
  assert_eq(t.rows, [["a", "b,c"], ["1", "2,3"]])
  assert_eq(@table.read_csv("a\tb\n1\t2", delimiter='\t').rows[1], ["1", "2"])
}

///|
test "read_csv: line counting inside quotes and across empty lines" {
  // A quoted `\r\n` counts one line, a lone `\r` or `\n` one each.
  assert_true(
    read_error("a\n\"x\r\ny\"\n\n\"p\rq\nr\",z\n") is Some(ExtraCells(row=5)),
  )
  assert_true(
    read_error("a\n\"x\r\ny\"\n\n\"p\rq\nr\"\n1,2\n") is Some(ExtraCells(row=8)),
  )
  let t = @table.read_csv("\u{FEFF}a,b\n\n\n1,2\r\n\r\n3\n4,,\n")
  assert_eq(t.rows, [["a", "b"], ["1", "2"], ["3", ""], ["4", ""]])
  assert_eq(t.skipped_lines, 3)
  assert_eq(t.padded_rows, 1)
  assert_eq(t.trimmed_rows, 1)
}

///|
test "read_csv keeps characters outside ASCII and surrogate pairs" {
  let t = @table.read_csv("媒体,🙂\n\"テレビ,\"\"🙂\"\"\",x🙂y\n")
  assert_eq(t.rows[0], ["媒体", "🙂"])
  assert_eq(t.rows[1], ["テレビ,\"🙂\"", "x🙂y"])
}

///|
test "CsvError kind and row" {
  assert_eq(@table.CsvError::TooLarge.kind(), "too_large")
  assert_eq(@table.CsvError::TooLarge.row(), -1)
  assert_eq(@table.CsvError::TooManyRows(row=1).kind(), "too_many_rows")
  assert_eq(@table.CsvError::TooManyColumns(row=2).kind(), "too_many_columns")
  assert_eq(@table.CsvError::FieldTooLong(row=3).kind(), "field_too_long")
  assert_eq(@table.CsvError::UnclosedQuote(row=4).kind(), "unclosed_quote")
  assert_eq(@table.CsvError::AfterQuote(row=5).kind(), "after_quote")
  assert_eq(@table.CsvError::ExtraCells(row=6).kind(), "extra_cells")
  assert_eq(@table.CsvError::NoRows.kind(), "no_rows")
  assert_eq(@table.CsvError::NoRows.row(), -1)
  assert_eq(
    @table.CsvError::UnsupportedDelimiter('|').kind(),
    "unsupported_delimiter",
  )
  assert_eq(@table.CsvError::UnsupportedDelimiter('|').row(), -1)
  let errors : Array[@table.CsvError] = [
    TooManyRows(row=1),
    TooManyColumns(row=2),
    FieldTooLong(row=3),
    UnclosedQuote(row=4),
    AfterQuote(row=5),
    ExtraCells(row=6),
  ]
  let rows = errors.map(e => e.row())
  assert_eq(rows, [1, 2, 3, 4, 5, 6])
}
