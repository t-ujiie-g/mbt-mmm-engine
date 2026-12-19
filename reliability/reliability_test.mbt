///|
test "run_flags: none, a few and many divergent transitions" {
  assert_eq(@reliability.run_flags(0, 1000), [])
  assert_eq(@reliability.run_flags(-1, 1000), [])
  assert_eq(@reliability.run_flags(1, 1000), [DivergentTransitions])
  assert_eq(@reliability.run_flags(9, 1000), [DivergentTransitions])
  assert_eq(@reliability.run_flags(10, 1000), [
    DivergentTransitions,
    ManyDivergentTransitions,
  ])
}

///|
test "baseline_flags: a negative median baseline share, and nothing else" {
  assert_eq(@reliability.baseline_flags(-0.01), [NegativeBaseline])
  assert_eq(@reliability.baseline_flags(0.0), [])
  assert_eq(@reliability.baseline_flags(0.7), [])
  assert_eq(@reliability.baseline_flags(@double.not_a_number), [])
}

///|
test "label: what makes a channel low, medium or high" {
  let label = @reliability.label
  assert_eq(label(High, []), High)
  assert_eq(label(Medium, []), High)
  assert_eq(label(Low, []), Low)
  assert_eq(label(High, [Collinear]), Medium)
  assert_eq(label(Medium, [ModerateInterval, LowVariation]), Medium)
  assert_eq(label(High, [NoSearchVolume]), Medium)
  assert_eq(label(High, [DemandHarvesting]), Medium)
  assert_eq(label(High, [DivergentTransitions]), Medium)
  assert_eq(label(High, [FewActivePeriods]), Medium)
  let lowering : Array[@reliability.Flag] = [
    PriorDominated,
    WideInterval,
    NotConverged,
    ReportedOutcome,
    ManyDivergentTransitions,
    SeasonalOverlap,
    SeasonUnchecked,
    SmallEffect,
    ReportedKpi,
    NegativeBaseline,
  ]
  for flag in lowering {
    assert_eq(label(High, [flag]), Low)
    assert_eq(label(Medium, [Collinear, flag]), Low)
  }
}

///|
test "every flag and level has the name MODEL.md gives it" {
  let flags : Array[@reliability.Flag] = [
    FewActivePeriods,
    LowVariation,
    Collinear,
    ReportedOutcome,
    NoSearchVolume,
    PriorDominated,
    WideInterval,
    ModerateInterval,
    NotConverged,
    DivergentTransitions,
    ManyDivergentTransitions,
    SeasonalOverlap,
    SeasonUnchecked,
    SmallEffect,
    DemandHarvesting,
    ReportedKpi,
    NegativeBaseline,
  ]
  assert_eq(flags.map(flag => flag.name()), [
    "few_active_periods", "low_variation", "collinear", "reported_outcome", "no_search_volume",
    "prior_dominated", "wide_interval", "moderate_interval", "not_converged", "divergent_transitions",
    "many_divergent_transitions", "seasonal_overlap", "season_unchecked", "small_effect",
    "demand_harvesting", "reported_kpi", "negative_baseline",
  ])
  let levels : Array[@reliability.Level] = [High, Medium, Low]
  assert_eq(levels.map(level => level.name()), ["high", "medium", "low"])
}

///|
test "data_flags: the data level follows the points per effect" {
  let series = (t : Int32) => {
    [FixedArray::makei(t, s => (s % 3 + 1).to_double())]
  }
  // T / (C + K): 4 / 1 is low, 5 / 1 medium, 15 / 1 high.
  assert_eq(inputs(series(4), 0).data_level, Low)
  assert_eq(inputs(series(5), 0).data_level, Medium)
  assert_eq(inputs(series(14), 0).data_level, Medium)
  assert_eq(inputs(series(15), 0).data_level, High)
  assert_eq(inputs(series(30), 1).points_per_effect, 15.0)
}

///|
test "data_flags: active periods, variation and the most correlated partner" {
  let t = 20
  let x = FixedArray::makei(t, s => {
    if s < 7 {
      (s + 1).to_double()
    } else {
      0.0
    }
  })
  let steady = FixedArray::makei(t, s => 10.0 + (s % 2).to_double())
  let twin = FixedArray::makei(t, s => 2.0 * x[s] + 1.0)
  let got = inputs([x, steady, twin], 2)
  assert_eq(got.channels[0].active_periods, 7)
  assert_eq(got.channels[0].flags, [FewActivePeriods, Collinear])
  assert_eq(got.channels[0].max_correlation_with, 2)
  assert_true(@num.within(got.channels[0].max_correlation, 1.0, 1.0e-12))
  assert_eq(got.channels[1].flags, [LowVariation])
  assert_eq(got.channels[2].flags, [Collinear])
  assert_eq(got.channels[2].max_correlation_with, 0)
}

