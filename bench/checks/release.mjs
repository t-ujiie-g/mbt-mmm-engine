// A release tag against what it publishes: npm/package.json, moon.mod and a section of CHANGELOG.md; exits
// with 1 when they disagree. --notes prints that section, the text of the GitHub release.
//   node bench/checks/release.mjs vX.Y.Z [--notes]
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { root } from "../lib/repo.mjs";

const read = (path) => readFileSync(join(root, path), "utf8");
const [tag, notes] = process.argv.slice(2);
const versions = {
  "npm/package.json": JSON.parse(read("npm/package.json")).version,
  "moon.mod": read("moon.mod").match(/^version = "([^"]+)"$/m)?.[1],
};
const problems = Object.entries(versions)
  .filter(([, version]) => tag !== `v${version}`)
  .map(([file, version]) => `${file} is ${version}`);
const section = read("CHANGELOG.md")
  .split(/^## /m)
  .find((text) => `v${text.split("\n", 1)[0].trim()}` === tag);
const body = section?.slice(section.indexOf("\n")).trim();
if (!body) problems.push(`CHANGELOG.md has no text under "## ${tag?.slice(1)}"`);
for (const problem of problems) console.error(`release ${tag}: ${problem}`);
if (problems.length > 0) process.exit(1);
console.log(notes === "--notes" ? body : `release ${tag}: the versions and the changelog agree`);
