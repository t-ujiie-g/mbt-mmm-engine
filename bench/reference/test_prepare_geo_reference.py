"""Tests of prepare_geo_reference.py: `python3 -m unittest` from this directory."""

from __future__ import annotations

import copy
import datetime as dt
import json
import unittest

import numpy as np

import dataset_files
import goldens_text
import prepare_cases
import prepare_geo_cases
import prepare_geo_reference as prep_geo
import prepare_reference as prep
import synthetic_geo
from reference_testing import EPOCH, golden

D = prep.days_from_civil


def rows_of(source: dict) -> dict:
    """The cells of a source by day and geo, rows of one day and geo in a list."""
    rows: dict = {}
    for day, geo, value in zip(source["days"], source["geos"], source["values"]):
        rows.setdefault((day, geo), []).append(value)
    return rows


class Geography(unittest.TestCase):
    """prepare_geo against FORMATS.md "Geography", with NumPy sums written apart from it."""

    def test_the_series_of_a_geo_model_are_the_rows_of_each_geo_in_layout_order(self):
        spec = prepare_geo_cases.regions()
        made = prep_geo.prepare_geo(spec)
        table = made["table"]
        geos, starts = made["geos"], table["starts"]
        self.assertEqual(geos, prepare_geo_cases.REGIONS)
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
        spec = prepare_geo_cases.populations_of_a_country()
        cities = spec["population"]["geos"]
        others = [city for city in cities if city not in (cities[3], cities[24])]
        made = prep_geo.prepare_geo(spec)
        self.assertEqual(made["geos"], [cities[3], cities[24]])
        self.assertEqual((made["ignored_population"], made["ignored_population_count"]), (others[: prep.MAX_REPORTED_ROWS], 23))
        # The table of the country reads the populations for a mean over geos, and reports the same way.
        price = prepare_geo_cases.geo_source("price", "control", prep.WEEK, sorted(set(spec["sources"][0]["days"])), made["geos"], lambda i, g: 100.0 + g)
        averaged = {**spec, "sources": [*spec["sources"], price], "controls": [prepare_cases.control("price", mean=True)], "country": True}
        made = prep_geo.prepare_geo(averaged)
        self.assertEqual((made["geos"], made["ignored_population"], made["ignored_population_count"]), ([], others[: prep.MAX_REPORTED_ROWS], 23))

    def test_prefectures_are_put_in_areas(self):
        spec = prepare_geo_cases.prefectures_to_areas()
        made = prep_geo.prepare_geo(spec)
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
        spec = prepare_geo_cases.regions()
        spec["channels"] = [c for c in spec["channels"] if c["name"] != "video"]
        geo = prep_geo.prepare_geo(spec)
        made = prep_geo.prepare_geo({**spec, "country": True})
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
        spec = prepare_geo_cases.national_spend()
        made = prep_geo.prepare_geo(spec)
        country = prep_geo.prepare_geo({**spec, "country": True})["table"]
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
        made = prep_geo.prepare_geo(prepare_geo_cases.media_before_regional_sales())
        table = made["table"]
        search, video, tv, social = table["channels"]
        self.assertEqual([len(channel["media_history"]) for channel in table["channels"]], [12, 12, 4, 12])
        self.assertEqual(search["media_history"], [0.0, 90.0, 107.0, 124.0] + [0.0] * 8)
        self.assertEqual([x > 0.0 for x in video["media_history"]], [f > 0.0 for f in video["frequency_history"]])
        self.assertEqual(social["media_history"], [0.0, 0.0, 0.0, 700.0, 0.0, 0.0, 0.0, 813.0, 0.0, 0.0, 0.0, 926.0])
        self.assertEqual(table["left_out"], ["radio"])
        self.assertEqual({name: days for name, days in table["dropped_days"].items() if days}, {"tv_spend": 7, "radio_spend": 21})
        # The country's table of the same sources has the sum over the geos.
        country = prep_geo.prepare_geo({**prepare_geo_cases.media_before_regional_sales(), "country": True})["table"]["channels"]
        for channel, whole in ((search, country[0]), (social, country[3])):
            np.testing.assert_allclose(np.reshape(channel["media_history"], (3, 4)).sum(axis=0), whole["media_history"], rtol=1e-13)

    def test_a_national_spend_without_media_in_any_geo_is_left_out(self):
        spec = prepare_geo_cases.national_spend()
        media = prepare_cases.named(spec, "search_media")
        media["values"] = [0.0] * len(media["values"])
        self.assertEqual(prep_geo.prepare_geo(spec)["table"]["left_out"], ["search", "radio"])

    def test_a_national_frequency_stays_beside_a_reach_put_to_the_country(self):
        spec = prepare_geo_cases.country_with_national_frequency()
        video = prep_geo.prepare_geo(spec)["table"]["channels"][1]
        self.assertEqual(video["frequency"], prepare_cases.named(spec, "video_frequency")["values"])
        reach = prep_geo.prepare_geo(prepare_geo_cases.country_with_reach())["table"]["channels"][1]["media"]
        self.assertEqual(video["media"], reach)

    def test_two_reaches_share_a_frequency_where_no_geos_are_put_together(self):
        table = prep_geo.prepare_geo(prepare_geo_cases.two_reaches_of_a_frequency())["table"]
        video, other = table["channels"][1], table["channels"][-1]
        self.assertEqual((video["name"], other["name"]), ("video", "other"))
        self.assertEqual(other["frequency"], video["frequency"])
        self.assertEqual(other["media"], [2.0 * value for value in video["media"]])

    def test_reach_and_frequency_over_geos_keep_the_exposures(self):
        spec = prepare_geo_cases.regions_put_together()
        geos = prep_geo.prepare_geo({**spec, "groups": []})
        areas = prep_geo.prepare_geo(spec)
        country = prep_geo.prepare_geo(prepare_geo_cases.country_with_reach())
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
        for make in (prepare_geo_cases.regions, prepare_geo_cases.regions_put_together, prepare_geo_cases.country):
            self.assertEqual(prep_geo.prepare_geo(make())["absent_geos"], lacking)
        spec = {**prepare_geo_cases.regions(), "groups": [["__proto__", "北"]]}
        self.assertEqual(prep_geo.prepare_geo(spec)["absent_geos"], [])
        # Without geos in the sales there is nothing to compare with.
        self.assertEqual(prep_geo.prepare_geo(prepare_geo_cases.national_sales())["absent_geos"], [])

    def test_a_frequency_of_one_geo_a_file_is_not_joined(self):
        spec = prepare_geo_cases.regions_put_together()
        for name in ("video_reach", "video_frequency"):
            source = prepare_cases.named(spec, name)
            kept = [i for i, geo in enumerate(source["geos"]) if geo != "北"]
            for field in ("days", "values", "geos"):
                source[field] = [source[field][i] for i in kept]
        frequency = prepare_cases.named(spec, "video_frequency")
        frequency["geos"] = ["北" if geo == "南" else geo for geo in frequency["geos"]]
        made = prep_geo.prepare_geo(spec)
        video = made["table"]["channels"][1]
        by_day = {day: value for day, geo, value in zip(frequency["days"], frequency["geos"], frequency["values"]) if geo == "北"}
        self.assertEqual(video["frequency"][:10], [by_day[start] for start in made["table"]["starts"]])

    def test_a_project_without_a_geo_column_is_the_national_one(self):
        self.assertEqual(prep_geo.prepare_geo(prepare_geo_cases.without_geos())["table"], prep.prepare(prepare_cases.weekly_sources()))
        spec = {**prepare_geo_cases.without_geos(), "country": True}
        self.assertEqual(prep_geo.prepare_geo(spec)["table"], prep.prepare(prepare_cases.weekly_sources()))

    def test_a_geo_column_of_one_geo_is_the_national_table(self):
        spec = prepare_geo_cases.without_geos()
        for source in spec["sources"]:
            source["geos"] = ["東京"] * len(source["days"])
        made = prep_geo.prepare_geo(spec)
        self.assertEqual((made["geos"], made["table"]), ([], prep.prepare(prepare_cases.weekly_sources())))

    def test_a_mediator_has_a_series_per_geo_or_one_of_the_country(self):
        table = prep_geo.prepare_geo(prepare_geo_cases.regional_searches())["table"]
        country = prep_geo.prepare_geo(prepare_geo_cases.country_with_searches())["table"]
        searches, visits = table["mediators"]
        t, h = len(table["starts"]), len(visits["history"])
        self.assertEqual((len(searches["values"]), len(searches["history"]), len(visits["values"])), (3 * t, 3 * h, t))
        self.assertEqual(visits, country["mediators"][1])
        for key, n in (("values", t), ("history", h)):
            summed = np.array(searches[key]).reshape(3, n).sum(axis=0)
            np.testing.assert_allclose(country["mediators"][0][key], summed, rtol=1e-14)
        self.assertEqual(searches["moved_by"], ["search", "video"])

    def test_every_refusal_has_its_kind(self):
        cases = prepare_geo_cases.geo_errors()
        for name, (kind, spec) in cases.items():
            with self.assertRaises(prep.PrepareError, msg=name) as raised:
                prep_geo.prepare_geo(spec)
            self.assertEqual(raised.exception.kind, kind, name)
        self.assertEqual(set(prep.GEO_KINDS) - {kind for kind, _ in cases.values()}, set())

    def test_a_refusal_names_its_geos_and_days(self):
        def refusal(name: str) -> tuple:
            with self.assertRaises(prep.PrepareError) as raised:
                prep_geo.prepare_geo(prepare_geo_cases.geo_errors()[name][1])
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
            sales = prepare_geo_cases.geo_source("sales", "kpi", prep.WEEK, [monday + 7 * i for i in range(8)], geos, lambda i, g: float(i + g))
            people = prepare_geo_cases.population(geos, [1.0] * n)
            return {"sources": [sales], "channels": [], "controls": [], "intervals": [], "kpi_outcome": False, "population": people, "groups": [], "country": False}

        self.assertEqual(len(prep_geo.prepare_geo(spec(prep_geo.MAX_GEOS))["geos"]), prep_geo.MAX_GEOS)
        with self.assertRaises(prep.PrepareError) as raised:
            prep_geo.prepare_geo(spec(prep_geo.MAX_GEOS + 1))
        self.assertEqual(raised.exception.kind, "too_many_geos")
        # The limit is on the geos after the mapping, and on those of the model: not on the country.
        self.assertEqual(len(prep_geo.prepare_geo({**spec(prep_geo.MAX_GEOS + 1), "groups": [["g0", "g1"]]})["geos"]), prep_geo.MAX_GEOS)
        self.assertEqual(prep_geo.prepare_geo({**spec(prep_geo.MAX_GEOS + 1), "country": True})["geos"], [])

    def test_split_geos_keeps_the_sums_of_split_sum(self):
        case = prepare_geo_cases.geo_splits()[0]
        names, geos, parts = prep_geo.split_geos(case["days"], case["keys"], case["geos"], case["values"])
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
            "population": prepare_geo_cases.population(dataset["geos"], dataset["population"].tolist()),
            "groups": [],
            "country": False,
        }
        made = prep_geo.prepare_geo(spec)
        self.assertEqual((made["geos"], made["population"]), (dataset["geos"], dataset["population"].tolist()))
        table = made["table"]
        self.assertEqual(table["kpi"], dataset["kpi"].ravel().tolist())
        self.assertEqual([c["spend"] for c in table["channels"]], [np.ravel(x).tolist() for x in dataset["spend"]])
        self.assertEqual([c["values"] for c in table["controls"]], [np.ravel(x).tolist() for x in dataset["controls"].values()])

    def test_the_days_every_geo_lacks_are_a_gap(self):
        table = prep_geo.prepare_geo(prepare_geo_cases.regions_with_a_gap())["table"]
        whole = prep_geo.prepare_geo(prepare_geo_cases.regions())["table"]
        starts = whole["starts"]
        self.assertEqual(table["starts"], starts)
        self.assertEqual(table["gaps"], [(starts[3], starts[5] - 1)])
        self.assertEqual(table["recorded"], [i not in (3, 4) for i in range(10)])
        kpi, want = np.array(table["kpi"]).reshape(3, -1), np.array(whole["kpi"]).reshape(3, -1)
        self.assertTrue(np.isnan(kpi[:, 3:5]).all())
        np.testing.assert_array_equal(np.delete(kpi, [3, 4], axis=1), np.delete(want, [3, 4], axis=1))
        self.assertEqual(table["channels"], whole["channels"])
        self.assertEqual(table["controls"], whole["controls"])

    def test_a_gap_is_the_part_every_record_lacks(self):
        def kpi(*lost: tuple[int, int]) -> dict:
            days = [day for day in range(100) if not any(a <= day < b for a, b in lost)]
            return prepare_cases.source("sales", "kpi", prep.DAY, days, [1.0] * len(days))

        self.assertEqual(prep.kpi_gaps([kpi((10, 30), (50, 64)), kpi((12, 40), (45, 70))]), [(12, 29), (50, 63)])
        self.assertEqual(prep.kpi_gaps([kpi((10, 30)), kpi((17, 40))]), [])
        self.assertEqual(prep.kpi_gaps([kpi((10, 60)), kpi((10, 25), (26, 60))]), [(10, 24), (26, 59)])
        self.assertEqual(prep.kpi_gaps([kpi((10, 60)), kpi()]), [])

    def test_preparing_changes_nothing_it_was_given(self):
        for make in prepare_geo_cases.GEO_TABLES.values():
            spec = make()
            before = copy.deepcopy(spec)
            prep_geo.prepare_geo(spec)
            self.assertEqual(spec, before)


class Golden(unittest.TestCase):
    def test_prepare_geo_json_is_what_the_reference_makes(self):
        stored = golden("prepare_geo.json")
        made = json.loads(json.dumps(goldens_text.prepare_geo_golden()))
        self.assertEqual(stored, made)


if __name__ == "__main__":
    unittest.main()
