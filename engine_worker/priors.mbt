// A channel's priors: their order on the wire, their defaults, and the priors as a screen asks
// for them (MODEL.md "Priors as they are asked"): the steps it offers and the conversions.

///|
/// The number of prior parameters of a channel, in the order of the fields of
/// `@model.Priors`.
pub const PRIORS_PER_CHANNEL : Int32 = 10

///|
/// A channel's priors as the `PRIORS_PER_CHANNEL` f64s of the exports, in
/// the order of the fields of `Priors`; `priors_of` reads them back.
fn priors_values(p : @model.Priors) -> FixedArray[Double] {
  [
    p.roi_mu,
    p.roi_sd,
    p.share_a,
    p.share_b,
    p.alpha_a,
    p.alpha_b,
    p.ec_mu,
    p.ec_sd,
    p.slope_mu,
    p.slope_sd,
  ]
}

///|
/// The priors written by `priors_values`, from the first
/// `PRIORS_PER_CHANNEL` of `values`.
fn priors_of(values : FixedArray[Double]) -> @model.Priors {
  {
    roi_mu: values[0],
    roi_sd: values[1],
    share_a: values[2],
    share_b: values[3],
    alpha_a: values[4],
    alpha_b: values[5],
    ec_mu: values[6],
    ec_sd: values[7],
    slope_mu: values[8],
    slope_sd: values[9],
  }
}

///|
/// Writes the default priors of a channel, `PRIORS_PER_CHANNEL` f64s in the
/// order `mmm_push_channel` reads them; `reach_frequency` is 0 or 1. Returns
/// their number, or `ERROR_INPUT`.
#export_name("mmm_default_priors")
pub fn default_priors(reach_frequency : Int32) -> Int32 {
  guard reach_frequency is (0 | 1) else { return ERROR_INPUT }
  let variable : @model.Variable = if reach_frequency == 1 {
    ReachFrequency
  } else {
    Media
  }
  written(priors_values(@model.Priors::default(variable~)))
}

///|
/// Writes the carryover and saturation steps a screen offers besides the
/// defaults: `alpha_a`, `alpha_b` gone quickly, then lasting; `ec_mu`, `ec_sd`
/// saturating early, then late. Returns 8.
#export_name("mmm_prior_steps")
pub fn prior_steps() -> Int32 {
  written([
    @model.ALPHA_QUICK_A,
    @model.ALPHA_QUICK_B,
    @model.ALPHA_LASTING_A,
    @model.ALPHA_LASTING_B,
    @model.EC_EARLY_MU,
    @model.EC_EARLY_SD,
    @model.EC_LATE_MU,
    @model.EC_LATE_SD,
  ])
}

///|
/// Writes `roi_mu` and `roi_sd` of the ROI prior whose middle 90% is `low`
/// to `high`. Returns 2, or `ERROR_INPUT` unless `0 < low < high`.
#export_name("mmm_roi_prior_from_range")
pub fn roi_prior_from_range(low : Double, high : Double) -> Int32 {
  match @model.roi_prior_from_range(low, high) {
    Some((mu, sd)) => written([mu, sd])
    None => ERROR_INPUT
  }
}

///|
/// Writes `roi_mu` and `roi_sd` of the ROI prior made from an experiment's
/// estimate and its standard error. Returns 2, or `ERROR_INPUT` unless both
/// are positive.
#export_name("mmm_roi_prior_from_estimate")
pub fn roi_prior_from_estimate(
  estimate : Double,
  standard_error : Double,
) -> Int32 {
  match @model.roi_prior_from_estimate(estimate, standard_error) {
    Some((mu, sd)) => written([mu, sd])
    None => ERROR_INPUT
  }
}

///|
/// Writes the low and high ends of the middle 90% of LogNormal(`roi_mu`,
/// `roi_sd`) and its probability above `value`. Returns 3, or `ERROR_INPUT`
/// unless `roi_mu` is finite and `roi_sd` and `value` positive and finite.
#export_name("mmm_roi_prior_reading")
pub fn roi_prior_reading(
  roi_mu : Double,
  roi_sd : Double,
  value : Double,
) -> Int32 {
  guard roi_mu.is_finite() &&
    roi_sd.is_finite() &&
    roi_sd > 0.0 &&
    value.is_finite() &&
    value > 0.0 else {
    return ERROR_INPUT
  }
  let (low, high) = @model.roi_prior_range(roi_mu, roi_sd)
  written([low, high, @model.roi_prior_above(roi_mu, roi_sd, value~)])
}

///|
/// Takes the spend totals of the channels with spend and writes the common ROI
/// prior of a count KPI of total `kpi_total` (MODEL.md "Channels"). Returns 2,
/// or `ERROR_INPUT` unless every total is positive.
#export_name("mmm_paid_total_prior")
pub fn paid_total_prior(kpi_total : Double) -> Int32 {
  match @model.paid_total_prior(kpi_total, @wasmio.input_f64s()) {
    Some((mu, sd)) => written([mu, sd])
    None => ERROR_INPUT
  }
}
