// The npm package in Chromium at the size of the time target: weekly_10ch.csv from its bytes to a
// run and the plans on it, the same of the 10 geos of geo_skewed; and the sizes of what npm/dist ships.
// Dev machine only, alone.
//   node bench/timing/npm.mjs
//   node bench/timing/npm.mjs --warmup W --draws D   (checks the script; writes nothing)
import { readFileSync, readdirSync, statSync } from "node:fs";
import { createServer } from "node:http";
import { cpus } from "node:os";
import { join, relative } from "node:path";
import { gzipSync } from "node:zlib";
import { chromium } from "playwright";
import { option } from "../lib/args.mjs";
import { CSP } from "../lib/policy.mjs";
import { buildPackage, root } from "../lib/repo.mjs";
import { machine, writeResult } from "../lib/results.mjs";
import { SEED } from "../lib/trials.mjs";

buildPackage();
const dist = join(root, "npm/dist");
const dataset = (name) => Array.from(readFileSync(join(root, "bench/fixtures/synthetic", `${name}.csv`)));
const geoFiles = { local: dataset("geo_skewed"), national: dataset("geo_skewed_national"), population: dataset("geo_skewed_population") };
const warmup = option("--warmup", null);
const draws = option("--draws", null);
const checking = warmup !== null || draws !== null;
const settings = checking ? { seed: SEED, warmup: warmup ?? 1000, draws: draws ?? 2000 } : { seed: SEED };

// The files of `dir` that ship (no declarations, no maps), each raw and gzip (level 9).
function sizes(dir) {
  const out = {};
  const walk = (d) => {
    for (const name of readdirSync(d).sort()) {
      const path = join(d, name);
      if (statSync(path).isDirectory()) walk(path);
      else if (!/\.(d\.ts|map)$/.test(name)) {
        const bytes = readFileSync(path);
        out[relative(dir, path)] = { bytes: bytes.length, gzip: gzipSync(bytes, { level: 9 }).length };
      }
    }
  };
  walk(dir);
  const total = Object.values(out).reduce((a, s) => ({ bytes: a.bytes + s.bytes, gzip: a.gzip + s.gzip }), { bytes: 0, gzip: 0 });
  return { files: out, total };
}

const FILES = {
  "/": ["text/html", '<!doctype html><meta charset="utf-8"><title>timing</title><script type="module" src="/timing.js"></script>'],
  "/timing.js": ["text/javascript", readFileSync(join(root, "bench/timing/npm_page.js"))],
  "/dist/index.js": ["text/javascript", readFileSync(join(dist, "index.js"))],
  "/dist/worker.js": ["text/javascript", readFileSync(join(dist, "worker.js"))],
  "/dist/engine.wasm": ["application/wasm", readFileSync(join(dist, "engine.wasm"))],
};
const server = createServer((request, response) => {
  const file = request.method === "GET" ? FILES[request.url] : undefined;
  if (!file) return response.writeHead(404).end();
  response.writeHead(200, { "content-type": file[0], "content-security-policy": CSP }).end(file[1]);
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const origin = `http://127.0.0.1:${server.address().port}`;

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
  server.close();
}
