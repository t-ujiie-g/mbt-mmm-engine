// The host side of the engine's linear-memory I/O (docs/dev/FORMATS.md "Engine exports"): an
// export reads its input as f64s that the host wrote at mmm_input(bytes), and writes its output as
// f64s at mmm_output(). Runs in Node and in a worker; it uses nothing but the web platform.

// The most bytes `mmm_input` makes room for (`MAX_INPUT_BYTES` of wasmio/memory.mbt).
export const MAX_INPUT_BYTES = 256 * 1024 * 1024;

// Instantiates the engine from its bytes. It imports nothing.
export async function instantiate(bytes) {
  const { instance } = await WebAssembly.instantiate(bytes, {});
  return instance.exports;
}

// Writes `values` (numbers) as the input of the next export.
export function writeInput(engine, values) {
  const addr = engine.mmm_input(values.length * 8);
  if (addr < 0) throw new Error(`the engine refused an input of ${values.length} numbers`);
  new Float64Array(engine.memory.buffer, addr, values.length).set(values);
}

// Reads the output of the last export, which returned `count`: a copy of `count` f64s. A
// negative count is an error code and throws.
export function readOutput(engine, count) {
  if (count < 0) throw new Error(`the engine answered with error ${count}`);
  return new Float64Array(engine.memory.buffer, engine.mmm_output(), count).slice();
}

// Calls `name` with `args` after writing `input`, and returns its output.
export function call(engine, name, input, ...args) {
  writeInput(engine, input);
  return readOutput(engine, engine[name](...args));
}

// Reads the output of the last export as bytes: a copy of `count` bytes. A negative count is an
// error code and throws.
export function readBytes(engine, count) {
  if (count < 0) throw new Error(`the engine answered with error ${count}`);
  return new Uint8Array(engine.memory.buffer, engine.mmm_output(), count).slice();
}

// Writes `bytes` (a Uint8Array) as the input of the next export.
export function writeBytes(engine, bytes) {
  const addr = engine.mmm_input(bytes.length);
  if (addr < 0) throw new Error(`the engine refused an input of ${bytes.length} bytes`);
  new Uint8Array(engine.memory.buffer, addr, bytes.length).set(bytes);
}

// The packed layout of FORMATS.md "Engine exports": little-endian numbers; a string is its UTF-8
// byte length as a u32, then its bytes; a list is its length as a u32, then its items.
export class Packer {
  #bytes = new Uint8Array(1024);
  #view = new DataView(this.#bytes.buffer);
  #length = 0;
  #limit;
  constructor(limit = MAX_INPUT_BYTES) {
    this.#limit = limit;
  }
  // Makes room for `n` more bytes and returns where they start.
  #take(n) {
    const at = this.#length;
    const length = at + n;
    if (length > this.#limit) throw new RangeError(`the engine takes at most ${this.#limit} bytes of input`);
    if (length > this.#bytes.length) {
      const grown = new Uint8Array(Math.min(this.#limit, Math.max(length, 2 * this.#bytes.length)));
      grown.set(this.#bytes);
      this.#bytes = grown;
      this.#view = new DataView(grown.buffer);
    }
    this.#length = length;
    return at;
  }
  u8(v) {
    const at = this.#take(1);
    this.#view.setUint8(at, v);
    return this;
  }
  flag(v) {
    return this.u8(v ? 1 : 0);
  }
  i32(v) {
    const at = this.#take(4);
    this.#view.setInt32(at, v, true);
    return this;
  }
  f64(v) {
    const at = this.#take(8);
    this.#view.setFloat64(at, v, true);
    return this;
  }
  string(s) {
    const bytes = new TextEncoder().encode(s);
    this.i32(bytes.length);
    const at = this.#take(bytes.length);
    this.#bytes.set(bytes, at);
    return this;
  }
  optionString(s) {
    this.flag(s !== null && s !== undefined);
    return s === null || s === undefined ? this : this.string(s);
  }
  i32s(values) {
    this.i32(values.length);
    values.forEach((v) => this.i32(v));
    return this;
  }
  f64s(values) {
    this.i32(values.length);
    values.forEach((v) => this.f64(v));
    return this;
  }
  strings(values) {
    this.i32(values.length);
    values.forEach((v) => this.string(v));
    return this;
  }
  // What has been packed, a view of the packer's own bytes.
  bytes() {
    return this.#bytes.subarray(0, this.#length);
  }
}

export class Unpacker {
  #view;
  #at = 0;
  constructor(bytes) {
    this.#view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  }
  get atEnd() {
    return this.#at === this.#view.byteLength;
  }
  u8() {
    return this.#view.getUint8(this.#at++);
  }
  flag() {
    return this.u8() === 1;
  }
  i32() {
    const v = this.#view.getInt32(this.#at, true);
    this.#at += 4;
    return v;
  }
  f64() {
    const v = this.#view.getFloat64(this.#at, true);
    this.#at += 8;
    return v;
  }
  string() {
    const n = this.i32();
    const bytes = new Uint8Array(this.#view.buffer, this.#view.byteOffset + this.#at, n);
    this.#at += n;
    // A string can start with a byte-order mark, which is kept as a character.
    return new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes);
  }
  list(item) {
    return Array.from({ length: this.i32() }, () => item(this));
  }
  i32s() {
    return this.list((u) => u.i32());
  }
  f64s() {
    return this.list((u) => u.f64());
  }
  strings() {
    return this.list((u) => u.string());
  }
}
