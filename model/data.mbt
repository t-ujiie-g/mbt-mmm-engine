///|
/// The scaled inputs of one model and the description of its channels
/// (MODEL.md "Channels"). `media` and `base` hold one series of `n_times`
/// values per channel and per baseline column; `media` is each channel's
/// scaled variable, the reach of a reach-and-frequency channel, whose
/// frequency and its logarithm are in `frequency` and `log_frequency` (empty
/// for the other channels); `media_median` is what each channel's variable
/// was divided by. The prior parameters have one value per channel.
/// What follows `slope_sd` is computed from the rest once, for the log
/// density: `rf_channels` lists the reach-and-frequency channels in channel
/// order and `slope_index` is the place of each in it (-1 for the others).
pub struct ModelData {
  y : FixedArray[Double]
  media : Array[FixedArray[Double]]
  media_median : FixedArray[Double]
  base : Array[FixedArray[Double]]
  spend_total : FixedArray[Double]
  y_mean : Double
  y_std : Double
  max_lag : Int32
  frequency : Array[FixedArray[Double]]
  is_rf : FixedArray[Bool]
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
  log_frequency : Array[FixedArray[Double]]
  rf_channels : FixedArray[Int32]
  slope_index : FixedArray[Int32]
  effect_scale : FixedArray[Double]
  log_roi_sd : FixedArray[Double]
  log_ec_sd : FixedArray[Double]
  log_slope_sd : FixedArray[Double]
  share_log_beta : FixedArray[Double]
  alpha_log_beta : FixedArray[Double]
  ec_log_norm : FixedArray[Double]
  coef_sd : FixedArray[Double]
  log_coef_sd : FixedArray[Double]
  group_rho : Double
  pools : Array[FixedArray[Int32]]
  pool_shrink : FixedArray[Double]
  pool_log_norm : FixedArray[Double]
  pool_of : FixedArray[Int32]
}

///|
/// The number of periods, `T`.
pub fn ModelData::n_times(self : ModelData) -> Int32 {
  self.y.length()
}

///|
/// The number of channels, `C`.
pub fn ModelData::n_channels(self : ModelData) -> Int32 {
  self.media.length()
}

///|
/// The number of baseline columns, `K`.
pub fn ModelData::n_base(self : ModelData) -> Int32 {
  self.base.length()
}

///|
/// The number of reach-and-frequency channels, `R`.
pub fn ModelData::n_rf(self : ModelData) -> Int32 {
  self.rf_channels.length()
}

///|
/// The length of the parameter vector: `3 C + R + K + 1` (MODEL.md "Priors").
pub fn ModelData::n_params(self : ModelData) -> Int32 {
  3 * self.n_channels() + self.n_rf() + self.n_base() + 1
}

///|
/// The baseline columns in MODEL.md's order: knots, seasonality, weekdays, then
/// the controls, each standardized. Raises `KnotCount` for fewer than one knot
/// or more knots than periods, `FourierOrder` for a negative order or more
/// seasonal columns than periods, and `FirstWeekday` for a day of the week out
/// of range, before anything is allocated.
pub fn base_design(
  n_times : Int32,
  config : Config,
  controls : Array[FixedArray[Double]],
) -> Array[FixedArray[Double]] raise @transform.BaselineError {
  @transform.check_fourier_order(n_times, config.fourier_order)
  @transform.check_first_weekday(config.first_weekday)
  let base = []
  let knots = @transform.knot_design(n_times, config.n_knots)
  append_columns(base, knots, n_times, config.n_knots)
  let fourier = @transform.fourier_design(
    n_times,
    config.period,
    config.fourier_order,
  )
  append_columns(base, fourier, n_times, 2 * config.fourier_order)
  let weekdays = @transform.weekday_design(n_times, config.first_weekday)
  append_columns(
    base,
    weekdays,
    n_times,
    @transform.weekday_columns(config.first_weekday),
  )
  for control in controls {
    base.push(@transform.standardize(control))
  }
  base
}

///|
/// Appends the columns of a design stored row by row.
fn append_columns(
  columns : Array[FixedArray[Double]],
  design : FixedArray[Double],
  n_rows : Int32,
  n_columns : Int32,
) -> Unit {
  for k in 0..<n_columns {
    columns.push(FixedArray::makei(n_rows, t => design[t * n_columns + k]))
  }
}

///|
/// Scales the raw KPI and spend (one series per channel) of a model of spend
/// alone: every channel is its spend with an ROI under the default priors.
/// `base` is already built (`base_design`), and `coef_sd` holds the prior
/// width of each of its columns (`coef_sd`), `COEF_SD` for all when empty.
/// `group` gives each channel its group (-1 for none; empty for none at all)
/// and `group_rho` the correlation of the log ROIs within a group (MODEL.md
/// "Groups of media"). It raises `DataError` and `@transform.ScaleError` as
/// `build_channel_model_data` does.
pub fn build_model_data(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  coef_sd~ : FixedArray[Double] = [],
  group~ : FixedArray[Int32] = [],
  group_rho~ : Double = 0.0,
) -> ModelData raise {
  let channels = Array::makei(spend.length(), _ => Channel::new())
  let prior = { coef_sd, group, group_rho, }
  check_inputs(kpi, spend, base, max_lag, spend, 1.0, prior)
  assemble(kpi, spend, base, max_lag, channels, spend, [], 1.0, prior)
}

