///|
#derive(FromJson)
priv struct TypedDates {
  kinds : Array[String]
  days : Array[Int32]
  bad_rows : Array[Int32]
  bad_count : Int32
}

///|
#derive(FromJson)
priv struct TypedNumbers {
  bits : Array[Json]
  bad_rows : Array[Int32]
  bad_count : Int32
}

///|
#derive(FromJson)
priv struct TypedColumnCase {
  text : String
  column : Int32
  dates : TypedDates?
  numbers : TypedNumbers?
  error : Bool?
}

///|
#derive(FromJson)
priv struct TypedLimits {
  max_reported_rows : Int32
}

///|
#derive(FromJson)
priv struct TypedGolden {
  limits : TypedLimits
  columns : Array[TypedColumnCase]
}

///|
fn typed_golden() -> TypedGolden raise {
  @json.from_json(@json.parse(@testdata.text_golden))
}

///|
/// The bits text.json gives a number, `None` for its null.
fn bits_or_null(json : Json) -> String? raise {
  match json {
    Null => None
    String(bits) => Some(bits)
    _ => fail("not bits or null")
  }
}

///|
fn kind_name(kind : @table.DateKind) -> String {
  match kind {
    Day => "day"
    Month => "month"
  }
}

///|
/// A column of one header cell and one data row per cell.
fn one_column(cells : Array[String]) -> Array[Array[String]] {
  let rows = [["h"]]
  for cell in cells {
    rows.push([cell])
  }
  rows
}

///|
/// The error a column read raises, or `None` when it reads the column.
fn column_refusal(
  read : (Array[Array[String]], Int32) -> Unit raise @table.ColumnError,
  rows : Array[Array[String]],
  column : Int32,
) -> @table.ColumnError? {
  read(rows, column) catch {
    e => return Some(e)
  }
  None
}

///|
fn read_dates_only(
  rows : Array[Array[String]],
  column : Int32,
) -> Unit raise @table.ColumnError {
  let _ = @table.read_date_column(rows, column)
}

///|
fn read_numbers_only(
  rows : Array[Array[String]],
  column : Int32,
) -> Unit raise @table.ColumnError {
  let _ = @table.read_number_column(rows, column)
}

///|
test "the columns of every case of text.json" {
  let golden = typed_golden()
  assert_eq(golden.limits.max_reported_rows, @table.MAX_REPORTED_ROWS)
  assert_true(golden.columns.length() > 10)
  for case_ in golden.columns {
    let rows = @table.read_csv(case_.text).rows
    let msg = "column \{case_.column} of \{case_.text}"
    match (case_.dates, case_.numbers, case_.error) {
      (Some(dates), Some(numbers), None) => {
        let read = @table.read_date_column(rows, case_.column)
        assert_eq(read.kinds.map(kind_name), dates.kinds, msg~)
        assert_eq(read.days, dates.days, msg~)
        assert_eq(read.bad_rows, dates.bad_rows, msg~)
        assert_eq(read.bad_count, dates.bad_count, msg~)
        let read = @table.read_number_column(rows, case_.column)
        assert_eq(
          read.values.map(v => v.map(hex_bits)),
          numbers.bits.map(bits_or_null),
          msg~,
        )
        assert_eq(read.bad_rows, numbers.bad_rows, msg~)
        assert_eq(read.bad_count, numbers.bad_count, msg~)
      }
      (None, None, Some(true)) => {
        assert_eq(
          column_refusal(read_dates_only, rows, case_.column),
          Some(NoSuchColumn(case_.column)),
          msg~,
        )
        assert_eq(
          column_refusal(read_numbers_only, rows, case_.column),
          Some(NoSuchColumn(case_.column)),
          msg~,
        )
      }
      _ => fail("malformed case: " + msg)
    }
  }
}

///|
test "read_date_column reports every cell that is not a date with its row" {
  let rows = one_column([
    "2026-01-05", "", "2026-02-30", "2026/1", "abc", "2026-01-19 01:00",
  ])
  let read = @table.read_date_column(rows, 0)
  assert_eq(read.bad_rows, [2, 3, 5, 6])
  assert_eq(read.bad_count, 4)
  assert_eq(read.kinds, [Day, Day, Day, Month, Day, Day])
  assert_eq(read.days, [
    @table.days_from_civil(2026, 1, 5),
    0,
    0,
    @table.days_from_civil(2026, 1, 1),
    0,
    0,
  ])
}

///|
test "read_date_column returns mixed days and months as read" {
  let read = @table.read_date_column(
    one_column(["2026-01", "2026-02-01", "2026年3月"]),
    0,
  )
  assert_eq(read.kinds, [Month, Day, Month])
  assert_eq(read.days, [
    @table.days_from_civil(2026, 1, 1),
    @table.days_from_civil(2026, 2, 1),
    @table.days_from_civil(2026, 3, 1),
  ])
  assert_eq(read.bad_rows, [])
  assert_eq(read.bad_count, 0)
}

