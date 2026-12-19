// Reading a column of cells as dates or as numbers (FORMATS.md "Input files"), a port of
// `read_date_column` and `read_number_column` in bench/reference/table_reference.py.

///|
/// The rows a column of dates or numbers reports by index; the rest are only counted.
pub const MAX_REPORTED_ROWS : Int32 = 20

///|
/// A column asked for that is not in the rows: an error of the caller, not of the file.
#derive(Debug, Eq)
pub(all) suberror ColumnError {
  /// The index of the column asked for: below 0, at or beyond the cells of a row, or any index
  /// when there are no rows at all (no header).
  NoSuchColumn(Int32)
}

///|
/// What `read_date_column` returns.
///
/// `kinds` and `days` have one entry per data row, in the order of the rows: what `read_date`
/// gives for its cell. A row whose cell is not a date holds the placeholder (`Day`, 0) there;
/// the column is refused when `bad_count` is above 0, so the placeholder is never used.
/// `bad_rows` holds the indices into the rows (the header is 0, the first data row 1) of the
/// first `MAX_REPORTED_ROWS` cells that are not dates, in increasing order, and `bad_count` the
/// number of all of them.
#derive(Debug, Eq)
pub struct DateColumn {
  kinds : Array[DateKind]
  days : Array[Int32]
  bad_rows : Array[Int32]
  bad_count : Int32
}

///|
/// What `read_number_column` returns.
///
/// `values` has one entry per data row, in the order of the rows: what `read_number` gives for
/// its cell, `None` for a blank cell. A row whose cell is not a number holds `None` too; the
/// column is refused when `bad_count` is above 0. `bad_rows` and `bad_count` are as in
/// `DateColumn`.
#derive(Debug, Eq)
pub struct NumberColumn {
  values : Array[Double?]
  bad_rows : Array[Int32]
  bad_count : Int32
}

///|
/// Raises `NoSuchColumn` unless every row, the header first, has a cell at index `column`.
/// Rows from `read_csv` all have as many cells as the header.
fn check_column(
  rows : Array[Array[String]],
  column : Int32,
) -> Unit raise ColumnError {
  if rows.length() == 0 || column < 0 {
    raise NoSuchColumn(column)
  }
  for row in rows {
    if column >= row.length() {
      raise NoSuchColumn(column)
    }
  }
}

///|
/// The cells of column `column` of the data rows (`rows[1:]`; `rows[0]` is the header) as
/// dates, with every cell `read_date` refuses, a blank one included, reported as a bad row
/// (`DateColumn`). Days and months are returned as read, mixed or not: deciding the
/// granularity of the column, and refusing one that mixes them, is done after.
///
/// Raises `NoSuchColumn` when `column` is outside a row: an error of the caller.
pub fn read_date_column(
  rows : Array[Array[String]],
  column : Int32,
) -> DateColumn raise ColumnError {
  check_column(rows, column)
  let kinds : Array[DateKind] = []
  let days : Array[Int32] = []
  let bad_rows : Array[Int32] = []
  let mut bad_count = 0
  for r in 1..<rows.length() {
    let (kind, day) = read_date(rows[r][column]) catch {
      _ => {
        if bad_count < MAX_REPORTED_ROWS {
          bad_rows.push(r)
        }
        bad_count += 1
        (Day, 0)
      }
    }
    kinds.push(kind)
    days.push(day)
  }
  { kinds, days, bad_rows, bad_count, }
}

///|
/// The cells of column `column` of the data rows as numbers. A blank cell is `None` and is not
/// a bad row: what a blank means depends on the role of the column (FORMATS.md "Data
/// preparation"). Every cell `read_number` refuses is a bad row (`NumberColumn`), never a 0.
///
/// Raises `NoSuchColumn` when `column` is outside a row: an error of the caller.
pub fn read_number_column(
  rows : Array[Array[String]],
  column : Int32,
) -> NumberColumn raise ColumnError {
  check_column(rows, column)
  let values : Array[Double?] = []
  let bad_rows : Array[Int32] = []
  let mut bad_count = 0
  for r in 1..<rows.length() {
    let value = read_number(rows[r][column]) catch {
      _ => {
        if bad_count < MAX_REPORTED_ROWS {
          bad_rows.push(r)
        }
        bad_count += 1
        None
      }
    }
    values.push(value)
  }
  { values, bad_rows, bad_count, }
}
