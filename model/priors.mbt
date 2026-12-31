///|
/// The mean of `log_roi`. This and the constants below are the priors of
/// MODEL.md "Priors"; those of a channel are its defaults (`Priors`).
pub const ROI_MU : Double = 0.2

///|
/// The standard deviation of `log_roi`.
pub const ROI_SD : Double = 0.9

///|
/// The first parameter of the Beta prior of a share of the KPI total.
pub const SHARE_A : Double = 1.0

///|
/// The second parameter of the Beta prior of a share of the KPI total.
pub const SHARE_B : Double = 99.0

///|
/// `SHARE_B` of a linear channel, a mediator (MODEL.md "Priors of a full funnel").
pub const MEDIATOR_SHARE_B : Double = 9.0

///|
/// The share of the KPI the channels with spend explain together under the
/// prior of a count KPI without a value per unit (`paid_total_prior`).
pub const PAID_SHARE_MEAN : Double = 0.4

///|
/// The standard deviation of that share.
pub const PAID_SHARE_SD : Double = 0.2

///|
/// The first parameter of the Beta prior of `alpha`.
pub const ALPHA_A : Double = 1.0

///|
/// The second parameter of the Beta prior of `alpha`.
pub const ALPHA_B : Double = 1.0

///|
/// The location of `ec` before truncation.
pub const EC_MU : Double = 0.8

///|
/// The scale of `ec` before truncation.
pub const EC_SD : Double = 0.8

///|
/// The mean of `log(ec - RF_EC_SHIFT)` of a reach-and-frequency channel.
pub const RF_EC_MU : Double = 0.7

///|
/// The standard deviation of `log(ec - RF_EC_SHIFT)`.
pub const RF_EC_SD : Double = 0.4

///|
/// The lower bound of the `ec` of a reach-and-frequency channel.
pub const RF_EC_SHIFT : Double = 0.1

///|
/// The mean of the `log_slope` of a reach-and-frequency channel.
pub const RF_SLOPE_MU : Double = 0.7

///|
/// The standard deviation of `log_slope`.
pub const RF_SLOPE_SD : Double = 0.4

///|
/// The lower bound of `ec`.
pub const EC_LO : Double = 0.1

///|
/// The upper bound of `ec`.
pub const EC_HI : Double = 10.0

///|
/// The standard deviation of each baseline coefficient.
pub const COEF_SD : Double = 5.0

///|
/// The scale of the half-normal prior of `sigma`.
pub const SIGMA_SD : Double = 5.0

///|
/// `log(Phi((EC_HI - EC_MU) / EC_SD) - Phi((EC_LO - EC_MU) / EC_SD))`, the
/// truncation constant of the prior of `ec` under its default parameters
/// (MODEL.md "Log density and gradient").
const EC_LOG_NORM : Double = -0.21169305030457777

///|
/// The least mass a Normal(`ec_mu`, `ec_sd`) may put within
/// `[EC_LO, EC_HI]`: below it the prior of `ec` says the half-saturation
/// point lies outside the range the model allows.
const EC_MASS_MIN : Double = 0.01

///|
/// `alpha_a` of an effect that is gone quickly. This and the seven constants
/// below are the steps a screen offers for the priors of `alpha` and of the
/// `ec` of a media channel (MODEL.md "Priors as they are asked").
pub const ALPHA_QUICK_A : Double = 1.0

///|
/// `alpha_b` of an effect that is gone quickly.
pub const ALPHA_QUICK_B : Double = 3.0

///|
/// `alpha_a` of an effect that lasts several weeks.
pub const ALPHA_LASTING_A : Double = 3.0

///|
/// `alpha_b` of an effect that lasts several weeks.
pub const ALPHA_LASTING_B : Double = 2.0

///|
/// `ec_mu` of a media channel that saturates early.
pub const EC_EARLY_MU : Double = 0.4

///|
/// `ec_sd` of a media channel that saturates early.
pub const EC_EARLY_SD : Double = 0.4

///|
/// `ec_mu` of a media channel that saturates late.
pub const EC_LATE_MU : Double = 2.0

