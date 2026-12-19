// Runs a Python helper of bench/ and reads the JSON it prints. The interpreter is always the pinned
// .venv of `scripts/setup.sh --python` (NumPy, SciPy, PyMC), so a result never depends on another.
import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
import { join } from "node:path";
import { root } from "./repo.mjs";

// `script` is relative to bench/, e.g. "decisions/trial_data.py".
export function pythonJson(script, args) {
  const python = join(root, ".venv/bin/python");
  if (!existsSync(python)) throw new Error("no .venv: run scripts/setup.sh --python");
  return JSON.parse(execFileSync(python, [join(root, "bench", script), ...args.map(String)], { encoding: "utf8", maxBuffer: 1 << 30 }));
}
