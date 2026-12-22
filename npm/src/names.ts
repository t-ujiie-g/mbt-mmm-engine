// Names and values the engine glue defines (engine_worker/js/engine.mjs), with their types here.
// test/package.test.ts checks each list against the glue, the engine and the union in types.ts.
import * as glue from "../../engine_worker/js/engine.mjs";
import type { Effect, EventFlag, Flag, GeoInputFlag, Granularity, InputFlag, Level, NextMoveFlag, Priors, Role, Variable } from "./types.ts";

/** Levels of a reliability label, in the engine's order (MODEL.md "Reliability labels"). */
export const LEVELS = glue.LEVELS as readonly Level[];

/** Flags, in the order of the bits of the engine's flag words. */
export const FLAGS = glue.FLAGS as readonly Flag[];

/** The flags from the inputs, in the order of their codes in the prepared table (FORMATS.md "Engine exports"). */
export const INPUT_FLAGS = glue.INPUT_FLAGS as readonly InputFlag[];

/** What a prepared geo table says of a channel without a series per geo (FORMATS.md "Geography"); no label reads it. */
export const NATIONAL_ONLY = glue.NATIONAL_ONLY as Exclude<GeoInputFlag, InputFlag>;

/** The flags of a next move, in the order of their bits (MODEL.md "Next move"). */
export const NEXT_MOVE_FLAGS = glue.NEXT_MOVE_FLAGS as readonly NextMoveFlag[];

/** The flags of an evaluated event, in the order of their bits (MODEL.md "Reliability labels"). */
export const EVENT_FLAGS = glue.EVENT_FLAGS as readonly EventFlag[];

/** The roles of a source, in the order of their codes (FORMATS.md "Column roles"). */
export const ROLES = glue.ROLES as readonly Role[];

/** The fields of a channel's priors, in the order the engine reads them (MODEL.md "Priors"). */
export const PRIOR_KEYS = glue.PRIOR_KEYS as readonly (keyof Priors)[];

/** The granularities of dates and of a prepared table, in the engine's order. */
export const GRANULARITIES = glue.GRANULARITIES as readonly Granularity[];

/** What a channel's variable is: its media alone, or its reach and frequency (MODEL.md "Channels"). */
export const VARIABLES: readonly Variable[] = ["media", "reach_frequency"];

/** What a channel's prior is put on: its ROI or its share of the KPI (MODEL.md "Channels"). */
export const EFFECTS: readonly Effect[] = ["roi", "share"];

/** The `first_weekday` of a baseline without weekday columns (MODEL.md "Defaults"). */
export const NO_WEEKDAY = glue.NO_WEEKDAY;

/** The value of one unit of the KPI when a model does not say: a KPI in currency. */
export const CURRENCY_KPI_VALUE = glue.CURRENCY_KPI_VALUE;
