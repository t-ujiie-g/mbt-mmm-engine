"""Reference for the `table` package after the text is read: from dated sources to one table with
a row per period of the model (docs/dev/FORMATS.md "Data preparation"). Days count from 1970-01-01
as `days_from_civil` of table_reference.py; sums run from the first day, as in the MoonBit port."""

from __future__ import annotations

import math

from table_reference import MAX_REPORTED_ROWS, MAX_YEAR, MIN_YEAR, civil_from_days, days_from_civil, weekday

DAY, WEEK, MONTH = "day", "week", "month"
# Fewer periods than this after preparation is an input error (MODEL.md "Input errors").
MIN_PERIODS = 8
# From this many days in a row without a KPI, its periods have no record; fewer are `missing_kpi`.
MIN_GAP_DAYS = 14
# The refusal of a blank or a missing date, by the role of a source that may have neither.
MISSING = {"kpi": "missing_kpi", "control": "missing_control", "mediator": "missing_mediator"}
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
    "missing_mediator",
    "constant_mediator",
    "bad_mediator",
)
# The refusals of a project with a geo column (FORMATS.md "Geography"), besides KINDS.
GEO_KINDS = (
    "blank_geo",
    "too_many_geos",
    "kpi_without_geo",
    "unknown_geo",
    "mixed_geo_channel",
    "bad_population",
    "missing_population",
    "geo_periods_differ",
)


class PrepareError(ValueError):
    """An input the table cannot be made from: `kind` is one of KINDS or GEO_KINDS, `source` the name
    of the source, channel or interval it concerns, `days` and `geos` the first MAX_REPORTED_ROWS
    of the days and geos to show with it and `count` the number of all the days."""

    def __init__(self, kind: str, source: str = "", days: list[int] | None = None, geos: list[str] | None = None):
        assert kind in KINDS + GEO_KINDS
        super().__init__(f"{kind}: {source}" if source else kind)
        days = [] if days is None else days
        self.kind = kind
        self.source = source
        self.days = days[:MAX_REPORTED_ROWS]
        self.count = len(days)
        self.geos = [] if geos is None else geos[:MAX_REPORTED_ROWS]


def in_geo(geo: str | None, call):
    """What `call` gives, its refusal naming the geo (None for the country)."""
    try:
        return call()
    except PrepareError as error:
        if geo is None:
            raise
        named = PrepareError(error.kind, error.source, error.days, error.geos or [geo])
        named.count = error.count
        raise named from None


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
    """The granularity of a date column from what `read_date` gave for each row (`kinds`, `days`),
    by the rule of FORMATS.md "Data preparation"; a column that mixes months and days is refused."""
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
    """The distinct values of a `split` column in the order they first appear, each with the sum of
    one numeric column over its rows, for grouping (FORMATS.md "Column roles", "Grouping"). Refuses
    as that section says; lists of different lengths are `bad_source`."""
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
    """The cells of a `split` column with each value that `groups` (pairs of a value and a channel)
    names replaced by its channel, by the rules of FORMATS.md "Column roles", "Grouping"."""
    target: dict[str, str] = {}
    for value, channel in groups:
        if channel == "":
            raise PrepareError("blank_split_value")
        if value not in target:
            target[value] = channel
    return [target.get(key, key) for key in keys]


def split_sum(days: list[int], keys: list[str], values: list[float | None]) -> tuple[list[str], list[int], list[list[float]]]:
    """One series per value of a `split` column (`keys`) of one numeric column (`values`): the values
    in the order they first appear, the days ascending, rows of a day and value summed in file
    order, a blank or a day without a row 0. Lists of different lengths are `bad_source`."""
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
    """Refuses a source whose lists cannot be read as rows (`bad_source`) or that holds a value that
    is not finite (`too_large`), as FORMATS.md "Data preparation" lists them."""
    days, values = source["days"], source["values"]
    if not days or len(days) != len(values):
        raise PrepareError("bad_source", source["name"])
    outside = [day for day in days if day < FIRST_DAY or day > LAST_DAY]
    if outside:
        raise PrepareError("bad_source", source["name"], outside)
    infinite = [day for day, value in zip(days, values) if value is not None and not math.isfinite(value)]
    if infinite:
        raise PrepareError("too_large", source["name"], infinite)


def missing_runs(source: dict) -> list[list[tuple[int, int]]]:
    """The days inside a source without a value, in ascending order: each blank row and each range of
    missing dates as its first day and the day after its last, those that touch in one run."""
    days, values = _sorted_rows(source)
    ends = [period_end(day, source["granularity"]) for day in days]
    spans = [(day, end) for day, end, value in zip(days, ends, values) if value is None]
    spans += [(end, after) for end, after in zip(ends, days[1:]) if after > end]
    runs: list[list[tuple[int, int]]] = []
    for span in sorted(spans):
        if runs and runs[-1][-1][1] == span[0]:
            runs[-1].append(span)
        else:
            runs.append([span])
    return runs


