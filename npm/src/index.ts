// mbt-mmm: marketing mix modelling in the browser, without UI. Everything numerical runs in
// workers, one engine wasm each; nothing is sent anywhere (docs/dev/ARCHITECTURE.md).
import { WorkerClient } from "./client.ts";
import { FileTooLargeError, MAX_FILE_BYTES, type Encoding } from "./decode.ts";
import { evaluateEvent } from "./event.ts";
import { GeoModelError, isGeoModel } from "./geo.ts";
import { chainsOf, labelsOf, plain, planMessage } from "./model.ts";
import type { GeoResultSource, ResultFile, ResultLevel, ResultSource } from "./result.ts";
import { samplerSettings } from "./settings.ts";
import type {
  AnyModel,
  Chain,
  CsvFile,
  DateColumn,
  EventEvaluation,
  EventOptions,
  Fit,
  Forecast,
  GeoColumn,
  GeoPreparation,
  GeoSpec,
  GeoSplit,
  Holdout,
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
  PeriodCurve,
  PeriodTrial,
  RoiPriorReading,
  Run,
  SampleOptions,
  Spec,
  Split,
  SplitValues,
  Variable,
} from "./types.ts";

export * from "./types.ts";
export { FormatError } from "./validate.ts";
export {
  channelTable,
  readResultFile,
  resultFileText,
  toCsv,
  MAX_RESULT_BYTES,
  RESULT_FORMAT,
  RESULT_LEVELS,
  RESULT_VERSION,
  type ChannelAmounts,
  type GeoResultSource,
  type ResultChannel,
  type ResultFile,
  type ResultLevel,
  type ResultSource,
} from "./result.ts";
export { CancelledError, EngineError } from "./client.ts";
export { decode, detectEncoding, ENCODINGS, EncodingError, FileTooLargeError, MAX_FILE_BYTES, type Encoding } from "./decode.ts";

export { EFFECTS, GRANULARITIES, VARIABLES } from "./names.ts";
export { modelOf, monthSpans } from "./model.ts";
export { GeoModelError, isGeoModel, isGeoTable, nationalFrequency, nationalSeries } from "./geo.ts";
export { movedWithEvent } from "./event.ts";
export { groupModel, layered, mediaModel, nextMoveLabel, type Grouping, type Layered, type LayeredGroup, type LayeredMedium } from "./layers.ts";
export { LIMITS } from "./limits.ts";
export { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER, EVENT_CHECK_SAMPLER, MAX_CHAINS, MAX_MULTIPLIERS, samplerSettings, type SamplerSettings } from "./settings.ts";
export { ENGINE_VERSION } from "./version.ts";

/** Where `Engine.start` finds the worker and the engine wasm. */
export interface EngineOptions {
  /** Where the worker script and the engine wasm are served; by default next to this module. */
  workerUrl?: string | URL;
  wasmUrl?: string | URL;
  /** The engine wasm itself, compiled or as bytes, for a page that may not fetch it. */
  wasm?: WebAssembly.Module | BufferSource;
}

/** A run of the sampler: its progress as an async iterator, its run as a promise, and a way to stop it. */
export interface Sampling extends AsyncIterable<Progress> {
  readonly result: Promise<Run>;
  cancel(): void;
}

/**
 * The engine: one worker for files, tables and summaries, and one per chain while a run lasts.
 * Every call returns a promise; nothing computes on the page's thread.
 */
export class Engine {
  #module: WebAssembly.Module;
  #workerUrl: URL;
  #main: WorkerClient | null = null;

  private constructor(module: WebAssembly.Module, workerUrl: URL) {
    this.#module = module;
    this.#workerUrl = workerUrl;
  }

  /** Compiles the engine wasm once; its workers share it. */
  static async start(options: EngineOptions = {}): Promise<Engine> {
    const workerUrl = new URL(options.workerUrl ?? new URL("./worker.js", import.meta.url), document.baseURI);
    if (options.wasm instanceof WebAssembly.Module) return new Engine(options.wasm, workerUrl);
    if (options.wasm !== undefined) return new Engine(await WebAssembly.compile(options.wasm), workerUrl);
    const wasmUrl = new URL(options.wasmUrl ?? new URL("./engine.wasm", import.meta.url), document.baseURI);
    return new Engine(await WebAssembly.compileStreaming(fetch(wasmUrl)), workerUrl);
  }

