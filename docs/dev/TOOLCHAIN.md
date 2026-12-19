# Toolchain notes

What is known about the tools, and what must be measured before it is relied on. The rules that follow from it are in `AGENTS.md` §3 and §4; measurements go to `bench/results/`.

## MoonBit

- The pinned toolchain and its versions are in `scripts/toolchain.env`; raising it is the user's decision (AGENTS.md §8.1). Config files and how to verify an API: AGENTS.md §3. Syntax and tooling change quickly between releases.
- mbt-map (`t-ujiie-g/mbt-map`) is the working example of everything structural here: `moon.mod` and `moon.pkg`, a wasm-gc entry (`pkgtype(kind: "foreign_library")`, `#export_name`, `export-memory-name`), per-file targets, linear-memory I/O (`wasmio`), worker glue (`<package>/js/`), CI. Read the file there before writing its counterpart here; its `docs/dev/TOOLCHAIN.md` has the compiler idioms.
- Seen with this toolchain while writing the first packages: a source line is limited to 65,535 columns (generated data goes one value per line); a `Double` literal needs a fraction (`1.0e+23`, not `1e+23`); deriving is written `#derive(...)` before the type; `try?` is gone (`try Ok(e) catch { err => Err(err) }`); `moon fmt` writes `Int` as `Int32`.
- `moon.mod` turns on `missing_doc` besides mbt-map's list. To count what the checks that are off by default would report, set `warnings = "+a"` and run `moon clean` first: a cached build reports nothing.
- A `Double` survives both as a decimal literal in source and through `@json.parse` without changing a bit on wasm, wasm-gc, js and native (3,008 values: random bit patterns, subnormals, the largest double, `-0.0`; a one-off check when the form of the goldens was chosen).
- Backend facts measured in mbt-map that hold here until measured otherwise (the rules they give are in AGENTS.md §4): in wasm-gc every call to a `raise` function allocates, even on success; `FixedArray` beats `Array` in tight loops; data crosses the JS boundary as buffers in linear memory, not element by element; never run `wasm-opt` on wasm-gc builds; core `@json` and `strconv` cost 24–27KB gzip each in a wasm-gc entry.

## Elementary functions

The engine computes `exp`, `log`, `log1p`, `sin` and `cos` with MoonBit's `@math`, through `num` and nowhere else (decided 2026-12-05 from the measurement below). On wasm-gc `@math` is MoonBit code, so the wasm imports nothing and returns the same bits in every browser, which the reproducibility aim (MODEL.md "Sampler") needs. The js backend of `@math` calls the host's `Math`: the js target is for tests, not for results. `sqrt` is a wasm instruction.

`node bench/timing/elementary.mjs --browsers` builds the bench entry both ways and measures `logp_and_grad` (`bench/results/elementary.json`, Apple M2):

| | MoonBit's `@math` | The host's `Math` |
| --- | --- | --- |
| Imports of the wasm | none | `Math.exp`, `log`, `log1p`, `sin`, `cos` |
| Bench entry, gzip | 12,275 bytes | 7,795 bytes |
| Largest difference from `logp_grad.json` | value 5.5e-15, gradient 8.8e-13 | the same |

| Runtime | `weekly_3ch`, microseconds per call: `@math` | host | Fingerprint of all values and gradients: `@math` | host |
| --- | --- | --- | --- | --- |
| Node 22 | 9.1 | 9.1 | `45c219a4927f48a1` | `a0bd29c4ba0a3c3f` |
| Chrome 158 | 8.8 | 8.6 | `45c219a4927f48a1` | `ecb3b4f1ee630d0f` |
| Safari 26.6 | 10.0 | 10.0 | `45c219a4927f48a1` | `653c4ae4e0d16b8e` |
| Firefox 157 | 12.0 | 10.0 | `45c219a4927f48a1` | `fd0995b056d99c30` |

The fingerprint hashes the bits of the value and gradient at the 24 points of `logp_grad.json`. With `@math` it is one value in the four runtimes; with the host's `Math` it is four, Node and Chrome included. Safari and Firefox clamp `performance.now()`, so their times are steps of 2 microseconds; the slower `@math` on Firefox is one step and was not pursued.

## Floating point

- Goldens were computed with NumPy; `exp` and `log` there may differ from the engine's in the last bits. Pass conditions (COMMANDS.md) allow for that and nothing more: a difference of 1e-6 is a bug.
- Sum in the reference's order (plain left-to-right loops, no pairwise or compensated sums) so that differences stay at rounding level. NumPy's `sum` on arrays is pairwise; the reference uses `@` and `.sum()` where the result is compared with a tolerance, never bit for bit.
- Numbers become text on the host (`Number` formatting), not in the wasm.

## Python reference

- The pinned versions are in `bench/reference/requirements.txt`; where each golden was made is in COMMANDS.md "Goldens".
- PyMC names its unconstrained variables `alpha_interval__`, `ec_interval__`, `sigma_log__`; `pymc_model.py` matches them by prefix and fails loudly if a version renames them.
- `model.compile_dlogp()` returns the gradient in the order of `model.value_vars`; `pymc_model.logp_and_grad` reorders it into MODEL.md's parameter order.
- CI installs NumPy only and runs the reference tests; the PyMC, ArviZ and SciPy comparisons are skipped there and run by hand before a change to the model is merged.

## Browser storage

The package stores nothing; on-device storage belongs to the application (FORMATS.md "On-device storage"), which checks on the target browsers, not assumed: `createSyncAccessHandle()` in a dedicated worker, renaming a directory in OPFS (fall back to a completion marker file if it is missing), what `navigator.storage.persist()` answers without a user gesture, and Safari's eviction of origin storage after a period without visits.
