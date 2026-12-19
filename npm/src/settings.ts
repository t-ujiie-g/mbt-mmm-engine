// The sampler's settings, with MODEL.md's defaults filled in: what a run is made with and what
// the store records of it.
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
  const whole = (v: number, min: number) => Number.isSafeInteger(v) && v >= min;
  if (!whole(settings.seed, 0)) throw new RangeError("mbt-mmm: a seed is a whole number from 0 to 2^53 - 1");
  if (!whole(settings.chains, 1) || settings.chains > MAX_CHAINS) throw new RangeError(`mbt-mmm: from 1 to ${MAX_CHAINS} chains`);
  if (!whole(settings.warmup, 0)) throw new RangeError("mbt-mmm: the warm-up is a whole number of transitions");
  if (!whole(settings.draws, 1)) throw new RangeError("mbt-mmm: at least one draw, a whole number");
  if (!(settings.targetAccept > 0 && settings.targetAccept < 1)) throw new RangeError("mbt-mmm: the target acceptance is between 0 and 1");
  if (!settings.multipliers.every((m, i, all) => Number.isFinite(m) && m >= 0 && (i === 0 || m > all[i - 1])))
    throw new RangeError("mbt-mmm: multipliers are finite, not negative and increasing");
  return settings;
}
