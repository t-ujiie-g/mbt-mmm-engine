// The repository the scripts run in, and the npm package built from it.
import { execFileSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

export const root = dirname(dirname(dirname(fileURLToPath(import.meta.url))));

// Builds npm/ and returns the path of the engine wasm the workers load.
export function buildPackage() {
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  return join(root, "npm/dist/engine.wasm");
}
