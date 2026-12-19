"""Checks of the text layer of data preparation. Run: python3 -m unittest -v (in bench/reference/).

`float()`, `datetime` and `csv` are used here only, as independent statements of what
table_reference.py computes by hand.
"""

from __future__ import annotations

import csv
import datetime as dt
import io
import json
import random
import unittest
from pathlib import Path

import make_fixtures
import table_reference as table

BENCH = Path(__file__).resolve().parent.parent
EPOCH = dt.date(1970, 1, 1).toordinal()


def bits(value: float) -> str:
    return make_fixtures.double_bits(value)


class Normalise(unittest.TestCase):
    def test_full_width_digits_and_signs_become_ascii(self):
        self.assertEqual(table.normalise("０１２３４５６７８９"), "0123456789")
        self.assertEqual(table.normalise("＋－．，％／"), "+-.,%/")
        self.assertEqual(table.normalise("−"), "-")

    def test_blanks_are_trimmed_at_the_ends_only(self):
        self.assertEqual(table.normalise(" \t　a b　c　\t "), "a b　c")
        self.assertEqual(table.normalise(" \t　"), "")
        self.assertEqual(table.normalise(""), "")

    def test_everything_else_is_kept(self):
        for text in ("abc", "媒体", "￥", "１２a", " x", "x\n", "ー", "–"):
            kept = "".join(table.normalise_char(c) for c in text)
            self.assertEqual(table.normalise(text), kept)
        self.assertEqual(table.normalise("￥ー– \n"), "￥ー– \n")


