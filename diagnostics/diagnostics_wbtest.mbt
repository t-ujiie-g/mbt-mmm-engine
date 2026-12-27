///|
test "split puts the first halves before the last halves" {
  let halves = split([[1.0, 2.0, 3.0, 4.0, 5.0], [6.0, 7.0, 8.0, 9.0, 10.0]])
  assert_eq(halves, [[1.0, 2.0], [6.0, 7.0], [4.0, 5.0], [9.0, 10.0]])
  assert_eq(split([]), [])
}

///|
test "sorted_order keeps equal values in order and puts NaN last" {
  let flat : FixedArray[Double] = [
    2.0, @double.not_a_number, 1.0, 2.0, @double.not_a_number, -1.0,
  ]
  assert_eq(sorted_order(flat), [5, 2, 0, 3, 1, 4])
}

///|
test "rank_normalize gives ties the score of their average rank" {
  let z = rank_normalize([[2.0, 1.0], [3.0, 2.0]])
  assert_eq(z[0][1], @num.norm_ppf(0.625 / 4.25))
  assert_eq(z[0][0], @num.norm_ppf(2.125 / 4.25))
  assert_eq(z[1][1], z[0][0])
  assert_eq(z[1][0], @num.norm_ppf(3.625 / 4.25))
  assert_eq(z[0][0], 0.0)
}

///|
test "rhat_plain of two shifted chains" {
  let got = rhat_plain([[1.0, 2.0, 3.0], [2.0, 3.0, 4.0]])
  assert_true(@num.within(got, (7.0 / 6.0).sqrt(), 1.0e-15))
}

///|
test "autocovariance divides every lag by the length" {
  let centred : FixedArray[Double] = [-2.0, -1.0, 0.0, 3.0]
  let lags = Array::makei(4, lag => autocovariance(centred, lag))
  assert_eq(lags, [3.5, 0.5, -0.75, -1.5])
}

///|
test "ess of chains too short for a pair of lags is n log10(n)" {
  let got = ess(Array::makei(5, _ => [1.0, 2.0]))
  assert_true(@num.within(got, 10.0, 1.0e-12))
}

///|
test "ess of one chain has no variance between chains to add" {
  let chain : FixedArray[Double] = [
    0.1, 0.4, 0.9, 1.3, 1.1, 0.6, 0.2, -0.3, -0.8, -1.2, -0.9, -0.5, 0.0, 0.5, 1.0,
    1.4, 0.8, 0.3, -0.2, -0.7, -1.1, -0.6, -0.1, 0.45,
  ]
  assert_true(@num.within(ess([chain]), 7.873830605856987, 1.0e-10))
}
