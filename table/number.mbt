///|
/// Significant digits kept in the integer mantissa of a number: 10^18 is below 2^63.
const MANTISSA_DIGITS : Int32 = 18

///|
/// The largest power of ten a double holds exactly.
const MAX_EXACT_POWER : Int32 = 22

///|
/// The largest decimal exponent a double with a mantissa of at least 1 can have.
const MAX_DECIMAL_EXPONENT : Int32 = 308

///|
/// A mantissa is below 10^18, so with this exponent or less the value is below 1e-308.
const MIN_DECIMAL_EXPONENT : Int32 = -326

///|
/// The smallest normal double, 2^-1022. A number above 0 and below it is refused.
const MIN_NORMAL : Double = 2.2250738585072014e-308

///|
/// Digits of a written exponent are read while it is below this; more only overflow further. The
/// digits of a cell move its exponent by less than `MAX_FIELD_LENGTH` either way, so a written
/// exponent at the cap still takes the value out of range.
const EXPONENT_CAP : Int32 = 2 * MAX_FIELD_LENGTH

///|
/// Integers below 2^53 are doubles exactly.
let exact_integer_limit : Int64 = 9007199254740992L

///|
let powers_of_ten : FixedArray[Double] = [
  1.0e0, 1.0e1, 1.0e2, 1.0e3, 1.0e4, 1.0e5, 1.0e6, 1.0e7, 1.0e8, 1.0e9, 1.0e10, 1.0e11,
  1.0e12, 1.0e13, 1.0e14, 1.0e15, 1.0e16, 1.0e17, 1.0e18, 1.0e19, 1.0e20, 1.0e21,
  1.0e22,
]

///|
/// Why a cell is not a number.
pub suberror NumberError {
  /// The text is not a number as FORMATS.md "Input files" writes one.
  NotANumber
  /// The number is too large for a double.
  TooLarge
  /// The number is above 0 and below `MIN_NORMAL`: a written number is never read as 0.
  TooSmall
}

///|
/// `mantissa * 10^exponent` as a double, for 0 <= mantissa < 10^18 (`decimal_to_double` in
/// `table_reference.py`). With a mantissa below 2^53 and an exponent within -22..22 both
/// factors are exact doubles, so the one multiplication or division gives the nearest double.
/// Otherwise the mantissa is rounded to a double and multiplied or divided by powers of ten in
/// steps of at most 10^22, which can be a few units in the last place from the nearest double.
fn decimal_to_double(
  mantissa : Int64,
  exponent : Int32,
) -> Double raise NumberError {
  if mantissa == 0L {
    return 0.0
  }
  let mut value = mantissa.to_double()
  if mantissa < exact_integer_limit &&
    exponent >= -MAX_EXACT_POWER &&
    exponent <= MAX_EXACT_POWER {
    return if exponent >= 0 {
      value * powers_of_ten[exponent]
    } else {
      value / powers_of_ten[-exponent]
    }
  }
  if exponent > MAX_DECIMAL_EXPONENT {
    raise TooLarge
  }
  if exponent <= MIN_DECIMAL_EXPONENT {
    raise TooSmall
  }
  let mut left = exponent
  while left > 0 {
    let step = if left < MAX_EXACT_POWER { left } else { MAX_EXACT_POWER }
    value = value * powers_of_ten[step]
    left -= step
  }
  while left < 0 {
    let step = if -left < MAX_EXACT_POWER { -left } else { MAX_EXACT_POWER }
    value = value / powers_of_ten[step]
    left += step
  }
  if value == @double.infinity {
    raise TooLarge
  }
  if value < MIN_NORMAL {
    raise TooSmall
  }
  value
}

///|
fn is_currency_unit(unit : Int32) -> Bool {
  unit == '\u{A5}'.to_int() ||
  unit == '\u{FFE5}'.to_int() ||
  unit == '$'.to_int() ||
  unit == '\u{20AC}'.to_int() ||
  unit == '\u{A3}'.to_int()
}