///|
test "data_flags: a constant variable raises no flag from NaN and has no partner" {
  let constant = FixedArray::make(12, 0.0)
  let moving = FixedArray::makei(12, s => (s + 1).to_double())
  let got = inputs([constant, moving], 0)
  let zero = got.channels[0]
  assert_true(zero.variation.is_nan())
  assert_eq(zero.max_correlation_with, -1)
  assert_eq(zero.max_correlation, 0.0)
  assert_eq(zero.flags, [FewActivePeriods])
  assert_eq(got.channels[1].max_correlation_with, -1)
}

///|
test "the thresholds of the labels are MODEL.md's" {
  assert_eq(@reliability.RATIO_LOW, 5.0)
  assert_eq(@reliability.RATIO_HIGH, 15.0)
  assert_eq(@reliability.MIN_ACTIVE_PERIODS, 8)
  assert_eq(@reliability.MIN_VARIATION, 0.2)
  assert_eq(@reliability.MAX_CORRELATION, 0.8)
  assert_eq(@reliability.MIN_CONTRACTION, 0.2)
  assert_eq(@reliability.INTERVAL_MEDIUM, 3.0)
  assert_eq(@reliability.INTERVAL_LOW, 6.0)
  assert_eq(@reliability.MAX_RHAT, 1.01)
  assert_eq(@reliability.MIN_ESS, 400.0)
  assert_eq(@reliability.MAX_DIVERGENT_SHARE, 0.01)
  assert_eq(@reliability.SEASON_OVERLAP, 0.4)
  assert_eq(@reliability.MIN_EFFECT_SHARE, 0.02)
}

///|
test "data_flags: exactly 8 active periods and a variation of exactly 0.2 raise no flag" {
  // Mean 5, standard deviation 1.
  let x = FixedArray::makei(8, s => if s % 2 == 0 { 4.0 } else { 6.0 })
  let got = inputs([x], 0).channels[0]
  assert_eq(got.active_periods, 8)
  assert_eq(got.variation, 0.2)
  assert_eq(got.flags, [])
}

///|
test "data_flags: a correlation of exactly 0.8 is not collinear" {
  let got = inputs([[1.0, -1.0, 0.0, 0.0], [28.0, -28.0, 21.0, -21.0]], 0)
  assert_eq(got.channels[0].max_correlation, 0.8)
  assert_eq(got.channels[0].max_correlation_with, 1)
  assert_eq(got.channels[0].flags, [FewActivePeriods])
}

///|
test "data_flags clips a correlation rounded past 1 or -1" {
  // Unclipped these are 1.0000000000000002 and -1.0000000000000002.
  let rising = inputs(
    [[3.0, 9.0, 4.0, 1.0], [3.4000000000000004, 10.0, 4.5, 1.2000000000000002]],
    0,
  )
  assert_eq(rising.channels[0].max_correlation, 1.0)
  let x : FixedArray[Double] = [9.0, 3.0, 5.0, 5.0, 8.0]
  let falling = inputs([x, FixedArray::makei(5, s => -0.3 * x[s] + 0.1)], 0)
  assert_eq(falling.channels[0].max_correlation, 1.0)
}

///|
test "data_flags: the first of equally correlated channels is the partner, and an uncorrelated one none" {
  let x : FixedArray[Double] = [1.0, 2.0, 1.0, 2.0]
  let twin = FixedArray::makei(4, s => 2.0 * x[s] + 1.0)
  let tied = inputs([x, twin, twin.copy()], 0)
  assert_eq(tied.channels[0].max_correlation_with, 1)
  // Centred, [1, 1, 2, 2] is orthogonal to x: their correlation is 0.
  let apart = inputs([x, [1.0, 1.0, 2.0, 2.0]], 0)
  assert_eq(apart.channels[0].max_correlation, 0.0)
  assert_eq(apart.channels[0].max_correlation_with, -1)
}

///|
test "data_flags of no channel is the low data level with nothing per effect" {
  let got = inputs([], 2)
  assert_eq(got.points_per_effect, 0.0)
  assert_eq(got.data_level, Low)
  assert_eq(got.channels.length(), 0)
}

