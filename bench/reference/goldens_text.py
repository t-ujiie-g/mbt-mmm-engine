"""The goldens of reading a table and of preparing the data."""

from __future__ import annotations

import struct

import prepare_cases
import prepare_geo_cases
import prepare_geo_reference as prep_geo
import prepare_reference as prep
import table_reference as table
import text_cases
from goldens_common import nan_to_none


def double_bits(value: float) -> str:
    """The IEEE 754 bits of a double as 16 hexadecimal digits."""
    return struct.pack(">d", value).hex()


def text_golden() -> dict:
    """Cells, numbers, dates and calendar days as table_reference.py reads them, accepted and
    refused, in the layout COMMANDS.md "Goldens" gives for text.json."""
    numbers = []
    for text in text_cases.TEXT_NUMBERS:
        try:
            value = table.read_number(text)
        except ValueError:
            numbers.append({"text": text, "error": True})
            continue
        if value is None:
            numbers.append({"text": text, "blank": True})
        else:
            numbers.append({"text": text, "value": value, "bits": double_bits(value)})

    dates = []
    for text in text_cases.TEXT_DATES:
        try:
            kind, day = table.read_date(text)
        except ValueError:
            dates.append({"text": text, "error": True})
            continue
        dates.append({"text": text, "kind": kind, "day": day})

    days = [table.days_from_civil(*ymd) for ymd in text_cases.TEXT_CALENDAR_DAYS] + list(text_cases.TEXT_CALENDAR_STRIDE)
    calendar = []
    for day in sorted(days):
        y, m, d = table.civil_from_days(day)
        assert table.days_from_civil(y, m, d) == day
        calendar.append(
            {
                "day": day,
                "year": y,
                "month": m,
                "day_of_month": d,
                "weekday": table.weekday(day),
                "days_in_month": table.days_in_month(y, m),
                "text": table.format_day(day),
            }
        )

    csv_cases = []
    for text, delimiter, changed in text_cases.TEXT_CSV:
        limits = {
            "max_file_bytes": table.MAX_FILE_BYTES,
            "max_rows": table.MAX_ROWS,
            "max_columns": table.MAX_COLUMNS,
            "max_field_length": table.MAX_FIELD_LENGTH,
            "max_cells": table.MAX_CELLS,
            **changed,
        }
        case = {"text": text, "delimiter": delimiter, "limits": limits}
        try:
            read = table.read_csv(text, delimiter, **limits)
        except table.CsvError as e:
            case["error"] = {"kind": e.kind, "row": e.row}
        else:
            case["table"] = {
                "delimiter": read.delimiter,
                "rows": read.rows,
                "skipped_lines": read.skipped_lines,
                "padded_rows": read.padded_rows,
                "trimmed_rows": read.trimmed_rows,
            }
        csv_cases.append(case)

    columns = []
    for text, column in text_cases.TEXT_COLUMNS:
        rows = table.read_csv(text).rows
        case = {"text": text, "column": column}
        try:
            date_column = table.read_date_column(rows, column)
            number_column = table.read_number_column(rows, column)
        except ValueError:
            case["error"] = True
        else:
            case["dates"] = {
                "kinds": date_column.kinds,
                "days": date_column.days,
                "bad_rows": date_column.bad_rows,
                "bad_count": date_column.bad_count,
            }
            case["numbers"] = {
                "bits": [None if value is None else double_bits(value) for value in number_column.values],
                "bad_rows": number_column.bad_rows,
                "bad_count": number_column.bad_count,
            }
        columns.append(case)

    return {
        "limits": {
            "max_file_bytes": table.MAX_FILE_BYTES,
            "max_rows": table.MAX_ROWS,
            "max_columns": table.MAX_COLUMNS,
            "max_field_length": table.MAX_FIELD_LENGTH,
            "max_cells": table.MAX_CELLS,
            "delimiter_lines": table.DELIMITER_LINES,
            "min_year": table.MIN_YEAR,
            "max_year": table.MAX_YEAR,
            "max_reported_rows": table.MAX_REPORTED_ROWS,
        },
        "normalise": [{"text": text, "out": table.normalise(text)} for text in text_cases.TEXT_NORMALISE],
        "numbers": numbers,
        "dates": dates,
        "calendar": calendar,
        "csv": csv_cases,
        "csv_cells": [{"text": text, "out": table.csv_cell(text)} for text in text_cases.TEXT_CSV_CELLS],
        "columns": columns,
    }


