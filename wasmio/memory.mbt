///|
extern "wasm" fn load_f64(addr : Int32) -> Double =
  #|(func (param i32) (result f64) (f64.load align=1 (local.get 0)))

///|
extern "wasm" fn store_f64(addr : Int32, v : Double) =
  #|(func (param i32) (param f64) (f64.store align=1 (local.get 0) (local.get 1)))

///|
extern "wasm" fn load_u8(addr : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load8_u (local.get 0)))

///|
extern "wasm" fn store_u8(addr : Int32, v : Int32) =
  #|(func (param i32) (param i32) (i32.store8 (local.get 0) (local.get 1)))

///|
extern "wasm" fn memory_size() -> Int32 =
  #|(func (result i32) (memory.size))

///|
extern "wasm" fn memory_grow(pages : Int32) -> Int32 =
  #|(func (param i32) (result i32) (memory.grow (local.get 0)))

///|
/// Where input starts: one 64 KiB page in.
pub const PAGE : Int32 = 65536

///|
/// The largest input accepted, in bytes: a series is at most a few thousand
/// periods and draws are chains x draws x parameters.
pub const MAX_INPUT_BYTES : Int32 = 256 * 1024 * 1024

///|
/// The largest output written, in bytes.
pub const MAX_OUTPUT_BYTES : Int32 = 512 * 1024 * 1024

///|
let input_len : Ref[Int32] = Ref(0)

///|
fn ensure_memory(bytes : Int32) -> Bool {
  let have = memory_size().to_int64() * PAGE.to_int64()
  bytes.to_int64() <= have ||
  memory_grow(
    ((bytes.to_int64() - have + PAGE.to_int64() - 1L) / PAGE.to_int64()).to_int(),
  ) >=
  0
}

///|
/// Makes room for `len` input bytes and returns where the host writes them,
/// or -1 if `len` is negative, over `MAX_INPUT_BYTES` or past what memory can
/// grow to.
pub fn prepare_input(len : Int32) -> Int32 {
  if len < 0 || len > MAX_INPUT_BYTES || !ensure_memory(PAGE + len) {
    return -1
  }
  input_len.val = len
  PAGE
}

///|
/// Where output starts: after the input, 8-byte aligned.
pub fn output_addr() -> Int32 {
  (PAGE + input_len.val + F64_BYTES - 1) / F64_BYTES * F64_BYTES
}

///|
/// The length of the input in bytes, as the host prepared it.
pub fn input_length() -> Int32 {
  input_len.val
}

///|
/// The input read as f64s; a trailing part of one is left out.
pub fn input_f64s() -> FixedArray[Double] {
  let out = FixedArray::make(input_len.val / F64_BYTES, 0.0)
  for i in 0..<out.length() {
    out[i] = load_f64(PAGE + i * F64_BYTES)
  }
  out
}

///|
/// Writes `values` as f64s to the output; returns their count, or -2 if they
/// do not fit.
pub fn write_f64s(values : FixedArray[Double]) -> Int32 {
  let n = values.length()
  guard n <= MAX_OUTPUT_BYTES / F64_BYTES &&
    ensure_memory(output_addr() + n * F64_BYTES) else {
    return -2
  }
  let at = output_addr()
  for i, v in values {
    store_f64(at + i * F64_BYTES, v)
  }
  n
}

///|
/// The input as bytes.
pub fn input_bytes() -> Bytes {
  Bytes::makei(input_len.val, i => load_u8(PAGE + i).to_byte())
}

///|
/// Writes `bytes` to the output; returns their count, or -2 if they do not
/// fit.
pub fn write_bytes(bytes : Bytes) -> Int32 {
  let n = bytes.length()
  guard n <= MAX_OUTPUT_BYTES && ensure_memory(output_addr() + n) else {
    return -2
  }
  let at = output_addr()
  for i, b in bytes {
    store_u8(at + i, b.to_int())
  }
  n
}
