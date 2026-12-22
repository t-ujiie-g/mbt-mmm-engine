// The dataset the host pushes, series by series, and the model built from it (MODEL.md
// "Channels", "Baseline").

///|
/// The dataset the host has pushed; `media` and `frequency` start `history`
/// periods before the KPI.
priv struct Inputs {
  mut kpi : FixedArray[Double]
  controls : Array[FixedArray[Double]]
  spend : Array[FixedArray[Double]]
  media : Array[FixedArray[Double]]
  frequency : Array[FixedArray[Double]]
  channels : Array[@model.Channel]
  input_flags : Array[Array[@reliability.Flag]]
  mut history : Int32
  mut group : FixedArray[Int32]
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
  history: 0,
  group: [],
}

///|
/// The model `mmm_build` made, national or of geos, with what the exports after it read of the
/// dataset: the KPI and each channel's spend and variable in its periods, for a geo dataset those of
/// the country (summed over the geos), and the controls as they were pushed.
priv struct Built {
  model : @model.Model
  config : @model.Config
  kpi : FixedArray[Double]
  spend : Array[FixedArray[Double]]
  media : Array[FixedArray[Double]]
  controls : Array[@model.GeoSeries]
}

///|
let built : Ref[Built?] = Ref(None)

///|
/// The model's description of its channels, their scales and totals, which a
/// model of geos shares with the national one.
fn Built::scales(self : Built) -> @model.ModelData {
  match self.model {
    National(data) => data
    Geo(data) => data.model
  }
}

///|
/// The built model when it is national: what the exports that take no model of
/// geos read (MODEL.md "Results of a geo model").
fn Built::national(self : Built) -> @model.ModelData? {
  match self.model {
    National(data) => Some(data)
    Geo(_) => None
  }
}

