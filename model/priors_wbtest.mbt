///|
test "Priors::usable wants finite parameters, positive widths and an ec within its range" {
  let d = Priors::default()
  assert_true(d.usable())
  assert_true(
    Priors::default(variable=ReachFrequency).usable(variable=ReachFrequency),
  )
  assert_true(
    { ..d, roi_mu: -3.0, ec_mu: -1.0, ec_sd: 1.0, alpha_a: 0.5, }.usable(),
  )
  let nan = @double.not_a_number
  let inf = @double.infinity
  for bad in [0.0, -1.0, nan, inf] {
    assert_false({ ..d, roi_sd: bad, }.usable())
    assert_false({ ..d, share_a: bad, }.usable())
    assert_false({ ..d, share_b: bad, }.usable())
    assert_false({ ..d, alpha_a: bad, }.usable())
    assert_false({ ..d, alpha_b: bad, }.usable())
    assert_false({ ..d, ec_sd: bad, }.usable())
    assert_false({ ..d, slope_sd: bad, }.usable())
  }
  for bad in [nan, inf] {
    assert_false({ ..d, roi_mu: bad, }.usable())
    assert_false({ ..d, ec_mu: bad, }.usable())
    assert_false({ ..d, slope_mu: bad, }.usable())
  }
  assert_false({ ..d, roi_mu: 710.0, }.usable())
  assert_false({ ..d, slope_mu: 710.0, }.usable())
  assert_false({ ..d, ec_mu: 30.0, ec_sd: 1.0, }.usable())
  assert_false({ ..d, ec_mu: -5.0, ec_sd: 1.0, }.usable())
  assert_true({ ..d, ec_mu: 30.0, ec_sd: 1.0, }.usable(variable=ReachFrequency))
  assert_false({ ..d, alpha_a: 1.0e306, }.usable())
  assert_false({ ..d, share_b: 1.0e306, }.usable())
  assert_false({ ..d, roi_sd: 1.0e-170, }.usable())
  assert_false({ ..d, ec_sd: 1.0e-170, }.usable())
  assert_false({ ..d, slope_sd: 1.0e-170, }.usable())
}

///|
test "the steps of the priors are MODEL.md's" {
  assert_eq((ALPHA_QUICK_A, ALPHA_QUICK_B), (1.0, 3.0))
  assert_eq((ALPHA_LASTING_A, ALPHA_LASTING_B), (3.0, 2.0))
  assert_eq((EC_EARLY_MU, EC_EARLY_SD), (0.4, 0.4))
  assert_eq((EC_LATE_MU, EC_LATE_SD), (2.0, 1.0))
  let d = Priors::default()
  assert_true({ ..d, ec_mu: EC_EARLY_MU, ec_sd: EC_EARLY_SD, }.usable())
  assert_true({ ..d, ec_mu: EC_LATE_MU, ec_sd: EC_LATE_SD, }.usable())
}

///|
test "Priors::usable draws the line at EC_MASS_MIN of the mass of ec, on either side and for any width" {
  let d = Priors::default()
  // The mass within [EC_LO, EC_HI] by the reference: 0.01017 and 0.00990.
  assert_true({ ..d, ec_mu: 12.32, ec_sd: 1.0, }.usable())
  assert_false({ ..d, ec_mu: 12.33, ec_sd: 1.0, }.usable())
  assert_true({ ..d, ec_mu: -2.22, ec_sd: 1.0, }.usable())
  assert_false({ ..d, ec_mu: -2.23, ec_sd: 1.0, }.usable())
  // 0.01002 and 0.00973.
  assert_true({ ..d, ec_mu: 0.05, ec_sd: 0.0215, }.usable())
  assert_false({ ..d, ec_mu: 0.05, ec_sd: 0.0214, }.usable())
  assert_true({ ..d, ec_mu: 5.0, ec_sd: 0.001, }.usable())
}

///|
test "RANGE_Z is the quantile of PRIOR_RANGE_MASS" {
  assert_eq((RANGE_Z, EC_MASS_MIN), (1.6448536269514722, 0.01))
  let quantile = @num.norm_ppf((1.0 + PRIOR_RANGE_MASS) / 2.0)
  assert_true(@num.within(quantile, RANGE_Z, 1.0e-8))
}
