"""Reference for the `table` package on a project with a geo column (docs/dev/FORMATS.md
"Geography"): the geos and the populations read, the rows joined and split by geo, and the table
of a geo model or of the country."""

from __future__ import annotations

import math

import prepare_reference as prep
from geo_reference import MAX_GEOS
from table_reference import MAX_REPORTED_ROWS


def read_geos(cells: list[str]) -> tuple[list[str], list[int]]:
    """The distinct geos of a `geo` column in the order they first appear, counted before anything
    is made per geo, and the index of each row's geo."""
    names: list[str] = []
    index: dict[str, int] = {}
    for cell in cells:
        if cell == "":
            raise prep.PrepareError("blank_geo")
        if cell not in index:
            if len(names) == prep.MAX_SPLIT_VALUES:
                raise prep.PrepareError("too_many_geos")
            index[cell] = len(names)
            names.append(cell)
    return names, [index[cell] for cell in cells]


def split_geos(days: list[int], keys: list[str], cells: list[str], values: list[float | None]) -> tuple[list[str], list[str], list[dict]]:
    """The long rows of a file with a `split` column (`keys`) and a `geo` column (`cells`): the
    names, the geos, and per name its rows, one per day and geo, by day then geo, values summed in
    file order (None when all are blank). A day without a row is a blank row of its first geo."""
    if not len(days) == len(keys) == len(cells) == len(values):
        raise prep.PrepareError("bad_source")
    names, _, _ = prep.split_sum(days, keys, values)
    geos, geo_of = read_geos(cells)
    parts = []
    for name in names:
        rows: dict[tuple[int, int], float | None] = {}
        for day, key, geo, value in zip(days, keys, geo_of, values):
            if key == name:
                before = rows.get((day, geo))
                rows[(day, geo)] = value if before is None else before if value is None else before + value
        first_geo = geo_of[keys.index(name)]
        for day in set(days) - {day for day, _ in rows}:
            rows[(day, first_geo)] = None
        order = sorted(rows)
        parts.append({"days": [day for day, _ in order], "geos": [geo for _, geo in order], "values": [rows[at] for at in order]})
    return names, geos, parts


class _Groups:
    """The mapping of geos to the geo each is put in; the first pair of a geo counts."""

    def __init__(self, pairs: list[tuple[str, str]]):
        self.target: dict[str, str] = {}
        for geo, target in pairs:
            if target == "":
                raise prep.PrepareError("blank_geo")
            self.target.setdefault(geo, target)

    def of(self, geo: str) -> str:
        return self.target.get(geo, geo)


def _check_geo_rows(source: dict) -> None:
    """Refuses a source with a geo column that cannot be read as rows, or with too many geos."""
    prep.check_shape(source)
    if len(source["geos"]) != len(source["days"]):
        raise prep.PrepareError("bad_source", source["name"])
    blank = [day for day, geo in zip(source["days"], source["geos"]) if geo == ""]
    if blank:
        raise prep.PrepareError("blank_geo", source["name"], blank)
    if len(set(source["geos"])) > prep.MAX_SPLIT_VALUES:
        raise prep.PrepareError("too_many_geos", source["name"])


class _Population:
    """The population table of a project whose sources name the geos `named` (after the mapping):
    the population of each of its rows, their sums per geo of the project, and the rows ignored."""

    def __init__(self, table: dict, groups: _Groups, named: list[str]):
        if len(table["geos"]) != len(table["values"]):
            raise prep.PrepareError("bad_population")
        self.rows: dict[str, float] = {}
        self.sums: dict[str, float] = {}
        self.ignored: list[str] = []
        bad = []
        for geo, value in zip(table["geos"], table["values"]):
            target = groups.of(geo)
            if target not in named:
                self.ignored.append(geo)
            elif geo in self.rows or value is None or not math.isfinite(value) or value <= 0.0:
                bad.append(geo)
            else:
                self.rows[geo] = value
                self.sums[target] = self.sums.get(target, 0.0) + value
        if bad or not math.isfinite(sum(self.sums.values())):
            raise prep.PrepareError("bad_population", geos=bad)

    def of_project(self, geos: list[str]) -> list[float]:
        """The population of each geo of the project, the sum of the geos put in it."""
        return self._found(geos, self.sums)

    def of_file(self, geos: list[str]) -> list[float]:
        """The population of each geo as a file names it: its own row, else the sum of the geos
        put in it (a file by area beside a table by prefecture)."""
        return self._found(geos, {**self.sums, **self.rows})

    def _found(self, geos: list[str], people: dict[str, float]) -> list[float]:
        missing = [geo for geo in geos if geo not in people]
        if missing:
            raise prep.PrepareError("missing_population", geos=missing)
        return [people[geo] for geo in geos]


