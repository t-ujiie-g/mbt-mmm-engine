///|
test "the weighted quantile is read between the midpoints of the weights" {
  let logs : FixedArray[Double] = [3.0, 1.0, 4.0, 2.0]
  let order = ascending(logs)
  assert_eq(order, [1, 3, 0, 2])
  // Midpoints 0.125, 0.375, 0.625, 0.875: both quantiles fall outside them.
  assert_eq(weighted_log_width(logs, [1.0, 1.0, 1.0, 1.0], order), 3.0)
  // Weight 0 on the extremes: midpoints 0, 0.25, 0.75, 1.
  let narrow = weighted_log_width(logs, [1.0, 0.0, 0.0, 1.0], order)
  assert_true((narrow - 2.6).abs() < 1.0e-12)
  assert_eq(weighted_quantile([1.0, 2.0], [0.25, 0.75], 0.5), 1.5)
  assert_eq(ascending([2.0, 1.0, 2.0]), [1, 0, 2])
}

///|
test "ascending breaks ties by index however many there are" {
  let values = FixedArray::makei(40, i => (i % 3).to_double())
  let want = FixedArray::from_array(
    [0, 1, 2]
    .map(r => Array::makei(40, i => i).filter(i => i % 3 == r))
    .flatten(),
  )
  assert_eq(ascending(values), want)
}
