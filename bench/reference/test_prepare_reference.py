"""Tests of prepare_reference.py: `python3 -m unittest` from this directory."""

from __future__ import annotations

import copy
import datetime as dt
import json
import unittest

import numpy as np

import dataset_files
import dataset_models
import goldens_text
import model_reference as model
import prepare_cases
import prepare_reference as prep
import reliability_reference as reliability
import synthetic
import synthetic_geo
from reference_testing import EPOCH, golden

D = prep.days_from_civil


def date(day: int) -> dt.date:
    return dt.date.fromordinal(day + EPOCH)


class Calendar(unittest.TestCase):
    def test_periods_start_on_mondays_and_first_days(self):
        for day in range(D(2023, 12, 20), D(2028, 3, 5)):
            monday = prep.week_start(day)
            self.assertEqual(date(monday).weekday(), 0)
            self.assertTrue(0 <= day - monday < 7)
            first = prep.month_start(day)
            self.assertEqual((date(first).day, date(first).month, date(first).year), (1, date(day).month, date(day).year))
            self.assertEqual(date(prep.next_month(first)).day, 1)
            self.assertEqual(date(prep.next_month(first) - 1).month, date(day).month)
        self.assertEqual(prep.period_end(D(2028, 2, 1), prep.MONTH) - D(2028, 2, 1), 29)
        self.assertEqual(prep.period_end(D(2026, 12, 1), prep.MONTH), D(2027, 1, 1))
        self.assertEqual(prep.period_end(5, prep.DAY), 6)
        self.assertEqual(prep.period_end(5, prep.WEEK), 12)
        thursday = D(2026, 1, 8)
        self.assertEqual(prep.period_start(thursday, prep.DAY), thursday)
        self.assertEqual(prep.period_start(thursday, prep.WEEK), D(2026, 1, 5))
        self.assertEqual(prep.period_start(thursday, prep.MONTH), D(2026, 1, 1))

    def test_period_starts_keeps_whole_periods_only(self):
        wednesday = D(2026, 1, 7)
        self.assertEqual(prep.period_starts(wednesday, wednesday + 75, prep.WEEK), [D(2026, 1, 12) + 7 * i for i in range(10)])
        monday = D(2026, 1, 5)
        self.assertEqual(prep.period_starts(monday, monday + 14, prep.WEEK), [monday, monday + 7])
        self.assertEqual(prep.period_starts(monday, monday + 13, prep.WEEK), [monday])
        self.assertEqual(prep.period_starts(monday + 1, monday + 7, prep.WEEK), [])
        self.assertEqual(prep.period_starts(D(2026, 1, 1), D(2026, 4, 1), prep.MONTH), [D(2026, m, 1) for m in (1, 2, 3)])
        self.assertEqual(prep.period_starts(D(2026, 1, 2), D(2026, 3, 31), prep.MONTH), [D(2026, 2, 1)])


