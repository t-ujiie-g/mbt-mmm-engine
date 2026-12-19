///|
/// The largest file accepted, in bytes (FORMATS.md "Input files").
pub const MAX_FILE_BYTES : Int32 = 52428800

///|
/// The most rows a file may have, the header included.
pub const MAX_ROWS : Int32 = 1000000

///|
/// The most cells a row may have.
pub const MAX_COLUMNS : Int32 = 500

///|
/// The longest field, in UTF-16 code units.
pub const MAX_FIELD_LENGTH : Int32 = 10000

///|
/// The most cells a file may have once its rows are as wide as the header: rows times columns.
pub const MAX_CELLS : Int32 = 10000000

///|
/// The number of non-empty lines the delimiter is decided from.
pub const DELIMITER_LINES : Int32 = 10

///|
/// The candidate delimiters, in the order that settles a tie.
let delimiters : FixedArray[Char] = [',', '\t', ';']

///|
/// A CSV text that is refused whole (FORMATS.md "Input files", "Errors"). `row` is the line,
/// counted from 1 as an editor shows it, on which the row concerned starts.
/// `UnsupportedDelimiter` is an error of the caller, not of the file.
#derive(Debug, Eq)
pub(all) suberror CsvError {
  TooLarge
  TooManyRows(row~ : Int32)
  TooManyColumns(row~ : Int32)
  FieldTooLong(row~ : Int32)
  UnclosedQuote(row~ : Int32)
  AfterQuote(row~ : Int32)
  ExtraCells(row~ : Int32)
  TooManyCells(row~ : Int32)
  NoRows
  UnsupportedDelimiter(Char)
}

///|
/// The kind of the error as the reference names it (`CSV_ERROR_KINDS`), the key of the message
/// shown for it; `unsupported_delimiter` for an error of the caller.
pub fn CsvError::kind(self : CsvError) -> String {
  match self {
    TooLarge => "too_large"
    TooManyRows(..) => "too_many_rows"
    TooManyColumns(..) => "too_many_columns"
    FieldTooLong(..) => "field_too_long"
    UnclosedQuote(..) => "unclosed_quote"
    AfterQuote(..) => "after_quote"
    ExtraCells(..) => "extra_cells"
    TooManyCells(..) => "too_many_cells"
    NoRows => "no_rows"
    UnsupportedDelimiter(_) => "unsupported_delimiter"
  }
}

///|
/// The line on which the row concerned starts, counted from 1, or -1 when the error is about
/// the whole text.
pub fn CsvError::row(self : CsvError) -> Int32 {
  match self {
    TooManyRows(row~)
    | TooManyColumns(row~)
    | FieldTooLong(row~)
    | UnclosedQuote(row~)
    | AfterQuote(row~)
    | ExtraCells(row~)
    | TooManyCells(row~) => row
    TooLarge | NoRows | UnsupportedDelimiter(_) => -1
  }
}

///|
/// What `read_csv` returns. `rows[0]` is the header and every row has as many cells as it;
/// the counts are of the empty lines left out, the short rows filled with blank cells and the
/// rows whose empty cells beyond the header were dropped.
#derive(Debug, Eq)
pub struct CsvTable {
  delimiter : Char
  rows : Array[Array[String]]
  skipped_lines : Int32
  padded_rows : Int32
  trimmed_rows : Int32
}

///|
fn code(c : Char) -> UInt16 {
  c.to_int().to_uint16()
}

///|
fn is_line_end(c : UInt16) -> Bool {
  c == code('\r') || c == code('\n')
}

///|
/// The position after the line end at `pos`: `\r\n` is one line end, as is `\r` or `\n`.
fn after_line_end(text : String, pos : Int32) -> Int32 {
  if text[pos] == code('\r') &&
    pos + 1 < text.length() &&
    text[pos + 1] == code('\n') {
    pos + 2
  } else {
    pos + 1
  }
}

///|
/// The position after a U+FEFF at the very start of the text, or 0.
fn after_bom(text : String) -> Int32 {
  if text.has_prefix("\u{FEFF}") {
    1
  } else {
    0
  }
}

///|
/// The delimiter of a CSV text, decided from its first `DELIMITER_LINES` non-empty lines as
/// FORMATS.md "Input files" says. Here every `"` switches between inside and outside quotes.
fn detect_delimiter(text : String) -> Char {
  let n = text.length()
  let mut pos = after_bom(text)
  let first = FixedArray::make(delimiters.length(), 0)
  let same = FixedArray::make(delimiters.length(), true)
  let count = FixedArray::make(delimiters.length(), 0)
  let mut lines = 0
  while pos < n && lines < DELIMITER_LINES {
    if is_line_end(text[pos]) {
      pos = after_line_end(text, pos)
      continue
    }
    count.fill(0)
    let mut in_quotes = false
    while pos < n {
      let c = text[pos]
      if c == code('"') {
        in_quotes = !in_quotes
      } else if !in_quotes {
        if is_line_end(c) {
          break
        }
        for k in 0..<delimiters.length() {
          if c == code(delimiters[k]) {
            count[k] += 1
          }
        }
      }
      pos += 1
    }
    if pos < n {
      pos = after_line_end(text, pos)
    }
    for k in 0..<delimiters.length() {
      if lines == 0 {
        first[k] = count[k]
      } else if count[k] != first[k] {
        same[k] = false
      }
    }
    lines += 1
  }
  let mut best = 0
  let mut best_count = 0
  for k in 0..<delimiters.length() {
    if same[k] && first[k] > best_count {
      best = k
      best_count = first[k]
    }
  }
  delimiters[best]
}

