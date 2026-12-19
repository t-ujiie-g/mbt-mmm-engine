// Projects on the device, in the origin private file system (FORMATS.md "On-device storage").
// Files are written by a worker through synchronous access handles and read on the page; nothing
// leaves the device. Everything read, from storage or from an imported project file, is checked
// before use (validate.ts).
import { WorkerClient } from "./client.ts";
import { NAME, type Entry, pack, unpack } from "./container.ts";
import { MAX_TEMPLATES_FILE_BYTES } from "./limits.ts";
import { samplerSettings, type SamplerSettings } from "./settings.ts";
import { readTemplates, withoutTemplate, withTemplate, type Template } from "./templates.ts";
import type { Model, PreparedTable, Run, SampleOptions } from "./types.ts";
import { FormatError, array, model as readModel, number, object, parseJson, preparedTable, results as readResults, sampler as readSampler, string, toJson } from "./validate.ts";
import { ENGINE_VERSION } from "./version.ts";

/** The directory of the store in the origin private file system. */
const BASE = ["mbt-mmm", "v1"] as const;
/** The directory of the projects, one directory each. */
const ROOT = [...BASE, "projects"] as const;
/** The templates, beside the projects: shared by every project and part of none. */
const TEMPLATES = "templates.json";
const PROJECT_FORMAT = "mbt-mmm-project";
const RUN_FORMAT = "mbt-mmm-run";
const VERSION = 1;

/** A file as it was dropped, kept byte for byte. */
export interface SourceInfo {
  id: string;
  /** The file's name, as data: never a path. */
  name: string;
  encoding: string | null;
}

export interface ProjectInfo {
  id: string;
  name: string;
  /** Milliseconds since 1970-01-01, for display only. */
  created: number;
  updated: number;
  sources: SourceInfo[];
  /** What the application keeps with the project (column roles, settings): any JSON. */
  state: unknown;
}

/** What a run was made from. */
export interface RunConfig {
  engine: string;
  /** The SHA-256 of the project's prepared table when the run was saved, or null without one. */
  prepared: string | null;
  model: Model;
  sampler: SamplerSettings;
  created: number;
}

export interface StoredRunInfo {
  id: string;
  config: RunConfig;
  /** Whether the run is of the project's present prepared table and of this engine version. */
  current: boolean;
}

export interface StoredRun extends StoredRunInfo {
  run: Run;
}

export interface StoreOptions {
  /** Where the worker script is served; by default next to this module. */
  workerUrl?: string | URL;
}

const json = (value: unknown) => new TextEncoder().encode(toJson(value));
const text = (bytes: Uint8Array) => new TextDecoder().decode(bytes);

async function sha256(bytes: Uint8Array): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes as Uint8Array<ArrayBuffer>));
  return Array.from(digest, (b) => b.toString(16).padStart(2, "0")).join("");
}

// The names of a path in the store, every one of them a name the store writes: an id given by the
// caller cannot reach outside the project it names.
function checked(path: readonly string[]): readonly string[] {
  for (const name of path) if (!NAME.test(name)) throw new TypeError(`mbt-mmm: ${JSON.stringify(name.slice(0, 64))} is not a name in the store`);
  return path;
}

function id(v: unknown, where: string): string {
  const s = string(v, where, 64);
  if (!NAME.test(s)) throw new FormatError(`${where}: not a name the store writes`);
  return s;
}

function projectInfo(v: unknown, projectId: string): ProjectInfo {
  const o = object(v, "project.json");
  if (o.format !== PROJECT_FORMAT) throw new FormatError("project.json: another format");
  if (o.version !== VERSION) throw new FormatError(`project.json: version ${String(o.version)}`);
  const sources = array(o.sources, "project.json.sources").map((s, i) => {
    const at = `project.json.sources[${i}]`;
    const source = object(s, at);
    return { id: id(source.id, `${at}.id`), name: string(source.name, `${at}.name`), encoding: source.encoding === null ? null : string(source.encoding, `${at}.encoding`, 32) };
  });
  if (new Set(sources.map((s) => s.id)).size !== sources.length) throw new FormatError("project.json: a source twice");
  return {
    id: projectId,
    name: string(o.name, "project.json.name"),
    created: number(o.created, "project.json.created"),
    updated: number(o.updated, "project.json.updated"),
    sources,
    state: o.state ?? null,
  };
}

