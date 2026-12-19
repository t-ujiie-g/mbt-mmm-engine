"""Reference for the `table` package, the part after the text is read: from several sources of
dated values to one table with a row per period of the model (docs/dev/FORMATS.md "Data
preparation"). The text itself (CSV, numbers, dates) is read by table_reference.py.

A day is its number of days since 1970-01-01 (a Thursday), as `days_from_civil` of
table_reference.py gives it. Sums
run from the first day to the last, so that the MoonBit port adds in the same order.
"""

from __future__ import annotations

import math

from table_reference import MAX_REPORTED_ROWS, MAX_YEAR, MIN_YEAR, civil_from_days, days_from_civil, weekday

DAY, WEEK, MONTH = "day", "week", "month"
ROLES = ("kpi", "spend", "media", "reach", "frequency", "control")
# Fewer periods than this after preparation is an input error (MODEL.md "Input errors").
MIN_PERIODS = 8
# A `split` column with more distinct values than this is refused as a split.
MAX_SPLIT_CHANNELS = 50
# A `split` column with more distinct values than this cannot be listed for grouping.
MAX_SPLIT_VALUES = 1000
# The periods of a year in a model of days (FORMATS.md "Data preparation").
DAYS_PER_YEAR = 365.25
PERIODS_PER_YEAR = {DAY: DAYS_PER_YEAR, WEEK: DAYS_PER_YEAR / 7.0, MONTH: 12.0}
# The kind of a channel that asks for the volume of search queries among the controls.
SEARCH = "search"
NO_SEARCH_VOLUME = "no_search_volume"
REPORTED_OUTCOME = "reported_outcome"
# The kinds of a channel that harvest demand already there (MODEL.md "Reliability labels").
DEMAND_KINDS = ("brand_search", "retargeting")
DEMAND_HARVESTING = "demand_harvesting"
REPORTED_KPI = "reported_kpi"
# The days a source or a period entered on a screen may hold: those of the years a date may have.
FIRST_DAY = days_from_civil(MIN_YEAR, 1, 1)
LAST_DAY = days_from_civil(MAX_YEAR, 12, 31)

KINDS = (
    "mixed_dates",
    "duplicate_date",
    "bad_interval",
    "blank_split_value",
    "too_many_split_values",
    "no_kpi",
    "unknown_source",
    "bad_channel",
    "missing_kpi",
    "missing_control",
    "negative",
    "reach_without_frequency",
    "reach_finer_than_period",
    "reach_off_period",
    "too_few_periods",
    "spend_all_zero",
    "bad_source",
    "too_large",
    "not_daily",
)


class PrepareError(ValueError):
    """An input the table cannot be made from: `kind` is one of KINDS, `source` the name of the
    source, channel or interval it concerns, `days` the first MAX_REPORTED_ROWS of the days to
    show with it and `count` the number of all of them."""

    def __init__(self, kind: str, source: str = "", days: list[int] | None = None):
        assert kind in KINDS
        super().__init__(f"{kind}: {source}" if source else kind)
        days = [] if days is None else days
        self.kind = kind
        self.source = source
        self.days = days[:MAX_REPORTED_ROWS]
        self.count = len(days)


# --- The calendar ----------------------------------------------------------------------------------


def week_start(day: int) -> int:
    """The Monday on or before the day."""
    return day - weekday(day)


def month_start(day: int) -> int:
    """The first day of the day's month."""
    y, m, _ = civil_from_days(day)
    return days_from_civil(y, m, 1)


def next_month(first: int) -> int:
    """The first day of the month after the one that starts on `first`."""
    y, m, _ = civil_from_days(first)
    return days_from_civil(y + 1, 1, 1) if m == 12 else days_from_civil(y, m + 1, 1)


def period_start(day: int, period: str) -> int:
    """The first day of the period of the given granularity that holds the day."""
    if period == DAY:
        return day
    if period == WEEK:
        return week_start(day)
    return month_start(day)


def period_end(start: int, granularity: str) -> int:
    """The day after the last day of the period that starts on `start`."""
    if granularity == DAY:
        return start + 1
    if granularity == WEEK:
        return start + 7
    return next_month(start)


# --- From rows to sources --------------------------------------------------------------------------


