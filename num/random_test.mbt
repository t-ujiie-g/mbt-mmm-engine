///|
#derive(FromJson)
priv struct Stream {
  seed : Array[Double]
  chain : Int32
  u64 : Array[Array[Double]]
  uniform : Array[Double]
  normal : Array[Double]
  after : Array[Double]
}

///|
#derive(FromJson)
priv struct RandomGolden {
  streams : Array[Stream]
}

///|
fn streams() -> Array[Stream] {
  let golden : RandomGolden = @json.from_json(
    @json.parse(@testdata.random_golden),
  ) catch {
    _ => abort("random.json does not decode")
  }
  golden.streams
}

///|
/// A 64-bit integer from its high and low 32 bits, as random.json writes it.
fn joined(halves : Array[Double]) -> UInt64 {
  (halves[0].to_uint64() << 32) | halves[1].to_uint64()
}

///|
test "Rng gives the bits and the uniform numbers of random.json exactly" {
  let all = streams()
  assert_eq(all.length(), 20)
  for stream in all {
    let rng = @num.Rng::new(joined(stream.seed), chain=stream.chain)
    for expected in stream.u64 {
      assert_eq(rng.next_u64(), joined(expected))
    }
    for expected in stream.uniform {
      assert_eq(rng.uniform(), expected)
    }
  }
}

///|
test "Rng::normal matches random.json within 1e-14 and uses two outputs for two numbers" {
  for stream in streams() {
    let rng = @num.Rng::new(joined(stream.seed), chain=stream.chain)
    for _ in 0..<16 {
      ignore(rng.next_u64())
    }
    for expected in stream.normal {
      assert_true((rng.normal() - expected).abs() <= 1.0e-14)
    }
    assert_eq(rng.next_u64(), joined(stream.after))
  }
}

///|
test "Rng::new without a chain is chain 0, and each chain is its own stream" {
  assert_eq(@num.Rng::new(7).next_u64(), @num.Rng::new(7, chain=0).next_u64())
  let first = [0, 1, 2, 3].map(k => @num.Rng::new(7, chain=k).next_u64())
  for i in 0..<4 {
    for j in 0..<i {
      assert_true(first[i] != first[j])
    }
  }
}

///|
test "Rng::uniform is the top 53 bits of an output, in [0, 1)" {
  let a = @num.Rng::new(11)
  let b = @num.Rng::new(11)
  for _ in 0..<1000 {
    let u = a.uniform()
    assert_true(u >= 0.0 && u < 1.0)
    assert_eq(u * 9007199254740992.0, (b.next_u64() >> 11).to_double())
  }
}

///|
test "Rng::normal has the moments of a standard normal" {
  let rng = @num.Rng::new(3, chain=1)
  let n = 20000
  let mut m1 = 0.0
  let mut m2 = 0.0
  let mut m4 = 0.0
  for _ in 0..<n {
    let z = rng.normal()
    m1 += z
    m2 += z * z
    m4 += z * z * z * z
  }
  // Five standard deviations of each: 0.0071, 0.010 and 0.0693.
  assert_true((m1 / n.to_double()).abs() < 0.036)
  assert_true((m2 / n.to_double() - 1.0).abs() < 0.05)
  assert_true((m4 / n.to_double() - 3.0).abs() < 0.347)
}
