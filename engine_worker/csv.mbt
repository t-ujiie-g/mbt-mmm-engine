// A CSV file dropped on a page: its rows and its columns read as numbers or dates, and the long
// rows split into channels (FORMATS.md "Input files", "Column roles").

///|
/// The most UTF-8 bytes a file of `MAX_FILE_BYTES` can become: a half-width katakana is one byte in
/// Shift_JIS and three in UTF-8 (FORMATS.md "Input files", "Limits").
const MAX_TEXT_BYTES : Int32 = 3 * @table.MAX_FILE_BYTES

///|
/// The CSV file read last: its rows, the header first.
let csv : Ref[@table.CsvTable?] = Ref(None)

///|
/// Reads the input, the UTF-8 text of a file, as CSV and keeps its rows;
/// `delimiter` is 0 to detect it, or its code point. Returns 6 (the f64s
/// written), `ERROR_CSV`, or `ERROR_INPUT` for text that is not UTF-8.
#export_name("mmm_read_csv")
pub fn read_csv(delimiter : Int32) -> Int32 {
  csv.val = None
  guard @wasmio.input_length() <= MAX_TEXT_BYTES else {
    return refused_csv(TooLarge)
  }
  let text = @utf8.decode(@wasmio.input_bytes()) catch {
    _ => return ERROR_INPUT
  }
  let asked = if delimiter == 0 {
    None
  } else {
    guard delimiter.to_char() is Some(c) else { return ERROR_INPUT }
    Some(c)
  }
  let read = @table.read_csv(text, delimiter?=asked) catch {
    UnsupportedDelimiter(_) => return ERROR_INPUT
    error => return refused_csv(error)
  }
  csv.val = Some(read)
  written([
    read.delimiter.to_int().to_double(),
    read.rows.length().to_double(),
    read.rows[0].length().to_double(),
    read.skipped_lines.to_double(),
    read.padded_rows.to_double(),
    read.trimmed_rows.to_double(),
  ])
}

///|
/// Forgets the CSV file read last.
#export_name("mmm_drop_csv")
pub fn drop_csv() -> Unit {
  csv.val = None
}

///|
/// Writes, packed, up to `count` rows of the CSV file read last from row
/// `first` (the header is row 0). Returns the number of bytes, or `ERROR_INPUT`
/// without a file or for a `first` outside its rows.
#export_name("mmm_csv_rows")
pub fn csv_rows(first : Int32, count : Int32) -> Int32 {
  guard csv.val is Some(read) &&
    first >= 0 &&
    first < read.rows.length() &&
    count >= 0 else {
    return ERROR_INPUT
  }
  let last = if count > read.rows.length() - first {
    read.rows.length()
  } else {
    first + count
  }
  let w = @wasmio.Writer::new()
  w.i32(last - first)
  for r in first..<last {
    let row = read.rows[r]
    w.i32(row.length())
    for cell in row {
      w.string(cell)
    }
  }
  written_bytes(w.to_bytes())
}

///|
/// Appends the rows a column reports and the number of all of them.
fn put_bad(
  out : Array[Double],
  bad_count : Int32,
  bad_rows : Array[Int32],
) -> Unit {
  out.push(bad_count.to_double())
  out.push(bad_rows.length().to_double())
  for r in bad_rows {
    out.push(r.to_double())
  }
}

///|
/// Reads column `column` of the CSV file read last as numbers: the values (NaN
/// for a blank or a bad cell) and the bad cells. Returns the number of f64s, or
/// `ERROR_INPUT` without a file or such a column.
#export_name("mmm_read_numbers")
pub fn read_numbers(column : Int32) -> Int32 {
  guard csv.val is Some(read) else { return ERROR_INPUT }
  let found = @table.read_number_column(read.rows, column) catch {
    _ => return ERROR_INPUT
  }
  let out = [found.values.length().to_double()]
  for v in found.values {
    out.push(v.unwrap_or(@double.not_a_number))
  }
  put_bad(out, found.bad_count, found.bad_rows)
  written(FixedArray::from_array(out))
}

