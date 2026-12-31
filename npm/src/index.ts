// mbt-mmm: marketing mix modelling in the browser and in Node, without UI. Everything numerical runs in
// workers, one engine wasm each; nothing is sent anywhere (docs/dev/ARCHITECTURE.md).
import { CancelledError, WorkerClient } from "./client.ts";
import { FileTooLargeError, MAX_FILE_BYTES } from "./decode.ts";
import { evaluateEvent } from "./event.ts";
import { GeoModelError, isGeoModel, periodsOf } from "./geo.ts";
import { lower, lowest } from "./layers.ts";
import { LIMITS } from "./limits.ts";
import { drawsOf, labelledSpan, labelsOf, plain, planMessage, resultsOf, type SpanFound } from "./model.ts";
import { baseUrl, compileEngine, defaultWorkerUrl } from "./platform.ts";
import { RunProgress } from "./progress.ts";
import { bytesOfRows } from "./rows.ts";
import { samplerSettings } from "./settings.ts";
import type {
  AnyModel,
  Chain,
  Column,
  CsvFile,
  DayRange,
  Delimiter,
  Encoding,
  DateColumn,
  EventEvaluation,
  EventOptions,
  Fit,
  Forecast,
  GeoChannelResults,
  GeoColumn,
  GeoModel,
  GeoNextMovePlan,
  GeoPreparation,
  GeoResults,
  GeoSpec,
  GeoSplit,
  Holdout,
  Level,
  Model,
  NextMove,
  NextMovePlan,
  NumberColumn,
  PeakRun,
  Plan,
  PreparedTable,
  Priors,
  PriorSteps,
  QuickResults,
  Progress,
  Reallocation,
  ReallocationOptions,
  Results,
  RoiPrior,
  Span,
  SpanResults,
  Summary,
  PeriodCurve,
  PeriodTotals,
  PeriodTrial,
  RoiPriorReading,
  Run,
  RowsRead,
  RunDraws,
  SampleOptions,
  SeasonOverlap,
  Spec,
  Split,
  SplitValues,
  Variable,
} from "./types.ts";

export * from "./types.ts";
export { toCsv } from "./csv.ts";
export * from "./report-types.ts";
export { toReport } from "./report.ts";
export { CancelledError, EngineError, WorkerError } from "./client.ts";
export { decode, detectEncoding, ENCODINGS, EncodingError, FileTooLargeError, MAX_FILE_BYTES } from "./decode.ts";

export { EFFECTS, FLAGGED_KINDS, GRANULARITIES, VARIABLES } from "./names.ts";
export { modelOf, monthSpans } from "./model.ts";
export { GeoModelError, isGeoModel, isGeoTable, nationalFrequency, nationalSeries } from "./geo.ts";
export { movedWithEvent } from "./event.ts";
export { groupModel, layered, mediaModel, nextMoveLabel, type Grouping, type Layered, type LayeredGroup, type LayeredMedium } from "./layers.ts";
export { LIMITS } from "./limits.ts";
export { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER, EVENT_CHECK_SAMPLER, MAX_CHAINS, MAX_MULTIPLIERS, MAX_TRANSITIONS, samplerSettings, type SamplerSettings } from "./settings.ts";
export { ENGINE_VERSION } from "./version.ts";

/** Where `Engine.start` finds the worker and the engine wasm. */
export interface EngineOptions {
  /** Where the worker script and the engine wasm are served (in Node, their files); by default next to this module. */
  workerUrl?: string | URL;
  wasmUrl?: string | URL;
  /** The engine wasm itself, compiled or as bytes, for a page that may not fetch it. */
  wasm?: WebAssembly.Module | BufferSource;
}

/** A run of the sampler: its progress as an async iterator (any number at once), its run as a promise, and a way to stop it. */
export interface Sampling extends AsyncIterable<Progress> {
  readonly result: Promise<Run>;
  cancel(): void;
}

const CLOSED = "the engine was closed";

const listed = (recorded?: readonly boolean[]) => (recorded ? Array.from(recorded) : null);

/**
 * The engine: one worker for files, tables and summaries, and one per chain while a run lasts.
 * Every call returns a promise; nothing numerical runs on the page's thread.
 */
