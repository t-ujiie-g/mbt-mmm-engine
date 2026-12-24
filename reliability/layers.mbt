///|
/// Two media of a group whose effect draws correlate below this trade off
/// (MODEL.md "Layers").
pub const TRADE_OFF_CORRELATION : Double = -0.5

///|
/// Pearson's correlation of `a` and `b`, of the same length, means and sums
/// from the first value; NaN when either has no spread.
fn correlation(a : FixedArray[Double], b : FixedArray[Double]) -> Double {
  let n = a.length()
  let ma = @num.mean(a)
  let mb = @num.mean(b)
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
  if @num.is_constant(a) || @num.is_constant(b) || !(aa > 0.0 && bb > 0.0) {
    return @double.not_a_number
  }
  ab / (aa * bb).sqrt()
}

///|
/// How a channel's effect moves with the other channels of its group: the lowest correlation (NaN
/// when there is none), the channel it is with (`partner`, -1 when none), and whether it is below
/// `TRADE_OFF_CORRELATION`.
pub struct TradeOff {
  correlation : Double
  partner : Int32
  trades_off : Bool
}

///|
/// For each channel of a group (`group_of[c] >= 0`), the lowest correlation of its effect draws,
/// chains pooled in order, with another channel of its group: a tie goes to the first channel and
/// a NaN correlation is passed over (MODEL.md "Layers"). It needs one group per channel.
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
/// The lowest of `levels`; `Low` when there is none.
pub fn lowest(levels : Array[Level]) -> Level {
  match levels {
    [] => Low
    [first, .. rest] => rest.fold(init=first, (a, b) => a.lower(b))
  }
}