///|
test "lowers_to_low is true of the flags that make a label low" {
  let flags : Array[@reliability.Flag] = [
    FewActivePeriods,
    LowVariation,
    Collinear,
    ReportedOutcome,
    NoSearchVolume,
    PriorDominated,
    WideInterval,
    ModerateInterval,
    NotConverged,
    DivergentTransitions,
    ManyDivergentTransitions,
    SeasonalOverlap,
    SeasonUnchecked,
    SmallEffect,
    DemandHarvesting,
    ReportedKpi,
    NegativeBaseline,
  ]
  let lowering = flags.filter(flag => flag.lowers_to_low())
  assert_eq(lowering, [
    ReportedOutcome,
    PriorDominated,
    WideInterval,
    NotConverged,
    ManyDivergentTransitions,
    SeasonalOverlap,
    SeasonUnchecked,
    SmallEffect,
    ReportedKpi,
    NegativeBaseline,
  ])
}

///|
/// The model of weekly_mixed: search, display, video (reach and frequency)
/// and posts (a share).
fn mixed_model() -> @model.ModelData raise {
  @testdata.Dataset::parse(@testdata.weekly_mixed_fixture).fixture_model()
}

///|
test "effect_prior_variance: roi_sd squared, or the variance of a Beta share's logit" {
  let data = mixed_model()
  let got = @reliability.effect_prior_variance(data)
  for i in 0..<data.n_channels() {
    if data.is_share[i] {
      assert_true(
        @num.within(
          got[i],
          @num.trigamma(@model.SHARE_A) + @num.trigamma(@model.SHARE_B),
          1.0e-15,
        ),
      )
    } else {
      assert_eq(got[i], data.roi_sd[i] * data.roi_sd[i])
    }
  }
}

///|
test "posterior_flags: chains that never moved are not converged" {
  let data = mixed_model()
  let stuck = Array::makei(4, _ => FixedArray::make(100, 0.3))
  let got = @reliability.posterior_flags(stuck, data, 0)
  assert_true(got.rhat.is_nan())
  assert_eq(got.contraction, 1.0)
  assert_eq(got.interval_ratio, 1.0)
  assert_eq(got.flags, [NotConverged])
}

///|
test "posterior_flags: a share's interval is measured on the share, a ROI's on the ROI" {
  let data = mixed_model()
  let share = 3
  assert_true(data.is_share[share])
  // Two chains alternating between -3 and -2, so that the 5% and 95%
  // quantiles are those two values.
  let chains = Array::makei(4, c => {
    FixedArray::makei(200, d => if (c + d) % 2 == 0 { -3.0 } else { -2.0 })
  })
  let on_share = @reliability.posterior_flags(chains, data, share)
  let sigmoid = (v : Double) => 1.0 / (1.0 + @num.exp(-v))
  assert_true(
    @num.within(on_share.interval_ratio, sigmoid(-2.0) / sigmoid(-3.0), 1.0e-15),
  )
  let on_roi = @reliability.posterior_flags(chains, data, 0)
  assert_true(@num.within(on_roi.interval_ratio, @num.exp(1.0), 1.0e-15))
  assert_eq(on_share.flags, [])
  assert_true(@num.within(on_roi.contraction, 1.0 - 0.25 / 0.81, 1.0e-12))
}

///|
/// `data_flags` with a constant KPI over a year of one period: no calendar
/// share, and the series are long enough to be checked.
fn inputs(
  variable : Array[FixedArray[Double]],
  n_base : Int32,
) -> @reliability.DataFlags {
  let t = if variable.length() > 0 { variable[0].length() } else { 0 }
  @reliability.data_flags(variable, n_base, FixedArray::make(t, 1.0), 1.0)
}

///|
test "calendar_share: 1 for a year repeated exactly, 0 with one bin, NaN when it cannot be read" {
  let year = FixedArray::makei(12, m => (m * m % 7).to_double())
  let three = FixedArray::makei(36, t => year[t % 12])
  assert_true(
    @num.within(@reliability.calendar_share(three, 12.9), 1.0, 1.0e-12),
  )
  let x : FixedArray[Double] = [3.0, 1.0, 4.0, 1.0, 5.0]
  assert_true(@num.within(@reliability.calendar_share(x, 1.5), 0.0, 1.0e-15))
  assert_true(
    @reliability.calendar_share(FixedArray::makei(23, t => t.to_double()), 12.0).is_nan(),
  )
  assert_true(
    @reliability.calendar_share(FixedArray::make(24, 2.0), 12.0).is_nan(),
  )
  assert_true(@reliability.calendar_share(x, 0.5).is_nan())
  // Exactly two years is enough.
  assert_true(
    @num.within(
      @reliability.calendar_share([1.0, 2.0, 3.0, 1.5, 2.5, 2.0], 3.0),
      0.5,
      1.0e-15,
    ),
  )
}

