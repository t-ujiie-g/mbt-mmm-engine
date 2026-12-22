"""The committed goldens and fixtures are what the reference computes now."""

from __future__ import annotations

import json
import math
import unittest

import numpy as np

import diagnostics_reference as diagnostics
import geo_reference as geo
import make_fixtures
import model_reference as model
import num_reference as num
import post_reference as post
import reliability_reference as reliability
import synthetic
import transform_reference as transform
from reference_testing import golden, plain_model_data, read_fixture


def assert_quick_estimate(
    test: unittest.TestCase,
    entry: dict,
    data: model.ModelData,
    reference=model,
    theta_tolerance: float = 1e-3,
    logp_tolerance: float = 1e-6,
) -> None:
    """An entry of a golden of the quick estimate is what the reference finds on `data`;
    `reference` is the module of its model (model_reference or geo_reference). The mode is
    compared within `logp_tolerance` and `theta_tolerance` (COMMANDS.md "Goldens")."""
    found = reference.quick_estimate(data)
    np.testing.assert_allclose(reference.quick_start(data), entry["start"], rtol=0, atol=1e-15)
    test.assertEqual(found["stop"], entry["stop"])
    test.assertAlmostEqual(found["logp"], entry["logp"], delta=logp_tolerance)
    np.testing.assert_allclose(found["theta"], entry["theta"], rtol=0, atol=theta_tolerance)
    test.assertEqual(len(entry["path"]), 20)
    for step in entry["path"]:
        early = reference.quick_estimate(data, max_iterations=step["iterations"])
        test.assertEqual(early["stop"], "iterations")
        test.assertEqual(early["evaluations"], step["evaluations"])
        test.assertAlmostEqual(early["logp"], step["logp"], delta=1e-9 * abs(step["logp"]))


