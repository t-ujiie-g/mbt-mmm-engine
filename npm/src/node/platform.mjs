// What Node gives the engine, by the names of ../platform.ts: files in place of URLs that are
// served, and a worker thread with the handlers of a browser's `Worker`.
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import { Worker } from "node:worker_threads";

export const defaultWorkerUrl = () => new URL("./node-worker.js", import.meta.url);

export const baseUrl = () => pathToFileURL(`${process.cwd()}/`).href;

export const compileEngine = async (url) => WebAssembly.compile(await readFile(url));

export function startWorker(url) {
  // The flags of the program's own process (a loader, `--input-type`) are not the worker's.
  const thread = new Worker(url, { execArgv: [] });
  const worker = {
    onmessage: null,
    onerror: null,
    onmessageerror: null,
    postMessage: (message, transfer) => thread.postMessage(message, transfer),
    terminate: () => void thread.terminate(),
  };
  thread.on("message", (data) => worker.onmessage?.({ data }));
  thread.on("error", (error) => worker.onerror?.({ message: String(error?.message ?? error) }));
  thread.on("messageerror", () => worker.onmessageerror?.());
  return worker;
}
