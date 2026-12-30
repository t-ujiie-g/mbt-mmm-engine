///|
/// The inputs of `build_geo_model` cut per geo or national: `frequency` is
/// `None` but for reach and frequency, `base` holds the shared columns and
/// `per_capita` has one entry per control.
priv struct GeoInputs {
  kpi : Array[FixedArray[Double]]
  population : FixedArray[Double]
  spend : Array[GeoSeries]
  media : Array[GeoSeries]
  frequency : Array[GeoSeries?]
  history : Int32
  base : Array[FixedArray[Double]]
  controls : Array[GeoSeries]
  per_capita : Array[Bool]
  recorded : FixedArray[Bool]
}

///|
/// Scales the inputs of a model of geos (MODEL.md "Geography"); `base` holds the shared columns,
/// `media` and `frequency` start `history` periods before the KPI, `per_capita` says which controls
/// are, `recorded` which periods have a KPI. Raises `GeoError` and what `build_channel_model_data` does.
pub fn build_geo_model(
  kpi : Array[FixedArray[Double]],
  population : FixedArray[Double],
  spend : Array[GeoSeries],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  channels : Array[Channel],
  media~ : Array[GeoSeries],
  frequency~ : Array[GeoSeries?] = [],
  history~ : Int32 = 0,
  controls~ : Array[GeoSeries] = [],
  per_capita~ : Array[Bool] = [],
  kpi_value~ : Double = 1.0,
  coef_sd~ : FixedArray[Double] = [],
  group~ : FixedArray[Int32] = [],
  group_rho~ : Double = 0.0,
  sigma_per_geo~ : Bool = false,
  recorded~ : FixedArray[Bool] = [],
) -> Model raise {
  let n_geos = kpi.length()
  if n_geos == 0 || n_geos > MAX_GEOS {
    raise GeoCount(n_geos)
  }
  check_channel_counts(channels, media=media.length(), spend=spend.length())
  let rf_frequency : Array[GeoSeries?] = []
  for i, channel in channels {
    match (channel.variable, frequency.get(i)) {
      (ReachFrequency, Some(Some(series))) => rf_frequency.push(Some(series))
      (ReachFrequency, _) => raise MissingFrequency(channel=i)
      (Media | Linear, _) => rf_frequency.push(None)
    }
  }
  let per_capita = if per_capita.is_empty() {
    Array::make(controls.length(), false)
  } else {
    per_capita
  }
  if per_capita.length() != controls.length() {
    raise PerCapitaCount(expected=controls.length(), got=per_capita.length())
  }
  for k, control in controls {
    if control is Nationwide(_) && per_capita[k] {
      raise NationalPerCapita(control=k)
    }
  }
  let inputs : GeoInputs = {
    kpi,
    population,
    spend,
    media,
    frequency: rf_frequency,
    history,
    base,
    controls,
    per_capita,
    recorded,
  }
  let settings = { channels, max_lag, kpi_value, coef_sd, group, group_rho, }
  if n_geos == 1 {
    National(one_geo(inputs, settings))
  } else {
    Geo(several_geos(inputs, settings, sigma_per_geo~))
  }
}

///|
/// The one series of a model of one geo.
fn only_series(
  series : GeoSeries,
  which : Series,
) -> FixedArray[Double] raise DataError {
  match series {
    PerGeo(rows) =>
      if rows.length() == 1 {
        rows[0]
      } else {
        raise SeriesLength(which)
      }
    Nationwide(values) => values
  }
}

