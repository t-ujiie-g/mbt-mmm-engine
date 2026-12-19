"""Reference for the text layer of data preparation (FORMATS.md "Input files"), which the MoonBit
package `table` ports line by line: standard library only, no `csv`, `float()` of a text or
`datetime`; integers below 2^63, divisions and remainders on non-negative operands.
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
    """A cell as numbers and dates read it: its ends trimmed and full-width characters made ASCII, as
    FORMATS.md "Input files", "Characters" says; blanks inside stay."""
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
    """`mantissa * 10^exponent` as a double, for 0 <= mantissa < 10^18, with the accuracy and the
    refusals of FORMATS.md "Input files", "Numbers": exact below 2^53 within 10^±22, else steps of
    at most 10^22. ValueError when not finite or, for a mantissa above 0, below 2^-1022."""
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
    """The number a cell holds, in the forms of FORMATS.md "Input files", "Numbers"; None for a blank
    cell; ValueError for anything else. Built without `float()`: the first 18 significant digits
    make the mantissa of `decimal_to_double`, later digits only move the exponent."""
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
    """Days from 1970-01-01 to the day y-m-d (m 1..12) of the proleptic Gregorian calendar: Howard
    Hinnant's `days_from_civil`, years running from March so that the leap day ends its year, and
    eras of 400 years, 146097 days."""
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
    """The day or the month a cell names, as (kind, day number from 1970-01-01; a month's first
    day), in the forms of FORMATS.md "Input files", "Dates". ValueError for anything else, a blank
    cell included."""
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
    """A CSV text that is refused whole: `kind` one of CSV_ERROR_KINDS, `row` the line on which the
    row starts or -1 for the whole text (FORMATS.md "Input files", "Errors")."""

    def __init__(self, kind: str, row: int):
        super().__init__(kind if row < 0 else f"{kind} in the row starting on line {row}")
        self.kind = kind
        self.row = row


@dataclass
class CsvTable:
    """What `read_csv` returns: `rows[0]` is the header and every row as wide; the counts of empty
    lines skipped, of rows padded and of rows trimmed (FORMATS.md "Input files", "Rows")."""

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
    """The delimiter of a CSV text, one of DELIMITERS, decided from its first DELIMITER_LINES
    non-empty lines (a U+FEFF at the start not counted) by the rule of FORMATS.md "Input files",
    "Delimiter"."""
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
    """The cells of a CSV text, header row first, by the rules, limits and errors of FORMATS.md
    "Input files" (raises CsvError); `delimiter` None is `detect_delimiter(text)`. Lengths count code
    points (UTF-16 code units in the port); `max_rows` counts the header."""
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
    """What `read_date_column` returns: `read_date` of each data row (the placeholder ("day", 0) for
    a bad one), the first MAX_REPORTED_ROWS bad rows (header 0) and the count of all of them
    (FORMATS.md "Input files", "Typed columns")."""

    kinds: list[str]
    days: list[int]
    bad_rows: list[int]
    bad_count: int


@dataclass
class NumberColumn:
    """What `read_number_column` returns: `read_number` of each data row, None for a blank or a bad
    cell, with `bad_rows` and `bad_count` as in DateColumn."""

    values: list[float | None]
    bad_rows: list[int]
    bad_count: int


def check_column(rows: list[list[str]], column: int) -> None:
    """ValueError unless every row, the header first, has a cell at index `column`: for rows from
    `read_csv`, whether it is a column of the header. With no rows any column is outside."""
    if len(rows) == 0 or column < 0:
        raise ValueError("no such column")
    for row in rows:
        if column >= len(row):
            raise ValueError("no such column")


def read_date_column(rows: list[list[str]], column: int) -> DateColumn:
    """The cells of column `column` of the data rows as dates, days and months as read (the
    granularity is `detect_granularity`'s, prepare_reference.py). ValueError when `column` is
    outside a row: a caller error, not a bad cell."""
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
    """The cells of column `column` of the data rows as numbers, a blank None and not a bad row
    (FORMATS.md "Input files", "Blank cells"). ValueError when `column` is outside a row."""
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
    """A text cell as written to a CSV a spreadsheet will open: formula prefixes neutralised and RFC
    4180 quoting, as FORMATS.md "Result file", "Tables written for a spreadsheet" says (white space
    is TRIMMED). Numbers are written by the caller."""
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
