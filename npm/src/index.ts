// mbt-mmm: marketing mix modelling in the browser, without UI. Everything numerical runs in
// workers, one engine wasm each; nothing is sent anywhere (docs/dev/ARCHITECTURE.md).
import { CancelledError, EngineError, WorkerClient } from "./client.ts";
import { FileTooLargeError, MAX_FILE_BYTES, type Encoding } from "./decode.ts";
import type { ResultFile, ResultLevel, ResultSource } from "./result.ts";
import { EVENT_CHECK_SAMPLER, samplerSettings } from "./settings.ts";
import { LIMITS } from "./limits.ts";
import type {
  Chain,
  CsvFile,
  DateColumn,
  EventEvaluation,
  EventOptions,
  EventSegment,
  Fit,
  Forecast,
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
export { Store, type ProjectInfo, type RunConfig, type SourceInfo, type StoredRun, type StoredRunInfo, type StoreOptions } from "./store.ts";
export type { Template } from "./templates.ts";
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
  type ResultChannel,
  type ResultFile,
  type ResultLevel,
  type ResultSource,
} from "./result.ts";
export { CancelledError, EngineError } from "./client.ts";
export { decode, detectEncoding, ENCODINGS, EncodingError, FileTooLargeError, MAX_FILE_BYTES, type Encoding } from "./decode.ts";

export { EFFECTS, GRANULARITIES, VARIABLES } from "./names.ts";
export { groupModel, layered, mediaModel, nextMoveLabel, type Grouping, type Layered, type LayeredGroup, type LayeredMedium } from "./layers.ts";
export { LIMITS, MAX_TEMPLATE_KEY, MAX_TEMPLATE_VALUE_BYTES, MAX_TEMPLATES, MAX_TEMPLATES_FILE_BYTES } from "./limits.ts";
export { MAX_PROJECT_BYTES } from "./container.ts";
export { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER, EVENT_CHECK_SAMPLER, MAX_CHAINS, samplerSettings, type SamplerSettings } from "./settings.ts";
export { ENGINE_VERSION } from "./version.ts";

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
 * The months of a prepared table as spans, in order: each month holds the periods that start in it
 * (a week falls in the month of its Monday).
 */
export function monthSpans(table: Pick<PreparedTable, "starts">): Span[] {
  const out: Span[] = [];
  table.starts.forEach((day, t) => {
    const name = new Date(day * 86400000).toISOString().slice(0, 7);
    const last = out.at(-1);
    if (last !== undefined && last.name === name) last.periods++;
    else out.push({ name, first: t, periods: 1 });
  });
  return out;
}

/** The model of a prepared table, every channel with the defaults of MODEL.md; a table of days with the weekday of its first day. */
export function modelOf(table: PreparedTable, options: { kpiValue?: number } = {}): Model {
  // Days since 1970-01-01, a Thursday: Monday is 0.
  const weekday = (day: number) => (((day + 3) % 7) + 7) % 7;
  return {
    kpi: table.kpi,
    controls: table.controls.map((c) => c.values),
    channels: table.channels.map((c) => ({
      name: c.name,
      variable: c.variable,
      effect: c.effect,
      spend: c.spend,
      media: c.media,
      frequency: c.frequency,
      flags: [...c.flags],
    })),
    periodsPerYear: table.periods_per_year,
    kpiValue: options.kpiValue,
    ...(table.period === "day" && table.starts.length > 0 ? { firstWeekday: weekday(table.starts[0]) } : {}),
  };
}

// A model as plain arrays, for a message.
function plain(model: Model): object {
  return {
    ...model,
    kpi: Array.from(model.kpi),
    controls: model.controls.map((c) => Array.from(c)),
    channels: model.channels.map((c) => ({
      ...c,
      spend: Array.from(c.spend),
      media: Array.from(c.media),
      frequency: c.frequency === null ? null : Array.from(c.frequency),
    })),
  };
}

