///|
/// What a national model and a model of geos have in common: each channel's
/// kind, priors, scale and total, the scale of the KPI, and the constants the log
/// density reads at every call (MODEL.md "Inputs and scaling", "Priors").
pub struct ModelSpec {
  media_median : FixedArray[Double]
  spend_total : FixedArray[Double]
  y_mean : Double
  y_std : Double
  max_lag : Int32
  history : Int32
  is_rf : FixedArray[Bool]
  is_linear : FixedArray[Bool]
  is_share : FixedArray[Bool]
  kpi_total : Double
  kpi_value : Double
  roi_mu : FixedArray[Double]
  roi_sd : FixedArray[Double]
  share_a : FixedArray[Double]
  share_b : FixedArray[Double]
  alpha_a : FixedArray[Double]
  alpha_b : FixedArray[Double]
  ec_mu : FixedArray[Double]
  ec_sd : FixedArray[Double]
  slope_mu : FixedArray[Double]
  slope_sd : FixedArray[Double]
  effect_scale : FixedArray[Double]
  coef_sd : FixedArray[Double]
  group_rho : Double
  priv rf_channels : FixedArray[Int32]
  priv slope_index : FixedArray[Int32]
  priv ec_index : FixedArray[Int32]
  priv n_ec : Int32
  priv log_roi_sd : FixedArray[Double]
  priv log_ec_sd : FixedArray[Double]
  priv log_slope_sd : FixedArray[Double]
  priv share_log_beta : FixedArray[Double]
  priv alpha_log_beta : FixedArray[Double]
  priv ec_log_norm : FixedArray[Double]
  priv log_coef_sd : FixedArray[Double]
  priv pools : Array[FixedArray[Int32]]
  priv pool_shrink : FixedArray[Double]
  priv pool_log_norm : FixedArray[Double]
  priv pool_of : FixedArray[Int32]
}

///|
/// The number of channels, `C`.
pub fn ModelSpec::n_channels(self : ModelSpec) -> Int32 {
  self.is_rf.length()
}

///|
/// The number of baseline columns, `K`.
pub fn ModelSpec::n_base(self : ModelSpec) -> Int32 {
  self.coef_sd.length()
}

///|
/// The number of reach-and-frequency channels, `R`.
fn ModelSpec::n_rf(self : ModelSpec) -> Int32 {
  self.rf_channels.length()
}

///|
/// Whether the shape of channel `i` is proportional to its variable, so that its
/// response curve is a straight line: reach and frequency, and `Linear`.
pub fn ModelSpec::is_straight(self : ModelSpec, i : Int32) -> Bool {
  self.is_rf[i] || self.is_linear[i]
}

///|
/// The place of the `ec` coordinate of channel `i`, which is not linear.
fn ModelSpec::ec_at(self : ModelSpec, i : Int32) -> Int32 {
  2 * self.n_channels() + self.ec_index[i]
}

///|
/// The place of the `log_slope` of the reach-and-frequency channel `i`.
fn ModelSpec::slope_at(self : ModelSpec, i : Int32) -> Int32 {
  2 * self.n_channels() + self.n_ec + self.slope_index[i]
}

///|
/// The place of the first baseline coefficient in the parameter vector: `3 C + R`
/// less the linear channels, which have no `ec` (MODEL.md "Priors").
fn ModelSpec::first_b(self : ModelSpec) -> Int32 {
  2 * self.n_channels() + self.n_ec + self.n_rf()
}

///|
/// The place of the first `log_sigma`, after `b`: the vectors of a national
/// model and of a model of geos are laid out alike up to here.
fn ModelSpec::first_sigma(self : ModelSpec) -> Int32 {
  self.first_b() + self.n_base()
}

///|
/// The values in the periods of the KPI of `series`, a variable or frequency of
/// the model that starts `history` periods before.
pub fn ModelSpec::in_periods(
  self : ModelSpec,
  series : FixedArray[Double],
) -> FixedArray[Double] {
  without_first(series, self.history)
}