  #worker(): WorkerClient {
    if (this.#main === null || this.#main.stopped) this.#main = new WorkerClient(this.#workerUrl, this.#module);
    return this.#main;
  }

  /**
   * Reads a file as CSV (FORMATS.md "Input files"), decoded in `encoding` or the one detected,
   * with `delimiter` or the one detected. The worker keeps its rows for `readNumbers`,
   * `readDates` and `split`, until the next file. The bytes are copied, not taken.
   */
  readCsv(bytes: Uint8Array, options: { encoding?: Encoding; delimiter?: "," | "\t" | ";"; preview?: number } = {}): Promise<CsvFile> {
    // Refused before the copy: the page does not hold a second copy of a file too large to read.
    if (bytes.length > MAX_FILE_BYTES) return Promise.reject(new FileTooLargeError(bytes.length));
    return this.#worker().call("readCsv", { bytes: bytes.slice(), ...options });
  }

  /** Column `column` of the file read last as numbers, with its bad cells. */
  readNumbers(column: number): Promise<NumberColumn> {
    return this.#worker().call("readNumbers", { column });
  }

  /** Column `column` of the file read last as dates, with its bad cells and its granularity. */
  readDates(column: number): Promise<DateColumn> {
    return this.#worker().call("readDates", { column });
  }

  /**
   * Long rows split by the values of column `column`: the rows' days and the values of one numeric
   * column. `groups` pairs a value of the column with the channel it is put in, so that several
   * campaigns make one channel; a value it does not name is a channel of its own.
   */
  split(column: number, days: ArrayLike<number>, values: ArrayLike<number>, groups: [value: string, channel: string][] = []): Promise<Split> {
    return this.#worker().call("split", { column, days: Array.from(days), values: Array.from(values), groups: groups.map(([v, c]) => [v, c]) });
  }

  /** The distinct values of column `column`, in the order they first appear, each with the total of `values` over its rows: what a screen lists to group them. */
  splitValues(column: number, values: ArrayLike<number>): Promise<SplitValues> {
    return this.#worker().call("splitValues", { column, values: Array.from(values) });
  }

  /** Forgets the file read last. */
  dropCsv(): Promise<null> {
    return this.#worker().call("dropCsv", {});
  }

  /** The model's table from the sources of a project (FORMATS.md "Data preparation"). */
  prepare(spec: Spec): Promise<PreparedTable> {
    return this.#worker().call("prepare", { spec });
  }

  /** The geos of column `column` of the file read last, and the geo of each of its data rows. */
  readGeos(column: number): Promise<GeoColumn> {
    return this.#worker().call("readGeos", { column });
  }

  /**
   * As `split`, for a file with a geo column `geoColumn`: per name its rows, one per day and geo.
   * Each of `series` goes into a source of `prepareGeo` as it is.
   */
  splitGeos(column: number, geoColumn: number, days: ArrayLike<number>, values: ArrayLike<number>, groups: [value: string, channel: string][] = []): Promise<GeoSplit> {
    return this.#worker().call("splitGeos", { column, geoColumn, days: Array.from(days), values: Array.from(values), groups: groups.map(([v, c]) => [v, c]) });
  }

  /**
   * The table from sources with a geo column (FORMATS.md "Geography"): that of a geo model, or a
   * national one for `country` or a KPI of one geo. `modelOf` makes the model of either.
   */
  prepareGeo(spec: GeoSpec): Promise<GeoPreparation> {
    return this.#worker().call("prepareGeo", { spec: { ...spec, population: spec.population ?? { geos: [], values: [] }, groups: spec.groups ?? [] } });
  }

  /** The quick estimate, the mode of the model (MODEL.md "Quick estimate"), unconstrained. */
  quick(model: AnyModel): Promise<Float64Array> {
    return this.#worker().call("quick", { model: plain(model) });
  }

