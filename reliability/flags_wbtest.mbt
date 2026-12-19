///|
test "lowers_to_low is true of the flags that make a label low" {
  let flags : Array[Flag] = [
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