///|
/// The scales and totals of the KPI and of the channels (MODEL.md "Inputs and
/// scaling", or "Geography" "Scaling").
priv struct Scales {
  y_mean : Double
  y_std : Double
  media_median : FixedArray[Double]
  history : Int32
  spend_total : FixedArray[Double]
  kpi_total : Double
}

///|
/// The `ModelSpec` of a model with `n_base` baseline columns, from the scales of
/// its data and the description of its channels.
fn describe(scales : Scales, settings : Settings, n_base~ : Int32) -> ModelSpec {
  let { channels, max_lag, kpi_value, coef_sd, group, group_rho, } = settings
  let { y_mean, y_std, media_median, history, spend_total, kpi_total, } = scales
  let c = channels.length()
  let is_rf = FixedArray::makei(c, i => channels[i].variable is ReachFrequency)
  let is_linear = FixedArray::makei(c, i => channels[i].variable is Linear)
  let is_share = FixedArray::makei(c, i => channels[i].effect is Share)
  let rf_list = []
  let slope_index = FixedArray::make(c, -1)
  let ec_index = FixedArray::make(c, -1)
  let mut n_ec = 0
  for i in 0..<c {
    if !is_linear[i] {
      ec_index[i] = n_ec
      n_ec += 1
    }
    if is_rf[i] {
      slope_index[i] = rf_list.length()
      rf_list.push(i)
    }
  }
  let per_channel = (read : (Priors) -> Double) => {
    FixedArray::makei(c, i => read(channels[i].priors))
  }
  let roi_sd = per_channel(p => p.roi_sd)
  let share_a = per_channel(p => p.share_a)
  let share_b = per_channel(p => p.share_b)
  let alpha_a = per_channel(p => p.alpha_a)
  let alpha_b = per_channel(p => p.alpha_b)
  let ec_mu = per_channel(p => p.ec_mu)
  let ec_sd = per_channel(p => p.ec_sd)
  let slope_sd = per_channel(p => p.slope_sd)
  let groups = group_prior(group, group_rho, is_share, roi_sd)
  let coef_sd = if coef_sd.length() == 0 {
    FixedArray::make(n_base, COEF_SD)
  } else {
    coef_sd.copy()
  }
  {
    media_median,
    spend_total,
    y_mean,
    y_std,
    max_lag,
    history,
    is_rf,
    is_linear,
    is_share,
    kpi_total,
    kpi_value,
    roi_mu: per_channel(p => p.roi_mu),
    roi_sd,
    share_a,
    share_b,
    alpha_a,
    alpha_b,
    ec_mu,
    ec_sd,
    slope_mu: per_channel(p => p.slope_mu),
    slope_sd,
    rf_channels: FixedArray::from_array(rf_list),
    slope_index,
    ec_index,
    n_ec,
    effect_scale: FixedArray::makei(c, i => {
      if is_share[i] {
        kpi_total
      } else {
        spend_total[i] / kpi_value
      }
    }),
    log_roi_sd: roi_sd.map(v => @num.log(v)),
    log_ec_sd: ec_sd.map(v => @num.log(v)),
    log_slope_sd: slope_sd.map(v => @num.log(v)),
    share_log_beta: FixedArray::makei(c, i => {
      @num.log_beta(share_a[i], share_b[i])
    }),
    alpha_log_beta: FixedArray::makei(c, i => {
      @num.log_beta(alpha_a[i], alpha_b[i])
    }),
    ec_log_norm: FixedArray::makei(c, i => ec_log_norm(ec_mu[i], ec_sd[i])),
    coef_sd,
    log_coef_sd: coef_sd.map(v => @num.log(v)),
    group_rho,
    pools: groups.pools,
    pool_shrink: groups.shrink,
    pool_log_norm: groups.log_norm,
    pool_of: groups.pool_of,
  }
}

///|
/// The log of `ec_mass`; under the defaults the constant `EC_LOG_NORM` itself (MODEL.md "Log density
/// and gradient").
fn ec_log_norm(ec_mu : Double, ec_sd : Double) -> Double {
  if ec_mu == EC_MU && ec_sd == EC_SD {
    EC_LOG_NORM
  } else {
    @num.log(ec_mass(ec_mu, ec_sd))
  }
}