function runConfig(v: unknown): RunConfig {
  const o = object(v, "config.json");
  if (o.format !== RUN_FORMAT) throw new FormatError("config.json: another format");
  if (o.version !== VERSION) throw new FormatError(`config.json: version ${String(o.version)}`);
  return {
    engine: string(o.engine, "config.json.engine", 64),
    prepared: o.prepared === null ? null : string(o.prepared, "config.json.prepared", 64),
    model: readModel(o.model, "config.json.model"),
    sampler: readSampler(o.sampler, "config.json.sampler"),
    created: number(o.created, "config.json.created"),
  };
}

interface ChainStats {
  values: number;
  divergent: number;
  step: number;
}

function chainStats(v: unknown, chains: number): ChainStats[] {
  return array(v, "stats.json", chains).map((c, i) => {
    const at = `stats.json[${i}]`;
    const o = object(c, at);
    return {
      values: number(o.values, `${at}.values`, { integer: true, min: 0 }),
      divergent: number(o.divergent, `${at}.divergent`, { integer: true, min: 0 }),
      step: number(o.step, `${at}.step`, { nan: true }),
    };
  });
}

/** The run of a project from its four files, every one checked against the others. */
export function readRun(files: { config: Uint8Array; draws: Uint8Array; stats: Uint8Array; summary: Uint8Array }): { config: RunConfig; run: Run } {
  const config = runConfig(parseJson(text(files.config), "config.json"));
  const stats = chainStats(parseJson(text(files.stats), "stats.json"), config.sampler.chains);
  // Every chain holds the same whole number of draws of the same parameters.
  if (stats.some((c) => c.values !== stats[0].values || c.values % config.sampler.draws !== 0 || c.values === 0)) {
    throw new FormatError("stats.json: chains that are not each `draws` draws of the parameters");
  }
  const total = stats.reduce((sum, c) => sum + c.values, 0);
  if (files.draws.length !== 8 * total) throw new FormatError("draws.f64: not as long as stats.json says");
  const T = config.model.kpi.length;
  const C = config.model.channels.length;
  const results = readResults(parseJson(text(files.summary), "summary.json"), T, C, "summary.json");
  // Copied to a buffer of its own, which a Float64Array can view at any offset.
  const all = new Float64Array(files.draws.slice().buffer);
  let at = 0;
  const chains = stats.map((c) => {
    const draws = all.slice(at, at + c.values);
    at += c.values;
    return { draws, divergent: c.divergent, step: c.step };
  });
  return { config, run: { chains, results } };
}

const RUN_FILES = ["config.json", "draws.f64", "stats.json", "summary.json"] as const;

/** The files of a run: its draws as little-endian f64 (the order of every platform browsers run on). */
export function runFiles(config: RunConfig, run: Run): Entry[] {
  const total = run.chains.reduce((sum, c) => sum + c.draws.length, 0);
  const draws = new Float64Array(total);
  let at = 0;
  for (const c of run.chains) {
    draws.set(c.draws, at);
    at += c.draws.length;
  }
  return [
    { path: "config.json", bytes: json({ format: RUN_FORMAT, version: VERSION, ...config }) },
    { path: "draws.f64", bytes: new Uint8Array(draws.buffer) },
    { path: "stats.json", bytes: json(run.chains.map((c) => ({ values: c.draws.length, divergent: c.divergent, step: c.step }))) },
    // Written last: a run without its summary is incomplete and is not listed.
    { path: "summary.json", bytes: json(run.results) },
  ];
}