///|
/// Forgets the dataset, national or of geos, its model and every run on it.
#export_name("mmm_reset")
pub fn reset() -> Unit {
  forget_geo_inputs()
  inputs.kpi = []
  inputs.controls.clear()
  inputs.spend.clear()
  inputs.media.clear()
  inputs.frequency.clear()
  inputs.channels.clear()
  inputs.input_flags.clear()
  inputs.history = 0
  inputs.group = []
  forget_model()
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
/// Takes the input as the group of each channel pushed, a whole number from 0
/// or -1 for none, or nothing for no groups (MODEL.md "Groups of media").
/// Returns the number given, or `ERROR_INPUT`.
#export_name("mmm_set_groups")
pub fn set_groups() -> Int32 {
  let values = @wasmio.input_f64s()
  guard values.length() == 0 || values.length() == inputs.channels.length() else {
    return ERROR_INPUT
  }
  for g in values {
    guard is_whole(g) && g >= -1.0 && g < INT32_MAX else { return ERROR_INPUT }
  }
  forget_model()
  inputs.group = FixedArray::makei(values.length(), i => values[i].to_int())
  values.length()
}

///|
/// Drops the model and its runs: a series pushed after `mmm_build` would
/// otherwise sit beside a model without it.
fn forget_model() -> Unit {
  built.val = None
  forget_runs()
}

///|
/// Takes the input, `T` f64s, as a control. Returns the number of controls, or
/// `ERROR_INPUT` without a KPI or for a series of another length.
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
/// Takes the input as one channel: its priors, its spend, then its variable and
/// frequency from `history` periods before the KPI, as many for every channel;
/// `flags`: FORMATS.md "Engine exports". Returns their number, or `ERROR_INPUT`.
#export_name("mmm_push_channel")
pub fn push_channel(
  reach_frequency : Int32,
  share : Int32,
  flags : Int32,
  history : Int32,
) -> Int32 {
  let values = @wasmio.input_f64s()
  let t = inputs.kpi.length()
  guard t > 0 &&
    channel_fits(values.length(), t, history, 1) &&
    channel_of(reach_frequency, share, values) is Some(channel) &&
    input_flags_of(flags) is Some(channel_flags) else {
    return ERROR_INPUT
  }
  forget_model()
  inputs.group = []
  inputs.input_flags.push(channel_flags)
  inputs.history = history
  let series = (at : Int32, n : Int32) => {
    FixedArray::makei(n, s => values[@model.PRIORS_PER_CHANNEL + at + s])
  }
  inputs.channels.push(channel)
  inputs.spend.push(series(0, t))
  inputs.media.push(series(t, history + t))
  inputs.frequency.push(series(t + history + t, history + t))
  inputs.channels.length()
}

///|
/// Whether `length` values are a channel of `rows` series: its priors, its spend in `t` periods, and
/// its variable and frequency from `history` periods before, as many as the channels pushed have.
fn channel_fits(
  length : Int32,
  t : Int32,
  history : Int32,
  rows : Int32,
) -> Bool {
  history >= 0 &&
  history <= length &&
  (inputs.channels.is_empty() || history == inputs.history) &&
  length == @model.PRIORS_PER_CHANNEL + rows * (3 * t + 2 * history)
}

///|
/// The channel whose priors start `values`: of reach and frequency when
/// `reach_frequency` is 1, with a share for an effect when `share` is 1; `None`
/// when either is not 0 or 1.
fn channel_of(
  reach_frequency : Int32,
  share : Int32,
  values : FixedArray[Double],
) -> @model.Channel? {
  guard reach_frequency is (0 | 1) && share is (0 | 1) else { return None }
  Some({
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
    priors: @model.Priors::from_array(values),
  })
}

///|
/// The code of an error of building a model (FORMATS.md "Engine exports"). What `@model` raises is
/// typed `Error`, so the compiler does not ask for a new variant to be listed here.
fn build_error_code(error : Error) -> Int32 {
  match error {
    @model.SeriesLength(_)
    | @model.NotFinite(_)
    | @model.Negative(_)
    | @model.MaxLag(_)
    | @model.History(_)
    | @model.KpiValue
    | @model.FrequencyWithoutReach(..)
    | @model.ShareOfNoKpi(..)
    | @model.SeasonPrior
    | @model.CoefSd
    | @model.GroupRho
    | @model.Group
    | @model.Population => ERROR_DATA
    @model.ChannelCount(..)
    | @model.MissingFrequency(..)
    | @model.RoiWithoutSpend(..)
    | @model.PriorOutOfRange(..)
    | @model.MixedChannel(..) => ERROR_CHANNEL
    @transform.ConstantKpi | @transform.NoSpend => ERROR_SCALE
    @model.NationalPerCapita(..) => ERROR_NATIONAL_PER_CAPITA
    @model.GeoCount(_) | @model.PerCapitaCount(..) => ERROR_INPUT
    _ => ERROR_INPUT
  }
}

///|
/// Whether the engine can hold the knots and seasonal columns of a baseline of `t` periods.
fn baseline_fits(t : Int32, n_knots : Int32, fourier_order : Int32) -> Bool {
  let columns = n_knots.to_int64() + 2L * fourier_order.to_int64()
  columns <= MAX_WORKING_VALUES / t.to_int64()
}

///|
/// Builds the model of the pushed dataset, national or of geos (MODEL.md "Baseline", "Priors",
/// "Geography"); NaN for `season_sd`, `season_power` or `group_rho` takes its default. Returns the
/// number of parameters, or a negative `ERROR_*` (FORMATS.md "Engine exports").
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
  let geo = geo_inputs.kpi.length() > 0
  let t = if geo { geo_inputs.kpi[0].length() } else { inputs.kpi.length() }
  guard t > 0 &&
    n_knots >= 1 &&
    fourier_order >= 0 &&
    period > 0.0 &&
    period <= MAX_PERIODS_PER_YEAR else {
    return ERROR_INPUT
  }
  guard baseline_fits(t, n_knots, fourier_order) else { return ERROR_KNOTS }
  forget_model()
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
  if geo {
    return build_geo(config, kpi_value)
  }
  let base = @model.base_design(t, config, inputs.controls) catch {
    _ => return ERROR_KNOTS
  }
  let coef_sd = @model.coef_sd(config, base.length()) catch {
    error => return build_error_code(error)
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
    history=inputs.history,
    kpi_value~,
    coef_sd~,
    group~,
    group_rho=config.group_rho,
  ) catch {
    error => return build_error_code(error)
  }
  built.val = Some({
    model: National(data),
    config,
    kpi: inputs.kpi,
    spend: inputs.spend.copy(),
    media: inputs.media.map(after_history),
    controls: inputs.controls.map(series => Nationwide(series)),
  })
  data.n_params()
}

///|
/// A pushed variable in the periods of the KPI.
fn after_history(series : FixedArray[Double]) -> FixedArray[Double] {
  let history = inputs.history
  FixedArray::makei(series.length() - history, t => series[history + t])
}

///|
/// Writes the default config for `n_times` periods (MODEL.md "Defaults") as 8
/// f64s in the order of the arguments of `mmm_build`. Returns 8, or `ERROR_INPUT`.
#export_name("mmm_default_config")
pub fn default_config(n_times : Int32, periods_per_year : Double) -> Int32 {
  guard n_times > 0 && is_year(periods_per_year) else { return ERROR_INPUT }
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
