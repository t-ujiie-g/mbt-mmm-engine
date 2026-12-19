// The npm package in Chromium at the size of the time target of VISION §2: weekly_10ch.csv (156
// weeks, 10 channels) from its bytes to a run under the engine's defaults (4 chains of 1,000 +
// 2,000 transitions, a worker per chain, seed 1), its reallocation and fit, kept in OPFS; then,
// after a reload, the kept run read back with no computing (VISION §2: within a second) and its
// fit. Also the sizes of what npm/dist ships, raw and gzip. Writes
// bench/results/npm_timing.json. Run alone on the dev machine.
//
//   node npm/timing.mjs        (from bench/; builds npm/ first)
import { execFileSync } from "node:child_process";
import { readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { cpus } from "node:os";
import { join, relative } from "node:path";
import { gzipSync } from "node:zlib";
import { chromium } from "playwright";
import { root } from "../lib/harness.mjs";

const SEED = 1;
execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
const dist = join(root, "npm/dist");
const csv = readFileSync(join(root, "bench/fixtures/synthetic/weekly_10ch.csv"));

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

const CSP = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; connect-src 'self'";
const FILES = {
  "/": ["text/html", '<!doctype html><meta charset="utf-8"><title>timing</title><script type="module" src="/timing.js"></script>'],
  "/timing.js": ["text/javascript", readFileSync(join(root, "bench/npm/timing.js"))],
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
  await page.waitForFunction(() => typeof window.runAndKeep === "function");
  const run = await page.evaluate(([bytes, seed]) => window.runAndKeep(bytes, seed), [Array.from(csv), SEED]);
  console.log("run", JSON.stringify(run));
  await page.reload();
  await page.waitForFunction(() => typeof window.reopen === "function");
  const reopen = await page.evaluate(([p, r]) => window.reopen(p, r), [run.projectId, run.runId]);
  console.log("reopen", JSON.stringify(reopen));

  const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
  const results = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: git("rev-parse", "--short", "HEAD") + (git("status", "--porcelain", "--", ".", ":!bench/results") ? " with uncommitted changes" : ""),
    machine: `${cpus()[0].model}, ${process.platform} ${process.arch}, ${cpus().length} cores`,
    browser: `${browser.browserType().name()} ${browser.version()} (headless shell)`,
    dataset: "weekly_10ch (156 weeks, 10 channels, 1 control)",
    sampler: "the engine's defaults: 4 chains of 1,000 + 2,000 transitions, a worker per chain, seed 1",
    run: { ...run, projectId: undefined, runId: undefined },
    reopen,
    sizes: { "npm/dist": sizes(dist) },
  };
  writeFileSync(join(root, "bench/results/npm_timing.json"), JSON.stringify(results, null, 1) + "\n");
  console.log("bench/results/npm_timing.json");
} finally {
  await browser.close();
  server.close();
}
