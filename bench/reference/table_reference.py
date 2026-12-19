"""Reference implementation of the text layer of data preparation. Standard library only.

docs/dev/FORMATS.md "Input files" states what a file may contain; this file is the exact
algorithm, and the MoonBit package `table` is a port of it: splitting CSV text into cells,
reading a cell as a number or as a date, the calendar arithmetic behind dates, reading a whole
column of cells as dates or as numbers, and the cell written to a CSV meant for a spreadsheet.

It is written to be ported line by line: loops over characters, integer arithmetic, no `csv`,
no `float()` of a text, no `datetime`. Every integer stays below 2^63 in magnitude, so a 64-bit
integer holds it, and every integer division and remainder has non-negative operands, so that
it means the same where division truncates.
"""

from __future__ import annotations

from dataclasses import dataclass

# Limits of an input file (FORMATS.md "Input files").
MAX_FILE_BYTES = 50 * 1024 * 1024
MAX_ROWS = 1_000_000
MAX_COLUMNS = 500
MAX_FIELD_LENGTH = 10_000
# The most cells a file may have once its rows are as wide as the header: rows times columns.
MAX_CELLS = 10_000_000

# Candidate delimiters, in the order that settles a tie.
DELIMITERS = (",", "\t", ";")
# The number of non-empty lines the delimiter is decided from.
DELIMITER_LINES = 10

MIN_YEAR = 1900
MAX_YEAR = 2200

CURRENCY_SIGNS = ("¥", "￥", "$", "€", "£")
# Significant digits kept in the integer mantissa of a number: 10^18 is below 2^63.
MANTISSA_DIGITS = 18
# The largest power of ten a double holds exactly.
MAX_EXACT_POWER = 22
POWERS_OF_TEN = (
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
)  # fmt: skip
# Integers below 2^53 are doubles exactly.
EXACT_INTEGER_LIMIT = 9007199254740992
# The largest decimal exponent a double with a mantissa of at least 1 can have.
MAX_DECIMAL_EXPONENT = 308
# A mantissa is below 10^18, so with this exponent or less the value is below 1e-308.
MIN_DECIMAL_EXPONENT = -326
# The smallest normal double, 2^-1022.
MIN_NORMAL = 2.2250738585072014e-308
INFINITY = 1e308 * 10.0
# Digits of a written exponent are read while it is below this; more only overflow further. The
# digits of a cell move its exponent by less than MAX_FIELD_LENGTH either way, so a written exponent
# at the cap still takes the value out of range.
EXPONENT_CAP = 2 * MAX_FIELD_LENGTH
# The rows a column of dates or numbers reports by index; the rest are only counted.
MAX_REPORTED_ROWS = 20

CSV_ERROR_KINDS = (
    "too_large",
    "too_many_rows",
    "too_many_columns",
    "field_too_long",
    "unclosed_quote",
    "after_quote",
    "extra_cells",
    "too_many_cells",
    "no_rows",
)


