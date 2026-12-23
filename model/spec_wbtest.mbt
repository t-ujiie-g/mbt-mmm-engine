///|
test "ec_log_norm is the constant under the default prior and the truncated mass otherwise" {
  assert_eq(ec_log_norm(EC_MU, EC_SD), EC_LOG_NORM)
  let computed = @num.log(
    @num.norm_cdf((EC_HI - EC_MU) / EC_SD) -
    @num.norm_cdf((EC_LO - EC_MU) / EC_SD),
  )
  assert_true(@num.within(computed, EC_LOG_NORM, 1.0e-14))
  // Tighter around the same centre, more of the mass is within the bounds.
  assert_true(ec_log_norm(EC_MU, 0.5) > EC_LOG_NORM)
  assert_true(ec_log_norm(EC_MU, 0.5) < 0.0)
  // Centred between far bounds, nearly all of it is.
  assert_true(@num.within(ec_log_norm(5.0, 0.5), 0.0, 1.0e-12))
}

///|
test "ec_log_norm counts the mass cut at the upper bound as at the lower" {
  assert_true(@num.within(ec_log_norm(9.0, 2.0), -0.36895262463195483, 1.0e-13))
  assert_true(@num.within(ec_log_norm(11.0, 1.5), -1.3763735849738004, 1.0e-13))
  assert_true(@num.within(ec_log_norm(0.8, 0.5), -0.08420440303017257, 1.0e-13))
}
