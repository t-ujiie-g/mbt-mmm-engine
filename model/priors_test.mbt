///|
test "the prior constants are MODEL.md's" {
  assert_eq(@model.PRIOR_RANGE_MASS, 0.9)
  assert_eq(@model.RANGE_Z, 1.6448536269514722)
  assert_true(@num.within(@num.norm_ppf(0.95), @model.RANGE_Z, 1.0e-8))
  assert_eq(@model.EC_MASS_MIN, 0.01)
  assert_eq((@model.ROI_MU, @model.ROI_SD), (0.2, 0.9))
  assert_eq((@model.SHARE_A, @model.SHARE_B), (1.0, 99.0))
  assert_eq((@model.ALPHA_A, @model.ALPHA_B), (1.0, 1.0))
  assert_eq((@model.EC_MU, @model.EC_SD), (0.8, 0.8))
  assert_eq(
    (@model.RF_EC_MU, @model.RF_EC_SD, @model.RF_EC_SHIFT),
    (0.7, 0.4, 0.1),
  )
  assert_eq((@model.RF_SLOPE_MU, @model.RF_SLOPE_SD), (0.7, 0.4))
  assert_eq((@model.PAID_SHARE_MEAN, @model.PAID_SHARE_SD), (0.4, 0.2))
}

///|
test "Priors::default has the constants, with the ec of its variable" {
  let media = @model.Priors::default()
  assert_eq((media.roi_mu, media.roi_sd), (@model.ROI_MU, @model.ROI_SD))
  assert_eq((media.share_a, media.share_b), (@model.SHARE_A, @model.SHARE_B))
  assert_eq((media.alpha_a, media.alpha_b), (@model.ALPHA_A, @model.ALPHA_B))
  assert_eq((media.ec_mu, media.ec_sd), (@model.EC_MU, @model.EC_SD))
  assert_eq(
    (media.slope_mu, media.slope_sd),
    (@model.RF_SLOPE_MU, @model.RF_SLOPE_SD),
  )
  let rf = @model.Priors::default(variable=ReachFrequency)
  assert_eq((rf.ec_mu, rf.ec_sd), (@model.RF_EC_MU, @model.RF_EC_SD))
  assert_eq((rf.roi_mu, rf.share_b), (media.roi_mu, media.share_b))
  let same = @model.Priors::default(variable=Media)
  assert_eq((same.ec_mu, same.ec_sd), (media.ec_mu, media.ec_sd))
}

///|
test "Channel::new is spend with an ROI unless told otherwise" {
  let plain = @model.Channel::new()
  assert_true(plain.variable is Media)
  assert_true(plain.effect is Roi)
  assert_eq(plain.priors.ec_mu, @model.EC_MU)
  let rf = @model.Channel::new(variable=ReachFrequency, effect=Share)
  assert_true(rf.variable is ReachFrequency)
  assert_true(rf.effect is Share)
  assert_eq(rf.priors.ec_mu, @model.RF_EC_MU)
  let own = @model.Channel::new(variable=ReachFrequency, priors={
    ..@model.Priors::default(),
    roi_mu: -1.0,
  })
  assert_eq(own.priors.roi_mu, -1.0)
  assert_eq(own.priors.ec_mu, @model.EC_MU)
}

///|
test "paid_total_prior puts the channels with spend at its share of the KPI" {
  let spend_total : FixedArray[Double] = [3000.0, 1000.0, 500.0]
  guard @model.paid_total_prior(20000.0, spend_total) is Some((mu, sigma)) else {
    fail("positive totals give a prior")
  }
  let mean = @num.exp(mu + 0.5 * sigma * sigma)
  let variance = (@num.exp(sigma * sigma) - 1.0) *
    @num.exp(2.0 * mu + sigma * sigma)
  assert_true(
    @num.within(mean * 4500.0 / 20000.0, @model.PAID_SHARE_MEAN, 1.0e-14),
  )
  let share_sd = (variance * @num.dot(spend_total, spend_total)).sqrt() /
    20000.0
  assert_true(@num.within(share_sd, @model.PAID_SHARE_SD, 1.0e-13))
}