def _join_rows(source: dict, members: list[str], mean: bool, people: _Population | None, gaps: bool = False) -> dict:
    """The rows of the geos `members` of a source as one source, one row a day: summed in file
    order, or for a mean of several geos averaged with their populations. With `gaps` a day some of
    them lack is one without a KPI, refused outside a gap of the record."""
    role = source["role"]
    activity = role in ("spend", "media", "reach", "frequency")
    summed = role in ("kpi", "spend", "media", "mediator") or (role == "control" and not mean)
    rows: dict[int, list[tuple[str, float | None]]] = {}
    for day, geo, value in zip(source["days"], source["geos"], source["values"]):
        if geo in members:
            rows.setdefault(day, []).append((geo, value))
    days = sorted(rows)
    if not summed:
        repeated = [day for day in days if len({geo for geo, _ in rows[day]}) < len(rows[day])]
        if repeated:
            raise prep.PrepareError("duplicate_date", source["name"], repeated)
    lacking = [] if activity else [day for day in days if len({geo for geo, _ in rows[day]}) < len(members)]
    refused = lacking
    if gaps and role == "kpi":
        known = {**source, "days": days, "values": [None if day in lacking or None in [v for _, v in rows[day]] else 0.0 for day in days]}
        record = prep.kpi_gaps([known])
        refused = [day for day in lacking if not any(first <= day <= last for first, last in record)]
    if refused:
        absent = [geo for geo in members if any(geo not in [g for g, _ in rows[day]] for day in refused)]
        raise prep.PrepareError(prep.MISSING[role], source["name"], refused, absent)
    weight = dict(zip(members, people.of_file(members))) if mean and len(members) > 1 else None
    values: list[float | None] = []
    for day in days:
        known = [(geo, value) for geo, value in rows[day] if value is not None]
        if not known or day in lacking or (not activity and len(known) < len(rows[day])):
            values.append(None)
        elif weight is not None:
            values.append(_total([weight[geo] * value for geo, value in known]) / _total([weight[geo] for geo, _ in known]))
        else:
            values.append(_total([value for _, value in known]))
    if activity:
        # As in a split, a date of the file at which these geos have no row is a blank one.
        value_of = dict(zip(days, values))
        days = sorted(set(source["days"]))
        values = [value_of.get(day) for day in days]
    return {**source, "geos": None, "days": days, "values": values}


def _join_frequency(channel: dict, frequency: dict, reach: dict, members: list[str], reach_members: list[str]) -> dict:
    """The frequency of several geos as one source: on each day their exposures (the sum of reach
    times frequency) over their reach, 0 without reach. `members` and `reach_members` are the geos
    the two files name."""
    if reach["geos"] is None:
        raise prep.PrepareError("mixed_geo_channel", channel["name"])

    def cells(source: dict, geos: list[str]) -> dict[tuple[int, str], float]:
        return {(day, geo): value or 0.0 for day, geo, value in zip(source["days"], source["geos"], source["values"]) if geo in geos}

    people, times = cells(reach, reach_members), cells(frequency, members)
    exposures = [None if f is None else people.get((day, geo), 0.0) * f for day, geo, f in zip(frequency["days"], frequency["geos"], frequency["values"])]
    joined = _join_rows({**frequency, "values": exposures}, members, False, None)
    joined_reach = _join_rows(reach, reach_members, False, None)
    # What a sum over the geos would hide is refused here, by geo.
    for source, found in ((reach, people), (frequency, times)):
        negative = sorted({day for (day, _), value in found.items() if value < 0.0})
        if negative:
            raise prep.PrepareError("negative", source["name"], negative)
    # With two granularities, one is not the model's period: `_reach` refuses that one.
    if reach["granularity"] == frequency["granularity"]:
        unpaired = [at for at in people | times if (people.get(at, 0.0) > 0.0) != (times.get(at, 0.0) > 0.0)]
        if unpaired:
            raise prep.PrepareError("reach_without_frequency", reach["name"], sorted({day for day, _ in unpaired}), list(dict.fromkeys(geo for _, geo in unpaired)))
    total = dict(zip(joined_reach["days"], joined_reach["values"]))
    values = [None if e is None else e / total[day] if (total.get(day) or 0.0) > 0.0 else 0.0 for day, e in zip(joined["days"], joined["values"])]
    return {**joined, "values": values}


