///|
test "median is the middle value of an odd count and the mean of the two middle values of an even one" {
  assert_eq(@num.median([5.0, 1.0, 4.0, 2.0, 3.0, 7.0, 6.0]), 4.0)
  assert_eq(@num.median([5.0, 1.0, 3.0]), 3.0)
  assert_eq(@num.median([4.0, 1.0, 3.0, 2.0]), 2.5)
  assert_eq(@num.median([-2.0]), -2.0)
}

///|
test "median of no value or with a NaN is NaN, and leaves its input as it was" {
  assert_true(@num.median([]).is_nan())
  assert_true(@num.median([1.0, 0.0 / 0.0, 3.0]).is_nan())
  let xs : FixedArray[Double] = [3.0, 1.0, 2.0]
  ignore(@num.median(xs))
  assert_eq(xs, [3.0, 1.0, 2.0])
}
