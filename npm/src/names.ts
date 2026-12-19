// Names the engine gives by position, as the API spells them: engine_worker/js/engine.mjs reads
// the engine's output with these lists, and this module gives them their types.
// @ts-ignore: the glue is JavaScript shared with the tests in Node; the declarations do not cover it.
import * as glue from "../../engine_worker/js/engine.mjs";
import type { Effect, Flag, Granularity, InputFlag, Level, Priors, Variable } from "./types.ts";

/** Levels of a reliability label, in the engine's order (MODEL.md "Reliability labels"). */
export const LEVELS: readonly Level[] = glue.LEVELS as readonly Level[];

/** Flags, in the order of the bits of the engine's flag words. */
export const FLAGS: readonly Flag[] = glue.FLAGS as readonly Flag[];

/** The flags from the inputs, in the order of their codes in the prepared table (FORMATS.md "Engine exports"). */
export const INPUT_FLAGS: readonly InputFlag[] = glue.INPUT_FLAGS as readonly InputFlag[];

/** The fields of a channel's priors, in the order the engine reads them (MODEL.md "Priors"). */
export const PRIOR_KEYS: readonly (keyof Priors)[] = glue.PRIOR_KEYS as readonly (keyof Priors)[];

/** The granularities of dates and of a prepared table, in the engine's order. */
export const GRANULARITIES: readonly Granularity[] = glue.GRANULARITIES as readonly Granularity[];

/** What a channel's variable is: its media alone, or its reach and frequency (MODEL.md "Channels"). */
export const VARIABLES: readonly Variable[] = ["media", "reach_frequency"];

/** What a channel's prior is put on: its ROI or its share of the KPI (MODEL.md "Channels"). */
export const EFFECTS: readonly Effect[] = ["roi", "share"];
