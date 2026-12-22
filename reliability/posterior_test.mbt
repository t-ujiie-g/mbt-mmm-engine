///|
/// The model of weekly_mixed: search, display, video (reach and frequency)
/// and posts (a share).
fn mixed_model() -> @model.ModelData raise {
  @testdata.Dataset::parse(@testdata.weekly_mixed_fixture).fixture_model()
}

///|
test "posterior_flags: chains that never moved are not converged" {
  let data = mixed_model()
  let stuck = Array::makei(4, _ => FixedArray::make(100, 0.3))
  let got = @reliability.posterior_flags(stuck, data.spec, 0)
  assert_true(got.rhat.is_nan())
  assert_eq(got.contraction, 1.0)
  assert_eq(got.interval_ratio, 1.0)
  assert_eq(got.flags, [NotConverged])
}

///|
test "posterior_flags: a share's interval is measured on the share, a ROI's on the ROI" {
  let data = mixed_model()
  let share = 3
  assert_true(data.spec.is_share[share])
  // Two chains alternating between -3 and -2, so that the 5% and 95%
  // quantiles are those two values.
  let chains = Array::makei(4, c => {
    FixedArray::makei(200, d => if (c + d) % 2 == 0 { -3.0 } else { -2.0 })
  })
  let on_share = @reliability.posterior_flags(chains, data.spec, share)
  let sigmoid = (v : Double) => 1.0 / (1.0 + @num.exp(-v))
  assert_true(
    @num.within(on_share.interval_ratio, sigmoid(-2.0) / sigmoid(-3.0), 1.0e-15),
  )
  let on_roi = @reliability.posterior_flags(chains, data.spec, 0)
  assert_true(@num.within(on_roi.interval_ratio, @num.exp(1.0), 1.0e-15))
  assert_eq(on_share.flags, [])
  assert_true(@num.within(on_roi.contraction, 1.0 - 0.25 / 0.81, 1.0e-12))
}
