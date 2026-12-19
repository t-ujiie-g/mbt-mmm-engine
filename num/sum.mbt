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
/// The mean of `xs`: their `sum` divided by their number. NaN when `xs` is empty.
pub fn mean(xs : FixedArray[Double]) -> Double {
  sum(xs) / xs.length().to_double()
}
