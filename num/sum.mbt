///|
/// Sum of `xs`, added from left to right as the reference does, so that results
/// differ from it by rounding only (TOOLCHAIN.md "Floating point").
pub fn sum(xs : FixedArray[Double]) -> Double {
  let mut total = 0.0
  for x in xs {
    total += x
  }
  total
}

///|
/// The sum of the products of two arrays of the same length, added from the
/// first to the last.
pub fn dot(xs : FixedArray[Double], ys : FixedArray[Double]) -> Double {
  let mut total = 0.0
  for i in 0..<xs.length() {
    total += xs[i] * ys[i]
  }
  total
}

///|
/// Whether every value is the first one. The mean of 19.99 repeated is not
/// always 19.99, so a spread around the mean does not tell.
pub fn is_constant(xs : FixedArray[Double]) -> Bool {
  xs.iter().all(x => x == xs[0])
}

///|
/// The mean of `xs`: their `sum` divided by their number. NaN when `xs` is empty.
pub fn mean(xs : FixedArray[Double]) -> Double {
  sum(xs) / xs.length().to_double()
}
