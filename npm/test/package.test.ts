import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import * as glue from "../../engine_worker/js/engine.mjs";
import { EFFECTS, EVENT_FLAGS, FLAGS, GRANULARITIES, INPUT_FLAGS, LEVELS, NATIONAL_ONLY, NEXT_MOVE_FLAGS, PRIOR_KEYS, ROLES, VARIABLES } from "../src/names.ts";
import { DEFAULT_SAMPLER, MAX_CHAINS, MAX_TRANSITIONS, isWhole, samplerSettings } from "../src/settings.ts";
import { ENGINE_VERSION } from "../src/version.ts";

const source = (path: string) => readFileSync(new URL(`../../${path}`, import.meta.url), "utf8");

// The arms `Variant => value` of the MoonBit function `fn`, in the order of their values.
function arms(file: string, fn: string): [string, string][] {
  const body = source(file).match(new RegExp(`fn ${fn}\\([^)]*\\)[^{]*\\{([\\s\\S]*?)\\n\\}`))?.[1] ?? "";
  return [...body.matchAll(/^\s*(\w+) => (\S+)$/gm)].map((m) => [m[1], m[2].replaceAll('"', "")] as [string, string]);
}

// The variants of an enum of the engine in the order of their codes on the wire, by their names.
function byCode(fn: string, name: (variant: string) => string): string[] {
  return arms("engine_worker/codes.mbt", fn)
    .sort((a, b) => Number(a[1]) - Number(b[1]))
    .map(([variant]) => name(variant));
}

const namesOf = (file: string, type: string) => {
  const names = new Map(arms(file, `${type}::name`));
  return (variant: string) => names.get(variant) ?? `no name for ${variant}`;
};
const snake = (variant: string) => variant.replace(/(?<!^)([A-Z])/g, "_$1").toLowerCase();

// The members of a union of string literals in types.ts, in order.
const union = (name: string) => [...(source("npm/src/types.ts").match(new RegExp(`export type ${name} =([^;]+);`))?.[1] ?? "").matchAll(/"(\w+)"/g)].map((m) => m[1]);

test("the engine version is the version of moon.mod", () => {
  assert.equal(source("moon.mod").match(/^version = "([^"]+)"$/m)?.[1], ENGINE_VERSION);
});

test("each list of names is the glue's, the engine's in the order of its codes, and the union of types.ts", () => {
  const lists: [readonly string[], readonly string[], string[], string][] = [
    [LEVELS, glue.LEVELS, byCode("level_code", namesOf("reliability/flags.mbt", "Level")), "Level"],
    [FLAGS, glue.FLAGS, byCode("flag_bit", namesOf("reliability/flags.mbt", "Flag")), "Flag"],
    [INPUT_FLAGS, glue.INPUT_FLAGS, byCode("input_flag_code", snake), "InputFlag"],
    [NEXT_MOVE_FLAGS, glue.NEXT_MOVE_FLAGS, byCode("next_move_bit", namesOf("reliability/next_move.mbt", "NextMoveFlag")), "NextMoveFlag"],
    [EVENT_FLAGS, glue.EVENT_FLAGS, byCode("event_bit", namesOf("reliability/event.mbt", "EventFlag")), "EventFlag"],
    [ROLES, glue.ROLES, byCode("role_code", snake), "Role"],
    [GRANULARITIES, glue.GRANULARITIES, byCode("granularity_code", (v) => ({ Daily: "day", Weekly: "week", Monthly: "month" })[v] ?? v), "Granularity"],
  ];
  for (const [list, ofGlue, ofEngine, type] of lists) {
    assert.ok(list.length > 0, type);
    assert.deepEqual([...list], [...ofGlue], type);
    assert.deepEqual([...list], ofEngine, type);
    assert.deepEqual([...list], union(type), type);
  }
  assert.deepEqual([...PRIOR_KEYS], [...glue.PRIOR_KEYS]);
  // What a geo table says of a national channel is not one of the flags a label reads.
  assert.deepEqual([[NATIONAL_ONLY], [glue.NATIONAL_ONLY]], [union("GeoInputFlag"), union("GeoInputFlag")]);
  assert.ok(!([...FLAGS, ...INPUT_FLAGS] as string[]).includes(NATIONAL_ONLY));
  // The glue codes a variable and an effect by their place in these lists.
  assert.deepEqual([...VARIABLES], ["media", "reach_frequency"]);
  assert.deepEqual([...EFFECTS], ["roi", "share"]);
});

test("the sampler's defaults are the engine's constants", () => {
  const settings = source("sampler/settings.mbt");
  const constant = (name: string) => Number(settings.match(new RegExp(`^pub const ${name} : \\w+ = (\\S+)$`, "m"))?.[1]);
  assert.deepEqual(
    { chains: constant("SAMPLER_CHAINS"), warmup: constant("SAMPLER_WARMUP"), draws: constant("SAMPLER_DRAWS"), targetAccept: constant("SAMPLER_TARGET_ACCEPT") },
    { ...DEFAULT_SAMPLER },
  );
});

test("a whole number is a safe integer from its minimum", () => {
  assert.ok(isWhole(0, 0) && isWhole(2 ** 53 - 1, 0) && isWhole(3, 3));
  for (const v of [-1, 0.5, 2 ** 53, NaN, Infinity]) assert.ok(!isWhole(v, 0), String(v));
  assert.ok(!isWhole(2, 3));
});

test("sampler settings fill in the defaults and refuse what a run cannot be made with", () => {
  assert.deepEqual(samplerSettings({ seed: 3 }), { seed: 3, ...DEFAULT_SAMPLER, multipliers: [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] });
  assert.equal(samplerSettings({ seed: 0, chains: MAX_CHAINS }).chains, MAX_CHAINS);
  const longest = samplerSettings({ seed: 0, warmup: MAX_TRANSITIONS, draws: MAX_TRANSITIONS });
  assert.equal(longest.warmup + longest.draws, 2_000_000);
  const bad = [
    { seed: -1 },
    { seed: 2 ** 53 },
    { seed: 1.5 },
    { seed: 1, chains: 0 },
    { seed: 1, chains: MAX_CHAINS + 1 },
    { seed: 1, warmup: -1 },
    { seed: 1, warmup: 0.5 },
    { seed: 1, warmup: MAX_TRANSITIONS + 1 },
    { seed: 1, draws: 0 },
    { seed: 1, draws: MAX_TRANSITIONS + 1 },
    { seed: 1, draws: 2000.5 },
    { seed: 1, targetAccept: 0 },
    { seed: 1, targetAccept: 1 },
    { seed: 1, targetAccept: NaN },
    { seed: 1, multipliers: [1, -0.5] },
    { seed: 1, multipliers: [Infinity] },
    { seed: 1, multipliers: [0, 2, 1] },
    { seed: 1, multipliers: [0, 1, 1] },
  ];
  for (const options of bad) assert.throws(() => samplerSettings(options), RangeError, JSON.stringify(options));
});