export class Engine {
  #module: WebAssembly.Module;
  #workerUrl: URL;
  #main: WorkerClient | null = null;
  #runs = new Set<() => void>();
  #closed = false;

  private constructor(module: WebAssembly.Module, workerUrl: URL) {
    this.#module = module;
    this.#workerUrl = workerUrl;
  }

  /** Compiles the engine wasm once; its workers share it. */
  static async start(options: EngineOptions = {}): Promise<Engine> {
    const workerUrl = new URL(options.workerUrl ?? defaultWorkerUrl(), baseUrl());
    if (options.wasm instanceof WebAssembly.Module) return new Engine(options.wasm, workerUrl);
    if (options.wasm !== undefined) return new Engine(await WebAssembly.compile(options.wasm), workerUrl);
    const wasmUrl = new URL(options.wasmUrl ?? new URL("./engine.wasm", import.meta.url), baseUrl());
    return new Engine(await compileEngine(wasmUrl), workerUrl);
  }

  #call<T>(op: string, args: object, transfer: Transferable[] = []): Promise<T> {
    if (this.#closed) return Promise.reject(new CancelledError(CLOSED));
    if (this.#main === null || this.#main.stopped) this.#main = new WorkerClient(this.#workerUrl, this.#module);
    return this.#main.call(op, args, transfer);
  }

  /**
   * Reads a file as CSV (FORMATS.md "Input files"), its encoding and delimiter detected unless given. The
   * worker holds its rows, until the next `readCsv` or `readRows`, for the calls that take a column. `preview`
   * is the number of rows returned, `Infinity` for all. The bytes are copied, not taken.
   */
  readCsv(bytes: Uint8Array, options: { encoding?: Encoding; delimiter?: Delimiter; preview?: number } = {}): Promise<CsvFile> {
    // Refused before the copy: the page does not hold a second copy of a file too large to read.
    if (bytes.length > MAX_FILE_BYTES) return Promise.reject(new FileTooLargeError(bytes.length));
    const copy = new Uint8Array(bytes);
    return this.#call("readCsv", { ...options, bytes: copy }, [copy.buffer]);
  }

  /**
   * Reads rows of JSON, each an object of names and values, as `readCsv` reads a file: the calls that
   * read a column then take these rows. A value is text (read as a cell of a file is), a number, a
   * boolean (1 or 0) or a `Date`; null, undefined, NaN and a name a row does not have are blank.
   */
  async readRows(rows: readonly object[], options: { preview?: number } = {}): Promise<RowsRead> {
    const bytes = bytesOfRows(rows);
    return this.#call("readRows", { preview: options.preview, bytes }, [bytes.buffer]);
  }

  /** Column `column` of what was read last as numbers, with its bad cells. */
  readNumbers(column: Column): Promise<NumberColumn> {
    return this.#call("readNumbers", { column });
  }

  /** Column `column` of what was read last as dates, with its bad cells and its granularity. */
  readDates(column: Column): Promise<DateColumn> {
    return this.#call("readDates", { column });
  }

  /**
   * Long rows split by the values of column `column`: the rows' days and the values of one numeric
   * column. `groups` pairs a value of the column with the channel it is put in, so that several
   * campaigns make one channel; a value it does not name is a channel of its own.
   */
  split(column: Column, days: ArrayLike<number>, values: ArrayLike<number>, groups: [value: string, channel: string][] = []): Promise<Split> {
    return this.#call("split", { column, days: Array.from(days), values: Array.from(values), groups: groups.map(([v, c]) => [v, c]) });
  }

  /** The distinct values of column `column`, in the order they first appear, each with the total of `values` over its rows: what a screen lists to group them. */
  splitValues(column: Column, values: ArrayLike<number>): Promise<SplitValues> {
    return this.#call("splitValues", { column, values: Array.from(values) });
  }

  /** Forgets what was read last. */
  dropCsv(): Promise<void> {
    return this.#call("dropCsv", {});
  }

  /** The model's table from the sources of a project (FORMATS.md "Data preparation"). */
  prepare(spec: Spec): Promise<PreparedTable> {
    return this.#call("prepare", { spec });
  }

  /** The geos of column `column` of what was read last, and the geo of each of its data rows. */
  readGeos(column: Column): Promise<GeoColumn> {
    return this.#call("readGeos", { column });
  }

  /**
   * As `split`, for a file with a geo column `geoColumn`: per name its rows, one per day and geo.
   * Each of `series` goes into a source of `prepareGeo` as it is.
   */
  splitGeos(column: Column, geoColumn: Column, days: ArrayLike<number>, values: ArrayLike<number>, groups: [value: string, channel: string][] = []): Promise<GeoSplit> {
    return this.#call("splitGeos", { column, geoColumn, days: Array.from(days), values: Array.from(values), groups: groups.map(([v, c]) => [v, c]) });
  }

  /**
   * The table from sources with a geo column (FORMATS.md "Geography"): that of a geo model, or a
   * national one for `country` or a KPI of one geo. `modelOf` makes the model of either.
   */
  prepareGeo(spec: GeoSpec): Promise<GeoPreparation> {
    return this.#call("prepareGeo", { spec });
  }

  /** The quick estimate, the mode of the model (MODEL.md "Quick estimate"), unconstrained. */
  quick(model: AnyModel): Promise<Float64Array> {
    return this.#call("quick", { model: plain(model) });
  }

  /**
   * The quick estimate with each channel's contribution, ROI and share at the mode: a first answer in
   * milliseconds, without interval or label, which a run replaces.
   */
  quickResults(model: AnyModel): Promise<QuickResults> {
    return this.#call("quickResults", { model: plain(model) });
  }

  /**
   * Samples the model, then those of its mediators, one worker per chain, and summarises the chains.
   * Iterate it for progress; `result` gives the run, and rejects with `CancelledError` once `cancel()`,
   * `signal` or `close()` has stopped it. Throws `RangeError` for a setting it cannot use.
   */
  sample(model: AnyModel, options: SampleOptions): Sampling {
    const settings = samplerSettings(options);
    const multipliers = settings.multipliers;
    const plainModel = plain(model);
    const names = (model.mediators ?? []).map((m) => m.name);
    const total = settings.warmup + settings.draws;
    const progress = new RunProgress(settings.chains, total * (1 + names.length));
    const workers = Array.from({ length: settings.chains }, () => new WorkerClient(this.#workerUrl, this.#module));
    let abandon: (why: CancelledError) => void;
    const abandoned = new Promise<never>((_, reject) => (abandon = reject));
    // Heard only during the summary.
    abandoned.catch(() => {});
    const stop = (why: string) => {
      const cancelled = new CancelledError(why);
      abandon(cancelled);
      for (const w of workers) w.stop(cancelled);
    };
    const cancel = () => stop("the run was cancelled");
    const close = () => stop(CLOSED);
    this.#runs.add(close);
    if (this.#closed) close();
    if (options.signal?.aborted) cancel();
    options.signal?.addEventListener("abort", cancel, { once: true });
    const result = (async (): Promise<Run> => {
      try {
        // The chains of part 0, the outcome model, then of each mediator's.
        const sampled = Array.from({ length: 1 + names.length }, (): Chain[] => []);
        const { seed, warmup, draws, targetAccept } = settings;
        const chainsOfWorker = async (w: WorkerClient, k: number) => {
          for (const [part, chains] of sampled.entries()) {
            const stream = part * settings.chains + k;
            const message = { model: plainModel, part, settings: { seed, chain: stream, warmup, draws, targetAccept } };
            chains[k] = await w.call<Chain>("chain", message, [], (done) => progress.update(k, part * total + done));
          }
        };
        await Promise.all(workers.map(chainsOfWorker));
        // Freed before the summary, which another worker makes.
        const finished = new CancelledError("the run has finished");
        workers.forEach((w) => w.stop(finished));
        const [chains, ...others] = sampled;
        const run = { chains, mediators: others.map((of) => ({ chains: of })) };
        const summarised = this.#call<{ results: Results; mediators: Results[] }>("summarise", { model: plainModel, ...drawsOf(run), multipliers });
        const summary = await Promise.race([abandoned, summarised]);
        return { chains, results: summary.results, mediators: names.map((name, j) => ({ name, chains: others[j], results: summary.mediators[j] })) };
      } finally {
        cancel();
        this.#runs.delete(close);
        options.signal?.removeEventListener("abort", cancel);
        progress.finish();
      }
    })();
    // A run cancelled by a caller who no longer waits for its result is not an unhandled rejection.
    result.catch(() => {});
    return { result, cancel, [Symbol.asyncIterator]: () => progress[Symbol.asyncIterator]() };
  }

  /** The default priors of a channel whose variable is `variable` (MODEL.md "Priors"). */
  defaultPriors(variable: Variable): Promise<Priors> {
    return this.#call("defaultPriors", { variable });
  }

  /** The steps a screen offers for the carryover and the saturation of a media channel. */
  priorSteps(): Promise<PriorSteps> {
    return this.#call("priorSteps", {});
  }

  /** The ROI prior whose middle 90% is `low` to `high`; null unless 0 < low < high. */
  roiPriorFromRange(low: number, high: number): Promise<RoiPrior | null> {
    return this.#call("roiPriorFromRange", { low, high });
  }

  /** The ROI prior of an experiment's estimate and its standard error; null unless both are positive. */
  roiPriorFromEstimate(estimate: number, standardError: number): Promise<RoiPrior | null> {
    return this.#call("roiPriorFromEstimate", { estimate, standardError });
  }

  /** What a screen says of an ROI prior: its middle 90% and the probability of an ROI above `value`; null for a prior that is not one. */
  roiPriorReading(prior: RoiPrior, value = 1): Promise<RoiPriorReading | null> {
    return this.#call("roiPriorReading", { prior: { roiMu: prior.roiMu, roiSd: prior.roiSd }, value });
  }

  /**
   * The ROI prior of every channel with spend when the KPI is a count without a value per unit
   * (MODEL.md "Channels"), from the KPI total (scaled to all periods when some have no record) and
   * the spend totals of those channels; null unless every total is positive.
   */
  paidTotalPrior(kpiTotal: number, spendTotals: number[]): Promise<RoiPrior | null> {
    return this.#call("paidTotalPrior", { kpiTotal, spendTotals });
  }

  /**
   * The periods of the year in which the KPI rises every year (MODEL.md "Recurring peaks of the
   * KPI"): runs of bins, `t mod floor(periodsPerYear)`, to offer as periods to enter. None below
   * two years of data. `recorded` as in `Model`, here and in the checks below.
   */
  recurringPeaks(kpi: ArrayLike<number>, periodsPerYear: number, recorded?: readonly boolean[]): Promise<PeakRun[]> {
    return this.#call("recurringPeaks", { kpi: Array.from(kpi), periodsPerYear, recorded: listed(recorded) });
  }

  /**
   * The correlation of each of `controls` with `kpi` as the model reads them, and whether the
   * control is mostly the KPI again (MODEL.md "Reliability labels", `kpi_like_control`).
   */
  controlCorrelations(kpi: ArrayLike<number>, controls: ArrayLike<number>[], recorded?: readonly boolean[]): Promise<{ correlation: number; kpiLike: boolean }[]> {
    return this.#call("controlCorrelations", { kpi: Array.from(kpi), controls: controls.map((c) => Array.from(c)), recorded: listed(recorded) });
  }

  /**
   * How much of each series (one value a period) repeats with the calendar (MODEL.md "Reliability
   * labels", `calendar_share`); NaN below two years of data or for a constant series.
   */
  calendarShares(series: ArrayLike<number>[], periodsPerYear: number, recorded?: readonly boolean[]): Promise<number[]> {
    return this.#call("calendarShares", { series: series.map((s) => Array.from(s)), periodsPerYear, recorded: listed(recorded) });
  }

  /**
   * How each of `variables` (a channel's `media`) shares the season of the KPI, and whether that
   * gives it `seasonal_overlap` (MODEL.md "Reliability labels").
   */
  seasonOverlaps(kpi: ArrayLike<number>, variables: ArrayLike<number>[], periodsPerYear: number, recorded?: readonly boolean[]): Promise<SeasonOverlap[]> {
    return this.#call("seasonOverlaps", { kpi: Array.from(kpi), variables: variables.map((v) => Array.from(v)), periodsPerYear, recorded: listed(recorded) });
  }

  /** How far a reallocation lets each channel move from its present spend (a fraction of it), and its steps, by default. */
  defaultReallocation(): Promise<{ range: number; steps: number }> {
    return this.#call("defaultReallocation", {});
  }

  /**
   * The spend of each channel that gives the most KPI for a budget, over the draws of `run` of
   * `model`, in the whole data or in `periods` alone (MODEL.md "Budget reallocation").
   */
  reallocate(model: AnyModel, run: RunDraws, options: ReallocationOptions = {}): Promise<Reallocation> {
    return this.#call("reallocate", { model: plain(model), ...drawsOf(run), options });
  }

  /** The KPI expected over the periods of `plan`, after the data (MODEL.md "Forecast"). */
  async forecast(model: AnyModel, run: RunDraws, plan: Plan): Promise<Forecast> {
    const message = { ...planMessage(model, plan), noiseSeed: plan.noiseSeed ?? null };
    return this.#call("forecast", { model: plain(model), ...drawsOf(run), plan: message });
  }

  /**
   * For each of `plans`, how much the interval of each channel's effect in `run` would narrow if the
   * plan's periods were observed (MODEL.md "Next move"), its label by `nextMoveLabel`. A geo model takes
   * plans per geo, and with mediators none (`GeoModelError`).
   */
  nextMoves(model: Model, run: RunDraws, plans: NextMovePlan[]): Promise<NextMove[]>;
  nextMoves(model: GeoModel, run: RunDraws, plans: GeoNextMovePlan[]): Promise<NextMove[]>;
  async nextMoves(model: AnyModel, run: RunDraws, plans: (NextMovePlan | GeoNextMovePlan)[]): Promise<NextMove[]> {
    if (isGeoModel(model) && model.mediators?.length) throw new GeoModelError("nextMoves", "one with mediators has no next move");
    if (isGeoModel(model) && plans.some((plan) => plan.horizon * model.population.length > LIMITS.maxGeoPlan)) {
      throw new RangeError(`mbt-mmm: a plan per geo has at most ${LIMITS.maxGeoPlan} geos times periods`);
    }
    const messages = plans.map((plan) => ({ ...planMessage(model, plan), seed: "seed" in plan ? plan.seed : 0 }));
    return this.#call("nextMoves", { model: plain(model), ...drawsOf(run), plans: messages });
  }

  /**
   * What an event of a model of days brought against a fit on the days before it, with a label from its check
   * windows, each a full run. Rejects with `GeoModelError` for a geo model: sum its files to the country
   * (`GeoSpec.country`, `daily`), and with `RangeError` for periods without a record.
   */
  evaluateEvent(model: Model, event: DayRange, options: EventOptions): Promise<EventEvaluation> {
    const engine = { call: <T>(op: string, args: object) => this.#call<T>(op, args), sample: (m: Model, o: SampleOptions) => this.sample(m, o).result };
    return evaluateEvent(engine, model, event, options);
  }

  /**
   * What `run` says about each of `spans` of the periods of `model` (MODEL.md "Results over a
   * span"), each channel with its label in the run.
   */
  async spans(model: AnyModel, run: RunDraws & Pick<Run, "results">, spans: Span[]): Promise<SpanResults[]> {
    const results = resultsOf(model, run);
    const found: SpanFound[] = await this.#call("spans", {
      model: plain(model),
      ...drawsOf(run),
      spans: spans.map((s) => ({ first: s.first, periods: s.periods })),
    });
    return found.map((f, k) => labelledSpan(spans[k], f, results));
  }

  /**
   * What `run` says about each geo of `model`, in the order of the table's `geos`, over `span` or all
   * the periods, with labels of their own: at most medium (MODEL.md "Results per geo").
   */
  async geoResults(model: GeoModel, run: RunDraws & Pick<Run, "results">, span?: Pick<Span, "first" | "periods">): Promise<GeoResults[]> {
    const { channels, mediators } = resultsOf(model, run);
    const { first, periods } = span ?? { first: 0, periods: periodsOf(model) };
    type Found = { kpi: number; baseline: Summary; own: Summary[]; channels: (Omit<GeoChannelResults, "label"> & { cap: Level })[] };
    const found: Found[] = await this.#call("geoResults", { model: plain(model), ...drawsOf(run), span: { first, periods } });
    return found.map((geo) => ({
      kpi: geo.kpi,
      baseline: geo.baseline,
      mediators: geo.own.map((own, j) => ({ own, label: lower(mediators[j].reliability.label, "medium") })),
      channels: geo.channels.map(({ cap, ...c }, i) => ({ ...c, label: lower(channels[i].reliability.label, cap) })),
    }));
  }

  /**
   * The response curve of each channel with spend in the set `periods` of `model` (any, from 0) at
   * each of `multipliers`, with its label in `run` (MODEL.md "Response curves over periods"). Two
   * sets changed at once are one call with both, never two curves added.
   */
  async periodCurves(model: AnyModel, run: RunDraws & Pick<Run, "results">, periods: number[], multipliers: number[]): Promise<PeriodCurve[]> {
    const labels = labelsOf(model, run);
    const found: Omit<PeriodCurve, "label">[] = await this.#call("periodCurves", {
      model: plain(model),
      ...drawsOf(run),
      periods: [...periods],
      multipliers: [...multipliers],
    });
    return found.map((c) => ({ ...c, label: labels[c.channel] }));
  }

  /**
   * What the channels of `model` with spend in each of `sets` of periods bring together at each of
   * `multipliers` of that spend, added draw by draw, with the lowest of their labels in `run`
   * (MODEL.md "Response curves over periods", "Totals"). Each set stands by itself.
   */
  async periodTotals(model: AnyModel, run: RunDraws & Pick<Run, "results">, sets: number[][], multipliers: number[]): Promise<PeriodTotals[]> {
    const labels = labelsOf(model, run);
    const found: Omit<PeriodTotals, "label">[] = await this.#call("periodTotals", {
      model: plain(model),
      ...drawsOf(run),
      sets: sets.map((periods) => [...periods]),
      multipliers: [...multipliers],
    });
    return found.map((f) => ({ ...f, label: lowest(f.channels.map((c) => labels[c])) }));
  }

  /**
   * New amounts tried over the set `periods` of `model`, `multipliers` one per channel (the new
   * amount over the present one), with each channel's label in `run` (MODEL.md "Response curves
   * over periods", "Trying amounts").
   */
  async periodTrial(model: AnyModel, run: RunDraws & Pick<Run, "results">, periods: number[], multipliers: number[]): Promise<PeriodTrial> {
    const labels = labelsOf(model, run);
    const found: Omit<PeriodTrial, "channels"> & { channels: Omit<PeriodTrial["channels"][number], "label">[] } = await this.#call("periodTrial", {
      model: plain(model),
      ...drawsOf(run),
      periods: [...periods],
      multipliers: [...multipliers],
    });
    return { ...found, channels: found.channels.map((c) => ({ ...c, label: labels[c.channel] })) };
  }

  /** How well `run` fits the data of `model` (MODEL.md "Model comparison"). */
  fit(model: AnyModel, run: RunDraws): Promise<Fit> {
    return this.#call("fit", { model: plain(model), ...drawsOf(run) });
  }

  /**
   * The model to sample to compare `model` on its last periods: the periods before them, with the
   * baseline of the whole. Null when they cannot make a model; the comparison then has the fit in
   * the sample alone.
   */
  holdout<M extends AnyModel>(model: M): Promise<Holdout<M> | null> {
    return this.#call("holdout", { model: plain(model) });
  }

  /**
   * How well `run`, a run of `holdout.model`, predicts the periods `model` holds out, from their
   * actual media, frequency and controls.
   */
  holdoutFit<M extends AnyModel>(model: M, holdout: Holdout<M>, run: RunDraws): Promise<Fit> {
    const message = { length: holdout.length, model: plain(holdout.model) };
    return this.#call("holdoutFit", { model: plain(model), holdout: message, ...drawsOf(run) });
  }

  /** Stops every worker of this engine and its runs: calls that wait and calls made after it reject with `CancelledError`. */
  close(): void {
    this.#closed = true;
    this.#runs.forEach((close) => close());
    this.#main?.stop(new CancelledError(CLOSED));
  }
}