class Goldens(unittest.TestCase):
    """The committed fixtures and goldens are what the reference computes today."""

    MODELLED = (synthetic.weekly_3ch, synthetic.weekly_low, synthetic.weekly_short)

    def test_fixtures_match_the_generators(self):
        for make in (*self.MODELLED, synthetic.daily_2ch, synthetic.weekly_10ch):
            dataset = make()
            read = read_fixture(dataset)
            self.assertEqual(read["dates"], dataset["dates"])
            np.testing.assert_allclose(read["kpi"], dataset["kpi"], rtol=0, atol=0.005)
            np.testing.assert_allclose(read["spend"], dataset["spend"], rtol=0, atol=0.005)

    def test_embedded_copies_are_current(self):
        for path, source in make_fixtures.embedded().items():
            self.assertEqual(path.read_text(), source, path.name)

    def test_transforms(self):
        g = golden("transforms.json")
        for case in g["adstock"]:
            x = np.array(case["x"])
            np.testing.assert_allclose(transform.adstock(x, case["alpha"], case["max_lag"]), case["out"], rtol=1e-13)
            np.testing.assert_allclose(
                transform.adstock_dalpha(x, case["alpha"], case["max_lag"]), case["dalpha"], rtol=1e-12, atol=1e-15
            )
        for case in g["hill"]:
            np.testing.assert_allclose(transform.hill(np.array(case["a"]), case["ec"]), case["out"], rtol=1e-14)
        for case in g["knot_design"]:
            np.testing.assert_allclose(transform.knot_design(case["n_times"], case["n_knots"]), case["rows"], atol=1e-15)
        for case in g["fourier_design"]:
            np.testing.assert_allclose(
                transform.fourier_design(case["n_times"], case["period"], case["order"]), case["rows"], atol=1e-14
            )

    def test_quick_estimate(self):
        g = golden("quick.json")
        for make in self.MODELLED:
            dataset = read_fixture(make())
            assert_quick_estimate(self, g[dataset["name"]], plain_model_data(dataset))

    def test_sampler(self):
        # A trace is chaotic: a start moved by 1e-15 is 4e-10 away after 25 transitions and on
        # another path after 50. Python's log, sin and cos differ in the last bit between macOS
        # and Linux, so only the first transitions can be recomputed on both.
        compared = 20
        g = golden("sampler.json")
        settings = g["settings"]
        total = settings["warmup"] + settings["draws"]
        self.assertEqual(
            [(t["dataset"], t["scale_from"]) for t in g["traces"]], [tuple(t) for t in make_fixtures.SAMPLER_TRACES]
        )
        makers = {make.__name__: make for make in self.MODELLED}

        def close(got, want):
            np.testing.assert_allclose(got, want, rtol=1e-6, atol=1e-6)

        for entry in g["traces"]:
            data = plain_model_data(read_fixture(makers[entry["dataset"]]()))
            mode = np.array(entry["mode"])
            np.testing.assert_allclose(model.quick_estimate(data)["theta"], mode, rtol=0, atol=1e-3)
            self.assertEqual(len(entry["transitions"]), total)
            self.assertEqual([t["warmup"] for t in entry["transitions"]], [i < settings["warmup"] for i in range(total)])
            self.assertEqual(len(entry["final_scale"]), data.n_params)
            trace = make_fixtures.sampler_trace(
                data, mode, entry["scale_from"], settings["warmup"], settings["draws"], transitions=compared
            )
            close(trace["start"], entry["start"])
            close(trace["initial_scale"], entry["initial_scale"])
            close(trace["initial_step"], entry["initial_step"])
            for got, want in zip(trace["transitions"], entry["transitions"]):
                for key, value in want.items():
                    if isinstance(value, (bool, int)):
                        self.assertEqual(got[key], value, key)
                    else:
                        close(got[key], value)

    def test_logp_and_gradient(self):
        g = golden("logp_grad.json")
        for make in self.MODELLED:
            dataset = read_fixture(make())
            entry = g[dataset["name"]]
            data = plain_model_data(dataset)
            self.assertEqual(entry["n_params"], data.n_params)
            for point in entry["points"]:
                lp, grad = model.logp_and_grad(np.array(point["theta"]), data)
                self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
                np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_a_seasonal_prior(self):
        g = golden("season_prior.json")
        dataset = read_fixture(synthetic.weekly_3ch())
        dataset["config"] = {**dataset["config"], **make_fixtures.SEASON_CONFIG}
        self.assertEqual(g["config"], dataset["config"])
        data = synthetic.model_data(dataset)
        np.testing.assert_allclose(data.coef_sd, g["coef_sd"], rtol=1e-15)
        for point in g["points"]:
            lp, grad = model.logp_and_grad(np.array(point["theta"]), data)
            self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
            np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_a_prior_of_a_group(self):
        g = golden("group_prior.json")
        mixed = synthetic.weekly_mixed()
        dataset = read_fixture(mixed)
        dataset["group"] = g["group"]
        dataset["config"] = {**dataset["config"], "group_rho": make_fixtures.GROUP_RHO}
        self.assertEqual(g["config"], dataset["config"])
        data = synthetic.model_data(dataset)
        self.assertEqual(model.grouped_roi(data), g["pooled"])
        self.assertEqual(data.n_params, g["n_params"])
        for point in g["points"]:
            lp, grad = model.logp_and_grad(np.array(point["theta"]), data)
            self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
            np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_decomposition(self):
        g = golden("decompose.json")
        data = plain_model_data(read_fixture(synthetic.weekly_3ch()))
        theta = np.array(g["theta"])
        baseline, contrib = post.decompose(theta, data)
        np.testing.assert_allclose(baseline, g["baseline"], rtol=1e-11)
        np.testing.assert_allclose(contrib, g["contributions"], rtol=1e-11, atol=1e-11)
        for c, curve in enumerate(g["response_curves"]):
            np.testing.assert_allclose(
                post.response_curve(theta, data, c, np.array(g["multipliers"])), curve, rtol=1e-11
            )

    def test_results(self):
        g = golden("results.json")
        datasets = [read_fixture(synthetic.weekly_3ch())] + [
            read_fixture(make())
            for make in make_fixtures.CHANNEL_DATASETS
        ]
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            draws = np.array(entry["draws"])
            self.assertEqual(draws.shape, (make_fixtures.RESULTS_DRAWS, data.n_params))
            got = post.results(draws, data, np.array(entry["multipliers"]))
            for name, summary in got.items():
                for stat, values in summary.items():
                    want = np.array(entry[name][stat], dtype=np.float64)
                    np.testing.assert_allclose(values, want, rtol=1e-11, atol=1e-11, err_msg=f"{name} {stat}")
            first = [post.marginal_roi(draws[0], data, c) for c in range(data.n_channels)]
            np.testing.assert_allclose(first, np.array(entry["marginal_roi_first"], dtype=np.float64), rtol=1e-11)

    def test_reallocation(self):
        g = golden("reallocation.json")
        datasets = [read_fixture(synthetic.weekly_3ch())] + [
            read_fixture(make())
            for make in make_fixtures.CHANNEL_DATASETS[:1]
        ]
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            draws = np.array(entry["draws"])
            self.assertEqual([c["name"] for c in entry["cases"]], [c["name"] for c in make_fixtures.REALLOCATION_CASES])
            for case in entry["cases"]:
                lower = np.array(case["lower"]) if "lower" in case else None
                upper = np.array(case["upper"]) if "upper" in case else None
                got = post.reallocate(draws, data, case.get("budget_asked"), lower, upper)
                self.assertEqual(got["steps_taken"], case["steps_taken"])
                self.assertAlmostEqual(got["budget"], case["budget"], delta=1e-9)
                np.testing.assert_allclose(got["spend_after"], case["spend_after"], rtol=1e-12)
                for name in ("contribution_before", "contribution_after", "roi_after", "total_before", "total_after", "uplift"):
                    for stat, values in got[name].items():
                        want = np.array(case[name][stat], dtype=np.float64)
                        np.testing.assert_allclose(values, want, rtol=1e-11, atol=1e-9, err_msg=f"{name} {stat}")

    def test_next_move(self):
        g = golden("next_move.json")
        self.assertEqual(g["ess_share"], reliability.NEXT_MOVE_ESS_SHARE)
        datasets = [read_fixture(synthetic.weekly_3ch())] + [
            read_fixture(make())
            for make in make_fixtures.CHANNEL_DATASETS[:1]
        ]
        self.assertEqual(sorted(g["datasets"]), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g["datasets"][dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            frequency = np.array(entry["frequency"]) if "frequency" in entry else None
            for case in entry["cases"]:
                got = post.next_move(
                    np.array(entry["draws"]), data, np.array(entry["future_base"]), np.array(case["media"]), frequency, entry["seed"]
                )
                np.testing.assert_allclose(got["ratio"], case["ratio"], rtol=1e-12)
                self.assertAlmostEqual(got["effective_draws"], case["effective_draws"], delta=1e-9)
                self.assertEqual(got["draws"], case["draws"])
        for case in g["labels"]:
            ess = math.nan if case["effective_draws"] is None else case["effective_draws"]
            flags = reliability.next_move_flags(ess, case["draws"], case["n_times"], case["horizon"], case["periods_per_year"])
            self.assertEqual(flags, case["flags"])
            self.assertEqual(reliability.next_move_label(case["channel_label"], flags), case["label"])

    def test_forecast(self):
        g = golden("forecast.json")
        datasets = [read_fixture(synthetic.weekly_3ch())] + [
            read_fixture(make())
            for make in make_fixtures.CHANNEL_DATASETS[:1]
        ]
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            np.testing.assert_allclose(data.media_median, entry["media_median"], rtol=1e-15)
            controls = [np.asarray(v, dtype=np.float64) for v in dataset["controls"].values()]
            frequency = np.array(entry["frequency"]) if "frequency" in entry else None
            for case in entry["cases"]:
                h = len(case["future_base"])
                planned = case.get("controls_future", [None] * len(controls))
                planned = [None if v is None else np.array(v) for v in planned]
                base, assumed = post.future_base_design(data.n_times, entry["config"], h, controls, planned)
                self.assertEqual(assumed, case["assumed"])
                np.testing.assert_allclose(base, case["future_base"], rtol=1e-12, atol=1e-15)
                got = post.forecast(
                    np.array(entry["draws"]), data, base, np.array(entry["media"]), frequency, case.get("noise_seed")
                )
                inputs = ("name", "future_base", "assumed", "noise_seed", "controls_future")
                self.assertEqual(sorted(got), sorted(k for k in case if k not in inputs))
                for name, summary in got.items():
                    for stat, values in summary.items():
                        want = np.array(case[name][stat], dtype=np.float64)
                        np.testing.assert_allclose(values, want, rtol=1e-11, atol=1e-9, err_msg=f"{name} {stat}")

    def test_fit(self):
        g = golden("fit.json")
        datasets = [read_fixture(synthetic.weekly_3ch())] + [
            read_fixture(make())
            for make in make_fixtures.CHANNEL_DATASETS[:1]
        ]
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            kpi = np.asarray(dataset["kpi"], dtype=np.float64)
            got = post.fitted(np.array(entry["draws"]), data)
            np.testing.assert_allclose(got, entry["fitted"], rtol=1e-11)
            self.assertEqual(post.fit_metrics(kpi, got)["mape_excluded"], entry["in_sample"]["mape_excluded"])
            h = post.holdout_length(data.n_times)
            self.assertEqual(h, entry["holdout"]["length"])
            n = data.n_times - h
            train = make_fixtures.model_data(make_fixtures.head(dataset, n))[0]
            self.assertEqual(train.n_times, n)
            controls = [np.asarray(v, dtype=np.float64) for v in dataset["controls"].values()]
            base, _ = post.future_base_design(n, entry["config"], h, [v[:n] for v in controls], [v[n:] for v in controls])
            media = np.asarray(dataset.get("media", dataset["spend"]), dtype=np.float64)[n:]
            frequency = np.asarray(dataset["frequency"], dtype=np.float64)[n:] if "frequency" in dataset else None
            held = post.forecast(np.array(entry["holdout"]["draws"]), train, base, media, frequency)["expected"]["mean"]
            np.testing.assert_allclose(held, entry["holdout"]["fitted"], rtol=1e-11)
            pairs = ((post.fit_metrics(kpi, got), entry["in_sample"]), (post.fit_metrics(kpi[n:], held), entry["holdout"]["metrics"]))
            for got_metrics, want in pairs:
                for key in ("r2", "mape", "wmape"):
                    self.assertAlmostEqual(got_metrics[key], want[key], delta=1e-10 * abs(want[key]))

    def test_diagnostics(self):
        g = golden("diagnostics.json")
        for case in g["norm_ppf"]:
            self.assertAlmostEqual(num.norm_ppf(case["p"]), case["z"], delta=1e-14 * max(1.0, abs(case["z"])))
        for case in g["cases"].values():
            chains = np.array(case["chains"])
            self.assertAlmostEqual(diagnostics.rhat(chains), case["rhat"], delta=1e-12)
            self.assertAlmostEqual(diagnostics.ess_bulk(chains), case["ess_bulk"], delta=1e-9 * case["ess_bulk"])

    def test_random(self):
        kept, now = golden("random.json")["streams"], make_fixtures.random_golden()["streams"]
        self.assertEqual(len(kept), len(now))
        for a, b in zip(kept, now):
            for key in ("seed", "chain", "u64", "uniform", "after"):
                self.assertEqual(a[key], b[key])
            # log, sin and cos differ in the last bit from one C library to another
            np.testing.assert_allclose(a["normal"], b["normal"], rtol=0, atol=1e-14)

    def test_reliability(self):
        g = golden("reliability.json")
        channel_datasets = [
            read_fixture(make())
            for make in make_fixtures.CHANNEL_DATASETS
        ]
        datasets = [read_fixture(make()) for make in self.MODELLED] + channel_datasets
        self.assertEqual(sorted(g), sorted(d["name"] for d in datasets))
        for dataset in datasets:
            entry = g[dataset["name"]]
            data = make_fixtures.model_data(dataset)[0]
            flags = reliability.data_flags(
                dataset.get("media", dataset["spend"]), entry["n_base"], dataset["kpi"], entry["periods_per_year"]
            )
            self.assertEqual(flags["data_level"], entry["data"]["data_level"])
            draws = np.array(entry["effect_draws"])
            posterior = reliability.posterior_flags(draws, data)
            shares = make_fixtures.share_medians(draws, data)
            np.testing.assert_allclose(shares, entry["share_q50"], rtol=1e-12, atol=0)
            effect = [reliability.effect_flags(m) for m in shares]
            self.assertEqual(effect, entry["effect"])
            for i, channel in enumerate(entry["data"]["channels"]):
                self.assertEqual(flags["channels"][i]["flags"], channel["flags"])
                self.assertEqual(posterior[i]["flags"], entry["posterior"][i]["flags"])
                self.assertAlmostEqual(posterior[i]["interval_ratio"], entry["posterior"][i]["interval_ratio"], places=10)
                self.assertAlmostEqual(posterior[i]["contraction"], entry["posterior"][i]["contraction"], places=10)
            self.assertEqual([run["divergent"] for run in entry["runs"]][:2], [0, 1])
            for run in entry["runs"]:
                self.assertEqual(reliability.run_flags(run["divergent"], run["draws"]), run["flags"])
                labels = [
                    reliability.label(flags["data_level"], channel["flags"] + posterior[i]["flags"] + effect[i] + run["flags"])
                    for i, channel in enumerate(entry["data"]["channels"])
                ]
                self.assertEqual(labels, run["labels"])

    def test_peaks(self):
        g = golden("peaks.json")
        self.assertEqual([c["name"] for c in g["cases"][: len(make_fixtures.PEAK_TRIALS)]], [f"{k}_{e}_{s}" for k, e, s in make_fixtures.PEAK_TRIALS])
        for case in g["cases"]:
            p = int(math.floor(case["periods_per_year"]))
            self.assertEqual(reliability.running_median(case["kpi"], max(3, (p // 4) | 1) // 2), case["running_median"])
            self.assertEqual([list(r) for r in reliability.recurring_peaks(case["kpi"], case["periods_per_year"])], case["runs"])

    def test_posterior_golden_is_usable(self):
        g = golden("posterior.json")
        for entry in g.values():
            self.assertEqual(entry["divergences"], 0)
            for name in ("log_roi", "alpha", "ec", "b"):
                for stat in entry["parameters"][name]:
                    self.assertLess(stat["rhat"], 1.01)
                    self.assertGreater(stat["ess_bulk"], 1000.0)


class Values:
    """Stands for a variable of a PyMC posterior: only its values."""

    def __init__(self, values: np.ndarray):
        self.values = values


class ChannelGoldens(unittest.TestCase):
    """The same for the datasets whose channels are more than spend with an ROI."""

    DATASETS = make_fixtures.CHANNEL_DATASETS

    @staticmethod
    def read(make) -> dict:
        dataset = make()
        return read_fixture(dataset)

    def test_fixtures_hold_the_values_of_the_generators(self):
        headers = {
            "weekly_mixed": "date,kpi,search,display_spend,display_impressions,video_spend,video_reach,"
            "video_frequency,posts,promo",
            "weekly_count": "date,kpi,search,social,video",
        }
        for make in self.DATASETS:
            dataset = make()
            read = self.read(make)
            path = make_fixtures.FIXTURES / f"{dataset['name']}.csv"
            self.assertEqual(path.read_text().split("\n")[0], headers[dataset["name"]])
            self.assertEqual(read["dates"], dataset["dates"])
            for key in ("kpi", "spend", "media", "frequency"):
                np.testing.assert_array_equal(read[key], dataset[key], key)
            self.assertEqual(list(read["controls"]), list(dataset["controls"]))
            for name, values in dataset["controls"].items():
                np.testing.assert_array_equal(read["controls"][name], values)

    def test_a_file_has_a_column_for_every_series_a_channel_needs(self):
        for make in self.DATASETS:
            dataset = make()
            columns = make_fixtures.CHANNEL_COLUMNS[dataset["name"]]
            self.assertEqual(len(columns), len(dataset["channels"]))
            for c, (spec, named) in enumerate(zip(dataset["specs"], columns)):
                has_spend = bool((dataset["spend"][:, c] > 0.0).any())
                differs = not np.array_equal(dataset["media"][:, c], dataset["spend"][:, c])
                self.assertEqual("spend" in named, has_spend)
                self.assertEqual("media" in named, differs)
                self.assertEqual("frequency" in named, spec.get("variable") == "reach_frequency")
                if "frequency" not in named:
                    self.assertFalse(dataset["frequency"][:, c].any())

    def test_embedded_dataset_has_every_series(self):
        for make in self.DATASETS:
            read = self.read(make)
            value = json.loads(make_fixtures.dataset_json(read))
            self.assertEqual(value["columns"], make_fixtures.CHANNEL_COLUMNS[read["name"]])
            self.assertEqual(value["specs"], read["specs"])
            self.assertEqual(value["kpi_value"], read["kpi_value"])
            for key in ("spend", "media", "frequency"):
                np.testing.assert_array_equal(np.array(value[key]).T, read[key])

    def test_model_description(self):
        g = golden("channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            _, names = synthetic.base_design(dataset)
            self.assertEqual(entry["base_columns"], names)
            self.assertEqual(entry["config"], dataset["config"])
            for key in ("n_times", "n_channels", "n_rf", "n_params"):
                self.assertEqual(entry[key], getattr(data, key))
            self.assertEqual([ch["name"] for ch in entry["channels"]], dataset["channels"])
            self.assertEqual([ch["variable"] == "reach_frequency" for ch in entry["channels"]], data.is_rf.tolist())
            self.assertEqual([ch["effect"] == "share" for ch in entry["channels"]], data.is_share.tolist())
            self.assertEqual(
                [ch["columns"] for ch in entry["channels"]], make_fixtures.CHANNEL_COLUMNS[dataset["name"]]
            )
            for key in model.PRIOR_KEYS:
                self.assertEqual([ch["priors"][key] for ch in entry["channels"]], getattr(data, key).tolist())
            self.assertEqual(entry["kpi_value"], data.kpi_value)
            _, medians = transform.scale_media(dataset["media"])
            np.testing.assert_allclose(medians, entry["media_medians"], rtol=1e-13)
            np.testing.assert_allclose(data.spend_total, entry["spend_total"], rtol=1e-13)
            np.testing.assert_allclose(data.effect_scale, entry["effect_scale"], rtol=1e-13)
            np.testing.assert_allclose(data.ec_log_norm, entry["ec_log_norm"], rtol=1e-12)
            np.testing.assert_allclose(
                [data.kpi_total, data.y_mean, data.y_std],
                [entry["kpi_total"], entry["kpi_mean"], entry["kpi_std"]],
                rtol=1e-13,
            )
            np.testing.assert_allclose(model.quick_start(data), entry["start"], rtol=0, atol=1e-15)

    def test_logp_and_gradient(self):
        g = golden("channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            rng = np.random.default_rng(make_fixtures.POINT_SEED)
            self.assertEqual(len(entry["points"]), make_fixtures.N_POINTS)
            for point in entry["points"]:
                theta = np.array(point["theta"])
                np.testing.assert_allclose(make_fixtures.theta_near_start(rng, data), theta, rtol=0, atol=1e-13)
                lp, grad = model.logp_and_grad(theta, data)
                self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
                np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_constrained_values(self):
        g = golden("channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            for point in entry["points"]:
                kept = point["constrained"]
                p = model.constrain(np.array(point["theta"]), data)
                self.assertEqual(sorted(kept), sorted(p))
                self.assertEqual([v is None for v in kept["roi"]], (data.spend_total <= 0.0).tolist())
                for name, values in p.items():
                    want = np.array(kept[name], dtype=np.float64).reshape(values.shape)
                    np.testing.assert_allclose(values, want, rtol=1e-12, err_msg=name)
                back = model.unconstrain(
                    kept["effect"], kept["alpha"], kept["ec"], kept["b"], kept["sigma"], data,
                    np.array(kept["slope"])[data.is_rf],
                )
                np.testing.assert_allclose(back, point["theta"], rtol=1e-9, atol=1e-9)

    def test_decomposition(self):
        g = golden("channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            kept = entry["decomposition"]
            point = entry["points"][kept["point"]]
            theta = np.array(point["theta"])
            p = model.constrain(theta, data)
            np.testing.assert_allclose(
                post.media_shapes(data, p["alpha"], p["ec"], p["slope"]), kept["shapes"], rtol=1e-11, atol=1e-11
            )
            baseline, contrib = post.decompose(theta, data)
            np.testing.assert_allclose(baseline, kept["baseline"], rtol=1e-11)
            np.testing.assert_allclose(contrib, kept["contributions"], rtol=1e-11, atol=1e-11)
            np.testing.assert_allclose(contrib.sum(axis=0), kept["contribution_totals"], rtol=1e-11)
            np.testing.assert_allclose(
                kept["contribution_totals"], np.array(point["constrained"]["effect"]) * entry["effect_scale"], rtol=1e-11
            )
            self.assertEqual(kept["multipliers"], make_fixtures.MULTIPLIERS)
            for c, curve in enumerate(kept["response_curves"]):
                np.testing.assert_allclose(
                    post.response_curve(theta, data, c, np.array(kept["multipliers"])), curve, rtol=1e-11, atol=1e-11
                )

    def test_quick_estimate(self):
        g = golden("quick_channels.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            assert_quick_estimate(self, g[dataset["name"]], synthetic.model_data(dataset))

    def test_draws_of_pymc_become_the_unconstrained_vector(self):
        for make in self.DATASETS:
            data = synthetic.model_data(make())
            rng = np.random.default_rng(5)
            theta = np.array([[make_fixtures.theta_near_start(rng, data) for _ in range(3)] for _ in range(2)])
            constrained = [model.constrain(row, data) for row in theta.reshape(-1, data.n_params)]

            def of(name: str, keep: np.ndarray, shift: float = 0.0) -> Values:
                return Values(np.array([p[name][keep] - shift for p in constrained]).reshape(2, 3, -1))

            everything = np.ones(data.n_channels, dtype=bool)
            posterior = {
                "log_roi": Values(theta[:, :, : data.n_channels][:, :, ~data.is_share]),
                "share": of("effect", data.is_share),
                "alpha": of("alpha", everything),
                "ec": of("ec", ~data.is_rf),
                "ec_rf_excess": of("ec", data.is_rf, model.RF_EC_SHIFT),
                "slope": of("slope", data.is_rf),
                "b": Values(np.array([p["b"] for p in constrained]).reshape(2, 3, -1)),
                "sigma": Values(np.array([p["sigma"][0] for p in constrained]).reshape(2, 3)),
            }
            np.testing.assert_allclose(make_fixtures.unconstrained_draws(posterior, data), theta, rtol=1e-9, atol=1e-9)

    def test_posterior_golden_is_usable(self):
        g = golden("posterior_channels.json")
        self.assertEqual(list(g), [make.__name__ for make in self.DATASETS])
        for make in self.DATASETS:
            dataset = make()
            entry = g[dataset["name"]]
            data = synthetic.model_data(dataset)
            _, names = synthetic.base_design(dataset)
            self.assertEqual(entry["sampler"], {**make_fixtures.SAMPLER, "seed": make_fixtures.POSTERIOR_SEED})
            self.assertEqual(entry["coordinates"], make_fixtures.coordinate_names(data, dataset["channels"], names))
            self.assertEqual(len(entry["unconstrained"]), data.n_params)
            self.assertEqual([r is None for r in entry["roi"]], (data.spend_total <= 0.0).tolist())
            self.assertEqual([s is None for s in entry["slope"]], (~data.is_rf).tolist())
            self.assertEqual(entry["divergences"], 0)
            for stat in entry["unconstrained"]:
                self.assertLess(stat["rhat"], 1.01)
                self.assertGreater(stat["ess_bulk"], 1000.0)


class GeoGoldens(unittest.TestCase):
    """geo.json, quick_geo.json and geo_results.json, for the datasets of several geos, with the
    conditions of ChannelGoldens."""

    DATASETS = make_fixtures.GEO_DATASETS

    @staticmethod
    def read(make) -> dict:
        return make_fixtures.read_geo_csv(make())

    def test_embedded_dataset_has_every_series(self):
        for make in self.DATASETS:
            read = self.read(make)
            value = json.loads(make_fixtures.geo_dataset_json(read))
            self.assertEqual(value["geos"], read["geos"])
            self.assertEqual(value["columns"], make_fixtures.GEO_COLUMNS[read["name"]])
            np.testing.assert_array_equal(value["population"], read["population"])
            np.testing.assert_array_equal(value["kpi"], read["kpi"])
            for key in ("spend", "media", "frequency"):
                for got, want in zip(value[key], read[key]):
                    self.assertEqual(got is None, want is None)
                    if want is not None:
                        np.testing.assert_array_equal(got, want)
            for got, want in zip(value["controls"], read["controls"].values()):
                np.testing.assert_array_equal(got, want)

    def test_model_description(self):
        g = golden("geo.json")
        self.assertEqual(list(g), [make.__name__ for make in self.DATASETS])
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.geo_model_data(dataset)
            self.assertEqual(entry["config"], dataset["config"])
            self.assertEqual(entry["geos"], dataset["geos"])
            self.assertEqual(entry["population"], dataset["population"].tolist())
            self.assertEqual(entry["base_columns"], synthetic.base_design({**dataset, "controls": {}})[1])
            self.assertEqual(entry["control_names"], list(dataset["controls"]))
            self.assertEqual(entry["control_national"], [v.ndim == 1 for v in dataset["controls"].values()])
            for key in ("baseline_geo", "n_geos", "n_times", "n_channels", "n_rf", "n_shared", "n_controls", "n_sigma", "n_params"):
                self.assertEqual(entry[key], getattr(data, key), key)
            self.assertEqual(entry["coordinates"], make_fixtures.geo_coordinate_names(dataset, data))
            self.assertEqual(len(entry["coordinates"]), data.n_params)
            channels = entry["channels"]
            self.assertEqual([ch["name"] for ch in channels], dataset["channels"])
            self.assertEqual([ch["national"] for ch in channels], data.national.tolist())
            self.assertEqual([ch["variable"] == "reach_frequency" for ch in channels], data.is_rf.tolist())
            self.assertEqual([ch["effect"] == "share" for ch in channels], data.is_share.tolist())
            self.assertEqual([ch["columns"] for ch in channels], make_fixtures.GEO_COLUMNS[dataset["name"]])
            for key in model.PRIOR_KEYS:
                self.assertEqual([ch["priors"][key] for ch in channels], getattr(data, key).tolist())
            self.assertEqual(entry["kpi_value"], data.kpi_value)
            np.testing.assert_allclose(entry["total_population"], geo.sum_in_order(data.population), rtol=1e-13)
            for key, want in (
                ("media_medians", data.media_median),
                ("spend_total", data.spend_total),
                ("effect_scale", data.effect_scale),
                ("coef_sd", data.coef_sd),
            ):
                np.testing.assert_allclose(entry[key], want, rtol=1e-13, err_msg=key)
            np.testing.assert_allclose(data.ec_log_norm, entry["ec_log_norm"], rtol=1e-12)
            np.testing.assert_allclose(
                [data.kpi_total, data.y_mean, data.y_std],
                [entry["kpi_total"], entry["kpi_mean"], entry["kpi_std"]],
                rtol=1e-13,
            )
            np.testing.assert_allclose(geo.quick_start(data), entry["start"], rtol=0, atol=1e-15)

    def test_logp_and_gradient(self):
        g = golden("geo.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.geo_model_data(dataset)
            rng = np.random.default_rng(make_fixtures.POINT_SEED)
            self.assertEqual(len(entry["points"]), make_fixtures.N_POINTS)
            for point in entry["points"]:
                theta = np.array(point["theta"])
                np.testing.assert_allclose(make_fixtures.geo_theta_near_start(rng, data), theta, rtol=0, atol=1e-13)
                lp, grad = geo.logp_and_grad(theta, data)
                self.assertAlmostEqual(lp, point["logp"], delta=1e-11 * abs(point["logp"]))
                np.testing.assert_allclose(grad, point["grad"], rtol=1e-9, atol=1e-9)

    def test_constrained_values(self):
        g = golden("geo.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.geo_model_data(dataset)
            for point in entry["points"]:
                kept = point["constrained"]
                p = geo.constrain(np.array(point["theta"]), data)
                self.assertEqual(sorted(kept), sorted(p))
                self.assertEqual([v is None for v in kept["roi"]], (data.spend_total <= 0.0).tolist())
                self.assertEqual(kept["tau"][data.baseline_geo], 0.0)
                for name, values in p.items():
                    want = np.array(kept[name], dtype=np.float64).reshape(values.shape)
                    np.testing.assert_allclose(values, want, rtol=1e-12, atol=1e-300, err_msg=name)
                back = geo.unconstrain(
                    kept["effect"], kept["alpha"], kept["ec"], kept["b"], kept["sigma"], kept["eta"], kept["z"],
                    kept["tau"], kept["xi"], kept["dev"], data, np.array(kept["slope"])[data.is_rf],
                )
                np.testing.assert_allclose(back, point["theta"], rtol=1e-9, atol=1e-9)

    def test_decomposition(self):
        g = golden("geo.json")
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            data = synthetic.geo_model_data(dataset)
            kept = entry["decomposition"]
            point = entry["points"][kept["point"]]
            theta = np.array(point["theta"])
            contrib = geo.contributions(theta, data)
            np.testing.assert_allclose(geo.baseline(theta, data), kept["baseline"], rtol=1e-11)
            np.testing.assert_allclose(contrib, kept["contributions"], rtol=1e-11, atol=1e-11)
            np.testing.assert_allclose(contrib.sum(axis=(0, 1)), kept["contribution_totals"], rtol=1e-11)
            np.testing.assert_allclose(
                kept["contribution_totals"], np.array(point["constrained"]["effect"]) * entry["effect_scale"], rtol=1e-11
            )

    def test_national_results(self):
        g = golden("geo_results.json")
        self.assertEqual(list(g), [make.__name__ for make in self.DATASETS])
        for make in self.DATASETS:
            dataset = self.read(make)
            self.assert_same(make_fixtures.geo_results_golden(dataset), g[dataset["name"]], dataset["name"])

    def assert_same(self, got, want, at: str) -> None:
        """Two JSON values of one shape: numbers within 1e-11 relative or 1e-9, the rest equal."""
        if isinstance(want, dict):
            self.assertEqual(list(got), list(want), at)
            for key, value in want.items():
                self.assert_same(got[key], value, f"{at} {key}")
        elif isinstance(want, list):
            self.assertEqual(len(got), len(want), at)
            for i, value in enumerate(want):
                self.assert_same(got[i], value, f"{at} {i}")
        elif isinstance(want, float):
            np.testing.assert_allclose(got, want, rtol=1e-11, atol=1e-9, err_msg=at)
        else:
            self.assertEqual(got, want, at)

    def test_quick_estimate(self):
        g = golden("quick_geo.json")
        self.assertEqual(list(g), [make.__name__ for make in self.DATASETS])
        for make in self.DATASETS:
            dataset = self.read(make)
            entry = g[dataset["name"]]
            self.assertEqual(entry["stop"], "improvement")
            assert_quick_estimate(self, entry, synthetic.geo_model_data(dataset), geo, theta_tolerance=1e-2, logp_tolerance=1e-5)

    def test_posterior_golden_is_usable(self):
        g = golden("posterior_geo.json")
        described = golden("geo.json")
        self.assertEqual(list(g), [make.__name__ for make in self.DATASETS])
        for make in self.DATASETS:
            dataset = make()
            entry = g[dataset["name"]]
            data = synthetic.geo_model_data(dataset)
            self.assertEqual(entry["sampler"], {**make_fixtures.SAMPLER, "seed": make_fixtures.POSTERIOR_SEED})
            self.assertEqual(entry["parameter_order"], make_fixtures.GEO_PARAMETER_ORDER)
            self.assertEqual(entry["coordinates"], described[dataset["name"]]["coordinates"])
            self.assertEqual(len(entry["unconstrained"]), data.n_params)
            self.assertEqual(entry["divergences"], 0)
            for stat in entry["unconstrained"]:
                self.assertLess(stat["rhat"], 1.01)
                self.assertGreater(stat["ess_bulk"], 1000.0)


class TimedChannelDatasets(unittest.TestCase):
    """The committed files of the datasets that are only timed are what the reference writes."""

    def test_fixture_holds_the_values_of_the_generator(self):
        self.assertEqual([make.__name__ for make in make_fixtures.TIMED_CHANNEL_DATASETS], ["weekly_10ch_mixed"])
        header = (
            "date,kpi,search,shopping,social,outdoor,affiliate,display_spend,display_impressions,native_spend,"
            "native_impressions,video_spend,video_reach,video_frequency,tv_spend,tv_reach,tv_frequency,posts,promo"
        )
        for make in make_fixtures.TIMED_CHANNEL_DATASETS:
            dataset = make()
            path = make_fixtures.FIXTURES / f"{dataset['name']}.csv"
            read = make_fixtures.read_csv(path, dataset)
            self.assertEqual(path.read_text().split("\n")[0], header)
            self.assertEqual(read["dates"], dataset["dates"])
            for key in ("kpi", "spend", "media", "frequency"):
                np.testing.assert_array_equal(read[key], dataset[key], key)
            self.assertEqual(list(read["controls"]), list(dataset["controls"]))
            for name, values in dataset["controls"].items():
                np.testing.assert_array_equal(read["controls"][name], values)

    def test_file_has_a_column_for_every_series_a_channel_needs(self):
        for make in make_fixtures.TIMED_CHANNEL_DATASETS:
            dataset = make()
            columns = make_fixtures.CHANNEL_COLUMNS[dataset["name"]]
            self.assertEqual(len(columns), len(dataset["channels"]))
            for c, (spec, named) in enumerate(zip(dataset["specs"], columns)):
                differs = not np.array_equal(dataset["media"][:, c], dataset["spend"][:, c])
                self.assertEqual("spend" in named, bool((dataset["spend"][:, c] > 0.0).any()))
                self.assertEqual("media" in named, differs)
                self.assertEqual("frequency" in named, spec.get("variable") == "reach_frequency")
                if "frequency" not in named:
                    self.assertFalse(dataset["frequency"][:, c].any())

    def test_description_is_what_the_model_reads(self):
        for make in make_fixtures.TIMED_CHANNEL_DATASETS:
            dataset = make()
            read = make_fixtures.read_csv(make_fixtures.FIXTURES / f"{dataset['name']}.csv", dataset)
            kept = json.loads((make_fixtures.FIXTURES / f"{dataset['name']}.json").read_text())
            self.assertEqual(kept, make_fixtures.timed_description(read))
            data = synthetic.model_data(read)
            self.assertEqual(kept["n_params"], data.n_params)
            self.assertEqual([ch["variable"] == "reach_frequency" for ch in kept["channels"]], data.is_rf.tolist())
            self.assertEqual([ch["effect"] == "share" for ch in kept["channels"]], data.is_share.tolist())

    def test_weekly_10ch_mixed_has_ten_channels_of_every_kind(self):
        dataset = synthetic.weekly_10ch_mixed()
        columns = make_fixtures.CHANNEL_COLUMNS["weekly_10ch_mixed"]
        self.assertEqual(dataset["spend"].shape, (156, 10))
        self.assertEqual(sum(set(named) == {"spend"} for named in columns), 5)
        self.assertEqual(sum(set(named) == {"spend", "media"} for named in columns), 2)
        self.assertEqual(sum("frequency" in named for named in columns), 2)
        self.assertEqual(sum("spend" not in named for named in columns), 1)
        self.assertEqual(list(dataset["controls"]), ["promo"])
        data = synthetic.model_data(dataset)
        self.assertEqual((data.n_rf, int(data.is_share.sum()), data.n_params), (2, 1, 42))
        self.assertTrue(np.isfinite(model.logp_and_grad(model.quick_start(data), data)[0]))
        np.testing.assert_array_equal(synthetic.weekly_10ch_mixed()["kpi"], dataset["kpi"])


class TimedGeoDatasets(unittest.TestCase):
    """The committed files of the geo datasets that are only timed are what the reference writes."""

    def test_files_hold_the_values_of_the_generator_and_the_description_what_the_model_reads(self):
        self.assertEqual([make.__name__ for make in make_fixtures.TIMED_GEO_DATASETS], ["geo_47"])
        for make in make_fixtures.TIMED_GEO_DATASETS:
            dataset = make()
            read = make_fixtures.read_geo_csv(dataset)
            self.assertEqual(read["geos"], dataset["geos"])
            np.testing.assert_array_equal(read["population"], dataset["population"])
            np.testing.assert_array_equal(read["kpi"], dataset["kpi"])
            for kind in make_fixtures.SERIES_FORMAT:
                for c, value in enumerate(dataset[kind]):
                    if value is None:
                        self.assertIsNone(read[kind][c])
                    else:
                        np.testing.assert_array_equal(read[kind][c], value)
            kept = json.loads((make_fixtures.FIXTURES / f"{dataset['name']}.json").read_text())
            self.assertEqual(kept, make_fixtures.timed_geo_description(read))
            self.assertEqual(kept["n_params"], synthetic.geo_model_data(read).n_params)

    def test_geo_47_has_47_geos_skewed_as_japan(self):
        dataset = synthetic.geo_47()
        pops = dataset["population"]
        self.assertEqual(dataset["kpi"].shape, (47, 104))
        self.assertTrue(np.all(np.diff(pops) <= 0.0))
        self.assertAlmostEqual(pops.max() / pops.sum(), 0.166, places=3)
        self.assertGreater(pops.max() / pops.min(), 17.0)
        data = synthetic.geo_model_data(dataset)
        self.assertEqual((data.n_geos, data.n_channels, data.n_params), (47, 4, 357))
        self.assertTrue(np.isfinite(geo.logp_and_grad(geo.quick_start(data), data)[0]))


if __name__ == "__main__":
    unittest.main()