def kpi_gaps(kpis: list[dict]) -> list[tuple[int, int]]:
    """The first and last day of each gap in the record of the KPI, given as a source per geo: the
    days that every one of them lacks, MIN_GAP_DAYS or more in a row."""
    common = None
    for kpi in kpis:
        runs = [(run[0][0], run[-1][1]) for run in missing_runs(kpi)]
        if common is not None:
            runs = [(max(a, c), min(b, d)) for a, b in common for c, d in runs if max(a, c) < min(b, d)]
        common = runs
    return [(first, end - 1) for first, end in common if end - first >= MIN_GAP_DAYS]


def recorded_periods(gaps: list[tuple[int, int]], starts: list[int], period: str) -> tuple[list[tuple[int, int]], list[bool]]:
    """`gaps` cut to the kept periods, and whether each of these has a record: none of its days is
    in a gap."""
    cut = [(max(first, starts[0]), min(last, period_end(starts[-1], period) - 1)) for first, last in gaps if starts]
    cut = [(first, last) for first, last in cut if first <= last]
    recorded = [not any(first < period_end(start, period) and start <= last for first, last in cut) for start in starts]
    if sum(recorded) < MIN_PERIODS:
        raise PrepareError("too_few_periods")
    return cut, recorded


def _after_gaps(day: int, gaps: list[tuple[int, int]]) -> int:
    """The first day from `day` on in none of `gaps`, which ascend."""
    for first, last in gaps:
        if first <= day <= last:
            day = last + 1
    return day


def check_source(source: dict, gaps: list[tuple[int, int]] = ()) -> None:
    """Refuses a source the table cannot use (FORMATS.md "Data preparation", 7), naming the first
    day outside `gaps` (of the KPI) of each blank row and of each range of missing dates."""
    check_shape(source)
    days, values = _sorted_rows(source)
    role, granularity = source["role"], source["granularity"]
    overlapping = [after for before, after in zip(days, days[1:]) if after < period_end(before, granularity)]
    if overlapping:
        raise PrepareError("duplicate_date", source["name"], overlapping)
    if role not in ("kpi", "control"):
        negative = [day for day, value in zip(days, values) if value is not None and value < 0.0]
        if negative:
            raise PrepareError("negative", source["name"], negative)
    if role not in MISSING:
        return
    known = gaps if role == "kpi" else ()
    missing = [day for run in missing_runs(source) for first, end in run if (day := _after_gaps(first, known)) < end]
    if missing:
        raise PrepareError(MISSING[role], source["name"], missing)


def _aligned(source: dict, period: str) -> bool:
    """Whether every row of the source is one period of the model already."""
    if source["granularity"] != period:
        return False
    return all(day == period_start(day, period) for day in source["days"])


def daily(source: dict, mean: bool = False) -> tuple[int, list[float]]:
    """A checked source on days (FORMATS.md "Data preparation", 4 and 5): its first day and one value
    per day to the end of its last row; with `mean` each day gets its row's value. A blank cell and
    a missing date are 0."""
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


def finite(name: str, starts: list[int], values: list[float]) -> list[float]:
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
        values = finite(source["name"], starts, to_periods(source, starts, period))
        total = [a + b for a, b in zip(total, values)]
    return finite(name, starts, total)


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


def sources_by_name(spec: dict) -> dict[str, dict]:
    return {source["name"]: source for source in spec["sources"]}


def used_sources(spec: dict) -> tuple[dict, list[dict], list[list[dict]]]:
    """The KPI, the sources the channels, controls and mediators name (the KPI first), and the groups that
    bound the kept periods: each source on its own, but those joined for one channel and role
    together. Refuses what does not make a project."""
    sources = sources_by_name(spec)

    def find(name: str) -> dict:
        if name not in sources:
            raise PrepareError("unknown_source", name)
        return sources[name]

    kpis = [source for source in spec["sources"] if source["role"] == "kpi"]
    if len(kpis) != 1:
        raise PrepareError("no_kpi")
    kpi = kpis[0]
    used = [kpi]
    covered = [[kpi]]
    channels: set[str] = set()
    for channel in spec["channels"]:
        if channel["name"] in channels:
            raise PrepareError("bad_channel", channel["name"])
        channels.add(channel["name"])
        has_reach = channel["reach"] is not None
        if has_reach != (channel["frequency"] is not None) or (has_reach and channel["media"]):
            raise PrepareError("bad_channel", channel["name"])
        if not has_reach and not channel["media"] and not channel["spend"]:
            raise PrepareError("bad_channel", channel["name"])
        for role in ("spend", "media", "reach", "frequency"):
            names = names_of(channel, role)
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
    seen = set()
    for mediator in mediators_of(spec):
        name = mediator["source"]
        if find(name)["role"] != "mediator" or name in seen or not channels.issuperset(mediator["moved_by"] or []):
            raise PrepareError("bad_mediator", name)
        seen.add(name)
        used.append(find(name))
        covered.append([find(name)])
    return kpi, used, covered