def detect_granularity(kinds: list[str], days: list[int]) -> str:
    """What the rows of a date column are: `kinds` and `days` are what `read_date` gave for each
    row. Months when every row is a month; weeks when the dates are at least two and every step
    between them is a multiple of 7 days; days otherwise. A column that mixes months and days is
    refused. The user can override the answer (a single row cannot tell a week from a day)."""
    months = sum(1 for kind in kinds if kind == MONTH)
    if months == len(kinds) and months > 0:
        return MONTH
    if months > 0:
        raise PrepareError("mixed_dates")
    distinct = sorted(set(days))
    if len(distinct) < 2:
        return DAY
    for before, after in zip(distinct, distinct[1:]):
        if (after - before) % 7 != 0:
            return DAY
    return WEEK


def split_values(keys: list[str], values: list[float | None]) -> tuple[list[str], list[float]]:
    """The distinct values of a `split` column, in the order they first appear, each with the sum of
    one numeric column over its rows (a blank adds nothing), summed in the order of the file: what a
    screen lists to group them. A blank value is refused (`blank_split_value`), and so are more
    than MAX_SPLIT_VALUES values (`too_many_split_values`); lists of different lengths are an
    error of the caller (`bad_source`)."""
    if len(keys) != len(values):
        raise PrepareError("bad_source")
    names: list[str] = []
    index: dict[str, int] = {}
    totals: list[float] = []
    for key, value in zip(keys, values):
        if key == "":
            raise PrepareError("blank_split_value")
        if key not in index:
            if len(names) == MAX_SPLIT_VALUES:
                raise PrepareError("too_many_split_values")
            index[key] = len(names)
            names.append(key)
            totals.append(0.0)
        if value is not None:
            totals[index[key]] += value
    return names, totals


def group_keys(keys: list[str], groups: list[tuple[str, str]]) -> list[str]:
    """The cells of a `split` column with each value that `groups` names replaced by its channel:
    `groups` pairs a value with the name of the channel it is put in, so that several campaigns
    make one channel. A value `groups` does not name stays as it is; when a value is named twice,
    the first pair counts. A blank channel name is refused (`blank_split_value`). `split_sum` of
    the result sums the rows of a channel's values together."""
    target: dict[str, str] = {}
    for value, channel in groups:
        if channel == "":
            raise PrepareError("blank_split_value")
        if value not in target:
            target[value] = channel
    return [target.get(key, key) for key in keys]


def split_sum(days: list[int], keys: list[str], values: list[float | None]) -> tuple[list[str], list[int], list[list[float]]]:
    """Turns the long rows of a `split` column into one series per value of the column: `keys`
    are its cells and `values` the cells of one numeric column. Rows of the same day and value are
    summed in the order of the file; a blank is zero activity; a day on which a value has no row
    is 0. Returns the values in the order they first appear, the days in ascending order and one
    series per value. The three lists have one entry per row; lists of different lengths are an
    error of the caller (`bad_source`)."""
    if not len(days) == len(keys) == len(values):
        raise PrepareError("bad_source")
    names: list[str] = []
    for key in keys:
        if key == "":
            raise PrepareError("blank_split_value")
        if key not in names:
            if len(names) == MAX_SPLIT_CHANNELS:
                raise PrepareError("too_many_split_values")
            names.append(key)
    distinct = sorted(set(days))
    row_of = {day: i for i, day in enumerate(distinct)}
    series = [[0.0] * len(distinct) for _ in names]
    for day, key, value in zip(days, keys, values):
        if value is not None:
            series[names.index(key)][row_of[day]] += value
    return names, distinct, series


def interval_days(name: str, ranges: list[tuple[int, int]]) -> list[tuple[int, int]]:
    """The ranges of a period entered on a screen (first and last day, both included), in
    ascending order with overlapping and touching ranges merged. A range that ends before it
    starts, or that reaches outside FIRST_DAY to LAST_DAY, is refused."""
    for first, last in ranges:
        if last < first or first < FIRST_DAY or last > LAST_DAY:
            raise PrepareError("bad_interval", name, [first, last])
    merged: list[tuple[int, int]] = []
    for first, last in sorted(ranges):
        if merged and first <= merged[-1][1] + 1:
            merged[-1] = (merged[-1][0], max(merged[-1][1], last))
        else:
            merged.append((first, last))
    return merged


# --- From sources to days --------------------------------------------------------------------------


