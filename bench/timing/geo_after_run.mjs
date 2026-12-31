// What the calls of a geo model take after a run: the results per geo and the next move. Dev machine only,
// alone. The draws are the mode with a small spread, not a run: neither call's work depends on their values.
//   node bench/timing/geo_after_run.mjs [--check]   (--check: once, writes nothing)
import { readFileSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { flag } from "../lib/args.mjs";
import { WEEKS_PER_YEAR, readDescription, readGeoDataset, readGolden } from "../lib/harness.mjs";
import { buildPackage } from "../lib/repo.mjs";
import { fingerprintOf, machine, moonVersion, writeResult } from "../lib/results.mjs";
import { median, round1 } from "../lib/stats.mjs";
import { SEED } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const REPEATS = flag("--check") ? 1 : 3;
// The last is the longest that MAX_GEO_PLAN leaves 47 geos.
const HORIZONS = [13, 26, 52, 85];
const SPREAD = 0.05;

const e = await instantiate(readFileSync(buildPackage()));

function measure(f) {
  const ms = [];
  let out;
  for (let i = 0; i < REPEATS; i++) {
    const start = performance.now();
    out = f();
    ms.push(performance.now() - start);
  }
  return { ms: ms.map(round1), ms_median: round1(median(ms)), fingerprint_sha256: fingerprintOf(out) };
}

function chainsAround(mode) {
  let state = SEED;
  const uniform = () => (state = (state * 48271) % 2147483647) / 2147483647;
  const one = () => ({ divergent: 0, draws: Float64Array.from({ length: mode.length * DEFAULT_SAMPLER.draws }, (_, i) => mode[i % mode.length] + SPREAD * (uniform() - 0.5)) });
  return Array.from({ length: DEFAULT_SAMPLER.chains }, one);
}

function measured(name) {
  const d = readGeoDataset(name, readGolden("geo.json")[name] ?? readDescription(name));
  const channels = d.channels.map((c, i) => ({ ...c, spend: d.spend[i], media: d.media[i], frequency: d.frequency[i] }));
  const [G, C, T] = [d.geos.length, channels.length, d.kpi[0].length];
  glue.build(e, { kpi: d.kpi, population: d.population, controls: d.controls, channels, periodsPerYear: WEEKS_PER_YEAR });
  glue.pool(e, chainsAround(Array.from(glue.quick(e))));
  const last = (series, H) => glue.rowsOf(series).map((row) => row.slice(-H));
  const plan = (H) => ({ horizon: H, controls: d.controls.map(() => null), media: d.media.map((m) => last(m, H)), frequency: d.frequency.map((f) => last(f, H)), seed: 0 });
  const rows = d.media.map((m) => glue.rowsOf(m).length);
  const steps = {
    geo_results: measure(() => glue.geoResults(e, G, C, { first: 0, periods: T })),
    geo_results_span: measure(() => glue.geoResults(e, G, C, { first: T - 13, periods: 13 })),
    ...Object.fromEntries(HORIZONS.map((H) => [`next_move_${H}`, measure(() => glue.nextMove(e, d.controls.length, C, plan(H), 0, rows))])),
  };
  for (const [step, m] of Object.entries(steps)) console.log(`${name} ${step}: ${m.ms.join(", ")} ms ${m.fingerprint_sha256}`);
  return { geos: G, periods: T, channels: C, steps };
}

const datasets = Object.fromEntries(["geo_skewed", "geo_47"].map((name) => [name, measured(name)]));
if (!flag("--check")) {
  writeResult("geo_after_run", {
    machine: machine(),
    runtime: `node ${process.version}`,
    moon: moonVersion(),
    draws: DEFAULT_SAMPLER.chains * DEFAULT_SAMPLER.draws,
    horizons: HORIZONS,
    datasets,
  });
}
