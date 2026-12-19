///|
/// Whether `got` has the length of `expected` and each value within
/// `tolerance` of it (`@num.within`).
pub fn all_within(
  got : FixedArray[Double],
  expected : Array[Double],
  tolerance : Double,
) -> Bool {
  if got.length() != expected.length() {
    return false
  }
  for i, value in expected {
    if !@num.within(got[i], value, tolerance) {
      return false
    }
  }
  true
}