def _sorted_rows(source: dict) -> tuple[list[int], list[float | None]]:
    order = sorted(range(len(source["days"])), key=lambda i: source["days"][i])
    return [source["days"][i] for i in order], [source["values"][i] for i in order]


def check_shape(source: dict) -> None:
    """Refuses a source whose lists cannot be read as rows: no row, `days` and `values` of
    different lengths, or a day outside FIRST_DAY to LAST_DAY (`bad_source`), and a value that is
    not finite (`too_large`: a `split` summed past the largest double). A source made from the
    columns of a file meets none of these; one rebuilt from a stored project may."""
    days, values = source["days"], source["values"]
    if not days or len(days) != len(values):
        raise PrepareError("bad_source", source["name"])
    outside = [day for day in days if day < FIRST_DAY or day > LAST_DAY]
    if outside:
        raise PrepareError("bad_source", source["name"], outside)
    infinite = [day for day, value in zip(days, values) if value is not None and not math.isfinite(value)]
    if infinite:
        raise PrepareError("too_large", source["name"], infinite)


def check_source(source: dict) -> None:
    """Refuses a source the table cannot use: the shape `check_shape` checks, two rows of one
    period (or periods that overlap),
    a negative `spend`, `media`, `reach` or `frequency`, and for `kpi` and `control` a blank cell
    or a date missing inside the source. The error names the days: the first day of each blank
    row and of each gap. Sales and controls are never guessed; a blank or a missing date in the
    other roles is zero activity."""
    check_shape(source)
    days, values = _sorted_rows(source)
    role, granularity = source["role"], source["granularity"]
    overlapping = [after for before, after in zip(days, days[1:]) if after < period_end(before, granularity)]
    if overlapping:
        raise PrepareError("duplicate_date", source["name"], overlapping)
    if role in ("spend", "media", "reach", "frequency"):
        negative = [day for day, value in zip(days, values) if value is not None and value < 0.0]
        if negative:
            raise PrepareError("negative", source["name"], negative)
        return
    missing = [day for day, value in zip(days, values) if value is None]
    missing += [period_end(before, granularity) for before, after in zip(days, days[1:]) if after > period_end(before, granularity)]
    if missing:
        raise PrepareError("missing_kpi" if role == "kpi" else "missing_control", source["name"], sorted(missing))


def _aligned(source: dict, period: str) -> bool:
    """Whether every row of the source is one period of the model already."""
    if source["granularity"] != period:
        return False
    return all(day == period_start(day, period) for day in source["days"])


def daily(source: dict, mean: bool = False) -> tuple[int, list[float]]:
    """Puts a checked source on days: its first day and one value per day up to the last day of
    its last row. A weekly value is spread evenly over its 7 days and a monthly value over the
    days of its month; with `mean` (a control that is averaged) every day gets the value itself.
    A blank cell and a date missing inside the source are 0."""
    days, values = _sorted_rows(source)
    granularity = source["granularity"]
    first = days[0]
    out = [0.0] * (period_end(days[-1], granularity) - first)
    for start, value in zip(days, values):
        if value is None:
            continue
        end = period_end(start, granularity)
        share = value if mean or granularity == DAY else value / (end - start)
        for day in range(start, end):
            out[day - first] = share
    return first, out


def model_period(granularities: list[str]) -> str:
    """The period of the model: the coarsest among the sources, never finer than a week."""
    return MONTH if MONTH in granularities else WEEK


def period_starts(first: int, end: int, period: str) -> list[int]:
    """The first days of the periods that lie wholly within the days `first` to `end - 1`."""
    start = period_start(first, period)
    if start < first:
        start = period_end(start, period)
    starts = []
    while period_end(start, period) <= end:
        starts.append(start)
        start = period_end(start, period)
    return starts


def to_periods(source: dict, starts: list[int], period: str, mean: bool = False) -> list[float]:
    """The value of a checked source in each period: the sum of its days, or their mean. A source
    whose rows are the model's periods already gives its values untouched. Days the source does
    not cover count 0 (one of several sources joined for a channel covers part of the periods)."""
    if _aligned(source, period):
        days, values = _sorted_rows(source)
        value_of = {day: value for day, value in zip(days, values) if value is not None}
        return [value_of.get(start, 0.0) for start in starts]
    first, per_day = daily(source, mean)
    out = []
    for start in starts:
        end = period_end(start, period)
        total = 0.0
        for day in range(max(start, first), min(end, first + len(per_day))):
            total += per_day[day - first]
        out.append(total / (end - start) if mean else total)
    return out