def mediators_of(spec: dict) -> list[dict]:
    """The mediators of a project (FORMATS.md "Mediators"): each its `source` and the names of the
    channels that move it, `moved_by`, None when the user has not chosen."""
    return spec.get("mediators", [])


def names_of(channel: dict, role: str) -> list[str]:
    """The names of a channel's sources of one role."""
    if role in ("spend", "media"):
        return channel[role]
    return [] if channel[role] is None else [channel[role]]


def period_of(spec: dict, used: list[dict]) -> str:
    """The period of the model (FORMATS.md "Data preparation", 2)."""
    if not spec.get("daily", False):
        return model_period([source["granularity"] for source in used])
    for source in used:
        if source["granularity"] != DAY:
            raise PrepareError("not_daily", source["name"])
    return DAY


def covered_starts(covered: list[list[dict]], period: str) -> list[int]:
    """The first days of the periods every group of sources covers."""
    first = max(_joined_coverage(sources)[0] for sources in covered)
    end = min(_joined_coverage(sources)[1] for sources in covered)
    return period_starts(first, end, period) if first < end else []


def channel_series(spec: dict, channel: dict, starts: list[int], period: str) -> tuple[list[float], list[float], list[float] | None]:
    """The spend, variable and frequency of a channel in each period."""
    sources = sources_by_name(spec)
    spend = _joined(channel["name"], [sources[name] for name in channel["spend"]], starts, period)
    return spend, *_variable_series(spec, channel, starts, period)


def _variable_series(spec: dict, channel: dict, starts: list[int], period: str) -> tuple[list[float], list[float] | None]:
    """The variable and frequency of a channel in each period."""
    sources = sources_by_name(spec)
    if channel["reach"] is not None:
        return _reach(sources[channel["reach"]], sources[channel["frequency"]], starts, period)
    return _joined(channel["name"], [sources[name] for name in channel["media"] or channel["spend"]], starts, period), None


def add_history(spec: dict, kept: list[tuple], mediators: list[tuple], starts: list[int], period: str) -> dict[str, int]:
    """Gives each channel and mediator of the table its values in the periods before the kept ones that
    their sources cover (FORMATS.md "Data preparation", 11), and returns the first day used of each source.
    Each of the lists has one as `spec` and as the table say it and its rows: geo, project."""
    sources = sources_by_name(spec)
    used: dict[str, int] = {}
    before = []
    of_channels = [[c["media"] or c["spend"]] if c["reach"] is None else [[c["reach"]], [c["frequency"]]] for c, _, _ in kept]
    for groups in of_channels + [[[mediator["source"]]] for mediator, _, _ in mediators]:
        first = max(_joined_coverage([sources[name] for name in names])[0] for names in groups)
        past = period_starts(first, starts[0], period)
        for name in [name for names in groups for name in names if past]:
            used[name] = min(used.get(name, starts[0]), past[0])
        before.append(past)
    longest = max((len(past) for past in before), default=0)
    for (channel, made, rows), past in zip(kept, before):
        zeros = [0.0] * (longest - len(past))
        series = [in_geo(geo, lambda one=one: _variable_series(one, channel, past, period)) for geo, one in rows]
        made["media_history"] = [value for media, _ in series for value in zeros + media]
        made["frequency_history"] = None if channel["reach"] is None else [value for _, frequency in series for value in zeros + frequency]
    for (mediator, made, rows), past in zip(mediators, before[len(kept) :]):
        zeros = [0.0] * (longest - len(past))
        made["history"] = [value for geo, one in rows for value in zeros + in_geo(geo, lambda: mediator_series(one, mediator, past, period))]
    return used


def mediator_series(spec: dict, mediator: dict, starts: list[int], period: str) -> list[float]:
    source = sources_by_name(spec)[mediator["source"]]
    return finite(source["name"], starts, to_periods(source, starts, period))


