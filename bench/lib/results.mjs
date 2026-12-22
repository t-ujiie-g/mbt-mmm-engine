// What a measurement writes to bench/results/<name>.json: the date, the engine commit and its body.
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { writeFileSync } from "node:fs";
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

// Writes `{ measured, engine_commit, ...body }`; `body` may carry both, as a run read back does.
// `replacer` is JSON.stringify's.
export function writeResult(name, body, replacer = null) {
  const out = { measured: new Date().toISOString().slice(0, 10), engine_commit: engineCommit(), ...body };
  writeFileSync(join(root, "bench/results", `${name}.json`), JSON.stringify(out, replacer, 1) + "\n");
  console.log(`bench/results/${name}.json`);
}