def floor_div(a: int, b: int) -> int:
    """floor(a / b) for b > 0, written with a division of non-negative operands only."""
    if a >= 0:
        return a // b
    return -((-a + b - 1) // b)


def is_digit(c: str) -> bool:
    return "0" <= c <= "9"


# Normalising characters


def normalise_char(c: str) -> str:
    """The ASCII character a full-width digit, sign or separator stands for; others unchanged."""
    code = ord(c)
    if 0xFF10 <= code <= 0xFF19:
        return chr(code - 0xFF10 + 0x30)
    if c == "＋":
        return "+"
    if c == "－" or c == "−":
        return "-"
    if c == "．":
        return "."
    if c == "，":
        return ","
    if c == "％":
        return "%"
    if c == "／":
        return "/"
    return c


def is_blank_char(c: str) -> bool:
    return c == " " or c == "\t" or c == "　"


def normalise(text: str) -> str:
    """A cell as numbers and dates read it.

    Leading and trailing ASCII spaces, tabs and ideographic spaces (U+3000) are dropped. Then
    the full-width digits `０`-`９` and `＋ － ． ， ％ ／` become their ASCII characters, as does
    the minus sign U+2212. Nothing else changes: blanks inside the cell stay.
    """
    start = 0
    end = len(text)
    while start < end and is_blank_char(text[start]):
        start += 1
    while end > start and is_blank_char(text[end - 1]):
        end -= 1
    out = []
    for i in range(start, end):
        out.append(normalise_char(text[i]))
    return "".join(out)


# Numbers


def decimal_to_double(mantissa: int, exponent: int) -> float:
    """`mantissa * 10^exponent` as a double, for 0 <= mantissa < 10^18.

    With a mantissa below 2^53 and an exponent within -22..22 the mantissa and the power of ten
    are both exact doubles, so one multiplication or division gives the correctly rounded
    result, the same bits as Python's `float()` of the text. Otherwise the mantissa is rounded
    to a double and multiplied or divided by powers of ten in steps of at most 10^22, each step
    rounding once: the result can differ from the correctly rounded one by a few units in the
    last place (at most 16 operations, each within half a unit).

    Raises ValueError when the result is not finite, and when a mantissa above 0 gives a result
    below the smallest normal double (2^-1022): a number that was written is never read as 0,
    and the doubles below that are not reached with the accuracy above.
    """
    if mantissa == 0:
        return 0.0
    value = float(mantissa)
    if mantissa < EXACT_INTEGER_LIMIT and -MAX_EXACT_POWER <= exponent <= MAX_EXACT_POWER:
        if exponent >= 0:
            return value * POWERS_OF_TEN[exponent]
        return value / POWERS_OF_TEN[-exponent]
    if exponent > MAX_DECIMAL_EXPONENT:
        raise ValueError("number too large")
    if exponent <= MIN_DECIMAL_EXPONENT:
        raise ValueError("number too small")
    left = exponent
    while left > 0:
        step = left if left < MAX_EXACT_POWER else MAX_EXACT_POWER
        value = value * POWERS_OF_TEN[step]
        left -= step
    while left < 0:
        step = -left if -left < MAX_EXACT_POWER else MAX_EXACT_POWER
        value = value / POWERS_OF_TEN[step]
        left += step
    if value == INFINITY:
        raise ValueError("number too large")
    if value < MIN_NORMAL:
        raise ValueError("number too small")
    return value


def read_number(text: str) -> float | None:
    """The number a cell holds; None for a blank cell; ValueError for anything else.

    After `normalise`, in this order:

    - a sign and a currency sign (`¥ ￥ $ € £`), each at most once, in either order; blanks may
      follow the currency sign (`¥ 100`);
    - digits, alone or with thousands separators: a first group of one to three digits, then
      groups of exactly three, each after a `,`;
    - `.` and digits. At least one digit before or after the point;
    - `e` or `E`, an optional sign and at least one digit;
    - `%`, or `円` when there is no currency sign in front.

    Only the digits are required. A trailing `%` is accepted and changes nothing: `12.5%` is
    12.5, the number as written, not 0.125. Blanks inside, a second sign, parentheses for a
    negative, `NaN`, `inf`, hexadecimal and a sign without digits are errors.

    The value is built without `float()`: the first 18 significant digits (leading zeros are
    not significant) make an integer mantissa, digits after them only move the decimal
    exponent, and `decimal_to_double` does the rest, with its errors. A written zero keeps its
    sign: `-0` is -0.0.
    """
    s = normalise(text)
    n = len(s)
    if n == 0:
        return None
    pos = 0
    negative = False
    sign_seen = False
    currency_seen = False
    while pos < n:
        c = s[pos]
        if (c == "+" or c == "-") and not sign_seen:
            sign_seen = True
            negative = c == "-"
        elif c in CURRENCY_SIGNS and not currency_seen:
            currency_seen = True
            while pos + 1 < n and is_blank_char(s[pos + 1]):
                pos += 1
        else:
            break
        pos += 1

    mantissa = 0
    significant = 0
    exponent = 0
    digits = 0

    group = 0
    separated = False
    while pos < n:
        c = s[pos]
        if is_digit(c):
            d = ord(c) - 0x30
            if mantissa == 0 and d == 0:
                pass
            elif significant < MANTISSA_DIGITS:
                mantissa = mantissa * 10 + d
                significant += 1
            else:
                exponent += 1
            group += 1
            digits += 1
        elif c == ",":
            if separated:
                if group != 3:
                    raise ValueError("misplaced thousands separator")
            elif group < 1 or group > 3:
                raise ValueError("misplaced thousands separator")
            separated = True
            group = 0
        else:
            break
        pos += 1
    if separated and group != 3:
        raise ValueError("misplaced thousands separator")

    if pos < n and s[pos] == ".":
        pos += 1
        while pos < n and is_digit(s[pos]):
            d = ord(s[pos]) - 0x30
            if mantissa == 0 and d == 0:
                exponent -= 1
            elif significant < MANTISSA_DIGITS:
                mantissa = mantissa * 10 + d
                significant += 1
                exponent -= 1
            digits += 1
            pos += 1
    if digits == 0:
        raise ValueError("no digits")

    if pos < n and (s[pos] == "e" or s[pos] == "E"):
        pos += 1
        exponent_negative = False
        if pos < n and (s[pos] == "+" or s[pos] == "-"):
            exponent_negative = s[pos] == "-"
            pos += 1
        written = 0
        exponent_digits = 0
        while pos < n and is_digit(s[pos]):
            if written < EXPONENT_CAP:
                written = written * 10 + (ord(s[pos]) - 0x30)
            exponent_digits += 1
            pos += 1
        if exponent_digits == 0:
            raise ValueError("exponent without digits")
        if exponent_negative:
            exponent -= written
        else:
            exponent += written

    if pos < n and s[pos] == "%":
        pos += 1
    elif pos < n and s[pos] == "円" and not currency_seen:
        pos += 1
    if pos < n:
        raise ValueError("not a number")

    value = decimal_to_double(mantissa, exponent)
    if negative:
        return -value
    return value


# Dates


def is_leap_year(y: int) -> bool:
    return y % 4 == 0 and (y % 100 != 0 or y % 400 == 0)


def days_in_month(y: int, m: int) -> int:
    """The length of month m (1..12) of year y in the Gregorian calendar; y >= 0."""
    if m == 2:
        return 29 if is_leap_year(y) else 28
    if m == 4 or m == 6 or m == 9 or m == 11:
        return 30
    return 31


def days_from_civil(y: int, m: int, d: int) -> int:
    """Days from 1970-01-01 to the day y-m-d of the proleptic Gregorian calendar.

    Howard Hinnant's `days_from_civil`: years run from March so that the leap day is the last
    day of its year, and an era is 400 years, 146097 days. m is 1..12 and d a day of the month.
    """
    if m <= 2:
        y -= 1
    era = floor_div(y, 400)
    year_of_era = y - era * 400
    month_from_march = m - 3 if m > 2 else m + 9
    day_of_year = (153 * month_from_march + 2) // 5 + d - 1
    day_of_era = year_of_era * 365 + year_of_era // 4 - year_of_era // 100 + day_of_year
    return era * 146097 + day_of_era - 719468


def civil_from_days(n: int) -> tuple[int, int, int]:
    """(year, month, day) of the day n days from 1970-01-01: the inverse of `days_from_civil`."""
    z = n + 719468
    era = floor_div(z, 146097)
    day_of_era = z - era * 146097
    year_of_era = (day_of_era - day_of_era // 1460 + day_of_era // 36524 - day_of_era // 146096) // 365
    day_of_year = day_of_era - (365 * year_of_era + year_of_era // 4 - year_of_era // 100)
    month_from_march = (5 * day_of_year + 2) // 153
    d = day_of_year - (153 * month_from_march + 2) // 5 + 1
    m = month_from_march + 3 if month_from_march < 10 else month_from_march - 9
    y = year_of_era + era * 400
    if m <= 2:
        y += 1
    return y, m, d


def weekday(n: int) -> int:
    """The day of the week of day number n: 0 is Monday, 6 is Sunday. 1970-01-01 is a Thursday."""
    shifted = n + 3
    return shifted - 7 * floor_div(shifted, 7)


def padded(value: int, width: int) -> str:
    """A non-negative integer in decimal, with zeros in front up to `width` digits."""
    out = []
    left = value
    while left > 0 or len(out) == 0:
        out.append(chr(0x30 + left % 10))
        left = left // 10
    while len(out) < width:
        out.append("0")
    out.reverse()
    return "".join(out)


def format_day(n: int) -> str:
    """Day number n as `YYYY-MM-DD`. For years 0..9999."""
    y, m, d = civil_from_days(n)
    return padded(y, 4) + "-" + padded(m, 2) + "-" + padded(d, 2)


def read_digits(s: str, pos: int, most: int) -> tuple[int, int]:
    """(value, count) of the run of at most `most` digits of s that starts at pos; most <= 18."""
    value = 0
    count = 0
    while pos + count < len(s) and count < most and is_digit(s[pos + count]):
        value = value * 10 + (ord(s[pos + count]) - 0x30)
        count += 1
    return value, count


def is_midnight(s: str, pos: int) -> bool:
    """Whether s from pos on is a time of day that is midnight: a blank or `T`, then `0:00` or
    `00:00`, optionally followed by `:00`. Spreadsheets write a day as such a date and time."""
    n = len(s)
    if pos >= n or (s[pos] != " " and s[pos] != "T"):
        return False
    pos += 1
    zeros = 0
    while pos < n and zeros < 2 and s[pos] == "0":
        zeros += 1
        pos += 1
    if zeros == 0:
        return False
    parts = 0
    while parts < 2 and pos + 3 <= n and s[pos] == ":" and s[pos + 1] == "0" and s[pos + 2] == "0":
        parts += 1
        pos += 3
    return parts >= 1 and pos == n


def read_date(text: str) -> tuple[str, int]:
    """The day or the month a cell names, as (kind, day number).

    After `normalise`, a day is `2026-01-05`, `2026/1/5`, `20260105` or `2026年1月5日` and gives
    ("day", its day number); a month is `2026-01`, `2026/1` or `2026年1月` and gives ("month",
    the day number of its first day). Day numbers count from 1970-01-01. The year has four
    digits; month and day have one or two, except in the eight bare digits; `-` and `/` are not
    mixed. A day may be followed by midnight (`2026/1/5 0:00`, `2026-01-05 00:00:00`,
    `2026-01-05T00:00`; `is_midnight`), as spreadsheets write a day.

    ValueError for anything else: a blank cell (a date is required), a date that does not exist
    (2026-02-30), a year outside MIN_YEAR..MAX_YEAR, any other time of day (hourly rows are not
    days), six bare digits, blanks inside.
    """
    s = normalise(text)
    n = len(s)
    if n == 0:
        raise ValueError("blank date")
    head, count = read_digits(s, 0, 9)
    has_day = True
    if count == 8 and (n == 8 or is_midnight(s, 8)):
        y = head // 10000
        m = head // 100 % 100
        d = head % 100
    else:
        if count != 4 or n == 4:
            raise ValueError("not a date")
        y = head
        separator = s[4]
        if separator != "-" and separator != "/" and separator != "年":
            raise ValueError("not a date")
        m, count = read_digits(s, 5, 3)
        if count < 1 or count > 2:
            raise ValueError("not a date")
        pos = 5 + count
        if separator == "年":
            if pos >= n or s[pos] != "月":
                raise ValueError("not a date")
            pos += 1
        d = 1
        if pos == n:
            has_day = False
        else:
            if separator != "年":
                if s[pos] != separator:
                    raise ValueError("not a date")
                pos += 1
            d, count = read_digits(s, pos, 3)
            if count < 1 or count > 2:
                raise ValueError("not a date")
            pos += count
            if separator == "年":
                if pos >= n or s[pos] != "日":
                    raise ValueError("not a date")
                pos += 1
            if pos != n and not is_midnight(s, pos):
                raise ValueError("not a date")
    if y < MIN_YEAR or y > MAX_YEAR:
        raise ValueError("year out of range")
    if m < 1 or m > 12:
        raise ValueError("no such month")
    if d < 1 or d > days_in_month(y, m):
        raise ValueError("no such day")
    return ("day" if has_day else "month"), days_from_civil(y, m, d)


# CSV


class CsvError(ValueError):
    """A CSV text that is refused whole.

    `kind` is one of CSV_ERROR_KINDS. `row` is the line of the text, counted from 1, on which
    the row concerned starts (what an editor shows: empty lines and line ends inside quotes
    count), or -1 when the error is about the whole text (`too_large`, `no_rows`).
    """

    def __init__(self, kind: str, row: int):
        super().__init__(kind if row < 0 else f"{kind} in the row starting on line {row}")
        self.kind = kind
        self.row = row


@dataclass
class CsvTable:
    """What `read_csv` returns.

    `rows[0]` is the header and every row has as many cells as it. `skipped_lines` counts the
    empty lines left out, `padded_rows` the rows that were shorter than the header and were
    filled with blank cells, `trimmed_rows` the rows whose empty cells beyond the header were
    dropped.
    """

    delimiter: str
    rows: list[list[str]]
    skipped_lines: int
    padded_rows: int
    trimmed_rows: int


def is_line_end(c: str) -> bool:
    return c == "\r" or c == "\n"


def after_line_end(text: str, pos: int) -> int:
    """The position after the line end at pos: `\\r\\n` is one line end, as is `\\r` or `\\n`."""
    if text[pos] == "\r" and pos + 1 < len(text) and text[pos + 1] == "\n":
        return pos + 2
    return pos + 1


def detect_delimiter(text: str) -> str:
    """The delimiter of a CSV text: one of DELIMITERS, decided from its first lines.

    The first DELIMITER_LINES non-empty lines are read (all of them when there are fewer; a
    U+FEFF at the start is not part of the first). Here every `"` switches between inside and
    outside quotes, and a line ends at a line end outside quotes. In each line the occurrences
    of each candidate outside quotes are counted. A candidate qualifies when its count is the
    same in every line and above 0. The qualifying candidate with the largest count wins; a tie
    goes to the comma, then the tab, then the semicolon; without a qualifying candidate the
    delimiter is the comma.
    """
    n = len(text)
    pos = 1 if n > 0 and text[0] == "﻿" else 0
    first = [0, 0, 0]
    same = [True, True, True]
    lines = 0
    while pos < n and lines < DELIMITER_LINES:
        if is_line_end(text[pos]):
            pos = after_line_end(text, pos)
            continue
        count = [0, 0, 0]
        in_quotes = False
        while pos < n:
            c = text[pos]
            if c == '"':
                in_quotes = not in_quotes
            elif not in_quotes:
                if is_line_end(c):
                    break
                for k in range(3):
                    if c == DELIMITERS[k]:
                        count[k] += 1
            pos += 1
        if pos < n:
            pos = after_line_end(text, pos)
        for k in range(3):
            if lines == 0:
                first[k] = count[k]
            elif count[k] != first[k]:
                same[k] = False
        lines += 1
    best = 0
    best_count = 0
    for k in range(3):
        if same[k] and first[k] > best_count:
            best = k
            best_count = first[k]
    return DELIMITERS[best]


def read_csv(
    text: str,
    delimiter: str | None = None,
    max_file_bytes: int = MAX_FILE_BYTES,
    max_rows: int = MAX_ROWS,
    max_columns: int = MAX_COLUMNS,
    max_field_length: int = MAX_FIELD_LENGTH,
    max_cells: int = MAX_CELLS,
) -> CsvTable:
    """The cells of a CSV text, header row first.

    `delimiter` is one of DELIMITERS, or None for `detect_delimiter(text)`. A U+FEFF at the
    very start is dropped.

    - A line ends with `\\r\\n`, `\\n` or a lone `\\r`. The last line needs no line end, and a
      line end at the end of the text adds no row. A line without any character is skipped and
      counted in `skipped_lines`; a line of blanks is a row.
    - A field that starts with `"` runs to the closing `"`; inside it `""` is one quote, and
      delimiters and line ends are kept as they are. After the closing quote only a delimiter,
      a line end or the end of the text may follow. A `"` elsewhere in a field is an ordinary
      character. Cells are not trimmed.
    - The first row is the header. A later row with fewer cells than the header is filled with
      blank cells and counted in `padded_rows`. One with more cells is an error, unless every
      cell beyond the header is empty (a delimiter at the end of the line, as spreadsheets
      write): those cells are dropped and the row is counted in `trimmed_rows`.

    The limits are checked while reading, each before anything grows past it; the text is never
    cut short. `max_file_bytes` is compared with the number of characters, which is at most the
    number of bytes: the host compares the size of the file in bytes with MAX_FILE_BYTES before
    it decodes it. `max_rows` counts the header. A field's length is counted in characters as
    Python counts them (code points; UTF-16 code units in the port). `max_cells` bounds the rows
    read so far, the header included, times the number of cells of the header: short rows are
    filled with blank cells, so a small text of short rows under a wide header could otherwise
    make far more cells than it has characters.

    Raises CsvError:

    - `too_large`: the text is longer than `max_file_bytes`;
    - `too_many_rows`: a row begins after `max_rows` rows;
    - `too_many_columns`: a row has more than `max_columns` cells;
    - `field_too_long`: a field is longer than `max_field_length`, raised as soon as it is,
      which is also what an unclosed quote in a long text meets first;
    - `unclosed_quote`: the text ends inside a quoted field;
    - `after_quote`: a closing quote is followed by something else than a delimiter or a line
      end;
    - `extra_cells`: a row has a cell that is not empty beyond the header;
    - `too_many_cells`: the rows read, filled to the width of the header, pass `max_cells`;
    - `no_rows`: there is no row after the header, or no header.
    """
    n = len(text)
    if n > max_file_bytes:
        raise CsvError("too_large", -1)
    pos = 1 if n > 0 and text[0] == "﻿" else 0
    if delimiter is None:
        delimiter = detect_delimiter(text)
    elif delimiter not in DELIMITERS:
        raise ValueError("the delimiter is a comma, a tab or a semicolon")

    rows: list[list[str]] = []
    skipped_lines = 0
    padded_rows = 0
    trimmed_rows = 0
    line = 1
    while pos < n:
        if is_line_end(text[pos]):
            pos = after_line_end(text, pos)
            line += 1
            skipped_lines += 1
            continue
        if len(rows) >= max_rows:
            raise CsvError("too_many_rows", line)
        row_line = line
        cells: list[str] = []
        row_done = False
        while not row_done:
            if len(cells) >= max_columns:
                raise CsvError("too_many_columns", row_line)
            field: list[str] = []
            if pos < n and text[pos] == '"':
                pos += 1
                closed = False
                while not closed:
                    if pos >= n:
                        raise CsvError("unclosed_quote", row_line)
                    c = text[pos]
                    if c == '"':
                        if pos + 1 < n and text[pos + 1] == '"':
                            field.append('"')
                            pos += 2
                        else:
                            pos += 1
                            closed = True
                    else:
                        if c == "\r" or (c == "\n" and text[pos - 1] != "\r"):
                            line += 1
                        field.append(c)
                        pos += 1
                    if len(field) > max_field_length:
                        raise CsvError("field_too_long", row_line)
                if pos < n and text[pos] != delimiter and not is_line_end(text[pos]):
                    raise CsvError("after_quote", row_line)
            else:
                while pos < n and text[pos] != delimiter and not is_line_end(text[pos]):
                    field.append(text[pos])
                    pos += 1
                    if len(field) > max_field_length:
                        raise CsvError("field_too_long", row_line)
            cells.append("".join(field))
            if pos >= n:
                row_done = True
            elif text[pos] == delimiter:
                pos += 1
            else:
                pos = after_line_end(text, pos)
                line += 1
                row_done = True
        if len(rows) > 0:
            width = len(rows[0])
            if len(cells) > width:
                for k in range(width, len(cells)):
                    if cells[k] != "":
                        raise CsvError("extra_cells", row_line)
                trimmed_rows += 1
                del cells[width:]
            if (len(rows) + 1) * width > max_cells:
                raise CsvError("too_many_cells", row_line)
            if len(cells) < width:
                padded_rows += 1
                while len(cells) < width:
                    cells.append("")
        rows.append(cells)
    if len(rows) < 2:
        raise CsvError("no_rows", -1)
    return CsvTable(delimiter, rows, skipped_lines, padded_rows, trimmed_rows)


# Typed columns


@dataclass
class DateColumn:
    """What `read_date_column` returns.

    `kinds` and `days` have one entry per data row, in the order of the rows: what `read_date`
    gives for its cell. A row whose cell is not a date holds the placeholder ("day", 0) there;
    the column is refused when `bad_count` is above 0, so the placeholder is never used.
    `bad_rows` holds the indices into the rows (the header is 0, the first data row 1) of the
    first MAX_REPORTED_ROWS cells that are not dates, in increasing order, and `bad_count` the
    number of all of them.
    """

    kinds: list[str]
    days: list[int]
    bad_rows: list[int]
    bad_count: int


@dataclass
class NumberColumn:
    """What `read_number_column` returns.

    `values` has one entry per data row, in the order of the rows: what `read_number` gives for
    its cell, None for a blank cell. A row whose cell is not a number holds None too; the column
    is refused when `bad_count` is above 0. `bad_rows` and `bad_count` are as in DateColumn.
    """

    values: list[float | None]
    bad_rows: list[int]
    bad_count: int


def check_column(rows: list[list[str]], column: int) -> None:
    """ValueError unless every row, the header first, has a cell at index `column`.

    Rows from `read_csv` all have as many cells as the header, so for them this asks whether
    `column` is a column of the header. No rows at all is no header: any column is outside.
    """
    if len(rows) == 0 or column < 0:
        raise ValueError("no such column")
    for row in rows:
        if column >= len(row):
            raise ValueError("no such column")


def read_date_column(rows: list[list[str]], column: int) -> DateColumn:
    """The cells of column `column` of the data rows (`rows[1:]`; `rows[0]` is the header) as dates.

    Every cell `read_date` refuses, a blank one included, is a bad row (DateColumn). Days and
    months are returned as read, mixed or not: deciding the granularity of the column, and
    refusing one that mixes them, is `detect_granularity`'s (prepare_reference.py).
    ValueError when `column` is outside a row (`check_column`): a caller error, not a bad cell.
    """
    check_column(rows, column)
    kinds: list[str] = []
    days: list[int] = []
    bad_rows: list[int] = []
    bad_count = 0
    for r in range(1, len(rows)):
        try:
            kind, day = read_date(rows[r][column])
        except ValueError:
            kind, day = "day", 0
            if bad_count < MAX_REPORTED_ROWS:
                bad_rows.append(r)
            bad_count += 1
        kinds.append(kind)
        days.append(day)
    return DateColumn(kinds, days, bad_rows, bad_count)


def read_number_column(rows: list[list[str]], column: int) -> NumberColumn:
    """The cells of column `column` of the data rows as numbers.

    A blank cell is None and is not a bad row: what a blank means depends on the role of the
    column ("Data preparation"). Every cell `read_number` refuses is a bad row (NumberColumn),
    never a 0. ValueError when `column` is outside a row (`check_column`).
    """
    check_column(rows, column)
    values: list[float | None] = []
    bad_rows: list[int] = []
    bad_count = 0
    for r in range(1, len(rows)):
        try:
            value = read_number(rows[r][column])
        except ValueError:
            value = None
            if bad_count < MAX_REPORTED_ROWS:
                bad_rows.append(r)
            bad_count += 1
        values.append(value)
    return NumberColumn(values, bad_rows, bad_count)


# Writing CSV for a spreadsheet


# What a spreadsheet may strip from an unquoted cell: the characters JavaScript's `String.trim`
# removes (white space and line terminators), so a cell that begins or ends with one is quoted.
TRIMMED = frozenset(
    "\t\n\v\f\r \u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a"
    "\u2028\u2029\u202f\u205f\u3000\ufeff"
)


def csv_cell(text: str) -> str:
    """A text cell as it is written to a comma-separated file a spreadsheet will open.

    A cell that starts with `=`, `+`, `-`, `@`, a tab or a carriage return gets a `'` in front,
    so that a spreadsheet does not read it as a formula (FORMATS.md "Result file"). Then, per
    RFC 4180, a cell that contains a quote, a comma, a carriage return or a line feed, or that starts
    or ends with a character of TRIMMED, is put in quotes with its quotes doubled. Numbers are
    written by the caller and do not pass here.
    """
    if len(text) > 0:
        c = text[0]
        if c == "=" or c == "+" or c == "-" or c == "@" or c == "\t" or c == "\r":
            text = "'" + text
    quote = len(text) > 0 and (text[0] in TRIMMED or text[-1] in TRIMMED)
    for c in text:
        if c == '"' or c == "," or c == "\r" or c == "\n":
            quote = True
    if not quote:
        return text
    out = ['"']
    for c in text:
        if c == '"':
            out.append('"')
        out.append(c)
    out.append('"')
    return "".join(out)
