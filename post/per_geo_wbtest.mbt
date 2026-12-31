///|
test "a geo is above the country in the draws where its return is higher, not where it is equal" {
  // The country returns 1 a unit of its spend of 4, the geo 1 and then 1.5 of its 2.
  assert_eq(share_above(([2.0, 3.0], 2.0), ([4.0, 4.0], 4.0)), 0.5)
  assert_eq(share_above(([2.0, 3.0], 0.5), ([4.0, 4.0], 0.8)), 0.5)
  assert_eq(share_above(([3.0, 3.0], 0.5), ([4.0, 4.0], 0.8)), 1.0)
  assert_true(share_above(([0.0, 0.0], 0.0), ([4.0, 4.0], 4.0)).is_nan())
  assert_true(share_above(([4.0, 4.0], 4.0), ([4.0, 4.0], 4.0)).is_nan())
}

///|
test "what is observed without noise leaves no width, whatever its rounding" {
  // What is left of the variance of the second row is -4e-16, 0 but for rounding.
  let draws = [1.0, 2.0, 4.0].map(x => {
    FixedArray::from_array([x, x * 9.0 / 10.0])
  })
  let ratio = narrowing(draws, [0.0])
  assert_eq(ratio, [0.0])
}