const projectJson = (p: ProjectInfo) =>
  json({ format: PROJECT_FORMAT, version: VERSION, name: p.name, created: p.created, updated: p.updated, sources: p.sources, state: p.state });

/** Projects on the device. Every method returns a promise; the store's worker does the writing. */
export class Store {
  #base: FileSystemDirectoryHandle;
  #root: FileSystemDirectoryHandle;
  #worker: WorkerClient;
  // The templates are read, changed and written one call at a time, so that no save is lost.
  #templates: Promise<unknown> = Promise.resolve();

  private constructor(base: FileSystemDirectoryHandle, root: FileSystemDirectoryHandle, worker: WorkerClient) {
    this.#base = base;
    this.#root = root;
    this.#worker = worker;
  }

  static async open(options: StoreOptions = {}): Promise<Store> {
    const workerUrl = new URL(options.workerUrl ?? new URL("./worker.js", import.meta.url), document.baseURI);
    let base = await navigator.storage.getDirectory();
    for (const name of BASE) base = await base.getDirectoryHandle(name, { create: true });
    const root = await base.getDirectoryHandle(ROOT[ROOT.length - 1], { create: true });
    return new Store(base, root, new WorkerClient(workerUrl, null));
  }

  /** Whether the browser keeps the store when space runs short, and how much space the origin uses and may use. */
  async persistence(): Promise<{ persisted: boolean; usage: number | null; quota: number | null }> {
    const { usage, quota } = await navigator.storage.estimate();
    return { persisted: await navigator.storage.persisted(), usage: usage ?? null, quota: quota ?? null };
  }

  /** Asks the browser to keep the store when space runs short; resolves with whether it will. */
  persist(): Promise<boolean> {
    return navigator.storage.persist();
  }

