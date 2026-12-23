// The dataset of a model of several geos, which the host pushes series by series as for the
// national model (MODEL.md "Geography"); `mmm_build` builds it and the chains sample it.

///|
/// The series of a geo dataset: the KPI per geo, the populations, and each
/// control and channel per geo or national; which controls are per capita and which are means. The channels' descriptions, flags
/// and history are those of `inputs`.
priv struct GeoInputs {
  kpi : Array[FixedArray[Double]]
  mut population : FixedArray[Double]
  controls : Array[@model.GeoSeries]
  per_capita : Array[Bool]
  mean : Array[Bool]
  spend : Array[@model.GeoSeries]
  media : Array[@model.GeoSeries]
  frequency : Array[@model.GeoSeries]
}

///|
let geo_inputs : GeoInputs = {
  kpi: [],
  population: [],
  controls: [],
  per_capita: [],
  mean: [],
  spend: [],
  media: [],
  frequency: [],
}

///|
/// Forgets the geo dataset.
fn forget_geo_inputs() -> Unit {
  geo_inputs.kpi.clear()
  geo_inputs.population = []
  geo_inputs.controls.clear()
  geo_inputs.per_capita.clear()
  geo_inputs.mean.clear()
  geo_inputs.spend.clear()
  geo_inputs.media.clear()
  geo_inputs.frequency.clear()
}

///|
/// Takes the input, `n_geos` rows of `T` f64s geo by geo, as the KPI of each
/// geo, and starts a new dataset. One geo is the national model (`mmm_set_kpi`).
/// Returns `T`, or `ERROR_INPUT` for fewer than 2 or more than `MAX_GEOS` geos.
#export_name("mmm_set_geo_kpi")
pub fn set_geo_kpi(n_geos : Int32) -> Int32 {
  reset()
  let values = @wasmio.input_f64s()
  guard n_geos >= 2 &&
    n_geos <= @model.MAX_GEOS &&
    values.length() > 0 &&
    values.length() % n_geos == 0 else {
    return ERROR_INPUT
  }
  let t = values.length() / n_geos
  for g in 0..<n_geos {
    geo_inputs.kpi.push(FixedArray::makei(t, s => values[g * t + s]))
  }
  t
}

///|
/// Takes the input as the population of each geo of the KPI. Returns the
/// number of geos, or `ERROR_INPUT` without a geo KPI or for another number.
#export_name("mmm_set_population")
pub fn set_population() -> Int32 {
  let values = @wasmio.input_f64s()
  guard geo_inputs.kpi.length() > 0 &&
    values.length() == geo_inputs.kpi.length() else {
    return ERROR_INPUT
  }
  forget_model()
  geo_inputs.population = values
  values.length()
}

///|
/// The number of rows a series of the geo dataset has: 1 for a national one,
/// else one per geo.
fn geo_rows(national : Bool) -> Int32 {
  if national {
    1
  } else {
    geo_inputs.kpi.length()
  }
}

///|
/// The series of `values` from `at`, its rows (`geo_rows`) of `n` values.
fn geo_series_at(
  values : FixedArray[Double],
  at : Int32,
  n : Int32,
  national : Bool,
) -> @model.GeoSeries {
  let row = (g : Int32) => FixedArray::makei(n, s => values[at + g * n + s])
  if national {
    Nationwide(row(0))
  } else {
    PerGeo(Array::makei(geo_rows(national), row))
  }
}

///|
/// Takes the input as a control of the geo dataset: `T` f64s read by every geo when `national` is 1,
/// else `G` rows of `T` geo by geo; `kind` 0 for an amount, 1 for one read over the population of its
/// geo, 2 for a mean. Returns the number of controls, or `ERROR_INPUT` without a geo KPI or for
/// another length.
#export_name("mmm_push_geo_control")
pub fn push_geo_control(national : Int32, kind : Int32) -> Int32 {
  let values = @wasmio.input_f64s()
  guard national is (0 | 1) &&
    kind is (0 | 1 | 2) &&
    geo_inputs.kpi is [first, ..] &&
    values.length() == geo_rows(national == 1) * first.length() else {
    return ERROR_INPUT
  }
  forget_model()
  geo_inputs.controls.push(
    geo_series_at(values, 0, first.length(), national == 1),
  )
  geo_inputs.per_capita.push(kind == 1)
  geo_inputs.mean.push(kind == 2)
  geo_inputs.controls.length()
}

///|
/// Takes the input as one channel of the geo dataset, as `mmm_push_channel`
/// does, each series one row when `national` is 1, else `G` rows. Returns the
/// number of channels, or `ERROR_INPUT`.
#export_name("mmm_push_geo_channel")
pub fn push_geo_channel(
  reach_frequency : Int32,
  share : Int32,
  flags : Int32,
  national : Int32,
  history : Int32,
) -> Int32 {
  let values = @wasmio.input_f64s()
  guard national is (0 | 1) &&
    geo_inputs.kpi is [first, ..] &&
    channel_fits(
      values.length(),
      first.length(),
      history,
      geo_rows(national == 1),
    ) &&
    channel_of(reach_frequency, share, values) is Some(channel) &&
    input_flags_of(flags) is Some(channel_flags) else {
    return ERROR_INPUT
  }
  forget_model()
  inputs.group = []
  inputs.input_flags.push(channel_flags)
  inputs.channels.push(channel)
  inputs.history = history
  let t = first.length()
  let rows = geo_rows(national == 1)
  let series = (at : Int32, n : Int32) => {
    geo_series_at(
      values,
      @model.PRIORS_PER_CHANNEL + rows * at,
      n,
      national == 1,
    )
  }
  geo_inputs.spend.push(series(0, t))
  geo_inputs.media.push(series(t, history + t))
  geo_inputs.frequency.push(series(t + history + t, history + t))
  inputs.channels.length()
}

///|
/// Builds the model of the pushed geo dataset with `config` (MODEL.md
/// "Geography"): the shared baseline columns, the controls per geo. Returns
/// the number of parameters, or a negative `ERROR_*`.
fn build_geo(config : @model.Config, kpi_value : Double) -> Int32 {
  let t = geo_inputs.kpi[0].length()
  guard geo_inputs.population.length() == geo_inputs.kpi.length() else {
    return ERROR_INPUT
  }
  let base = @model.base_design(t, config, []) catch { _ => return ERROR_KNOTS }
  let coef_sd = @model.coef_sd(
    config,
    base.length() + geo_inputs.controls.length(),
  ) catch {
    error => return build_error_code(error)
  }
  let model = @model.build_geo_model(
    geo_inputs.kpi,
    geo_inputs.population,
    geo_inputs.spend,
    base,
    config.max_lag,
    inputs.channels,
    media=geo_inputs.media,
    frequency=geo_inputs.frequency.map(series => Some(series)),
    history=inputs.history,
    controls=geo_inputs.controls,
    per_capita=geo_inputs.per_capita,
    kpi_value~,
    coef_sd~,
    group=inputs.group,
    group_rho=config.group_rho,
  ) catch {
    error => return build_error_code(error)
  }
  built.val = Some({
    model,
    config,
    kpi: @model.GeoSeries::PerGeo(geo_inputs.kpi).national(),
    spend: geo_inputs.spend.map(series => series.national()),
    media: geo_inputs.media.map(series => after_history(series.national())),
    controls: geo_inputs.controls.copy(),
    per_capita: geo_inputs.per_capita.copy(),
    country_controls: geo_inputs.controls.mapi((k, series) => {
      if geo_inputs.mean[k] {
        series.average(geo_inputs.population)
      } else {
        series.national()
      }
    }),
  })
  model.n_params()
}
