///|
/// `value` kept within [`lower`, `upper`], for `lower <= upper`; a NaN stays one.
pub fn clamp(value : Double, lower : Double, upper : Double) -> Double {
  let raised = if lower > value { lower } else { value }
  if upper < raised {
    upper
  } else {
    raised
  }
}
