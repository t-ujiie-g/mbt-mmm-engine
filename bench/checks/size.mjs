// The size of what a page loads of npm/dist, as it is built, against the budget of VISION §2.
//   node bench/checks/size.mjs
import { join } from "node:path";
import { root } from "../lib/repo.mjs";
import { IN_BROWSER, sizes } from "../lib/sizes.mjs";

// Bytes, gzip.
const BUDGET = 150_000;

const { files, in_browser: inBrowser } = sizes(join(root, "npm/dist"));
for (const name of IN_BROWSER) console.log(`${name}: ${files[name].gzip}`);
console.log(`gzip in all: ${inBrowser.gzip} of ${BUDGET}`);
if (inBrowser.gzip > BUDGET) {
  console.error("over the budget: find what grew, or ask for another budget (VISION §2)");
  process.exitCode = 1;
}