def interval_variable(ranges: list[tuple[int, int]], starts: list[int], period: str) -> list[float]:
    """A period entered on a screen as a control: the share of each period's days it covers."""
    out = []
    for start in starts:
        end = period_end(start, period)
        inside = 0
        for first, last in ranges:
            inside += max(0, min(last + 1, end) - max(first, start))
        out.append(inside / (end - start))
    return out


# --- The table -------------------------------------------------------------------------------------


def _finite(name: str, starts: list[int], values: list[float]) -> list[float]:
    """The values of a source in the periods, refused (`too_large`) where a sum passed the
    largest double."""
    infinite = [start for start, value in zip(starts, values) if not math.isfinite(value)]
    if infinite:
        raise PrepareError("too_large", name, infinite)
    return values


def _coverage(source: dict) -> tuple[int, int]:
    days = source["days"]
    return min(days), period_end(max(days), source["granularity"])


def _joined_coverage(sources: list[dict]) -> tuple[int, int]:
    """The days several sources joined for one channel cover together: from the first day of any
    of them to the last; a gap between them is zero activity."""
    return min(_coverage(s)[0] for s in sources), max(_coverage(s)[1] for s in sources)


def overlap_days(sources: list[dict]) -> int:
    """The number of days that two or more of the sources joined for one channel and role cover."""
    count: dict[int, int] = {}
    for source in sources:
        first, end = _coverage(source)
        for day in range(first, end):
            count[day] = count.get(day, 0) + 1
    return sum(1 for n in count.values() if n > 1)


def _joined(name: str, sources: list[dict], starts: list[int], period: str) -> list[float]:
    """The sum of several sources of one channel and role in each period, in their order; a
    period's sum past the largest double is refused (`too_large`) with the channel's name."""
    total = [0.0] * len(starts)
    for source in sources:
        values = _finite(source["name"], starts, to_periods(source, starts, period))
        total = [a + b for a, b in zip(total, values)]
    return _finite(name, starts, total)


def _reach(reach: dict, frequency: dict, starts: list[int], period: str) -> tuple[list[float], list[float]]:
    """The reach and frequency of a channel in each period. They are not summed: both sources
    have the model's period already, or it is an input error."""
    for source in (reach, frequency):
        if source["granularity"] != period:
            raise PrepareError("reach_finer_than_period", source["name"])
        if not _aligned(source, period):
            raise PrepareError("reach_off_period", source["name"], [d for d in source["days"] if d != period_start(d, period)])
    people = to_periods(reach, starts, period)
    times = to_periods(frequency, starts, period)
    unpaired = [start for start, r, f in zip(starts, people, times) if (r > 0.0) != (f > 0.0)]
    if unpaired:
        raise PrepareError("reach_without_frequency", reach["name"], unpaired)
    return people, times