///|
test "paid_total_prior gives the ROI prior weekly_count was made with, within 1e-12" {
  let (dataset, expected, _) = channel_cases()[1]
  let spend_total = FixedArray::makei(dataset.spend.length(), i => {
    @num.sum(dataset.spend[i])
  })
  guard @model.paid_total_prior(@num.sum(dataset.kpi), spend_total)
    is Some((mu, sigma)) else {
    fail("positive totals give a prior")
  }
  for channel in expected.channels {
    assert_true(@num.within(mu, channel.priors.roi_mu, 1.0e-12))
    assert_true(@num.within(sigma, channel.priors.roi_sd, 1.0e-12))
  }
}

///|
test "roi_prior_from_range puts the range at the middle 90% of the LogNormal" {
  guard @model.roi_prior_from_range(0.5, 3.0) is Some((mu, sd)) else {
    fail("a range of 0.5 to 3 is usable")
  }
  assert_true(@num.within(mu, 0.20273255405408225, 1.0e-14))
  assert_true(@num.within(sd, 0.5446562052299007, 1.0e-14))
  let z = @model.RANGE_Z
  assert_true(@num.within(@num.exp(mu - z * sd), 0.5, 1.0e-14))
  assert_true(@num.within(@num.exp(mu + z * sd), 3.0, 1.0e-14))
  assert_true(
    @num.within(@model.roi_prior_above(mu, sd, value=0.5), 0.95, 1.0e-12),
  )
  assert_true(
    @num.within(@model.roi_prior_above(mu, sd, value=3.0), 0.05, 1.0e-12),
  )
}

///|
test "roi_prior_from_range refuses what is not 0 < low < high" {
  let refused : Array[(Double, Double)] = [
    (0.0, 1.0),
    (2.0, 2.0),
    (3.0, 1.0),
    (-1.0, 1.0),
    (1.0, @double.infinity),
    (@double.not_a_number, 1.0),
    (1.0e10, 1.0000000000000002e10),
  ]
  for range in refused {
    assert_true(@model.roi_prior_from_range(range.0, range.1) is None)
  }
}

///|
test "roi_prior_range inverts roi_prior_from_range" {
  guard @model.roi_prior_from_range(0.5, 3.0) is Some((mu, sd)) else {
    fail("a range of 0.5 to 3 is usable")
  }
  let (low, high) = @model.roi_prior_range(mu, sd)
  assert_true(@num.within(low, 0.5, 1.0e-14))
  assert_true(@num.within(high, 3.0, 1.0e-14))
  let (low, high) = @model.roi_prior_range(@model.ROI_MU, @model.ROI_SD)
  assert_true(@num.within(low, 0.28, 0.01))
  assert_true(@num.within(high, 5.4, 0.1))
}

///|
test "roi_prior_range is NaN for a width that is not positive and finite" {
  let refused : Array[(Double, Double)] = [
    (0.0, 0.0),
    (0.0, -1.0),
    (@double.not_a_number, 1.0),
    (0.0, @double.infinity),
  ]
  for prior in refused {
    let (low, high) = @model.roi_prior_range(prior.0, prior.1)
    assert_true(low.is_nan() && high.is_nan())
  }
}

///|
test "roi_prior_from_estimate has the estimate as mean and its error as standard deviation" {
  guard @model.roi_prior_from_estimate(1.8, 0.6) is Some((mu, sd)) else {
    fail("an estimate of 1.8 with error 0.6 is usable")
  }
  let mean = @num.exp(mu + 0.5 * sd * sd)
  let variance = (@num.exp(sd * sd) - 1.0) * @num.exp(2.0 * mu + sd * sd)
  assert_true(@num.within(mu, 0.5351064070732059, 1.0e-14))
  assert_true(@num.within(sd, 0.3245928459745013, 1.0e-14))
  assert_true(@num.within(mean, 1.8, 1.0e-14))
  assert_true(@num.within(variance.sqrt(), 0.6, 1.0e-14))
  let refused : Array[(Double, Double)] = [
    (0.0, 1.0),
    (-1.0, 1.0),
    (1.0, 0.0),
    (1.0, -1.0),
    (@double.infinity, 1.0),
    (1.0, @double.not_a_number),
    (1.0, 1.0e-200),
    (1.0e-200, 1.0e200),
  ]
  for pair in refused {
    assert_true(@model.roi_prior_from_estimate(pair.0, pair.1) is None)
  }
}

///|
test "roi_prior_above says how much of the default prior lies above an ROI of 1" {
  let above = @model.roi_prior_above(@model.ROI_MU, @model.ROI_SD)
  assert_true(@num.within(above, 0.5879295521290574, 1.0e-13))
  assert_true(@model.roi_prior_above(0.0, 0.0).is_nan())
  assert_true(@model.roi_prior_above(1.0, 0.0).is_nan())
  assert_true(@model.roi_prior_above(0.0, -1.0).is_nan())
  assert_true(@model.roi_prior_above(0.0, 1.0, value=0.0).is_nan())
  assert_true(@model.roi_prior_above(0.0, 1.0, value=-2.0).is_nan())
}

