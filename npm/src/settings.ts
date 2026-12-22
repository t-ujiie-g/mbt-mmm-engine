// The sampler's settings, with MODEL.md's defaults filled in: what a run is made with.
import type { SampleOptions } from "./types.ts";

/** The sampler's defaults (MODEL.md "Sampler"). */
export const DEFAULT_SAMPLER = { chains: 4, warmup: 1000, draws: 2000, targetAccept: 0.99 } as const;

/**
 * The sampler of the check windows of an evaluated event (MODEL.md "Evaluation of an event"): the
 * one the rule of its label was calibrated with ("Reliability labels"). A smaller one still gives a
 * label, which is then only a guide.
 */
export const EVENT_CHECK_SAMPLER = { chains: 4, warmup: 500, draws: 500 } as const;

/** The multipliers of the spend at which response curves are given by default. */
export const DEFAULT_MULTIPLIERS: readonly number[] = [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2];

/** The most chains a run may have: each runs in a worker of its own. */
export const MAX_CHAINS = 64;

/**
 * The most transitions of a warm-up, and the most draws of a chain: 500 times the default draws, and
 * together far below the 2^31 the engine counts to. A model of many parameters may have fewer draws.
 */
export const MAX_TRANSITIONS = 1_000_000;

/** The most multipliers a curve or a trial over periods is asked at: twice what a screen asks (0 to 5, a tenth apart). */
export const MAX_MULTIPLIERS = 101;

/** Whether `v` is a whole number from `min` to 2^53 - 1. */
export const isWhole = (v: number, min: number): boolean => Number.isSafeInteger(v) && v >= min;

/** Every setting of a run, none left to a default. */
export interface SamplerSettings {
  seed: number;
  chains: number;
  warmup: number;
  draws: number;
  targetAccept: number;
  multipliers: number[];
}

/** The settings `options` stand for. Throws `RangeError` for a setting it cannot use. */
export function samplerSettings(options: SampleOptions): SamplerSettings {
  const settings = {
    seed: options.seed,
    chains: options.chains ?? DEFAULT_SAMPLER.chains,
    warmup: options.warmup ?? DEFAULT_SAMPLER.warmup,
    draws: options.draws ?? DEFAULT_SAMPLER.draws,
    targetAccept: options.targetAccept ?? DEFAULT_SAMPLER.targetAccept,
    multipliers: [...(options.multipliers ?? DEFAULT_MULTIPLIERS)],
  };
  if (!isWhole(settings.seed, 0)) throw new RangeError("mbt-mmm: a seed is a whole number from 0 to 2^53 - 1");
  if (!isWhole(settings.chains, 1) || settings.chains > MAX_CHAINS) throw new RangeError(`mbt-mmm: from 1 to ${MAX_CHAINS} chains`);
  if (!isWhole(settings.warmup, 0) || settings.warmup > MAX_TRANSITIONS) throw new RangeError(`mbt-mmm: the warm-up is from 0 to ${MAX_TRANSITIONS} transitions, a whole number`);
  if (!isWhole(settings.draws, 1) || settings.draws > MAX_TRANSITIONS) throw new RangeError(`mbt-mmm: from 1 to ${MAX_TRANSITIONS} draws a chain, a whole number`);
  if (!(settings.targetAccept > 0 && settings.targetAccept < 1)) throw new RangeError("mbt-mmm: the target acceptance is between 0 and 1");
  if (!settings.multipliers.every((m, i, all) => Number.isFinite(m) && m >= 0 && (i === 0 || m > all[i - 1])))
    throw new RangeError("mbt-mmm: multipliers are finite, not negative and increasing");
  return settings;
}