def prepare(spec: dict) -> dict:
    """From the sources of a project to the model's table (FORMATS.md "Data preparation").

    `spec` holds `sources` (each a `name`, a `role`, a `granularity`, the `days` its rows start on
    and their `values`, `None` for a blank cell), `channels` (each a `name`, the lists of its
    `spend` and `media` sources, summed when there are several, the names of its `reach` and
    `frequency` sources or `None`, its `kind` and whether its
    variable is an `outcome` it reports), `controls` (each the name of its `source`, whether it is
    averaged (`mean`) and whether it is the volume of search queries (`search_volume`)),
    `intervals` (each a `name` and its `ranges` of days), whether the KPI is a count the
    channels report (`kpi_outcome`) and whether the model is one of days (`daily`, for the
    evaluation of an event: every source must be daily).
    """
    sources = {source["name"]: source for source in spec["sources"]}

    def find(name: str) -> dict:
        if name not in sources:
            raise PrepareError("unknown_source", name)
        return sources[name]

    kpis = [source for source in spec["sources"] if source["role"] == "kpi"]
    if len(kpis) != 1:
        raise PrepareError("no_kpi")
    kpi = kpis[0]
    used = [kpi]
    # The coverage that bounds the kept periods: each source on its own, but the sources joined
    # for one channel and role together.
    covered = [[kpi]]
    for channel in spec["channels"]:
        has_reach = channel["reach"] is not None
        if has_reach != (channel["frequency"] is not None) or (has_reach and channel["media"]):
            raise PrepareError("bad_channel", channel["name"])
        if not has_reach and not channel["media"] and not channel["spend"]:
            raise PrepareError("bad_channel", channel["name"])
        for role in ("spend", "media", "reach", "frequency"):
            names = channel[role] if role in ("spend", "media") else [] if channel[role] is None else [channel[role]]
            if len(set(names)) != len(names):
                raise PrepareError("bad_channel", channel["name"])
            joined = []
            for name in names:
                if find(name)["role"] != role:
                    raise PrepareError("bad_channel", channel["name"])
                joined.append(find(name))
            used.extend(joined)
            if joined:
                covered.append(joined)
    for control in spec["controls"]:
        if find(control["source"])["role"] != "control":
            raise PrepareError("bad_source", control["source"])
        used.append(find(control["source"]))
        covered.append([find(control["source"])])
    for source in used:
        check_source(source)

    if spec.get("daily", False):
        for source in used:
            if source["granularity"] != DAY:
                raise PrepareError("not_daily", source["name"])
        period = DAY
    else:
        period = model_period([source["granularity"] for source in used])
    first = max(_joined_coverage(sources)[0] for sources in covered)
    end = min(_joined_coverage(sources)[1] for sources in covered)
    starts = period_starts(first, end, period) if first < end else []
    if len(starts) < MIN_PERIODS:
        raise PrepareError("too_few_periods")
    last = period_end(starts[-1], period)
    kpi_values = _finite(kpi["name"], starts, to_periods(kpi, starts, period))

    channels = []
    left_out = []
    for channel in spec["channels"]:
        zeros = [0.0] * len(starts)
        spend = _joined(channel["name"], [find(name) for name in channel["spend"]], starts, period)
        frequency = None
        if channel["reach"] is not None:
            media, frequency = _reach(find(channel["reach"]), find(channel["frequency"]), starts, period)
            variable = "reach_frequency"
        else:
            media = _joined(channel["name"], [find(name) for name in channel["media"]], starts, period) if channel["media"] else spend
            variable = "media"
        if all(value == 0.0 for value in media):
            left_out.append(channel["name"])
            continue
        if channel["spend"] and all(value == 0.0 for value in spend):
            raise PrepareError("spend_all_zero", channel["name"])
        flags = []
        if channel["outcome"]:
            flags.append(REPORTED_OUTCOME)
        if channel["kind"] == SEARCH and not any(control["search_volume"] for control in spec["controls"]):
            flags.append(NO_SEARCH_VOLUME)
        if channel["kind"] in DEMAND_KINDS:
            flags.append(DEMAND_HARVESTING)
        if spec["kpi_outcome"]:
            flags.append(REPORTED_KPI)
        paid = len(channel["spend"]) > 0
        channels.append(
            {
                "name": channel["name"],
                "variable": variable,
                "effect": "roi" if paid else "share",
                "spend": spend,
                "media": media,
                "frequency": frequency,
                "flags": flags,
                "delivery_without_spend": [s for s, x, c in zip(starts, media, spend) if paid and x > 0.0 and c == 0.0],
                "spend_without_delivery": [s for s, x, c in zip(starts, media, spend) if paid and c > 0.0 and x == 0.0],
            }
        )

    controls = [
        {"name": control["source"], "values": _finite(control["source"], starts, to_periods(find(control["source"]), starts, period, control["mean"]))}
        for control in spec["controls"]
    ]
    for interval in spec["intervals"]:
        ranges = interval_days(interval["name"], [tuple(r) for r in interval["ranges"]])
        controls.append({"name": interval["name"], "values": interval_variable(ranges, starts, period)})

    return {
        "period": period,
        "periods_per_year": PERIODS_PER_YEAR[period],
        "starts": starts,
        "kpi": kpi_values,
        "channels": channels,
        "controls": controls,
        "left_out": left_out,
        "dropped_days": {
            source["name"]: sum(1 for day in range(*_coverage(source)) if day < starts[0] or day >= last) for source in used
        },
        "spread": list(dict.fromkeys(source["name"] for source in used if not _aligned(source, period) and source["granularity"] != DAY)),
        "overlap_days": [
            {"channel": channel["name"], "role": role, "days": days}
            for channel in spec["channels"]
            for role in ("spend", "media")
            if (days := overlap_days([find(name) for name in channel[role]])) > 0
        ],
    }