def _allocated(name: str, spend: list[float], units: list[list[float]]) -> list[list[float]]:
    """A national spend as one series per geo: that of each period given to the geos in proportion to
    their media units, or in a period of none by their shares of the units of all periods."""
    of_period = [_total([row[t] for row in units]) for t in range(len(spend))]
    of_geo = [_total(row) for row in units]
    every = _total(of_geo)
    if not 0.0 < every < math.inf:
        raise prep.PrepareError("too_large", name)
    return [[s * (u / n if n > 0.0 else own / every) for s, u, n in zip(spend, row, of_period)] for row, own in zip(units, of_geo)]


def _total(values: list[float]) -> float:
    total = values[0]
    for value in values[1:]:
        total += value
    return total


def prepare_geo(spec: dict) -> dict:
    """The table of a project with a geo column (FORMATS.md "Geography"): `prepare`'s `spec`, a
    source's `geos` the geo of each row (None without the column), and `population`, `groups` and
    `country`. In the result, `geos` is empty when the table is the country's."""
    kpi, used, _ = prep.used_sources(spec)
    per_geo = {source["name"] for source in used if source.get("geos") is not None}
    if not per_geo:
        return _national(prep.prepare(spec), None)
    groups = _Groups(spec["groups"])
    names = [source["name"] for source in spec["sources"]]
    for source in used:
        if names.count(source["name"]) > 1:
            raise prep.PrepareError("bad_source", source["name"])
        if source["name"] in per_geo:
            _check_geo_rows(source)
    # Per source its geos, and those of the project they are put in, in the order they appear.
    raw = {source["name"]: list(dict.fromkeys(source["geos"])) for source in used if source["name"] in per_geo}
    put_in = {name: list(dict.fromkeys(groups.of(geo) for geo in geos)) for name, geos in raw.items()}
    means = _means(spec, per_geo)
    geos = _project_geos(spec, kpi, used, groups, raw, put_in)
    absent_geos = [{"source": name, "geos": absent} for name in raw if (absent := _absent(geos, put_in[name]))]
    source_of = prep.sources_by_name(spec)

    def joined(source: dict, people: _Population | None, target: str | None) -> dict:
        """The rows of the geos put in `target`, or with None of every geo, as one source."""

        def members(name: str) -> list[str]:
            return [geo for geo in raw.get(name, []) if target is None or groups.of(geo) == target]

        name = source["name"]
        if source["role"] == "frequency":
            channels = [channel for channel in spec["channels"] if channel["frequency"] == name]
            reaches = {channel["reach"] for channel in channels}
            if any(len(members(column)) > 1 for column in (name, *reaches)):
                # The rows are joined once, so with one reach only.
                if len(reaches) > 1:
                    raise prep.PrepareError("bad_source", name)
                reach = channels[0]["reach"]
                return _join_frequency(channels[0], source, source_of[reach], members(name), members(reach))
        return _join_rows(source, members(name), name in means, people, gaps=target is None)

    named = list(dict.fromkeys(geo for geos_of in put_in.values() for geo in geos_of))

    if spec["country"] or len(geos) == 1:
        # The country needs the populations for a mean over several geos alone.
        averaged = any(len(raw[name]) > 1 for name in means)
        people = _Population(spec["population"], groups, named) if averaged else None
        sources = [joined(source, people, None) if source["name"] in per_geo else source for source in spec["sources"]]
        return {**_national(prep.prepare({**spec, "sources": sources}), people), "absent_geos": absent_geos}

    if len(geos) > MAX_GEOS:
        raise prep.PrepareError("too_many_geos", kpi["name"])
    for channel in spec["channels"]:
        paid = {name in per_geo for name in prep.names_of(channel, "spend")}
        variable = {name in per_geo for role in ("media", "reach", "frequency") for name in prep.names_of(channel, role)}
        # A national spend beside media per geo is allocated by `_geo_table`.
        if len(paid | variable) > 1 and (paid, variable) != ({False}, {True}):
            raise prep.PrepareError("mixed_geo_channel", channel["name"])
    people = _Population(spec["population"], groups, named)
    populations = people.of_project(geos)
    period = prep.period_of(spec, used)
    for source in used:
        if source["name"] not in per_geo:
            prep.check_source(source)

    def spec_of(geo: str) -> dict:
        """The project of one geo: the rows of that geo, and the national sources."""
        return {**spec, "sources": [joined(s, people, geo) if s["name"] in per_geo else s for s in spec["sources"]]}

    def check(one: dict) -> None:
        for source in one["sources"]:
            if source["name"] in per_geo:
                prep.check_source(source, gaps)

    specs = [prep.in_geo(geo, lambda geo=geo: spec_of(geo)) for geo in geos]
    gaps = prep.kpi_gaps([prep.used_sources(one)[0] for one in specs])
    for geo, one in zip(geos, specs):
        prep.in_geo(geo, lambda one=one: check(one))
    starts = _common_starts(geos, [prep.covered_starts(prep.used_sources(one)[2], period) for one in specs])
    table = _geo_table(spec, specs, geos, per_geo, used, starts, period, *prep.recorded_periods(gaps, starts, period))
    national_only = [c for c, channel in enumerate(table["channels"]) if len(channel["media"]) == len(starts)]
    return {
        "geos": geos,
        "population": populations,
        "ignored_population": people.ignored[:MAX_REPORTED_ROWS],
        "ignored_population_count": len(people.ignored),
        "absent_geos": absent_geos,
        "national_only": national_only,
        "table": table,
    }