///|
/// `ec_sd` of a media channel that saturates late.
pub const EC_LATE_SD : Double = 1.0

///|
/// A range given for a prior is read as the middle this much of it.
pub const PRIOR_RANGE_MASS : Double = 0.9

///|
/// The standard normal quantile at `(1 + PRIOR_RANGE_MASS) / 2`.
const RANGE_Z : Double = 1.6448536269514722

///|
/// The prior parameters of one channel (MODEL.md "Priors"). A channel reads
/// only those of its kind.
pub(all) struct Priors {
  roi_mu : Double
  roi_sd : Double
  share_a : Double
  share_b : Double
  alpha_a : Double
  alpha_b : Double
  ec_mu : Double
  ec_sd : Double
  slope_mu : Double
  slope_sd : Double
}

///|
/// The default priors of a channel. `ec_mu` and `ec_sd` depend on its
/// variable: they describe `ec` itself for `Media` and `log(ec - RF_EC_SHIFT)`
/// for `ReachFrequency`; `Linear` does not read them.
pub fn Priors::default(variable~ : Variable = Media) -> Priors {
  let (ec_mu, ec_sd) = match variable {
    Media | Linear => (EC_MU, EC_SD)
    ReachFrequency => (RF_EC_MU, RF_EC_SD)
  }
  {
    roi_mu: ROI_MU,
    roi_sd: ROI_SD,
    share_a: SHARE_A,
    share_b: if variable is Linear {
      MEDIATOR_SHARE_B
    } else {
      SHARE_B
    },
    alpha_a: ALPHA_A,
    alpha_b: ALPHA_B,
    ec_mu,
    ec_sd,
    slope_mu: RF_SLOPE_MU,
    slope_sd: RF_SLOPE_SD,
  }
}

///|
/// The number of prior parameters of a channel, the length of `to_array`.
pub const PRIORS_PER_CHANNEL : Int32 = 10

///|
/// The priors as `PRIORS_PER_CHANNEL` numbers, in the order of the fields.
pub fn Priors::to_array(self : Priors) -> FixedArray[Double] {
  [
    self.roi_mu,
    self.roi_sd,
    self.share_a,
    self.share_b,
    self.alpha_a,
    self.alpha_b,
    self.ec_mu,
    self.ec_sd,
    self.slope_mu,
    self.slope_sd,
  ]
}

