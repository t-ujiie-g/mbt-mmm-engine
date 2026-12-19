///|
const TWO_PI : Double = 6.283185307179586

///|
/// 2^-53: what turns the top 53 bits of an output into a number in [0, 1).
const UNIT_53 : Double = 1.1102230246251565e-16

///|
/// The words of the jump polynomial of xoshiro256.
let jump_words : FixedArray[UInt64] = [
  0x180EC6D33CFD0ABAUL, 0xD5A61266F0C9392CUL, 0xA9582618E03FC9AAUL, 0x39ABDC4529B1661CUL,
]

///|
/// The random numbers of one chain (MODEL.md "Sampler"): xoshiro256++
/// 1.0 by David Blackman and Sebastiano Vigna (public domain,
/// https://prng.di.unimi.it/). The same seed and chain give the same bits
/// and the same uniform numbers on every backend; the normal numbers go
/// through `log`, `sin` and `cos` and can differ in the last bit from one
/// backend to another.
pub struct Rng {
  priv mut s0 : UInt64
  priv mut s1 : UInt64
  priv mut s2 : UInt64
  priv mut s3 : UInt64
  priv mut has_spare : Bool
  priv mut spare : Double
}

///|
fn rotl(x : UInt64, k : Int32) -> UInt64 {
  (x << k) | (x >> (64 - k))
}

///|
/// The stream of chain `chain` for `seed`: the state comes from four outputs
/// of splitmix64 started at `seed`, then jumps `chain` times, each jump
/// 2^128 outputs ahead, so the streams of the chains never overlap.
pub fn Rng::new(seed : UInt64, chain~ : Int32 = 0) -> Rng {
  let words : FixedArray[UInt64] = [0, 0, 0, 0]
  let mut state = seed
  for i in 0..<4 {
    state = state + 0x9E3779B97F4A7C15UL
    let mut z = state
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL
    words[i] = z ^ (z >> 31)
  }
  let rng = {
    s0: words[0],
    s1: words[1],
    s2: words[2],
    s3: words[3],
    has_spare: false,
    spare: 0.0,
  }
  for _ in 0..<chain {
    rng.jump()
  }
  rng
}

///|
/// The next 64 random bits.
pub fn Rng::next_u64(self : Rng) -> UInt64 {
  let result = rotl(self.s0 + self.s3, 23) + self.s0
  let t = self.s1 << 17
  self.s2 = self.s2 ^ self.s0
  self.s3 = self.s3 ^ self.s1
  self.s1 = self.s1 ^ self.s2
  self.s0 = self.s0 ^ self.s3
  self.s2 = self.s2 ^ t
  self.s3 = rotl(self.s3, 45)
  result
}

///|
fn Rng::jump(self : Rng) -> Unit {
  let mut a0 = 0UL
  let mut a1 = 0UL
  let mut a2 = 0UL
  let mut a3 = 0UL
  for word in jump_words {
    for bit in 0..<64 {
      if ((word >> bit) & 1UL) == 1UL {
        a0 = a0 ^ self.s0
        a1 = a1 ^ self.s1
        a2 = a2 ^ self.s2
        a3 = a3 ^ self.s3
      }
      ignore(self.next_u64())
    }
  }
  self.s0 = a0
  self.s1 = a1
  self.s2 = a2
  self.s3 = a3
}

///|
/// A number in [0, 1), every multiple of 2^-53 equally likely: the top 53
/// bits of one output.
pub fn Rng::uniform(self : Rng) -> Double {
  (self.next_u64() >> 11).to_double() * UNIT_53
}

///|
/// A standard normal number by the Box-Muller transform: two outputs give two
/// numbers, returned by this call and the next.
pub fn Rng::normal(self : Rng) -> Double {
  if self.has_spare {
    self.has_spare = false
    return self.spare
  }
  let u1 = ((self.next_u64() >> 11) + 1UL).to_double() * UNIT_53
  let u2 = (self.next_u64() >> 11).to_double() * UNIT_53
  let r = (-2.0 * log(u1)).sqrt()
  let angle = TWO_PI * u2
  self.spare = r * sin(angle)
  self.has_spare = true
  r * cos(angle)
}
