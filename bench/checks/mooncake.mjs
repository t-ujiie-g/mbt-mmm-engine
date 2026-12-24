// The MoonBit module as a user has it: packaged, taken into an empty project outside the repository,
// and the example of README.md run on each backend; exits with 1 when a check fails (CI).
//   node bench/checks/mooncake.mjs
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { examples } from "../lib/readme.mjs";
import { root } from "../lib/repo.mjs";

const PACKAGES = ["diagnostics", "model", "num", "post", "reliability", "sampler", "table", "transform"];
// The media of the example bring 2 per unit of spend.
const [ROI, WITHIN] = [2, 0.1];

const { name, version } = Object.fromEntries([...readFileSync(join(root, "moon.mod"), "utf8").matchAll(/^(name|version) = "(.+)"$/gm)].map((m) => [m[1], m[2]]));
const project = mkdtempSync(join(tmpdir(), "mbtmmm-consumer-"));
const run = (command, args, cwd = project) => execFileSync(command, args, { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });

try {
  run("moon", ["package"], root);
  const archive = join(root, `_build/publish/${name.replace("/", "-")}-${version}.zip`);
  const files = run("unzip", ["-Z1", archive]).trim().split("\n");
  const packages = files.filter((f) => f.endsWith(".mbt")).map((f) => f.split("/")[0]);
  assert.deepEqual([...new Set(packages)].sort(), PACKAGES);
  assert.deepEqual(files.filter((f) => !f.includes("/")).sort(), ["CHANGELOG.md", "LICENSE", "NOTICE", "README.md", "moon.mod"]);
  console.log(`packaged: ${name} ${version}, ${files.length} files`);

  mkdirSync(join(project, "app/main"), { recursive: true });
  run("unzip", ["-q", archive, "-d", "module"]);
  const [imports, main] = examples("README.md", "moonbit");
  writeFileSync(join(project, "app/moon.mod"), `name = "someone/app"\n\nversion = "0.1.0"\n\nimport {\n  "${name}@${version}",\n}\n`);
  writeFileSync(join(project, "app/main/moon.pkg"), imports);
  writeFileSync(join(project, "app/main/main.mbt"), main);
  run("moon", ["work", "init", "app", "module"]);
  for (const target of ["wasm-gc", "js", "wasm", "native"]) {
    const out = run("moon", ["run", "app/main", "--target", target, "--release"]);
    const [, roi, label] = out.match(/^ROI (\S+) .*, label (\w+)$/m) ?? [];
    assert.ok(Math.abs(Number(roi) - ROI) < WITHIN && label === "high", `${target}: ${out}`);
    console.log(`${target}: ${out.trim()}`);
  }
} catch (error) {
  console.error(error.stderr || "");
  throw error;
} finally {
  rmSync(project, { recursive: true, force: true });
}
