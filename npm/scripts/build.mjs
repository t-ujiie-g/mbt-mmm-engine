// Builds dist/: index.js (the API), worker.js (the worker and the engine glue) and engine.wasm, with
// the declarations of index.js. Usage: node scripts/build.mjs
import { execFileSync } from "node:child_process";
import { copyFile, mkdir, rm } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";

const PKG = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const ROOT = path.dirname(PKG);
const DIST = path.join(PKG, "dist");

// No wasm-opt on wasm-gc builds (AGENTS.md §4).
execFileSync("moon", ["build", "engine_worker", "--target", "wasm-gc", "--release"], { cwd: ROOT, stdio: "inherit" });
await rm(DIST, { recursive: true, force: true });
await mkdir(DIST);
await copyFile(path.join(ROOT, "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm"), path.join(DIST, "engine.wasm"));
const common = { bundle: true, minify: true, format: "esm", target: "es2022", logLevel: "warning", legalComments: "none" };
await build({ ...common, entryPoints: [path.join(PKG, "src/index.ts")], outfile: path.join(DIST, "index.js") });
await build({ ...common, entryPoints: [path.join(PKG, "src/worker.ts")], outfile: path.join(DIST, "worker.js") });
execFileSync(path.join(PKG, "node_modules/.bin/tsc"), ["-p", "tsconfig.build.json"], { cwd: PKG, stdio: "inherit" });
