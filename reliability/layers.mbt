///|
/// Two media of a group whose effect draws correlate below this trade off
/// (MODEL.md "Layers").
pub const TRADE_OFF_CORRELATION : Double = -0.5

///|
/// Pearson's correlation of `a` and `b`, of the same length, means and sums
/// from the first value; NaN when either has no spread.
fn correlation(a : FixedArray[Double], b : FixedArray[Double]) -> Double {
  let n = a.length()
  let mut ma = 0.0
  let mut mb = 0.0
  for i in 0..<n {
    ma += a[i]
    mb += b[i]
  }
  ma = ma / n.to_double()
  mb = mb / n.to_double()
  let mut ab = 0.0
  let mut aa = 0.0
  let mut bb = 0.0
  for i in 0..<n {
    let da = a[i] - ma
    let db = b[i] - mb
    ab += da * db
    aa += da * da
    bb += db * db
  }
  if !(aa > 0.0 && bb > 0.0) {
    return @double.not_a_number
  }
  ab / (aa * bb).sqrt()
}

///|
/// How a channel's effect moves with the other channels of its group: the
/// lowest correlation (NaN when there is none), the channel it is with
/// (`partner`, -1 when none), and whether it is below
/// `TRADE_OFF_CORRELATION`.
pub struct TradeOff {
  correlation : Double
  partner : Int32
  trades_off : Bool
}

///|
/// For each channel, the lowest correlation of its effect draws (`effect[c]`,
/// the draws of every chain pooled, chain after chain) with another channel
/// of its group (`group_of[c] >= 0`; the same length as `effect`), a tie
/// going to the first channel and a NaN correlation passed over (MODEL.md
/// "Layers").
pub fn trade_offs(
  effect : Array[FixedArray[Double]],
  group_of : FixedArray[Int32],
) -> Array[TradeOff] {
  Array::makei(effect.length(), i => {
    let mut lowest = @double.not_a_number
    let mut partner = -1
    if group_of[i] >= 0 {
      for j in 0..<effect.length() {
        if j == i || group_of[j] != group_of[i] {
          continue
        }
        let r = correlation(effect[i], effect[j])
        if !r.is_nan() && (partner < 0 || r < lowest) {
          lowest = r
          partner = j
        }
      }
    }
    {
      correlation: lowest,
      partner,
      trades_off: partner >= 0 && lowest < TRADE_OFF_CORRELATION,
    }
  })
}

///|
/// The lower of two labels (MODEL.md "Layers").
fn Level::lower(self : Level, other : Level) -> Level {
  match (self, other) {
    (Low, _) | (_, Low) => Low
    (Medium, _) | (_, Medium) => Medium
    _ => High
  }
}

///|
/// The lowest of `levels`; `Low` when there is none.
pub fn lowest(levels : Array[Level]) -> Level {
  match levels {
    [] => Low
    [first, .. rest] => rest.fold(init=first, (a, b) => a.lower(b))
  }
}