class Numbers(unittest.TestCase):
    def test_plain_numbers(self):
        for text, value in [
            ("0", 0.0),
            ("42", 42.0),
            ("-42", -42.0),
            ("+42", 42.0),
            ("3.14", 3.14),
            (".5", 0.5),
            ("5.", 5.0),
            ("000123", 123.0),
            ("1e3", 1000.0),
            ("1.5E-3", 0.0015),
            ("2e+2", 200.0),
        ]:
            self.assertEqual(bits(table.read_number(text)), bits(value), text)

    def test_blank_is_none(self):
        for text in ("", " ", "\t", "　", " \t　 "):
            self.assertIsNone(table.read_number(text), repr(text))

    def test_thousands_separators(self):
        for text, value in [("1,000", 1000.0), ("12,345", 12345.0), ("1,234,567.5", 1234567.5), ("0,123", 123.0)]:
            self.assertEqual(table.read_number(text), value, text)
        for text in ("1,00", "1,0000", ",123", "1,,234", "1,234,", "12,34.5", "1234,567", "1.5,000", "1,23,456"):
            with self.assertRaises(ValueError, msg=text):
                table.read_number(text)

    def test_sign_and_currency_once_each_in_either_order(self):
        for text, value in [
            ("¥1,000", 1000.0),
            ("￥1,000", 1000.0),
            ("$12.50", 12.5),
            ("€7", 7.0),
            ("£0.99", 0.99),
            ("-¥500", -500.0),
            ("¥-500", -500.0),
            ("+$5", 5.0),
            ("$+5", 5.0),
        ]:
            self.assertEqual(table.read_number(text), value, text)
        for text in ("--1", "+-1", "¥¥1", "$¥1", "-¥-1", "1-", "1¥", "¥", "-", "+", "-¥", "¥ ", "- 1"):
            with self.assertRaises(ValueError, msg=text):
                table.read_number(text)

    def test_percent_is_kept_as_written(self):
        self.assertEqual(table.read_number("12.5%"), 12.5)
        self.assertEqual(table.read_number("-3％"), -3.0)
        for text in ("%", "1%%", "12 %", "%5"):
            with self.assertRaises(ValueError, msg=text):
                table.read_number(text)

    def test_full_width_and_blanks_around(self):
        self.assertEqual(table.read_number("　－１，２３４．５　"), -1234.5)
        self.assertEqual(table.read_number("  −45.5\t"), -45.5)
        self.assertEqual(table.read_number("＋７"), 7.0)
        with self.assertRaises(ValueError):
            table.read_number("１２　３")

    def test_what_is_not_a_number(self):
        for text in (
            ".", "-.", "e5", "1e", "1e+", "1e-", "abc", "12a", "1 000", "(123)", "NaN", "nan", "inf", "-inf",
            "Infinity", "0x1F", "1.2.3", "1e2.5", "1_000", "٣", "１２３４５６７８９０a", "¥100円", "100円%", "2026-01-05",
        ):  # fmt: skip
            with self.assertRaises(ValueError, msg=text):
                table.read_number(text)

    def test_yen_after_the_number_and_blanks_after_the_currency_sign(self):
        self.assertEqual(table.read_number("100円"), 100.0)
        self.assertEqual(table.read_number("-1,500円"), -1500.0)
        self.assertEqual(table.read_number("¥ 100"), 100.0)
        self.assertEqual(table.read_number("￥　1,000"), 1000.0)
        self.assertEqual(table.read_number("-$ \t2"), -2.0)
        for text in ("¥100円", "100円%", "100%円", "1円0", "円", "100 円", "- 1", "1 ¥"):
            with self.assertRaises(ValueError, msg=text):
                table.read_number(text)

    def test_zero_keeps_its_sign_and_ignores_the_exponent(self):
        self.assertEqual(bits(table.read_number("-0")), bits(-0.0))
        self.assertEqual(bits(table.read_number("-0.000")), bits(-0.0))
        self.assertEqual(bits(table.read_number("0e999")), bits(0.0))
        self.assertEqual(bits(table.read_number("0.000e-99999999999999999999")), bits(0.0))

    def test_too_large_and_too_small_are_errors(self):
        for text in ("1e309", "1e400", "1.8e308", "1e999999999999999999999", "9" * 400):
            with self.assertRaisesRegex(ValueError, "too large", msg=text):
                table.read_number(text)
        for text in ("1e-400", "2e-308", "5e-324", "-1e-99999999999999999999", "0." + "0" * 400 + "1"):
            with self.assertRaisesRegex(ValueError, "too small", msg=text):
                table.read_number(text)
        self.assertEqual(table.read_number("2.2250738585072014e-308"), table.MIN_NORMAL)
        self.assertEqual(table.read_number("1.7e308"), table.decimal_to_double(17, 307))

    def test_the_digits_of_a_cell_do_not_bring_a_long_exponent_back_into_range(self):
        with self.assertRaisesRegex(ValueError, "too large"):
            table.read_number("0." + "0" * 9990 + "1e100000")
        for text in ("1" + "0" * 9979 + "e-100000", "9" * 9990 + "e-" + "9" * 8):
            with self.assertRaisesRegex(ValueError, "too small", msg=text):
                table.read_number(text)

    def test_a_zero_mantissa_is_zero(self):
        self.assertEqual(bits(table.decimal_to_double(0, 0)), bits(0.0))
        self.assertEqual(bits(table.decimal_to_double(0, 5000)), bits(0.0))
        self.assertEqual(bits(table.decimal_to_double(0, -5000)), bits(0.0))

    def test_the_powers_of_ten_are_exact(self):
        self.assertEqual(len(table.POWERS_OF_TEN), table.MAX_EXACT_POWER + 1)
        for k, power in enumerate(table.POWERS_OF_TEN):
            self.assertEqual(int(power), 10**k)
        self.assertEqual(table.EXACT_INTEGER_LIMIT, 2**53)
        self.assertLess(10**table.MANTISSA_DIGITS, 2**63)
        self.assertEqual(table.MIN_NORMAL, 2.0**-1022)
        self.assertEqual(table.INFINITY, float("inf"))

    def test_the_exact_path_equals_float_bit_for_bit(self):
        rng = random.Random(20261206)
        for _ in range(500):
            n_digits = rng.randint(1, 15)
            digits = "".join(rng.choice("0123456789") for _ in range(n_digits))
            point = rng.randint(0, n_digits)
            text = digits[:point] + "." + digits[point:]
            if rng.random() < 0.5:
                # Within the exact path: the exponent of the mantissa is point - n_digits + written.
                written = rng.randint(-22 - (point - n_digits), 22 - (point - n_digits))
                text += rng.choice("eE") + str(written)
            if rng.random() < 0.3:
                text = "-" + text
            self.assertEqual(bits(table.read_number(text)), bits(float(text)), text)

    def test_the_exact_path_at_its_ends(self):
        for mantissa in (1, 3, 2**53 - 1, 123456789012345):
            for exponent in (-22, -1, 0, 1, 22):
                expected = float(f"{mantissa}e{exponent}")
                self.assertEqual(bits(table.decimal_to_double(mantissa, exponent)), bits(expected))

    def test_the_other_path_is_within_a_few_units_in_the_last_place(self):
        rng = random.Random(20261207)
        worst = 0.0
        for _ in range(500):
            n_digits = rng.randint(16, 25)
            digits = rng.choice("123456789") + "".join(rng.choice("0123456789") for _ in range(n_digits - 1))
            text = digits[0] + "." + digits[1:] + "e" + str(rng.randint(-300, 300))
            expected = float(text)
            error = abs(table.read_number(text) - expected) / expected
            worst = max(worst, error)
            self.assertLess(error, 1e-15, text)
        # Few digits with an exponent beyond the exact table take the same path.
        for _ in range(500):
            text = str(rng.randint(1, 99999)) + "e" + str(rng.choice((-1, 1)) * rng.randint(23, 300))
            expected = float(text)
            error = abs(table.read_number(text) - expected) / expected
            worst = max(worst, error)
            self.assertLess(error, 1e-15, text)
        self.assertGreater(worst, 0.0)

    def test_digits_after_the_mantissa_only_move_the_exponent(self):
        self.assertEqual(table.read_number("1234567890123456789012345"), table.decimal_to_double(123456789012345678, 7))
        self.assertEqual(table.read_number("0.1234567890123456789"), table.decimal_to_double(123456789012345678, -18))
        self.assertEqual(table.read_number("0.000123"), table.decimal_to_double(123, -6))
        self.assertEqual(table.read_number("9007199254740993"), 9007199254740992.0)
        self.assertEqual(bits(table.read_number("1" + "0" * 30)), bits(1e30))


