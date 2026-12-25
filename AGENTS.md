# AGENTS.md — mbt-mmm-engine

Contributor and AI-agent guide (Claude Code, Codex, Cursor, …). `CLAUDE.md` is a symlink to this file. It holds what every session needs: the rules, a map of the repository and the invariants. The detail lives in `docs/dev/`. The conventions are those of `t-ujiie-g/mbt-map`, the same author's WebGIS library; where this file is silent, do as mbt-map does.

mbt-mmm is marketing mix modelling that runs entirely on the user's machine, in the browser or in Node, so that an advertiser can measure what its advertising did for sales without the sales data leaving its machine: a MoonBit engine compiled to wasm-gc (one Bayesian model, a NUTS sampler, diagnostics, the numbers derived from the posterior), a TypeScript package without UI (`mbt-mmm`: data preparation, workers, results), and golden tests against a Python reference in `bench/`. This repository holds the engine and the package, published to mooncakes and npm; the application that reads the package is in another repository.

| Read | For |
| --- | --- |
| `PROGRESS.md` | Where things stand (its top), decisions, measurements, open issues. Read it and VISION before starting a phase. |
| `docs/dev/VISION.md` | The authoritative spec: goals, provisional targets (§2), architecture (§3), design principles (§4), scope (§5), API and screens (§6), work rules (§7), the plan (§8). |
| `docs/dev/MODEL.md` | The model, its parameters, the log density and gradient, the sampler, diagnostics, results, reliability labels. Code cites its section names. |
| `docs/dev/FORMATS.md` | Input files, column roles, data preparation, on-device storage, worker messages. |
| `docs/dev/ARCHITECTURE.md` | Layers, packages and dependency direction. Read the part you are about to change. |
| `docs/dev/COMMANDS.md` | Every command and golden, with what it compares and its pass condition. |
| `docs/dev/TOOLCHAIN.md`, `docs/dev/CLOUD.md` | Toolchain notes and what must be measured; Claude Code on the web. |

If a task is not in the current phase of VISION §8, confirm scope with the user before widening it. MoonBit skills (`moonbit-agent-guide`, `moonbit-orientation`, `moonbit-refactoring`, …) come from the `moonbit-skills` plugin and auto-engage in `.mbt` files. The reviews of §7 and §8 follow the skills `refactoring-review`, `mutation-testing` and `security-check` of `t-ujiie-g/Agent-Skills`, installed under `~/.claude/skills/`.

## 1. Commands

The validation loop, before committing or reporting complete (from the repository root):

```sh
moon check --target all      # wasm, wasm-gc, js, native; --deny-warn after a refactor (§7)
moon test --target all       # one package: moon test <pkg-dir> --target all [-F "glob"]
moon fmt
moon info                    # commit .mbti diffs with the code; a diff means the public API changed
node --test engine_worker/js/*.test.mjs   # the wasm-gc entry
(cd bench/reference && python3 -m unittest)   # when MODEL.md, the reference or a golden changed
```

- First use: `scripts/setup.sh` (`--python` also builds `.venv` for the reference); outside Linux x86_64 install the pinned MoonBit first.
- The goldens, what each compares and its pass condition: `docs/dev/COMMANDS.md`. Regenerate with `python3 bench/reference/make_fixtures.py` in the pinned `.venv`; never edit one by hand, nor the `testdata/*_golden.mbt` and `*_fixture.mbt` it writes.
- `npm/`: `npm run build`, `npm run typecheck`, `npm test`; `node bench/checks/chromium.mjs` runs it in Chromium, `consumer.mjs` beside it as a user installs it, and `mooncake.mjs` does so for the MoonBit module (COMMANDS.md "npm").
- Numbers in PROGRESS.md come from `bench/results/*.json` (VISION §2: never claim "fast" without a reproducible script).

## 2. Workflow

How the user works with agents (standing instructions; they hold in every session, local or on the web):

