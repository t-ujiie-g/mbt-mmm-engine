///|
const I32_BYTES : Int32 = 4

///|
/// The size of an f64 in linear memory.
pub const F64_BYTES : Int32 = 8

///|
/// Reads the packed layout of FORMATS.md "Engine exports". A read past the end or a malformed
/// value sets `ok` to false and gives 0 or "", so that a caller reads on and checks `ok` once; a
/// count is checked against the bytes left before anything of that size is made.
pub struct Reader {
  priv bytes : Bytes
  priv mut at : Int32
  priv mut failed : Bool
}

///|
/// A reader at the start of `bytes`.
pub fn Reader::new(bytes : Bytes) -> Reader {
  { bytes, at: 0, failed: false, }
}

///|
/// Whether every read so far was within the bytes and well formed.
pub fn Reader::ok(self : Reader) -> Bool {
  !self.failed
}

///|
/// Whether every byte has been read.
pub fn Reader::at_end(self : Reader) -> Bool {
  self.at == self.bytes.length()
}

///|
fn Reader::take(self : Reader, n : Int32) -> Bool {
  if self.failed || n < 0 || n > self.bytes.length() - self.at {
    self.failed = true
    return false
  }
  true
}

///|
/// One byte, 0 to 255.
pub fn Reader::u8(self : Reader) -> Int32 {
  guard self.take(1) else { return 0 }
  self.at += 1
  self.bytes[self.at - 1].to_int()
}

///|
/// A `u8` that must be 0 or 1.
pub fn Reader::flag(self : Reader) -> Bool {
  match self.u8() {
    0 => false
    1 => true
    _ => {
      self.failed = true
      false
    }
  }
}

///|
fn Reader::u64(self : Reader) -> UInt64 {
  guard self.take(F64_BYTES) else { return 0 }
  let mut v : UInt64 = 0
  for i in 0..<F64_BYTES {
    v = v | (self.bytes[self.at + i].to_uint64() << (8 * i))
  }
  self.at += F64_BYTES
  v
}

///|
/// A little-endian 32-bit integer.
pub fn Reader::i32(self : Reader) -> Int32 {
  guard self.take(I32_BYTES) else { return 0 }
  let mut v = 0
  for i in 0..<I32_BYTES {
    v = v | (self.bytes[self.at + i].to_int() << (8 * i))
  }
  self.at += I32_BYTES
  v
}

///|
/// A little-endian double.
pub fn Reader::f64(self : Reader) -> Double {
  self.u64().reinterpret_as_double()
}

///|
/// A count of items of `size` bytes each that follow: refused (and 0) when negative or more than
/// the bytes left could hold, and always for a `size` below 1.
pub fn Reader::count(self : Reader, size : Int32) -> Int32 {
  let n = self.i32()
  if self.failed ||
    size < 1 ||
    n < 0 ||
    n > (self.bytes.length() - self.at) / size {
    self.failed = true
    return 0
  }
  n
}

///|
/// An `i32` byte length, then that many bytes of UTF-8.
pub fn Reader::string(self : Reader) -> String {
  let n = self.count(1)
  guard self.take(n) else { return "" }
  let text = @utf8.decode(self.bytes[self.at:self.at + n]) catch {
    _ => {
      self.failed = true
      return ""
    }
  }
  self.at += n
  text
}

///|
/// A string preceded by a flag that says whether it is there.
pub fn Reader::option_string(self : Reader) -> String? {
  if self.flag() {
    Some(self.string())
  } else {
    None
  }
}

///|
/// `count` then as many `i32`.
pub fn Reader::i32s(self : Reader) -> Array[Int32] {
  Array::makei(self.count(I32_BYTES), _ => self.i32())
}

///|
/// `count` then as many `f64`.
pub fn Reader::f64s(self : Reader) -> Array[Double] {
  Array::makei(self.count(F64_BYTES), _ => self.f64())
}

///|
/// Writes the packed layout `Reader` reads.
pub struct Writer {
  priv buffer : Buffer
}

///|
/// An empty writer.
pub fn Writer::new() -> Writer {
  { buffer: Buffer(), }
}

///|
/// One byte, the low 8 bits of `v`.
pub fn Writer::u8(self : Writer, v : Int32) -> Unit {
  self.buffer.write_byte(v.to_byte())
}

///|
/// 1 for true, 0 for false, in one byte.
pub fn Writer::flag(self : Writer, v : Bool) -> Unit {
  self.u8(if v { 1 } else { 0 })
}

///|
/// A little-endian 32-bit integer.
pub fn Writer::i32(self : Writer, v : Int32) -> Unit {
  self.buffer.write_int_le(v)
}

///|
/// A little-endian double.
pub fn Writer::f64(self : Writer, v : Double) -> Unit {
  self.buffer.write_double_le(v)
}

///|
/// The UTF-8 byte length of `s`, then its UTF-8 bytes.
pub fn Writer::string(self : Writer, s : String) -> Unit {
  let bytes = @utf8.encode(s)
  self.i32(bytes.length())
  self.buffer.write_bytesview(bytes)
}

///|
/// The length then the values.
pub fn Writer::i32s(self : Writer, values : ArrayView[Int32]) -> Unit {
  self.i32(values.length())
  for v in values {
    self.i32(v)
  }
}

///|
/// The length then the values.
pub fn Writer::f64s(self : Writer, values : ArrayView[Double]) -> Unit {
  self.i32(values.length())
  for v in values {
    self.f64(v)
  }
}

///|
/// What has been written.
pub fn Writer::to_bytes(self : Writer) -> Bytes {
  self.buffer.to_bytes()
}