///|
/// The priors written by `to_array`, from the first `PRIORS_PER_CHANNEL` of
/// `values`. It aborts on fewer.
pub fn Priors::from_array(values : ArrayView[Double]) -> Priors {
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
/// The mass of Normal(`ec_mu`, `ec_sd`) within `[EC_LO, EC_HI]`.
fn ec_mass(ec_mu : Double, ec_sd : Double) -> Double {
  @num.norm_cdf((EC_HI - ec_mu) / ec_sd) -
  @num.norm_cdf((EC_LO - ec_mu) / ec_sd)
}

///|
/// Whether a channel of this variable can be modelled under these priors
/// (MODEL.md "Priors as they are asked", "Input errors").
fn Priors::usable(self : Priors, variable~ : Variable = Media) -> Bool {
  let positive = [
    self.roi_sd,
    self.share_a,
    self.share_b,
    self.alpha_a,
    self.alpha_b,
    self.ec_sd,
    self.slope_sd,
  ]
  for value in positive {
    if !(value.is_finite() && value > 0.0) {
      return false
    }
  }
  if !(self.roi_mu.is_finite() &&
    self.ec_mu.is_finite() &&
    self.slope_mu.is_finite()) {
    return false
  }
  let derived = [
    @num.log_beta(self.share_a, self.share_b),
    @num.log_beta(self.alpha_a, self.alpha_b),
    1.0 / (self.roi_sd * self.roi_sd),
    1.0 / (self.ec_sd * self.ec_sd),
    1.0 / (self.slope_sd * self.slope_sd),
    @num.exp(self.roi_mu),
    @num.exp(self.slope_mu),
  ]
  for value in derived {
    if !value.is_finite() {
      return false
    }
  }
  match variable {
    ReachFrequency | Linear => true
    Media => ec_mass(self.ec_mu, self.ec_sd) >= EC_MASS_MIN
  }
}

///|
/// `(roi_mu, roi_sd)` of the LogNormal whose middle `PRIOR_RANGE_MASS` is
/// `low` to `high` (MODEL.md "Priors as they are asked"). `None` unless
/// `0 < low < high`, both finite.
pub fn roi_prior_from_range(low : Double, high : Double) -> (Double, Double)? {
  if !(low.is_finite() && high.is_finite() && 0.0 < low && low < high) {
    return None
  }
  let log_low = @num.log(low)
  let log_high = @num.log(high)
  let sd = (log_high - log_low) / (2.0 * RANGE_Z)
  if sd > 0.0 {
    Some((0.5 * (log_low + log_high), sd))
  } else {
    None
  }
}

///|
/// The middle `PRIOR_RANGE_MASS` of a LogNormal(`roi_mu`, `roi_sd`), low to
/// high: what a screen says of a prior. It inverts `roi_prior_from_range`.
/// NaN for both unless `roi_mu` is finite and `roi_sd` positive and finite.
pub fn roi_prior_range(roi_mu : Double, roi_sd : Double) -> (Double, Double) {
  if roi_mu.is_finite() && roi_sd.is_finite() && roi_sd > 0.0 {
    (@num.exp(roi_mu - RANGE_Z * roi_sd), @num.exp(roi_mu + RANGE_Z * roi_sd))
  } else {
    (@double.not_a_number, @double.not_a_number)
  }
}

///|
/// `(roi_mu, roi_sd)` of the LogNormal with mean `estimate` and standard
/// deviation `standard_error`: the result of an experiment as a prior. `None`
/// unless both are positive and finite.
pub fn roi_prior_from_estimate(
  estimate : Double,
  standard_error : Double,
) -> (Double, Double)? {
  if !(estimate.is_finite() &&
    standard_error.is_finite() &&
    estimate > 0.0 &&
    standard_error > 0.0) {
    return None
  }
  let sigma = @num.log1p(
    standard_error * standard_error / (estimate * estimate),
  ).sqrt()
  if sigma.is_finite() && sigma > 0.0 {
    Some((@num.log(estimate) - 0.5 * sigma * sigma, sigma))
  } else {
    None
  }
}

///|
/// The probability a LogNormal(`roi_mu`, `roi_sd`) puts above `value`: what a
/// screen says of a prior ("an ROI above 1 with probability ..."). NaN unless
/// `roi_sd` and `value` are positive.
pub fn roi_prior_above(
  roi_mu : Double,
  roi_sd : Double,
  value~ : Double = 1.0,
) -> Double {
  if roi_sd > 0.0 && value > 0.0 {
    @num.norm_cdf((roi_mu - @num.log(value)) / roi_sd)
  } else {
    @double.not_a_number
  }
}

///|
/// `(roi_mu, roi_sd)` of the common ROI prior of the channels with spend, given their totals, for a
/// count KPI without a value per unit (MODEL.md "Channels"). `None` unless the KPI total and every
/// spend total are positive and finite, and the prior is.
pub fn paid_total_prior(
  kpi_total : Double,
  spend_total : FixedArray[Double],
) -> (Double, Double)? {
  if !(kpi_total.is_finite() && kpi_total > 0.0) || spend_total.length() == 0 {
    return None
  }
  for total in spend_total {
    if !(total.is_finite() && total > 0.0) {
      return None
    }
  }
  let mean = PAID_SHARE_MEAN * kpi_total / @num.sum(spend_total)
  let sd = PAID_SHARE_SD * kpi_total / @num.dot(spend_total, spend_total).sqrt()
  let sigma = @num.log(sd * sd / (mean * mean) + 1.0).sqrt()
  let mu = @num.log(mean) - 0.5 * sigma * sigma
  if mu.is_finite() && sigma.is_finite() {
    Some((mu, sigma))
  } else {
    None
  }
}
