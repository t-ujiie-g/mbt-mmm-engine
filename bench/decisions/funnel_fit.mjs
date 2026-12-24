// The full run of one model for funnel.py: reads { model, thin }, `model` as the glue takes it, as
// JSON on stdin and writes the summary's labels, the divergent transitions and every thin-th draw.
//   node bench/decisions/funnel_fit.mjs < model.json   (needs npm/dist/engine.wasm)
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { camelKeys, root } from "../lib/harness.mjs";
import { sample, summarised } from "../lib/trials.mjs";
import { defaultPriors } from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";

const { model, thin } = camelKeys(JSON.parse(readFileSync(0, "utf8")));
const e = await instantiate(readFileSync(join(root, "npm/dist/engine.wasm")));
for (const c of model.channels) c.priors = { ...defaultPriors(e, c.variable), ...c.priors };
const { params, chains } = sample(e, model);
const { channels, run } = summarised(e, model, chains);
const draws = chains.flatMap((c) => {
  const kept = [];
  for (let d = 0; d < c.draws.length / params; d += thin) kept.push(Array.from(c.draws.slice(d * params, (d + 1) * params)));
  return kept;
});
process.stdout.write(JSON.stringify({ run, channels: channels.map((c) => ({ ...c.reliability, contribution: c.contribution })), draws }));
