// The size of what npm/dist ships.
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { gzipSync } from "node:zlib";

// What a page loads; the other files of npm/dist are for Node.
export const IN_BROWSER = ["engine.wasm", "index.js", "worker.js"];

const sum = (sizes) => sizes.reduce((a, s) => ({ bytes: a.bytes + s.bytes, gzip: a.gzip + s.gzip }), { bytes: 0, gzip: 0 });

// The files of `dist` that ship (no declarations, no maps), each raw and gzip (level 9), with the
// sum of all of them and of those a page loads.
export function sizes(dist) {
  const files = {};
  for (const name of readdirSync(dist).sort()) {
    if (/\.(d\.ts|map)$/.test(name)) continue;
    const bytes = readFileSync(join(dist, name));
    files[name] = { bytes: bytes.length, gzip: gzipSync(bytes, { level: 9 }).length };
  }
  const missing = IN_BROWSER.filter((name) => !files[name]);
  if (missing.length > 0) throw new Error(`${dist} has no ${missing.join(", ")}`);
  return { files, total: sum(Object.values(files)), in_browser: sum(IN_BROWSER.map((name) => files[name])) };
}
