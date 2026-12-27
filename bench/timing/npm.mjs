// The npm package in Chromium at the size of the time target, and the sizes of what npm/dist ships.
// Dev machine only, alone; with the options it checks the script and writes nothing.
//   node bench/timing/npm.mjs [--warmup W --draws D]
import { readFileSync } from "node:fs";
import { cpus } from "node:os";
import { join } from "node:path";
import { chromium } from "playwright";
import { option } from "../lib/args.mjs";
import { buildPackage, root } from "../lib/repo.mjs";
import { machine, writeResult } from "../lib/results.mjs";
import { servePackage } from "../lib/serve.mjs";
import { sizes } from "../lib/sizes.mjs";
import { SEED } from "../lib/trials.mjs";

buildPackage();
const dist = join(root, "npm/dist");
const dataset = (name) => Array.from(readFileSync(join(root, "bench/fixtures/synthetic", `${name}.csv`)));
const geoFiles = { local: dataset("geo_skewed"), national: dataset("geo_skewed_national"), population: dataset("geo_skewed_population") };
const warmup = option("--warmup", null);
const draws = option("--draws", null);
const checking = warmup !== null || draws !== null;
const settings = checking ? { seed: SEED, warmup: warmup ?? 1000, draws: draws ?? 2000 } : { seed: SEED };

const { origin, close } = await servePackage({ "/timing.js": "bench/timing/npm_page.js" });

const browser = await chromium.launch();
try {
  const page = await (await browser.newContext()).newPage();
  page.on("pageerror", (e) => {
    throw e;
  });
  await page.goto(origin + "/");
  await page.waitForFunction(() => typeof window.run === "function");
  const run = await page.evaluate(([bytes, s]) => window.run(bytes, s), [dataset("weekly_10ch"), settings]);
  console.log("run", JSON.stringify(run));
  const geo = await page.evaluate(([files, s]) => window.runGeo(files, s), [geoFiles, settings]);
  console.log("geo", JSON.stringify(geo));
  console.log("npm/dist", JSON.stringify(sizes(dist)));

  if (!checking) writeResult("npm_timing", {
    machine: `${machine()}, ${cpus().length} cores`,
    browser: `${browser.browserType().name()} ${browser.version()} (headless shell)`,
    dataset: "weekly_10ch (156 weeks, 10 channels, 1 control)",
    sampler: "the engine's defaults: 4 chains of 1,000 + 2,000 transitions, a worker per chain, seed 1",
    run,
    geo: { dataset: "geo_skewed (10 geos, 104 weeks, 4 channels, 2 controls)", run: geo },
    sizes: { "npm/dist": sizes(dist) },
  });
} finally {
  await browser.close();
  close();
}
