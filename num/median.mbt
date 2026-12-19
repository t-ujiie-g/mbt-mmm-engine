///|
/// The median as NumPy defines it: the middle value of an odd count, the mean
/// of the two middle values of an even count, NaN when any value is NaN or
/// there is none.
pub fn median(xs : FixedArray[Double]) -> Double {
  let size = xs.length()
  if size == 0 || xs.iter().any(x => x.is_nan()) {
    return @double.not_a_number
  }
  let sorted = xs.copy()
  sorted.sort()
  if size % 2 == 1 {
    sorted[size / 2]
  } else {
    (sorted[size / 2 - 1] + sorted[size / 2]) / 2.0
  }
}