///|
test "calendar_share: by its definition on two years and a half of months" {
  let x = FixedArray::makei(30, t => {
    ((t * 7 + 3) % 11).to_double() + (t % 12).to_double()
  })
  let p = 12
  let profile = FixedArray::makei(p, b => {
    let members = (0).until(30).filter(t => t % p == b).map(t => x[t]).collect()
    members.fold(init=0.0, (a, v) => a + v) / members.length().to_double()
  })
  let m = @num.sum(x) / 30.0
  let mut ssr = 0.0
  let mut sst = 0.0
  for t in 0..<30 {
    ssr += (x[t] - profile[t % p]) * (x[t] - profile[t % p])
    sst += (x[t] - m) * (x[t] - m)
  }
  let want = 1.0 - ssr / 18.0 / (sst / 29.0)
  assert_true(@num.within(@reliability.calendar_share(x, 12.0), want, 1.0e-12))
}

///|
test "data_flags: seasonal_overlap needs both series, season_unchecked every channel under two years" {
  let peaks = FixedArray::makei(36, t => if t % 12 < 2 { 1.0 } else { 0.0 })
  let seasonal = FixedArray::makei(36, t => {
    1.0 + 3.0 * peaks[t] + 0.01 * (t % 5).to_double()
  })
  let flat = FixedArray::makei(36, t => 1.0 + (t * 7 % 5).to_double())
  let kpi = FixedArray::makei(36, t => {
    10.0 + 5.0 * peaks[t] + 0.1 * (t % 3).to_double()
  })
  let with_season = @reliability.data_flags([seasonal, flat], 0, kpi, 12.0)
  assert_true(with_season.kpi_calendar_share >= @reliability.SEASON_OVERLAP)
  assert_true(
    with_season.channels[0].calendar_share >= @reliability.SEASON_OVERLAP,
  )
  assert_eq(with_season.channels[0].flags, [SeasonalOverlap])
  assert_eq(with_season.channels[1].flags, [])
  let quiet = @reliability.data_flags([seasonal, flat], 0, flat, 12.0)
  assert_true(quiet.kpi_calendar_share < @reliability.SEASON_OVERLAP)
  assert_eq(quiet.channels[0].flags, [])
  let short = @reliability.data_flags(
    [
      FixedArray::makei(23, t => seasonal[t]),
      FixedArray::makei(23, t => flat[t]),
    ],
    0,
    FixedArray::makei(23, t => kpi[t]),
    12.0,
  )
  assert_true(short.kpi_calendar_share.is_nan())
  assert_eq(short.channels.map(ch => ch.flags), [
    [SeasonUnchecked],
    [SeasonUnchecked],
  ])
}

///|
test "effect_flags: small_effect below a median share of 0.02, none from NaN" {
  assert_eq(@reliability.effect_flags(0.0199), [SmallEffect])
  assert_eq(@reliability.effect_flags(0.02), [])
  assert_eq(@reliability.effect_flags(0.5), [])
  assert_eq(@reliability.effect_flags(@double.not_a_number), [])
  assert_eq(@reliability.label(High, @reliability.effect_flags(0.01)), Low)
}

///|
test "data_flags: exactly two years is checked, and a calendar share of exactly 0.4 overlaps" {
  // 1 - (SSR / 3) / (SST / 5) is exactly 0.4 for this series with 3 periods a year.
  let x : FixedArray[Double] = [3.0, 5.0, 4.0, 1.0, 7.0, 0.0]
  assert_eq(@reliability.calendar_share(x, 3.0), @reliability.SEASON_OVERLAP)
  let flags = @reliability.data_flags([x], 0, x, 3.0)
  assert_true(flags.channels[0].flags.contains(SeasonalOverlap))
  assert_true(!flags.channels[0].flags.contains(SeasonUnchecked))
  let five = FixedArray::makei(5, t => x[t])
  let short = @reliability.data_flags([five], 0, five, 3.0)
  assert_true(short.channels[0].flags.contains(SeasonUnchecked))
}