///|
/// The national model of the inputs of one geo (MODEL.md "Geography": `G = 1`
/// is the national model), its controls standardized after the shared columns.
fn one_geo(inputs : GeoInputs, settings : Settings) -> ModelData raise {
  let columns = inputs.base.copy()
  for k, control in inputs.controls {
    let which = Base(inputs.base.length() + k)
    columns.push(@transform.standardize(only_series(control, which)))
  }
  let spend = []
  let media = []
  let frequency = []
  for i in 0..<inputs.media.length() {
    spend.push(only_series(inputs.spend[i], Spend(i)))
    media.push(only_series(inputs.media[i], Media(i)))
    frequency.push(
      match inputs.frequency[i] {
        Some(series) => only_series(series, Frequency(i))
        None => []
      },
    )
  }
  build_channel_model_data(
    inputs.kpi[0],
    spend,
    columns,
    settings.max_lag,
    settings.channels,
    media~,
    frequency~,
    history=inputs.history,
    kpi_value=settings.kpi_value,
    coef_sd=settings.coef_sd,
    group=settings.group,
    group_rho=settings.group_rho,
    recorded=inputs.recorded,
  )
}

///|
/// A series of a geo model checked (each row as long as the periods, finite
/// and, unless `negative`, not negative) and laid out geo by geo; a national
/// series stays one of `T`.
fn layout(
  series : GeoSeries,
  which : Series,
  n_geos : Int32,
  n_times : Int32,
  negative~ : Bool,
) -> FixedArray[Double] raise DataError {
  match series {
    Nationwide(values) => {
      check_series(values, which, n_times, negative~)
      values
    }
    PerGeo(rows) => {
      if rows.length() != n_geos {
        raise SeriesLength(which)
      }
      for row in rows {
        check_series(row, which, n_times, negative~)
      }
      FixedArray::makei(n_geos * n_times, at => rows[at / n_times][at % n_times])
    }
  }
}

///|
/// A series without the first `n` values of each of its rows.
fn GeoSeries::without_first(self : GeoSeries, n : Int32) -> GeoSeries {
  match self {
    Nationwide(values) => Nationwide(without_first(values, n))
    PerGeo(rows) => PerGeo(rows.map(row => without_first(row, n)))
  }
}

///|
/// Whether every series of channel `i` is national, having checked that they
/// are all national or all per geo.
fn national_channel(
  i : Int32,
  spend : GeoSeries,
  media : GeoSeries,
  frequency : GeoSeries?,
) -> Bool raise GeoError {
  let national = media is Nationwide(_)
  let same = (series : GeoSeries) => (series is Nationwide(_)) == national
  let frequency_same = match frequency {
    Some(series) => same(series)
    None => true
  }
  if !same(spend) || !frequency_same {
    raise MixedChannel(channel=i)
  }
  national
}

///|
/// A series laid out geo by geo, each value over the population of its geo.
fn divided_by_population(
  values : FixedArray[Double],
  population : FixedArray[Double],
) -> FixedArray[Double] {
  let row = values.length() / population.length()
  values.mapi((at, x) => x / population[at / row])
}

///|
/// Cuts a series laid out piece by piece into its `n` pieces, each empty when
/// the series is.
fn cut(values : FixedArray[Double], n : Int32) -> Array[FixedArray[Double]] {
  let row = values.length() / n
  Array::makei(n, p => FixedArray::makei(row, t => values[p * row + t]))
}

///|
/// A control standardized over all geos and periods, `per_capita` when asked,
/// one series per geo. A finite control can be so large that its standardized
/// values are not finite.
fn geo_control(
  control : GeoSeries,
  which : Series,
  population : FixedArray[Double],
  n_times : Int32,
  per_capita~ : Bool,
) -> FixedArray[Double] raise DataError {
  let n_geos = population.length()
  let values = layout(control, which, n_geos, n_times, negative=true)
  let scaled = @transform.standardize(
    if per_capita {
      divided_by_population(values, population)
    } else {
      values
    },
  )
  check_series(scaled, which, scaled.length(), negative=true)
  match control {
    Nationwide(_) =>
      FixedArray::makei(n_geos * n_times, at => scaled[at % n_times])
    PerGeo(_) => scaled
  }
}

///|
/// The first of the most populous geos.
fn most_populous(population : FixedArray[Double]) -> Int32 {
  let mut most = 0
  for g, pop in population {
    if pop > population[most] {
      most = g
    }
  }
  most
}

