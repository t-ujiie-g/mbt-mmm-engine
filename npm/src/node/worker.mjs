// The worker in a thread of Node: ../worker.ts as it is, given the `self` of a browser's worker.
import { parentPort } from "node:worker_threads";

const self = { onmessage: null, postMessage: (message, { transfer }) => parentPort.postMessage(message, transfer) };
globalThis.self = self;
await import("../worker.ts");
parentPort.on("message", (data) => self.onmessage({ data }));
