// The runs behind the labels of the results per geo: on the geo trials, each geo's ROI beside the
// truth, with what a rule may read of it. geo_effects_report.mjs reads them.
//   node bench/decisions/geo_effects.mjs [--first-seed F] [--seeds N]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { essBulk, rhat } from "../lib/diagnostics.mjs";
import { engineCommit, writeResult } from "../lib/results.mjs";
import { short, sum } from "../lib/stats.mjs";
import { SEED, answerJobs, modelOf, runAll, sample, trialData } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

// Half the default warm-up and draws, as geo_labels.mjs.
const SAMPLER = { ...DEFAULT_SAMPLER, warmup: 500, draws: 1000 };

const points = ({ q05, q50, q95 }) => [q05, q50, q95].map(short);

function runTrial(e, trial) {
  const C = trial.channels.length;
  const G = trial.geos;
  const model = { ...modelOf(e, trial), population: trial.population };
  const { params, chains } = sample(e, model, SAMPLER);
  glue.build(e, model);
  const found = glue.summarise(e, chains, [1], trial.weeks, C);
  const geos = glue.geoResults(e, G, C, { first: 0, periods: trial.weeks });

  // z and log_eta follow the national vector (MODEL.md "Parameter vector").
  const config = glue.defaultConfig(e, trial.weeks, trial.periods_per_year);
  const logEta = 3 * C + config.nKnots + 2 * config.fourierOrder + 1;
  const drawsOf = (p) => chains.map(({ draws }) => Float64Array.from({ length: SAMPLER.draws }, (_, d) => draws[d * params + p]));
  const channels = trial.channels.flatMap((name, c) => {
    if (trial.true.geo_roi[c] === null) return [];
    const { reliability, roi } = found.channels[c];
    const eta = drawsOf(logEta + c).flatMap((x) => Array.from(x, Math.exp));
    const spent = trial.spend[c].map(sum);
    return {
      name,
      label: reliability.label,
      flags: reliability.flags,
      roi: points(roi),
      true: short(trial.true.roi[c]),
      eta: short(sum(eta) / eta.length),
      local_share: short(trial.inputs.channels[c].local_share),
      geos: geos.map(({ channels: of }, g) => {
        const z = drawsOf(logEta + C + g * C + c);
        const all = z.flatMap((x) => Array.from(x));
        const mean = sum(all) / all.length;
        return {
          roi: points(of[c].roi),
          true: short(trial.true.geo_roi[c][g]),
          above: of[c].above,
          z_sd: short(Math.sqrt(sum(all.map((v) => (v - mean) ** 2)) / all.length)),
          rhat: short(rhat(z)),
          ess_bulk: short(essBulk(z)),
          spend_share: short(spent[g] / sum(spent)),
        };
      }),
    };
  });
  const { name, kind, effect, weeks, seed } = trial;
  return { name, kind, effect, geos: G, weeks, seed, divergent: found.run.divergent, channels };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const first = option("--first-seed", 0);
  const seeds = option("--seeds", 2);
  const commit = engineCommit();
  const trials = trialData("geo", "--first", first, "--count", seeds);
  const runs = await runAll(new URL(import.meta.url), trials, (progress) => console.log(progress), {});
  writeResult(`geo_effects-seeds-${first}-${first + seeds - 1}`, { engine_commit: commit, sampler: { ...SAMPLER, seed: SEED }, trials: trials.length, runs });
}