class Sources(unittest.TestCase):
    def test_the_constants_are_the_documents(self):
        self.assertEqual((prep.MIN_PERIODS, prep.MAX_SPLIT_CHANNELS), (8, 50))
        self.assertEqual(prep.PERIODS_PER_YEAR, {"day": 365.25, "week": 365.25 / 7.0, "month": 12.0})
        self.assertEqual(prep.MIN_PERIODS, reliability.MIN_ACTIVE_PERIODS)
        self.assertEqual((prep.FIRST_DAY, prep.LAST_DAY), (D(1900, 1, 1), D(2200, 12, 31)))

    def test_the_period_is_the_coarsest_source_and_never_a_day(self):
        self.assertEqual(prep.model_period(["day", "day"]), "week")
        self.assertEqual(prep.model_period(["day", "week"]), "week")
        self.assertEqual(prep.model_period(["week", "month", "day"]), "month")
        self.assertEqual(prep.model_period([]), "week")

    def test_granularities_are_read_from_the_dates(self):
        want = ["day", "week", "day", "day", "day", "month", None, "day"]
        for case, expected in zip(prepare_cases.granularities(), want, strict=True):
            if expected is None:
                with self.assertRaises(prep.PrepareError) as raised:
                    prep.detect_granularity(case["kinds"], case["days"])
                self.assertEqual(raised.exception.kind, "mixed_dates")
            else:
                self.assertEqual(prep.detect_granularity(case["kinds"], case["days"]), expected)

    def test_split_values_lists_each_value_with_its_total(self):
        cases = prepare_cases.split_lists()
        self.assertEqual(prep.split_values(cases[0]["keys"], cases[0]["values"]), (["検索_ブランド", "GDN", "YouTube"], [1.5, 2.25, 4.0]))
        names, totals = prep.split_values(cases[1]["keys"], cases[1]["values"])
        self.assertEqual((len(names), set(totals)), (prep.MAX_SPLIT_VALUES, {2.0}))
        for case, kind in ((cases[2], "too_many_split_values"), (cases[3], "blank_split_value")):
            with self.assertRaises(prep.PrepareError) as raised:
                prep.split_values(case["keys"], case["values"])
            self.assertEqual(raised.exception.kind, kind)
        self.assertEqual(prep.split_values([], []), ([], []))
        with self.assertRaises(prep.PrepareError) as raised:
            prep.split_values(["a"], [])
        self.assertEqual(raised.exception.kind, "bad_source")
        self.assertEqual(prep.MAX_SPLIT_VALUES, 1000)

    def test_groups_put_several_values_in_one_channel(self):
        keys = ["検索_ブランド", "検索_一般", "GDN", "その他", "検索_ブランド"]
        groups = [("検索_ブランド", "Google 検索"), ("検索_一般", "Google 検索"), ("GDN", "Google ディスプレイ"), ("検索_ブランド", "二度目は使われない")]
        self.assertEqual(prep.group_keys(keys, groups), ["Google 検索", "Google 検索", "Google ディスプレイ", "その他", "Google 検索"])
        self.assertEqual(prep.group_keys(keys, []), keys)
        with self.assertRaises(prep.PrepareError) as raised:
            prep.group_keys(keys, [("GDN", "")])
        self.assertEqual(raised.exception.kind, "blank_split_value")
        case = prepare_cases.splits()[4]
        names, days, series = prep.split_sum(case["days"], prep.group_keys(case["keys"], case["groups"]), case["values"])
        self.assertEqual(names, ["Google 検索", "Google ディスプレイ", "その他"])
        self.assertEqual(sum(map(sum, series)), sum(v for v in case["values"] if v is not None))
        many = prepare_cases.splits()[5]
        names, _, series = prep.split_sum(many["days"], prep.group_keys(many["keys"], many["groups"]), many["values"])
        self.assertEqual((names, [sum(s) for s in series]), (["Google 検索", "Google ディスプレイ"], [30.0, 30.0]))

    def test_split_sums_rows_per_value_in_the_order_they_appear(self):
        cases = prepare_cases.splits()
        names, days, series = prep.split_sum(cases[0]["days"], cases[0]["keys"], cases[0]["values"])
        day = D(2026, 4, 1)
        self.assertEqual(names, ["検索", "動画", "SNS"])
        self.assertEqual(days, [day, day + 1, day + 3])
        self.assertEqual(series, [[4.25, 10.0, 0.0], [7.5, 0.0, 2.0], [0.0, 0.0, 1.0]])
        self.assertEqual(sum(map(sum, series)), sum(v for v in cases[0]["values"] if v is not None))
        for case, kind in ((cases[1], "blank_split_value"), (cases[2], "too_many_split_values")):
            with self.assertRaises(prep.PrepareError) as raised:
                prep.split_sum(case["days"], case["keys"], case["values"])
            self.assertEqual(raised.exception.kind, kind)
        self.assertEqual(len(prep.split_sum(cases[3]["days"], cases[3]["keys"], cases[3]["values"])[0]), prep.MAX_SPLIT_CHANNELS)

    def test_a_weekly_and_a_monthly_value_are_spread_over_their_days(self):
        sunday = D(2026, 2, 1)
        week = prepare_cases.source("s", "spend", prep.WEEK, [sunday, sunday + 14], [70.0, 7.0])
        first, days = prep.daily(week)
        self.assertEqual((first, len(days)), (sunday, 21))
        self.assertEqual(days, [10.0] * 7 + [0.0] * 7 + [1.0] * 7)
        month = prepare_cases.source("m", "spend", prep.MONTH, [D(2028, 2, 1), D(2028, 3, 1)], [58.0, None])
        first, days = prep.daily(month)
        self.assertEqual(days, [2.0] * 29 + [0.0] * 31)
        first, days = prep.daily(month, mean=True)
        self.assertEqual(days, [58.0] * 29 + [0.0] * 31)
        unordered = prepare_cases.source("d", "media", prep.DAY, [12, 10], [3.0, 1.0])
        self.assertEqual(prep.daily(unordered), (10, [1.0, 0.0, 3.0]))

    def test_sums_keep_the_total_of_the_days_they_cover(self):
        sunday = D(2026, 2, 1)
        week = prepare_cases.source("s", "spend", prep.WEEK, [sunday + 7 * i for i in range(12)], [100.0 + 3.0 * i for i in range(12)])
        starts = prep.period_starts(sunday, sunday + 84, prep.WEEK)
        self.assertEqual(len(starts), 11)
        values = prep.to_periods(week, starts, prep.WEEK)
        np.testing.assert_allclose(values[0], 100.0 * 6 / 7 + 103.0 / 7, rtol=1e-15)
        np.testing.assert_allclose(sum(values), sum(week["values"]) - 100.0 / 7 - 133.0 * 6 / 7, rtol=1e-14)
        months = prep.period_starts(sunday, sunday + 84, prep.MONTH)
        self.assertEqual(months, [D(2026, 2, 1), D(2026, 3, 1)])
        monthly = prep.to_periods(week, months, prep.MONTH)
        np.testing.assert_allclose(sum(monthly), sum(prep.daily(week)[1][: 28 + 31]), rtol=1e-14)

    def test_a_source_on_the_models_periods_is_not_touched(self):
        monday = D(2026, 3, 2)
        values = [0.1 * i + 1.0 / 3.0 for i in range(9)]
        week = prepare_cases.source("s", "spend", prep.WEEK, [monday + 7 * i for i in range(9)][::-1], values[::-1])
        starts = [monday + 7 * i for i in range(1, 8)]
        self.assertEqual(prep.to_periods(week, starts, prep.WEEK), values[1:8])
        gap = prepare_cases.source("s", "media", prep.WEEK, [monday, monday + 14], [5.0, None])
        self.assertEqual(prep.to_periods(gap, [monday, monday + 7, monday + 14], prep.WEEK), [5.0, 0.0, 0.0])
        mean = prepare_cases.source("c", "control", prep.DAY, [monday + i for i in range(14)], [float(i) for i in range(14)])
        self.assertEqual(prep.to_periods(mean, [monday, monday + 7], prep.WEEK, mean=True), [3.0, 10.0])
        self.assertEqual(prep.to_periods(mean, [monday, monday + 7], prep.WEEK), [21.0, 70.0])

    def test_daily_sums_are_the_sums_of_whole_weeks(self):
        dataset = synthetic.daily_2ch()
        days = [D(*map(int, d.split("-"))) for d in dataset["dates"]]
        table = np.column_stack([dataset["kpi"], dataset["spend"]])
        ours = prep.period_starts(days[0], days[-1] + 1, prep.WEEK)
        first = days.index(ours[0])
        self.assertEqual(ours, [days[first] + 7 * k for k in range(len(ours))])
        self.assertTrue(all(date(day).weekday() == 0 for day in ours))
        for column in range(table.shape[1]):
            source = prepare_cases.source("x", "spend", prep.DAY, days, table[:, column].tolist())
            weekly = table[first : first + 7 * len(ours), column].reshape(-1, 7).sum(axis=1)
            np.testing.assert_allclose(prep.to_periods(source, ours, prep.WEEK), weekly, rtol=1e-15)

    def test_a_period_entered_on_a_screen_is_the_share_of_days_it_covers(self):
        monday = D(2026, 2, 2)
        starts = [monday + 7 * i for i in range(3)]
        ranges = prep.interval_days("sale", [(monday + 9, monday + 12), (monday + 2, monday + 4), (monday + 4, monday + 8), (monday + 13, monday + 13)])
        self.assertEqual(ranges, [(monday + 2, monday + 13)])
        self.assertEqual(prep.interval_variable(ranges, starts, prep.WEEK), [5 / 7, 1.0, 0.0])
        self.assertEqual(prep.interval_days("x", [(5, 5), (8, 9)]), [(5, 5), (8, 9)])
        self.assertEqual(prep.interval_variable([(5, 5), (8, 9)], [4], prep.WEEK), [3 / 7])
        self.assertEqual(prep.interval_variable([(D(2026, 2, 10), D(2026, 3, 3))], [D(2026, 2, 1), D(2026, 3, 1)], prep.MONTH), [19 / 28, 3 / 31])
        with self.assertRaises(prep.PrepareError) as raised:
            prep.interval_days("sale", [(3, 2)])
        self.assertEqual((raised.exception.kind, raised.exception.source), ("bad_interval", "sale"))
        self.assertEqual(prep.interval_days("x", [(prep.FIRST_DAY, prep.LAST_DAY)]), [(prep.FIRST_DAY, prep.LAST_DAY)])
        for outside in [(prep.FIRST_DAY - 1, prep.FIRST_DAY), (prep.LAST_DAY, prep.LAST_DAY + 1)]:
            with self.assertRaises(prep.PrepareError) as raised:
                prep.interval_days("sale", [(5, 6), outside])
            self.assertEqual((raised.exception.kind, raised.exception.days), ("bad_interval", list(outside)))

    def test_check_source_names_the_days(self):
        monday = D(2026, 3, 2)
        kpi = prepare_cases.source("sales", "kpi", prep.WEEK, [monday, monday + 7, monday + 28, monday + 35], [1.0, None, 2.0, 3.0])
        with self.assertRaises(prep.PrepareError) as raised:
            prep.check_source(kpi)
        self.assertEqual((raised.exception.kind, raised.exception.days), ("missing_kpi", [monday + 7, monday + 14]))
        spend = dict(kpi, role="spend")
        prep.check_source(spend)
        spend["values"][3] = -0.5
        with self.assertRaises(prep.PrepareError) as raised:
            prep.check_source(spend)
        self.assertEqual((raised.exception.kind, raised.exception.days), ("negative", [monday + 35]))
        prep.check_source(dict(kpi, values=[1.0, -4.0, 2.0, 3.0], days=[monday + 7 * i for i in range(4)]))
        overlap = prepare_cases.source("s", "media", prep.WEEK, [monday, monday + 6], [1.0, 1.0])
        with self.assertRaises(prep.PrepareError) as raised:
            prep.check_source(overlap)
        self.assertEqual((raised.exception.kind, raised.exception.days), ("duplicate_date", [monday + 6]))

    def test_check_shape_refuses_lists_that_are_not_rows(self):
        monday = D(2026, 3, 2)
        good = prepare_cases.source("s", "spend", prep.WEEK, [monday, monday + 7], [1.0, None])
        prep.check_shape(good)
        prep.check_shape(dict(good, days=[prep.FIRST_DAY, prep.LAST_DAY]))
        cases = [
            (dict(good, days=[], values=[]), "bad_source", []),
            (dict(good, values=[1.0]), "bad_source", []),
            (dict(good, values=[1.0, 2.0, 3.0]), "bad_source", []),
            (dict(good, days=[prep.LAST_DAY + 1, prep.FIRST_DAY - 1]), "bad_source", [prep.LAST_DAY + 1, prep.FIRST_DAY - 1]),
            (dict(good, values=[float("inf"), 1.0]), "too_large", [monday]),
            (dict(good, values=[1.0, float("nan")]), "too_large", [monday + 7]),
        ]
        for source, kind, days in cases:
            with self.assertRaises(prep.PrepareError) as raised:
                prep.check_source(source)
            self.assertEqual((raised.exception.kind, raised.exception.source, raised.exception.days), (kind, "s", days))

    def test_an_error_carries_the_first_days_and_counts_all(self):
        error = prep.PrepareError("missing_kpi", "sales", list(range(prep.MAX_REPORTED_ROWS + 5)))
        self.assertEqual((error.days, error.count), (list(range(prep.MAX_REPORTED_ROWS)), prep.MAX_REPORTED_ROWS + 5))
        self.assertEqual((prep.PrepareError("no_kpi").days, prep.PrepareError("no_kpi").count), ([], 0))

    def test_split_refuses_lists_of_different_lengths(self):
        for days, keys, values in [([1, 2], ["a"], [1.0, 2.0]), ([1], ["a"], [1.0, 2.0])]:
            with self.assertRaises(prep.PrepareError) as raised:
                prep.split_sum(days, keys, values)
            self.assertEqual(raised.exception.kind, "bad_source")