///|
/// The number a cell holds, `None` for a blank cell (FORMATS.md "Input files"; `read_number`
/// in `table_reference.py`). After `normalise`: a sign and a currency sign (`¥ ￥ $ € £`), each
/// at most once in either order, blanks allowed after the currency sign; digits, alone or in
/// groups of three after a first group of one to three, separated by `,`; `.` and digits, with
/// at least one digit in all; an exponent; a trailing `%`, or `円` without a currency sign in
/// front. A `%` changes nothing: `12.5%` is 12.5. A written zero keeps its sign.
pub fn read_number(text : String) -> Double? raise NumberError {
  let cell = Cell::new(text)
  let n = cell.length
  if n == 0 {
    return None
  }
  let mut pos = 0
  let mut negative = false
  let mut sign_seen = false
  let mut currency_seen = false
  while pos < n {
    let unit = cell.at(pos)
    if (unit == '+'.to_int() || unit == '-'.to_int()) && !sign_seen {
      sign_seen = true
      negative = unit == '-'.to_int()
    } else if is_currency_unit(unit) && !currency_seen {
      currency_seen = true
      while pos + 1 < n && is_blank_unit(cell.at(pos + 1)) {
        pos += 1
      }
    } else {
      break
    }
    pos += 1
  }
  let mut mantissa = 0L
  let mut significant = 0
  let mut exponent = 0
  let mut digits = 0
  let mut group = 0
  let mut separated = false
  while pos < n {
    let unit = cell.at(pos)
    if is_digit_unit(unit) {
      let d = unit - '0'.to_int()
      if mantissa == 0L && d == 0 {
        ()
      } else if significant < MANTISSA_DIGITS {
        mantissa = mantissa * 10L + d.to_int64()
        significant += 1
      } else {
        exponent += 1
      }
      group += 1
      digits += 1
    } else if unit == ','.to_int() {
      if separated {
        if group != 3 {
          raise NotANumber
        }
      } else if group < 1 || group > 3 {
        raise NotANumber
      }
      separated = true
      group = 0
    } else {
      break
    }
    pos += 1
  }
  if separated && group != 3 {
    raise NotANumber
  }
  if pos < n && cell.at(pos) == '.'.to_int() {
    pos += 1
    while pos < n && is_digit_unit(cell.at(pos)) {
      let d = cell.at(pos) - '0'.to_int()
      if mantissa == 0L && d == 0 {
        exponent -= 1
      } else if significant < MANTISSA_DIGITS {
        mantissa = mantissa * 10L + d.to_int64()
        significant += 1
        exponent -= 1
      }
      digits += 1
      pos += 1
    }
  }
  if digits == 0 {
    raise NotANumber
  }
  if pos < n && (cell.at(pos) == 'e'.to_int() || cell.at(pos) == 'E'.to_int()) {
    pos += 1
    let mut exponent_negative = false
    if pos < n && (cell.at(pos) == '+'.to_int() || cell.at(pos) == '-'.to_int()) {
      exponent_negative = cell.at(pos) == '-'.to_int()
      pos += 1
    }
    let mut written = 0
    let mut exponent_digits = 0
    while pos < n && is_digit_unit(cell.at(pos)) {
      if written < EXPONENT_CAP {
        written = written * 10 + (cell.at(pos) - '0'.to_int())
      }
      exponent_digits += 1
      pos += 1
    }
    if exponent_digits == 0 {
      raise NotANumber
    }
    exponent = if exponent_negative {
      exponent - written
    } else {
      exponent + written
    }
  }
  if pos < n && cell.at(pos) == '%'.to_int() {
    pos += 1
  } else if pos < n && cell.at(pos) == '\u{5186}'.to_int() && !currency_seen {
    pos += 1
  }
  if pos < n {
    raise NotANumber
  }
  let value = decimal_to_double(mantissa, exponent)
  Some(if negative { -value } else { value })
}
