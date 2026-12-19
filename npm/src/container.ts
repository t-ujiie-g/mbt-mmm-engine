// The project file: every file of a project in one, to save where the user chooses and to import
// back (FORMATS.md "On-device storage"). Its layout: the 8 bytes MAGIC, the length of the table of
// contents as a little-endian u32, the table of contents as UTF-8 JSON ({format, version, files:
// [{path, size}]}), then the files' bytes in that order. A file that departs from it in any way
// is refused whole.
import { FormatError, array, number, object, parseJson, string } from "./validate.ts";

export const MAGIC = Uint8Array.from([0x6d, 0x62, 0x74, 0x2d, 0x6d, 0x6d, 0x6d, 0x00]); // "mbt-mmm\0"
const CONTAINER_FORMAT = "mbt-mmm-project-file";
const CONTAINER_VERSION = 1;
/** The largest project file read back. */
export const MAX_PROJECT_BYTES = 1024 * 1024 * 1024;
const MAX_CONTENTS_BYTES = 1024 * 1024;
const MAX_FILES = 10_000;

/** A file of a project: its path under the project's directory and its bytes. */
export interface Entry {
  path: string;
  bytes: Uint8Array;
}

/** A name in a stored path: letters, digits, `_`, `-` and `.`, not starting with a dot. */
export const NAME = /^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,63}$/;

/** Whether `path` is a relative path of names, none of them `.` or `..`. */
export const isSafePath = (path: string): boolean => path.length <= 512 && path.split("/").every((name) => NAME.test(name));

export function pack(entries: Entry[]): Uint8Array {
  for (const e of entries) if (!isSafePath(e.path)) throw new FormatError(`a path that cannot be stored: ${e.path}`);
  const contents = new TextEncoder().encode(
    JSON.stringify({ format: CONTAINER_FORMAT, version: CONTAINER_VERSION, files: entries.map((e) => ({ path: e.path, size: e.bytes.length })) }),
  );
  const total = MAGIC.length + 4 + contents.length + entries.reduce((sum, e) => sum + e.bytes.length, 0);
  const out = new Uint8Array(total);
  out.set(MAGIC, 0);
  new DataView(out.buffer).setUint32(MAGIC.length, contents.length, true);
  out.set(contents, MAGIC.length + 4);
  let at = MAGIC.length + 4 + contents.length;
  for (const e of entries) {
    out.set(e.bytes, at);
    at += e.bytes.length;
  }
  return out;
}

/** The files of a project file, as views into `bytes`; the whole file is refused (`FormatError`) if any check fails. */
export function unpack(bytes: Uint8Array): Entry[] {
  const refuse = (what: string): never => {
    throw new FormatError(`not a project file: ${what}`);
  };
  if (bytes.length > MAX_PROJECT_BYTES) refuse("too large");
  if (bytes.length < MAGIC.length + 4 || MAGIC.some((b, i) => bytes[i] !== b)) refuse("no header");
  const length = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getUint32(MAGIC.length, true);
  const start = MAGIC.length + 4;
  if (length > MAX_CONTENTS_BYTES || start + length > bytes.length) refuse("a table of contents out of bounds");
  let text: string;
  try {
    text = new TextDecoder("utf-8", { fatal: true }).decode(bytes.subarray(start, start + length));
  } catch {
    return refuse("a table of contents that is not UTF-8");
  }
  const contents = object(parseJson(text, "contents"), "contents");
  if (contents.format !== CONTAINER_FORMAT) refuse("another format");
  if (contents.version !== CONTAINER_VERSION) refuse(`version ${String(contents.version)}`);
  const files = array(contents.files, "contents.files");
  if (files.length > MAX_FILES) refuse("too many files");
  const seen = new Set<string>();
  let at = start + length;
  const entries = files.map((f, i) => {
    const file = object(f, `contents.files[${i}]`);
    const path = string(file.path, `contents.files[${i}].path`, 512);
    const size = number(file.size, `contents.files[${i}].size`, { integer: true, min: 0 });
    if (!isSafePath(path)) refuse(`a path that cannot be stored: ${path}`);
    if (seen.has(path)) refuse(`a path twice: ${path}`);
    seen.add(path);
    if (at + size > bytes.length) refuse("a file out of bounds");
    // Views into `bytes`, not copies: a project file can be large, and the store copies what it writes.
    const entry = { path, bytes: bytes.subarray(at, at + size) };
    at += size;
    return entry;
  });
  if (at !== bytes.length) refuse("bytes after the last file");
  return entries;
}
