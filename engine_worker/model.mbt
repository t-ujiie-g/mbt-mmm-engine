///|
/// The input is not what the export expects: no KPI yet, series of the wrong
/// length, a value out of range.
pub const ERROR_INPUT : Int32 = -1

///|
/// The data cannot be modelled (`@model.DataError`).
pub const ERROR_DATA : Int32 = -2

///|
/// The description of the channels does not fit the data
/// (`@model.ChannelError`).
pub const ERROR_CHANNEL : Int32 = -3

///|
/// The KPI is constant or a channel's variable is zero throughout
/// (`@transform.ScaleError`).
pub const ERROR_SCALE : Int32 = -4

///|
/// A baseline that does not fit the data: more knots than periods, more
/// seasonal columns than periods, or a day of the week of the first period
/// out of range (`@transform.BaselineError`).
pub const ERROR_KNOTS : Int32 = -5

///|
/// The output does not fit in memory.
pub const ERROR_OUTPUT : Int32 = -6

///|
/// A plan the engine refuses: bounds or a budget of a reallocation
/// (`@post.ReallocationError`), a forecast's plan (`@post.PlanError`).
pub const ERROR_PLAN : Int32 = -7

///|
/// The number of prior parameters of a channel, in the order of the fields of
/// `@model.Priors`.
pub const PRIORS_PER_CHANNEL : Int32 = 10

///|
/// The dataset the host has pushed and the model built from it.
priv struct Inputs {
  mut kpi : FixedArray[Double]
  controls : Array[FixedArray[Double]]
  spend : Array[FixedArray[Double]]
  media : Array[FixedArray[Double]]
  frequency : Array[FixedArray[Double]]
  channels : Array[@model.Channel]
  input_flags : Array[Array[@reliability.Flag]]
  mut group : FixedArray[Int32]
  mut config : @model.Config?
  mut data : @model.ModelData?
}

///|
let inputs : Inputs = {
  kpi: [],
  controls: [],
  spend: [],
  media: [],
  frequency: [],
  channels: [],
  input_flags: [],
  group: [],
  config: None,
  data: None,
}

///|
/// Forgets the dataset, its model and every run on it.
#export_name("mmm_reset")
pub fn reset() -> Unit {
  inputs.kpi = []
  inputs.controls.clear()
  inputs.spend.clear()
  inputs.media.clear()
  inputs.frequency.clear()
  inputs.channels.clear()
  inputs.input_flags.clear()
  inputs.group = []
  forget_model()
}

///|
/// Takes the input as the group of each channel pushed (MODEL.md "Groups of
/// media"): a whole number from 0, or -1 for none; an empty input for no
/// groups. `mmm_build` reads them; a channel pushed later forgets them.
/// Returns the number of groups given, or `ERROR_INPUT` when they are not one
/// whole number from -1 per channel.
#export_name("mmm_set_groups")
pub fn set_groups() -> Int32 {
  let values = @wasmio.input_f64s()
  guard values.length() == 0 || values.length() == inputs.channels.length() else {
    return ERROR_INPUT
  }
  for g in values {
    guard g == g.floor() && g >= -1.0 && g < 2147483647.0 else {
      return ERROR_INPUT
    }
  }
  forget_model()
  inputs.group = FixedArray::makei(values.length(), i => values[i].to_int())
  values.length()
}

///|
/// Takes the input, `T` f64s, as the KPI; the series pushed later must have
/// as many periods. Returns `T`.
#export_name("mmm_set_kpi")
pub fn set_kpi() -> Int32 {
  reset()
  inputs.kpi = @wasmio.input_f64s()
  inputs.kpi.length()
}

///|
/// Drops the model built from the inputs and every run of it: a control or a
/// channel added after `mmm_build` would otherwise sit beside a model without it.
fn forget_model() -> Unit {
  inputs.config = None
  inputs.data = None
  forget_runs()
}

///|
/// Takes the input, `T` f64s, as a control, and drops any model built before.
/// Returns the number of controls, or `ERROR_INPUT` without a KPI or for a
/// series of another length.
#export_name("mmm_push_control")
pub fn push_control() -> Int32 {
  let values = @wasmio.input_f64s()
  guard inputs.kpi.length() > 0 && values.length() == inputs.kpi.length() else {
    return ERROR_INPUT
  }
  forget_model()
  inputs.controls.push(values)
  inputs.controls.length()
}

