// Splitting CSV text into cells (FORMATS.md "Input files"), a port of `read_csv` and its helpers
// in bench/reference/table_reference.py. Positions and lengths count UTF-16 code units; every
// character the reader tests is ASCII or U+FEFF, so a surrogate pair passes through unchanged.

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
/// A CSV text that is refused whole. `row` is the line of the text, counted from 1, on which
/// the row concerned starts (what an editor shows: empty lines and line ends inside quotes
/// count).
#derive(Debug, Eq)
pub(all) suberror CsvError {
  /// The text is longer than the limit on the file size.
  TooLarge
  /// A row begins after the limit on the number of rows.
  TooManyRows(row~ : Int32)
  /// A row has more cells than the limit on the number of columns.
  TooManyColumns(row~ : Int32)
  /// A field is longer than the limit on its length; an unclosed quote in a long text meets
  /// this first.
  FieldTooLong(row~ : Int32)
  /// The text ends inside a quoted field.
  UnclosedQuote(row~ : Int32)
  /// A closing quote is followed by something else than a delimiter or a line end.
  AfterQuote(row~ : Int32)
  /// A row has a cell that is not empty beyond the header.
  ExtraCells(row~ : Int32)
  /// The rows read so far, filled to the width of the header, have more cells than the limit.
  TooManyCells(row~ : Int32)
  /// There is no row after the header, or no header.
  NoRows
  /// The delimiter asked for is not a comma, a tab or a semicolon: an error of the caller,
  /// not of the file.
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
/// What `read_csv` returns. `rows[0]` is the header and every row has as many cells as it.
/// `skipped_lines` counts the empty lines left out, `padded_rows` the rows that were shorter
/// than the header and were filled with blank cells, `trimmed_rows` the rows whose empty cells
/// beyond the header were dropped.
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
/// The delimiter of a CSV text: a comma, a tab or a semicolon, decided from its first lines.
///
/// The first `DELIMITER_LINES` non-empty lines are read (all of them when there are fewer; a
/// U+FEFF at the start is not part of the first). Here every `"` switches between inside and
/// outside quotes, and a line ends at a line end outside quotes. In each line the occurrences
/// of each candidate outside quotes are counted. A candidate qualifies when its count is the
/// same in every line and above 0. The qualifying candidate with the largest count wins; a tie
/// goes to the comma, then the tab, then the semicolon; without a qualifying candidate the
/// delimiter is the comma.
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
/// The cells of a CSV text, header row first.
///
/// `delimiter` is a comma, a tab or a semicolon, or `None` for `detect_delimiter(text)`. A
/// U+FEFF at the very start is dropped.
///
/// - A line ends with `\r\n`, `\n` or a lone `\r`. The last line needs no line end, and a line
///   end at the end of the text adds no row. A line without any character is skipped and
///   counted in `skipped_lines`; a line of blanks is a row.
/// - A field that starts with `"` runs to the closing `"`; inside it `""` is one quote, and
///   delimiters and line ends are kept as they are. After the closing quote only a delimiter,
///   a line end or the end of the text may follow. A `"` elsewhere in a field is an ordinary
///   character. Cells are not trimmed.
/// - The first row is the header. A later row with fewer cells than the header is filled with
///   blank cells and counted in `padded_rows`. One with more cells is an error, unless every
///   cell beyond the header is empty (a delimiter at the end of the line, as spreadsheets
///   write): those cells are dropped and the row is counted in `trimmed_rows`.
///
/// The limits are checked while reading, each before anything grows past it; the text is never
/// cut short. `max_file_bytes` is compared with the number of UTF-16 code units, which is at
/// most the number of bytes of the UTF-8 file: the host compares the size of the file with
/// `MAX_FILE_BYTES` before it decodes it. `max_rows` counts the header. A field's length is
/// counted in UTF-16 code units. `max_cells` bounds the rows read so far, the header included,
/// times the number of cells of the header: short rows are filled with blank cells, so a small
/// text of short rows under a wide header could otherwise make far more cells than it has
/// characters.
///
/// Raises the `CsvError` that names the first problem met.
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
        // The characters from `start` up to `pos` are still to be copied into the field.
        let mut start = pos
        let mut closed = false
        while !closed {
          if pos >= n {
            raise UnclosedQuote(row=row_line)
          }
          let c = text[pos]
          if c == code('"') {
            if pos + 1 < n && text[pos + 1] == code('"') {
              field.write_view(text[start:pos + 1])
              length += 1
              pos += 2
              start = pos
            } else {
              field.write_view(text[start:pos])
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
      if cells.length() > width {
        for k in width..<cells.length() {
          if cells[k] != "" {
            raise ExtraCells(row=row_line)
          }
        }
        trimmed_rows += 1
        cells.truncate(width)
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
