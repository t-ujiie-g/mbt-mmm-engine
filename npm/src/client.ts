// One worker and the calls to it (docs/dev/FORMATS.md "Worker messages").

import { EncodingError } from "./decode.ts";
import { startWorker, type EngineWorker } from "./platform.ts";
import type { CsvErrorDetail, EngineErrorCode, PrepareErrorDetail } from "./types.ts";

/** What the engine refused: `code` says what, and `detail` why for a file (`csv`) or a table (`prepare`), null for the others. */
export class EngineError extends Error {
  readonly code: EngineErrorCode;
  readonly detail: CsvErrorDetail | PrepareErrorDetail | null;
  constructor(message: string, code: EngineErrorCode, detail: CsvErrorDetail | PrepareErrorDetail | null) {
    super(message);
    this.name = "EngineError";
    this.code = code;
    this.detail = detail;
  }
}

/** A call ended because its run was cancelled or the engine closed. */
export class CancelledError extends Error {
  constructor(why: string) {
    super(`mbt-mmm: ${why}`);
    this.name = "CancelledError";
  }
}

/** A worker that could not be loaded or that failed: the calls it had end with this. */
export class WorkerError extends Error {
  constructor(why: string) {
    super(`mbt-mmm: ${why}`);
    this.name = "WorkerError";
  }
}

// The error a worker's answer carries, of its own class again.
function errorOf({ name, message, code, detail }: { name: string; message: string; code: any; detail: any }): Error {
  if (name === "EngineError") return new EngineError(message, code, detail);
  if (name === "EncodingError") return new EncodingError(detail);
  if (name === "RangeError") return new RangeError(message);
  if (name === "TypeError") return new TypeError(message);
  return new WorkerError(message);
}

interface Pending {
  resolve: (v: any) => void;
  reject: (e: Error) => void;
  progress?: (done: number, total: number) => void;
}

/** One worker and the calls waiting for its answers. */
export class WorkerClient {
  #worker: EngineWorker;
  #pending = new Map<number, Pending>();
  #next = 0;
  #stopped: Error | null = null;

  /** A worker of `url` that loads the engine `module`. */
  constructor(url: URL, module: WebAssembly.Module) {
    this.#worker = startWorker(url);
    this.#worker.onmessage = (event: MessageEvent) => {
      const m = event.data;
      const call = typeof m?.id === "number" ? this.#pending.get(m.id) : undefined;
      if (!call) return;
      if (m.type === "progress") {
        if (typeof m.done === "number" && typeof m.total === "number") call.progress?.(m.done, m.total);
        return;
      }
      if (m.type !== "result") return;
      this.#pending.delete(m.id);
      if (m.error) call.reject(errorOf(m.error));
      else call.resolve(m.value);
    };
    // A worker that fails to load or run fails its calls rather than leaving them waiting.
    this.#worker.onerror = (event: ErrorEvent) => this.stop(new WorkerError(event.message || "the worker failed"));
    this.#worker.onmessageerror = () => this.stop(new WorkerError("a message could not be read"));
    this.#worker.postMessage({ type: "init", module });
  }

  get stopped(): boolean {
    return this.#stopped !== null;
  }

  call<T>(op: string, args: object, transfer: Transferable[] = [], progress?: Pending["progress"]): Promise<T> {
    if (this.#stopped) return Promise.reject(this.#stopped);
    const id = this.#next++;
    return new Promise<T>((resolve, reject) => {
      this.#pending.set(id, { resolve, reject, progress });
      try {
        this.#worker.postMessage({ type: "call", id, op, ...args }, transfer);
      } catch (error) {
        this.#pending.delete(id);
        reject(error);
      }
    });
  }

  /** Stops the worker at once, whatever it is computing; its pending calls and those after reject with `why`. */
  stop(why: Error): void {
    if (this.#stopped) return;
    this.#stopped = why;
    this.#worker.terminate();
    for (const p of this.#pending.values()) p.reject(why);
    this.#pending.clear();
  }
}