def prepare_golden() -> dict:
    """What prepare_reference.py makes of the sources of prepare_cases.py."""

    def refused(call) -> dict:
        try:
            call()
        except prep.PrepareError as error:
            return {"error": error.kind, "source": error.source, "days": error.days, "count": error.count}
        raise AssertionError("the case was to be refused")

    def split(case: dict) -> dict:
        try:
            keys = prep.group_keys(case["keys"], case["groups"]) if "groups" in case else case["keys"]
            names, days, series = prep.split_sum(case["days"], keys, case["values"])
        except prep.PrepareError as error:
            return {**case, "error": error.kind}
        return {**case, "names": names, "sorted_days": days, "series": series}

    def split_list(case: dict) -> dict:
        try:
            names, totals = prep.split_values(case["keys"], case["values"])
        except prep.PrepareError as error:
            return {**case, "error": error.kind}
        return {**case, "names": names, "totals": totals}

    def granularity(case: dict) -> dict:
        try:
            return {**case, "granularity": prep.detect_granularity(case["kinds"], case["days"])}
        except prep.PrepareError as error:
            return {**case, "error": error.kind}

    return {
        "min_periods": prep.MIN_PERIODS,
        "min_gap_days": prep.MIN_GAP_DAYS,
        "max_split_channels": prep.MAX_SPLIT_CHANNELS,
        "max_split_values": prep.MAX_SPLIT_VALUES,
        "tables": {name: {"spec": make(), "table": nan_to_none(prep.prepare(make()))} for name, make in prepare_cases.TABLES.items()},
        "errors": {
            name: {"spec": spec, **refused(lambda spec=spec: prep.prepare(spec))} for name, (_, spec) in prepare_cases.errors().items()
        },
        "splits": [split(case) for case in prepare_cases.splits()],
        "split_lists": [split_list(case) for case in prepare_cases.split_lists()],
        "granularities": [granularity(case) for case in prepare_cases.granularities()],
    }


def prepare_geo_golden() -> dict:
    """What prepare_geo_reference.py makes of the sources of prepare_geo_cases.py."""

    def refusal(error: prep.PrepareError) -> dict:
        return {"error": error.kind, "source": error.source, "days": error.days, "count": error.count, "geos": error.geos}

    def table(spec: dict) -> dict:
        try:
            return {"spec": spec, "table": nan_to_none(prep_geo.prepare_geo(spec))}
        except prep.PrepareError as error:
            return {"spec": spec, **refusal(error)}

    def geo_list(cells: list[str]) -> dict:
        try:
            names, index = prep_geo.read_geos(cells)
        except prep.PrepareError as error:
            return {"cells": cells, "error": error.kind}
        return {"cells": cells, "names": names, "index": index}

    def split(case: dict) -> dict:
        try:
            names, geos, parts = prep_geo.split_geos(case["days"], prep.group_keys(case["keys"], case.get("groups", [])), case["geos"], case["values"])
        except prep.PrepareError as error:
            return {**case, "error": error.kind}
        return {**case, "names": names, "geo_names": geos, "parts": parts}

    return {
        "max_geos": prep_geo.MAX_GEOS,
        "tables": {name: table(make()) for name, make in prepare_geo_cases.GEO_TABLES.items()},
        "errors": {name: table(spec) for name, (_, spec) in prepare_geo_cases.geo_errors().items()},
        "lists": [geo_list(cells) for cells in prepare_geo_cases.geo_lists()],
        "splits": [split(case) for case in prepare_geo_cases.geo_splits()],
    }
