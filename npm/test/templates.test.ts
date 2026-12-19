import assert from "node:assert/strict";
import { test } from "node:test";
import { MAX_TEMPLATE_KEY, MAX_TEMPLATE_VALUE_BYTES, MAX_TEMPLATES, MAX_TEMPLATES_FILE_BYTES } from "../src/limits.ts";
import { readTemplates, withoutTemplate, withTemplate, type Template } from "../src/templates.ts";
import { FormatError } from "../src/validate.ts";

const bytes = (s: string) => new TextEncoder().encode(s);
const file = (templates: unknown, extra: object = {}) => bytes(JSON.stringify({ format: "mbt-mmm-templates", version: 1, templates, ...extra }));

// Saves in turn, as the store does: each save reads back the file the last one wrote.
function saveAll(saves: [string, unknown, number][], start: Template[] = []): { templates: Template[]; bytes: Uint8Array } {
  let templates = start;
  let last = new Uint8Array(0);
  for (const [key, value, now] of saves) {
    last = withTemplate(templates, key, value, now).bytes;
    templates = readTemplates(last);
  }
  return { templates, bytes: last };
}

test("templates are saved, read back, replaced by key and listed most recent first", () => {
  const value = { shape: "long", spend: "費用", channels: { a: ["x", "y"] }, n: 1.5, none: null };
  const first = withTemplate([], "date,campaign,cost", value, 100);
  assert.deepEqual(first.template, { key: "date,campaign,cost", value, updated: 100 });
  assert.deepEqual(readTemplates(first.bytes), [first.template]);
  const { templates } = saveAll([
    ["a", 1, 100],
    ["b", [2], 200],
    ["c", "3", 300],
    ["a", { again: true }, 400],
  ]);
  assert.deepEqual(templates, [
    { key: "a", value: { again: true }, updated: 400 },
    { key: "c", value: "3", updated: 300 },
    { key: "b", value: [2], updated: 200 },
  ]);
  // Equal times are ordered by key, the same every time.
  assert.deepEqual(saveAll([["z", 0, 5], ["y", 0, 5]]).templates.map((t) => t.key), ["y", "z"]);
});

test("a value reads back as JSON: NaN as null, nothing that is not JSON", () => {
  assert.deepEqual(withTemplate([], "k", { x: NaN, y: undefined, d: [Infinity] }, 1).template.value, { x: null, d: [null] });
  assert.throws(() => withTemplate([], "k", undefined, 1), TypeError);
  assert.throws(() => withTemplate([], "k", () => 1, 1), TypeError);
  // A __proto__ key would make the whole file unreadable: refused at save.
  assert.throws(() => withTemplate([], "k", JSON.parse('{"__proto__":{"x":1}}'), 1), TypeError);
  assert.throws(() => withTemplate([], 1 as unknown as string, 1, 1), TypeError);
});

test("a save never stamps a time earlier than the entries it joins", () => {
  const { templates } = saveAll([["old", 1, 1000], ["new", 2, 10]]);
  assert.deepEqual(templates.map((t) => [t.key, t.updated]), [["new", 1000], ["old", 1000]]);
  assert.equal(withTemplate([], "k", 1, NaN).template.updated, 0);
});

test(`at most ${MAX_TEMPLATES} templates: a save beyond drops the least recently updated`, () => {
  const saves: [string, unknown, number][] = [];
  for (let i = 0; i < MAX_TEMPLATES; i++) saves.push([`k${i}`, i, 1000 + i]);
  const full = saveAll(saves).templates;
  assert.equal(full.length, MAX_TEMPLATES);
  // k0 used again: it is now the newest, and k1 the oldest.
  const touched = saveAll([["k0", "again", 5000]], full).templates;
  assert.equal(touched.length, MAX_TEMPLATES);
  const more = saveAll([["new", "x", 6000]], touched).templates;
  assert.equal(more.length, MAX_TEMPLATES);
  assert.deepEqual(more.slice(0, 2).map((t) => t.key), ["new", "k0"]);
  assert.ok(!more.some((t) => t.key === "k1"));
  assert.ok(more.some((t) => t.key === "k2"));
});

test("a key and a value are accepted at their limit and refused one past it, saying which limit", () => {
  assert.equal(withTemplate([], "k".repeat(MAX_TEMPLATE_KEY), 1, 1).template.key.length, MAX_TEMPLATE_KEY);
  assert.throws(() => withTemplate([], "k".repeat(MAX_TEMPLATE_KEY + 1), 1, 1), (e: Error) => e instanceof RangeError && /key is at most 4096 characters/.test(e.message));
  // A JSON string of n bytes: the quotes and n - 2 ASCII letters; then the same in 3-byte letters.
  const atLimit = "a".repeat(MAX_TEMPLATE_VALUE_BYTES - 2);
  assert.equal(withTemplate([], "k", atLimit, 1).template.value, atLimit);
  assert.throws(() => withTemplate([], "k", atLimit + "a", 1), (e: Error) => e instanceof RangeError && /value is at most 65536 bytes of JSON/.test(e.message));
  assert.throws(() => withTemplate([], "k", "あ".repeat((MAX_TEMPLATE_VALUE_BYTES - 2) / 3 + 1), 1), RangeError);
  // A key at its limit is read back; one past it makes the file fail its check.
  const longKey = file([{ key: "k".repeat(MAX_TEMPLATE_KEY), value: 1, updated: 1 }]);
  assert.equal(readTemplates(longKey).length, 1);
  assert.throws(() => readTemplates(file([{ key: "k".repeat(MAX_TEMPLATE_KEY + 1), value: 1, updated: 1 }])), FormatError);
});