def describe_mediator(spec: dict, mediator: dict, rows: list[list[float]], kept: list[tuple]) -> dict:
    """A mediator of the table from its series, one per geo or one of the country (FORMATS.md
    "Mediators"): the channels that move it are those chosen, or all but DEMAND_KINDS, less those left out."""
    if all(value == row[0] for row in rows for value in row):
        raise PrepareError("constant_mediator", mediator["source"])
    chosen = mediator["moved_by"]
    if chosen is None:
        chosen = [channel["name"] for channel in spec["channels"] if channel["kind"] not in DEMAND_KINDS]
    moved_by = [channel["name"] for channel, _, _ in kept if channel["name"] in chosen]
    return {"name": mediator["source"], "values": [value for row in rows for value in row], "moved_by": moved_by}


def describe(spec: dict, channel: dict, starts: list[int], spend: list[float], media: list[float], frequency: list[float] | None) -> dict | None:
    """A channel of the table from its series, with its flags and reports, or None when its
    variable is 0 throughout and it is left out."""
    if all(value == 0.0 for value in media):
        return None
    paid = len(channel["spend"]) > 0
    if paid and all(value == 0.0 for value in spend):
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
    return {
        "name": channel["name"],
        "variable": "media" if channel["reach"] is None else "reach_frequency",
        "effect": "roi" if paid else "share",
        "spend": spend,
        "media": media,
        "frequency": frequency,
        "flags": flags,
        "delivery_without_spend": [s for s, x, c in zip(starts, media, spend) if paid and x > 0.0 and c == 0.0],
        "spend_without_delivery": [s for s, x, c in zip(starts, media, spend) if paid and c > 0.0 and x == 0.0],
    }


def control_series(spec: dict, control: dict, starts: list[int], period: str) -> list[float]:
    source = sources_by_name(spec)[control["source"]]
    return finite(source["name"], starts, to_periods(source, starts, period, control["mean"]))


def interval_controls(spec: dict, starts: list[int], period: str) -> list[dict]:
    """The periods entered on a screen, as controls."""
    controls = []
    for interval in spec["intervals"]:
        ranges = interval_days(interval["name"], [tuple(r) for r in interval["ranges"]])
        controls.append({"name": interval["name"], "values": interval_variable(ranges, starts, period)})
    return controls


def reports(spec: dict, used: list[dict], starts: list[int], period: str, history: dict[str, int]) -> dict:
    """What is reported of the sources: the days dropped (those from the first day of `history`, by
    source, are not), the sources spread over days and the days two or more joined sources cover."""
    sources = sources_by_name(spec)
    last = period_end(starts[-1], period)
    return {
        "dropped_days": {
            source["name"]: sum(1 for day in range(*_coverage(source)) if day < history.get(source["name"], starts[0]) or day >= last) for source in used
        },
        "spread": list(dict.fromkeys(source["name"] for source in used if not _aligned(source, period) and source["granularity"] != DAY)),
        "overlap_days": [
            {"channel": channel["name"], "role": role, "days": days}
            for channel in spec["channels"]
            for role in ("spend", "media")
            if (days := overlap_days([sources[name] for name in channel[role]])) > 0
        ],
    }


def prepare(spec: dict) -> dict:
    """From the sources of a project to the model's table (FORMATS.md "Data preparation"); `spec`
    has the fields of the packed sources of `mmm_prepare` (FORMATS.md "Engine exports"), a blank
    cell `None` and each interval's `ranges` of days."""
    kpi, used, covered = used_sources(spec)
    check_shape(kpi)
    gaps = kpi_gaps([kpi])
    for source in used:
        check_source(source, gaps)
    period = period_of(spec, used)
    starts = covered_starts(covered, period)
    gaps, recorded = recorded_periods(gaps, starts, period)
    kpi_values = finite(kpi["name"], starts, to_periods(kpi, starts, period))
    kpi_values = [value if known else math.nan for value, known in zip(kpi_values, recorded)]
    described = [describe(spec, channel, starts, *channel_series(spec, channel, starts, period)) for channel in spec["channels"]]
    kept = [(channel, made, [(None, spec)]) for channel, made in zip(spec["channels"], described) if made is not None]
    mediators = [(m, describe_mediator(spec, m, [mediator_series(spec, m, starts, period)], kept), [(None, spec)]) for m in mediators_of(spec)]
    history = add_history(spec, kept, mediators, starts, period)
    controls = [{"name": control["source"], "values": control_series(spec, control, starts, period)} for control in spec["controls"]]
    return {
        "period": period,
        "periods_per_year": PERIODS_PER_YEAR[period],
        "starts": starts,
        "kpi": kpi_values,
        "recorded": recorded,
        "gaps": gaps,
        "channels": [made for _, made, _ in kept],
        "controls": controls + interval_controls(spec, starts, period),
        "mediators": [made for _, made, _ in mediators],
        "left_out": [channel["name"] for channel, made in zip(spec["channels"], described) if made is None],
        **reports(spec, used, starts, period, history),
    }
