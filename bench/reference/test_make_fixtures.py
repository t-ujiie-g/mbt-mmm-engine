"""Tests of what each option of make_fixtures.py writes, in a temporary directory."""

from __future__ import annotations

import contextlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import numpy as np

import dataset_files
import goldens_posterior
import goldens_reliability
import make_fixtures


def names(folder: Path) -> set[str]:
    return {path.name for path in folder.iterdir()}


class Options(unittest.TestCase):
    def setUp(self):
        self.committed = {"fixtures": names(dataset_files.FIXTURES), "golden": names(make_fixtures.GOLDEN), "testdata": names(make_fixtures.TESTDATA)}
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        for module, attribute, name in ((dataset_files, "FIXTURES", "fixtures"), (make_fixtures, "GOLDEN", "golden"), (make_fixtures, "TESTDATA", "testdata")):
            (self.folder / name).mkdir()
            self.patch(module, attribute, self.folder / name)
        # What a golden holds is the business of test_goldens.py: here each is its own name.
        for table in ("GOLDENS", "POSTERIORS"):
            stubs = {name: (option, lambda name=name: name) for name, (option, _) in getattr(make_fixtures, table).items()}
            self.patch(make_fixtures, table, stubs)

    def patch(self, module, attribute: str, value) -> None:
        patcher = mock.patch.object(module, attribute, value)
        patcher.start()
        self.addCleanup(patcher.stop)

    def run_with(self, *arguments: str) -> None:
        with contextlib.redirect_stdout(io.StringIO()):
            make_fixtures.main(list(arguments))

    def written(self, name: str) -> set[str]:
        return names(self.folder / name)

    def test_the_tables_name_every_golden(self):
        self.assertEqual({*make_fixtures.GOLDENS, *make_fixtures.POSTERIORS}, self.committed["golden"])

    def test_an_unknown_option_is_refused_and_writes_nothing(self):
        for arguments in (["--geos"], ["--text", "--sesaon"], ["text"], ["--posteriors"], ["--posterior", "--text"]):
            with self.assertRaises(SystemExit) as refused:
                self.run_with(*arguments)
            self.assertIsInstance(refused.exception.code, str, "a message, so the exit code is 1")
            for name in self.committed:
                self.assertEqual(self.written(name), set(), arguments)

    def test_a_run_without_options_writes_all_but_the_posteriors(self):
        self.run_with()
        self.assertEqual(self.written("golden"), self.committed["golden"] - set(make_fixtures.POSTERIORS))
        self.assertEqual(self.written("fixtures"), self.committed["fixtures"])
        self.assertEqual(self.written("testdata"), {n for n in self.committed["testdata"] if n.endswith(("_golden.mbt", "_fixture.mbt"))})

    def test_an_option_writes_its_own_files_alone(self):
        self.patch(make_fixtures, "embedded", dict)
        self.run_with("--event", "--text")
        self.assertEqual(self.written("golden"), {"event.json", "text.json"})
        self.assertEqual(self.written("fixtures"), {make_fixtures.EVENT_FIXTURE})
        self.run_with("--channels", "--posterior")
        self.assertEqual(self.written("golden"), {"event.json", "text.json", "channels.json", "quick_channels.json", "posterior_channels.json"})


class EffectDraws(unittest.TestCase):
    def test_the_draws_of_a_new_posterior_are_those_of_reliability_json(self):
        rng = np.random.default_rng(1)
        sampled = {}

        def posterior(dataset: dict):
            sampled[dataset["name"]] = np.round(rng.normal(0.0, 0.3, (4, 50, len(dataset["channels"]))), 6)
            return {"dataset": dataset["name"]}, sampled[dataset["name"]]

        with (
            tempfile.TemporaryDirectory() as folder,
            mock.patch.object(make_fixtures, "GOLDEN", Path(folder)),
            mock.patch.object(goldens_posterior, "posterior_golden", posterior),
        ):
            self.assertEqual(make_fixtures.kept_effect_draws(), {})
            golden = make_fixtures.posterior_of_spend()
            made = make_fixtures.reliability_of_all()
        self.assertEqual(golden, {make.__name__: {"dataset": make.__name__} for make in make_fixtures.MODELLED})
        for name, draws in sampled.items():
            self.assertEqual(made[name]["effect_draws"], draws.tolist())
        self.assertEqual(set(made), {*sampled, *goldens_reliability.RELIABILITY_DRAWS})


if __name__ == "__main__":
    unittest.main()