  /**
   * The quick estimate with each channel's contribution, ROI and share at the mode: a first
   * answer in milliseconds, without interval or reliability label, which a run replaces.
   */
  quickResults(model: AnyModel): Promise<QuickResults> {
    return this.#worker().call("quickResults", { model: plain(model) });
  }

  /**
   * Samples the model, one worker per chain, and summarises the chains. Iterate it for progress;
   * `result` gives the run; `cancel()` or `signal` stops every chain at once, and `result` rejects
   * with `CancelledError`.
   */
  sample(model: AnyModel, options: SampleOptions): Sampling {
    const settings = samplerSettings(options);
    const multipliers = settings.multipliers;
    const message = plain(model);
    const total = settings.warmup + settings.draws;
    const done = new Array<number>(settings.chains).fill(0);
    const workers = done.map(() => new WorkerClient(this.#workerUrl, this.#module));
    // Progress goes to the iterators waiting for it; the latest is kept for the next to ask.
    let version = 0;
    let finished = false;
    let wake: (() => void) | null = null;
    const notify = () => {
      version++;
      wake?.();
      wake = null;
    };
    const cancel = () => workers.forEach((w) => w.stop("the run was cancelled"));
    if (options.signal?.aborted) cancel();
    options.signal?.addEventListener("abort", cancel, { once: true });
    const result = (async (): Promise<Run> => {
      try {
        const chains = await Promise.all(
          workers.map((w, chain) =>
            w.call<Chain>("chain", { model: message, settings: { seed: settings.seed, chain, warmup: settings.warmup, draws: settings.draws, targetAccept: settings.targetAccept } }, [], (n) => {
              done[chain] = n;
              notify();
            }),
          ),
        );
        workers.forEach((w) => w.stop("finished"));
        const copies = chains.map((c) => ({ draws: c.draws.slice(), divergent: c.divergent }));
        const results = await this.#worker().call<Results>("summarise", { model: message, chains: copies, multipliers }, copies.map((c) => c.draws.buffer));
        return { chains, results };
      } finally {
        cancel();
        options.signal?.removeEventListener("abort", cancel);
        finished = true;
        notify();
      }
    })();
    return {
      result,
      cancel,
      async *[Symbol.asyncIterator]() {
        let seen = -1;
        while (true) {
          if (version !== seen) {
            seen = version;
            yield { done: [...done], total };
          }
          if (finished) return;
          await new Promise<void>((resolve) => (wake = resolve));
        }
      },
    };
  }

  /** The default priors of a channel whose variable is `variable` (MODEL.md "Priors"). */
  defaultPriors(variable: Variable): Promise<Priors> {
    return this.#worker().call("defaultPriors", { variable });
  }

  /** The steps a screen offers for the carryover and the saturation of a media channel. */
  priorSteps(): Promise<PriorSteps> {
    return this.#worker().call("priorSteps", {});
  }

  /** The ROI prior whose middle 90% is `low` to `high`; null unless 0 < low < high. */
  roiPriorFromRange(low: number, high: number): Promise<RoiPrior | null> {
    return this.#worker().call("roiPriorFromRange", { low, high });
  }

  /** The ROI prior of an experiment's estimate and its standard error; null unless both are positive. */
  roiPriorFromEstimate(estimate: number, standardError: number): Promise<RoiPrior | null> {
    return this.#worker().call("roiPriorFromEstimate", { estimate, standardError });
  }

  /** What a screen says of an ROI prior: its middle 90% and the probability of an ROI above `value`; null for a prior that is not one. */
  roiPriorReading(prior: RoiPrior, value = 1): Promise<RoiPriorReading | null> {
    return this.#worker().call("roiPriorReading", { prior: { roi_mu: prior.roi_mu, roi_sd: prior.roi_sd }, value });
  }

  /**
   * The ROI prior of every channel with spend when the KPI is a count without a value per unit
   * (MODEL.md "Channels"), in KPI per currency, from the KPI total and the spend totals of those
   * channels; null unless every total is positive.
   */
  paidTotalPrior(kpiTotal: number, spendTotals: number[]): Promise<RoiPrior | null> {
    return this.#worker().call("paidTotalPrior", { kpiTotal, spendTotals });
  }

  /**
   * The periods of the year in which the KPI rises every year (MODEL.md "Recurring peaks of the
   * KPI"): runs of bins, `t mod floor(periodsPerYear)`, to offer as periods to enter. None below
   * two years of data.
   */
  recurringPeaks(kpi: number[], periodsPerYear: number): Promise<PeakRun[]> {
    return this.#worker().call("recurringPeaks", { kpi: Array.from(kpi), periodsPerYear });
  }

  /**
   * The correlation of each of `controls` with `kpi` as the model reads them, and whether the
   * control is mostly the KPI again (MODEL.md "Reliability labels", `kpi_like_control`).
   */
  controlCorrelations(kpi: ArrayLike<number>, controls: ArrayLike<number>[]): Promise<{ correlation: number; kpiLike: boolean }[]> {
    return this.#worker().call("controlCorrelations", { kpi: Array.from(kpi), controls: controls.map((c) => Array.from(c)) });
  }

  /**
   * How much of each series (one value a period) repeats with the calendar (MODEL.md "Reliability
   * labels", `calendar_share`); NaN below two years of data or for a constant series.
   */
  calendarShares(series: number[][], periodsPerYear: number): Promise<number[]> {
    return this.#worker().call("calendarShares", { series: series.map((s) => Array.from(s)), periodsPerYear });
  }

  /** How far a reallocation lets each channel move from its present spend (a fraction of it), and its steps, by default. */
  defaultReallocation(): Promise<{ range: number; steps: number }> {
    return this.#worker().call("defaultReallocation", {});
  }

  /**
   * The spend of each channel that gives the most KPI for a budget, over the draws of `run` of
   * `model` (MODEL.md "Budget reallocation").
   */
  reallocate(model: AnyModel, run: Pick<Run, "chains">, options: ReallocationOptions = {}): Promise<Reallocation> {
    return this.#worker().call("reallocate", { model: plain(model), chains: chainsOf(run), options });
  }

  /** The KPI expected over the periods of `plan`, after the data (MODEL.md "Forecast"). */
  forecast(model: AnyModel, run: Pick<Run, "chains">, plan: Plan): Promise<Forecast> {
    const message = { ...planMessage(plan), noiseSeed: plan.noiseSeed ?? null };
    return this.#worker().call("forecast", { model: plain(model), chains: chainsOf(run), plan: message });
  }

  /**
   * For each of `plans`, how much the interval of each channel's effect in `run` would narrow if the
   * plan's periods were observed (MODEL.md "Next move"). Label a channel's prediction `nextMoveLabel`.
   * Rejects with `GeoModelError` for a geo model, whose next move is not offered.
   */
  nextMoves(model: Model, run: Pick<Run, "chains">, plans: NextMovePlan[]): Promise<NextMove[]> {
    if (isGeoModel(model)) return Promise.reject(new GeoModelError("nextMoves", "it is not offered for one"));
    const messages = plans.map((plan) => ({ ...planMessage(plan), seed: plan.seed }));
    return this.#worker().call("nextMoves", { model: plain(model), chains: chainsOf(run), plans: messages });
  }

  /**
   * What an event of a model of days brought against a fit on the days before it, with a label from its check
   * windows (MODEL.md "Evaluation of an event"). Each fit is a full run, so this takes a few times as long as one.
   * Rejects with `GeoModelError` for a geo model: sum its files to the country (`GeoSpec.country`, `daily`).
   */
  evaluateEvent(model: Model, event: { first: number; days: number }, options: EventOptions): Promise<EventEvaluation> {
    const engine = { call: <T>(op: string, args: object) => this.#worker().call<T>(op, args), sample: (m: Model, o: SampleOptions) => this.sample(m, o).result };
    return evaluateEvent(engine, model, event, options);
  }

  /**
   * What `run` says about each of `spans` of the periods of `model` (MODEL.md "Results over a
   * span"), each channel with its label in the run.
   */
  async spans(model: AnyModel, run: Pick<Run, "chains" | "results">, spans: Span[]): Promise<SpanResults[]> {
    const found: { kpi: number; spend: number[]; baseline: SpanResults["baseline"]; channels: Omit<SpanResults["channels"][number], "label">[] }[] = await this.#worker().call("spans", {
      model: plain(model),
      chains: chainsOf(run),
      spans: spans.map((s) => [s.first, s.periods]),
    });
    const labels = labelsOf(run);
    return found.map((f, j) => ({ span: spans[j], kpi: f.kpi, spend: f.spend, baseline: f.baseline, channels: f.channels.map((c, i) => ({ ...c, label: labels[i] })) }));
  }

  /**
   * The response curve of each channel with spend in the set `periods` of `model` (any, from 0) at
   * each of `multipliers`, with its label in `run` (MODEL.md "Response curves over periods"). Two
   * sets changed at once are one call with both, never two curves added.
   */
  async periodCurves(model: AnyModel, run: Pick<Run, "chains" | "results">, periods: number[], multipliers: number[]): Promise<PeriodCurve[]> {
    const found: Omit<PeriodCurve, "label">[] = await this.#worker().call("periodCurves", {
      model: plain(model),
      chains: chainsOf(run),
      periods: [...periods],
      multipliers: [...multipliers],
    });
    const labels = labelsOf(run);
    return found.map((c) => ({ ...c, label: labels[c.channel] }));
  }

  /**
   * New amounts tried over the set `periods` of `model`, `multipliers` one per channel (the new
   * amount over the present one), with each channel's label in `run` (MODEL.md "Response curves
   * over periods", "Trying amounts").
   */
  async periodTrial(model: AnyModel, run: Pick<Run, "chains" | "results">, periods: number[], multipliers: number[]): Promise<PeriodTrial> {
    const found: Omit<PeriodTrial, "channels"> & { channels: Omit<PeriodTrial["channels"][number], "label">[] } = await this.#worker().call("periodTrial", {
      model: plain(model),
      chains: chainsOf(run),
      periods: [...periods],
      multipliers: [...multipliers],
    });
    const labels = labelsOf(run);
    return { ...found, channels: found.channels.map((c) => ({ ...c, label: labels[c.channel] })) };
  }

  /** How well `run` fits the data of `model` (MODEL.md "Model comparison"). */
  fit(model: AnyModel, run: Pick<Run, "chains">): Promise<Fit> {
    return this.#worker().call("fit", { model: plain(model), chains: chainsOf(run) });
  }

  /**
   * The model to sample to compare `model` on its last periods: the periods before them, with the
   * baseline of the whole. Null when they cannot make a model; the comparison then has the fit in
   * the sample alone.
   */
  holdout<M extends AnyModel>(model: M): Promise<Holdout<M> | null> {
    return this.#worker().call("holdout", { model: plain(model) });
  }

  /**
   * How well `run`, a run of `holdout.model`, predicts the periods `model` holds out, from their
   * actual media, frequency and controls.
   */
  holdoutFit<M extends AnyModel>(model: M, holdout: Holdout<M>, run: Pick<Run, "chains">): Promise<Fit> {
    const message = { length: holdout.length, model: plain(holdout.model) };
    return this.#worker().call("holdoutFit", { model: plain(model), holdout: message, chains: chainsOf(run) });
  }

  /**
   * The result file of a run at `level` (FORMATS.md "Result file"): `index` by default, which
   * holds nothing from which the KPI could be worked back. Show `resultFileText` of it before saving.
   */
  resultFile(source: ResultSource | GeoResultSource, level: ResultLevel = "index"): Promise<ResultFile> {
    return this.#worker().call("resultFile", { source: { ...source, model: plain(source.model) }, level });
  }

  /** Stops every worker of this engine. */
  close(): void {
    this.#main?.stop("the engine was closed");
    this.#main = null;
  }
}

