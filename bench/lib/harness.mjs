// What the measurement scripts in bench/ share: building the bench entry, reading the synthetic
// datasets, and running one measuring function in Node and in every browser that opens a local
// page. Results go to bench/results/<name>.json with the machine and the engine commit.
import { execFileSync } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { cpus, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

export const root = dirname(dirname(dirname(fileURLToPath(import.meta.url))));
export const WEEKS_PER_YEAR = 365.25 / 7;
export const MODELLED = ["weekly_3ch", "weekly_low", "weekly_short"];
// The datasets of channels.json, whose channels are more than spend with an ROI.
export const DESCRIBED = ["weekly_mixed", "weekly_count"];
const WASM = "_build/wasm-gc/release/build/bench/entry/entry.wasm";
const PORT = 8377;

const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();

export function buildEntry(dir = root) {
  execFileSync("moon", ["build", "--target", "wasm-gc", "--release"], { cwd: dir, stdio: "pipe" });
  return readFileSync(join(dir, WASM));
}

// Builds the entry in a copy of the tree with some files replaced, leaving the working tree alone.
export function buildEntryWith(replacements) {
  const dir = mkdtempSync(join(tmpdir(), "mbt-mmm-bench-"));
  try {
    const listed = execFileSync("git", ["ls-files", "--cached", "--others", "--exclude-standard"], {
      cwd: root,
      encoding: "utf8",
    });
    for (const file of listed.trim().split("\n")) cpSync(join(root, file), join(dir, file));
    for (const [file, text] of Object.entries(replacements)) writeFileSync(join(dir, file), text);
    return buildEntry(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

export function readGolden(name) {
  return JSON.parse(readFileSync(join(root, "bench/golden", name), "utf8"));
}

function controlsInGolden(name) {
  const golden = readGolden("logp_grad.json")[name];
  return golden.base_columns.length - golden.config.n_knots - 2 * golden.config.fourier_order;
}

// A dataset by column, with `extra` (the golden values a measurement compares with) merged in.
// The number of control columns comes from logp_grad.json; a dataset that golden does not hold
// passes `nControls`.
export function readDataset(name, extra = {}, nControls = controlsInGolden(name)) {
  const lines = readFileSync(join(root, "bench/fixtures/synthetic", `${name}.csv`), "utf8").trim().split("\n");
  const header = lines[0].split(",");
  const rows = lines.slice(1).map((line) => line.split(",").map(Number));
  const column = (i) => rows.map((row) => row[i]);
  const indices = header.map((_, i) => i).slice(2);
  return {
    name,
    kpi: column(1),
    spend: indices.slice(0, indices.length - nControls).map(column),
    controls: indices.slice(indices.length - nControls).map(column),
    ...extra,
  };
}

// The description of a timing-only dataset whose channels are more than spend with an ROI, which
// make_fixtures.py --timed writes beside its CSV with the keys of an entry of channels.json.
export function readDescription(name) {
  return JSON.parse(readFileSync(join(root, "bench/fixtures/synthetic", `${name}.json`), "utf8"));
}

// A dataset with a description of its channels (MODEL.md "Channels"): an entry of channels.json
// or what readDescription() returns. The columns are found by the names the description gives;
// a channel without a column for its variable has its spend as its variable.
export function readDescribed(name, description, extra = {}) {
  const lines = readFileSync(join(root, "bench/fixtures/synthetic", `${name}.csv`), "utf8").trim().split("\n");
  const header = lines[0].split(",");
  const rows = lines.slice(1).map((line) => line.split(","));
  const zeros = rows.map(() => 0);
  const column = (title) => {
    const i = header.indexOf(title);
    if (i < 0) throw new Error(`${name}.csv has no column ${title}`);
    return rows.map((row) => Number(row[i]));
  };
  const { config, base_columns: base } = description;
  const series = description.channels.map(({ columns }) => {
    const spend = "spend" in columns ? column(columns.spend) : zeros;
    return {
      spend,
      media: "media" in columns ? column(columns.media) : spend,
      frequency: "frequency" in columns ? column(columns.frequency) : zeros,
    };
  });
  return {
    name,
    kpi: column("kpi"),
    spend: series.map((s) => s.spend),
    media: series.map((s) => s.media),
    frequency: series.map((s) => s.frequency),
    controls: base.slice(config.n_knots + 2 * config.fourier_order).map(column),
    channels: description.channels.map(({ variable, effect, priors }) => ({ variable, effect, priors })),
    kpi_value: description.kpi_value,
    ...extra,
  };
}

// The baseline the synthetic datasets carry, fixed with them (`fixture_config` of
// bench/reference/synthetic.py; MODEL.md "Defaults"): their goldens are of this model, whatever the
// defaults are, and the seasonal prior and the correlation of groups were measured against it. The
// flat seasonal prior and independent groups.
export function fixtureConfig(nTimes, periodsPerYear) {
  const whole = Math.floor(periodsPerYear);
  return {
    n_knots: Math.floor(nTimes / whole) + 1,
    fourier_order: nTimes >= 2 * whole ? 2 : nTimes >= whole ? 1 : 0,
    period: periodsPerYear,
    max_lag: 8,
    season_sd: 5,
    season_power: 0,
    group_rho: 0,
  };
}

// Runs in the page too, so it uses nothing of Node: feeds a dataset to the entry and builds its
// model, from the description of its channels when it has one.
export function loadDataset(e, dataset, weeksPerYear) {
  e.bench_reset();
  dataset.kpi.forEach((v) => e.bench_push_kpi(v));
  dataset.spend.forEach((series, c) => series.forEach((v) => e.bench_push_spend(c, v)));
  dataset.controls.forEach((series, j) => series.forEach((v) => e.bench_push_control(j, v)));
  if (!dataset.channels) return e.bench_build(weeksPerYear);
  dataset.media.forEach((series, c) => series.forEach((v) => e.bench_push_media(c, v)));
  dataset.frequency.forEach((series, c) => series.forEach((v) => e.bench_push_frequency(c, v)));
  // The order of the fields of the engine's Priors, as build_channels reads them
  // (bench/entry/logp.mbt).
  const priors = ["roi_mu", "roi_sd", "share_a", "share_b", "alpha_a", "alpha_b", "ec_mu", "ec_sd", "slope_mu", "slope_sd"];
  dataset.channels.forEach((channel, c) => {
    e.bench_push_channel(channel.variable === "reach_frequency" ? 1 : 0, channel.effect === "share" ? 1 : 0);
    priors.forEach((key) => e.bench_push_prior(c, channel.priors[key]));
  });
  return e.bench_build_channels(weeksPerYear, dataset.kpi_value);
}

// Also runs in the page: the bits of a double as 16 hex digits.
export function hex(x) {
  const bits = new BigUint64Array(1);
  new Float64Array(bits.buffer)[0] = x;
  return bits[0].toString(16).padStart(16, "0");
}

function page(variantNames, measure, token) {
  return `<!doctype html><meta charset="utf-8"><title>mbt-mmm bench</title><pre id="log">measuring…</pre>
<script type="module">
${loadDataset.toString()}
${hex.toString()}
${measure.toString()}
const datasets = await (await fetch("/datasets.json")).json();
const result = { user_agent: navigator.userAgent, variants: {} };
for (const variant of ${JSON.stringify(variantNames)}) {
  const bytes = await (await fetch("/" + variant + ".wasm")).arrayBuffer();
  result.variants[variant] = await ${measure.name}(bytes, datasets, ${WEEKS_PER_YEAR});
}
await fetch("/result?run=${token}", { method: "POST", body: JSON.stringify(result) });
document.getElementById("log").textContent = "done";
</script>`;
}

function serve(variants, datasets, measure, onReport) {
  // A page left open from an earlier run of a script reports to the same port when it ends;
  // the token tells this run's pages from it.
  const token = randomUUID();
  const files = { "/": ["text/html", page(Object.keys(variants), measure, token)] };
  files["/datasets.json"] = ["application/json", JSON.stringify(datasets)];
  for (const [name, bytes] of Object.entries(variants)) files[`/${name}.wasm`] = ["application/wasm", bytes];
  // A page of another site can reach 127.0.0.1 under a name of its own (DNS rebinding); its
  // requests carry that name in Host and are refused.
  const hosts = new Set([`127.0.0.1:${PORT}`, `localhost:${PORT}`]);
  createServer((request, response) => {
    if (!hosts.has(request.headers.host)) {
      response.writeHead(403).end();
      return;
    }
    if (request.method === "POST" && request.url === `/result?run=${token}`) {
      let body = "";
      request.on("data", (chunk) => {
        body += chunk;
        if (body.length > 1e6) request.destroy();
      });
      request.on("end", () => {
        try {
          onReport(JSON.parse(body));
        } catch {
          // A malformed report is dropped.
        }
        response.end();
      });
      return;
    }
    // A query string is ignored, so that a browser can be made to load the page anew.
    const file = files[request.url.split("?")[0]];
    if (!file) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { "content-type": file[0] }).end(file[1]);
  }).listen(PORT, "127.0.0.1", () => console.log(`open http://127.0.0.1:${PORT}/ in each browser; Ctrl-C when done`));
}

// Measures every variant (name -> wasm bytes) in Node, and with --browsers in each browser that
// opens the page. `measure(wasmBytes, datasets, weeksPerYear)` returns { datasets, fingerprint }
// and may only use loadDataset, hex and the web platform. `describe` adds facts about a variant.
export async function run({ name, variants, datasets, measure, describe = () => ({}) }) {
  const results = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: git("rev-parse", "--short", "HEAD") + (git("status", "--porcelain") ? " with uncommitted changes" : ""),
    machine: `${cpus()[0].model}, ${process.platform} ${process.arch}`,
    moon: execFileSync("moon", ["version"], { encoding: "utf8" }).trim(),
    variants: Object.fromEntries(Object.entries(variants).map(([k, bytes]) => [k, describe(bytes)])),
    runtimes: {},
  };
  const record = (runtime, measured) => {
    results.runtimes[runtime] = {};
    console.log(runtime);
    for (const [variant, m] of Object.entries(measured)) {
      const fingerprint = createHash("sha256").update(String(m.fingerprint)).digest("hex").slice(0, 16);
      results.runtimes[runtime][variant] = { datasets: m.datasets, fingerprint_sha256: fingerprint };
      console.log(`  ${variant}: ${fingerprint} ${JSON.stringify(m.datasets)}`);
    }
    writeFileSync(join(root, "bench/results", `${name}.json`), JSON.stringify(results, null, 1) + "\n");
  };
  const inNode = {};
  for (const [variant, bytes] of Object.entries(variants)) {
    inNode[variant] = await measure(bytes, datasets, WEEKS_PER_YEAR);
  }
  record(`node ${process.version}`, inNode);
  if (process.argv.includes("--browsers")) {
    serve(variants, datasets, measure, (report) => {
      const names = Object.keys(variants);
      if (typeof report?.user_agent === "string" && names.every((v) => report.variants?.[v])) {
        record(report.user_agent.slice(0, 200), report.variants);
      }
    });
  }
}
