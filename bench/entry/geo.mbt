///|
/// A series of a geo dataset as it is pushed: one row per geo, or one row read
/// by every geo when `national`.
priv struct GeoRows {
  national : Bool
  rows : Array[Array[Double]]
}

///|
/// The KPI of each geo.
let geo_kpi : Array[Array[Double]] = []

///|
let geo_population : Array[Double] = []

///|
let geo_spend : Array[GeoRows] = []

///|
let geo_media : Array[GeoRows] = []

///|
let geo_frequency : Array[GeoRows] = []

///|
let geo_controls : Array[GeoRows] = []

///|
/// Forgets the pushed geo dataset.
fn forget_geo() -> Unit {
  geo_kpi.clear()
  geo_population.clear()
  geo_spend.clear()
  geo_media.clear()
  geo_frequency.clear()
  geo_controls.clear()
}

///|
/// Appends `value` to the row of geo `geo` (-1 for the national row) of series
/// `index`, which is one of those pushed to before or the next one. A push of
/// another kind than the series' first, or to a row past the next, is ignored.
fn push_geo(
  series : Array[GeoRows],
  index : Int32,
  geo : Int32,
  value : Double,
) -> Unit {
  guard index >= 0 && index <= series.length() && geo >= -1 else { return }
  if index == series.length() {
    series.push({ national: geo == -1, rows: [], })
  }
  let target = series[index]
  guard target.national == (geo == -1) else { return }
  push_to(target.rows, if geo == -1 { 0 } else { geo }, value)
}

///|
/// Appends one period of the KPI of geo `geo`.
#export_name("bench_geo_push_kpi")
pub fn geo_push_kpi(geo : Int32, value : Double) -> Unit {
  push_to(geo_kpi, geo, value)
}

///|
/// Appends the population of the next geo.
#export_name("bench_geo_push_population")
pub fn geo_push_population(value : Double) -> Unit {
  geo_population.push(value)
}

///|
/// Appends one period of a channel's spend in geo `geo`, -1 for a national
/// channel.
#export_name("bench_geo_push_spend")
pub fn geo_push_spend(channel : Int32, geo : Int32, value : Double) -> Unit {
  push_geo(geo_spend, channel, geo, value)
}

///|
/// Appends one period of a channel's variable in geo `geo`, -1 for a national
/// channel.
#export_name("bench_geo_push_media")
pub fn geo_push_media(channel : Int32, geo : Int32, value : Double) -> Unit {
  push_geo(geo_media, channel, geo, value)
}

///|
/// Appends one period of a channel's frequency in geo `geo`, -1 for a
/// national channel; every channel has one, zeros where it has none.
#export_name("bench_geo_push_frequency")
pub fn geo_push_frequency(channel : Int32, geo : Int32, value : Double) -> Unit {
  push_geo(geo_frequency, channel, geo, value)
}

///|
/// Appends one period of a control in geo `geo`, -1 for a national control.
#export_name("bench_geo_push_control")
pub fn geo_push_control(control : Int32, geo : Int32, value : Double) -> Unit {
  push_geo(geo_controls, control, geo, value)
}

///|
fn geo_series(series : GeoRows) -> @model.GeoSeries {
  if series.national {
    Nationwide(FixedArray::from_array(series.rows[0]))
  } else {
    PerGeo(columns(series.rows))
  }
}

///|
/// Builds the geo model of the pushed geo dataset and the description of its
/// channels with the baseline of the synthetic datasets, as
/// `GeoDataset::model` of testdata does. Returns the number of parameters, or
/// -1 when they cannot be modelled.
#export_name("bench_build_geo")
pub fn build_geo(periods_per_year : Double, kpi_value : Double) -> Int32 {
  guard periods_per_year >= 1.0 &&
    geo_kpi.length() > 0 &&
    described_channels() is Some(channels) else {
    return -1
  }
  let n_times = geo_kpi[0].length()
  let config = fixture_config(n_times, periods_per_year)
  let model = try {
    let base = @model.base_design(n_times, config, [])
    @model.build_geo_model(
      columns(geo_kpi),
      FixedArray::from_array(geo_population),
      geo_spend.map(geo_series),
      base,
      config.max_lag,
      channels,
      media=geo_media.map(geo_series),
      frequency=geo_frequency.map(series => Some(geo_series(series))),
      controls=geo_controls.map(geo_series),
      kpi_value~,
      coef_sd=@model.coef_sd(config, base.length() + geo_controls.length()),
      group_rho=config.group_rho,
    )
  } catch {
    _ => return -1
  }
  prepare(model, true)
}