///|
/// Drops the cells of a row beyond `width` when all of them are empty, and says whether there
/// were any; a cell that is not empty there is refused (`ExtraCells`).
fn trim_to_width(
  cells : Array[String],
  width : Int32,
  row_line : Int32,
) -> Bool raise CsvError {
  if cells.length() <= width {
    return false
  }
  for k in width..<cells.length() {
    if cells[k] != "" {
      raise ExtraCells(row=row_line)
    }
  }
  cells.truncate(width)
  true
}

///|
/// The cells of a CSV text, header row first, read as FORMATS.md "Input files" says (`read_csv`
/// in `table_reference.py`); `delimiter` omitted is detected. Lengths count UTF-16 code units, and
/// a U+FEFF at the very start is dropped. Raises the `CsvError` of the first problem met.
pub fn read_csv(
  text : String,
  delimiter? : Char,
  max_file_bytes~ : Int32 = MAX_FILE_BYTES,
  max_rows~ : Int32 = MAX_ROWS,
  max_columns~ : Int32 = MAX_COLUMNS,
  max_field_length~ : Int32 = MAX_FIELD_LENGTH,
  max_cells~ : Int32 = MAX_CELLS,
) -> CsvTable raise CsvError {
  let n = text.length()
  if n > max_file_bytes {
    raise TooLarge
  }
  let mut pos = after_bom(text)
  let delimiter = match delimiter {
    None => detect_delimiter(text)
    Some(d) if delimiters.contains(d) => d
    Some(d) => raise UnsupportedDelimiter(d)
  }
  let sep = code(delimiter)
  let rows : Array[Array[String]] = []
  let field = StringBuilder()
  let mut skipped_lines = 0
  let mut padded_rows = 0
  let mut trimmed_rows = 0
  let mut line = 1
  while pos < n {
    if is_line_end(text[pos]) {
      pos = after_line_end(text, pos)
      line += 1
      skipped_lines += 1
      continue
    }
    if rows.length() >= max_rows {
      raise TooManyRows(row=line)
    }
    let row_line = line
    let cells : Array[String] = []
    let mut row_done = false
    while !row_done {
      if cells.length() >= max_columns {
        raise TooManyColumns(row=row_line)
      }
      field.reset()
      let mut length = 0
      if pos < n && text[pos] == code('"') {
        pos += 1
        let mut uncopied = pos
        let mut closed = false
        while !closed {
          if pos >= n {
            raise UnclosedQuote(row=row_line)
          }
          let c = text[pos]
          if c == code('"') {
            if pos + 1 < n && text[pos + 1] == code('"') {
              field.write_view(text[uncopied:pos + 1])
              length += 1
              pos += 2
              uncopied = pos
            } else {
              field.write_view(text[uncopied:pos])
              pos += 1
              closed = true
            }
          } else {
            if c == code('\r') ||
              (c == code('\n') && text[pos - 1] != code('\r')) {
              line += 1
            }
            length += 1
            pos += 1
          }
          if length > max_field_length {
            raise FieldTooLong(row=row_line)
          }
        }
        if pos < n && text[pos] != sep && !is_line_end(text[pos]) {
          raise AfterQuote(row=row_line)
        }
      } else {
        let start = pos
        while pos < n && text[pos] != sep && !is_line_end(text[pos]) {
          pos += 1
          length += 1
          if length > max_field_length {
            raise FieldTooLong(row=row_line)
          }
        }
        field.write_view(text[start:pos])
      }
      cells.push(field.to_string())
      if pos >= n {
        row_done = true
      } else if text[pos] == sep {
        pos += 1
      } else {
        pos = after_line_end(text, pos)
        line += 1
        row_done = true
      }
    }
    if rows.length() > 0 {
      let width = rows[0].length()
      if trim_to_width(cells, width, row_line) {
        trimmed_rows += 1
      }
      if (rows.length() + 1) * width > max_cells {
        raise TooManyCells(row=row_line)
      }
      if cells.length() < width {
        padded_rows += 1
        while cells.length() < width {
          cells.push("")
        }
      }
    }
    rows.push(cells)
  }
  if rows.length() < 2 {
    raise NoRows
  }
  { delimiter, rows, skipped_lines, padded_rows, trimmed_rows, }
}