///|
/// Takes the input as one channel: its `PRIORS_PER_CHANNEL` prior parameters,
/// then its spend, its variable and its frequency, `T` f64s each (zeros
/// without spend or without reach and frequency). `reach_frequency` and
/// `share` are 0 or 1 (MODEL.md "Channels"); `flags` is the flag word of the
/// channel's flags from the inputs (FORMATS.md "Engine exports"), which its
/// label takes. Drops any model built before and the groups. Returns the
/// number of channels, or `ERROR_INPUT`.
#export_name("mmm_push_channel")
pub fn push_channel(
  reach_frequency : Int32,
  share : Int32,
  flags : Int32,
) -> Int32 {
  let values = @wasmio.input_f64s()
  let t = inputs.kpi.length()
  guard t > 0 &&
    values.length() == PRIORS_PER_CHANNEL + 3 * t &&
    reach_frequency is (0 | 1) &&
    share is (0 | 1) &&
    input_flags_of(flags) is Some(channel_flags) else {
    return ERROR_INPUT
  }
  forget_model()
  inputs.group = []
  inputs.input_flags.push(channel_flags)
  let at = (k : Int32) => {
    FixedArray::makei(t, s => values[PRIORS_PER_CHANNEL + k * t + s])
  }
  inputs.channels.push({
    variable: if reach_frequency == 1 {
      ReachFrequency
    } else {
      Media
    },
    effect: if share == 1 {
      Share
    } else {
      Roi
    },
    priors: priors_of(values),
  })
  inputs.spend.push(at(0))
  inputs.media.push(at(1))
  inputs.frequency.push(at(2))
  inputs.channels.length()
}

