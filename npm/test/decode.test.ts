import assert from "node:assert/strict";
import { test } from "node:test";
import { decode, detectEncoding, ENCODINGS, EncodingError, FileTooLargeError, MAX_FILE_BYTES } from "../src/decode.ts";

const utf8 = (s: string) => new TextEncoder().encode(s);
// "日付" in Shift_JIS.
const sjis = Uint8Array.from([0x93, 0xfa, 0x95, 0x74]);

test("a byte-order mark decides the encoding and is dropped", () => {
  assert.equal(detectEncoding(Uint8Array.from([0xef, 0xbb, 0xbf, 0x61])), "utf-8");
  assert.equal(detectEncoding(Uint8Array.from([0xff, 0xfe, 0x61, 0x00])), "utf-16le");
  assert.equal(detectEncoding(Uint8Array.from([0xfe, 0xff, 0x00, 0x61])), "utf-16be");
  assert.deepEqual(decode(Uint8Array.from([0xef, 0xbb, 0xbf, 0x61])), { text: "a", encoding: "utf-8" });
  assert.deepEqual(decode(Uint8Array.from([0xff, 0xfe, 0x61, 0x00])), { text: "a", encoding: "utf-16le" });
  assert.deepEqual(decode(Uint8Array.from([0xfe, 0xff, 0x00, 0x61])), { text: "a", encoding: "utf-16be" });
});

test("without a mark: UTF-8 when every byte reads as UTF-8, Shift_JIS otherwise", () => {
  assert.equal(detectEncoding(utf8("日付,売上\n")), "utf-8");
  assert.equal(detectEncoding(utf8("")), "utf-8");
  assert.equal(detectEncoding(sjis), "shift_jis");
  assert.deepEqual(decode(sjis), { text: "日付", encoding: "shift_jis" });
});

test("an encoding named is used, and bytes that are not text in it are refused", () => {
  assert.deepEqual(decode(utf8("abc"), "shift_jis"), { text: "abc", encoding: "shift_jis" });
  assert.throws(() => decode(sjis, "utf-8"), EncodingError);
  assert.throws(() => decode(utf8("a"), "latin1" as never), TypeError);
});

test("ENCODINGS are the encodings decode takes, each read as named", () => {
  const a: Record<string, Uint8Array> = {
    "utf-8": utf8("a"),
    "utf-16le": Uint8Array.from([0x61, 0x00]),
    "utf-16be": Uint8Array.from([0x00, 0x61]),
    shift_jis: utf8("a"),
  };
  assert.deepEqual([...ENCODINGS], Object.keys(a));
  for (const encoding of ENCODINGS) assert.deepEqual(decode(a[encoding], encoding), { text: "a", encoding });
});

test("a file over MAX_FILE_BYTES is refused before it is decoded", () => {
  assert.throws(() => decode(new Uint8Array(MAX_FILE_BYTES + 1)), FileTooLargeError);
  assert.equal(decode(new Uint8Array(3)).text, "\0\0\0");
});