///|
test "Priors::usable wants finite parameters, positive widths and an ec within its range" {
  let d = @model.Priors::default()
  assert_true(d.usable())
  assert_true(
    @model.Priors::default(variable=ReachFrequency).usable(
      variable=ReachFrequency,
    ),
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
  assert_eq((@model.ALPHA_QUICK_A, @model.ALPHA_QUICK_B), (1.0, 3.0))
  assert_eq((@model.ALPHA_LASTING_A, @model.ALPHA_LASTING_B), (3.0, 2.0))
  assert_eq((@model.EC_EARLY_MU, @model.EC_EARLY_SD), (0.4, 0.4))
  assert_eq((@model.EC_LATE_MU, @model.EC_LATE_SD), (2.0, 1.0))
  let d = @model.Priors::default()
  assert_true(
    { ..d, ec_mu: @model.EC_EARLY_MU, ec_sd: @model.EC_EARLY_SD, }.usable(),
  )
  assert_true(
    { ..d, ec_mu: @model.EC_LATE_MU, ec_sd: @model.EC_LATE_SD, }.usable(),
  )
}

///|
test "weeks_to_half is where the weights of adstock reach a half" {
  let cases : Array[(Double, Double)] = [
    (0.05, 0.23137821315910723),
    (0.5, 0.997184984392946),
    (0.9, 3.4709484715924552),
    (0.999, 4.489869968345543),
  ]
  for case in cases {
    assert_true(@num.within(@model.weeks_to_half(case.0, 8), case.1, 1.0e-12))
  }
  for outside in [0.0, 1.0, -0.5, 1.5, @double.not_a_number] {
    assert_true(@model.weeks_to_half(outside, 8).is_nan())
  }
  let series : FixedArray[Double] = [
    1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
  ]
  let out = FixedArray::make(9, 0.0)
  @transform.adstock(series, 0.5, 8, out)
  let h = @model.weeks_to_half(0.5, 8)
  assert_true(h < 1.0)
  assert_true(
    @num.within((1.0 - @num.pow(0.5, h)) / 0.5 * out[0], 0.5, 1.0e-12),
  )
}

///|
test "weeks_to_half follows max_lag" {
  let cases : Array[(Double, Int32, Double)] = [
    (0.5, 0, 0.4150374992788438),
    (0.5, 1, 0.6780719051126377),
    (0.9, 3, 1.7908202021277948),
    (0.3, 12, 0.5757165100716106),
  ]
  for case in cases {
    let (alpha, max_lag, want) = case
    assert_true(
      @num.within(@model.weeks_to_half(alpha, max_lag), want, 1.0e-13),
    )
  }
}

///|
test "Priors::usable draws the line at EC_MASS_MIN of the mass of ec, on either side and for any width" {
  let d = @model.Priors::default()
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
test "the ROI priors asked on a screen agree with the reference's" {
  guard @model.roi_prior_from_range(0.2, 8.0) is Some((mu, sd)) else {
    fail("a range of 0.2 to 8 is usable")
  }
  assert_true(@num.within(mu, 0.23500181462286773, 1.0e-14))
  // The reference divides by the exact quantile; `@num.norm_ppf(0.95)` is
  // 1.1e-9 below it.
  assert_true(@num.within(sd, 1.1213397331137624, 1.0e-14))
  guard @model.roi_prior_from_estimate(0.4, 1.1) is Some((mu, sd)) else {
    fail("an estimate of 0.4 with error 1.1 is usable")
  }
  assert_true(@num.within(mu, -1.9899868336683268, 1.0e-14))
  assert_true(@num.within(sd, 1.4653983088526967, 1.0e-14))
  let above : Array[(Double, Double, Double, Double)] = [
    (0.2, 0.9, 1.0, 0.5879295521290574),
    (0.2, 0.9, 2.5, 0.21305130302282116),
    (-0.7, 0.35, 0.4, 0.7317036029126424),
  ]
  for case in above {
    let (mu, sd, value, want) = case
    assert_true(
      @num.within(@model.roi_prior_above(mu, sd, value~), want, 1.0e-13),
    )
  }
}
