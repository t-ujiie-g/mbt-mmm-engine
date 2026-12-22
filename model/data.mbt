///|
/// The scaled inputs of one model (MODEL.md "Inputs and scaling") and its
/// channels, one series or prior value per channel; `frequency` is empty but for
/// reach and frequency. `media` and `frequency` start `history` periods before the KPI.
pub struct ModelData {
  y : FixedArray[Double]
  media : Array[FixedArray[Double]]
  media_median : FixedArray[Double]
  base : Array[FixedArray[Double]]
  spend_total : FixedArray[Double]
  y_mean : Double
  y_std : Double
  max_lag : Int32
  history : Int32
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
/// The series of `build_channel_model_data`; `media` and `frequency` start
/// `history` periods before the KPI.
priv struct ModelInputs {
  kpi : FixedArray[Double]
  spend : Array[FixedArray[Double]]
  media : Array[FixedArray[Double]]
  frequency : Array[FixedArray[Double]]
  history : Int32
  base : Array[FixedArray[Double]]
}

///|
/// What the builders take besides the series: the description of the channels,
/// the settings, and the priors of the baseline and of the groups.
priv struct Settings {
  channels : Array[Channel]
  max_lag : Int32
  kpi_value : Double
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
/// Inputs no model can be built from (MODEL.md "Input errors"). `Series` names
/// the series at fault and `channel` the channel; `CoefSd` is for prior widths
/// of the baseline that are not one positive, finite number per column.
pub suberror DataError {
  SeriesLength(Series)
  NotFinite(Series)
  Negative(Series)
  MaxLag(Int32)
  History(Int32)
  KpiValue
  FrequencyWithoutReach(channel~ : Int32)
  ShareOfNoKpi(channel~ : Int32)
  SeasonPrior
  CoefSd
  GroupRho
  Group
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
fn ModelData::n_rf(self : ModelData) -> Int32 {
  self.rf_channels.length()
}

///|
/// The place of the first baseline coefficient in the parameter vector,
/// `3 C + R` (MODEL.md "Priors").
fn ModelData::first_b(self : ModelData) -> Int32 {
  3 * self.n_channels() + self.n_rf()
}

///|
/// The length of the parameter vector: `3 C + R + K + 1` (MODEL.md "Priors").
pub fn ModelData::n_params(self : ModelData) -> Int32 {
  self.first_b() + self.n_base() + 1
}

///|
/// The baseline columns in the order of MODEL.md "Baseline", the controls
/// standardized. Raises, before anything is allocated, for more knots or
/// seasonal columns than periods or a day of the week out of range.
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
/// Scales a model of spend alone: every channel is its spend with an ROI under
/// the default priors. `coef_sd` empty is `COEF_SD` for every column of `base`,
/// `group` empty no groups. Raises as `build_channel_model_data` does.
pub fn build_model_data(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  coef_sd~ : FixedArray[Double] = [],
  group~ : FixedArray[Int32] = [],
  group_rho~ : Double = 0.0,
) -> ModelData raise {
  build_channel_model_data(
    kpi,
    spend,
    base,
    max_lag,
    Array::makei(spend.length(), _ => Channel::new()),
    media=spend,
    coef_sd~,
    group~,
    group_rho~,
  )
}

///|
/// Scales a model whose channels are described one by one (MODEL.md
/// "Channels"): `media` is each one's variable, it and `frequency` from `history`
/// periods before the KPI, `kpi_value` the value of a unit of a count KPI.
pub fn build_channel_model_data(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  channels : Array[Channel],
  media~ : Array[FixedArray[Double]],
  frequency~ : Array[FixedArray[Double]] = [],
  history~ : Int32 = 0,
  kpi_value~ : Double = 1.0,
  coef_sd~ : FixedArray[Double] = [],
  group~ : FixedArray[Int32] = [],
  group_rho~ : Double = 0.0,
) -> ModelData raise {
  check_channel_counts(channels, media=media.length(), spend=spend.length())
  let used = used_history(history, max_lag)
  let inputs : ModelInputs = {
    kpi,
    spend,
    media: media.map(x => without_first(x, history - used)),
    frequency: frequency.map(x => without_first(x, history - used)),
    history: used,
    base,
  }
  let settings = { channels, max_lag, kpi_value, coef_sd, group, group_rho, }
  check_inputs(inputs, settings)
  let data = assemble(inputs, settings)
  check_effects(data)
  data
}

///|
/// How many of the `history` periods before the KPI the model reads: the last
/// `max_lag`, as earlier ones cannot reach it (MODEL.md "Media before the KPI").
fn used_history(history : Int32, max_lag : Int32) -> Int32 raise DataError {
  if history < 0 {
    raise History(history)
  }
  if history < max_lag {
    history
  } else if max_lag > 0 {
    max_lag
  } else {
    0
  }
}

///|
/// `series` without its first `n` values; empty when it has no more than those.
fn without_first(series : FixedArray[Double], n : Int32) -> FixedArray[Double] {
  if n == 0 {
    return series
  }
  let kept = series.length() - n
  FixedArray::makei(if kept > 0 { kept } else { 0 }, t => series[n + t])
}

///|
/// The values in the periods of the KPI of `series`, a variable or frequency of
/// the model that starts `history` periods before.
pub fn ModelData::in_periods(
  self : ModelData,
  series : FixedArray[Double],
) -> FixedArray[Double] {
  without_first(series, self.history)
}

///|
/// The log of the mass of Normal(`ec_mu`, `ec_sd`) within `[EC_LO, EC_HI]`;
/// under the defaults the constant `EC_LOG_NORM` itself (MODEL.md "Log density
/// and gradient").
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
/// The KPI and the channels' variables scaled (MODEL.md "Inputs and scaling",
/// or "Geography" "Scaling"), with the totals the effects read.
priv struct Scaled {
  y : FixedArray[Double]
  y_mean : Double
  y_std : Double
  media : Array[FixedArray[Double]]
  media_median : FixedArray[Double]
  history : Int32
  spend_total : FixedArray[Double]
  kpi_total : Double
}

///|
/// `@transform.scale_kpi`, refusing a KPI so large that its spread is not
/// finite.
fn scaled_kpi(
  kpi : FixedArray[Double],
) -> (FixedArray[Double], Double, Double) raise {
  let (y, y_mean, y_std) = @transform.scale_kpi(kpi)
  if !y_std.is_finite() {
    raise NotFinite(Kpi)
  }
  (y, y_mean, y_std)
}

///|
/// The model data of inputs that have been checked: scales them and computes
/// what the log density reads at every call.
fn assemble(inputs : ModelInputs, settings : Settings) -> ModelData raise {
  let { kpi, spend, history, .. } = inputs
  let (y, y_mean, y_std) = scaled_kpi(kpi)
  let media = []
  let media_median = FixedArray::make(inputs.media.length(), 0.0)
  for i, series in inputs.media {
    let (scaled, median) = @transform.scale_media(series, history~)
    media.push(scaled)
    media_median[i] = median
  }
  let scaled : Scaled = {
    y,
    y_mean,
    y_std,
    media,
    media_median,
    history,
    spend_total: FixedArray::makei(spend.length(), i => @num.sum(spend[i])),
    kpi_total: @num.sum(kpi),
  }
  describe(scaled, inputs.base, inputs.frequency, settings)
}

///|
/// The model data of scaled inputs: each channel's description and priors and
/// the constants the log density reads at every call. `frequency` is read for
/// the reach-and-frequency channels only, each as long as its reach.
fn describe(
  scaled : Scaled,
  base : Array[FixedArray[Double]],
  frequency : Array[FixedArray[Double]],
  settings : Settings,
) -> ModelData {
  let { channels, max_lag, kpi_value, coef_sd, group, group_rho, } = settings
  let {
    y,
    y_mean,
    y_std,
    media: scaled_media,
    media_median,
    history,
    spend_total,
    kpi_total,
  } = scaled
  let c = channels.length()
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
    history,
    frequency: rf_frequency,
    is_rf,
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
