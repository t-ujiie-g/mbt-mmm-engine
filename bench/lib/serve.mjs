// The built npm package served to a page of the browser scripts, under an application's policy.
import { readFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { root } from "./repo.mjs";

// The content security policy an application is served with, but for connect-src, which lets the
// page fetch the engine wasm from its own origin.
export const CSP = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; connect-src 'self'";

// Serves a page that loads the first of `scripts` (URL to a file of the repository) beside npm/dist
// and lib/page.js on a free port. Returns its origin, the URLs it answers and `close`.
export async function servePackage(scripts, policy = CSP) {
  const text = (path) => ["text/javascript", readFileSync(join(root, path))];
  const files = {
    "/": ["text/html", `<!doctype html><meta charset="utf-8"><title>loading</title><script type="module" src="${Object.keys(scripts)[0]}"></script>`],
    "/lib/page.js": text("bench/lib/page.js"),
    "/dist/index.js": text("npm/dist/index.js"),
    "/dist/worker.js": text("npm/dist/worker.js"),
    "/dist/engine.wasm": ["application/wasm", readFileSync(join(root, "npm/dist/engine.wasm"))],
  };
  for (const [url, path] of Object.entries(scripts)) files[url] = text(path);
  const server = createServer((request, response) => {
    const file = request.method === "GET" && Object.hasOwn(files, request.url) ? files[request.url] : undefined;
    if (!file) return response.writeHead(404).end();
    response.writeHead(200, { "content-type": file[0], "content-security-policy": policy }).end(file[1]);
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const origin = `http://127.0.0.1:${server.address().port}`;
  return { origin, urls: Object.keys(files).map((path) => origin + path), close: () => server.close() };
}
