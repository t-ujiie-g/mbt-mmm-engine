import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import * as codes from "../../engine_worker/js/codes.mjs";
import { EFFECTS, FLAGGED_KINDS, GRANULARITIES, LEVELS, NATIONAL_ONLY, VARIABLES } from "../src/names.ts";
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

test("the engine version is the version of moon.mod and of the package", () => {
  assert.equal(JSON.parse(source("npm/package.json")).version, ENGINE_VERSION);
  assert.equal(source("moon.mod").match(/^version = "([^"]+)"$/m)?.[1], ENGINE_VERSION);
});

// The keys of an interface of types.ts, in order.
const keysOf = (name: string) => [...(source("npm/src/types.ts").match(new RegExp(`export interface ${name} \\{([^}]+)\\}`))?.[1] ?? "").matchAll(/^\s*(\w+)\??:/gm)].map((m) => m[1]);

test("each list of names of the glue is the engine's in the order of its codes, and the union of types.ts", () => {
  const lists: [readonly string[], string[], string][] = [
    [codes.LEVELS, byCode("level_code", namesOf("reliability/flags.mbt", "Level")), "Level"],
    [codes.FLAGS, byCode("flag_bit", namesOf("reliability/flags.mbt", "Flag")), "Flag"],
    [codes.INPUT_FLAGS, byCode("input_flag_code", snake), "InputFlag"],
    [codes.NEXT_MOVE_FLAGS, byCode("next_move_bit", namesOf("reliability/next_move.mbt", "NextMoveFlag")), "NextMoveFlag"],
    [codes.EVENT_FLAGS, byCode("event_bit", namesOf("reliability/event.mbt", "EventFlag")), "EventFlag"],
    [codes.ROLES, byCode("role_code", snake), "Role"],
    [codes.GRANULARITIES, byCode("granularity_code", (v) => ({ Daily: "day", Weekly: "week", Monthly: "month" })[v] ?? v), "Granularity"],
  ];
  for (const [ofGlue, ofEngine, type] of lists) {
    assert.ok(ofGlue.length > 0, type);
    assert.deepEqual([...ofGlue], ofEngine, type);
    assert.deepEqual([...ofGlue], union(type), type);
  }
  assert.deepEqual([[...LEVELS], [...GRANULARITIES]], [codes.LEVELS, codes.GRANULARITIES]);
  // What a geo table says of a national channel is not one of the flags a label reads.
  assert.deepEqual([[NATIONAL_ONLY], [codes.NATIONAL_ONLY]], [union("GeoInputFlag"), union("GeoInputFlag")]);
  assert.ok(![...codes.FLAGS, ...codes.INPUT_FLAGS].includes(NATIONAL_ONLY));
  // The glue codes a variable and an effect by their place in these lists.
  assert.deepEqual([[...VARIABLES], codes.VARIABLES.slice(0, 2)], [union("Variable"), union("Variable")]);
  assert.deepEqual([[...EFFECTS], codes.EFFECTS], [union("Effect"), union("Effect")]);
});

test("the fields of the priors are the engine's, in the order it reads them", () => {
  const read = source("model/priors.mbt").match(/fn Priors::to_array\([^)]*\)[^{]*\{([\s\S]*?)\n\}/)?.[1] ?? "";
  assert.deepEqual([...codes.PRIOR_KEYS].map(snake), [...read.matchAll(/self\.(\w+)/g)].map((m) => m[1]));
  assert.deepEqual([...codes.PRIOR_KEYS], keysOf("Priors"));
});

test("the error codes of the glue are the engine's", () => {
  const constants = [...source("engine_worker/io.mbt").matchAll(/^pub const ERROR_(\w+) : Int32 = (-\d+)$/gm)];
  assert.ok(constants.length > 0);
  assert.deepEqual(codes.ERRORS, Object.fromEntries(constants.map((m) => [m[1].toLowerCase(), Number(m[2])])));
  assert.deepEqual(Object.keys(codes.ERRORS), union("EngineErrorCode"));
});

test("the kinds of a refused file and of a table that cannot be made are the engine's", () => {
  const kinds = (file: string, fn: string) => [...(source(file).match(new RegExp(`pub fn ${fn}\\([\\s\\S]*?\\n\\}`))?.[0] ?? "").matchAll(/=> "(\w+)"/g)].map((m) => m[1]);
  assert.deepEqual(kinds("table/csv.mbt", "CsvError::kind"), union("CsvErrorKind"));
  assert.deepEqual(kinds("table/prepare_error.mbt", "PrepareKind::name"), union("PrepareErrorKind"));
});

test("the kinds of a channel that give it a flag are the engine's", () => {
  const spec = source("table/spec.mbt");
  const search = spec.match(/^pub const SEARCH : String = "(\w+)"$/m)?.[1];
  const demand = [...(spec.match(/^pub let demand_kinds [^=]*= \[([^\]]*)\]$/m)?.[1] ?? "").matchAll(/"(\w+)"/g)].map((m) => m[1]);
  assert.deepEqual([...FLAGGED_KINDS], [search, ...demand]);
  assert.deepEqual([...FLAGGED_KINDS], union("FlaggedKind"));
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

test("the API page names every export and method, and the guides every flag and refusal", () => {
  const [index, types, api] = [source("npm/src/index.ts"), source("npm/src/types.ts"), source("docs/api.md")];
  const listed = [...index.matchAll(/^export \{([^}]*)\}/gm)].flatMap((m) => m[1].split(",").map((name: string) => name.trim().replace(/^type /, "")));
  const declared = [...(index + types + source("npm/src/report-types.ts")).matchAll(/^export (?:interface|type|class|const|function) (\w+)/gm)].map((m) => m[1]);
  const methods = [...index.slice(index.indexOf("export class Engine")).matchAll(/^  (?:async )?(\w+)(?:<[^>]*>)?\(/gm)].map((m) => m[1]);
  assert.ok(listed.length > 30 && declared.length > 60 && methods.length > 30);
  const inCode = new Set([...api.matchAll(/`([^`\n]+)`/g)].flatMap((m) => m[1].match(/\w+/g) ?? []));
  assert.deepEqual([...listed, ...declared].filter((name) => !inCode.has(name)), []);
  assert.deepEqual(methods.filter((name) => name !== "constructor" && !api.includes(`\`${name}(`)), []);
  const missing = (page: string, names: string[]) => names.filter((name) => !source(page).includes(`\`${name}\``));
  assert.deepEqual(missing("docs/data.md", [...union("CsvErrorKind"), ...union("PrepareErrorKind")]), []);
  assert.deepEqual(missing("docs/results.md", union("Flag")), []);
  assert.deepEqual(missing("docs/planning.md", [...union("EventFlag"), ...union("NextMoveFlag")]), []);
  assert.deepEqual(missing("docs/api.md", union("EngineErrorCode")), []);
});
