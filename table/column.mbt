///|
/// The rows a column of dates or numbers reports by index; the rest are only counted.
pub const MAX_REPORTED_ROWS : Int32 = 20

///|
/// A column index that is not in every row, the header included: an error of the caller, not
/// of the file.
#derive(Debug, Eq)
pub(all) suberror ColumnError {
  NoSuchColumn(Int32)
}

///|
/// What `read_date_column` returns: one entry per data row, (`Day`, 0) where the cell is not a
/// date, and the rows of the first `MAX_REPORTED_ROWS` such cells (the header is row 0) with the
/// count of all of them. The column is refused when `bad_count` is above 0.
#derive(Debug, Eq)
pub struct DateColumn {
  kinds : Array[DateKind]
  days : Array[Int32]
  bad_rows : Array[Int32]
  bad_count : Int32
}

///|
/// What `read_number_column` returns: one entry per data row, `None` for a blank cell and for a
/// cell that is not a number; `bad_rows` and `bad_count` are as in `DateColumn`.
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
/// The cells of a column of the data rows as dates (`read_date_column` in `table_reference.py`),
/// days and months as read: `detect_granularity` decides and refuses a mix after.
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
/// The cells of a column of the data rows as numbers (`read_number_column`). A blank is not a bad
/// row, its role decides what it means (FORMATS.md "Data preparation"); a bad cell is never 0.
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
