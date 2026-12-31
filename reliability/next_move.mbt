///|
/// The share of the draws below which the effective draws of a next move
/// keep its label from high (MODEL.md "Reliability labels").
pub const NEXT_MOVE_ESS_SHARE : Double = 0.4

///|
/// `NEXT_MOVE_ESS_SHARE` of a full funnel (MODEL.md "Next move of a full funnel").
pub const FUNNEL_NEXT_MOVE_ESS_SHARE : Double = 0.01

///|
/// What lowers the label of a next move (MODEL.md "Next move"): `FewEffectiveDraws`, too few
/// effective draws (`NEXT_MOVE_ESS_SHARE`, `FUNNEL_NEXT_MOVE_ESS_SHARE`); `FormChanges`, data under
/// one year that the plan takes to one year, which brings in the seasonal terms; `SeveralGeos`, a
/// model of geos ("Next move of a geo model").
#derive(Eq, Debug)
pub(all) enum NextMoveFlag {
  FewEffectiveDraws
  FormChanges
  SeveralGeos
}

///|
/// The name of a flag of a next move: `few_effective_draws`, `form_changes` or `several_geos`.
pub fn NextMoveFlag::name(self : NextMoveFlag) -> String {
  match self {
    FewEffectiveDraws => "few_effective_draws"
    FormChanges => "form_changes"
    SeveralGeos => "several_geos"
  }
}

///|
/// The flags of a next move from its `effective_draws` out of `draws`, the
/// `n_times` periods of the data, the plan's `horizon` and the periods per
/// year, of a `full_funnel` or not. Effective draws that are not a number count as few, but for a
/// model of `several_geos`, which has none.
pub fn next_move_flags(
  effective_draws : Double,
  draws : Int32,
  n_times : Int32,
  horizon : Int32,
  periods_per_year : Double,
  full_funnel~ : Bool = false,
  several_geos~ : Bool = false,
) -> Array[NextMoveFlag] {
  let least = if full_funnel {
    FUNNEL_NEXT_MOVE_ESS_SHARE
  } else {
    NEXT_MOVE_ESS_SHARE
  }
  let flags = []
  if !several_geos && !(effective_draws >= least * draws.to_double()) {
    flags.push(FewEffectiveDraws)
  }
  let whole = periods_in_year(periods_per_year)
  if n_times < whole && whole <= n_times + horizon {
    flags.push(FormChanges)
  }
  if several_geos {
    flags.push(SeveralGeos)
  }
  flags
}

///|
/// The label of a next move: the channel's own label, at most medium with
/// `FewEffectiveDraws` or `SeveralGeos`, low with `FormChanges`.
pub fn next_move_label(channel : Level, flags : Array[NextMoveFlag]) -> Level {
  if flags.contains(FormChanges) {
    Low
  } else if flags.contains(FewEffectiveDraws) || flags.contains(SeveralGeos) {
    lowest([channel, Medium])
  } else {
    channel
  }
}
