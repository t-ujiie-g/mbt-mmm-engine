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
  let lowering = every_flag().filter(flag => label(High, [flag]) == Low)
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
    KpiLikeControl,
    KpiLikeMediator,
    NegativeOwn,
    DailyCarryover,
  ])
  for flag in lowering {
    assert_eq(label(Medium, [Collinear, flag]), Low)
  }
}

///|
/// Every flag, in the order of its declaration.
fn every_flag() -> Array[@reliability.Flag] {
  [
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
    TradesOff,
    KpiLikeControl,
    NoGeoVariation,
    KpiLikeMediator,
    NegativeOwn,
    DailyCarryover,
  ]
}

///|
test "every flag and level has the name MODEL.md gives it" {
  let flags = every_flag()
  assert_eq(flags.map(flag => flag.name()), [
    "few_active_periods", "low_variation", "collinear", "reported_outcome", "no_search_volume",
    "prior_dominated", "wide_interval", "moderate_interval", "not_converged", "divergent_transitions",
    "many_divergent_transitions", "seasonal_overlap", "season_unchecked", "small_effect",
    "demand_harvesting", "reported_kpi", "negative_baseline", "trades_off", "kpi_like_control",
    "no_geo_variation", "kpi_like_mediator", "negative_own", "daily_carryover",
  ])
  let levels : Array[@reliability.Level] = [High, Medium, Low]
  assert_eq(levels.map(level => level.name()), ["high", "medium", "low"])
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
  assert_eq(@reliability.KPI_SEASON_SHARE, 0.4)
  assert_eq(@reliability.CHANNEL_SEASON_SHARE, 0.6)
  assert_eq(@reliability.SEASON_CORRELATION, 0.4)
  assert_eq(@reliability.MIN_EFFECT_SHARE, 0.02)
  assert_eq(@reliability.MIN_LOCAL_SHARE, 0.05)
  assert_eq(@reliability.LOCAL_VARIATION_SHARE, 0.5)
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
test "daily_flags: periods finer than weeks make every label low" {
  for months_or_weeks in [12.0, 365.25 / 7.0, @reliability.MAX_WEEKS_IN_YEAR] {
    assert_eq(@reliability.daily_flags(months_or_weeks), [])
  }
  for days in [260.0, 365.25] {
    assert_eq(@reliability.daily_flags(days), [DailyCarryover])
  }
}