///|
/// Builds the model of the pushed dataset with the baseline of `n_knots`
/// knots and seasonality of `fourier_order` over `period` periods, whose
/// coefficients of order `k` have the prior width `season_sd *
/// k^-season_power`, and carryover over `max_lag` periods (MODEL.md
/// "Baseline", "Priors"); `kpi_value` is the value of one unit of KPI (1 for
/// a KPI in currency). `group_rho` correlates the log ROIs of a group of the
/// groups set by `mmm_set_groups` (MODEL.md "Groups of media"). With
/// `first_weekday` from 0 to 6 (the day of the week of the first period,
/// Monday 0) the baseline has the weekday columns; -1 for none. NaN for
/// `season_sd`, `season_power` or `group_rho` stands for a config that leaves
/// it out: its default (MODEL.md "Defaults"). A model may have no channel
/// (MODEL.md "No channels"). Returns the number of parameters, or a negative
/// `ERROR_*`.
#export_name("mmm_build")
pub fn build(
  n_knots : Int32,
  fourier_order : Int32,
  period : Double,
  max_lag : Int32,
  season_sd : Double,
  season_power : Double,
  group_rho : Double,
  first_weekday : Int32,
  kpi_value : Double,
) -> Int32 {
  let t = inputs.kpi.length()
  guard t > 0 && n_knots >= 1 && fourier_order >= 0 && period > 0.0 else {
    return ERROR_INPUT
  }
  forget_runs()
  inputs.config = None
  inputs.data = None
  let config : @model.Config = {
    n_knots,
    fourier_order,
    period,
    max_lag,
    season_sd: if season_sd.is_nan() {
      @model.SEASON_SD
    } else {
      season_sd
    },
    season_power: if season_power.is_nan() {
      @model.SEASON_POWER
    } else {
      season_power
    },
    group_rho: if group_rho.is_nan() {
      @model.GROUP_RHO
    } else {
      group_rho
    },
    first_weekday,
  }
  let base = @model.base_design(t, config, inputs.controls) catch {
    _ => return ERROR_KNOTS
  }
  let coef_sd = @model.coef_sd(config, base.length()) catch {
    _ => return ERROR_INPUT
  }
  let group = inputs.group
  let data = @model.build_channel_model_data(
    inputs.kpi,
    inputs.spend,
    base,
    max_lag,
    inputs.channels,
    media=inputs.media,
    frequency=inputs.frequency,
    kpi_value~,
    coef_sd~,
    group~,
    group_rho=config.group_rho,
  ) catch {
    @model.SeriesLength(_)
    | @model.NotFinite(_)
    | @model.Negative(_)
    | @model.MaxLag(_)
    | @model.KpiValue
    | @model.FrequencyWithoutReach(..)
    | @model.ShareOfNoKpi(..) => return ERROR_DATA
    @model.ChannelCount(..)
    | @model.MissingFrequency(..)
    | @model.RoiWithoutSpend(..)
    | @model.PriorOutOfRange(..) => return ERROR_CHANNEL
    @transform.ConstantKpi | @transform.NoSpend => return ERROR_SCALE
    _ => return ERROR_INPUT
  }
  inputs.config = Some(config)
  inputs.data = Some(data)
  data.n_params()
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
/// Writes the default baseline for `n_times` periods of which a year has
/// `periods_per_year` (MODEL.md "Defaults"): the number of knots, the order
/// of seasonality, its period, `max_lag`, `season_sd`, `season_power`,
/// `group_rho` and `first_weekday`, as eight f64s. Returns 8, or
/// `ERROR_INPUT`.
#export_name("mmm_default_config")
pub fn default_config(n_times : Int32, periods_per_year : Double) -> Int32 {
  guard n_times > 0 && periods_per_year >= 1.0 else { return ERROR_INPUT }
  let c = @model.default_config(n_times, periods_per_year)
  written([
    c.n_knots.to_double(),
    c.fourier_order.to_double(),
    c.period,
    c.max_lag.to_double(),
    c.season_sd,
    c.season_power,
    c.group_rho,
    c.first_weekday.to_double(),
  ])
}

///|
/// Takes the input, the KPI of every period, and writes the periods of the
/// year in which it rises every year (MODEL.md "Recurring peaks of the KPI")
/// as 2 f64s a run: its first bin and its number of bins. Returns the number
/// of f64s written, or `ERROR_INPUT` for fewer than 1 period a year.
#export_name("mmm_recurring_peaks")
pub fn recurring_peaks(periods_per_year : Double) -> Int32 {
  guard periods_per_year >= 1.0 else { return ERROR_INPUT }
  let kpi = @wasmio.input_f64s()
  let out : Array[Double] = []
  for run in @reliability.recurring_peaks(kpi, periods_per_year) {
    out.push(run.first.to_double())
    out.push(run.length.to_double())
  }
  written(FixedArray::from_array(out))
}

///|
/// Takes the input, a series of one value a period (the KPI or a channel's
/// variable), and writes how much of it repeats with the calendar
/// (MODEL.md "Reliability labels", `calendar_share`) as 1 f64: NaN below two
/// years or for a constant series. Returns 1, or `ERROR_INPUT` for fewer than
/// 1 period a year.
#export_name("mmm_calendar_share")
pub fn calendar_share(periods_per_year : Double) -> Int32 {
  guard periods_per_year >= 1.0 else { return ERROR_INPUT }
  let x = @wasmio.input_f64s()
  written([@reliability.calendar_share(x, periods_per_year)])
}

///|
/// Takes the input, the KPI (`n_times` f64s) and then each control
/// (`n_times` f64s each), as the model reads them, and writes for each
/// control its correlation with the KPI and 1 when it is mostly the KPI again
/// (MODEL.md "Reliability labels", `kpi_like_controls`), else 0. Returns their
/// number, or `ERROR_INPUT` for fewer than 2 periods or an input that is not
/// whole series.
#export_name("mmm_control_correlations")
pub fn control_correlations(n_times : Int32) -> Int32 {
  let values = @wasmio.input_f64s()
  guard n_times >= 2 &&
    values.length() >= n_times &&
    values.length() % n_times == 0 else {
    return ERROR_INPUT
  }
  let series = (j : Int32) => {
    FixedArray::makei(n_times, t => values[j * n_times + t])
  }
  let kpi = series(0)
  let controls = Array::makei(values.length() / n_times - 1, k => series(k + 1))
  let r = @reliability.control_correlations(kpi, controls)
  let like = @reliability.kpi_like_controls(kpi, controls)
  let out = []
  for k, v in r {
    out.push(v)
    out.push(if like.contains(k) { 1.0 } else { 0.0 })
  }
  written(FixedArray::from_array(out))
}
