// The model built from the dataset pushed, national or of geos (MODEL.md "Baseline", "Geography").

///|
/// The model `mmm_build` made, with what the exports after it read of the dataset: `recorded` empty
/// for a KPI in every period, the country's `kpi`, `spend`, `media` and `country_controls`, as pushed
/// the `kpi_rows`, `spend_series` and `controls`, and in `media_rows` the rows of each channel.
priv struct Built {
  model : @model.Model
  config : @model.Config
  kpi : FixedArray[Double]
  recorded : FixedArray[Bool]
  kpi_rows : Array[FixedArray[Double]]
  spend : Array[FixedArray[Double]]
  spend_series : Array[@model.GeoSeries]
  media : Array[FixedArray[Double]]
  media_rows : Array[Int32]
  input_flags : Array[Array[@reliability.Flag]]
  controls : Array[@model.GeoSeries]
  per_capita : Array[Bool]
  country_controls : Array[FixedArray[Double]]
}

///|
let built : Ref[Built?] = Ref(None)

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
/// The values of a series of `T` in the periods with a record of the KPI.
fn Built::on_record(
  self : Built,
  series : FixedArray[Double],
) -> FixedArray[Double] {
  @num.select(series, self.recorded)
}

///|
/// Drops the model and its runs: a series pushed after `mmm_build` would
/// otherwise sit beside a model without it.
fn forget_model() -> Unit {
  built.val = None
  forget_runs()
}

///|
/// The code of an error of building a model (FORMATS.md "Engine exports"). What `@model` raises is
/// typed `Error`, so the compiler does not ask for a new variant to be listed here.
fn build_error_code(error : Error) -> Int32 {
  match error {
    @model.SeriesLength(_)
    | @model.Recorded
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
  guard inputs.kpi is [first, ..] else { return ERROR_INPUT }
  let t = first.length()
  guard n_knots >= 1 && fourier_order >= 0 && is_year(period) else {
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
  guard inputs.kpi.length() == 1 ||
    inputs.population.length() == inputs.kpi.length() else {
    return ERROR_INPUT
  }
  let base = @model.base_design(t, config, []) catch { _ => return ERROR_KNOTS }
  let n_base = base.length() + inputs.controls.length()
  let coef_sd = @model.coef_sd(config, n_base) catch {
    error => return build_error_code(error)
  }
  let model = @model.build_geo_model(
    inputs.kpi,
    inputs.population,
    inputs.spend,
    base,
    max_lag,
    inputs.channels,
    media=inputs.media,
    frequency=inputs.frequency.map(series => Some(series)),
    history=inputs.history,
    controls=inputs.controls,
    per_capita=inputs.per_capita,
    kpi_value~,
    coef_sd~,
    group=inputs.group,
    group_rho=config.group_rho,
    recorded=inputs.recorded,
  ) catch {
    error => return build_error_code(error)
  }
  built.val = Some({
    model,
    config,
    kpi: country_kpi(),
    recorded: inputs.recorded,
    kpi_rows: inputs.kpi.copy(),
    spend: inputs.spend.map(series => series.national()),
    spend_series: inputs.spend.copy(),
    media: inputs.media.map(series => after_history(series.national())),
    media_rows: inputs.media.map(n_rows),
    input_flags: inputs.input_flags.copy(),
    controls: inputs.controls.copy(),
    per_capita: inputs.per_capita.copy(),
    country_controls: inputs.controls.mapi((k, series) => {
      if inputs.mean[k] {
        series.average(inputs.population)
      } else {
        series.national()
      }
    }),
  })
  model.n_params()
}

///|
/// The KPI pushed of the country: the sum of its geos, or the one row of a national model.
fn country_kpi() -> FixedArray[Double] {
  match inputs.kpi {
    [only] => only
    rows => @model.GeoSeries::PerGeo(rows).national()
  }
}

///|
/// The rows of a series: one per geo, or the one of a national series.
fn n_rows(series : @model.GeoSeries) -> Int32 {
  match series {
    Nationwide(_) => 1
    PerGeo(rows) => rows.length()
  }
}

///|
/// A pushed variable in the periods of the KPI: without the history pushed, of which the model keeps
/// `max_lag` periods at most.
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
