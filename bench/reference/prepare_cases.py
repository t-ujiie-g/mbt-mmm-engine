"""The inputs of bench/golden/prepare.json: invented sources, small enough to read, that between
them reach every rule of FORMATS.md "Data preparation". No random numbers: every value is a
formula of its row, so the file is the same wherever it is made.
"""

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
    """Weeks from weekly sources: a spend whose weeks start on Sunday is spread over days, a spend
    whose weeks start on Monday is used untouched, and a reach with its frequency is taken as it
    is. The volume of search queries is among the controls, so the search channel has no flag of
    its own; the search for the brand's name harvests demand; the KPI is marked as a count the
    channels report, so every channel takes `reported_kpi`."""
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
    """Several sources of one channel and role are summed: a search spend in two exports that
    share a week (reported in `overlap_days`), and impressions in two weekly files with a week
    between them, which is zero. Joined, they cover the days of all their files, so the kept
    periods are bounded by the TV spend alone."""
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


TABLES = {"daily_to_weeks": daily_to_weeks, "weekly_sources": weekly_sources, "months": months, "joined": joined, "days": days}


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
        "thirty blanks in the sales": ("missing_kpi", changed(daily_to_weeks, many_blanks)),
        "a week of sales past the largest double": ("too_large", changed(daily_to_weeks, huge_sales)),
        "a source of no rows": ("bad_source", changed(daily_to_weeks, no_rows)),
        "a source with a value short": ("bad_source", changed(daily_to_weeks, one_value_short)),
        "a source with a day before 1900": ("bad_source", changed(daily_to_weeks, before_1900)),
        "a control that is a spend": ("bad_source", changed(daily_to_weeks, set_field("price", "role", "spend"))),
        "impressions that are a spend": ("bad_channel", changed(daily_to_weeks, set_channel(0, "media", "radio_spend"))),
        "a source joined twice": ("bad_channel", changed(joined, set_channel(0, "spend", ["search_first", "search_first"]))),
        "a joined source of another role": ("bad_channel", changed(joined, set_channel(1, "media", ["social_first", "social_spend"]))),
        "two joined spends past the largest double": ("too_large", changed(joined, huge_joined)),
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
