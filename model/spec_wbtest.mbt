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

///|
/// The spec of a model of three periods whose channels are `channels`, each
/// with the same spend.
fn small_spec(
  channels : Array[Channel],
  group~ : FixedArray[Int32] = [],
  group_rho~ : Double = GROUP_RHO,
) -> ModelSpec raise {
  let spend : Array[FixedArray[Double]] = channels.map(_ => [1.0, 2.0, 4.0])
  let frequency : Array[FixedArray[Double]] = channels.map(channel => {
    if channel.variable is ReachFrequency {
      [1.0, 2.0, 3.0]
    } else {
      []
    }
  })
  let base : Array[FixedArray[Double]] = [[1.0, 1.0, 1.0]]
  build_channel_model_data(
    [1.0, 3.0, 2.0],
    spend,
    base,
    2,
    channels,
    media=spend,
    frequency~,
    group~,
    group_rho~,
  ).spec
}

///|
test "each channel has its place in the coordinates it has, and the constants of its priors" {
  let rf = Channel::new(variable=ReachFrequency)
  let late = Channel::new(priors={
    ..Priors::default(),
    ec_mu: 9.0,
    ec_sd: 2.0,
  })
  let spec = small_spec([
    rf,
    Channel::new(variable=Linear, effect=Share),
    late,
    rf,
    Channel::new(),
  ])
  assert_eq(spec.rf_channels, [0, 3])
  assert_eq(spec.slope_index, [0, -1, -1, 1, -1])
  assert_eq((spec.ec_index, spec.n_ec), ([0, -1, 1, 2, 3], 4))
  assert_eq(spec.share_log_beta[1], @num.log_beta(SHARE_A, MEDIATOR_SHARE_B))
  assert_eq(spec.log_slope_sd[0], @num.log(RF_SLOPE_SD))
  assert_true(@num.within(spec.ec_log_norm[2], -0.36895262463195483, 1.0e-13))
  assert_eq((spec.ec_log_norm[4], spec.alpha_log_beta[4]), (EC_LOG_NORM, 0.0))
  assert_eq(
    (spec.log_roi_sd[4], spec.log_ec_sd[4]),
    (@num.log(ROI_SD), @num.log(EC_SD)),
  )
}

///|
test "a group pools only its channels with an ROI, and nothing at rho 0" {
  let roi = Channel::new()
  let channels = [roi, roi, roi, Channel::new(effect=Share)]
  let pools = (group_rho : Double, group : FixedArray[Int32]) => {
    small_spec(channels, group~, group_rho~).pools
  }
  assert_eq(pools(0.0, [0, 0, 0, 0]).length(), 0)
  assert_eq(pools(0.5, [0, 0, 0, 0]), [[0, 1, 2]])
  assert_eq(pools(0.5, [1, -1, 1, 1]), [[0, 2]])
  assert_eq(pools(0.5, [0, 1, 2, 2]).length(), 0)
  // However large the numbers: only those used are visited.
  assert_eq(pools(0.5, [2147483646, -1, 2147483646, 2147483646]), [[0, 2]])
  assert_eq(small_spec(channels, group_rho=0.0).pool_of, [-1, -1, -1, -1])
  let grouped = small_spec(channels, group=[1, -1, 1, 1])
  assert_eq(grouped.pool_of, [0, -1, 0, -1])
}

///|
test "is_straight: reach and frequency and a linear channel, not one of media" {
  let spec = small_spec([
    Channel::new(variable=Media, effect=Roi),
    Channel::new(variable=ReachFrequency, effect=Roi),
    Channel::new(variable=Linear, effect=Share),
  ])
  assert_eq([0, 1, 2].map(i => spec.is_straight(i)), [false, true, true])
}
