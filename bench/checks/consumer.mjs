// The npm package packed and installed in an empty project: typed, then run in Node and in Chromium
// from Vite's dev server and build, with the same results; exits with 1 when a check fails (CI).
//   node bench/checks/consumer.mjs
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cpSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium } from "playwright";
import { build, createServer, preview } from "vite";
import { buildPackage, root } from "../lib/repo.mjs";

const SETTINGS = { seed: 20261224, chains: 2, warmup: 40, draws: 20, multipliers: [0, 1] };
// A run is far shorter than this: a process that has not ended by then was kept alive by a worker.
const TIMEOUT_MS = 120_000;

const project = mkdtempSync(join(tmpdir(), "mbt-mmm-consumer-"));
const run = (command, args, cwd = project) => execFileSync(command, args, { cwd, encoding: "utf8", timeout: TIMEOUT_MS, maxBuffer: 2 ** 26, stdio: ["ignore", "pipe", "inherit"] });
const write = (file, text) => writeFileSync(join(project, file), text);

function install() {
  buildPackage();
  const [{ filename, files, size }] = JSON.parse(run("npm", ["pack", "--json", "--pack-destination", project], join(root, "npm")));
  write("package.json", JSON.stringify({ name: "consumer", private: true, type: "module" }));
  run("npm", ["install", "--offline", "--no-audit", "--no-fund", `./${filename}`]);
  cpSync(join(root, "bench/checks/consumer_steps.ts"), join(project, "steps.ts"));
  cpSync(join(root, "bench/fixtures/synthetic/weekly_3ch.csv"), join(project, "public/weekly_3ch.csv"));
  console.log(`packed: ${files.length} files, ${Math.round(size / 1024)} KB`);
}

// JSON has no NaN or Infinity: they are compared by name.
const RESULT = `JSON.stringify(await steps(bytes, ${JSON.stringify(SETTINGS)}), (_, v) => (typeof v === "number" && !Number.isFinite(v) ? String(v) : v))`;

function typed() {
  for (const [module, moduleResolution] of [["ESNext", "Bundler"], ["NodeNext", "NodeNext"]]) {
    write("tsconfig.json", JSON.stringify({ compilerOptions: { module, moduleResolution, target: "ES2022", lib: ["ES2022", "DOM"], types: [], strict: true, noEmit: true }, files: ["steps.ts"] }));
    run(join(root, "npm/node_modules/.bin/tsc"), ["-p", "tsconfig.json"]);
  }
  console.log("typed, for a bundler and for Node");
}

function inNode() {
  write("main.mjs", `import { readFile } from "node:fs/promises";\nimport { steps } from "./steps.ts";\nconst bytes = await readFile("public/weekly_3ch.csv");\nprocess.stdout.write(${RESULT});\n`);
  const results = run("node", ["main.mjs"]);
  write("stopped.mjs", STOPPED);
  assert.deepEqual(JSON.parse(run("node", ["stopped.mjs"])), ["CancelledError", "CancelledError", "ENOENT"]);
  return results;
}

// A run cancelled, a worker script and a wasm that are not there: each rejects, and the process ends.
const STOPPED = `import { Engine } from "mbt-mmm";
const why = (promise) => promise.then(() => "resolved", (error) => error.code ?? error.name);
const kpi = Array.from({ length: 60 }, (_, t) => 100 + (t % 7));
const engine = await Engine.start({ wasmUrl: "node_modules/mbt-mmm/dist/engine.wasm" });
const sampling = engine.sample({ kpi, controls: [], channels: [], periodsPerYear: 52 }, { seed: 1, chains: 2 });
setTimeout(() => sampling.cancel(), 50);
const found = [await why(sampling.result), await why((await Engine.start({ workerUrl: "none.js" })).priorSteps()), await why(Engine.start({ wasmUrl: "none.wasm" }))];
engine.close();
process.stdout.write(JSON.stringify(found));
`;

async function inPage(browser, url) {
  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.goto(url);
  await page.waitForFunction(() => document.title !== "running", undefined, { timeout: TIMEOUT_MS }).catch((error) => errors.push(error.message));
  assert.deepEqual(errors, [], url);
  const text = await page.evaluate(() => document.body.textContent);
  await page.close();
  return text;
}

async function inVite(expected) {
  write("index.html", '<!doctype html><meta charset="utf-8"><title>running</title><body></body><script type="module" src="/main.js"></script>');
  write("main.js", `import { steps } from "./steps.ts";\nconst bytes = new Uint8Array(await (await fetch("/weekly_3ch.csv")).arrayBuffer());\ntry {\n  document.body.textContent = ${RESULT};\n} catch (error) {\n  document.body.textContent = String(error);\n}\ndocument.title = "done";\n`);
  const config = { root: project, configFile: false, logLevel: "warn" };
  const browser = await chromium.launch();
  try {
    const dev = await createServer({ ...config, server: { host: "127.0.0.1", port: 0 } });
    await dev.listen();
    const developed = await inPage(browser, dev.resolvedUrls.local[0]);
    await dev.close();
    assert.equal(developed, expected);
    console.log("Vite's dev server: identical to Node");
    await build(config);
    const served = await preview({ ...config, preview: { host: "127.0.0.1", port: 0 } });
    const built = await inPage(browser, served.resolvedUrls.local[0]);
    await served.close();
    assert.equal(built, expected);
    console.log("Vite's build: identical to Node");
  } finally {
    await browser.close();
  }
}

try {
  install();
  typed();
  const expected = inNode();
  const { done, results } = JSON.parse(expected);
  assert.deepEqual(done, [[60, 60], 60]);
  assert.equal(results.channels.length, 3);
  console.log("Node: from the file to the results; the process ends by itself, after a cancelled run too");
  await inVite(expected);
} finally {
  rmSync(project, { recursive: true, force: true });
}