test(`the file stays within ${MAX_TEMPLATES_FILE_BYTES} bytes: a save drops the oldest to fit, a read refuses a larger file`, () => {
  // 70 values of 60 KiB are over 4 MiB.
  const big = "v".repeat(60 * 1024);
  let state: Template[] = [];
  let last = new Uint8Array(0);
  for (let i = 0; i < 70; i++) {
    last = withTemplate(state, `k${i}`, big, 1000 + i).bytes;
    state = readTemplates(last);
  }
  assert.ok(last.length <= MAX_TEMPLATES_FILE_BYTES);
  assert.ok(state.length < 70 && state.length > 60);
  assert.equal(state[0].key, "k69");
  assert.equal(state[state.length - 1].key, `k${70 - state.length}`);
  // A file of exactly the limit is read; one byte more is refused.
  const pad = (n: number) => {
    const shell = file([{ key: "k", value: "", updated: 1 }]);
    return file([{ key: "k", value: "p".repeat(n - shell.length), updated: 1 }]);
  };
  assert.equal(pad(MAX_TEMPLATES_FILE_BYTES).length, MAX_TEMPLATES_FILE_BYTES);
  assert.equal(readTemplates(pad(MAX_TEMPLATES_FILE_BYTES)).length, 1);
  assert.throws(() => readTemplates(pad(MAX_TEMPLATES_FILE_BYTES + 1)), /too large/);
});

test("a file that fails any check is refused whole, and a save over it starts afresh", () => {
  const entry = { key: "k", value: { a: 1 }, updated: 1 };
  const many = Array.from({ length: MAX_TEMPLATES + 1 }, (_, i) => ({ key: `k${i}`, value: i, updated: i }));
  assert.equal(readTemplates(file(many.slice(0, MAX_TEMPLATES))).length, MAX_TEMPLATES);
  const bad: [string, Uint8Array][] = [
    ["not JSON", bytes("{")],
    ["not UTF-8", Uint8Array.from([0x7b, 0xff, 0x7d])],
    ["not an object", bytes("[]")],
    ["another format", file([entry], { format: "mbt-mmm-project" })],
    ["another version", file([entry], { version: 2 })],
    ["no version", bytes(JSON.stringify({ format: "mbt-mmm-templates", templates: [] }))],
    ["templates not a list", file({ 0: entry })],
    ["too many", file(many)],
    ["an entry not an object", file([entry, 1])],
    ["a key not a string", file([{ ...entry, key: 1 }])],
    ["no value", file([{ key: "k", updated: 1 }])],
    ["updated not a number", file([{ ...entry, updated: "1" }])],
    ["updated not finite", bytes('{"format":"mbt-mmm-templates","version":1,"templates":[{"key":"k","value":1,"updated":1e999}]}')],
    ["updated null", file([{ ...entry, updated: null }])],
    ["a key twice", file([entry, { ...entry, updated: 2 }])],
    ["a __proto__ key in a value", bytes('{"format":"mbt-mmm-templates","version":1,"templates":[{"key":"k","value":{"__proto__":{"polluted":1}},"updated":1}]}')],
    ["a __proto__ key in the envelope", bytes('{"format":"mbt-mmm-templates","version":1,"templates":[],"__proto__":{}}')],
  ];
  for (const [why, b] of bad) {
    assert.throws(() => readTemplates(b), FormatError, why);
  }
  assert.equal(({} as Record<string, unknown>).polluted, undefined);
  // The store reads a refused file as no templates; a save then writes a file of its own.
  const { templates } = saveAll([["fresh", 1, 7]], []);
  assert.deepEqual(templates, [{ key: "fresh", value: 1, updated: 7 }]);
});

test("an entry's fields beyond key, value and updated are dropped on read", () => {
  assert.deepEqual(readTemplates(file([{ key: "k", value: 1, updated: 1, extra: "x" }])), [{ key: "k", value: 1, updated: 1 }]);
});

test("a template is removed by key; the others stay in order", () => {
  const { templates } = saveAll([
    ["a", 1, 1],
    ["b", 2, 2],
    ["c", 3, 3],
  ]);
  assert.deepEqual(readTemplates(withoutTemplate(templates, "b")).map((t) => t.key), ["c", "a"]);
  assert.deepEqual(readTemplates(withoutTemplate(templates, "missing")), templates);
  assert.deepEqual(readTemplates(withoutTemplate([{ key: "a", value: 1, updated: 1 }], "a")), []);
});
