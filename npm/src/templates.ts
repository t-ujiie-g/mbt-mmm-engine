// Templates: named JSON entries kept on the device across projects (FORMATS.md "On-device
// storage"), in one file read and written by the Store. The file is untrusted when it is read back
// (AGENTS.md §8.2): a file that fails any check reads as no templates and is replaced whole by the
// next save.
import { MAX_TEMPLATE_KEY, MAX_TEMPLATE_VALUE_BYTES, MAX_TEMPLATES, MAX_TEMPLATES_FILE_BYTES } from "./limits.ts";
import { FormatError, array, number, object, parseJson, string, toJson } from "./validate.ts";

const TEMPLATES_FORMAT = "mbt-mmm-templates";
const TEMPLATES_VERSION = 1;

/** A named JSON entry kept on the device, shared by every project. */
export interface Template {
  key: string;
  /** Any JSON, as it reads back from storage. */
  value: unknown;
  /** Milliseconds since 1970-01-01 when it was last saved; it orders entries and feeds no result. */
  updated: number;
}

// The most recently updated first; ties by key, so that the order is the same every time.
const byRecent = (a: Template, b: Template) => b.updated - a.updated || (a.key < b.key ? -1 : a.key > b.key ? 1 : 0);

function template(v: unknown, where: string): Template {
  const o = object(v, where);
  if (!Object.hasOwn(o, "value")) throw new FormatError(`${where}.value: missing`);
  return { key: string(o.key, `${where}.key`, MAX_TEMPLATE_KEY), value: o.value, updated: number(o.updated, `${where}.updated`) };
}

/** The templates of a templates file, the most recently updated first; throws FormatError on any failed check. */
export function readTemplates(bytes: Uint8Array): Template[] {
  if (bytes.length > MAX_TEMPLATES_FILE_BYTES) throw new FormatError("templates.json: too large");
  let text: string;
  try {
    text = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    throw new FormatError("templates.json: not UTF-8");
  }
  const o = object(parseJson(text, "templates.json"), "templates.json");
  if (o.format !== TEMPLATES_FORMAT) throw new FormatError("templates.json: another format");
  if (o.version !== TEMPLATES_VERSION) throw new FormatError(`templates.json: version ${String(o.version)}`);
  const list = array(o.templates, "templates.json.templates");
  if (list.length > MAX_TEMPLATES) throw new FormatError(`templates.json: more than ${MAX_TEMPLATES} templates`);
  const templates = list.map((t, i) => template(t, `templates.json.templates[${i}]`));
  if (new Set(templates.map((t) => t.key)).size !== templates.length) throw new FormatError("templates.json: a key twice");
  return templates.sort(byRecent);
}

const encoder = new TextEncoder();

/**
 * The templates file with `key` set to `value` among `templates`, and the entry as it will read
 * back. Refuses a key or value over its limit with a RangeError, and a value that is not JSON (or
 * holds a `__proto__` key, which a read would refuse) with a TypeError. Beyond `MAX_TEMPLATES`
 * entries, or `MAX_TEMPLATES_FILE_BYTES` of file, the least recently updated entries are dropped.
 */
export function withTemplate(templates: readonly Template[], key: string, value: unknown, now: number): { template: Template; bytes: Uint8Array } {
  if (typeof key !== "string") throw new TypeError("mbt-mmm: a template key is a string");
  if (key.length > MAX_TEMPLATE_KEY) throw new RangeError(`mbt-mmm: a template key is at most ${MAX_TEMPLATE_KEY} characters`);
  const text = toJson(value) as string | undefined;
  if (text === undefined) throw new TypeError("mbt-mmm: a template value is JSON");
  if (encoder.encode(text).length > MAX_TEMPLATE_VALUE_BYTES) throw new RangeError(`mbt-mmm: a template value is at most ${MAX_TEMPLATE_VALUE_BYTES} bytes of JSON`);
  let stored: unknown;
  try {
    stored = parseJson(text, "template value");
  } catch (error) {
    throw new TypeError((error as Error).message);
  }
  // Never earlier than the entries it joins: a clock set back does not make it the oldest.
  const updated = templates.reduce((latest, t) => Math.max(latest, t.updated), Number.isFinite(now) ? now : 0);
  const added: Template = { key, value: stored, updated };
  const kept = [added, ...templates.filter((t) => t.key !== key).sort(byRecent)].slice(0, MAX_TEMPLATES);
  return { template: added, bytes: fileOf(kept) };
}

/** The templates file without `key`. */
export function withoutTemplate(templates: readonly Template[], key: string): Uint8Array {
  return fileOf(templates.filter((t) => t.key !== key).sort(byRecent));
}

// The file of `templates` (most recent first), without the oldest of them past MAX_TEMPLATES_FILE_BYTES.
function fileOf(templates: readonly Template[]): Uint8Array {
  const head = encoder.encode(`{"format":${JSON.stringify(TEMPLATES_FORMAT)},"version":${TEMPLATES_VERSION},"templates":[`);
  const tail = encoder.encode("]}");
  const parts = templates.map((t) => encoder.encode(toJson({ key: t.key, value: t.value, updated: t.updated })));
  let size = head.length + tail.length + parts.reduce((sum, p) => sum + p.length, 0) + Math.max(parts.length - 1, 0);
  while (size > MAX_TEMPLATES_FILE_BYTES && parts.length > 1) size -= parts.pop()!.length + 1;
  const out = new Uint8Array(size);
  out.set(head, 0);
  let at = head.length;
  parts.forEach((p, i) => {
    if (i > 0) out[at++] = 0x2c; // ","
    out.set(p, at);
    at += p.length;
  });
  out.set(tail, at);
  return out;
}
