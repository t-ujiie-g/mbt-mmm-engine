// Lists of the names in types.ts. Those the engine gives by position are the glue's
// (engine_worker/js/codes.mjs), typed here; test/package.test.ts checks each against its union.
import * as codes from "../../engine_worker/js/codes.mjs";
import type { Effect, FlaggedKind, GeoInputFlag, Granularity, InputFlag, Level, Variable } from "./types.ts";

/** Levels of a reliability label, in the engine's order (MODEL.md "Reliability labels"). */
export const LEVELS = codes.LEVELS as readonly Level[];

/** What a prepared geo table says of a channel without a series per geo (FORMATS.md "Geography"); no label reads it. */
export const NATIONAL_ONLY = codes.NATIONAL_ONLY as Exclude<GeoInputFlag, InputFlag>;

/** The granularities of dates and of a prepared table, in the engine's order. */
export const GRANULARITIES = codes.GRANULARITIES as readonly Granularity[];

/** What a channel's variable is: its media alone, or its reach and frequency (MODEL.md "Channels"). */
export const VARIABLES: readonly Variable[] = ["media", "reach_frequency"];

/** What a channel's prior is put on: its ROI or its share of the KPI (MODEL.md "Channels"). */
export const EFFECTS: readonly Effect[] = ["roi", "share"];

/** The kinds of a channel that can give it a flag (`ChannelSpec.kind`; FORMATS.md "Channels"). */
export const FLAGGED_KINDS: readonly FlaggedKind[] = ["search", "brand_search", "retargeting"];
