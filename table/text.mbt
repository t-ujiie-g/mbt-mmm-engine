///|
/// A cell as numbers and dates read it, without copying the text: the code units of `text`
/// from `start` to `end`, with the blanks at both ends left out. `at` gives each one
/// normalised (`normalise_unit`).
priv struct Cell {
  text : String
  start : Int32
  length : Int32
}

///|
fn Cell::new(text : String) -> Cell {
  let mut start = 0
  let mut end = text.length()
  while start < end && is_blank_unit(text[start].to_int()) {
    start += 1
  }
  while end > start && is_blank_unit(text[end - 1].to_int()) {
    end -= 1
  }
  { text, start, length: end - start, }
}

///|
fn Cell::at(self : Cell, i : Int32) -> Int32 {
  normalise_unit(self.text[self.start + i].to_int())
}

///|
fn is_blank_unit(unit : Int32) -> Bool {
  unit == ' '.to_int() || unit == '\t'.to_int() || unit == '\u{3000}'.to_int()
}

///|
fn is_digit_unit(unit : Int32) -> Bool {
  unit >= '0'.to_int() && unit <= '9'.to_int()
}

///|
/// The ASCII character a full-width digit, sign or separator stands for; any other code unit
/// unchanged.
fn normalise_unit(unit : Int32) -> Int32 {
  if unit >= 0xFF10 && unit <= 0xFF19 {
    unit - 0xFF10 + '0'.to_int()
  } else if unit == '\u{FF0B}'.to_int() {
    '+'.to_int()
  } else if unit == '\u{FF0D}'.to_int() || unit == '\u{2212}'.to_int() {
    '-'.to_int()
  } else if unit == '\u{FF0E}'.to_int() {
    '.'.to_int()
  } else if unit == '\u{FF0C}'.to_int() {
    ','.to_int()
  } else if unit == '\u{FF05}'.to_int() {
    '%'.to_int()
  } else if unit == '\u{FF0F}'.to_int() {
    '/'.to_int()
  } else {
    unit
  }
}

///|
/// A cell as numbers and dates read it (FORMATS.md "Input files"): ASCII spaces, tabs and
/// ideographic spaces (U+3000) dropped at both ends, then the full-width digits and
/// `＋ － ． ， ％ ／`, with the minus sign U+2212, turned into their ASCII characters. Blanks
/// inside the cell stay.
pub fn normalise(text : String) -> String {
  let cell = Cell::new(text)
  let out = StringBuilder()
  let end = cell.start + cell.length
  let mut unchanged_from = cell.start
  for i in cell.start..<end {
    let unit = normalise_unit(text[i].to_int())
    if unit != text[i].to_int() {
      out.write_view(text[unchanged_from:i])
      out.write_char(unit.unsafe_to_char())
      unchanged_from = i + 1
    }
  }
  out.write_view(text[unchanged_from:end])
  out.to_string()
}