// A plan as the worker takes it: plain arrays.
function planMessage(plan: Omit<Plan, "noiseSeed">) {
  const series = (values: ArrayLike<number> | null) => (values === null ? null : Array.from(values));
  return {
    horizon: plan.horizon,
    controls: plan.controls.map(series),
    media: plan.media.map((values) => Array.from(values)),
    frequency: plan.frequency?.map(series) ?? null,
  };
}

// The model of the days of `model` before day `a`, and the days from `a` on as a plan of `horizon`
// days: the controls as they are, but the control `own.control` (the event's own declared period)
// 0 on the first `own.days` days; each channel kept with anything before `a` at its pace (`paces`:
// per channel its pace of media and of frequency). Returns the model, the plan, and per channel of
// `model` its pace or null for a channel left out.
function eventParts(model: Model, a: number, horizon: number, paces: { media: number; frequency: number | null }[], own: { control: number; days: number } | null) {
  const slice = (values: ArrayLike<number>, from: number, to: number) => Array.from(values).slice(from, to);
  const keep = model.channels.map((c) => slice(c.media, 0, a).some((v) => v > 0));
  const kept = model.channels.filter((_, i) => keep[i]);
  const keptPaces = paces.filter((_, i) => keep[i]);
  const before: Model = {
    ...model,
    kpi: slice(model.kpi, 0, a),
    controls: model.controls.map((c) => slice(c, 0, a)),
    channels: kept.map((c) => ({ ...c, spend: slice(c.spend, 0, a), media: slice(c.media, 0, a), frequency: c.frequency === null ? null : slice(c.frequency, 0, a) })),
  };
  const flat = (v: number) => new Array(horizon).fill(v);
  const plan = {
    horizon,
    controls: model.controls.map((c, k) => (own !== null && k === own.control ? slice(c, a, a + horizon).fill(0, 0, own.days) : slice(c, a, a + horizon))),
    media: keptPaces.map((p) => flat(p.media)),
    frequency: keptPaces.map((p) => (p.frequency === null ? null : flat(p.frequency))),
  };
  const pace = paces.map((p, i) => (keep[i] ? p.media : null));
  return { before, plan, pace };
}

/**
 * Whether a control moved with an event, from the medians of the event's multiplier as it was and
 * with the control at its usual level (MODEL.md "Evaluation of an event").
 */
export function movedWithEvent(multiplier: number, usual: number): boolean {
  if (!(multiplier > 0 && usual > 0 && Number.isFinite(multiplier) && Number.isFinite(usual))) return false;
  return Math.max(usual / multiplier, multiplier / usual) >= 1 + LIMITS.eventUsualChange;
}