class Tables(unittest.TestCase):
    def test_a_model_of_days_keeps_every_day(self):
        spec = prepare_cases.days()
        table = prep.prepare(spec)
        first = D(2026, 1, 7)
        self.assertEqual((table["period"], table["periods_per_year"]), ("day", 365.25))
        self.assertEqual(table["starts"], [first + i for i in range(75)])
        self.assertEqual(set(table["dropped_days"].values()), {0})
        self.assertEqual(table["spread"], [])
        self.assertEqual(table["kpi"], spec["sources"][0]["values"])
        # The weeks of the same sources sum the same days.
        weeks = prep.prepare(prepare_cases.daily_to_weeks())
        offset = weeks["starts"][0] - first
        self.assertAlmostEqual(sum(table["kpi"][offset : offset + 7]), weeks["kpi"][0], delta=1e-9)

    def test_a_model_of_days_refuses_a_source_that_is_not_daily(self):
        with self.assertRaises(prep.PrepareError) as raised:
            prep.prepare({**prepare_cases.weekly_sources(), "daily": True})
        self.assertEqual(raised.exception.kind, "not_daily")

    def test_daily_sources_become_whole_weeks(self):
        spec = prepare_cases.daily_to_weeks()
        table = prep.prepare(spec)
        first = D(2026, 1, 12)
        self.assertEqual((table["period"], table["periods_per_year"]), ("week", 365.25 / 7.0))
        self.assertEqual(table["starts"], [first + 7 * i for i in range(10)])
        self.assertEqual(set(table["dropped_days"].values()), {5})
        sales = spec["sources"][0]
        self.assertEqual(table["kpi"][0], sum(sales["values"][5:12]))
        np.testing.assert_allclose(sum(table["kpi"]), sum(sales["values"][5:75]), rtol=1e-14)
        self.assertEqual([c["name"] for c in table["channels"]], ["tv", "search", "site"])
        self.assertEqual(table["left_out"], ["radio"])
        tv, search, site = table["channels"]
        self.assertEqual((tv["variable"], tv["effect"], tv["flags"]), ("media", "roi", []))
        self.assertEqual(tv["delivery_without_spend"], [first + 14])
        self.assertEqual(tv["spend"][2], 0.0)
        self.assertTrue(tv["media"][2] > 0.0)
        self.assertEqual(tv["spend_without_delivery"], [])
        kept = [(d, v) for d, v in zip(spec["sources"][1]["days"], spec["sources"][1]["values"]) if first <= d < first + 70 and v is not None]
        np.testing.assert_allclose(sum(tv["spend"]), sum(v for _, v in kept), rtol=1e-14)
        self.assertEqual((search["effect"], search["flags"]), ("roi", ["no_search_volume"]))
        self.assertEqual(search["media"], search["spend"])
        self.assertEqual((site["effect"], site["flags"], site["spend"]), ("share", ["reported_outcome", "demand_harvesting"], [0.0] * 10))
        self.assertEqual(site["delivery_without_spend"], [])
        price, flyers, sale = table["controls"]
        self.assertEqual((price["name"], flyers["name"], sale["name"]), ("price", "flyers", "sale"))
        np.testing.assert_allclose(price["values"][0], sum(spec["sources"][6]["values"][5:12]) / 7, rtol=1e-15)
        self.assertEqual(flyers["values"][0], 1.0)
        self.assertEqual(sale["values"], [0.0, 0.0, 0.0, 5 / 7, 6 / 7, 0.0, 0.0, 1 / 7, 0.0, 0.0])
        self.assertEqual(table["spread"], [])
        self.assertTrue(all(c["frequency"] is None for c in table["channels"]))

    def test_weekly_sources_are_spread_or_taken_as_they_are(self):
        spec = prepare_cases.weekly_sources()
        table = prep.prepare(spec)
        monday = D(2026, 3, 2)
        self.assertEqual(table["starts"], [monday + 7 * i for i in range(20)])
        self.assertEqual(table["spread"], ["tv_spend"])
        self.assertEqual(table["dropped_days"]["sales"], 3)
        self.assertEqual(table["dropped_days"]["tv_spend"], 7)
        tv, video, search = table["channels"]
        sunday_weeks = spec["sources"][1]["values"]
        np.testing.assert_allclose(tv["spend"][0], sunday_weeks[0] * 6 / 7 + sunday_weeks[1] / 7, rtol=1e-15)
        self.assertEqual(video["variable"], "reach_frequency")
        self.assertEqual(video["spend"], spec["sources"][2]["values"])
        self.assertEqual(video["media"][9], 0.0)
        self.assertEqual(video["frequency"][9], 0.0)
        self.assertEqual(video["spend_without_delivery"], [monday + 63])
        self.assertEqual(video["delivery_without_spend"], [])
        self.assertEqual([f > 0.0 for f in video["frequency"]], [r > 0.0 for r in video["media"]])
        self.assertEqual(search["flags"], ["demand_harvesting", "reported_kpi"])
        self.assertTrue(all("reported_kpi" in c["flags"] for c in table["channels"]))
        self.assertEqual(table["controls"][0]["values"], spec["sources"][6]["values"])

    def test_a_monthly_source_makes_the_model_monthly(self):
        spec = prepare_cases.months()
        table = prep.prepare(spec)
        self.assertEqual((table["period"], table["periods_per_year"]), ("month", 12.0))
        self.assertEqual(table["starts"], [D(2026, m, 1) for m in range(2, 12)])
        printed, social = table["channels"]
        self.assertEqual(printed["spend"], spec["sources"][1]["values"][1:11])
        self.assertEqual(social["media"], spec["sources"][3]["values"][:10])
        self.assertEqual((social["effect"], social["spend"]), ("share", [0.0] * 10))
        copies = spec["sources"][2]
        first, per_day = prep.daily(copies)
        february = D(2026, 2, 1)
        np.testing.assert_allclose(printed["media"][0], sum(per_day[february - first : february - first + 28]), rtol=1e-14)
        self.assertEqual(table["spread"], ["print_copies"])
        temperature, stores, campaign = table["controls"]
        sales_first = D(2026, 1, 10)
        np.testing.assert_allclose(temperature["values"][0], sum(spec["sources"][4]["values"][february - sales_first :][:28]) / 28, rtol=1e-14)
        self.assertEqual(stores["values"], spec["sources"][5]["values"][1:11])
        self.assertEqual(campaign["values"][3:6], [12 / 31, 1.0, 10 / 31])
        self.assertEqual(table["dropped_days"]["sales"], 22 + 20)

    def test_the_model_can_be_built_from_a_table(self):
        for name, make in prepare_cases.TABLES.items():
            table = prep.prepare(make())
            n = len(table["starts"])
            spend = np.column_stack([c["spend"] for c in table["channels"]])
            media = np.column_stack([c["media"] for c in table["channels"]])
            frequency = np.column_stack([c["frequency"] or [0.0] * n for c in table["channels"]])
            specs = [{"variable": c["variable"], "effect": c["effect"]} for c in table["channels"]]
            config = model.default_config(n, table["periods_per_year"])
            controls = {c["name"]: np.array(c["values"]) for c in table["controls"]}
            base, _ = dataset_models.base_design({"config": config, "dates": table["starts"], "controls": controls})
            data = model.build_model_data(np.array(table["kpi"]), spend, base, min(config["max_lag"], n), specs, media, frequency, recorded=np.array(table["recorded"]))
            value, grad = model.logp_and_grad(model.quick_start(data), data)
            self.assertTrue(np.isfinite(value) and np.all(np.isfinite(grad)), name)

    def test_mediators_are_prepared_as_the_sales_with_their_history(self):
        spec = prepare_cases.searches_and_visits()
        table = prep.prepare(spec)
        searches, visits = table["mediators"]
        weeks, by_day = [next(s["values"] for s in spec["sources"] if s["name"] == name) for name in ("searches", "visits")]
        self.assertEqual((searches["history"], searches["values"]), (weeks[:6], weeks[6:]))
        # Its file starts on a Saturday: the first whole week is the third before the sales.
        self.assertEqual(visits["history"], [0.0] * 3 + [sum(by_day[2 + 7 * i : 9 + 7 * i]) for i in range(3)])
        self.assertEqual({len(c["media_history"]) for c in table["channels"]}, {6})
        # The channel left out is off the list; the default is every channel but the search for the brand.
        self.assertEqual((searches["moved_by"], visits["moved_by"]), (["tv", "video"], ["tv", "video", "posts"]))
        without = prep.prepare({**spec, "mediators": []})
        self.assertEqual(without["mediators"], [])
        self.assertEqual([c["media_history"][-4:] for c in table["channels"]], [c["media_history"][-4:] for c in without["channels"]])

    def test_every_refusal_has_its_kind(self):
        cases = prepare_cases.errors()
        for name, (kind, spec) in cases.items():
            with self.assertRaises(prep.PrepareError, msg=name) as raised:
                prep.prepare(spec)
            self.assertEqual(raised.exception.kind, kind, name)
        self.assertEqual({kind for kind, _ in cases.values()} | {"mixed_dates", "blank_split_value", "too_many_split_values"}, set(prep.KINDS))

    def test_refusals_name_what_to_fix(self):
        cases = prepare_cases.errors()

        def refusal(name: str) -> prep.PrepareError:
            with self.assertRaises(prep.PrepareError) as raised:
                prep.prepare(cases[name][1])
            return raised.exception

        first = D(2026, 1, 7)
        self.assertEqual((refusal("a blank in the sales").source, refusal("a blank in the sales").days), ("sales", [first + 20]))
        self.assertEqual(refusal("a day missing in the sales").days, [first + 33])
        self.assertEqual(refusal("two rows of one day").source, "price")
        self.assertEqual(refusal("a negative spend").days, [first + 12])
        self.assertEqual(refusal("a frequency where the reach is blank").days, [D(2026, 3, 2) + 63])
        self.assertEqual(refusal("a spend that is always 0 beside impressions").source, "search")
        self.assertEqual(refusal("a reach whose weeks start on Wednesday").days[0], D(2026, 3, 4))
        many = refusal("more blanks than are named")
        self.assertEqual((many.days, many.count), ([first + row for row in [*range(21, 33), *range(40, 48)]], 24))
        self.assertEqual((refusal("a week of sales past the largest double").source, refusal("a week of sales past the largest double").days), ("sales", [D(2026, 1, 19)]))
        self.assertEqual((refusal("a source of no rows").source, refusal("a source with a value short").source), ("price", "tv_spend"))
        self.assertEqual(refusal("a source with a day before 1900").days, [prep.FIRST_DAY - 1])
        self.assertEqual(refusal("a control that is a spend").source, "price")
        self.assertEqual(refusal("impressions that are a spend").source, "tv")
        self.assertEqual(refusal("a period that ends after 2200").days, [D(2026, 2, 10), prep.LAST_DAY + 1])

    def test_sources_of_one_channel_are_summed(self):
        spec = prepare_cases.joined()
        table = prep.prepare(spec)
        monday = D(2026, 6, 1)
        self.assertEqual(table["starts"], [monday + 7 * i for i in range(1, 11)])
        search, social, tv = table["channels"]
        first = prep.to_periods(spec["sources"][1], table["starts"], prep.WEEK)
        second = prep.to_periods(spec["sources"][2], table["starts"], prep.WEEK)
        self.assertEqual(search["spend"], [a + b for a, b in zip(first, second)])
        self.assertEqual(second[:4], [0.0] * 4)
        self.assertEqual(first[6:], [0.0] * 4)
        self.assertEqual(social["media"][4], 0.0)
        self.assertEqual(social["spend_without_delivery"], [monday + 35])
        self.assertEqual(social["media"][:4], spec["sources"][4]["values"][1:5])
        self.assertEqual(social["media"][5:], spec["sources"][5]["values"][:5])
        self.assertEqual(table["overlap_days"], [{"channel": "search", "role": "spend", "days": 7}])
        self.assertEqual(table["dropped_days"]["search_second"], 7)
        self.assertEqual(tv["effect"], "roi")

    def test_media_before_the_kept_weeks_is_the_history_of_its_channel(self):
        spec = prepare_cases.media_before_sales()
        table = prep.prepare(spec)
        by_name = {source["name"]: source for source in spec["sources"]}
        tv, search, video, posts = table["channels"]
        self.assertEqual(table["starts"][0], D(2026, 3, 2))
        self.assertEqual(tv["media_history"], [x or 0.0 for x in by_name["tv_impressions"]["values"][:5]])
        self.assertEqual(len(tv["spend"]), 10)
        # The file by day starts on a Wednesday: that week is not whole, and the week after it is the first.
        by_day = by_name["search_daily"]["values"]
        self.assertEqual(search["media_history"][:2], [sum(by_day[5:12]), sum(by_day[12:19])])
        self.assertEqual(search["media_history"][3], sum(by_day[26:33]) + by_name["search_spend"]["values"][0])
        # Two weeks have both a reach and a frequency.
        self.assertEqual(video["media_history"], [0.0] * 3 + [by_name["video_reach"]["values"][2], 0.0])
        self.assertEqual(video["frequency_history"], [0.0] * 3 + [1.5, 0.0])
        self.assertEqual((posts["media_history"], posts["frequency_history"]), ([0.0] * 5, None))
        self.assertEqual(table["left_out"], ["press"])
        dropped = {"tv_spend": 7, "search_daily": 5, "video_reach": 14, "press_spend": 21, "price": 14}
        self.assertEqual(table["dropped_days"], {name: dropped.get(name, 0) for name in by_name})

    def test_no_media_before_the_kept_weeks_gives_an_empty_history(self):
        for channel in prep.prepare(prepare_cases.weekly_sources())["channels"]:
            self.assertEqual(channel["media_history"], [])
            self.assertEqual(channel["frequency_history"], None if channel["frequency"] is None else [])

    def test_a_joined_sum_past_the_largest_double_names_the_channel(self):
        with self.assertRaises(prep.PrepareError) as raised:
            prep.prepare(prepare_cases.errors()["two joined spends past the largest double"][1])
        refusal = raised.exception
        self.assertEqual((refusal.source, refusal.days), ("search", [D(2026, 6, 1) + 35]))

    def test_overlap_days_count_each_day_once(self):
        a = prepare_cases.source("a", "spend", prep.DAY, [10, 11, 12], [1.0, 1.0, 1.0])
        b = prepare_cases.source("b", "spend", prep.WEEK, [7], [7.0])
        self.assertEqual(prep.overlap_days([a, b, a]), 3)
        self.assertEqual(prep.overlap_days([a]), 0)
        self.assertEqual(prep.overlap_days([]), 0)

    def test_a_source_used_twice_is_spread_once(self):
        spec = prepare_cases.weekly_sources()
        spread = prep.prepare(spec)["spread"]
        spec["channels"].append(prepare_cases.channel("again", spend=spec["channels"][0]["spend"]))
        self.assertEqual(prep.prepare(spec)["spread"], spread)

    def test_eight_periods_are_enough_and_seven_are_not(self):
        monday = D(2026, 3, 2)

        def spec(days: int) -> dict:
            values = [float(i % 5) for i in range(days)]
            return {
                "sources": [
                    prepare_cases.source("sales", "kpi", prep.DAY, [monday + i for i in range(days)], values),
                    prepare_cases.source("spend", "spend", prep.DAY, [monday + i for i in range(days)], values),
                ],
                "channels": [prepare_cases.channel("a", spend="spend")],
                "controls": [],
                "intervals": [],
                "kpi_outcome": False,
            }

        self.assertEqual(len(prep.prepare(spec(56))["starts"]), 8)
        with self.assertRaises(prep.PrepareError) as raised:
            prep.prepare(spec(55))
        self.assertEqual(raised.exception.kind, "too_few_periods")
        apart = spec(56)
        apart["sources"][1]["days"] = [day + 400 for day in apart["sources"][1]["days"]]
        with self.assertRaises(prep.PrepareError) as raised:
            prep.prepare(apart)
        self.assertEqual(raised.exception.kind, "too_few_periods")

    def test_preparing_changes_nothing_it_was_given(self):
        for make in prepare_cases.TABLES.values():
            spec = make()
            before = copy.deepcopy(spec)
            prep.prepare(spec)
            self.assertEqual(spec, before)


