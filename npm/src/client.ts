// One worker and the calls to it (docs/dev/FORMATS.md "Worker messages").

import { startWorker, type EngineWorker } from "./platform.ts";

/** What the engine refused, with the name of its error code and, for a file or a table, why. */
export class EngineError extends Error {
  readonly code: string | null;
  readonly detail: unknown;
  constructor(message: string, code: string | null, detail: unknown) {
    super(message);
    this.name = "EngineError";
    this.code = code;
    this.detail = detail;
  }
}

/** A call ended because the work was cancelled or its worker stopped. */
export class CancelledError extends Error {
  constructor(why: string) {
    super(`mbt-mmm: ${why}`);
    this.name = "CancelledError";
  }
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
  #stopped = false;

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
      if (m.error) {
        const prefix = m.error.name === "EngineError" ? "" : "mbt-mmm: ";
        call.reject(new EngineError(prefix + m.error.message, m.error.code ?? null, m.error.detail ?? null));
      } else call.resolve(m.value);
    };
    // A worker that fails to load or run fails its calls rather than leaving them waiting.
    this.#worker.onerror = (event: ErrorEvent) => this.stop(event.message || "the worker failed");
    this.#worker.onmessageerror = () => this.stop("a message could not be read");
    this.#worker.postMessage({ type: "init", module });
  }

  get stopped(): boolean {
    return this.#stopped;
  }

  call<T>(op: string, args: object, transfer: Transferable[] = [], progress?: Pending["progress"]): Promise<T> {
    if (this.#stopped) return Promise.reject(new CancelledError("the worker has stopped"));
    const id = this.#next++;
    return new Promise<T>((resolve, reject) => {
      this.#pending.set(id, { resolve, reject, progress });
      this.#worker.postMessage({ type: "call", id, op, ...args }, transfer);
    });
  }

  /** Stops the worker at once, whatever it is computing; its pending calls reject. */
  stop(why = "cancelled"): void {
    if (this.#stopped) return;
    this.#stopped = true;
    this.#worker.terminate();
    for (const p of this.#pending.values()) p.reject(new CancelledError(why));
    this.#pending.clear();
  }
}
