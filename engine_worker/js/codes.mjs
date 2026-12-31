// What the numbers of the wire stand for (engine_worker/codes.mbt, io.mbt), and an export's answer
// read or refused by them (docs/dev/FORMATS.md "Engine exports").
import { Unpacker, readBytes, readOutput } from "./host.mjs";

// Names the engine gives by position: levels, the bits of its flag words, roles, granularities and
// the codes of the flags from the inputs. npm/test/package.test.ts checks them against codes.mbt.
export const LEVELS = ["high", "medium", "low"];
export const FLAGS = [
  "few_active_periods",
  "low_variation",
  "collinear",
  "reported_outcome",
  "no_search_volume",
  "prior_dominated",
  "wide_interval",
  "moderate_interval",
  "not_converged",
  "divergent_transitions",
  "many_divergent_transitions",
  "seasonal_overlap",
  "season_unchecked",
  "small_effect",
  "demand_harvesting",
  "reported_kpi",
  "negative_baseline",
  "trades_off",
  "kpi_like_control",
  "no_geo_variation",
  "kpi_like_mediator",
  "negative_own",
  "daily_carryover",
];
export const INPUT_FLAGS = ["reported_outcome", "no_search_volume", "demand_harvesting", "reported_kpi"];
// The flag `prepareGeo` gives a channel without a series per geo (FORMATS.md "Geography"). It is not
// one of INPUT_FLAGS: the engine's labels do not read it, and `build` leaves it out.
export const NATIONAL_ONLY = "national_only";
export const NEXT_MOVE_FLAGS = ["few_effective_draws", "form_changes", "several_geos"];
export const EVENT_FLAGS = ["short_history", "no_check_windows", "check_windows_off", "check_windows_wide", "kpi_like_control"];
// The variables of a channel (MODEL.md "Channels"), by the number an export takes.
export const VARIABLES = ["media", "reach_frequency", "linear"];
// What a channel's prior is put on (MODEL.md "Channels"), by the number an export takes.
export const EFFECTS = ["roi", "share"];
export const ROLES = ["kpi", "spend", "media", "reach", "frequency", "control", "mediator"];
export const GRANULARITIES = ["day", "week", "month"];
// The order of the fields of a channel's priors (MODEL.md "Priors").
export const PRIOR_KEYS = ["roiMu", "roiSd", "shareA", "shareB", "alphaA", "alphaB", "ecMu", "ecSd", "slopeMu", "slopeSd"];

// The error codes, by the names a caller sees (engine_worker/io.mbt).
export const ERRORS = {
  input: -1,
  data: -2,
  channel: -3,
  scale: -4,
  knots: -5,
  output: -6,
  plan: -7,
  csv: -8,
  prepare: -9,
  national_per_capita: -10,
};

// What the engine refused: `code` the name of its error code, `detail` what ERROR_CSV and
// ERROR_PREPARE carry.
export class EngineError extends Error {
  constructor(code, detail = null) {
    super(`engine: ${code}${detail?.kind ? ` (${detail.kind})` : ""}`);
    this.name = "EngineError";
    this.code = code;
    this.detail = detail;
  }
}

// Returns `code`, what an export returned, or throws the error it stands for.
export function check(e, code) {
  if (code >= 0) return code;
  const name = Object.keys(ERRORS).find((key) => ERRORS[key] === code) ?? `error ${code}`;
  let detail = null;
  if (name === "csv" || name === "prepare") {
    const u = new Unpacker(readBytes(e, e.mmm_error_detail()));
    detail =
      name === "csv"
        ? { kind: u.string(), line: u.i32() }
        : prepareDetail(u);
  }
  throw new EngineError(name, detail);
}

// The detail of ERROR_PREPARE; `geos` is there only when the refusal names some.
function prepareDetail(u) {
  const detail = { kind: u.string(), source: u.string(), count: u.i32(), days: u.i32s() };
  const geos = u.strings();
  return geos.length > 0 ? { ...detail, geos } : detail;
}

export const f64s = (e, code) => readOutput(e, check(e, code));
export const bytes = (e, code) => readBytes(e, check(e, code));

// The names of the bits set in a flag word, `names` in the order of the bits.
export const flagsOf = (names, word) => names.filter((_, bit) => word & (1 << bit));

// The flag word of `flags` (names from the inputs) for mmm_push_channel.
export function flagWord(flags) {
  let word = 0;
  for (const f of flags) {
    if (!INPUT_FLAGS.includes(f)) throw new RangeError(`engine: ${f} is not a flag from the inputs`);
    word |= 1 << FLAGS.indexOf(f);
  }
  return word;
}

// Reads a run of f64s: `take(n)` and `summaries(n)` advance through `out`.
export function cursor(out) {
  let at = 0;
  const take = (n) => out.slice(at, (at += n));
  const one = () => out[at++];
  const summary = () => ({ mean: one(), q05: one(), q50: one(), q95: one() });
  const summaries = (n) => Array.from({ length: n }, summary);
  return { take, one, summary, summaries, at: () => at, end: () => at === out.length };
}
