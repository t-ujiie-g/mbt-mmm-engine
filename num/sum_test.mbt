///|
test "sum of no values is 0" {
  assert_eq(@num.sum([]), 0.0)
}

///|
test "sum adds from left to right" {
  // Right to left gives 1.0: the two small terms are absorbed one at a time.
  let xs : FixedArray[Double] = [1.0e-16, 1.0e-16, 1.0]
  assert_eq(@num.sum(xs), 2.0e-16 + 1.0)
  assert_true(1.0e-16 + (1.0e-16 + 1.0) != @num.sum(xs))
}

///|
test "dot adds the products in order" {
  assert_eq(@num.dot([1.0, 2.0, 3.0], [4.0, -5.0, 6.0]), 12.0)
  assert_eq(@num.dot([], []), 0.0)
  // In order: 1e16 + 1 is 1e16, so the small terms are lost only if they come after it.
  assert_eq(@num.dot([1.0, 1.0, 1.0e16], [1.0, 1.0, 1.0]), 1.0e16 + 2.0)
  assert_eq(@num.dot([1.0e16, 1.0, 1.0], [1.0, 1.0, 1.0]), 1.0e16)
}

///|
test "mean divides the sum by the count" {
  assert_eq(@num.mean([1.0, 2.0, 6.0]), 3.0)
  assert_eq(@num.mean([1.0e-16, 1.0e-16, 1.0]), (2.0e-16 + 1.0) / 3.0)
  assert_true(@num.mean([]).is_nan())
}

///|
test "is_constant compares the values, where the mean of 19.99 repeated is not 19.99" {
  let price = FixedArray::make(104, 19.99)
  assert_true(@num.mean(price) != 19.99)
  assert_true(@num.is_constant(price))
  assert_true(@num.is_constant([]))
  assert_true(@num.is_constant([5.0]))
  assert_true(!@num.is_constant([1.0, 1.0, 2.0]))
}