- Reply to the user in Japanese, short status lines and `AskUserQuestion` dialogs included. Code, identifiers, commit messages and PR descriptions stay in English.
- Languages. The engine and the npm package are published (Apache-2.0), so what describes them is in English: this file, `README.md`, MODEL, FORMATS, ARCHITECTURE, COMMANDS, TOOLCHAIN, `NOTICE`, code comments and `///` docs. The planning documents (VISION, PROGRESS, CLOUD) are in Japanese, written as a Japanese engineer would: use the loanword or English term the field uses (アドストック, フルファネル, レビュー) rather than an invented literal translation (バージョン, not 版; ブランチ, not 枝).
- Never commit to `main` directly: `git switch -c <kind>/<short-description>` (`feat/`, `fix/`, `chore/`, `docs/`, `refactor/`, `phaseN/`), then `gh pr create`.
- Each step ends the same way: validation (§1), commit, push, a PR, CI green (it runs only the workflows of what the PR changed, `docs/dev/COMMANDS.md` "CI"; do not wait for one that did not start), then a short Japanese report of what changed, measured results and open questions, and stop. The user merges and answers 「マージしました」 (often with 「続けて下さい」); never start the next step before that.
- Spend CI sparingly: put related small steps in one PR, finish the validation locally, then push once.
- Never force-push or amend a pushed commit; to bring a branch up to date, merge `origin/main` into it.
- Phase starts, target changes and design changes are asked with `AskUserQuestion`, with a recommended option first. Design changes here include: the form of the model, a prior, a default, a threshold of the reliability labels, a pass condition of a golden, the package split. They need measurements and options presented and the user's confirmation first (VISION §7).
- Phases (VISION §8): confirm a phase's scope, steps and completion criteria with the user before starting it, and deliver it in steps (one PR each). When a phase is complete, run the refactoring review, with its mutation testing and security check (§7, §8), over what it added before starting the next. PROGRESS.md opens with where things stand.
- A change that claims a speed or size effect reruns the relevant `bench/` script and updates PROGRESS.md with the new numbers.

Parallel work. Use parallel agents wherever the work splits: research for the next phase and leftover known issues can start alongside the main line; say what was split off. Research runs as a read-only subagent and its findings go into VISION/PROGRESS, never into a separate planning doc. Code runs in its own git worktree and branch. Never run time measurements in parallel.

## 3. Toolchain

- MoonBit 1.0 RC (pinned in `scripts/toolchain.env`) uses the DSL config files `moon.mod` / `moon.pkg`, not `moon.mod.json` / `moon.pkg.json`. Verify APIs with `moon ide doc`, the generated `.mbti` or docs.moonbitlang.com instead of guessing from memory.
- mbt-map is the working example of the structure (module and package files, a wasm-gc entry, linear-memory I/O, worker glue, CI): read its file before writing the counterpart here.
- The Python reference in `bench/reference/` needs NumPy only; PyMC, ArviZ and SciPy only for the comparisons with them and for `posterior.json`.
- The rest, and what still has to be measured (elementary functions): `docs/dev/TOOLCHAIN.md`.

## 4. Architecture

Where things live (`docs/dev/ARCHITECTURE.md` says what each package holds):

