// What a browser gives the engine: where its files are served, its workers and the compiled wasm.
// The Node build takes node/platform.mjs, which exports the same, in place of this file.

/** The part of a `Worker` the client uses. */
export type EngineWorker = Pick<Worker, "onmessage" | "onerror" | "onmessageerror" | "postMessage" | "terminate">;

/** The worker script next to this module: written so that a bundler finds the file. */
export const defaultWorkerUrl = () => new URL("./worker.js", import.meta.url);

/** What a relative URL given to `Engine.start` is relative to. */
export const baseUrl = (): string => globalThis.document?.baseURI ?? location.href;

export const startWorker = (url: URL): EngineWorker => new Worker(url, { type: "module" });

export const compileEngine = (url: URL): Promise<WebAssembly.Module> => WebAssembly.compileStreaming(fetch(url));
