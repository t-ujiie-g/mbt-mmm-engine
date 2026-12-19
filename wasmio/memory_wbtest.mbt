///|
test "input is refused when negative or too large" {
  assert_eq(prepare_input(-1), -1)
  assert_eq(prepare_input(MAX_INPUT_BYTES + 1), -1)
  assert_eq(prepare_input(0), PAGE)
  assert_eq(input_f64s().length(), 0)
}

///|
test "f64s written as output are read back as input, a trailing part left out" {
  assert_eq(prepare_input(20), PAGE)
  assert_eq(output_addr(), PAGE + 24)
  // Write three values where the input is and read them back.
  input_len.val = 0
  assert_eq(write_f64s([1.5, -2.0, 3.25]), 3)
  input_len.val = 20
  assert_eq(input_f64s(), [1.5, -2.0])
}

///|
test "bytes written as output are read back as input" {
  input_len.val = 0
  assert_eq(write_bytes(b"\x00\x7f\x80\xff"), 4)
  input_len.val = 3
  assert_eq(input_bytes(), b"\x00\x7f\x80")
  assert_eq(prepare_input(0), PAGE)
  assert_eq(input_bytes(), b"")
}

///|
test "the limits are 256 MiB of input and 512 MiB of output" {
  assert_eq(MAX_INPUT_BYTES, 268_435_456)
  assert_eq(MAX_OUTPUT_BYTES, 536_870_912)
}

///|
test "every whole f64 of the input is read" {
  input_len.val = 0
  assert_eq(write_f64s([1.0, 2.0, 3.0]), 3)
  input_len.val = 24
  assert_eq(input_f64s(), [1.0, 2.0, 3.0])
}

///|
test "output past the end of memory grows it before it is written" {
  let have = memory_size() * PAGE
  assert_eq(prepare_input(have - PAGE - 8), PAGE)
  assert_eq(output_addr(), have - 8)
  assert_eq(write_f64s([1.5, -2.0]), 2)
  assert_eq(load_f64(have - 8), 1.5)
  assert_eq(load_f64(have), -2.0)
  let have = memory_size() * PAGE
  assert_eq(prepare_input(have - PAGE - 8), PAGE)
  assert_eq(write_bytes(b"\x01\x02\x03\x04\x05\x06\x07\x08\x09"), 9)
  assert_eq(load_u8(have - 8), 1)
  assert_eq(load_u8(have), 9)
}

///|
test "memory grows by the fewest whole pages the input needs, up to the limit" {
  let have = memory_size() * PAGE
  // Input that ends where memory does needs no page, one byte more one page.
  assert_eq(prepare_input(have - PAGE), PAGE)
  assert_eq(memory_size() * PAGE, have)
  assert_eq(prepare_input(have - PAGE + 1), PAGE)
  assert_eq(memory_size() * PAGE, have + PAGE)
  assert_eq(prepare_input(have + PAGE), PAGE)
  assert_eq(memory_size() * PAGE, have + 2 * PAGE)
  // Exactly the limit is accepted, and memory grows to hold it.
  assert_eq(prepare_input(MAX_INPUT_BYTES), PAGE)
  assert_eq(memory_size() * PAGE, PAGE + MAX_INPUT_BYTES)
  assert_eq(prepare_input(0), PAGE)
}

///|
test "input_length is the length prepared, and stays when a length is refused" {
  assert_eq(prepare_input(20), PAGE)
  assert_eq(input_length(), 20)
  assert_eq(prepare_input(-1), -1)
  assert_eq(input_length(), 20)
  assert_eq(prepare_input(0), PAGE)
  assert_eq(input_length(), 0)
}