///|
/// Reads column `column` of the CSV file read last as dates: their kinds, days
/// and bad cells, then the column's granularity (-1 when it has none). Returns
/// the number of f64s, or `ERROR_INPUT` without a file or such a column.
#export_name("mmm_read_dates")
pub fn read_dates(column : Int32) -> Int32 {
  guard csv.val is Some(read) else { return ERROR_INPUT }
  let found = @table.read_date_column(read.rows, column) catch {
    _ => return ERROR_INPUT
  }
  let out = [found.days.length().to_double()]
  for kind in found.kinds {
    out.push(if kind is Month { 1.0 } else { 0.0 })
  }
  for day in found.days {
    out.push(day.to_double())
  }
  put_bad(out, found.bad_count, found.bad_rows)
  let granularity = if found.bad_count > 0 {
    -1
  } else {
    granularity_code(@table.detect_granularity(found.kinds, found.days)) catch {
      _ => -1
    }
  }
  out.push(granularity.to_double())
  written(FixedArray::from_array(out))
}

///|
/// The CSV file read last, or None without one or when it lacks one of `columns`.
fn file_with(columns : Array[Int32]) -> @table.CsvTable? {
  guard csv.val is Some(read) &&
    columns.iter().all(c => c >= 0 && c < read.rows[0].length()) else {
    return None
  }
  Some(read)
}

///|
/// The cells of column `column` in the data rows of a file.
fn column_cells(read : @table.CsvTable, column : Int32) -> Array[String] {
  Array::makei(read.rows.length() - 1, row => read.rows[row + 1][column])
}

///|
/// A packed list of pairs of strings: a value and the group it is put in.
fn read_groups(r : @wasmio.Reader) -> Array[(String, String)] {
  // The smallest packed size of a pair of strings bounds their count.
  Array::makei(r.count(8), _ => (r.string(), r.string()))
}

///|
/// The long rows in the input of a split: their days, values and groups, or `None` when it is not
/// packed so or has not one day and one value per data row of `read`.
fn split_input(read : @table.CsvTable) -> SplitInput? {
  let n = read.rows.length() - 1
  let r = @wasmio.Reader::new(@wasmio.input_bytes())
  let days = r.i32s()
  let values = r.f64s().map(nan_to_none)
  let groups = read_groups(r)
  guard r.ok() && r.at_end() && days.length() == n && values.length() == n else {
    return None
  }
  Some({ days, values, groups, })
}

///|
priv struct SplitInput {
  days : Array[Int32]
  values : Array[Double?]
  groups : Array[(String, String)]
}

///|
/// Splits the long rows of the CSV file read last by the values of column
/// `column` (FORMATS.md "Column roles", `split`). Returns the number of bytes,
/// `ERROR_PREPARE`, or `ERROR_INPUT` for input that does not match its rows.
#export_name("mmm_split")
pub fn split(column : Int32) -> Int32 {
  guard file_with([column]) is Some(read) &&
    split_input(read) is Some({ days, values, groups, }) else {
    return ERROR_INPUT
  }
  let cells = column_cells(read, column)
  let (names, sorted, series) = @table.split_sum(
    days,
    @table.group_keys(cells, groups),
    values,
  ) catch {
    error => return refused_prepare(error)
  }
  let w = @wasmio.Writer::new()
  write_strings(w, names)
  w.i32s(sorted)
  for values in series {
    w.f64s(values)
  }
  written_bytes(w.to_bytes())
}

///|
/// The distinct values of column `column` of the CSV file read last, each with
/// the sum of one numeric column over its rows: what a screen groups into
/// channels. Returns the number of bytes, `ERROR_PREPARE`, or `ERROR_INPUT`.
#export_name("mmm_split_values")
pub fn split_values(column : Int32) -> Int32 {
  guard file_with([column]) is Some(read) else { return ERROR_INPUT }
  let n = read.rows.length() - 1
  let r = @wasmio.Reader::new(@wasmio.input_bytes())
  let values = r.f64s().map(nan_to_none)
  guard r.ok() && r.at_end() && values.length() == n else { return ERROR_INPUT }
  let cells = column_cells(read, column)
  let (names, totals) = @table.split_values(cells, values) catch {
    error => return refused_prepare(error)
  }
  let w = @wasmio.Writer::new()
  write_strings(w, names)
  w.f64s(FixedArray::from_array(totals))
  written_bytes(w.to_bytes())
}
