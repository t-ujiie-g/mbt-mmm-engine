///|
/// Whether `got` agrees with `expected` as a golden's pass condition asks
/// (COMMANDS.md "Goldens"): the tolerance is relative, and absolute where the
/// expected value is 0.
pub fn within(got : Double, expected : Double, tolerance : Double) -> Bool {
  let scale = if expected == 0.0 { 1.0 } else { expected.abs() }
  (got - expected).abs() <= tolerance * scale
}