///|
/// The priors of the baseline and of the groups that the builders take
/// besides the channels' own.
priv struct ModelPriors {
  coef_sd : FixedArray[Double]
  group : FixedArray[Int32]
  group_rho : Double
}

///|
/// A series handed to the model: the KPI, or the spend, variable, frequency
/// or base column with this index.
pub(all) enum Series {
  Kpi
  Spend(Int32)
  Media(Int32)
  Frequency(Int32)
  Base(Int32)
}

///|
/// Inputs no model can be built from (MODEL.md "Input errors"): a series
/// that is not as long as the KPI (or an empty KPI), holds a number that is
/// not finite, or a negative one where none can be; a `max_lag` outside 0 to
/// the number of periods; a value of a unit of KPI that is not positive; a
/// frequency that is not 0 exactly where the reach is 0; a share of a KPI
/// whose total is not positive; a seasonal prior that is not positive and
/// finite or shrinks by a negative or infinite power (`SeasonPrior`), or prior
/// widths of the baseline that are not one positive, finite number for each column
/// (`CoefSd`); a `group_rho` outside [0, 1) (`GroupRho`), or groups that are not
/// one whole number from -1 for each channel (`Group`).
pub suberror DataError {
  SeriesLength(Series)
  NotFinite(Series)
  Negative(Series)
  MaxLag(Int32)
  KpiValue
  FrequencyWithoutReach(channel~ : Int32)
  ShareOfNoKpi(channel~ : Int32)
  SeasonPrior
  CoefSd
  GroupRho
  Group
}

///|
fn check_series(
  series : FixedArray[Double],
  which : Series,
  n_times : Int32,
  negative~ : Bool,
) -> Unit raise DataError {
  if series.length() != n_times {
    raise SeriesLength(which)
  }
  for x in series {
    if !x.is_finite() {
      raise NotFinite(which)
    }
    if !negative && x < 0.0 {
      raise Negative(which)
    }
  }
}

///|
/// What both builders refuse before anything is computed.
fn check_inputs(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  media : Array[FixedArray[Double]],
  kpi_value : Double,
  prior : ModelPriors,
) -> Unit raise DataError {
  let { coef_sd, group, group_rho, } = prior
  let n = kpi.length()
  if n == 0 {
    raise SeriesLength(Kpi)
  }
  check_series(kpi, Kpi, n, negative=true)
  for i, series in spend {
    check_series(series, Spend(i), n, negative=false)
  }
  for i, series in media {
    check_series(series, Media(i), n, negative=false)
  }
  for k, column in base {
    check_series(column, Base(k), n, negative=true)
  }
  if max_lag < 0 || max_lag > n {
    raise MaxLag(max_lag)
  }
  if !(kpi_value.is_finite() && kpi_value > 0.0) {
    raise KpiValue
  }
  if coef_sd.length() > 0 {
    if coef_sd.length() != base.length() {
      raise CoefSd
    }
    for sd in coef_sd {
      if !(sd.is_finite() && sd > 0.0) {
        raise CoefSd
      }
    }
  }
  if !(group_rho >= 0.0 && group_rho < 1.0) {
    raise GroupRho
  }
  if group.length() > 0 {
    if group.length() != spend.length() {
      raise Group
    }
    for g in group {
      if g < -1 {
        raise Group
      }
    }
  }
}