///|
/// The model of `G >= 2` geos, its inputs checked and scaled per capita
/// (MODEL.md "Geography", "Scaling").
fn several_geos(
  inputs : GeoInputs,
  settings : Settings,
  sigma_per_geo~ : Bool,
) -> GeoData raise {
  let { kpi, population, base, .. } = inputs
  let n_geos = kpi.length()
  let t = kpi[0].length()
  if t == 0 {
    raise SeriesLength(Kpi)
  }
  let recorded = if inputs.recorded.is_empty() {
    FixedArray::make(t, true)
  } else {
    inputs.recorded.copy()
  }
  guard recorded.length() == t && recorded.contains(true) else {
    raise Recorded
  }
  if kpi.iter().any(row => row.length() != t) {
    raise SeriesLength(Kpi)
  }
  let known = kpi.map(row => @num.select(row, recorded))
  let n_recorded = known[0].length()
  let known = layout(PerGeo(known), Kpi, n_geos, n_recorded, negative=true)
  check_population(population, n_geos)
  let c = inputs.media.length()
  let used = used_history(inputs.history, settings.max_lag)
  let unused = inputs.history - used
  let row = used + t
  let national = FixedArray::make(c, false)
  let spend = []
  let media = []
  let frequency = []
  for i in 0..<c {
    let channel_media = inputs.media[i]
    national[i] = national_channel(
      i,
      inputs.spend[i],
      channel_media,
      inputs.frequency[i],
    )
    let from_history = (series : GeoSeries, which : Series) => {
      layout(series.without_first(unused), which, n_geos, row, negative=false)
    }
    spend.push(layout(inputs.spend[i], Spend(i), n_geos, t, negative=false))
    media.push(from_history(channel_media, Media(i)))
    frequency.push(
      match inputs.frequency[i] {
        Some(series) => from_history(series, Frequency(i))
        None => []
      },
    )
  }
  check_base(base, t)
  let controls = inputs.controls.mapi((k, control) => {
    let which = Base(base.length() + k)
    geo_control(control, which, population, t, per_capita=inputs.per_capita[k])
  })
  let n_base = base.length() + controls.length()
  check_settings(settings, n_times=t, n_base~)
  check_channels(settings.channels, media, frequency)
  let total_population = @num.sum(population)
  let (y, y_mean, y_std) = scaled_kpi(divided_by_population(known, population))
  let scaled_media = []
  let media_median = FixedArray::make(c, 0.0)
  for i, values in media {
    let (scaled, median) = if national[i] {
      let one = values.map(x => x / total_population)
      scale_channel(i, one, history=used)
    } else {
      let rows = divided_by_population(values, population)
      scale_channel(i, rows, history=used, rows=n_geos)
    }
    scaled_media.push(scaled)
    media_median[i] = median
  }
  let scales : Scales = {
    y_mean,
    y_std,
    media_median,
    history: used,
    spend_total: FixedArray::makei(c, i => @num.sum(spend[i])),
    kpi_total: t.to_double() / n_recorded.to_double() * @num.sum(known),
  }
  let spec = describe(scales, settings, n_base~)
  check_effects(spec)
  let per_piece = (series : Array[FixedArray[Double]]) => {
    series.mapi((i, values) => cut(values, if national[i] { 1 } else { n_geos }))
  }
  let frequency = per_piece(frequency)
  {
    spec,
    recorded,
    n_recorded,
    population: population.copy(),
    national,
    baseline_geo: most_populous(population),
    sigma_per_geo,
    y: cut(y, n_geos).map(row => in_place(row, recorded)),
    media: per_piece(scaled_media),
    frequency,
    log_frequency: frequency.map(pieces => {
      pieces.map(f => @transform.log_frequency(f))
    }),
    shared: base,
    controls: controls.map(values => cut(values, n_geos)),
  }
}