class Calendar(unittest.TestCase):
    def test_floor_div(self):
        for a in range(-50, 51):
            for b in (1, 2, 7, 400):
                self.assertEqual(table.floor_div(a, b), a // b)

    def test_days_match_datetime(self):
        # Every day of the years a date may have, and a spread over the years datetime knows.
        first = dt.date(table.MIN_YEAR - 1, 1, 1).toordinal() - EPOCH
        last = dt.date(table.MAX_YEAR + 1, 12, 31).toordinal() - EPOCH
        days = list(range(first, last + 1))
        days += list(range(dt.date(1, 1, 1).toordinal() - EPOCH, dt.date(9999, 12, 31).toordinal() - EPOCH, 97))
        for n in days:
            date = dt.date.fromordinal(n + EPOCH)
            self.assertEqual(table.civil_from_days(n), (date.year, date.month, date.day))
            self.assertEqual(table.days_from_civil(date.year, date.month, date.day), n)
            self.assertEqual(table.weekday(n), date.weekday())
            self.assertEqual(table.format_day(n), date.isoformat())

    def test_known_days(self):
        self.assertEqual(table.days_from_civil(1970, 1, 1), 0)
        self.assertEqual(table.days_from_civil(1969, 12, 31), -1)
        self.assertEqual(table.days_from_civil(2000, 3, 1), 11017)
        self.assertEqual(table.weekday(0), 3)
        self.assertEqual(table.weekday(table.days_from_civil(2026, 1, 5)), 0)
        self.assertEqual(table.weekday(table.days_from_civil(1900, 1, 7)), 6)
        self.assertEqual(table.format_day(table.days_from_civil(2026, 1, 5)), "2026-01-05")
        self.assertEqual(table.format_day(table.days_from_civil(1, 1, 1)), "0001-01-01")

    def test_days_in_month(self):
        for y in list(range(1, 2500, 7)) + [1900, 2000, 2024, 2025, 2100, 2200, 2400]:
            for m in range(1, 13):
                following = dt.date(y + (m == 12), m % 12 + 1, 1)
                self.assertEqual(table.days_in_month(y, m), (following - dt.date(y, m, 1)).days, (y, m))
        self.assertTrue(table.is_leap_year(2000) and table.is_leap_year(2024))
        self.assertFalse(table.is_leap_year(1900) or table.is_leap_year(2100) or table.is_leap_year(2026))

    def test_padded(self):
        self.assertEqual(table.padded(0, 2), "00")
        self.assertEqual(table.padded(7, 2), "07")
        self.assertEqual(table.padded(12, 2), "12")
        self.assertEqual(table.padded(123, 2), "123")
        self.assertEqual(table.padded(45, 4), "0045")


class Dates(unittest.TestCase):
    DAY = table.days_from_civil(2026, 1, 5)
    MONTH = table.days_from_civil(2026, 1, 1)

    def test_days(self):
        for text in (
            "2026-01-05", "2026-1-5", "2026-1-05", "2026/01/05", "2026/1/5", "20260105", "2026年1月5日",
            "2026年01月05日", "２０２６年１月５日", "２０２６／１／５", "２０２６０１０５", "2026－01－05", "2026−1−5",
            " 2026-01-05\t", "　2026/1/5　",
        ):  # fmt: skip
            self.assertEqual(table.read_date(text), ("day", self.DAY), text)

    def test_months(self):
        for text in ("2026-01", "2026-1", "2026/1", "2026/01", "2026年1月", "2026年01月", "２０２６年１月", " 2026-01 "):
            self.assertEqual(table.read_date(text), ("month", self.MONTH), text)
        self.assertEqual(table.read_date("2026年12月"), ("month", table.days_from_civil(2026, 12, 1)))

    def test_every_day_of_some_years_in_every_form(self):
        for y in (1900, 2000, 2024, 2026, 2200):
            date = dt.date(y, 1, 1)
            while date.year == y:
                n = date.toordinal() - EPOCH
                m, d = date.month, date.day
                for text in (date.isoformat(), f"{y}/{m}/{d}", f"{y}{m:02d}{d:02d}", f"{y}年{m}月{d}日"):
                    self.assertEqual(table.read_date(text), ("day", n), text)
                date += dt.timedelta(days=1)

    def test_a_blank_is_an_error(self):
        for text in ("", " ", "　\t"):
            with self.assertRaisesRegex(ValueError, "blank"):
                table.read_date(text)

    def test_dates_that_do_not_exist(self):
        for text in (
            "2026-02-30", "2025-02-29", "1900-02-29", "2100年2月29日", "2026-04-31", "20260230", "2026-01-00",
            "2026/1/32",
        ):  # fmt: skip
            with self.assertRaisesRegex(ValueError, "no such day", msg=text):
                table.read_date(text)
        for text in ("2026-13-01", "2026-00-10", "20261301", "2026年13月", "2026年0月", "2026-13", "2026/0"):
            with self.assertRaisesRegex(ValueError, "no such month", msg=text):
                table.read_date(text)
        self.assertEqual(table.read_date("2024-02-29")[0], "day")
        self.assertEqual(table.read_date("2000-02-29")[0], "day")

    def test_the_range_of_years(self):
        self.assertEqual((table.MIN_YEAR, table.MAX_YEAR), (1900, 2200))
        self.assertEqual(table.read_date("1900-01-01"), ("day", table.days_from_civil(1900, 1, 1)))
        self.assertEqual(table.read_date("22001231"), ("day", table.days_from_civil(2200, 12, 31)))
        self.assertEqual(table.read_date("2200年12月"), ("month", table.days_from_civil(2200, 12, 1)))
        for text in ("1899-12-31", "2201-01-01", "18991231", "22010101", "1899/12", "2201年1月", "0000-01-01"):
            with self.assertRaisesRegex(ValueError, "year out of range", msg=text):
                table.read_date(text)

    def test_a_day_may_be_followed_by_midnight(self):
        day = table.days_from_civil(2026, 1, 5)
        for text in ("2026-01-05 00:00:00", "2026-01-05T00:00", "2026/1/5 0:00", "20260105 00:00", "2026年1月5日 0:00", "2026-01-05 0:00:00"):
            self.assertEqual(table.read_date(text), ("day", day), text)
        for text in ("2026-01-05 01:00", "2026-01-05 00:01", "2026-01-05 0", "2026-01-05 00:00:00:00", "2026-01-05  00:00", "2026-01-05 :00", "2026-01-05 000:00"):
            with self.assertRaises(ValueError, msg=text):
                table.read_date(text)
        self.assertFalse(table.is_midnight("x 0:00", 2))
        self.assertTrue(table.is_midnight("x 0:00", 1))

    def test_what_is_not_a_date(self):
        for text in (
            "202601", "2026", "26/1/5", "2026-01-05 01:00", "2026-01-05 0:00:01", "2026-01 00:00", "2026-01/05",
            "2026/01-05", "2026-001-05", "2026-01-005", "2026-01-", "2026-", "2026--05", "2026年1月5", "2026年1",
            "2026年1日", "2026年1月5日月", "2026年 1月 5日", "2026.01.05", "01/05/2026", "1/5/2026", "Jan 5 2026",
            "2026-1-5-", "2026/1/5/", "2026-01-05x", "202601051", "2026010", "abcd-01-05", "令和8年1月5日",
            "2026 01 05", "-2026-01-05", "+20260105", "2026年1月5日(月)", "2026年1/5", "2026/1月", "2026-1月5日",
            "12345678901234567890", "٢٠٢٦-01-05",
        ):  # fmt: skip
            with self.assertRaisesRegex(ValueError, "not a date", msg=text):
                table.read_date(text)


def rows_of(text: str, delimiter: str | None = None, **limits) -> list[list[str]]:
    return table.read_csv(text, delimiter, **limits).rows


class Csv(unittest.TestCase):
    def assert_error(self, kind: str, row: int, text: str, delimiter: str | None = None, **limits):
        with self.assertRaises(table.CsvError) as raised:
            table.read_csv(text, delimiter, **limits)
        self.assertEqual((raised.exception.kind, raised.exception.row), (kind, row), repr(text))
        self.assertIn(raised.exception.kind, table.CSV_ERROR_KINDS)

    def test_a_table(self):
        read = table.read_csv("date,kpi\n2026-01-05,10\n2026-01-12,12\n")
        self.assertEqual(read, table.CsvTable(",", [["date", "kpi"], ["2026-01-05", "10"], ["2026-01-12", "12"]], 0, 0, 0))

    def test_line_ends(self):
        expected = [["a", "b"], ["1", "2"], ["3", "4"]]
        for end in ("\n", "\r\n", "\r"):
            self.assertEqual(rows_of(f"a,b{end}1,2{end}3,4{end}"), expected, repr(end))
            self.assertEqual(rows_of(f"a,b{end}1,2{end}3,4"), expected, repr(end))
        self.assertEqual(rows_of("a,b\r\n1,2\n3,4\r"), expected)

    def test_bom_is_dropped_at_the_start_only(self):
        self.assertEqual(rows_of("﻿a,b\n1,2\n"), [["a", "b"], ["1", "2"]])
        self.assertEqual(rows_of("a,﻿b\n1,2\n"), [["a", "﻿b"], ["1", "2"]])
        self.assertEqual(table.read_csv("﻿a;b\n1;2\n").delimiter, ";")
        self.assert_error("no_rows", -1, "﻿")

    def test_quotes(self):
        text = 'media,note\n"TV, national","said ""hi"""\n"line1\nline2","a\r\nb"\n"",x\n'
        self.assertEqual(
            rows_of(text),
            [["media", "note"], ["TV, national", 'said "hi"'], ["line1\nline2", "a\r\nb"], ["", "x"]],
        )
        self.assertEqual(rows_of('a,b\n1,"2"'), [["a", "b"], ["1", "2"]])
        self.assertEqual(rows_of('a,b\n"""",""""""\n'), [["a", "b"], ['"', '""']])

    def test_a_quote_inside_an_unquoted_field_is_a_character(self):
        self.assertEqual(rows_of('a,b\n5" screen, x "y"\n'), [["a", "b"], ['5" screen', ' x "y"']])

    def test_agrees_with_the_csv_module(self):
        rng = random.Random(20261208)
        pieces = ["a", "b", "媒体", " ", '"', ",", ";", "\t", "\n", "\r\n", "１", "x y", "=", "'"]
        for _ in range(300):
            width = rng.randint(1, 5)
            rows = [
                ["".join(rng.choice(pieces) for _ in range(rng.randint(0, 4))) for _ in range(width)]
                for _ in range(rng.randint(2, 6))
            ]
            for delimiter in table.DELIMITERS:
                out = io.StringIO()
                csv.writer(out, delimiter=delimiter, lineterminator=rng.choice(("\n", "\r\n"))).writerows(rows)
                read = table.read_csv(out.getvalue(), delimiter)
                self.assertEqual(read.rows, rows, repr(out.getvalue()))
                self.assertEqual((read.skipped_lines, read.padded_rows), (0, 0))

    def test_only_quotes(self):
        self.assert_error("unclosed_quote", 1, '"')
        self.assert_error("no_rows", -1, '""')
        self.assert_error("unclosed_quote", 1, '"""')
        self.assert_error("no_rows", -1, '""""')
        self.assertEqual(rows_of('""\n""\n'), [[""], [""]])
        self.assertEqual(rows_of('"\n"\n"\n"\n'), [["\n"], ["\n"]])
        self.assert_error("unclosed_quote", 1, '"' * 9999)
        self.assert_error("field_too_long", 1, '"' * 20003)
        self.assertEqual(rows_of("x\n" + '"' * 20002), [["x"], ['"' * 10000]])

    def test_unclosed_quote(self):
        self.assert_error("unclosed_quote", 3, 'a,b\n1,2\n3,"oops\nmore\n')
        self.assert_error("unclosed_quote", 2, 'a,b\n"x""\n')
        self.assert_error("unclosed_quote", 1, '"a,b\n1,2\n')

    def test_after_quote(self):
        self.assert_error("after_quote", 2, 'a,b\n"x"y,1\n')
        self.assert_error("after_quote", 1, '"a" ,b\n1,2\n')
        self.assert_error("after_quote", 3, 'a\n\n"x"garbage"more"\n')
        self.assert_error("after_quote", 2, 'a;b\n"x",y\n', ";")

    def test_empty_lines_are_skipped_and_counted(self):
        read = table.read_csv("\na,b\n\n1,2\n\r\n\r\n3,4\n\n")
        self.assertEqual(read.rows, [["a", "b"], ["1", "2"], ["3", "4"]])
        self.assertEqual(read.skipped_lines, 5)
        self.assertEqual(table.read_csv("a,b\r\r1,2\r\r").skipped_lines, 2)
        self.assertEqual(table.read_csv("a,b\n1,2\n").skipped_lines, 0)

    def test_a_line_of_blanks_is_a_row(self):
        read = table.read_csv("a,b\n \n1,2\n")
        self.assertEqual(read.rows, [["a", "b"], [" ", ""], ["1", "2"]])
        self.assertEqual((read.skipped_lines, read.padded_rows), (0, 1))

    def test_cells_are_not_trimmed(self):
        self.assertEqual(rows_of("a, b\n 1 ,2\t\n"), [["a", " b"], [" 1 ", "2\t"]])

    def test_short_rows_are_padded_and_counted(self):
        read = table.read_csv("a,b,c\n1\n1,2\n1,2,3\n,,\n")
        self.assertEqual(read.rows, [["a", "b", "c"], ["1", "", ""], ["1", "2", ""], ["1", "2", "3"], ["", "", ""]])
        self.assertEqual(read.padded_rows, 2)
        self.assertEqual(rows_of("a,b\n1,"), [["a", "b"], ["1", ""]])

    def test_a_row_longer_than_the_header_is_an_error(self):
        self.assert_error("extra_cells", 2, "a,b\n1,2,3\n")
        read = table.read_csv("a,b\n1,2,\n3,4,,\n5,6\n")
        self.assertEqual((read.rows, read.trimmed_rows, read.padded_rows), ([["a", "b"], ["1", "2"], ["3", "4"], ["5", "6"]], 2, 0))
        self.assert_error("extra_cells", 2, "a,b\n1,2, \n")
        self.assert_error("extra_cells", 2, "a,b\n1,2,,x\n")
        self.assert_error("extra_cells", 6, "a,b\n\n\n1,2\n\n1,2,3\n")

    def test_the_row_of_an_error_is_the_line_it_starts_on(self):
        self.assert_error("extra_cells", 6, 'a,b\n"x\r\ny",1\n"p\rq",2\n3,4,5\n')
        self.assert_error("extra_cells", 4, 'a,b\n"x\ny",1\n3,4,5\n')
        self.assert_error("extra_cells", 3, "a,b\r1,2\r3,4,5\r")
        self.assert_error("after_quote", 2, 'a,b\n1,"x\n\n\ny"z\n')

    def test_no_rows(self):
        for text in ("", "a,b", "a,b\n", "\n\n\r\n", "﻿", "﻿\n", '"a\nb"'):
            self.assert_error("no_rows", -1, text)

    def test_detected_delimiter(self):
        for text, delimiter in [
            ("a,b\n1,2\n", ","),
            ("a\tb\n1\t2\n", "\t"),
            ("a;b\n1;2\n", ";"),
            ("date;kpi\n2026-01-05;1,5\n", ";"),
            ("date\tkpi\n2026-01-05\t1,5\n", "\t"),
            # the largest count
            ("a;b;c,d\n1;2;3,4\n", ";"),
            ("a,b\tc\td;e;f;g\n1,2\t3\t4;5;6;7\n", ";"),
            ("a,b,c\td\n1,2,3\t4\n", ","),
            # ties
            ("a,b;c\td\n1,2;3\t4\n", ","),
            ("a,b;c\n1,2;3\n", ","),
            ("a,b\tc\n1,2\t3\n", ","),
            ("a\tb;c\n1\t2;3\n", "\t"),
            # the same count on every line
            ("a,b;c\n1;2\n", ";"),
            ("a,b;c\n1,2,3;4\n", ";"),
            # none qualifies
            ("a b\n1 2\n", ","),
            ("a;b\n1;2;3\n", ","),
            ("", ","),
            ("\n\n", ","),
            # quotes
            ('name,note\n"a;b;c",x\n"d;e",y\n', ","),
            ('name;note\n"a\nb,c";x\ny;z\n', ";"),
            ('"a,b";"c,d,e"\n1;2\n', ";"),
            # empty lines and a byte-order mark are not lines
            ("﻿\n\na;b\n\n1;2\n", ";"),
            ("﻿;\n;\n", ";"),
        ]:
            self.assertEqual(table.detect_delimiter(text), delimiter, repr(text))
            self.assertIn(table.detect_delimiter(text), table.DELIMITERS)

    def test_the_delimiter_is_decided_from_the_first_lines(self):
        self.assertEqual(table.DELIMITER_LINES, 10)
        self.assertEqual(table.DELIMITERS, (",", "\t", ";"))
        self.assertEqual(table.detect_delimiter("k,v\n" * 10 + "x;y;z\n"), ",")
        self.assertEqual(table.detect_delimiter("k,v\n" * 9 + "x;y;z\n"), ",")
        self.assertEqual(table.detect_delimiter("k;v\n" * 9 + "x,y;z\n"), ";")
        self.assertEqual(table.detect_delimiter("k;v,w\n" * 10 + "x;y\n"), ",")
        self.assertEqual(table.detect_delimiter("k;v,w\n" * 9 + "x;y\n"), ";")
        self.assertEqual(table.detect_delimiter("k;v,w\n\n" * 9 + "\n\nx;y\n"), ";")
        read = table.read_csv("k,v\n" * 10 + "x;y;z\n")
        self.assertEqual((read.delimiter, read.rows[10], read.padded_rows), (",", ["x;y;z", ""], 1))

    def test_a_given_delimiter_is_used(self):
        self.assertEqual(table.read_csv("a;b\n1;2\n", ","), table.CsvTable(",", [["a;b"], ["1;2"]], 0, 0, 0))
        self.assertEqual(rows_of("a,b\n1,2\n", ";"), [["a,b"], ["1,2"]])
        self.assertEqual(rows_of("a,b\n1,2\n", "\t"), [["a,b"], ["1,2"]])
        self.assertEqual(rows_of("媒体;費用\nテレビ;1,5\n", ";"), [["媒体", "費用"], ["テレビ", "1,5"]])
        for delimiter in ("", "|", " ", '"', "\n", ",,"):
            with self.assertRaises(ValueError) as raised:
                table.read_csv("a,b\n1,2\n", delimiter)
            self.assertNotIsInstance(raised.exception, table.CsvError)

    def test_the_default_limits_are_the_constants(self):
        self.assertEqual(table.MAX_FILE_BYTES, 50 * 1024 * 1024)
        self.assertEqual(table.MAX_ROWS, 1_000_000)
        self.assertEqual(table.MAX_COLUMNS, 500)
        self.assertEqual(table.MAX_FIELD_LENGTH, 10_000)
        self.assertEqual(table.MAX_CELLS, 10_000_000)
        self.assertEqual(
            table.read_csv.__defaults__,
            (None, table.MAX_FILE_BYTES, table.MAX_ROWS, table.MAX_COLUMNS, table.MAX_FIELD_LENGTH, table.MAX_CELLS),
        )

    def test_the_default_limits_of_columns_and_fields(self):
        wide = ",".join(["c"] * table.MAX_COLUMNS)
        self.assertEqual(len(rows_of(wide + "\n" + wide + "\n")[1]), table.MAX_COLUMNS)
        self.assert_error("too_many_columns", 1, wide + ",c\n" + wide + "\n")
        long = "x" * table.MAX_FIELD_LENGTH
        self.assertEqual(rows_of("a\n" + long + "\n"), [["a"], [long]])
        self.assert_error("field_too_long", 2, "a\n" + long + "x\n")
        self.assert_error("field_too_long", 2, 'a\n"' + long + "x")

    def test_max_file_bytes(self):
        text = "a,b\n1,2\n3,4"
        self.assertEqual(len(rows_of(text, max_file_bytes=len(text))), 3)
        self.assert_error("too_large", -1, text, max_file_bytes=len(text) - 1)
        self.assert_error("too_large", -1, "﻿" + text, max_file_bytes=len(text))

    def test_max_rows_counts_the_header_and_not_the_empty_lines(self):
        self.assertEqual(len(rows_of("a\n1\n2\n", max_rows=3)), 3)
        self.assertEqual(len(rows_of("a\n\n1\n\n2\n\n\n", max_rows=3)), 3)
        self.assert_error("too_many_rows", 4, "a\n1\n2\n3", max_rows=3)
        self.assert_error("too_many_rows", 6, "a\n\n1\n2\n\n3\n", max_rows=3)
        self.assert_error("too_many_rows", 2, "a\n1\n", max_rows=1)

    def test_max_columns(self):
        self.assertEqual(rows_of("a,b,c\n1,2,3\n", max_columns=3), [["a", "b", "c"], ["1", "2", "3"]])
        self.assert_error("too_many_columns", 1, "a,b,c,d\n1,2,3,4\n", max_columns=3)
        self.assert_error("too_many_columns", 2, "a,b,c\n1,2,3,\n", max_columns=3)
        self.assert_error("too_many_columns", 2, "a,b\n1,2,3,4\n", max_columns=3)
        self.assert_error("extra_cells", 2, "a,b\n1,2,3\n", max_columns=3)

    def test_max_cells_counts_the_rows_as_wide_as_the_header(self):
        self.assertEqual(rows_of("a,b,c\n1\n\n2\n", max_cells=9), [["a", "b", "c"], ["1", "", ""], ["2", "", ""]])
        self.assert_error("too_many_cells", 5, "a,b,c\n1\n\n2\n3\n", max_cells=9)
        # Cells dropped beyond the header do not count; the header does.
        self.assertEqual(len(rows_of("a,b\n1,2,\n3,4\n", max_cells=6)), 3)
        self.assert_error("too_many_cells", 3, "a,b\n1,2,\n3,4\n", max_cells=5)
        self.assert_error("too_many_cells", 2, "a,b\n1,2\n", max_cells=3)
        # A row with a cell beyond the header is refused as such first.
        self.assert_error("extra_cells", 2, "a,b\n1,2,3\n", max_cells=2)

    def test_the_default_limit_of_cells(self):
        # 2,000 bytes of short rows under a header of MAX_COLUMNS cells, refused at the row that
        # passes MAX_CELLS instead of being filled to 500 cells each.
        header = ",".join(["c"] * table.MAX_COLUMNS)
        rows = table.MAX_CELLS // table.MAX_COLUMNS
        self.assertEqual(len(table.read_csv(header + "\n" + "x\n" * (rows - 1)).rows), rows)
        self.assert_error("too_many_cells", rows + 1, header + "\n" + "x\n" * rows)

    def test_max_field_length(self):
        self.assertEqual(rows_of("abcde,b\n12345,テレビ広告\n", max_field_length=5)[1], ["12345", "テレビ広告"])
        self.assert_error("field_too_long", 2, "a,b\n123456,2\n", max_field_length=5)
        self.assert_error("field_too_long", 1, "abcdef,b\n1,2\n", max_field_length=5)
        self.assertEqual(rows_of('a,b\n"12,45",2\n', max_field_length=5)[1], ["12,45", "2"])
        self.assert_error("field_too_long", 2, 'a,b\n"12,456",2\n', max_field_length=5)
        # Doubled quotes count once, as the cell holds them.
        self.assertEqual(rows_of('a,b\n"1""""5",2\n', max_field_length=4)[1], ['1""5', "2"])
        self.assert_error("field_too_long", 2, 'a,b\n"1""""5",2\n', max_field_length=3)

    def test_an_unclosed_quote_stops_at_the_field_limit(self):
        # The error comes from the field that grew too long, before the rest of the text is read:
        # what follows the limit is never looked at, so an error further on is not reached.
        text = 'a,b\n1,"' + "x" * 6 + '"garbage\n'
        self.assert_error("field_too_long", 2, text, max_field_length=5)
        self.assert_error("after_quote", 2, text, max_field_length=6)
        self.assert_error("field_too_long", 2, 'a,b\n1,"2\n3,4\n5,6\n7,8\n', max_field_length=5)
        self.assert_error("unclosed_quote", 2, 'a,b\n1,"2\n3,4\n5,6\n7,8\n', max_field_length=50)

    def test_error_message_names_the_kind_and_the_line(self):
        with self.assertRaises(ValueError) as raised:
            table.read_csv("a,b\n1,2,3\n")
        self.assertEqual(str(raised.exception), "extra_cells in the row starting on line 2")
        with self.assertRaises(ValueError) as raised:
            table.read_csv("")
        self.assertEqual(str(raised.exception), "no_rows")

    def test_japanese(self):
        text = (
            "日付,媒体,キャンペーン,費用\n"
            '2026年1月5日,テレビ,春の新生活,"￥1,200,000"\n'
            "２０２６年１月１２日,検索,ブランド指名,３５００００\n"
        )
        rows = rows_of(text)
        self.assertEqual(rows[0], ["日付", "媒体", "キャンペーン", "費用"])
        self.assertEqual([table.read_date(r[0]) for r in rows[1:]], [("day", 20458), ("day", 20465)])
        self.assertEqual([table.read_number(r[3]) for r in rows[1:]], [1200000.0, 350000.0])


class CsvCell(unittest.TestCase):
    def test_plain_cells_are_unchanged(self):
        for text in ("", "abc", "テレビ", "0", "a=b", "a-b", "a@b", "a;b", "a\tb", "a'b", "＝x", "'=1", "\x85x", "\u200bx"):
            self.assertEqual(table.csv_cell(text), text)

    def test_formula_starts_get_an_apostrophe(self):
        for start in ("=", "+", "-", "@", "\t"):
            self.assertEqual(table.csv_cell(start + "x"), "'" + start + "x")
        for start in ("=", "+", "-", "@"):
            self.assertEqual(table.csv_cell(start), "'" + start)
        self.assertEqual(table.csv_cell("\t"), "\"'\t\"")
        self.assertEqual(table.csv_cell("\rx"), "\"'\rx\"")
        self.assertEqual(table.csv_cell("-キャンペーン"), "'-キャンペーン")

    def test_quoting(self):
        self.assertEqual(table.csv_cell("a,b"), '"a,b"')
        self.assertEqual(table.csv_cell('say "hi"'), '"say ""hi"""')
        self.assertEqual(table.csv_cell("line1\nline2"), '"line1\nline2"')
        self.assertEqual(table.csv_cell("a\rb"), '"a\rb"')
        self.assertEqual(table.csv_cell('"'), '""""')
        self.assertEqual(table.csv_cell('=HYPERLINK("u","x")'), '"\'=HYPERLINK(""u"",""x"")"')

    def test_surrounding_blanks_are_quoted(self):
        for text in (" =x", "x ", " x", "\u3000x", "x\u3000", "\ufeffx", "\u00a0x", "x\t"):
            self.assertEqual(table.csv_cell(text), '"' + text + '"')

    def test_trimmed_is_what_javascript_trims(self):
        self.assertEqual(len(table.TRIMMED), 25)
        self.assertNotIn("\x85", table.TRIMMED)
        self.assertNotIn("\u200b", table.TRIMMED)

    def test_read_csv_reads_back_what_was_written(self):
        cells = make_fixtures.TEXT_CSV_CELLS
        text = "h\n" + "".join(table.csv_cell(c) + "\n" for c in cells if c != "")
        read = table.read_csv(text, ",")
        for cell, row in zip([c for c in cells if c != ""], read.rows[1:], strict=True):
            self.assertEqual(len(row), 1)
            self.assertIn(row[0], (cell, "'" + cell))
            self.assertEqual(row[0] != cell, cell[0] in "=+-@\t\r", repr(cell))
        self.assertEqual(next(csv.reader(io.StringIO(table.csv_cell('=a,"b"\nc')))), ["'=a,\"b\"\nc"])


class Columns(unittest.TestCase):
    def test_every_bad_date_is_reported_with_its_row(self):
        rows = [["date"], ["2026-01-05"], [""], ["2026-02-30"], ["2026/1"], ["abc"], ["2026-01-19 01:00"]]
        read = table.read_date_column(rows, 0)
        self.assertEqual(read.bad_rows, [2, 3, 5, 6])
        self.assertEqual(read.bad_count, 4)
        self.assertEqual(read.kinds, ["day", "day", "day", "month", "day", "day"])
        jan5 = dt.date(2026, 1, 5).toordinal() - EPOCH
        jan1 = dt.date(2026, 1, 1).toordinal() - EPOCH
        self.assertEqual(read.days, [jan5, 0, 0, jan1, 0, 0])

    def test_dates_agree_with_read_date_cell_by_cell(self):
        cells = make_fixtures.TEXT_DATES
        read = table.read_date_column([["h"]] + [[c] for c in cells], 0)
        bad = []
        for r, cell in enumerate(cells, start=1):
            try:
                expected = table.read_date(cell)
            except ValueError:
                bad.append(r)
                expected = ("day", 0)
            self.assertEqual((read.kinds[r - 1], read.days[r - 1]), expected, repr(cell))
        self.assertEqual(read.bad_count, len(bad))
        self.assertEqual(read.bad_rows, bad[: table.MAX_REPORTED_ROWS])

    def test_mixed_days_and_months_are_returned_as_read(self):
        read = table.read_date_column([["月"], ["2026-01"], ["2026-02-01"], ["2026年3月"]], 0)
        self.assertEqual(read.kinds, ["month", "day", "month"])
        self.assertEqual((read.bad_rows, read.bad_count), ([], 0))

    def test_blank_numbers_are_none_and_not_bad(self):
        rows = [["kpi"], ["10"], [""], [" 　"], ["abc"], ["(1200)"], ["1e400"], ["-0"], ["0"]]
        read = table.read_number_column(rows, 0)
        self.assertEqual(read.bad_rows, [4, 5, 6])
        self.assertEqual(read.bad_count, 3)
        self.assertEqual(read.values[:3], [10.0, None, None])
        self.assertEqual(read.values[3:6], [None, None, None])
        self.assertEqual([bits(v) for v in read.values[6:]], [bits(-0.0), bits(0.0)])

    def test_numbers_agree_with_read_number_cell_by_cell(self):
        cells = make_fixtures.TEXT_NUMBERS
        read = table.read_number_column([["h"]] + [[c] for c in cells], 0)
        bad = []
        for r, cell in enumerate(cells, start=1):
            try:
                expected = table.read_number(cell)
            except ValueError:
                bad.append(r)
                expected = None
            self.assertEqual(read.values[r - 1], expected, repr(cell))
        self.assertGreater(len(bad), table.MAX_REPORTED_ROWS)
        self.assertEqual(read.bad_count, len(bad))
        self.assertEqual(read.bad_rows, bad[: table.MAX_REPORTED_ROWS])

    def test_the_report_keeps_twenty_rows_and_the_true_count(self):
        self.assertEqual(table.MAX_REPORTED_ROWS, 20)
        for n in (19, 20, 21, 1000):
            rows = [["a", "b"]] + [["x", "y"]] * n
            for read in (table.read_date_column(rows, 0), table.read_number_column(rows, 1)):
                self.assertEqual(read.bad_count, n)
                self.assertEqual(read.bad_rows, list(range(1, min(n, 20) + 1)))
        rows = [["a"]] + [["1"]] * 30 + [["x"]] * 30
        read = table.read_number_column(rows, 0)
        self.assertEqual((read.bad_rows, read.bad_count), (list(range(31, 51)), 30))

    def test_only_the_header_gives_empty_columns(self):
        self.assertEqual(table.read_date_column([["date"]], 0), table.DateColumn([], [], [], 0))
        self.assertEqual(table.read_number_column([["kpi"]], 0), table.NumberColumn([], [], 0))

    def test_a_column_outside_the_rows_raises(self):
        rows = [["date", "kpi"], ["2026-01-05", "1"]]
        for read in (table.read_date_column, table.read_number_column):
            for column in (-1, 2, 100):
                with self.assertRaises(ValueError):
                    read(rows, column)
            with self.assertRaises(ValueError):
                read([], 0)
            with self.assertRaises(ValueError):
                read([["date", "kpi"], ["2026-01-05"]], 1)

    def test_a_japanese_export_read_with_read_csv(self):
        text = (
            "日付,媒体,費用,表示回数\n"
            '2026年1月5日,テレビ,"￥1,200,000",３４５６７８\n'
            "２０２６/１/１２,検索,,\"12,345\"\n"
            "2026/1/19,検索,350000円,-\n"
        )
        rows = table.read_csv(text).rows
        dates = table.read_date_column(rows, 0)
        days = [dt.date(2026, 1, d).toordinal() - EPOCH for d in (5, 12, 19)]
        self.assertEqual(dates, table.DateColumn(["day"] * 3, days, [], 0))
        self.assertEqual(table.read_number_column(rows, 2), table.NumberColumn([1200000.0, None, 350000.0], [], 0))
        self.assertEqual(table.read_number_column(rows, 3), table.NumberColumn([345678.0, 12345.0, None], [3], 1))
        media = table.read_date_column(rows, 1)
        self.assertEqual((media.bad_rows, media.bad_count), ([1, 2, 3], 3))


class Golden(unittest.TestCase):
    """The committed text.json is what the reference computes today, bit for bit."""

    def test_text_golden_is_current(self):
        kept = json.loads((BENCH / "golden" / "text.json").read_text())
        now = json.loads(json.dumps(make_fixtures.text_golden()))
        self.assertEqual(sorted(kept), sorted(now))
        for family in now:
            self.assertEqual(kept[family], now[family], family)

    def test_every_outcome_is_in_the_golden(self):
        g = make_fixtures.text_golden()
        self.assertEqual({e["error"]["kind"] for e in g["csv"] if "error" in e}, set(table.CSV_ERROR_KINDS))
        self.assertEqual({e["table"]["delimiter"] for e in g["csv"] if "table" in e}, set(table.DELIMITERS))
        self.assertTrue(any(e["table"]["padded_rows"] > 0 for e in g["csv"] if "table" in e))
        self.assertTrue(any(e["table"]["skipped_lines"] > 0 for e in g["csv"] if "table" in e))
        for family, outcomes in (("numbers", ("value", "blank", "error")), ("dates", ("kind", "error"))):
            for outcome in outcomes:
                self.assertTrue(any(outcome in e for e in g[family]), (family, outcome))
        self.assertEqual({e["kind"] for e in g["dates"] if "kind" in e}, {"day", "month"})
        self.assertEqual({e["weekday"] for e in g["calendar"]}, set(range(7)))
        self.assertTrue(any("error" in e for e in g["columns"]))
        for family in ("dates", "numbers"):
            counts = {e[family]["bad_count"] for e in g["columns"] if family in e}
            self.assertTrue({0, table.MAX_REPORTED_ROWS, table.MAX_REPORTED_ROWS + 1} <= counts, (family, counts))
        for e in g["numbers"]:
            if "value" in e:
                self.assertEqual(bits(e["value"]), e["bits"])
                self.assertEqual(len(e["bits"]), 16)

    def test_number_values_survive_json(self):
        kept = json.loads((BENCH / "golden" / "text.json").read_text())
        for e in kept["numbers"]:
            if "value" in e:
                self.assertEqual(bits(e["value"]), e["bits"], e["text"])


if __name__ == "__main__":
    unittest.main()