///|
test "read_number_column reads blanks as None and reports the cells that are not numbers" {
  let rows = one_column([
    "10", "", " 　", "abc", "(1200)", "1e400", "-0", "0", "1,500円",
  ])
  let read = @table.read_number_column(rows, 0)
  assert_eq(read.bad_rows, [4, 5, 6])
  assert_eq(read.bad_count, 3)
  assert_eq(read.values.map(v => v.map(hex_bits)), [
    Some(hex_bits(10.0)),
    None,
    None,
    None,
    None,
    None,
    Some(hex_bits(-0.0)),
    Some(hex_bits(0.0)),
    Some(hex_bits(1500.0)),
  ])
}

///|
test "a column reads the other columns of its rows not at all" {
  let rows = [["date", "kpi"], ["2026-01-05", "x"], ["y", "12"]]
  let dates = @table.read_date_column(rows, 0)
  assert_eq(dates.bad_rows, [2])
  let numbers = @table.read_number_column(rows, 1)
  assert_eq(numbers.bad_rows, [1])
  assert_eq(numbers.values, [None, Some(12.0)])
}

///|
test "the report keeps MAX_REPORTED_ROWS rows and the true count" {
  assert_eq(@table.MAX_REPORTED_ROWS, 20)
  for n in [19, 20, 21, 1000] {
    let rows = [["a", "b"]]
    for _ in 0..<n {
      rows.push(["x", "y"])
    }
    let expected = Array::makei(if n < 20 { n } else { 20 }, i => i + 1)
    let dates = @table.read_date_column(rows, 0)
    assert_eq(dates.bad_rows, expected, msg="dates, \{n} bad")
    assert_eq(dates.bad_count, n)
    assert_eq(dates.days.length(), n)
    let numbers = @table.read_number_column(rows, 1)
    assert_eq(numbers.bad_rows, expected, msg="numbers, \{n} bad")
    assert_eq(numbers.bad_count, n)
    assert_eq(numbers.values.length(), n)
  }
}

///|
test "the report keeps the first bad rows when good ones come before" {
  let cells : Array[String] = []
  for _ in 0..<30 {
    cells.push("1")
  }
  for _ in 0..<30 {
    cells.push("x")
  }
  let read = @table.read_number_column(one_column(cells), 0)
  assert_eq(read.bad_rows, Array::makei(20, i => i + 31))
  assert_eq(read.bad_count, 30)
}

///|
test "only the header gives empty columns" {
  let dates = @table.read_date_column([["date"]], 0)
  assert_eq(
    (dates.kinds, dates.days, dates.bad_rows, dates.bad_count),
    ([], [], [], 0),
  )
  let numbers = @table.read_number_column([["kpi"]], 0)
  assert_eq((numbers.values, numbers.bad_rows, numbers.bad_count), ([], [], 0))
}

///|
test "a column outside the rows is refused" {
  let rows = [["date", "kpi"], ["2026-01-05", "1"]]
  let short = [["date", "kpi"], ["2026-01-05"]]
  for read in [read_dates_only, read_numbers_only] {
    assert_eq(column_refusal(read, rows, 0), None)
    assert_eq(column_refusal(read, rows, 1), None)
    assert_eq(column_refusal(read, rows, -1), Some(NoSuchColumn(-1)))
    assert_eq(column_refusal(read, rows, 2), Some(NoSuchColumn(2)))
    assert_eq(column_refusal(read, rows, 100), Some(NoSuchColumn(100)))
    assert_eq(column_refusal(read, [], 0), Some(NoSuchColumn(0)))
    assert_eq(column_refusal(read, short, 0), None)
    assert_eq(column_refusal(read, short, 1), Some(NoSuchColumn(1)))
  }
}

///|
test "a Japanese export read with read_csv" {
  let text =
    #|日付,媒体,費用,表示回数
    #|2026年1月5日,テレビ,"￥1,200,000",３４５６７８
    #|２０２６/１/１２,検索,,"12,345"
    #|2026/1/19,検索,350000円,-
  let rows = @table.read_csv(text).rows
  let dates = @table.read_date_column(rows, 0)
  assert_eq(dates.kinds, [Day, Day, Day])
  assert_eq(dates.days, [
    @table.days_from_civil(2026, 1, 5),
    @table.days_from_civil(2026, 1, 12),
    @table.days_from_civil(2026, 1, 19),
  ])
  assert_eq(dates.bad_count, 0)
  let spend = @table.read_number_column(rows, 2)
  assert_eq(spend.values, [Some(1200000.0), None, Some(350000.0)])
  assert_eq(spend.bad_count, 0)
  let impressions = @table.read_number_column(rows, 3)
  assert_eq(impressions.values, [Some(345678.0), Some(12345.0), None])
  assert_eq((impressions.bad_rows, impressions.bad_count), ([3], 1))
  let media = @table.read_date_column(rows, 1)
  assert_eq((media.bad_rows, media.bad_count), ([1, 2, 3], 3))
}