def _national(table: dict, people: _Population | None) -> dict:
    """The national table as `prepare_geo` gives it: no geos, and no channel is `national_only`."""
    ignored = people.ignored if people else []
    return {
        "geos": [],
        "population": [],
        "ignored_population": ignored[:MAX_REPORTED_ROWS],
        "ignored_population_count": len(ignored),
        "absent_geos": [],
        "national_only": [],
        "table": table,
    }


def _means(spec: dict, per_geo: set[str]) -> set[str]:
    """The controls with a geo column that are means. One column given as a sum and as a mean is
    refused: its rows are joined once."""
    means = {control["source"] for control in spec["controls"] if control["mean"]} & per_geo
    for control in spec["controls"]:
        if control["source"] in means and not control["mean"]:
            raise prep.PrepareError("bad_source", control["source"])
    return means


def _project_geos(spec: dict, kpi: dict, used: list[dict], groups: _Groups, raw: dict, put_in: dict) -> list[str]:
    """The geos of the project, those of the KPI; empty for the country of a KPI without a geo
    column. Refuses a source that names another geo, and a control or a mediator that lacks one."""
    if kpi["name"] not in raw:
        if not spec["country"]:
            raise prep.PrepareError("kpi_without_geo", kpi["name"])
        return []
    geos = put_in[kpi["name"]]
    for source in used:
        if source["name"] not in raw:
            continue
        unknown = [geo for geo in raw[source["name"]] if groups.of(geo) not in geos]
        if unknown:
            raise prep.PrepareError("unknown_geo", source["name"], geos=unknown)
        absent = _absent(geos, put_in[source["name"]])
        if absent and source["role"] in prep.MISSING:
            raise prep.PrepareError(prep.MISSING[source["role"]], source["name"], geos=absent)
    return geos


def _absent(geos: list[str], named: list[str]) -> list[str]:
    """The geos of the project that are not among those a source names."""
    return [geo for geo in geos if geo not in named]


