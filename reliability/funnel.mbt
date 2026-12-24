// The labels of a full funnel (MODEL.md "Reliability labels of a full funnel"). The part through a
// mediator has the `lowest` of the channel's label in the mediator's model and the mediator's.

///|
/// The flag every channel of the outcome model takes from the mediators: `KpiLikeMediator` when
/// the correlation of one with the KPI is at least `KPI_LIKE_CORRELATION`.
pub fn mediator_flags(
  kpi : FixedArray[Double],
  mediators : Array[FixedArray[Double]],
) -> Array[Flag] {
  if kpi_like_controls(kpi, mediators).is_empty() {
    []
  } else {
    [KpiLikeMediator]
  }
}

///|
/// The flag of a mediator from the median over the draws of what it brings by itself:
/// `NegativeOwn` below 0. A median that is not a number raises no flag.
pub fn own_flags(own_median : Double) -> Array[Flag] {
  if own_median < 0.0 {
    [NegativeOwn]
  } else {
    []
  }
}

///|
/// The flags of a channel's total effect: those of its `direct` part but what they say of that part
/// alone, those of the total's own interval and median share, and what the runs of the `paths` (per
/// mediator the channel's flags in its model and the mediator's) say of the draws.
pub fn total_flags(
  direct : Array[Flag],
  paths : Array[Array[Flag]],
  interval_ratio : Double,
  share_median : Double,
) -> Array[Flag] {
  let flags = direct.filter(flag => {
    !(flag is (PriorDominated | WideInterval | ModerateInterval | SmallEffect))
  })
  let of_a_run : Array[Flag] = [
    NotConverged,
    DivergentTransitions,
    ManyDivergentTransitions,
  ]
  let of_runs = of_a_run.filter(flag => {
    !flags.contains(flag) && paths.iter().any(path => path.contains(flag))
  })
  [
    ..flags,
    ..interval_flags(interval_ratio),
    ..effect_flags(share_median),
    ..of_runs,
  ]
}
