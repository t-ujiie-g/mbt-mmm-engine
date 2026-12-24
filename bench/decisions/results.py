"""What a Python measurement writes to bench/results/<name>.json: the date, the engine commit and
its body, as bench/lib/results.mjs does for the scripts in JavaScript."""

from __future__ import annotations

import datetime as dt
import json
import math
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()


def engine_commit() -> str:
    """The commit measured, marked when the working tree differs outside bench/results."""
    changed = git("status", "--porcelain", "--", ".", ":!bench/results")
    return git("rev-parse", "--short", "HEAD") + (" with uncommitted changes" if changed else "")


def head() -> dict:
    """What every result starts with."""
    return {"measured": dt.date.today().isoformat(), "engine_commit": engine_commit()}


def without_non_finite(value):
    """`value` with its infinities and NaN, which JSON does not have, as JavaScript's names of them."""
    if isinstance(value, dict):
        return {k: without_non_finite(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [without_non_finite(v) for v in value]
    if isinstance(value, float) and not math.isfinite(value):
        return "NaN" if math.isnan(value) else "Infinity" if value > 0 else "-Infinity"
    return value


def saved(file: Path, make) -> dict:
    """What `file` holds, made and written whole first when it is not there."""
    if not file.exists():
        made = json.dumps(make())
        written = file.with_suffix(".tmp")
        written.write_text(made)
        written.rename(file)
        print(file.stem, flush=True)
    return json.loads(file.read_text())


def write_result(name: str, body: dict) -> None:
    """Writes the head and `body`, whose own values win, as when the head was taken at the start."""
    out = without_non_finite({**head(), **body})
    (ROOT / "bench" / "results" / f"{name}.json").write_text(json.dumps(out, indent=1) + "\n")
    print(f"bench/results/{name}.json")
