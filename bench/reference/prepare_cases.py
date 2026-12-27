"""The inputs of bench/golden/prepare.json and prepare_geo.json: invented sources, small enough to
read, that reach every rule of FORMATS.md "Data preparation" and "Geography". Every value is a
formula of its row, not a random number, so the files are the same wherever they are made."""

from __future__ import annotations

import copy

import prepare_reference as prep

D = prep.days_from_civil


def wave(i: int, base: float, step: int, span: int) -> float:
    return base + float((i * step) % span)


def source(name: str, role: str, granularity: str, days: list[int], values: list) -> dict:
    return {"name": name, "role": role, "granularity": granularity, "days": list(days), "values": list(values)}


def sources_of(names) -> list[str]:
    """A channel's `spend` or `media`: a list of source names, given here as one name, a list or None."""
    if names is None:
        return []
    return [names] if isinstance(names, str) else list(names)


def channel(name: str, spend=None, media=None, reach=None, frequency=None, kind: str = "other", outcome: bool = False) -> dict:
    return {"name": name, "spend": sources_of(spend), "media": sources_of(media), "reach": reach, "frequency": frequency, "kind": kind, "outcome": outcome}


def control(name: str, mean: bool = False, search_volume: bool = False) -> dict:
    return {"source": name, "mean": mean, "search_volume": search_volume}


def mediator(name: str, moved_by=None) -> dict:
    return {"source": name, "moved_by": moved_by}


def daily_to_weeks() -> dict:
    """Daily sources that start on a Wednesday: part weeks are dropped at both ends, dates missing
    inside a spend are zero, a week of impressions without spend is reported, a channel that never
    ran is left out, and a sale that starts and ends inside a week is a share of its days."""
    first = D(2026, 1, 7)
    days = [first + i for i in range(75)]
    tv_rows = [i for i in range(75) if i % 11 != 3 and not 19 <= i < 26]
    tv_spend = [None if i == 30 else wave(i, 200.0, 53, 97) for i in tv_rows]
    return {
        "sources": [
            source("sales", "kpi", prep.DAY, days, [wave(i, 1000.0, 37, 211) for i in range(75)]),
            source("tv_spend", "spend", prep.DAY, [first + i for i in tv_rows], tv_spend),
            source("tv_impressions", "media", prep.DAY, days, [wave(i, 8000.0, 211, 1999) for i in range(75)]),
            source("search_spend", "spend", prep.DAY, days, [wave(i, 50.0, 17, 41) for i in range(75)]),
            source("radio_spend", "spend", prep.DAY, days, [0.0] * 75),
            source("visits", "media", prep.DAY, days[::-1], [wave(i, 300.0, 29, 67) for i in range(75)][::-1]),
            source("price", "control", prep.DAY, days, [wave(i, 980.0, 7, 5) for i in range(75)]),
            source("flyers", "control", prep.DAY, days, [1.0 if i % 9 == 0 else 0.0 for i in range(75)]),
        ],
        "channels": [
            channel("tv", spend="tv_spend", media="tv_impressions", kind="tv"),
            channel("search", spend="search_spend", kind="search"),
            channel("radio", spend="radio_spend", kind="radio"),
            channel("site", media="visits", outcome=True, kind="retargeting"),
        ],
        "controls": [control("price", mean=True), control("flyers")],
        "intervals": [
            {"name": "sale", "ranges": [[D(2026, 2, 4), D(2026, 2, 12)], [D(2026, 2, 10), D(2026, 2, 14)], [D(2026, 3, 2), D(2026, 3, 2)]]},
        ],
        "kpi_outcome": False,
    }


def weekly_sources() -> dict:
    """Weeks from weekly sources: spend in weeks from Sunday (spread) and from Monday (untouched), a
    reach with its frequency; the search volume as a control (no `no_search_volume`), brand search
    (`demand_harvesting`) and a KPI the channels report (`reported_kpi` on every channel)."""
    monday = D(2026, 3, 2)
    weeks = [monday + 7 * i for i in range(20)]
    reach = [0.0 if i % 6 == 4 else wave(i, 40000.0, 4111, 9001) for i in range(20)]
    frequency = [0.0 if i % 6 == 4 else 1.5 + (i % 5) * 0.4 for i in range(20)]
    return {
        "sources": [
            source("sales", "kpi", prep.DAY, [monday + i for i in range(143)], [wave(i, 500.0, 59, 173) for i in range(143)]),
            source("tv_spend", "spend", prep.WEEK, [monday - 1 + 7 * i for i in range(21)], [wave(i, 7000.0, 331, 977) for i in range(21)]),
            source("video_spend", "spend", prep.WEEK, weeks, [0.0 if i % 6 == 4 else wave(i, 900.0, 71, 113) for i in range(20)]),
            source("video_reach", "reach", prep.WEEK, weeks, [None if i == 9 else r for i, r in enumerate(reach)]),
            source("video_frequency", "frequency", prep.WEEK, weeks, [None if i == 9 else f for i, f in enumerate(frequency)]),
            source("search_spend", "spend", prep.WEEK, weeks, [wave(i, 300.0, 13, 37) for i in range(20)]),
            source("queries", "control", prep.WEEK, weeks, [wave(i, 12000.0, 577, 1201) for i in range(20)]),
        ],
        "channels": [
            channel("tv", spend="tv_spend", kind="tv"),
            channel("video", spend="video_spend", reach="video_reach", frequency="video_frequency", kind="video"),
            channel("search", spend="search_spend", kind="brand_search"),
        ],
        "controls": [control("queries", mean=True, search_volume=True)],
        "intervals": [],
        "kpi_outcome": True,
    }


