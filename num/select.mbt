///|
/// The values of `xs` at which `chosen` is true, in order; `xs` itself when `chosen` is empty.
pub fn select(
  xs : FixedArray[Double],
  chosen : FixedArray[Bool],
) -> FixedArray[Double] {
  if chosen.is_empty() {
    return xs
  }
  let kept = []
  for i, x in xs {
    if chosen[i] {
      kept.push(x)
    }
  }
  FixedArray::from_array(kept)
}
