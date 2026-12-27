///|
test "select keeps the chosen values in order, and all of them without a choice" {
  let xs : FixedArray[Double] = [3.0, 1.0, 2.0]
  assert_eq(@num.select(xs, [true, false, true]), [3.0, 2.0])
  assert_eq(@num.select(xs, [false, false, false]), [])
  assert_eq(@num.select(xs, []), xs)
}