///|
/// Scales the raw inputs of a model whose channels are described one by one
/// (MODEL.md "Channels"). `media` holds the variable of each channel, the
/// reach of a reach-and-frequency channel, and is the spend itself for a
/// channel whose variable is its spend; `frequency` has one series per
/// channel, read for the reach-and-frequency channels only, and may be empty
/// without one; `spend` is all zeros for a channel without spend. `kpi_value`
/// is the currency value of one unit of a KPI that is a count. `coef_sd`,
/// `group` and `group_rho` are as in `build_model_data`.
///
/// It raises `DataError` for inputs no model can be built from,
/// `ChannelError` for a description that cannot be modelled and
/// `@transform.ScaleError` for a constant KPI or a variable that is zero in
/// every period.
pub fn build_channel_model_data(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  channels : Array[Channel],
  media~ : Array[FixedArray[Double]],
  frequency~ : Array[FixedArray[Double]] = [],
  kpi_value~ : Double = 1.0,
  coef_sd~ : FixedArray[Double] = [],
  group~ : FixedArray[Int32] = [],
  group_rho~ : Double = 0.0,
) -> ModelData raise {
  let prior = { coef_sd, group, group_rho, }
  let c = media.length()
  if channels.length() != c {
    raise ChannelCount(expected=c, got=channels.length())
  }
  if spend.length() != c {
    raise ChannelCount(expected=c, got=spend.length())
  }
  check_inputs(kpi, spend, base, max_lag, media, kpi_value, prior)
  for i, channel in channels {
    if channel.variable is ReachFrequency {
      if i >= frequency.length() {
        raise MissingFrequency(channel=i)
      }
      check_series(frequency[i], Frequency(i), kpi.length(), negative=false)
      for t, f in frequency[i] {
        if (f > 0.0) != (media[i][t] > 0.0) {
          raise FrequencyWithoutReach(channel=i)
        }
      }
    }
    if !channel.priors.usable(variable=channel.variable) {
      raise PriorOutOfRange(channel=i)
    }
  }
  let data = assemble(
    kpi, spend, base, max_lag, channels, media, frequency, kpi_value, prior,
  )
  for i in 0..<c {
    if !data.is_share[i] && data.spend_total[i] <= 0.0 {
      raise RoiWithoutSpend(channel=i)
    }
    if data.is_share[i] && data.kpi_total <= 0.0 {
      raise ShareOfNoKpi(channel=i)
    }
  }
  data
}

///|
/// The truncation constant of the prior of `ec`: the logarithm of the mass of
/// Normal(`ec_mu`, `ec_sd`) within `[EC_LO, EC_HI]`. Under the default
/// parameters it is the constant `EC_LOG_NORM`, not the value `@num.norm_cdf`
/// gives, which need not have the same last bit (MODEL.md "Log density and
/// gradient").
fn ec_log_norm(ec_mu : Double, ec_sd : Double) -> Double {
  if ec_mu == EC_MU && ec_sd == EC_SD {
    EC_LOG_NORM
  } else {
    @num.log(
      @num.norm_cdf((EC_HI - ec_mu) / ec_sd) -
      @num.norm_cdf((EC_LO - ec_mu) / ec_sd),
    )
  }
}

///|
/// The model data of inputs whose description has been checked: scales them
/// and computes what the log density reads at every call.
fn assemble(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  channels : Array[Channel],
  media : Array[FixedArray[Double]],
  frequency : Array[FixedArray[Double]],
  kpi_value : Double,
  prior : ModelPriors,
) -> ModelData raise {
  let { coef_sd, group, group_rho, } = prior
  let (y, y_mean, y_std) = @transform.scale_kpi(kpi)
  if !y_std.is_finite() {
    raise NotFinite(Kpi)
  }
  let c = channels.length()
  let scaled_media = []
  let media_median = FixedArray::make(c, 0.0)
  let spend_total = FixedArray::make(c, 0.0)
  for i, series in media {
    let (scaled, median) = @transform.scale_media(series)
    scaled_media.push(scaled)
    media_median[i] = median
    spend_total[i] = @num.sum(spend[i])
  }
  let kpi_total = @num.sum(kpi)
  let is_rf = FixedArray::makei(c, i => channels[i].variable is ReachFrequency)
  let is_share = FixedArray::makei(c, i => channels[i].effect is Share)
  let rf_list = []
  let slope_index = FixedArray::make(c, -1)
  for i in 0..<c {
    if is_rf[i] {
      slope_index[i] = rf_list.length()
      rf_list.push(i)
    }
  }
  let rf_frequency : Array[FixedArray[Double]] = Array::makei(c, i => {
    if is_rf[i] {
      frequency[i]
    } else {
      []
    }
  })
  let prior = (read : (Priors) -> Double) => {
    FixedArray::makei(c, i => read(channels[i].priors))
  }
  let roi_sd = prior(p => p.roi_sd)
  let share_a = prior(p => p.share_a)
  let share_b = prior(p => p.share_b)
  let alpha_a = prior(p => p.alpha_a)
  let alpha_b = prior(p => p.alpha_b)
  let ec_mu = prior(p => p.ec_mu)
  let ec_sd = prior(p => p.ec_sd)
  let slope_sd = prior(p => p.slope_sd)
  let groups = group_prior(group, group_rho, is_share, roi_sd)
  let coef_sd = if coef_sd.length() == 0 {
    FixedArray::make(base.length(), COEF_SD)
  } else {
    coef_sd.copy()
  }
  {
    y,
    media: scaled_media,
    media_median,
    base,
    spend_total,
    y_mean,
    y_std,
    max_lag,
    frequency: rf_frequency,
    is_rf,
    is_share,
    kpi_total,
    kpi_value,
    roi_mu: prior(p => p.roi_mu),
    roi_sd,
    share_a,
    share_b,
    alpha_a,
    alpha_b,
    ec_mu,
    ec_sd,
    slope_mu: prior(p => p.slope_mu),
    slope_sd,
    log_frequency: rf_frequency.map(f => @transform.log_frequency(f)),
    rf_channels: FixedArray::from_array(rf_list),
    slope_index,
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