  async #directory(path: string[]): Promise<FileSystemDirectoryHandle> {
    let dir = this.#root;
    for (const name of checked(path)) dir = await dir.getDirectoryHandle(name);
    return dir;
  }

  // A file's bytes, read by the store's worker (at most `limit` of them); a missing file rejects
  // with a NotFoundError, as the file system would.
  async #readAt(path: string[], limit: number | null = null): Promise<Uint8Array> {
    const bytes = await this.#worker.call("read", { path, limit });
    if (bytes === null) throw new DOMException(`${path.join("/")} does not exist`, "NotFoundError");
    if (!(bytes instanceof Uint8Array)) throw new Error("mbt-mmm: the store's worker read no bytes");
    return bytes;
  }

  #read(path: string[]): Promise<Uint8Array> {
    return this.#readAt([...ROOT, ...checked(path)]);
  }

  async #exists(path: string[]): Promise<boolean> {
    checked(path);
    try {
      await (await this.#directory(path.slice(0, -1))).getFileHandle(path[path.length - 1]);
      return true;
    } catch (error) {
      if ((error as DOMException)?.name === "NotFoundError") return false;
      throw error;
    }
  }

  #write(path: string[], bytes: Uint8Array): Promise<null> {
    checked(path);
    const copy = bytes.slice();
    return this.#worker.call("write", { path: [...ROOT, ...path], bytes: copy }, [copy.buffer]);
  }

  async #names(path: string[]): Promise<string[]> {
    const names: string[] = [];
    let dir: FileSystemDirectoryHandle;
    try {
      dir = await this.#directory(path);
    } catch (error) {
      if ((error as DOMException)?.name === "NotFoundError") return names;
      throw error;
    }
    for await (const name of (dir as unknown as { keys(): AsyncIterable<string> }).keys()) names.push(name);
    // Directory order is the browser's: sorted, so that a listing is the same every time.
    return names.sort();
  }

  /** Every project, the most recently updated first. A project whose project.json fails its check is left out. */
  async projects(): Promise<ProjectInfo[]> {
    const found: ProjectInfo[] = [];
    for (const name of await this.#names([])) {
      if (!NAME.test(name)) continue;
      try {
        found.push(await this.project(name));
      } catch (error) {
        if (!(error instanceof FormatError) && (error as DOMException)?.name !== "NotFoundError") throw error;
      }
    }
    return found.sort((a, b) => b.updated - a.updated || (a.id < b.id ? -1 : 1));
  }

  async project(projectId: string): Promise<ProjectInfo> {
    return projectInfo(parseJson(text(await this.#read([projectId, "project.json"])), "project.json"), projectId);
  }

  async create(name: string, state: unknown = null): Promise<ProjectInfo> {
    const now = Date.now();
    const project: ProjectInfo = { id: crypto.randomUUID(), name, created: now, updated: now, sources: [], state };
    await this.#write([project.id, "project.json"], projectJson(project));
    return project;
  }

  /** Renames a project or replaces what the application keeps with it. */
  async update(projectId: string, change: { name?: string; state?: unknown }): Promise<ProjectInfo> {
    const project = await this.project(projectId);
    const updated = { ...project, ...change, updated: Date.now() };
    await this.#write([projectId, "project.json"], projectJson(updated));
    return updated;
  }

  /** Keeps a dropped file, byte for byte, under a name of the store's own. */
  async addSource(projectId: string, name: string, bytes: Uint8Array, encoding: string | null = null): Promise<SourceInfo> {
    const project = await this.project(projectId);
    const ids = new Set(project.sources.map((s) => s.id));
    let n = project.sources.length;
    while (ids.has(String(n))) n++;
    const source = { id: String(n), name, encoding };
    await this.#write([projectId, "sources", source.id], bytes);
    await this.#write([projectId, "project.json"], projectJson({ ...project, sources: [...project.sources, source], updated: Date.now() }));
    return source;
  }

  source(projectId: string, sourceId: string): Promise<Uint8Array> {
    return this.#read([projectId, "sources", sourceId]);
  }

  async removeSource(projectId: string, sourceId: string): Promise<void> {
    const project = await this.project(projectId);
    const sources = project.sources.filter((s) => s.id !== sourceId);
    await this.#write([projectId, "project.json"], projectJson({ ...project, sources, updated: Date.now() }));
    try {
      await (await this.#directory([projectId, "sources"])).removeEntry(checked([sourceId])[0]);
    } catch (error) {
      if ((error as DOMException)?.name !== "NotFoundError") throw error;
    }
  }

  /** Keeps the project's prepared table; resolves with its SHA-256, which the runs made from it record. */
  async savePrepared(projectId: string, table: PreparedTable): Promise<string> {
    const bytes = json(table);
    await this.#write([projectId, "prepared.json"], bytes);
    return sha256(bytes);
  }

  async prepared(projectId: string): Promise<{ table: PreparedTable; hash: string } | null> {
    const bytes = await this.#preparedBytes(projectId);
    if (bytes === null) return null;
    return { table: preparedTable(parseJson(text(bytes), "prepared.json")), hash: await sha256(bytes) };
  }

  async #preparedBytes(projectId: string): Promise<Uint8Array | null> {
    return (await this.#exists([projectId, "prepared.json"])) ? this.#read([projectId, "prepared.json"]) : null;
  }

  async #preparedHash(projectId: string): Promise<string | null> {
    const bytes = await this.#preparedBytes(projectId);
    return bytes === null ? null : sha256(bytes);
  }

  /** Keeps a run of `model` made with `options`, against the project's present prepared table. */
  async saveRun(projectId: string, model: Model, options: SampleOptions, run: Run): Promise<StoredRunInfo> {
    const sampler = samplerSettings(options);
    if (run.chains.length !== sampler.chains) throw new RangeError("mbt-mmm: a run has as many chains as its settings say");
    const config: RunConfig = { engine: ENGINE_VERSION, prepared: await this.#preparedHash(projectId), model: readModel(JSON.parse(toJson(model))), sampler, created: Date.now() };
    const runId = crypto.randomUUID();
    for (const file of runFiles(config, run)) await this.#write([projectId, "runs", runId, file.path], file.bytes);
    return { id: runId, config, current: true };
  }

  /** The complete runs of a project, oldest first, without their draws. A run whose config.json fails its check is left out. */
  async runs(projectId: string): Promise<StoredRunInfo[]> {
    const hash = await this.#preparedHash(projectId);
    const found: StoredRunInfo[] = [];
    for (const runId of await this.#names([projectId, "runs"])) {
      if (!NAME.test(runId) || !(await this.#exists([projectId, "runs", runId, "summary.json"]))) continue;
      let config: RunConfig;
      try {
        config = runConfig(parseJson(text(await this.#read([projectId, "runs", runId, "config.json"])), "config.json"));
      } catch (error) {
        if (error instanceof FormatError || (error as DOMException)?.name === "NotFoundError") continue;
        throw error;
      }
      found.push({ id: runId, config, current: config.prepared === hash && config.engine === ENGINE_VERSION });
    }
    return found.sort((a, b) => a.config.created - b.config.created || (a.id < b.id ? -1 : 1));
  }

  /** A run as it was saved: its results and its draws, with nothing computed again. */
  async run(projectId: string, runId: string): Promise<StoredRun> {
    const read = (name: string) => this.#read([projectId, "runs", runId, name]);
    const [config, draws, stats, summary] = await Promise.all(RUN_FILES.map(read));
    const found = readRun({ config, draws, stats, summary });
    const hash = await this.#preparedHash(projectId);
    return { id: runId, config: found.config, run: found.run, current: found.config.prepared === hash && found.config.engine === ENGINE_VERSION };
  }

  async removeRun(projectId: string, runId: string): Promise<void> {
    await (await this.#directory([projectId, "runs"])).removeEntry(checked([runId])[0], { recursive: true });
  }

  /** Deletes a project and everything in it, for good. */
  async remove(projectId: string): Promise<void> {
    await this.#root.removeEntry(checked([projectId])[0], { recursive: true });
  }

  /** The project as one file (FORMATS.md "On-device storage"): its sources, prepared table and complete runs. */
  async export(projectId: string): Promise<Uint8Array> {
    const project = await this.project(projectId);
    const entries: Entry[] = [{ path: "project.json", bytes: await this.#read([projectId, "project.json"]) }];
    for (const s of project.sources) entries.push({ path: `sources/${s.id}`, bytes: await this.source(projectId, s.id) });
    if (await this.#exists([projectId, "prepared.json"])) entries.push({ path: "prepared.json", bytes: await this.#read([projectId, "prepared.json"]) });
    for (const r of await this.runs(projectId)) {
      for (const name of RUN_FILES) entries.push({ path: `runs/${r.id}/${name}`, bytes: await this.#read([projectId, "runs", r.id, name]) });
    }
    return pack(entries);
  }

  /** Adds the project of a project file as a new project; refuses the whole file if any part fails its check. */
  async import(bytes: Uint8Array): Promise<ProjectInfo> {
    const files = new Map(unpack(bytes).map((e) => [e.path, e.bytes]));
    const take = (path: string) => {
      const found = files.get(path);
      if (found === undefined) throw new FormatError(`not a project file: no ${path}`);
      files.delete(path);
      return found;
    };
    const projectId = crypto.randomUUID();
    const projectBytes = take("project.json");
    const project = projectInfo(parseJson(text(projectBytes), "project.json"), projectId);
    const entries: Entry[] = [{ path: "project.json", bytes: projectBytes }];
    for (const s of project.sources) entries.push({ path: `sources/${s.id}`, bytes: take(`sources/${s.id}`) });
    if (files.has("prepared.json")) {
      const prepared = take("prepared.json");
      preparedTable(parseJson(text(prepared), "prepared.json"));
      entries.push({ path: "prepared.json", bytes: prepared });
    }
    const runIds = new Set([...files.keys()].filter((p) => p.startsWith("runs/")).map((p) => p.split("/")[1]));
    for (const runId of [...runIds].sort()) {
      const run = Object.fromEntries(RUN_FILES.map((name) => [name, take(`runs/${runId}/${name}`)])) as Record<(typeof RUN_FILES)[number], Uint8Array>;
      readRun({ config: run["config.json"], draws: run["draws.f64"], stats: run["stats.json"], summary: run["summary.json"] });
      for (const name of RUN_FILES) entries.push({ path: `runs/${runId}/${name}`, bytes: run[name] });
    }
    if (files.size > 0) throw new FormatError(`not a project file: ${[...files.keys()][0]} is not part of a project`);
    // project.json last: until it is written the project is not listed.
    try {
      for (const e of [...entries.slice(1), entries[0]]) await this.#write([projectId, ...e.path.split("/")], e.bytes);
    } catch (error) {
      await this.remove(projectId).catch(() => {});
      throw error;
    }
    return project;
  }

  // The templates as stored: none for a missing file or one that fails its check.
  async #readTemplates(): Promise<Template[]> {
    let bytes: Uint8Array;
    try {
      // One byte past the limit is enough to see that the file is over it.
      bytes = await this.#readAt([...BASE, TEMPLATES], MAX_TEMPLATES_FILE_BYTES + 1);
    } catch (error) {
      if ((error as DOMException)?.name === "NotFoundError") return [];
      throw error;
    }
    try {
      return readTemplates(bytes);
    } catch (error) {
      if (error instanceof FormatError) return [];
      throw error;
    }
  }

  #writeTemplates(bytes: Uint8Array): Promise<null> {
    return this.#worker.call("write", { path: [...BASE, TEMPLATES], bytes }, [bytes.buffer]);
  }

  // Runs `task` after every template call made before it has settled.
  #queued<T>(task: () => Promise<T>): Promise<T> {
    const run = this.#templates.then(task);
    this.#templates = run.catch(() => {});
    return run;
  }

  /**
   * The templates kept on this device, the most recently saved first (ties by key). They are
   * shared by every project and belong to none: a project's export, import and removal leave them.
   * The file is untrusted: a missing file, or one that fails any check (over
   * `MAX_TEMPLATES_FILE_BYTES`, not UTF-8 JSON, a `__proto__` key, another format or version, more
   * than `MAX_TEMPLATES` entries, an entry without a string key of at most `MAX_TEMPLATE_KEY`, a
   * value or a finite `updated`, a key twice), reads as no templates, and the next save replaces it.
   */
  templates(): Promise<Template[]> {
    return this.#queued(() => this.#readTemplates());
  }

  /**
   * Keeps `value` (any JSON) under `key`, replacing the entry of that key, stamped with the time
   * now; resolves with the entry as it reads back. Refuses a key over `MAX_TEMPLATE_KEY` or a value
   * over `MAX_TEMPLATE_VALUE_BYTES` of JSON with a RangeError, and a value that is not JSON or
   * holds a `__proto__` key with a TypeError. Past `MAX_TEMPLATES` entries or
   * `MAX_TEMPLATES_FILE_BYTES` of file, the least recently saved are dropped.
   */
  saveTemplate(key: string, value: unknown): Promise<Template> {
    return this.#queued(async () => {
      const { template, bytes } = withTemplate(await this.#readTemplates(), key, value, Date.now());
      await this.#writeTemplates(bytes);
      return template;
    });
  }

  /** Deletes the template of `key`; nothing happens if there is none. */
  removeTemplate(key: string): Promise<void> {
    return this.#queued(async () => {
      const templates = await this.#readTemplates();
      if (templates.some((t) => t.key === key)) await this.#writeTemplates(withoutTemplate(templates, key));
    });
  }

  /** Stops the store's worker. */
  close(): void {
    this.#worker.stop("the store was closed");
  }
}