- Engine: MoonBit packages at the root, module `t-ujiie-g/mbtmmm_engine`. Pure and tested on every backend: `num`, `transform`, `model`, `sampler`, `diagnostics`, `post`, `reliability`, `table`. For tests only: `testdata` (the goldens and synthetic datasets embedded, and the models built from them). wasm-gc only: `wasmio`, `engine_worker` (the entry, one wasm run in a worker per chain).
- `npm/`: the package `mbt-mmm`, no UI. `docs/*.md`: its guides and API list; their code is run (`consumer.mjs`), and a test holds them to every export, flag and refusal.
- `bench/`: `reference/` (the Python reference and its tests), `fixtures/synthetic/` (generated datasets), `golden/` (expected values), `checks/` (the package in Chromium, the sampler against PyMC), `timing/` and `decisions/` (measurements), `lib/` (what the scripts share), `results/` (measurements' output). `scripts/`: setup and the pinned toolchain.

Dependency direction, never reversed (in full: ARCHITECTURE.md "MoonBit packages"): `num ← transform ← model ← sampler`; `model ← post ← reliability`; `num ← diagnostics ← reliability`; `table` stands alone; `testdata` is imported `for "test"` only; `engine_worker` imports the rest; engine ← `npm/` ← an application.

Invariants that prevent expensive mistakes:

- **Nothing leaves the device.** No network request after load, in any layer: no analytics, error reporting, remote fonts or CDN assets; an application is served with `connect-src 'none'` (VISION §4-1), so the package must work under it. A dependency that phones home is rejected.
- **No real data in the repository**, in fixtures, tests, results, screenshots or commit messages. Tests use `bench/fixtures/synthetic/` (§8.4).
- **The engine always answers.** Too little data lowers a reliability label; it does not raise an error. Errors are for inputs that cannot be modelled at all (MODEL.md "Input errors"). A number never travels without its label.
- **The reference comes first.** Change MODEL.md, then `bench/reference/` and its tests, then the goldens, then MoonBit. A golden's pass condition is a hard condition; do not loosen a tolerance or swap in an "equivalent" algorithm (summation order, quantile definition, rank ties) to make a test pass.
- The model is one model: no general model language, no automatic differentiation. The gradient is written by hand and checked against the reference.
- Nothing in the engine or in `npm/` depends on a UI framework. The main thread never computes: everything numerical runs in the workers.
- In wasm-gc every call to a `raise` function allocates, even on success: keep `raise` out of `logp_and_grad` and the sampler's inner loop, which stay allocation-free on preallocated `FixedArray[Double]`.
- wasm-gc entries never link core `@json` or `strconv`: JSON and number formatting happen in TypeScript. Never run `wasm-opt` on wasm-gc builds.
- Same data, settings, seed and engine version give the same draws: no time, no unseeded randomness, no iteration over hash maps in anything that feeds a result.

## 5. Measurements

- Times come from the dev machine only, measured alone, and are recorded with the machine, browser and engine version: the targets are about the user's browser, and only the dev machine stands in for it.
- Cloud sessions record no times, since their CPU changes between sessions and is shared. They may check for regressions (CLOUD.md §3): the same script before and after a change, interleaved and repeated in one session, reported as a ratio and never written to PROGRESS.md; and measures that do not depend on the machine (gradient evaluations, tree depth, `ess_bulk` per gradient evaluation, wasm size), which may be recorded.
- A sampler comparison fixes the seed, the number of chains and draws, and reports the effective sample size per second next to the wall time: a faster run with a worse `ess_bulk` is not faster.

## 6. Testing conventions

- Golden data: compare with the reference through `bench/golden/`. A package's tests read their golden (`@testdata.<name>_golden`) and datasets from the `testdata` package, decode them with `@json`, both imported `for "test"` only, and compare with `@num.within`. Besides goldens, test identities that hold exactly: contributions sum to `roi * spend`, baseline plus contributions is the fit, resampling preserves totals, `constrain` inverts `unconstrain`.
- Every `pub fn` gets ≥1 direct test; every error path (`raise`, `None`) is covered. Tests run on all backends (CI runs wasm-gc and js; wasm and native are tested by the local loop only).
- Prefer `assert_eq` (or `assert_true(x is Pattern(...))`) over snapshots for stable results.
- Statistical tests (the sampler against `posterior.json`) fix their seed and state their bounds; a bound that fails is investigated, not widened.
- Fixtures are generated by `bench/reference/` (`synthetic*.py`, `trials.py`). Anything from an external source carries its attribution in `NOTICE-dev.md`.

## 7. Refactoring

When the user says **「リファクタリング」 / "refactor" / "tidy up" / "clean up"**, and after each phase (§2), follow the `refactoring-review` skill: its lenses in the order below, a findings list written **before** any code changes, design-level findings confirmed with the user. This section holds only what this repository adds to each lens; where the skill and this file differ, this file wins. Without the skill (§9), the list below is the checklist.

1. **Constants.** The prior parameters, `MAX_LAG`, the thresholds of the reliability labels and message type tags are a `const` in the owning package, defined exactly once, and `pub` only when a caller refers to them. Their values are MODEL.md's; the reference holds the same names.
2. **Duplicate and dead code.** Identical helpers move to the lowest package that may own them (§4). A `pub` item with no external caller becomes private or is deleted.
3. **Simplicity.** Write for a reader who is new to the project and to MoonBit: no needlessly clever code, and one feature's implementation in one place, so that reading it does not mean jumping between folders. The exception is `logp_and_grad` and the sampler's inner loop, which keep their allocation-free form (§4).
4. **Splitting.** A `.mbt` file over ~500 lines is a smell, not a rule; split only at a logical boundary. Blackbox (`*_test.mbt`) and whitebox (`*_wbtest.mbt`) tests stay separate.
5. **Test adequacy.** §6 holds, on all four targets. After a phase, run the `mutation-testing` skill (its `scripts/moonbit-mutate.mjs`, in a throwaway worktree) on the packages the phase added, read every survivor and record the numbers in PROGRESS.md. The score is not a gate, and a golden's tolerance is never tightened or loosened to move it.
6. **Performance.** Break the run down first (density and gradient, tree building, adaptation, diagnostics). Keep a change only if the measurement shows a win beyond run-to-run noise and the draws stay identical for the same seed (or changing them is the stated purpose). Record what was tried in PROGRESS.md, reverted changes included.
7. **Documentation.** PROGRESS.md, VISION.md, MODEL.md, FORMATS.md and ARCHITECTURE.md match the code; public APIs have `///` doc comments; `.mbti` is regenerated and its diff is the intended public-API change.
8. **Comments.** The default is no comment. Keep what the code cannot show: a formula's source (a MODEL.md section name, a paper), an invariant the compiler does not enforce, a deliberate deviation from the code being ported. A comment is at most three lines: one that needs more suggests that the structure or the code is too hard to follow, so fix that first. What explains a design belongs in `docs/dev/`, not in a comment. No phase codes, no narration of the past, and no comments between the fields, variants or arms of a struct, enum or match that break up the list. The exception is the TSDoc on the fields of the npm package's public types, which editors show on hover; it too is at most three lines.
9. **Current MoonBit.** Migrate deprecated constructs instead of suppressing warnings; verify against `moon ide doc` and local sources, not memory (the `moonbit-refactoring` skill helps); land formatting changes from a toolchain bump on their own.
10. **Security.** §8 on the touched area.

Validation afterwards: the loop of §1 with `moon check --target all --deny-warn`.

## 8. Security check

When the user says **「セキュリティチェック」 / "security check"**, as the last lens of every refactor (§7), and before adding or upgrading a dependency or cutting a release, follow the `security-check` skill: findings reported as a list (severity, location, fix) before any code changes. The subsections are numbered as the skill's and hold what this repository adds.

### 8.1 Dependencies and supply chain
- Before adding a package, besides the skill's checks, confirm **that it makes no network request at run time**, and note the addition in PROGRESS.md. Prefer no new dependency when a few lines will do.
- npm: exact versions (`--save-exact`), a committed lockfile, `npm ci` in CI, `npm audit` in every directory with a `package.json`.
- MoonBit deps (`moon.mod` `import`): pin versions and review the source of a new mooncakes package before depending on it. The toolchain is pinned in `scripts/toolchain.env`; raising it is the user's decision.
- Sources to port from are read in `.repos/`, never executed.

### 8.2 Untrusted input (CSV)
Every file a user drops is untrusted:
- **CSV**: cap file size, rows, columns and field length before allocating; quoted fields and embedded newlines cannot loop forever; a cell that fails to parse is reported, never coerced to 0.
- **Formula injection**: anything written to CSV for a spreadsheet prefixes cells starting with `=`, `+`, `-`, `@`, tab or carriage return.
- **What an application stores and reads back** is the application's to check: `JSON.parse` only, the shape and every array length validated before use, `__proto__` keys kept out of maps, a file that fails refused whole.
- **Linear memory**: raw-address load and store in `wasmio` validate every offset and length against the region they own.

### 8.3 Web platform
- No `innerHTML`/`outerHTML`/`insertAdjacentHTML` with data from files (channel names, file names, column headers). The package writes no HTML; an application that shows data from files must escape it.
- A strict CSP: no `eval`, no `new Function`, `connect-src 'none'`, workers from the same origin. The package's browser check runs under that policy but for the fetch of the wasm (`bench/checks/chromium.mjs`).
- `postMessage` handlers check message shape and type and ignore unknown messages.
- The package writes nothing to storage. Nothing that describes the data goes to `localStorage`, cookies or the URL.

### 8.4 Repo and tooling hygiene
- No secrets, tokens, personal data or client data in code, fixtures, results or commit messages. Real data is used on the dev machine only, under the gitignored `bench/fixtures/private/`, and what is written about it in PROGRESS.md cannot identify the client.
- Ported code keeps its license header and a `NOTICE` entry (VISION §7). License review is part of the dependency check.

## 9. Claude Code on the web

`docs/dev/CLOUD.md` has the environment and what differs there. In short: only the repo carries over (no local memory, plugins or skills, which is why §2's standing instructions and the checklists of §7 and §8 live here); if `moon` is missing, run `scripts/setup.sh` first; the validation loop and the goldens run there, time measurements and real data do not.

## 10. Things to avoid

- ❌ Planning docs outside VISION.md / PROGRESS.md.
- ❌ Any network request after load, or a dependency that makes one.
- ❌ Real data, or anything derived from it that could identify a client, in the repository.
- ❌ Withholding a result because the data is thin, or showing a number without its label.
- ❌ Editing a golden by hand, or loosening its pass condition.
- ❌ Changing a prior, default or threshold without measurements and the user's confirmation.
- ❌ Speed or size claims without a `bench/` script and a results JSON.
- ❌ Adding dependencies without the §8.1 check and a note in PROGRESS.md.
- ❌ Suppressing deprecation or `unused_*` warnings instead of fixing them.
- ❌ Skipping `moon fmt` / `moon info` before committing, or bypassing hooks with `--no-verify`.
- ❌ Growing this file: detail goes to `docs/dev/`.
