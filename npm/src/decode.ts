// From the bytes of a dropped file to its text (docs/dev/FORMATS.md "Input files"): a
// byte-order mark wins; otherwise UTF-8 if every byte reads as UTF-8; otherwise Shift_JIS, the
// encoding of the exports of Japanese ad platforms. The user can name the encoding instead.

import { LIMITS } from "./limits.ts";

/** The largest file read, in bytes, compared before anything is decoded (`MAX_FILE_BYTES`). */
export const MAX_FILE_BYTES = LIMITS.fileBytes;

/** The encodings a file is read in. */
export type Encoding = "utf-8" | "utf-16le" | "utf-16be" | "shift_jis";

/** Every encoding `decode` accepts. */
export const ENCODINGS: readonly Encoding[] = ["utf-8", "utf-16le", "utf-16be", "shift_jis"];

/** A file larger than `MAX_FILE_BYTES`. */
export class FileTooLargeError extends Error {
  readonly bytes: number;
  constructor(bytes: number) {
    super(`mbt-mmm: the file has ${bytes} bytes, more than ${MAX_FILE_BYTES}`);
    this.name = "FileTooLargeError";
    this.bytes = bytes;
  }
}

/** A file that is not text in the encoding named for it. */
export class EncodingError extends Error {
  readonly encoding: Encoding;
  constructor(encoding: Encoding) {
    super(`mbt-mmm: the file is not ${encoding} text`);
    this.name = "EncodingError";
    this.encoding = encoding;
  }
}

/** The encoding a file's bytes are read in when none is named. */
export function detectEncoding(bytes: Uint8Array): Encoding {
  if (bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) return "utf-8";
  if (bytes[0] === 0xff && bytes[1] === 0xfe) return "utf-16le";
  if (bytes[0] === 0xfe && bytes[1] === 0xff) return "utf-16be";
  try {
    new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    return "utf-8";
  } catch {
    return "shift_jis";
  }
}

/** The text of a file and the encoding it was read in; a byte-order mark is dropped. */
export function decode(bytes: Uint8Array, encoding?: Encoding): { text: string; encoding: Encoding } {
  if (bytes.length > MAX_FILE_BYTES) throw new FileTooLargeError(bytes.length);
  if (encoding !== undefined && !ENCODINGS.includes(encoding)) throw new TypeError(`mbt-mmm: no encoding ${String(encoding)}`);
  const chosen = encoding ?? detectEncoding(bytes);
  try {
    return { text: new TextDecoder(chosen, { fatal: true }).decode(bytes), encoding: chosen };
  } catch {
    throw new EncodingError(chosen);
  }
}
