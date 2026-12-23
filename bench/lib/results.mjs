// What a measurement writes to bench/results/<name>.json: the date, the engine commit and its body.
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { cpus } from "node:os";
import { join } from "node:path";
import { root } from "./repo.mjs";

// The commit the engine was built from, marked when the working tree differs outside bench/results.
export function engineCommit() {
  const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
  return git("rev-parse", "--short", "HEAD") + (git("status", "--porcelain", "--", ".", ":!bench/results") ? " with uncommitted changes" : "");
}

// The machine a time was measured on (AGENTS.md §5).
export const machine = () => `${cpus()[0].model}, ${process.platform} ${process.arch}`;

export const moonVersion = () => execFileSync("moon", ["version"], { encoding: "utf8" }).trim();

// The first 16 hex digits of the SHA-256 of `text`: a fingerprint of the bits a step returned.
export const fingerprint = (text) => createHash("sha256").update(text).digest("hex").slice(0, 16);

// The fingerprint of a value as JSON.
export const fingerprintOf = (value) => fingerprint(JSON.stringify(value ?? null));

export const resultFile = (name) => join(root, "bench/results", `${name}.json`);

// JSON has no infinity and no NaN: stringify writes them as strings, readResult reads them back.
const NOT_FINITE = { Infinity, "-Infinity": -Infinity, NaN };
export const stringify = (value, indent) => JSON.stringify(value, (_, v) => (typeof v === "number" && !Number.isFinite(v) ? String(v) : v), indent);

// The result bench/results/<name>.json as it was measured.
export const readResult = (name) => JSON.parse(readFileSync(resultFile(name), "utf8"), (_, v) => (typeof v === "string" && Object.hasOwn(NOT_FINITE, v) ? NOT_FINITE[v] : v));

// Writes `{ measured, engine_commit, ...body }`; `body` may carry both, as a run read back does.
export function writeResult(name, body) {
  const out = { measured: new Date().toISOString().slice(0, 10), engine_commit: engineCommit(), ...body };
  writeFileSync(resultFile(name), stringify(out, 1) + "\n");
  console.log(`bench/results/${name}.json`);
}
