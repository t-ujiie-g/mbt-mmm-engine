// The examples of a README, which the checks run as they stand.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { root } from "./repo.mjs";

// The code blocks of `file` in `language`, in order.
export const examples = (file, language) =>
  [...readFileSync(join(root, file), "utf8").matchAll(/^```(\S+)\n([\s\S]*?)^```$/gm)].filter((block) => block[1] === language).map((block) => block[2]);
