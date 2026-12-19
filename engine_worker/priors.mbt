// The priors as a screen asks for them (MODEL.md "Priors as they are asked"): the steps it offers
// and the conversions between what is entered and the parameters of a channel's priors.

///|
/// Writes the steps a screen offers for the carryover and the saturation of a
/// `media` channel, besides the defaults of `mmm_default_priors`, as 8 f64s:
/// `alpha_a`, `alpha_b` of an effect gone quickly, then of one that lasts
/// several weeks; `ec_mu`, `ec_sd` of a channel that saturates early, then
/// late. Returns 8.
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
/// Writes what a screen says of the ROI prior LogNormal(`roi_mu`, `roi_sd`):
/// the low and high ends of its middle 90%, and the probability it puts
/// above `value`. Returns 3, or `ERROR_INPUT` unless `roi_mu` is finite and
/// `roi_sd` and `value` positive and finite.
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
/// Takes the input, the spend totals of the channels with spend, and writes
/// `roi_mu` and `roi_sd` of their common ROI prior for a KPI that is a count
/// without a value per unit, of total `kpi_total` (MODEL.md "Channels").
/// Returns 2, or `ERROR_INPUT` unless every total is positive.
#export_name("mmm_paid_total_prior")
pub fn paid_total_prior(kpi_total : Double) -> Int32 {
  match @model.paid_total_prior(kpi_total, @wasmio.input_f64s()) {
    Some((mu, sd)) => written([mu, sd])
    None => ERROR_INPUT
  }
}
