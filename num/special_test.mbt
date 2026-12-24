///|
test "norm_cdf agrees with the reference's at both tails and in the centre" {
  let cases : Array[(Double, Double)] = [
    (-8.0, 6.22096057427182e-16),
    (-4.2, 1.3345749015906344e-05),
    (-3.0, 0.0013498980316300957),
    (-0.875, 0.19078695285251063),
    (-0.1, 0.460172162722971),
    (0.0, 0.5),
    (0.3, 0.6179114221889526),
    (1.0, 0.8413447460685429),
    (2.5, 0.9937903346742238),
    (4.3, 0.999991460094529),
    (6.0, 0.9999999990134123),
    (11.5, 1.0),
  ]
  for case in cases {
    let (z, want) = case
    assert_true(@num.within(@num.norm_cdf(z), want, 1.0e-13))
  }
}

///|
test "norm_cdf is continuous where the series hands over to the fraction" {
  let edge = 1.5 * 1.4142135623730951
  let below = @num.norm_cdf(-(edge - 1.0e-9))
  let above = @num.norm_cdf(-(edge + 1.0e-9))
  assert_true(above < below)
  assert_true(@num.within(above, below, 1.0e-8))
  assert_true(
    @num.within(@num.norm_cdf(edge) + @num.norm_cdf(-edge), 1.0, 1.0e-15),
  )
}

///|
test "norm_cdf gives the truncation constants of the reference" {
  let default_norm = @num.log(@num.norm_cdf(11.5) - @num.norm_cdf(-0.875))
  assert_true(@num.within(default_norm, -0.21169305030457777, 1.0e-13))
  let other = @num.log(@num.norm_cdf(17.0) - @num.norm_cdf(-2.8))
  assert_true(@num.within(other, -0.0025584002471605197, 1.0e-12))
}

///|
test "log_beta is the normalising constant of the Beta priors" {
  assert_eq(@num.log_beta(1.0, 1.0), 0.0)
  assert_true(
    @num.within(@num.log_beta(1.0, 99.0), -4.595119850134552, 1.0e-13),
  )
  assert_true(
    @num.within(@num.log_beta(2.0, 3.0), -2.4849066497879995, 1.0e-13),
  )
  assert_true(@num.within(@num.log_beta(2.0, 50.0), -7.84384863815248, 1.0e-13))
  assert_true(@num.within(@num.log_beta(0.5, 0.5), 1.1447298858494008, 1.0e-13))
  assert_true(
    @num.within(@num.log_beta(30.0, 70.0), -61.68661807867977, 1.0e-12),
  )
}

///|
test "trigamma at known points and through its recurrence" {
  let pi = 3.141592653589793
  assert_true(@num.within(@num.trigamma(1.0), pi * pi / 6.0, 1.0e-15))
  assert_true(@num.within(@num.trigamma(0.5), pi * pi / 2.0, 1.0e-15))
  assert_true(@num.within(@num.trigamma(2.0), pi * pi / 6.0 - 1.0, 1.0e-15))
  for x in [0.3, 7.5, 20.0, 99.0, 1.0e4] {
    assert_true(
      @num.within(
        @num.trigamma(x),
        @num.trigamma(x + 1.0) + 1.0 / (x * x),
        1.0e-14,
      ),
    )
  }
}

///|
test "trigamma of a Beta(1, 99) prior's logit is what the reference computes" {
  // num_reference.trigamma(1.0) + num_reference.trigamma(99.0)
  assert_true(
    @num.within(
      @num.trigamma(1.0) + @num.trigamma(99.0),
      1.6449340668482262 + 0.010152197068394282,
      1.0e-15,
    ),
  )
}

///|
test "trigamma is NaN unless its argument is positive" {
  for x in [0.0, -1.5, @double.neg_infinity, @double.not_a_number] {
    assert_true(@num.trigamma(x).is_nan())
  }
}