// The draws of a run's chains, for a message; the run keeps its own.
function chainsOf(run: Pick<Run, "chains">): { draws: Float64Array; divergent: number }[] {
  return run.chains.map((c) => ({ draws: c.draws, divergent: c.divergent }));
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

  readNumbers(column: number): Promise<NumberColumn> {
    return this.#worker().call("readNumbers", { column });
  }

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

  /** The quick estimate, the mode of the model (MODEL.md "Quick estimate"), unconstrained. */
  quick(model: Model): Promise<Float64Array> {
    return this.#worker().call("quick", { model: plain(model) });
  }

  /**
   * The quick estimate with each channel's contribution, ROI and share at the mode: a first
   * answer in milliseconds, without interval or reliability label, which a run replaces.
   */
  quickResults(model: Model): Promise<QuickResults> {
    return this.#worker().call("quickResults", { model: plain(model) });
  }

  /**
   * Samples the model, one worker per chain, and summarises the chains. Iterate it for progress;
   * `result` gives the run; `cancel()` or `signal` stops every chain at once, and `result` rejects
   * with `CancelledError`.
   */
  sample(model: Model, options: SampleOptions): Sampling {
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
   * How much of each series (one value a period: the KPI, a channel's variable) repeats with the
   * calendar (MODEL.md "Reliability labels", `calendar_share`), as `seasonal_overlap` reads it.
   * NaN below two years of data or for a constant series.
   */
  /**
   * The correlation of each of `controls` with `kpi`, both as the model reads them, and whether the
   * control is mostly the KPI again (MODEL.md "Reliability labels", `kpi_like_control`), for the
   * roles proposed and a diagnosis before any run. A correlation of a constant series is NaN.
   */
  controlCorrelations(kpi: ArrayLike<number>, controls: ArrayLike<number>[]): Promise<{ correlation: number; kpiLike: boolean }[]> {
    return this.#worker().call("controlCorrelations", { kpi: Array.from(kpi), controls: controls.map((c) => Array.from(c)) });
  }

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
  reallocate(model: Model, run: Pick<Run, "chains">, options: ReallocationOptions = {}): Promise<Reallocation> {
    return this.#worker().call("reallocate", { model: plain(model), chains: chainsOf(run), options });
  }

  /** The KPI expected over the periods of `plan`, after the data (MODEL.md "Forecast"). */
  forecast(model: Model, run: Pick<Run, "chains">, plan: Plan): Promise<Forecast> {
    const message = { ...planMessage(plan), noiseSeed: plan.noiseSeed ?? null };
    return this.#worker().call("forecast", { model: plain(model), chains: chainsOf(run), plan: message });
  }

  /**
   * For each of `plans`, how much the interval of each channel's effect (its ROI, or its share of
   * the KPI) in `run` would narrow if the plan's periods were observed (MODEL.md "Next move"), the
   * draws pooled once for them all. A channel's prediction is labelled with
   * `nextMoveLabel(its label, the next move)`.
   */
  nextMoves(model: Model, run: Pick<Run, "chains">, plans: NextMovePlan[]): Promise<NextMove[]> {
    const messages = plans.map((plan) => ({ ...planMessage(plan), seed: plan.seed }));
    return this.#worker().call("nextMoves", { model: plain(model), chains: chainsOf(run), plans: messages });
  }

  /**
   * What the event of `event.days` days from day `event.first` of a table of days brought (MODEL.md
   * "Evaluation of an event"): a model fitted on the days before it, the predicted KPI of its days
   * with the advertising at its pace against what happened, and the same on its check windows,
   * which give its label ("Reliability labels"). `modelOf(table)` gives the model of the whole
   * table. When the event's own declared period is among its controls, `options.own` names it: the
   * baseline is then that of the days without the event, and when the period has earlier
   * occurrences `againstEarlier` reads the event against a baseline with their effect.
   * Each run is a full run of the sampler, so this takes a few times as long as one.
   */
  async evaluateEvent(model: Model, event: { first: number; days: number }, options: EventOptions): Promise<EventEvaluation> {
    const T = model.kpi.length;
    const after = options.after ?? 0;
    const whole = (v: number, min: number) => Number.isSafeInteger(v) && v >= min;
    if (model.periodsPerYear !== LIMITS.daysPerYear) throw new RangeError("mbt-mmm: an event is evaluated on a model of days");
    if (!whole(event.first, LIMITS.minPeriods) || !whole(event.days, 1) || !whole(after, 0) || event.first + event.days + after > T) {
      throw new RangeError(`mbt-mmm: an event of whole days within the data, after at least ${LIMITS.minPeriods} days`);
    }
    const declared = options.declared ?? [];
    const own = options.own ?? null;
    if (own !== null && !(Number.isSafeInteger(own) && own >= 0 && own < model.controls.length)) {
      throw new RangeError("mbt-mmm: the event's own period is one of the model's controls");
    }
    const columns = options.columns ?? [];
    if (!columns.every((k) => Number.isSafeInteger(k) && k >= 0 && k < model.controls.length && k !== own)) {
      throw new RangeError("mbt-mmm: the columns are controls of the model other than the event's own period");
    }
    const segments = after > 0 ? [[0, event.days], [event.days, after]] : [[0, event.days]];
    // One window: its model fitted on the days before it, sampled, and its segments read.
    // With `clear`, the event's own period is 0 on its days in the plan; `earlier` then reads the
    // event's days again with the period as declared, when it has days before the event, and
    // `moved` with each of `columns` at its usual level.
    const evaluate = async (a: number, horizon: number, parts: number[][], sampler: EventOptions["sampler"], clear: boolean) => {
      const series = model.channels.flatMap((c) => [Array.from(c.media), c.frequency === null ? [] : Array.from(c.frequency)]);
      const found: number[] = await this.#worker().call("eventPace", { series, start: a });
      const paces = model.channels.map((c, i) => ({ media: found[2 * i], frequency: c.frequency === null ? null : found[2 * i + 1] }));
      const { before, plan, pace } = eventParts(model, a, horizon, paces, clear && own !== null ? { control: own, days: event.days } : null);
      const run = await this.sample(before, { ...sampler, seed: options.seed, signal: options.signal }).result;
      const actual = Array.from(model.kpi).slice(a, a + horizon);
      const read = (controls: number[][], segments: number[][]): Promise<EventSegment[]> =>
        this.#worker().call("eventEffect", {
          model: plain(before),
          chains: chainsOf(run),
          plan: { ...planMessage({ ...plan, controls }), actual, segments, seed: options.seed },
        });
      const segments = await read(plan.controls, parts);
      const declaredAs = clear && own !== null ? Array.from(model.controls[own]) : [];
      const recurs = declaredAs.slice(0, a).some((v) => v !== 0) && declaredAs.slice(a, a + event.days).some((v) => v !== 0);
      const earlier = recurs ? (await read(eventParts(model, a, horizon, paces, null).plan.controls, [[0, event.days]]))[0] : null;
      const moved: EventEvaluation["movedControls"] = [];
      if (clear && columns.length > 0) {
        const levels: number[] = await this.#worker().call("eventPace", { series: columns.map((k) => Array.from(model.controls[k])), start: a });
        for (const [j, control] of columns.entries()) {
          const usual = levels[j];
          const held = plan.controls.map((c, k) => (k === control ? new Array(horizon).fill(usual) : c));
          const { multiplier } = (await read(held, [[0, event.days]]))[0];
          if (movedWithEvent(segments[0].multiplier.q50, multiplier.q50)) moved.push({ control, usual, multiplier });
        }
      }
      return { found: segments, pace, earlier, moved, kpiLike: run.results.run.kpi_like_controls };
    };
    const main = await evaluate(event.first, event.days + after, segments, options.sampler, true);
    const starts: number[] = await this.#worker().call("checkWindows", { start: event.first, length: event.days, declared, periodsPerYear: LIMITS.daysPerYear });
    const checks = [];
    for (const first of starts) {
      const { found } = await evaluate(first, event.days, [[0, event.days]], options.checkSampler ?? EVENT_CHECK_SAMPLER, false);
      checks.push({ first, days: event.days, multiplier: found[0].multiplier });
    }
    const label: { label: EventEvaluation["label"]; flags: EventEvaluation["flags"]; off: number } = await this.#worker().call("eventLabel", {
      nTimes: event.first,
      periodsPerYear: LIMITS.daysPerYear,
      checks: checks.map((c) => [c.multiplier.q05, c.multiplier.q95]),
      kpiLike: main.kpiLike.length > 0,
    });
    return {
      daysFitted: event.first,
      pace: main.pace,
      event: main.found[0],
      after: after > 0 ? main.found[1] : null,
      againstEarlier: main.earlier,
      checks,
      label: label.label,
      flags: label.flags,
      kpiLikeControls: [...main.kpiLike],
      movedControls: main.moved,
      checksOff: label.off,
    };
  }

  /**
   * What `run` says about each of `spans` of the periods of `model` (MODEL.md "Results over a
   * span"), each channel with its label in the run.
   */
  async spans(model: Model, run: Pick<Run, "chains" | "results">, spans: Span[]): Promise<SpanResults[]> {
    const found: { kpi: number; spend: number[]; baseline: SpanResults["baseline"]; channels: Omit<SpanResults["channels"][number], "label">[] }[] = await this.#worker().call("spans", {
      model: plain(model),
      chains: chainsOf(run),
      spans: spans.map((s) => [s.first, s.periods]),
    });
    const labels = run.results.channels.map((c) => c.reliability.label);
    return found.map((f, j) => ({ span: spans[j], kpi: f.kpi, spend: f.spend, baseline: f.baseline, channels: f.channels.map((c, i) => ({ ...c, label: labels[i] })) }));
  }

  /**
   * The response curve of each channel with spend in `periods` (a set of periods of `model`, any,
   * from 0), over the draws of `run`, at each of `multipliers` (MODEL.md "Response curves over
   * periods"): its spend in the set times each multiplier, the rest as it was. Each channel carries
   * its label in the run. Changing two sets at once is one call with both, never two curves added.
   */
  async periodCurves(model: Model, run: Pick<Run, "chains" | "results">, periods: number[], multipliers: number[]): Promise<PeriodCurve[]> {
    const found: Omit<PeriodCurve, "label">[] = await this.#worker().call("periodCurves", {
      model: plain(model),
      chains: chainsOf(run),
      periods: [...periods],
      multipliers: [...multipliers],
    });
    const labels = run.results.channels.map((c) => c.reliability.label);
    return found.map((c) => ({ ...c, label: labels[c.channel] }));
  }

  /**
   * New amounts tried over `periods` of `model` with the draws of `run` (MODEL.md "Response curves
   * over periods", "Trying amounts"): `multipliers` one per channel, the new amount over the present
   * one in the set. Each channel's change against its present amount and the total change, added
   * draw by draw, each channel with its label in the run.
   */
  async periodTrial(model: Model, run: Pick<Run, "chains" | "results">, periods: number[], multipliers: number[]): Promise<PeriodTrial> {
    const found: Omit<PeriodTrial, "channels"> & { channels: Omit<PeriodTrial["channels"][number], "label">[] } = await this.#worker().call("periodTrial", {
      model: plain(model),
      chains: chainsOf(run),
      periods: [...periods],
      multipliers: [...multipliers],
    });
    const labels = run.results.channels.map((c) => c.reliability.label);
    return { ...found, channels: found.channels.map((c) => ({ ...c, label: labels[c.channel] })) };
  }

  /** How well `run` fits the data of `model` (MODEL.md "Model comparison"). */
  fit(model: Model, run: Pick<Run, "chains">): Promise<Fit> {
    return this.#worker().call("fit", { model: plain(model), chains: chainsOf(run) });
  }

  /**
   * The model to sample to compare `model` on its last periods: the periods before them, with the
   * baseline of the whole. Null when they cannot make a model; the comparison then has the fit in
   * the sample alone.
   */
  holdout(model: Model): Promise<Holdout | null> {
    return this.#worker().call("holdout", { model: plain(model) });
  }

  /**
   * How well `run`, a run of `holdout.model`, predicts the periods `model` holds out, from their
   * actual media, frequency and controls.
   */
  holdoutFit(model: Model, holdout: Holdout, run: Pick<Run, "chains">): Promise<Fit> {
    const message = { length: holdout.length, model: plain(holdout.model) };
    return this.#worker().call("holdoutFit", { model: plain(model), holdout: message, chains: chainsOf(run) });
  }

  /**
   * The result file of a run at `level` (FORMATS.md "Result file"): `index` by default, which
   * holds nothing from which the KPI could be worked back. Show `resultFileText` of it before saving.
   */
  resultFile(source: ResultSource, level: ResultLevel = "index"): Promise<ResultFile> {
    return this.#worker().call("resultFile", { source: { ...source, model: plain(source.model) }, level });
  }

  /** Stops every worker of this engine. */
  close(): void {
    this.#main?.stop("the engine was closed");
    this.#main = null;
  }
}

