import assert from "node:assert/strict";
import { test } from "node:test";
import * as browser from "../src/platform.ts";
import * as node from "../src/node/platform.mjs";

const script = (body: string) => new URL(`data:text/javascript,${encodeURIComponent(`import { parentPort } from "node:worker_threads";${body}`)}`);
const until = (listen: (heard: (event: any) => void) => void): Promise<any> => new Promise(listen);

test("the platform of Node exports what that of a browser does", () => {
  assert.deepEqual(Object.keys(node).sort(), Object.keys(browser).sort());
  assert.ok(node.defaultWorkerUrl().href.endsWith("/node-worker.js"));
  assert.equal(new URL("a.wasm", node.baseUrl()).pathname, `${process.cwd()}/a.wasm`);
});

test("a thread of Node has the handlers of a browser's worker", async () => {
  const worker: any = node.startWorker(script('parentPort.on("message", (m) => { if (m === "fail") throw new Error("failed"); parentPort.postMessage(m); });'));
  const bytes = new Uint8Array([1, 2, 3]);
  worker.postMessage(bytes, [bytes.buffer]);
  const { data } = await until((heard) => (worker.onmessage = heard));
  assert.deepEqual([[...data], bytes.length], [[1, 2, 3], 0]);
  worker.postMessage("fail");
  assert.deepEqual(await until((heard) => (worker.onerror = heard)), { message: "failed" });
  assert.equal(worker.terminate(), undefined);
});
