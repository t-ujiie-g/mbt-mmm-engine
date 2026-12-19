///|
test "what a Writer writes a Reader reads back, to the end" {
  let w = @wasmio.Writer::new()
  w.u8(200)
  w.flag(true)
  w.flag(false)
  w.i32(-7)
  w.f64(-1.5)
  w.string("テレビ, \"TV\"")
  w.i32s([1, -2, 3])
  w.f64s([0.25, 1.0e300])
  w.flag(true)
  w.string("")
  w.flag(false)
  let r = @wasmio.Reader::new(w.to_bytes())
  assert_eq(r.u8(), 200)
  assert_eq(r.flag(), true)
  assert_eq(r.flag(), false)
  assert_eq(r.i32(), -7)
  assert_eq(r.f64(), -1.5)
  assert_eq(r.string(), "テレビ, \"TV\"")
  assert_eq(r.i32s(), [1, -2, 3])
  assert_eq(r.f64s(), [0.25, 1.0e300])
  assert_eq(r.option_string(), Some(""))
  assert_eq(r.option_string(), None)
  assert_true(r.ok())
  assert_true(r.at_end())
}

///|
test "numbers are little-endian and a string is its UTF-8 length then its bytes" {
  let w = @wasmio.Writer::new()
  w.i32(258)
  w.string("é")
  assert_eq(w.to_bytes(), b"\x02\x01\x00\x00\x02\x00\x00\x00\xc3\xa9")
}

///|
test "a read past the end fails, gives 0 or the empty string, and stays failed" {
  let r = @wasmio.Reader::new(b"\x01\x00")
  assert_eq(r.i32(), 0)
  assert_false(r.ok())
  assert_eq(r.u8(), 0)
  assert_eq(r.string(), "")
  assert_eq(r.f64(), 0.0)
  assert_false(r.ok())
}

///|
test "a count past the bytes left, a negative count and a flag other than 0 or 1 fail" {
  // Two items of 4 bytes announced, 4 bytes left.
  let short = @wasmio.Reader::new(b"\x02\x00\x00\x00\x01\x00\x00\x00")
  assert_eq(short.i32s(), [])
  assert_false(short.ok())
  let negative = @wasmio.Reader::new(b"\xff\xff\xff\xff")
  assert_eq(negative.count(1), 0)
  assert_false(negative.ok())
  let flag = @wasmio.Reader::new(b"\x02")
  assert_eq(flag.flag(), false)
  assert_false(flag.ok())
  let fits = @wasmio.Reader::new(b"\x01\x00\x00\x00\x05\x00\x00\x00")
  assert_eq(fits.count(4), 1)
  assert_true(fits.ok())
  assert_false(fits.at_end())
}

///|
test "a string that is not UTF-8 fails" {
  let r = @wasmio.Reader::new(b"\x02\x00\x00\x00\xc3\x28")
  assert_eq(r.string(), "")
  assert_false(r.ok())
}

///|
test "a read that ends exactly at the end succeeds, one past it fails" {
  let one = @wasmio.Reader::new(b"\x07")
  assert_eq(one.u8(), 7)
  assert_true(one.ok())
  assert_true(one.at_end())
  assert_eq(one.u8(), 0)
  assert_false(one.ok())
  let int = @wasmio.Reader::new(b"\x01\x00\x00\x00\xfe\xff\xff\xff\x00")
  assert_eq(int.i32(), 1)
  assert_eq(int.i32(), -2)
  assert_true(int.ok())
  // One byte left, four asked for.
  assert_eq(int.i32(), 0)
  assert_false(int.ok())
  let double = @wasmio.Reader::new(b"\x00\x00\x00\x00\x00\x00\xf8\x3f")
  assert_eq(double.f64(), 1.5)
  assert_true(double.ok())
  assert_true(double.at_end())
}

///|
test "a string, i32s and f64s that end exactly at the end are read whole" {
  let text = @wasmio.Reader::new(b"\x02\x00\x00\x00\xc3\xa9")
  assert_eq(text.string(), "é")
  assert_true(text.ok())
  assert_true(text.at_end())
  let ints = @wasmio.Reader::new(b"\x01\x00\x00\x00\x05\x00\x00\x00")
  assert_eq(ints.i32s(), [5])
  assert_true(ints.ok())
  assert_true(ints.at_end())
  let doubles = @wasmio.Reader::new(
    b"\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\xf8\x3f",
  )
  assert_eq(doubles.f64s(), [1.5])
  assert_true(doubles.ok())
  assert_true(doubles.at_end())
}

///|
test "a count of items of no bytes fails instead of dividing by zero" {
  for size in [0, -1] {
    let r = @wasmio.Reader::new(b"\x01\x00\x00\x00\x05\x00\x00\x00")
    assert_eq(r.count(size), 0)
    assert_false(r.ok())
  }
}