def months() -> dict:
    """A monthly source makes the model monthly: daily sales are summed into whole months, weekly
    impressions are spread over days first, a monthly spend is used untouched, and a control is
    averaged over the days of each month."""
    first = D(2026, 1, 10)
    n = D(2026, 12, 21) - first
    month_days = [D(2026, m, 1) for m in range(1, 13)]
    monday = D(2026, 1, 5)
    return {
        "sources": [
            source("sales", "kpi", prep.DAY, [first + i for i in range(n)], [wave(i, 2000.0, 101, 397) for i in range(n)]),
            source("print_spend", "spend", prep.MONTH, month_days, [wave(m, 50000.0, 7919, 9973) for m in range(12)]),
            source("print_copies", "media", prep.WEEK, [monday + 7 * i for i in range(51)], [wave(i, 3000.0, 149, 487) for i in range(51)]),
            source("posts", "media", prep.MONTH, month_days[1:], [float((m * 5) % 7) for m in range(11)]),
            source("temperature", "control", prep.DAY, [first + i for i in range(n)], [wave(i, 5.0, 3, 23) for i in range(n)]),
            source("stores", "control", prep.MONTH, month_days, [float(20 + m // 3) for m in range(12)]),
        ],
        "channels": [
            channel("print", spend="print_spend", media="print_copies", kind="print"),
            channel("social", media="posts", kind="social"),
        ],
        "controls": [control("temperature", mean=True), control("stores", mean=True)],
        "intervals": [{"name": "campaign", "ranges": [[D(2026, 5, 20), D(2026, 7, 10)]]}],
        "kpi_outcome": False,
    }


def joined() -> dict:
    """Several sources of one channel and role summed: search spend in two exports sharing a week
    (`overlap_days`), impressions in two weekly files with a zero week between; the kept periods
    are bounded by the TV spend alone."""
    monday = D(2026, 6, 1)
    weeks = [monday + 7 * i for i in range(12)]
    return {
        "sources": [
            source("sales", "kpi", prep.DAY, [monday + i for i in range(84)], [wave(i, 800.0, 43, 157) for i in range(84)]),
            source("search_first", "spend", prep.DAY, [monday + i for i in range(42)], [wave(i, 60.0, 19, 47) for i in range(42)]),
            source("search_second", "spend", prep.DAY, [monday + i for i in range(35, 84)], [wave(i, 40.0, 23, 31) for i in range(35, 84)]),
            source("social_spend", "spend", prep.WEEK, weeks, [wave(i, 700.0, 61, 89) for i in range(12)]),
            source("social_first", "media", prep.WEEK, weeks[:5], [wave(i, 20000.0, 1013, 3001) for i in range(5)]),
            source("social_second", "media", prep.WEEK, weeks[6:], [wave(i, 15000.0, 877, 2003) for i in range(6, 12)]),
            source("tv_spend", "spend", prep.DAY, [monday + i for i in range(3, 81)], [wave(i, 3000.0, 211, 701) for i in range(3, 81)]),
        ],
        "channels": [
            channel("search", spend=["search_first", "search_second"], kind="search"),
            channel("social", spend="social_spend", media=["social_first", "social_second"], kind="social"),
            channel("tv", spend="tv_spend", kind="television"),
        ],
        "controls": [],
        "intervals": [],
        "kpi_outcome": False,
    }


def days() -> dict:
    """daily_to_weeks() as a model of days (the evaluation of an event): every day is a period,
    from the first day every source covers to the last."""
    return {**daily_to_weeks(), "daily": True}


def media_before_sales() -> dict:
    """Media that starts before the sales, each its own number of weeks: impressions four weeks before
    their spend, a search spend in a file by week and one by day that starts on a Wednesday, a reach
    two weeks before its frequency, a press whose only spend is before, and posts that start with the sales."""
    monday = D(2026, 3, 2)
    since = lambda before: [monday + 7 * i for i in range(-before, 10)]  # noqa: E731
    by_day = [monday - 40 + i for i in range(110)]
    return {
        "sources": [
            source("sales", "kpi", prep.WEEK, since(0), [wave(i, 5000.0, 577, 1201) for i in range(10)]),
            source("tv_spend", "spend", prep.WEEK, since(1), [wave(i, 400.0, 61, 97) for i in range(11)]),
            source("tv_impressions", "media", prep.WEEK, since(5), [None if i == 2 else wave(i, 9000.0, 1009, 3001) for i in range(15)]),
            source("search_spend", "spend", prep.WEEK, since(2), [wave(i, 120.0, 17, 41) for i in range(12)]),
            source("search_daily", "spend", prep.DAY, by_day, [wave(i, 10.0, 7, 5) for i in range(110)]),
            source("video_reach", "reach", prep.WEEK, since(4), [0.0 if i in (1, 3) else wave(i, 4000.0, 411, 901) for i in range(14)]),
            source("video_frequency", "frequency", prep.WEEK, since(2), [0.0 if i == 1 else 1.5 + (i % 5) * 0.4 for i in range(12)]),
            source("press_spend", "spend", prep.WEEK, since(3), [80.0 if i < 3 else 0.0 for i in range(13)]),
            source("posts", "media", prep.WEEK, since(0), [float(i % 4) for i in range(10)]),
            source("price", "control", prep.WEEK, since(2), [wave(i, 98.0, 7, 5) for i in range(12)]),
        ],
        "channels": [
            channel("tv", spend="tv_spend", media="tv_impressions", kind="tv"),
            channel("search", spend=["search_spend", "search_daily"], kind="search"),
            channel("video", reach="video_reach", frequency="video_frequency", kind="video"),
            channel("press", spend="press_spend"),
            channel("posts", media="posts"),
        ],
        "controls": [control("price", mean=True)],
        "intervals": [],
        "kpi_outcome": False,
    }


def searches_and_visits() -> dict:
    """media_before_sales() with two mediators: searches by week from six weeks before the sales, longer
    than any medium, moved by the channels named, one of them left out; visits by day from three weeks
    before, moved by every channel but the search for the brand."""
    spec = media_before_sales()
    monday = D(2026, 3, 2)
    spec["sources"] += [
        source("searches", "mediator", prep.WEEK, [monday + 7 * i for i in range(-6, 10)], [wave(i, 1500.0, 311, 701) for i in range(16)]),
        source("visits", "mediator", prep.DAY, [monday + i for i in range(-23, 72)], [0.0 if i == 4 else wave(i, 90.0, 13, 37) for i in range(95)]),
    ]
    spec["channels"][1]["kind"] = "brand_search"
    return {**spec, "mediators": [mediator("searches", ["video", "press", "tv"]), mediator("visits")]}


def gaps() -> dict:
    """Thirty weeks from daily sales kept for part of them: a gap of 14 blank days across three
    weeks, rows absent and blank in one gap, and a blank month before the last weeks. The first
    gap starts before the kept weeks."""
    first = D(2026, 1, 7)
    n = 210
    blank = {*range(20), *range(60, 74), *range(100, 110), *range(116, 130)}
    absent = set(range(110, 116))
    rows = [i for i in range(n) if i not in absent]
    days = [first + i for i in range(n)]
    return {
        "sources": [
            source("sales", "kpi", prep.DAY, [first + i for i in rows], [None if i in blank else wave(i, 1000.0, 37, 211) for i in rows]),
            source("search_spend", "spend", prep.DAY, days, [wave(i, 50.0, 17, 41) for i in range(n)]),
            source("price", "control", prep.DAY, days, [wave(i, 980.0, 7, 5) for i in range(n)]),
        ],
        "channels": [channel("search", spend="search_spend", kind="search")],
        "controls": [control("price", mean=True)],
        "intervals": [],
        "kpi_outcome": False,
        "daily": False,
    }


TABLES = {
    "gaps": gaps,
    "daily_to_weeks": daily_to_weeks,
    "weekly_sources": weekly_sources,
    "months": months,
    "joined": joined,
    "days": days,
    "media_before_sales": media_before_sales,
    "searches_and_visits": searches_and_visits,
}


def errors() -> dict:
    """One spec for every way a table can be refused, each a small change to a table above."""

    def changed(make, change) -> dict:
        spec = copy.deepcopy(make())
        change(spec)
        return spec

    def named(spec: dict, name: str) -> dict:
        return next(s for s in spec["sources"] if s["name"] == name)

    def set_value(name: str, row: int, value):
        return lambda spec: named(spec, name)["values"].__setitem__(row, value)

    def drop_row(name: str, row: int):
        def change(spec: dict) -> None:
            del named(spec, name)["days"][row]
            del named(spec, name)["values"][row]

        return change

    def set_field(name: str, field: str, value):
        return lambda spec: named(spec, name).__setitem__(field, value)

    def set_channel(index: int, field: str, value):
        if field in ("spend", "media"):
            value = sources_of(value)
        return lambda spec: spec["channels"][index].__setitem__(field, value)

    def short(spec: dict) -> None:
        for s in spec["sources"]:
            s["days"], s["values"] = s["days"][:50], s["values"][:50]

    def repeat_day(spec: dict) -> None:
        named(spec, "price")["days"][5] = named(spec, "price")["days"][4]

    def second_kpi(spec: dict) -> None:
        named(spec, "price")["role"] = "kpi"

    def shifted_reach(spec: dict) -> None:
        for name in ("video_reach", "video_frequency"):
            named(spec, name)["days"] = [day + 2 for day in named(spec, name)["days"]]

    def backwards(spec: dict) -> None:
        spec["intervals"][0]["ranges"][0] = [D(2026, 2, 12), D(2026, 2, 4)]

    def many_blanks(spec: dict) -> None:
        for row in range(10, 40):
            named(spec, "sales")["values"][row] = None

    def blank_days(rows):
        def change(spec: dict) -> None:
            for row in rows:
                named(spec, "sales")["values"][row] = None

        return change

    def huge_sales(spec: dict) -> None:
        for row in (12, 13):
            named(spec, "sales")["values"][row] = 1.7e308

    def no_rows(spec: dict) -> None:
        named(spec, "price")["days"], named(spec, "price")["values"] = [], []

    def one_value_short(spec: dict) -> None:
        del named(spec, "tv_spend")["values"][-1]

    def before_1900(spec: dict) -> None:
        named(spec, "tv_spend")["days"][-1] = prep.FIRST_DAY - 1

    def out_of_range(spec: dict) -> None:
        spec["intervals"][0]["ranges"][1] = [D(2026, 2, 10), prep.LAST_DAY + 1]

    def huge_joined(spec: dict) -> None:
        named(spec, "search_first")["values"][37] = 1.7e308
        named(spec, "search_second")["values"][2] = 1.7e308

    def set_moved_by(names):
        return lambda spec: spec["mediators"][0].__setitem__("moved_by", names)

    def constant_searches(spec: dict) -> None:
        named(spec, "searches")["values"][6:] = [1500.0] * 10

    def zero_spend(spec: dict) -> None:
        named(spec, "search_spend")["values"] = [0.0] * 75
        spec["channels"][1]["media"] = ["visits"]

    return {
        "a blank in the sales": ("missing_kpi", changed(daily_to_weeks, set_value("sales", 20, None))),
        "a day missing in the sales": ("missing_kpi", changed(daily_to_weeks, drop_row("sales", 33))),
        "a blank in a control": ("missing_control", changed(daily_to_weeks, set_value("price", 8, None))),
        "a week missing in a control": ("missing_control", changed(weekly_sources, drop_row("queries", 7))),
        "two rows of one day": ("duplicate_date", changed(daily_to_weeks, repeat_day)),
        "weeks that overlap": ("duplicate_date", changed(daily_to_weeks, set_field("flyers", "granularity", prep.WEEK))),
        "a negative spend": ("negative", changed(daily_to_weeks, set_value("search_spend", 12, -5.0))),
        "a negative reach": ("negative", changed(weekly_sources, set_value("video_reach", 3, -1.0))),
        "no sales": ("no_kpi", changed(daily_to_weeks, set_field("sales", "role", "control"))),
        "two sales": ("no_kpi", changed(daily_to_weeks, second_kpi)),
        "a source that is not there": ("unknown_source", changed(daily_to_weeks, set_channel(1, "spend", "nowhere"))),
        "a reach without its frequency": ("bad_channel", changed(weekly_sources, set_channel(1, "frequency", None))),
        "a reach beside another variable": ("bad_channel", changed(weekly_sources, set_channel(1, "media", "queries"))),
        "a channel of nothing": ("bad_channel", changed(weekly_sources, set_channel(0, "spend", None))),
        "a frequency where the reach is blank": ("reach_without_frequency", changed(weekly_sources, set_value("video_frequency", 9, 2.0))),
        "a reach where the frequency is 0": ("reach_without_frequency", changed(weekly_sources, set_value("video_frequency", 2, 0.0))),
        "a daily reach": ("reach_finer_than_period", changed(weekly_sources, set_field("video_reach", "granularity", prep.DAY))),
        "a reach whose weeks start on Wednesday": ("reach_off_period", changed(weekly_sources, shifted_reach)),
        "seven weeks": ("too_few_periods", changed(daily_to_weeks, short)),
        "a model of days with weekly sources": ("not_daily", changed(weekly_sources, lambda spec: spec.__setitem__("daily", True))),
        "a spend that is always 0 beside impressions": ("spend_all_zero", changed(daily_to_weeks, zero_spend)),
        "a period that ends before it starts": ("bad_interval", changed(daily_to_weeks, backwards)),
        "a period that ends after 2200": ("bad_interval", changed(daily_to_weeks, out_of_range)),
        "a gap that leaves too few weeks": ("too_few_periods", changed(daily_to_weeks, many_blanks)),
        "blanks beside a gap of the sales": ("missing_kpi", changed(gaps, blank_days([5, 31, 32, 80]))),
        "thirteen blanks in the sales": ("missing_kpi", changed(gaps, blank_days(range(30, 43)))),
        "more blanks than are named": ("missing_kpi", changed(gaps, blank_days([*range(21, 33), *range(40, 52)]))),
        "a week of sales past the largest double": ("too_large", changed(daily_to_weeks, huge_sales)),
        "a source of no rows": ("bad_source", changed(daily_to_weeks, no_rows)),
        "a source with a value short": ("bad_source", changed(daily_to_weeks, one_value_short)),
        "a source with a day before 1900": ("bad_source", changed(daily_to_weeks, before_1900)),
        "a control that is a spend": ("bad_source", changed(daily_to_weeks, set_field("price", "role", "spend"))),
        "two channels of one name": ("bad_channel", changed(daily_to_weeks, lambda spec: spec["channels"][1].update(name=spec["channels"][0]["name"]))),
        "impressions that are a spend": ("bad_channel", changed(daily_to_weeks, set_channel(0, "media", "radio_spend"))),
        "a source joined twice": ("bad_channel", changed(joined, set_channel(0, "spend", ["search_first", "search_first"]))),
        "a joined source of another role": ("bad_channel", changed(joined, set_channel(1, "media", ["social_first", "social_spend"]))),
        "two joined spends past the largest double": ("too_large", changed(joined, huge_joined)),
        "a reach without a frequency before the sales": ("reach_without_frequency", changed(media_before_sales, set_value("video_frequency", 0, 0.0))),
        "negative impressions before the sales": ("negative", changed(media_before_sales, set_value("tv_impressions", 0, -1.0))),
        "a blank in the searches": ("missing_mediator", changed(searches_and_visits, set_value("searches", 8, None))),
        "a day missing in the visits": ("missing_mediator", changed(searches_and_visits, drop_row("visits", 3))),
        "negative searches": ("negative", changed(searches_and_visits, set_value("searches", 8, -1.0))),
        "searches that never change beside the sales": ("constant_mediator", changed(searches_and_visits, constant_searches)),
        "searches moved by no channel of the project": ("bad_mediator", changed(searches_and_visits, set_moved_by(["tv", "posters"]))),
        "a mediator that is a control": ("bad_mediator", changed(searches_and_visits, set_field("searches", "role", "control"))),
        "a mediator given twice": ("bad_mediator", changed(searches_and_visits, lambda spec: spec["mediators"].append(mediator("visits")))),
        "a control that is a mediator": ("bad_source", changed(searches_and_visits, lambda spec: spec["controls"].append(control("visits")))),
    }


def splits() -> list[dict]:
    """Long rows, one per day and campaign, with the series `split_sum` makes of them."""
    day = D(2026, 4, 1)
    return [
        {
            "days": [day + 1, day, day, day + 1, day + 3, day, day + 3],
            "keys": ["検索", "検索", "動画", "検索", "動画", "検索", "SNS"],
            "values": [10.0, 4.0, 7.5, None, 2.0, 0.25, 1.0],
        },
        {"days": [day, day + 1], "keys": ["a", ""], "values": [1.0, 2.0]},
        {
            "days": [day] * (prep.MAX_SPLIT_CHANNELS + 1),
            "keys": [f"campaign {i}" for i in range(prep.MAX_SPLIT_CHANNELS + 1)],
            "values": [1.0] * (prep.MAX_SPLIT_CHANNELS + 1),
        },
        {
            "days": [day] * prep.MAX_SPLIT_CHANNELS,
            "keys": [f"campaign {i}" for i in range(prep.MAX_SPLIT_CHANNELS)],
            "values": [float(i) for i in range(prep.MAX_SPLIT_CHANNELS)],
        },
        {
            "days": [day + 1, day, day, day + 1, day + 3, day, day + 3, day + 1],
            "keys": ["検索_ブランド", "検索_一般", "GDN_リタゲ", "検索_一般", "YouTube", "検索_ブランド", "GDN_リタゲ", "その他"],
            "values": [10.0, 4.0, 7.5, None, 2.0, 0.25, 1.0, 3.0],
            "groups": [["検索_ブランド", "Google 検索"], ["検索_一般", "Google 検索"], ["GDN_リタゲ", "Google ディスプレイ"], ["YouTube", "Google ディスプレイ"], ["検索_一般", "使われない"]],
        },
        {
            "days": [day] * (prep.MAX_SPLIT_CHANNELS + 10),
            "keys": [f"campaign {i}" for i in range(prep.MAX_SPLIT_CHANNELS + 10)],
            "values": [1.0] * (prep.MAX_SPLIT_CHANNELS + 10),
            "groups": [[f"campaign {i}", "Google 検索" if i % 2 == 0 else "Google ディスプレイ"] for i in range(prep.MAX_SPLIT_CHANNELS + 10)],
        },
        {"days": [day], "keys": ["a"], "values": [1.0], "groups": [["a", ""]]},
    ]


def split_lists() -> list[dict]:
    """Columns of campaign names, with the values and totals `split_values` lists for grouping."""
    many = prep.MAX_SPLIT_VALUES
    return [
        {"keys": ["検索_ブランド", "GDN", "検索_ブランド", "YouTube", "GDN"], "values": [1.5, 2.0, None, 4.0, 0.25]},
        {"keys": [f"campaign {i % many}" for i in range(2 * many)], "values": [1.0] * (2 * many)},
        {"keys": [f"campaign {i}" for i in range(many + 1)], "values": [1.0] * (many + 1)},
        {"keys": ["a", ""], "values": [1.0, 1.0]},
        {"keys": [], "values": []},
    ]


def granularities() -> list[dict]:
    """Date columns as `read_date` reads them, with what `detect_granularity` says they are."""
    day = D(2026, 6, 1)
    return [
        {"kinds": ["day"] * 4, "days": [day, day + 1, day + 2, day + 3]},
        {"kinds": ["day"] * 4, "days": [day + 21, day, day + 7, day + 7]},
        {"kinds": ["day"] * 3, "days": [day, day + 7, day + 15]},
        {"kinds": ["day"], "days": [day]},
        {"kinds": ["day"] * 2, "days": [day, day]},
        {"kinds": ["month"] * 3, "days": [D(2026, 1, 1), D(2026, 2, 1), D(2026, 4, 1)]},
        {"kinds": ["month", "day"], "days": [D(2026, 1, 1), D(2026, 1, 8)]},
        {"kinds": [], "days": []},
    ]


# --- Geography (prepare_geo.json) ------------------------------------------------------------------

REGIONS = ["南", "北", "__proto__"]
PREFECTURES = ["大阪", "東京", "京都", "千葉", "兵庫"]
AREAS = [["東京", "関東"], ["千葉", "関東"], ["大阪", "近畿"], ["京都", "近畿"], ["兵庫", "近畿"], ["東京", "近畿"], ["奈良", "近畿"]]


def geo_source(name: str, role: str, granularity: str, days: list[int], geos: list[str], value, skip=lambda i, g: False) -> dict:
    """A column of a long file, a row per date and geo, geo by geo within a date: `value(i, g)` is
    its cell on date `i` for geo `g`, and the rows `skip(i, g)` are not in the file."""
    at = [(i, g) for i in range(len(days)) for g in range(len(geos)) if not skip(i, g)]
    return {**source(name, role, granularity, [days[i] for i, _ in at], [value(i, g) for i, g in at]), "geos": [geos[g] for _, g in at]}


def population(geos: list[str], values: list) -> dict:
    return {"geos": list(geos), "values": list(values)}


def regions() -> dict:
    """Three regions by week: a search spend with blanks and dates missing, one region never in
    it; reach and frequency per region; a national TV in weeks from Sunday (spread) and a national
    holiday; a price per region; a radio that never ran; a population row of no region."""
    monday = D(2026, 3, 2)
    weeks = [monday + 7 * i for i in range(10)]
    off = lambda i, g: (i + g) % 4 == 3  # noqa: E731
    return {
        "sources": [
            geo_source("sales", "kpi", prep.WEEK, weeks, REGIONS, lambda i, g: wave(3 * i + g, 900.0 * (g + 1), 71, 211)),
            geo_source("search_spend", "spend", prep.WEEK, weeks, ["北", "南"], lambda i, g: None if i == 4 else wave(2 * i + g, 80.0, 17, 41), lambda i, g: i == 6 or (i, g) == (0, 1)),
            geo_source("video_spend", "spend", prep.WEEK, weeks, REGIONS, lambda i, g: 0.0 if i == 2 else wave(i + g, 50.0, 13, 29)),
            geo_source("video_reach", "reach", prep.WEEK, weeks, REGIONS, lambda i, g: 0.0 if off(i, g) else wave(i + 5 * g, 4000.0, 411, 901)),
            geo_source("video_frequency", "frequency", prep.WEEK, weeks, REGIONS, lambda i, g: 0.0 if off(i, g) else 1.5 + (i % 5) * 0.4),
            geo_source("radio_spend", "spend", prep.WEEK, weeks, REGIONS, lambda i, g: 0.0),
            geo_source("price", "control", prep.WEEK, weeks, REGIONS, lambda i, g: wave(i, 98.0 + g, 7, 5)),
            source("tv_spend", "spend", prep.WEEK, [monday - 1 + 7 * i for i in range(11)], [wave(i, 700.0, 331, 97) for i in range(11)]),
            source("holiday", "control", prep.DAY, [monday + i for i in range(70)], [1.0 if i % 9 == 0 else 0.0 for i in range(70)]),
        ],
        "channels": [
            channel("search", spend="search_spend", kind="search"),
            channel("video", spend="video_spend", reach="video_reach", frequency="video_frequency", kind="video"),
            channel("tv", spend="tv_spend", kind="retargeting"),
            channel("radio", spend="radio_spend", kind="radio"),
        ],
        "controls": [control("price", mean=True), control("holiday")],
        "intervals": [{"name": "sale", "ranges": [[D(2026, 3, 11), D(2026, 3, 17)]]}],
        "kpi_outcome": True,
        "population": population(["北", "全国", "__proto__", "南"], [1500.0, None, 700.0, 2600.0]),
        "groups": [],
        "country": False,
    }


def prefectures_to_areas() -> dict:
    """Prefectures put in two areas: the sales by day of two shops a prefecture (summed), a spend
    and its impressions by prefecture in two files, a temperature averaged with the populations, a
    count of flyers summed, and an index given by area already."""
    monday = D(2026, 6, 1)
    days = [monday - 2 + i for i in range(60)]
    weeks = [monday + 7 * i for i in range(8)]
    sales = geo_source("sales", "kpi", prep.DAY, days, PREFECTURES, lambda i, g: wave(i + 7 * g, 100.0, 37, 53))
    second = geo_source("sales", "kpi", prep.DAY, days, PREFECTURES[:2], lambda i, g: wave(i + g, 20.0, 11, 17))
    for field in ("days", "values", "geos"):
        sales[field] += second[field]
    return {
        "sources": [
            sales,
            geo_source("search_spend", "spend", prep.WEEK, weeks, PREFECTURES, lambda i, g: None if g == 2 else wave(i + g, 60.0, 19, 47)),
            geo_source("search_first", "media", prep.WEEK, weeks[:5], PREFECTURES, lambda i, g: wave(i + g, 900.0, 113, 301)),
            geo_source("search_second", "media", prep.WEEK, weeks[4:], PREFECTURES[:3], lambda i, g: wave(i + g, 700.0, 97, 203)),
            geo_source("temperature", "control", prep.WEEK, weeks, PREFECTURES, lambda i, g: wave(i, 15.0 + g, 3, 11)),
            geo_source("flyers", "control", prep.WEEK, weeks, PREFECTURES, lambda i, g: float((i + g) % 3)),
            geo_source("index", "control", prep.WEEK, weeks, ["近畿", "関東"], lambda i, g: wave(i, 100.0 + g, 5, 7)),
        ],
        "channels": [channel("search", spend="search_spend", media=["search_first", "search_second"], kind="search")],
        "controls": [control("temperature", mean=True), control("flyers"), control("index", mean=True, search_volume=True)],
        "intervals": [],
        "kpi_outcome": False,
        "population": population(["東京", "大阪", "千葉", "奈良", "京都", "兵庫", "沖縄"], [14000.0, 8800.0, 6300.0, 1300.0, 2500.0, 5400.0, 1400.0]),
        "groups": AREAS,
        "country": False,
    }


def country() -> dict:
    """The regions summed to the country, without the reach: a price averaged with the populations
    beside sums."""
    spec = regions()
    spec["channels"] = [c for c in spec["channels"] if c["name"] != "video"]
    return {**spec, "country": True}


def country_of_days() -> dict:
    """Daily sales by prefecture summed to a national table of days (the evaluation of an event), with
    no population: nothing is averaged."""
    spec = prefectures_to_areas()
    first = D(2026, 5, 31)
    spend = geo_source("search_spend", "spend", prep.DAY, [first + i for i in range(50)], PREFECTURES[1:], lambda i, g: wave(i + g, 6.0, 5, 9))
    return {
        **spec,
        "sources": [spec["sources"][0], spend],
        "channels": [channel("search", spend="search_spend", kind="search")],
        "controls": [],
        "population": population([], []),
        "groups": [],
        "country": True,
        "daily": True,
    }


def one_area() -> dict:
    """Every prefecture put in one area: the national table of that area, its search impressions
    national beside a spend by prefecture."""
    spec = prefectures_to_areas()
    weeks = named(spec, "search_spend")["days"][::5]
    spec["sources"][2] = source("search_first", "media", prep.WEEK, weeks, [wave(i, 5000.0, 113, 301) for i in range(8)])
    spec["channels"][0]["media"] = ["search_first"]
    spec["controls"] = spec["controls"][:2]
    return {**spec, "groups": [[geo, "全国"] for geo in PREFECTURES]}


def national_sales() -> dict:
    """National sales with a spend by region summed to the country."""
    spec = country()
    weeks = named(spec, "sales")["days"][::3]
    spec["sources"][0] = source("sales", "kpi", prep.WEEK, weeks, [wave(i, 5000.0, 71, 211) for i in range(10)])
    return spec


def regions_put_together() -> dict:
    """Two of the regions put in one, each with a frequency of its own, the rows of the frequency in
    another order than those of the reach; the search spend lacks the third region."""
    spec = regions()
    frequency = named(spec, "video_frequency")
    of_region = {"南": 1.0, "北": 1.5, "__proto__": 2.25}
    frequency["values"] = [value * of_region[geo] for value, geo in zip(frequency["values"], frequency["geos"])]
    for field in ("days", "values", "geos"):
        frequency[field].reverse()
    return {**spec, "groups": [["北", "南"]]}


def country_with_reach() -> dict:
    """The same regions summed to the country, the reach and frequency with them."""
    return {**regions_put_together(), "groups": [], "country": True}


def national_spend() -> dict:
    """National spends beside media by region: impressions with a week of none that was paid for and a
    region never in them, its spend in two files, one from a week before the kept ones; and a video
    whose reach and frequency are by region."""
    spec = regions()
    monday = D(2026, 3, 2)
    spec["sources"][1:3] = [
        source("search_spend", "spend", prep.WEEK, [monday + 7 * i for i in range(-1, 10)], [wave(i, 300.0, 17, 41) for i in range(11)]),
        source("search_fees", "spend", prep.WEEK, [monday + 7 * i for i in range(3, 6)], [30.0, 0.0, 12.5]),
        geo_source("search_media", "media", prep.WEEK, [monday + 7 * i for i in range(10)], ["北", "南"], lambda i, g: 0.0 if i == 7 else wave(i + g, 5000.0 * (g + 1), 113, 301)),
        source("video_spend", "spend", prep.WEEK, [monday + 7 * i for i in range(10)], [0.0 if i == 2 else wave(i, 120.0, 13, 29) for i in range(10)]),
    ]
    spec["channels"][0] = channel("search", spend=["search_spend", "search_fees"], media="search_media", kind="search")
    return spec


def media_before_regional_sales() -> dict:
    """The regions with media before the sales: a search spend in one region from three weeks before,
    a reach and its frequency from two weeks before, a national TV from four, a national spend beside
    impressions by region from one, and a radio that ran only then."""
    spec = regions()
    monday = D(2026, 3, 2)
    before = [monday + 7 * i for i in range(-3, 0)]
    for name, weeks, value in (
        ("search_spend", before, lambda i, g: wave(i, 90.0, 17, 41)),
        ("video_reach", before[1:], lambda i, g: 0.0 if i == g else wave(i + g, 4200.0, 411, 901)),
        ("video_frequency", before[1:], lambda i, g: 0.0 if i == g else 2.0 + 0.5 * i),
        ("radio_spend", before, lambda i, g: 25.0),
    ):
        early = geo_source(name, "", prep.WEEK, weeks, REGIONS[:1] if name == "search_spend" else REGIONS, value)
        for field in ("days", "values", "geos"):
            named(spec, name)[field] = early[field] + named(spec, name)[field]
    tv = named(spec, "tv_spend")
    tv["days"] = [monday - 1 - 7 * i for i in range(4, 0, -1)] + tv["days"]
    tv["values"] = [wave(i, 650.0, 331, 97) for i in range(4)] + tv["values"]
    weeks = [monday + 7 * i for i in range(-1, 10)]
    spec["sources"] += [
        source("social_spend", "spend", prep.WEEK, weeks[1:], [wave(i, 60.0, 23, 31) for i in range(10)]),
        geo_source("social_media", "media", prep.WEEK, weeks, REGIONS, lambda i, g: wave(i + g, 700.0, 113, 301)),
    ]
    spec["channels"].append(channel("social", spend="social_spend", media="social_media"))
    return spec


def regional_searches() -> dict:
    """The regions with searches of their own from two weeks before the sales, two weeks of them with
    two rows a region, and national visits from five weeks before."""
    spec = regions()
    monday = D(2026, 3, 2)
    weeks = [monday + 7 * i for i in range(-2, 10)]
    searches = geo_source("searches", "mediator", prep.WEEK, weeks, REGIONS, lambda i, g: wave(2 * i + g, 400.0 * (g + 1), 61, 173))
    second = geo_source("searches", "mediator", prep.WEEK, weeks[3:5], REGIONS[:2], lambda i, g: 25.0 + i + g)
    for field in ("days", "values", "geos"):
        searches[field] += second[field]
    visits = source("visits", "mediator", prep.WEEK, [monday + 7 * i for i in range(-5, 10)], [wave(i, 6000.0, 411, 907) for i in range(15)])
    spec["sources"] += [searches, visits]
    return {**spec, "mediators": [mediator("searches"), mediator("visits", ["video", "tv"])]}


def country_with_searches() -> dict:
    """The same summed to the country."""
    return {**regional_searches(), "country": True}


def country_with_national_frequency() -> dict:
    """The reach of the regions summed to the country beside a frequency that is national already."""
    spec = country_with_reach()
    at = next(i for i, s in enumerate(spec["sources"]) if s["name"] == "video_frequency")
    weeks = [D(2026, 3, 2) + 7 * i for i in range(10)]
    spec["sources"][at] = source("video_frequency", "frequency", prep.WEEK, weeks, [1.25 + 0.5 * (i % 4) for i in range(10)])
    return spec


def two_reaches_of_a_frequency() -> dict:
    """Two channels whose reaches share one frequency, in regions that are not put together."""
    spec = regions()
    reach = {**copy.deepcopy(named(spec, "video_reach")), "name": "other_reach"}
    reach["values"] = [2.0 * value for value in reach["values"]]
    spec["sources"].append(reach)
    spec["channels"].append(channel("other", reach="other_reach", frequency="video_frequency"))
    return spec


def populations_of_a_country() -> dict:
    """The sales of two of 25 cities beside the populations of all: more rows ignored than are named."""
    cities = [f"市 {i}" for i in range(25)]
    weeks = [D(2026, 3, 2) + 7 * i for i in range(8)]
    return {
        "sources": [geo_source("sales", "kpi", prep.WEEK, weeks, [cities[3], cities[24]], lambda i, g: wave(3 * i + g, 900.0, 71, 211))],
        "channels": [],
        "controls": [],
        "intervals": [],
        "kpi_outcome": False,
        "population": population(cities, [1000.0 + i for i in range(25)]),
        "groups": [],
        "country": False,
    }


def without_geos() -> dict:
    """A project without a geo column: the table of `prepare`."""
    return {**weekly_sources(), "population": population([], []), "groups": [], "country": False}


def named(spec: dict, name: str) -> dict:
    return next(s for s in spec["sources"] if s["name"] == name)


def country_with_a_gap() -> dict:
    """The regions summed to the country, whose sales lack a region for a week and have a blank in
    another the week after: two weeks without a record."""
    spec = country()
    sales = named(spec, "sales")
    monday = sales["days"][0]
    sales["values"][next(i for i, (day, geo) in enumerate(zip(sales["days"], sales["geos"])) if (day, geo) == (monday + 28, "南"))] = None
    row = next(i for i, (day, geo) in enumerate(zip(sales["days"], sales["geos"])) if (day, geo) == (monday + 21, "北"))
    for field in ("days", "values", "geos"):
        del sales[field][row]
    return spec


GEO_TABLES = {
    "country_with_a_gap": country_with_a_gap,
    "regions": regions,
    "prefectures_to_areas": prefectures_to_areas,
    "country": country,
    "country_of_days": country_of_days,
    "one_area": one_area,
    "national_sales": national_sales,
    "regions_put_together": regions_put_together,
    "country_with_reach": country_with_reach,
    "national_spend": national_spend,
    "media_before_regional_sales": media_before_regional_sales,
    "regional_searches": regional_searches,
    "country_with_searches": country_with_searches,
    "country_with_national_frequency": country_with_national_frequency,
    "two_reaches_of_a_frequency": two_reaches_of_a_frequency,
    "populations_of_a_country": populations_of_a_country,
    "without_geos": without_geos,
}


def geo_errors() -> dict:
    """One spec for every way a table of geos can be refused, each a small change to a table above."""

    def changed(make, change) -> dict:
        spec = copy.deepcopy(make())
        change(spec)
        return spec

    def set_cell(name: str, field: str, row: int, value):
        return lambda spec: named(spec, name)[field].__setitem__(row, value)

    def make_daily(name: str):
        """Makes a source one of days, its first date a day later."""

        def change(spec: dict) -> None:
            s = named(spec, name)
            s["granularity"] = prep.DAY
            s["days"] = [day + (day == s["days"][0]) for day in s["days"]]

        return change

    def set_key(key: str, value):
        return lambda spec: spec.__setitem__(key, value)

    def keep_rows(name: str, keep):
        """Keeps the rows of a source for which `keep(day, geo)` holds."""

        def change(spec: dict) -> None:
            s = named(spec, name)
            rows = [i for i in range(len(s["days"])) if keep(s["days"][i], s["geos"][i])]
            for field in ("days", "values", "geos"):
                s[field] = [s[field][i] for i in rows]

        return change

    def repeat_row(name: str, row: int):
        def change(spec: dict) -> None:
            for field in ("days", "values", "geos"):
                named(spec, name)[field].append(named(spec, name)[field][row])

        return change

    def national(name: str):
        """Makes a source one without a geo column, its first region's rows."""

        def change(spec: dict) -> None:
            keep_rows(name, lambda day, geo: geo == "南")(spec)
            named(spec, name)["geos"] = None

        return change

    def set_population(row: int, value):
        return lambda spec: spec["population"]["values"].__setitem__(row, value)

    def many_geos(spec: dict) -> None:
        geos = [f"店舗{i}" for i in range(prep.MAX_GEOS + 1)]
        spec["sources"][0] = geo_source("sales", "kpi", prep.WEEK, [D(2026, 3, 2)], geos, lambda i, g: 1.0)
        keep_only_sales(spec)

    def too_many_names(spec: dict) -> None:
        geos = [f"店舗{i}" for i in range(prep.MAX_SPLIT_VALUES + 1)]
        spec["sources"][0] = geo_source("sales", "kpi", prep.WEEK, [D(2026, 3, 2)], geos, lambda i, g: 1.0)
        keep_only_sales(spec)
        spec["groups"] = [[geo, "全国"] for geo in geos]

    def keep_only_sales(spec: dict) -> None:
        spec["sources"] = spec["sources"][:1]
        spec["channels"], spec["controls"], spec["intervals"] = [], [], []

    def huge_sales(spec: dict) -> None:
        for row in (3, 4):
            named(spec, "sales")["values"][row] = 1.7e308

    def price_twice(spec: dict) -> None:
        spec["controls"].append(control("price"))

    def zero_spend(spec: dict) -> None:
        named(spec, "search_spend")["values"] = [0.0] * len(named(spec, "search_spend")["values"])
        named(spec, "radio_spend")["role"] = "media"
        named(spec, "radio_spend")["values"][5] = 1.0
        spec["channels"][0]["media"] = ["radio_spend"]
        del spec["channels"][3]

    def daily_model(spec: dict) -> None:
        spec["daily"] = True

    def twice_named(spec: dict) -> None:
        spec["sources"].append(copy.deepcopy(named(spec, "price")))

    def national_media(spec: dict) -> None:
        national("search_spend")(spec)
        named(spec, "search_spend")["role"] = "media"
        spec["channels"][0].update(media=["search_spend"], spend=["video_spend"])

    def constant_searches(spec: dict) -> None:
        s = named(spec, "searches")
        s["values"] = [500.0 + len(geo) if row < 36 else 0.0 for row, geo in enumerate(s["geos"])]

    def huge_searches(spec: dict) -> None:
        for row in (30, 31):
            named(spec, "searches")["values"][row] = 1.7e308

    def huge_exposures(spec: dict) -> None:
        for name in ("video_reach", "video_frequency"):
            named(spec, name)["values"][0] = 1e200

    monday = D(2026, 3, 2)
    last = monday + 63
    return {
        "a blank geo": ("blank_geo", changed(regions, set_cell("search_spend", "geos", 3, ""))),
        "a mapping to a blank": ("blank_geo", changed(prefectures_to_areas, set_key("groups", [["東京", ""]]))),
        "more geos than a model has": ("too_many_geos", changed(regions, many_geos)),
        "more geos than can be listed": ("too_many_geos", changed(regions, too_many_names)),
        "sales without a geo column": ("kpi_without_geo", changed(regions, national("sales"))),
        "a geo the sales do not have": ("unknown_geo", changed(regions, set_cell("search_spend", "geos", 3, "西"))),
        "prefectures no pair puts in an area": ("unknown_geo", changed(prefectures_to_areas, lambda spec: spec["sources"].__setitem__(0, {**spec["sources"][6], "name": "sales", "role": "kpi"}) or spec.__setitem__("groups", AREAS[:3]))),
        "a channel by region with a national reach": ("mixed_geo_channel", changed(regions, national("video_reach"))),
        "a blank population": ("bad_population", changed(regions, set_population(0, None))),
        "a population of 0": ("bad_population", changed(regions, set_population(2, 0.0))),
        "a geo named twice in the populations": ("bad_population", changed(regions, lambda spec: spec["population"]["geos"].__setitem__(1, "北") or set_population(1, 1.0)(spec))),
        "a population short": ("bad_population", changed(regions, lambda spec: spec["population"]["values"].pop())),
        "populations past the largest double": ("bad_population", changed(regions, lambda spec: set_population(0, 1.7e308)(spec) or set_population(2, 1.7e308)(spec))),
        "a geo without a population": ("missing_population", changed(regions, set_key("population", population(["北"], [1500.0])))),
        "a mean over geos without populations": ("missing_population", changed(country, set_key("population", population(["北", "南"], [1500.0, 2600.0])))),
        "a region that starts later": ("geo_periods_differ", changed(regions, keep_rows("sales", lambda day, geo: geo != "北" or day > monday))),
        "a region whose price ends earlier": ("geo_periods_differ", changed(regions, keep_rows("price", lambda day, geo: geo != "南" or day < last))),
        "two weeks missing in the sales of a region": ("missing_kpi", changed(regions, keep_rows("sales", lambda day, geo: geo != "北" or day not in (monday + 21, monday + 28)))),
        "a week a region lacks beside a gap of the country": ("missing_kpi", changed(country_with_a_gap, keep_rows("sales", lambda day, geo: geo != "北" or day != last))),
        "a week missing in the sales of a region": ("missing_kpi", changed(regions, keep_rows("sales", lambda day, geo: geo != "北" or day != monday + 21))),
        "a blank in the sales of a region": ("missing_kpi", changed(regions, set_cell("sales", "values", 7, None))),
        "a blank in one shop of a prefecture": ("missing_kpi", changed(prefectures_to_areas, set_cell("sales", "values", 300, None))),
        "a prefecture without sales on a day": ("missing_kpi", changed(prefectures_to_areas, keep_rows("sales", lambda day, geo: geo != "京都" or day != D(2026, 6, 10)))),
        "a region without sales in a week, to the country": ("missing_kpi", changed(country, keep_rows("sales", lambda day, geo: geo != "北" or day != last))),
        "a price that lacks a region": ("missing_control", changed(regions, keep_rows("price", lambda day, geo: geo != "北"))),
        "a prefecture without a temperature in a week": ("missing_control", changed(prefectures_to_areas, keep_rows("temperature", lambda day, geo: geo != "千葉" or day != D(2026, 6, 15)))),
        "two prices of a region and week": ("duplicate_date", changed(regions, repeat_row("price", 4))),
        "two reaches of a region and week": ("duplicate_date", changed(regions, repeat_row("video_reach", 4))),
        "a spend by region with national media": ("mixed_geo_channel", changed(regions, national_media)),
        "a national reach with a frequency by region, to the country": ("mixed_geo_channel", changed(country_with_reach, national("video_reach"))),
        "two reaches of a region and week, to the country": ("duplicate_date", changed(country_with_reach, repeat_row("video_reach", 4))),
        "two frequencies of a region and week put together": ("duplicate_date", changed(regions_put_together, repeat_row("video_frequency", 4))),
        "a frequency without a reach in one of two regions put together": ("reach_without_frequency", changed(regions_put_together, set_cell("video_reach", "values", 4, 0.0))),
        "a reach without a frequency in one region, to the country": ("reach_without_frequency", changed(country_with_reach, keep_rows("video_frequency", lambda day, geo: geo != "北" or day != monday))),
        "a negative frequency without a reach, to the country": ("negative", changed(country_with_reach, set_cell("video_frequency", "values", 10, -1.0))),
        "a negative reach without a frequency, to the country": ("negative", changed(country_with_reach, set_cell("video_reach", "values", 10, -1.0))),
        "a frequency by day with a reach by week, to the country": ("reach_finer_than_period", changed(country_with_reach, make_daily("video_frequency"))),
        "a frequency given with two reaches, to the country": ("bad_source", changed(two_reaches_of_a_frequency, set_key("country", True))),
        "a reach times frequency past the largest double": ("too_large", changed(national_spend, huge_exposures)),
        "a negative spend in a region": ("negative", changed(regions, set_cell("search_spend", "values", 5, -5.0))),
        "a frequency where a region has no reach": ("reach_without_frequency", changed(regions, set_cell("video_reach", "values", 4, 0.0))),
        "sales of two regions past the largest double": ("too_large", changed(regions, huge_sales)),
        "a frequency without a reach before the sales in one region": ("reach_without_frequency", changed(media_before_regional_sales, set_cell("video_reach", "values", 1, 0.0))),
        "a spend that is 0 in every region": ("spend_all_zero", changed(regions, zero_spend)),
        "a price that is a sum and a mean": ("bad_source", changed(regions, price_twice)),
        "a geo short in a source": ("bad_source", changed(regions, lambda spec: named(spec, "price")["geos"].pop())),
        "two sources of one name": ("bad_source", changed(regions, twice_named)),
        "searches that lack a region": ("missing_mediator", changed(regional_searches, keep_rows("searches", lambda day, geo: geo != "北"))),
        "a region without searches in a week, to the country": ("missing_mediator", changed(country_with_searches, keep_rows("searches", lambda day, geo: geo != "北" or day != monday))),
        "a blank in the searches of a region": ("missing_mediator", changed(regional_searches, set_cell("searches", "values", 7, None))),
        "negative searches in a region": ("negative", changed(regional_searches, set_cell("searches", "values", 7, -1.0))),
        "searches that never change in any region": ("constant_mediator", changed(regional_searches, constant_searches)),
        "searches of two regions past the largest double": ("too_large", changed(regional_searches, huge_searches)),
        "seven weeks of every region": ("too_few_periods", changed(regions, keep_rows("sales", lambda day, geo: day < monday + 49))),
        "a model of days with weekly regions": ("not_daily", changed(regions, daily_model)),
    }


def geo_lists() -> list[list[str]]:
    """Cells of a `geo` column, as `read_geos` lists them."""
    many = [f"市{i}" for i in range(prep.MAX_SPLIT_VALUES + 1)]
    return [["東京", "大阪", "東京", "__proto__", "大阪"], many[:-1], many, ["東京", ""], []]


def geo_splits() -> list[dict]:
    """Long rows, one per day, campaign and geo, as `split_geos` reads them."""
    day = D(2026, 4, 1)
    long = {
        "days": [day + 1, day, day, day + 1, day + 3, day, day + 3, day],
        "keys": ["検索", "検索", "動画", "検索", "動画", "検索", "SNS", "検索"],
        "geos": ["東京", "大阪", "大阪", "東京", "東京", "大阪", "大阪", "東京"],
        "values": [10.0, 4.0, 7.5, None, 2.0, 0.25, None, 1.0],
    }
    return [
        long,
        {**long, "groups": [["SNS", "動画"]]},
        {**long, "geos": ["東京", "", *long["geos"][2:]]},
        {**long, "keys": ["検索", "", *long["keys"][2:]]},
        {**long, "groups": [["SNS", ""]]},
        {
            "days": [day] * (prep.MAX_SPLIT_CHANNELS + 1),
            "keys": [f"campaign {i}" for i in range(prep.MAX_SPLIT_CHANNELS + 1)],
            "geos": ["東京"] * (prep.MAX_SPLIT_CHANNELS + 1),
            "values": [1.0] * (prep.MAX_SPLIT_CHANNELS + 1),
        },
    ]
