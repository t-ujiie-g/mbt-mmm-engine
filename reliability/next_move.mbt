///|
/// The share of the draws below which the effective draws of a next move
/// keep its label from high (MODEL.md "Reliability labels").
pub const NEXT_MOVE_ESS_SHARE : Double = 0.4

///|
/// `NEXT_MOVE_ESS_SHARE` of a full funnel (MODEL.md "Next move of a full funnel").
pub const FUNNEL_NEXT_MOVE_ESS_SHARE : Double = 0.01

///|
/// What lowers the label of a next move (MODEL.md "Next move"): `FewEffectiveDraws`, the effective
/// draws below `NEXT_MOVE_ESS_SHARE` of the draws (`FUNNEL_NEXT_MOVE_ESS_SHARE`); `FormChanges`, data under one year that the
/// plan takes to one year, which brings in the seasonal terms.
#derive(Eq, Debug)
pub(all) enum NextMoveFlag {
  FewEffectiveDraws
  FormChanges
}

///|
/// The name of a flag of a next move: `few_effective_draws` or
/// `form_changes`.
pub fn NextMoveFlag::name(self : NextMoveFlag) -> String {
  match self {
    FewEffectiveDraws => "few_effective_draws"
    FormChanges => "form_changes"
  }
}

///|
/// The flags of a next move from its `effective_draws` out of `draws`, the
/// `n_times` periods of the data, the plan's `horizon` and the periods per
/// year, of a `full_funnel` or not. Effective draws that are not a number count as few.
pub fn next_move_flags(
  effective_draws : Double,
  draws : Int32,
  n_times : Int32,
  horizon : Int32,
  periods_per_year : Double,
  full_funnel~ : Bool = false,
) -> Array[NextMoveFlag] {
  let least = if full_funnel {
    FUNNEL_NEXT_MOVE_ESS_SHARE
  } else {
    NEXT_MOVE_ESS_SHARE
  }
  let flags = []
  if !(effective_draws >= least * draws.to_double()) {
    flags.push(FewEffectiveDraws)
  }
  let whole = periods_in_year(periods_per_year)
  if n_times < whole && whole <= n_times + horizon {
    flags.push(FormChanges)
  }
  flags
}

///|
/// The label of a next move: the channel's own label, at most medium with
/// `FewEffectiveDraws`, low with `FormChanges`.
pub fn next_move_label(channel : Level, flags : Array[NextMoveFlag]) -> Level {
  if flags.contains(FormChanges) {
    Low
  } else if flags.contains(FewEffectiveDraws) {
    lowest([channel, Medium])
  } else {
    channel
  }
}