def rows_of(source: dict) -> dict:
    """The cells of a source by day and geo, rows of one day and geo in a list."""
    rows: dict = {}
    for day, geo, value in zip(source["days"], source["geos"], source["values"]):
        rows.setdefault((day, geo), []).append(value)
    return rows


class Geography(unittest.TestCase):
    """prepare_geo against FORMATS.md "Geography", with NumPy sums written apart from it."""

    def test_the_series_of_a_geo_model_are_the_rows_of_each_geo_in_layout_order(self):
        spec = prepare_cases.regions()
        made = prep.prepare_geo(spec)
        table = made["table"]
        geos, starts = made["geos"], table["starts"]
        self.assertEqual(geos, prepare_cases.REGIONS)
        self.assertEqual(made["population"], [2600.0, 1500.0, 700.0])
        self.assertEqual((made["ignored_population"], made["ignored_population_count"]), (["全国"], 1))

        def by_geo(name: str) -> np.ndarray:
            rows = rows_of(prepare_cases.named(spec, name))
            return np.array([sum(v or 0.0 for v in rows.get((day, geo), [])) for geo in geos for day in starts])

        self.assertEqual(table["kpi"], by_geo("sales").tolist())
        search, video, tv = table["channels"]
        self.assertEqual(search["spend"], by_geo("search_spend").tolist())
        self.assertEqual(search["spend"][-10:], [0.0] * 10)
        self.assertEqual((video["media"], video["frequency"]), (by_geo("video_reach").tolist(), by_geo("video_frequency").tolist()))
        self.assertEqual(table["controls"][0]["values"], by_geo("price").tolist())
        # A national channel keeps one value a period and says so; its weeks from Sunday are spread.
        self.assertEqual(len(tv["spend"]), len(starts))
        self.assertEqual(made["national_only"], [2])
        self.assertEqual(table["spread"], ["tv_spend"])
        self.assertEqual([len(c["values"]) for c in table["controls"]], [30, 10, 10])
        self.assertEqual(table["left_out"], ["radio"])
        # Reports read the sum over the geos: week 2 has reach and no spend in any of them.
        self.assertEqual(video["delivery_without_spend"], [starts[2]])

    def test_the_populations_ignored_are_named_up_to_a_limit_and_counted(self):
        spec = prepare_cases.populations_of_a_country()
        cities = spec["population"]["geos"]
        others = [city for city in cities if city not in (cities[3], cities[24])]
        made = prep.prepare_geo(spec)
        self.assertEqual(made["geos"], [cities[3], cities[24]])
        self.assertEqual((made["ignored_population"], made["ignored_population_count"]), (others[: prep.MAX_REPORTED_ROWS], 23))
        # The table of the country reads the populations for a mean over geos, and reports the same way.
        price = prepare_cases.geo_source("price", "control", prep.WEEK, sorted(set(spec["sources"][0]["days"])), made["geos"], lambda i, g: 100.0 + g)
        averaged = {**spec, "sources": [*spec["sources"], price], "controls": [prepare_cases.control("price", mean=True)], "country": True}
        made = prep.prepare_geo(averaged)
        self.assertEqual((made["geos"], made["ignored_population"], made["ignored_population_count"]), ([], others[: prep.MAX_REPORTED_ROWS], 23))

    def test_prefectures_are_put_in_areas(self):
        spec = prepare_cases.prefectures_to_areas()
        made = prep.prepare_geo(spec)
        table, starts = made["table"], made["table"]["starts"]
        kansai, kanto = ["大阪", "京都", "兵庫"], ["東京", "千葉"]
        self.assertEqual(made["geos"], ["近畿", "関東"])
        # 奈良 is not in the sales, but it is in the area.
        self.assertEqual(made["population"], [8800.0 + 1300.0 + 2500.0 + 5400.0, 14000.0 + 6300.0])
        self.assertEqual(made["ignored_population"], ["沖縄"])

        def summed(name: str, days_per_row: int) -> list[float]:
            rows = rows_of(prepare_cases.named(spec, name))
            return [
                sum(v or 0.0 for geo in area for day in range(start, start + 7, days_per_row) for v in rows.get((day, geo), []))
                for area in (kansai, kanto)
                for start in starts
            ]

        np.testing.assert_allclose(table["kpi"], summed("sales", 1), rtol=1e-13)
        media = np.add(summed("search_first", 7), summed("search_second", 7))
        np.testing.assert_allclose(table["channels"][0]["media"], media, rtol=1e-13)
        temperature, flyers, index = (c["values"] for c in table["controls"])
        np.testing.assert_allclose(flyers, summed("flyers", 7), rtol=1e-13)
        people = {"大阪": 8800.0, "京都": 2500.0, "兵庫": 5400.0, "東京": 14000.0, "千葉": 6300.0}
        rows = rows_of(prepare_cases.named(spec, "temperature"))
        want = [np.average([rows[(day, geo)][0] for geo in area], weights=[people[geo] for geo in area]) for area in (kansai, kanto) for day in starts]
        np.testing.assert_allclose(temperature, want, rtol=1e-13)
        # Given by area already: each value as in the file.
        self.assertEqual(index, [rows_of(prepare_cases.named(spec, "index"))[(day, area)][0] for area in ("近畿", "関東") for day in starts])

    def test_the_country_is_the_sum_of_the_geo_model(self):
        spec = prepare_cases.regions()
        spec["channels"] = [c for c in spec["channels"] if c["name"] != "video"]
        geo = prep.prepare_geo(spec)
        made = prep.prepare_geo({**spec, "country": True})
        self.assertEqual((made["geos"], made["population"]), ([], []))
        table = made["table"]
        rows = lambda values: np.reshape(values, (3, -1))  # noqa: E731
        np.testing.assert_allclose(table["kpi"], rows(geo["table"]["kpi"]).sum(axis=0), rtol=1e-13)
        np.testing.assert_allclose(table["channels"][0]["spend"], rows(geo["table"]["channels"][0]["spend"]).sum(axis=0), rtol=1e-13)
        price = np.average(rows(geo["table"]["controls"][0]["values"]), axis=0, weights=geo["population"])
        np.testing.assert_allclose(table["controls"][0]["values"], price, rtol=1e-13)
        self.assertEqual(table["channels"][1]["spend"], geo["table"]["channels"][1]["spend"])
        for key in ("starts", "left_out", "dropped_days", "spread", "overlap_days"):
            self.assertEqual(table[key], geo["table"][key], key)
        self.assertEqual([c["flags"] for c in table["channels"]], [c["flags"] for c in geo["table"]["channels"]])
        # Only a channel of a geo model is national_only.
        self.assertEqual((geo["national_only"], made["national_only"]), ([1], []))

    def test_a_national_spend_follows_the_media_of_the_geos(self):
        spec = prepare_cases.national_spend()
        made = prep.prepare_geo(spec)
        country = prep.prepare_geo({**spec, "country": True})["table"]
        table, starts = made["table"], made["table"]["starts"]
        self.assertEqual(made["national_only"], [2])
        self.assertEqual(made["absent_geos"], [{"source": "search_media", "geos": ["__proto__"]}])
        search, video = table["channels"][:2]
        for channel, units, national in (
            (search, np.array(search["media"]), country["channels"][0]),
            (video, np.multiply(video["media"], video["frequency"]), country["channels"][1]),
        ):
            spend, units = np.reshape(channel["spend"], (3, -1)), np.reshape(units, (3, -1))
            # In every period the spend of the country's table, at one cost per media unit.
            np.testing.assert_allclose(spend.sum(axis=0), national["spend"], rtol=1e-13)
            reached = units.sum(axis=0) > 0.0
            cost = np.array(national["spend"])[reached] / units.sum(axis=0)[reached]
            np.testing.assert_allclose(spend[:, reached], units[:, reached] * cost, rtol=1e-13)
            self.assertGreater(cost.max(), 1.02 * cost.min())
            for key in ("delivery_without_spend", "spend_without_delivery"):
                self.assertEqual(channel[key], national[key])
        # The week paid for without media goes by the media of all weeks, none to the region without.
        self.assertEqual(search["spend_without_delivery"], [starts[7]])
        media = np.reshape(search["media"], (3, -1)).sum(axis=1)
        week = np.reshape(search["spend"], (3, -1))[:, 7]
        self.assertGreater(week.sum(), 0.0)
        np.testing.assert_allclose(week, week.sum() * media / media.sum(), rtol=1e-13)

    def test_media_before_the_kept_weeks_is_the_history_of_each_geo(self):
        made = prep.prepare_geo(prepare_cases.media_before_regional_sales())
        table = made["table"]
        search, video, tv, social = table["channels"]
        self.assertEqual([len(channel["media_history"]) for channel in table["channels"]], [12, 12, 4, 12])
        self.assertEqual(search["media_history"], [0.0, 90.0, 107.0, 124.0] + [0.0] * 8)
        self.assertEqual([x > 0.0 for x in video["media_history"]], [f > 0.0 for f in video["frequency_history"]])
        self.assertEqual(social["media_history"], [0.0, 0.0, 0.0, 700.0, 0.0, 0.0, 0.0, 813.0, 0.0, 0.0, 0.0, 926.0])
        self.assertEqual(table["left_out"], ["radio"])
        self.assertEqual({name: days for name, days in table["dropped_days"].items() if days}, {"tv_spend": 7, "radio_spend": 21})
        # The country's table of the same sources has the sum over the geos.
        country = prep.prepare_geo({**prepare_cases.media_before_regional_sales(), "country": True})["table"]["channels"]
        for channel, whole in ((search, country[0]), (social, country[3])):
            np.testing.assert_allclose(np.reshape(channel["media_history"], (3, 4)).sum(axis=0), whole["media_history"], rtol=1e-13)

    def test_a_national_spend_without_media_in_any_geo_is_left_out(self):
        spec = prepare_cases.national_spend()
        media = prepare_cases.named(spec, "search_media")
        media["values"] = [0.0] * len(media["values"])
        self.assertEqual(prep.prepare_geo(spec)["table"]["left_out"], ["search", "radio"])

    def test_a_national_frequency_stays_beside_a_reach_put_to_the_country(self):
        spec = prepare_cases.country_with_national_frequency()
        video = prep.prepare_geo(spec)["table"]["channels"][1]
        self.assertEqual(video["frequency"], prepare_cases.named(spec, "video_frequency")["values"])
        reach = prep.prepare_geo(prepare_cases.country_with_reach())["table"]["channels"][1]["media"]
        self.assertEqual(video["media"], reach)

    def test_two_reaches_share_a_frequency_where_no_geos_are_put_together(self):
        table = prep.prepare_geo(prepare_cases.two_reaches_of_a_frequency())["table"]
        video, other = table["channels"][1], table["channels"][-1]
        self.assertEqual((video["name"], other["name"]), ("video", "other"))
        self.assertEqual(other["frequency"], video["frequency"])
        self.assertEqual(other["media"], [2.0 * value for value in video["media"]])

    def test_reach_and_frequency_over_geos_keep_the_exposures(self):
        spec = prepare_cases.regions_put_together()
        geos = prep.prepare_geo({**spec, "groups": []})
        areas = prep.prepare_geo(spec)
        country = prep.prepare_geo(prepare_cases.country_with_reach())
        rows = lambda made, key: np.reshape(made["table"]["channels"][1][key], (max(len(made["geos"]), 1), -1))  # noqa: E731
        reach, exposures = rows(geos, "media"), rows(geos, "media") * rows(geos, "frequency")
        for made, members in ((areas, [[0, 1], [2]]), (country, [[0, 1, 2]])):
            want = np.array([reach[m].sum(axis=0) for m in members])
            np.testing.assert_allclose(rows(made, "media"), want, rtol=1e-13)
            np.testing.assert_allclose(rows(made, "media") * rows(made, "frequency"), [exposures[m].sum(axis=0) for m in members], rtol=1e-13)
            np.testing.assert_array_equal(rows(made, "frequency") > 0.0, want > 0.0)
        # The region that is put with no other keeps its rows.
        self.assertEqual(rows(areas, "frequency")[1].tolist(), rows(geos, "frequency")[2].tolist())

    def test_the_geos_a_source_lacks_are_reported_after_the_mapping(self):
        lacking = [{"source": "search_spend", "geos": ["__proto__"]}]
        for make in (prepare_cases.regions, prepare_cases.regions_put_together, prepare_cases.country):
            self.assertEqual(prep.prepare_geo(make())["absent_geos"], lacking)
        spec = {**prepare_cases.regions(), "groups": [["__proto__", "北"]]}
        self.assertEqual(prep.prepare_geo(spec)["absent_geos"], [])
        # Without geos in the sales there is nothing to compare with.
        self.assertEqual(prep.prepare_geo(prepare_cases.national_sales())["absent_geos"], [])

    def test_a_frequency_of_one_geo_a_file_is_not_joined(self):
        spec = prepare_cases.regions_put_together()
        for name in ("video_reach", "video_frequency"):
            source = prepare_cases.named(spec, name)
            kept = [i for i, geo in enumerate(source["geos"]) if geo != "北"]
            for field in ("days", "values", "geos"):
                source[field] = [source[field][i] for i in kept]
        frequency = prepare_cases.named(spec, "video_frequency")
        frequency["geos"] = ["北" if geo == "南" else geo for geo in frequency["geos"]]
        made = prep.prepare_geo(spec)
        video = made["table"]["channels"][1]
        by_day = {day: value for day, geo, value in zip(frequency["days"], frequency["geos"], frequency["values"]) if geo == "北"}
        self.assertEqual(video["frequency"][:10], [by_day[start] for start in made["table"]["starts"]])

    def test_a_project_without_a_geo_column_is_the_national_one(self):
        self.assertEqual(prep.prepare_geo(prepare_cases.without_geos())["table"], prep.prepare(prepare_cases.weekly_sources()))
        spec = {**prepare_cases.without_geos(), "country": True}
        self.assertEqual(prep.prepare_geo(spec)["table"], prep.prepare(prepare_cases.weekly_sources()))

    def test_a_geo_column_of_one_geo_is_the_national_table(self):
        spec = prepare_cases.without_geos()
        for source in spec["sources"]:
            source["geos"] = ["東京"] * len(source["days"])
        made = prep.prepare_geo(spec)
        self.assertEqual((made["geos"], made["table"]), ([], prep.prepare(prepare_cases.weekly_sources())))

    def test_a_mediator_has_a_series_per_geo_or_one_of_the_country(self):
        table = prep.prepare_geo(prepare_cases.regional_searches())["table"]
        country = prep.prepare_geo(prepare_cases.country_with_searches())["table"]
        searches, visits = table["mediators"]
        t, h = len(table["starts"]), len(visits["history"])
        self.assertEqual((len(searches["values"]), len(searches["history"]), len(visits["values"])), (3 * t, 3 * h, t))
        self.assertEqual(visits, country["mediators"][1])
        for key, n in (("values", t), ("history", h)):
            summed = np.array(searches[key]).reshape(3, n).sum(axis=0)
            np.testing.assert_allclose(country["mediators"][0][key], summed, rtol=1e-14)
        self.assertEqual(searches["moved_by"], ["search", "video"])

    def test_every_refusal_has_its_kind(self):
        cases = prepare_cases.geo_errors()
        for name, (kind, spec) in cases.items():
            with self.assertRaises(prep.PrepareError, msg=name) as raised:
                prep.prepare_geo(spec)
            self.assertEqual(raised.exception.kind, kind, name)
        self.assertEqual(set(prep.GEO_KINDS) - {kind for kind, _ in cases.values()}, set())

    def test_a_refusal_names_its_geos_and_days(self):
        def refusal(name: str) -> tuple:
            with self.assertRaises(prep.PrepareError) as raised:
                prep.prepare_geo(prepare_cases.geo_errors()[name][1])
            return raised.exception.source, raised.exception.days, raised.exception.geos

        monday = D(2026, 3, 2)
        self.assertEqual(refusal("a region that starts later"), ("", [monday], ["北"]))
        self.assertEqual(refusal("a region whose price ends earlier"), ("", [monday + 63], ["南"]))
        self.assertEqual(refusal("a geo the sales do not have"), ("search_spend", [], ["西"]))
        self.assertEqual(refusal("a week missing in the sales of a region"), ("sales", [monday + 21], ["北"]))
        self.assertEqual(refusal("a prefecture without sales on a day"), ("sales", [D(2026, 6, 10)], ["京都"]))
        self.assertEqual(refusal("a frequency without a reach in one of two regions put together"), ("video_reach", [monday + 7], ["北"]))
        self.assertEqual(refusal("a reach without a frequency in one region, to the country"), ("video_reach", [monday], ["北"]))

    def test_the_most_geos_make_a_table_and_one_more_does_not(self):
        monday = D(2026, 3, 2)

        def spec(n: int) -> dict:
            geos = [f"g{i}" for i in range(n)]
            sales = prepare_cases.geo_source("sales", "kpi", prep.WEEK, [monday + 7 * i for i in range(8)], geos, lambda i, g: float(i + g))
            people = prepare_cases.population(geos, [1.0] * n)
            return {"sources": [sales], "channels": [], "controls": [], "intervals": [], "kpi_outcome": False, "population": people, "groups": [], "country": False}

        self.assertEqual(len(prep.prepare_geo(spec(prep.MAX_GEOS))["geos"]), prep.MAX_GEOS)
        with self.assertRaises(prep.PrepareError) as raised:
            prep.prepare_geo(spec(prep.MAX_GEOS + 1))
        self.assertEqual(raised.exception.kind, "too_many_geos")
        # The limit is on the geos after the mapping, and on those of the model: not on the country.
        self.assertEqual(len(prep.prepare_geo({**spec(prep.MAX_GEOS + 1), "groups": [["g0", "g1"]]})["geos"]), prep.MAX_GEOS)
        self.assertEqual(prep.prepare_geo({**spec(prep.MAX_GEOS + 1), "country": True})["geos"], [])

    def test_split_geos_keeps_the_sums_of_split_sum(self):
        case = prepare_cases.geo_splits()[0]
        names, geos, parts = prep.split_geos(case["days"], case["keys"], case["geos"], case["values"])
        national, days, series = prep.split_sum(case["days"], case["keys"], case["values"])
        self.assertEqual((names, geos), (national, ["東京", "大阪"]))
        for part, want in zip(parts, series):
            # Every date of the file is there, as in split_sum, and each date and geo is there once.
            self.assertEqual(sorted(set(part["days"])), days)
            self.assertEqual(len(set(zip(part["days"], part["geos"]))), len(part["days"]))
            self.assertEqual([sum(v or 0.0 for d, v in zip(part["days"], part["values"]) if d == day) for day in days], want)

    def test_geo_small_from_its_files_is_the_dataset_of_the_model_tests(self):
        dataset = dataset_files.read_geo_csv(synthetic_geo.geo_small())
        days = [dt.date.fromisoformat(d).toordinal() - EPOCH for d in dataset["dates"]]
        at = [(t, g) for t in range(len(days)) for g in range(5)]

        def column(name: str, role: str, values: np.ndarray) -> dict:
            if values.ndim == 1:
                return prepare_cases.source(name, role, prep.WEEK, days, values.tolist())
            cells = [float(values[g, t]) for t, g in at]
            return {**prepare_cases.source(name, role, prep.WEEK, [days[t] for t, _ in at], cells), "geos": [dataset["geos"][g] for _, g in at]}

        spec = {
            "sources": [column("kpi", "kpi", dataset["kpi"])]
            + [column(name, "spend", spend) for name, spend in zip(dataset["channels"], dataset["spend"])]
            + [column(name, "control", values) for name, values in dataset["controls"].items()],
            "channels": [prepare_cases.channel(name, spend=name) for name in dataset["channels"]],
            "controls": [prepare_cases.control("temperature", mean=True), prepare_cases.control("holiday")],
            "intervals": [],
            "kpi_outcome": False,
            "population": prepare_cases.population(dataset["geos"], dataset["population"].tolist()),
            "groups": [],
            "country": False,
        }
        made = prep.prepare_geo(spec)
        self.assertEqual((made["geos"], made["population"]), (dataset["geos"], dataset["population"].tolist()))
        table = made["table"]
        self.assertEqual(table["kpi"], dataset["kpi"].ravel().tolist())
        self.assertEqual([c["spend"] for c in table["channels"]], [np.ravel(x).tolist() for x in dataset["spend"]])
        self.assertEqual([c["values"] for c in table["controls"]], [np.ravel(x).tolist() for x in dataset["controls"].values()])

    def test_preparing_changes_nothing_it_was_given(self):
        for make in prepare_cases.GEO_TABLES.values():
            spec = make()
            before = copy.deepcopy(spec)
            prep.prepare_geo(spec)
            self.assertEqual(spec, before)


class Golden(unittest.TestCase):
    def test_prepare_json_is_what_the_reference_makes(self):
        stored = golden("prepare.json")
        made = json.loads(json.dumps(goldens_text.prepare_golden()))
        self.assertEqual(stored, made)

    def test_prepare_geo_json_is_what_the_reference_makes(self):
        stored = golden("prepare_geo.json")
        made = json.loads(json.dumps(goldens_text.prepare_geo_golden()))
        self.assertEqual(stored, made)


if __name__ == "__main__":
    unittest.main()
