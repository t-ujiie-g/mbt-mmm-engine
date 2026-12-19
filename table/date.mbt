///|
/// The earliest year a date may have (FORMATS.md "Input files").
pub const MIN_YEAR : Int32 = 1900

///|
/// The latest year a date may have.
pub const MAX_YEAR : Int32 = 2200

///|
/// What a date cell names: a day, or a month held as its first day.
#derive(Eq, Debug)
pub(all) enum DateKind {
  Day
  Month
}

///|
/// Why a cell is not a date.
pub suberror DateError {
  /// The cell is blank: a date is required.
  BlankDate
  /// The text is not a date as FORMATS.md "Input files" writes one.
  NotADate
  /// The year is outside `MIN_YEAR` to `MAX_YEAR`.
  YearOutOfRange
  /// The month is not 1 to 12.
  NoSuchMonth
  /// The day is not a day of its month.
  NoSuchDay
}

///|
/// floor(a / b) for b > 0, written with a division of non-negative operands only.
fn floor_div(a : Int32, b : Int32) -> Int32 {
  if a >= 0 {
    a / b
  } else {
    -((-a + b - 1) / b)
  }
}

///|
/// Whether a year of the Gregorian calendar has 366 days.
fn is_leap_year(year : Int32) -> Bool {
  year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

///|
/// The number of days of month `month` (1 to 12) of `year`, for a year of 0 or later.
fn days_in_month(year : Int32, month : Int32) -> Int32 {
  if month == 2 {
    if is_leap_year(year) {
      29
    } else {
      28
    }
  } else if month == 4 || month == 6 || month == 9 || month == 11 {
    30
  } else {
    31
  }
}

///|
/// Days from 1970-01-01 to the day `year-month-day` of the proleptic Gregorian calendar
/// (Howard Hinnant's `days_from_civil`: years run from March, so that the leap day is the last
/// day of its year, and an era is 400 years, 146097 days).
pub fn days_from_civil(year : Int32, month : Int32, day : Int32) -> Int32 {
  let y = if month <= 2 { year - 1 } else { year }
  let era = floor_div(y, 400)
  let year_of_era = y - era * 400
  let month_from_march = if month > 2 { month - 3 } else { month + 9 }
  let day_of_year = (153 * month_from_march + 2) / 5 + day - 1
  let day_of_era = year_of_era * 365 +
    year_of_era / 4 -
    year_of_era / 100 +
    day_of_year
  era * 146097 + day_of_era - 719468
}

///|
/// The year, month and day of the day `days` days from 1970-01-01: the inverse of
/// `days_from_civil`.
pub fn civil_from_days(days : Int32) -> (Int32, Int32, Int32) {
  let z = days + 719468
  let era = floor_div(z, 146097)
  let day_of_era = z - era * 146097
  let year_of_era = (
      day_of_era - day_of_era / 1460 + day_of_era / 36524 - day_of_era / 146096
    ) /
    365
  let day_of_year = day_of_era -
    (365 * year_of_era + year_of_era / 4 - year_of_era / 100)
  let month_from_march = (5 * day_of_year + 2) / 153
  let day = day_of_year - (153 * month_from_march + 2) / 5 + 1
  let month = if month_from_march < 10 {
    month_from_march + 3
  } else {
    month_from_march - 9
  }
  let year = year_of_era + era * 400
  (if month <= 2 { year + 1 } else { year }, month, day)
}

///|
/// The day of the week of a day number: 0 is Monday, 6 is Sunday. 1970-01-01 is a Thursday.
pub fn weekday(days : Int32) -> Int32 {
  let shifted = days + 3
  shifted - 7 * floor_div(shifted, 7)
}

///|
fn write_padded(out : StringBuilder, value : Int32, width : Int32) -> Unit {
  let digits = value.to_string()
  for _ in digits.length()..<width {
    out.write_char('0')
  }
  out.write_string(digits)
}

///|
/// A day number as `YYYY-MM-DD`, for the years 0 to 9999.
pub fn format_day(days : Int32) -> String {
  let (year, month, day) = civil_from_days(days)
  let out = StringBuilder()
  write_padded(out, year, 4)
  out.write_char('-')
  write_padded(out, month, 2)
  out.write_char('-')
  write_padded(out, day, 2)
  out.to_string()
}

///|
/// The value and the count of the run of at most `most` digits of `cell` that starts at `pos`.
fn read_digits(cell : Cell, pos : Int32, most : Int32) -> (Int32, Int32) {
  let mut value = 0
  let mut count = 0
  while pos + count < cell.length &&
        count < most &&
        is_digit_unit(cell.at(pos + count)) {
    value = value * 10 + (cell.at(pos + count) - '0'.to_int())
    count += 1
  }
  (value, count)
}

///|
/// Whether `cell` from `pos` on is midnight: a blank or `T`, then `0:00` or `00:00`,
/// optionally `:00`. Spreadsheets write a day as such a date and time.
fn is_midnight(cell : Cell, pos : Int32) -> Bool {
  let n = cell.length
  if pos >= n || (cell.at(pos) != ' '.to_int() && cell.at(pos) != 'T'.to_int()) {
    return false
  }
  let mut at = pos + 1
  let mut zeros = 0
  while at < n && zeros < 2 && cell.at(at) == '0'.to_int() {
    zeros += 1
    at += 1
  }
  if zeros == 0 {
    return false
  }
  let mut parts = 0
  while parts < 2 &&
        at + 3 <= n &&
        cell.at(at) == ':'.to_int() &&
        cell.at(at + 1) == '0'.to_int() &&
        cell.at(at + 2) == '0'.to_int() {
    parts += 1
    at += 3
  }
  parts >= 1 && at == n
}

///|
/// The day or the month a cell names, with its day number (FORMATS.md "Input files";
/// `read_date` in `table_reference.py`). After `normalise`, a day is `2026-01-05`, `2026/1/5`,
/// `20260105` or `2026年1月5日`, optionally followed by midnight (`2026/1/5 0:00`); a month is
/// `2026-01`, `2026/1` or `2026年1月` and gives the day number of its first day. The year has
/// four digits; month and day one or two, except in the eight bare digits; `-` and `/` are not
/// mixed.
pub fn read_date(text : String) -> (DateKind, Int32) raise DateError {
  let cell = Cell::new(text)
  let n = cell.length
  if n == 0 {
    raise BlankDate
  }
  let (head, count) = read_digits(cell, 0, 9)
  let mut has_day = true
  let mut year = 0
  let mut month = 0
  let mut day = 1
  if count == 8 && (n == 8 || is_midnight(cell, 8)) {
    year = head / 10000
    month = head / 100 % 100
    day = head % 100
  } else {
    if count != 4 || n == 4 {
      raise NotADate
    }
    year = head
    let separator = cell.at(4)
    let in_kanji = separator == '\u{5E74}'.to_int()
    if separator != '-'.to_int() && separator != '/'.to_int() && !in_kanji {
      raise NotADate
    }
    let (m, month_digits) = read_digits(cell, 5, 3)
    if month_digits < 1 || month_digits > 2 {
      raise NotADate
    }
    month = m
    let mut pos = 5 + month_digits
    if in_kanji {
      if pos >= n || cell.at(pos) != '\u{6708}'.to_int() {
        raise NotADate
      }
      pos += 1
    }
    if pos == n {
      has_day = false
    } else {
      if !in_kanji {
        if cell.at(pos) != separator {
          raise NotADate
        }
        pos += 1
      }
      let (d, day_digits) = read_digits(cell, pos, 3)
      if day_digits < 1 || day_digits > 2 {
        raise NotADate
      }
      day = d
      pos += day_digits
      if in_kanji {
        if pos >= n || cell.at(pos) != '\u{65E5}'.to_int() {
          raise NotADate
        }
        pos += 1
      }
      if pos != n && !is_midnight(cell, pos) {
        raise NotADate
      }
    }
  }
  if year < MIN_YEAR || year > MAX_YEAR {
    raise YearOutOfRange
  }
  if month < 1 || month > 12 {
    raise NoSuchMonth
  }
  if day < 1 || day > days_in_month(year, month) {
    raise NoSuchDay
  }
  (if has_day { Day } else { Month }, days_from_civil(year, month, day))
}