def _common_starts(geos: list[str], starts: list[list[int]]) -> list[int]:
    """The kept periods, the same in every geo: otherwise the error names the periods some geos
    keep and others do not, and the geos that lack one of them."""
    every = sorted({start for kept in starts for start in kept})
    differ = [start for start in every if any(start not in kept for kept in starts)]
    if differ:
        raise prep.PrepareError("geo_periods_differ", days=differ, geos=[geo for geo, kept in zip(geos, starts) if len(kept) < len(every)])
    if len(every) < prep.MIN_PERIODS:
        raise prep.PrepareError("too_few_periods")
    return every


def _geo_table(spec: dict, specs: list[dict], geos: list[str], per_geo: set[str], used: list[dict], starts: list[int], period: str, gaps: list[tuple[int, int]], recorded: list[bool]) -> dict:
    """The table of several geos: a series per geo in layout order (geo by geo), a national one as
    one value a period; what `describe` says of a channel is read from its sum over the geos."""
    flat = lambda rows: [value for row in rows for value in row]  # noqa: E731

    def national(name: str, rows: list[list[float]]) -> list[float]:
        return prep.finite(name, starts, [_total([row[t] for row in rows]) for t in range(len(starts))])

    kpi_name = used[0]["name"]
    kpi = []
    for geo, one in zip(geos, specs):
        source = prep.used_sources(one)[0]
        kpi.append(prep.in_geo(geo, lambda: prep.finite(kpi_name, starts, prep.to_periods(source, starts, period))))
    national(kpi_name, kpi)
    kpi = [[value if known else math.nan for value, known in zip(row, recorded)] for row in kpi]
    kept = []
    left_out = []
    for channel in spec["channels"]:
        local = any(name in per_geo for role in ("spend", "media", "reach") for name in prep.names_of(channel, role))
        projects = list(zip(geos, specs)) if local else [(None, spec)]
        rows = [prep.in_geo(geo, lambda one=one: prep.channel_series(one, channel, starts, period)) for geo, one in projects]
        spend, media, frequency = zip(*rows)
        # Each geo's project holds a national spend whole: it is described as its file gives it.
        shared = local and bool(channel["spend"]) and not any(name in per_geo for name in channel["spend"])
        paid = spend[0] if shared else national(channel["name"], spend)
        described = prep.describe(spec, channel, starts, paid, national(channel["name"], media), None)
        if described is None:
            left_out.append(channel["name"])
            continue
        if shared:
            units = media if frequency[0] is None else [[r * f for r, f in zip(*row)] for row in zip(media, frequency)]
            spend = _allocated(channel["name"], spend[0], units)
        series = {"spend": flat(spend), "media": flat(media), "frequency": None if frequency[0] is None else flat(frequency)}
        kept.append((channel, {**described, **series}, projects))
    mediators = []
    for mediator in prep.mediators_of(spec):
        projects = list(zip(geos, specs)) if mediator["source"] in per_geo else [(None, spec)]
        rows = [prep.in_geo(geo, lambda one=one: prep.mediator_series(one, mediator, starts, period)) for geo, one in projects]
        national(mediator["source"], rows)
        mediators.append((mediator, prep.describe_mediator(spec, mediator, rows, kept), projects))
    history = prep.add_history(spec, kept, mediators, starts, period)
    controls = []
    for control in spec["controls"]:
        if control["source"] in per_geo:
            rows = [prep.in_geo(geo, lambda one=one: prep.control_series(one, control, starts, period)) for geo, one in zip(geos, specs)]
        else:
            rows = [prep.control_series(spec, control, starts, period)]
        controls.append({"name": control["source"], "values": flat(rows)})
    return {
        "period": period,
        "periods_per_year": prep.PERIODS_PER_YEAR[period],
        "starts": starts,
        "kpi": flat(kpi),
        "recorded": recorded,
        "gaps": gaps,
        "channels": [made for _, made, _ in kept],
        "controls": controls + prep.interval_controls(spec, starts, period),
        "mediators": [made for _, made, _ in mediators],
        "left_out": left_out,
        **prep.reports(spec, used, starts, period, history),
    }
