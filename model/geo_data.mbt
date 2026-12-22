///|
/// The most geos a model may have (FORMATS.md "Geography"). This and the three
/// constants below are those of MODEL.md "Geography".
pub const MAX_GEOS : Int32 = 50

///|
/// The scale of the half-normal prior of `eta`, the spread of a channel's
/// effect between geos.
pub const ETA_SD : Double = 1.0

///|
/// The standard deviation of the intercept `tau` of each geo but the baseline
/// geo.
pub const TAU_SD : Double = 5.0

///|
/// The scale of the half-normal prior of `xi`, the spread of a control's
/// coefficient between geos.
pub const XI_SD : Double = 5.0

///|
/// A series of a geo model: one per geo (`G` rows of `T`), or one for the
/// country that every geo reads (a national channel or control).
pub(all) enum GeoSeries {
  PerGeo(Array[FixedArray[Double]])
  Nationwide(FixedArray[Double])
}

///|
/// The series of the country: the sum over the geos in each period, from the
/// first geo, or the national series itself.
pub fn GeoSeries::national(self : GeoSeries) -> FixedArray[Double] {
  match self {
    Nationwide(values) => values
    PerGeo(rows) =>
      FixedArray::makei(if rows.is_empty() { 0 } else { rows[0].length() }, t => {
        rows.fold(init=0.0, (sum, row) => sum + row[t])
      })
  }
}

///|
/// Inputs a geo model cannot be built from besides `DataError`, `ChannelError`
/// and `ScaleError` (MODEL.md "Input errors of a geo model"): the number of
/// geos, the population, a channel with series both per geo and national, a
/// national control asked for per capita.
pub suberror GeoError {
  GeoCount(Int32)
  Population
  MixedChannel(channel~ : Int32)
  NationalPerCapita(control~ : Int32)
}

///|
/// A model of `G >= 2` geos (MODEL.md "Geography"): `model` holds its series
/// in layout order with its priors and is not a model by itself; `y`, `media`
/// and the rest hold the series cut per geo (ARCHITECTURE.md "model").
pub struct GeoData {
  model : ModelData
  population : FixedArray[Double]
  total_population : Double
  national : FixedArray[Bool]
  baseline_geo : Int32
  n_shared : Int32
  sigma_per_geo : Bool
  y : Array[FixedArray[Double]]
  media : Array[Array[FixedArray[Double]]]
  frequency : Array[Array[FixedArray[Double]]]
  log_frequency : Array[Array[FixedArray[Double]]]
  controls : Array[Array[FixedArray[Double]]]
}

///|
/// The number of geos, `G`.
pub fn GeoData::n_geos(self : GeoData) -> Int32 {
  self.population.length()
}

///|
/// The number of periods, `T`, shared by every geo.
pub fn GeoData::n_times(self : GeoData) -> Int32 {
  self.y[0].length()
}

///|
/// The number of channels, `C`.
pub fn GeoData::n_channels(self : GeoData) -> Int32 {
  self.model.n_channels()
}

///|
/// The number of baseline columns, `K = Ks + Kc`: the shared ones, then the
/// controls.
pub fn GeoData::n_base(self : GeoData) -> Int32 {
  self.model.n_base()
}

///|
/// The number of controls, `Kc`.
pub fn GeoData::n_controls(self : GeoData) -> Int32 {
  self.n_base() - self.n_shared
}

///|
/// The number of entries of `log_sigma`: `G` with a `sigma` per geo, else 1.
pub fn GeoData::n_sigma(self : GeoData) -> Int32 {
  if self.sigma_per_geo {
    self.n_geos()
  } else {
    1
  }
}

///|
/// The place of the first `log_sigma` in the parameter vector (MODEL.md
/// "Geography", "Parameter vector"); the five functions below place the
/// blocks after it.
fn GeoData::first_sigma(self : GeoData) -> Int32 {
  self.model.first_b() + self.n_base()
}

///|
fn GeoData::first_eta(self : GeoData) -> Int32 {
  self.first_sigma() + self.n_sigma()
}

///|
fn GeoData::first_z(self : GeoData) -> Int32 {
  self.first_eta() + self.n_channels()
}

///|
fn GeoData::first_tau(self : GeoData) -> Int32 {
  self.first_z() + self.n_geos() * self.n_channels()
}

///|
fn GeoData::first_xi(self : GeoData) -> Int32 {
  self.first_tau() + self.n_geos() - 1
}

///|
fn GeoData::first_dev(self : GeoData) -> Int32 {
  self.first_xi() + self.n_controls()
}

///|
/// The length of the parameter vector: `3 C + R + K + S + C + G C + (G - 1) +
/// Kc + G Kc`, `S` the entries of `log_sigma`.
pub fn GeoData::n_params(self : GeoData) -> Int32 {
  self.first_dev() + self.n_geos() * self.n_controls()
}

///|
/// The place in `tau`'s block of the intercept of geo `g`, not the baseline
/// geo, which the vector leaves out.
fn GeoData::tau_index(self : GeoData, g : Int32) -> Int32 {
  if g < self.baseline_geo {
    g
  } else {
    g - 1
  }
}

///|
/// Which of a channel's series geo `g` reads: its own, or a national one.
fn GeoData::piece(self : GeoData, channel : Int32, g : Int32) -> Int32 {
  if self.national[channel] {
    0
  } else {
    g
  }
}

///|
/// Scales the inputs of a model of geos (MODEL.md "Geography", "Data" and
/// "Scaling"); `base` holds the shared columns, `media` and `frequency` start
/// `history` periods before the KPI, `per_capita` says which controls are.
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
) -> Model raise {
  let n_geos = kpi.length()
  if n_geos == 0 || n_geos > MAX_GEOS {
    raise GeoCount(n_geos)
  }
  let c = media.length()
  if channels.length() != c {
    raise ChannelCount(expected=c, got=channels.length())
  }
  if spend.length() != c {
    raise ChannelCount(expected=c, got=spend.length())
  }
  let rf_frequency : Array[GeoSeries?] = []
  for i, channel in channels {
    match (channel.variable, frequency.get(i)) {
      (ReachFrequency, Some(Some(series))) => rf_frequency.push(Some(series))
      (ReachFrequency, _) => raise MissingFrequency(channel=i)
      (Media, _) => rf_frequency.push(None)
    }
  }
  for k, control in controls {
    if control is Nationwide(_) && per_capita.get(k) is Some(true) {
      raise NationalPerCapita(control=k)
    }
  }
  let prior = { coef_sd, group, group_rho, }
  if n_geos == 1 {
    return National(
      one_geo(
        kpi[0],
        spend,
        base,
        max_lag,
        channels,
        media,
        rf_frequency,
        history,
        controls,
        kpi_value,
        prior,
      ),
    )
  }
  Geo(
    several_geos(
      kpi, population, spend, base, max_lag, channels, media, rf_frequency, history,
      controls, per_capita, kpi_value, prior, sigma_per_geo,
    ),
  )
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
fn one_geo(
  kpi : FixedArray[Double],
  spend : Array[GeoSeries],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  channels : Array[Channel],
  media : Array[GeoSeries],
  frequency : Array[GeoSeries?],
  history : Int32,
  controls : Array[GeoSeries],
  kpi_value : Double,
  prior : ModelPriors,
) -> ModelData raise {
  let columns = base.copy()
  for k, control in controls {
    columns.push(
      @transform.standardize(only_series(control, Base(base.length() + k))),
    )
  }
  let spend_series = []
  let media_series = []
  let frequency_series = []
  for i in 0..<media.length() {
    spend_series.push(only_series(spend[i], Spend(i)))
    media_series.push(only_series(media[i], Media(i)))
    frequency_series.push(
      match frequency[i] {
        Some(series) => only_series(series, Frequency(i))
        None => []
      },
    )
  }
  build_channel_model_data(
    kpi,
    spend_series,
    columns,
    max_lag,
    channels,
    media=media_series,
    frequency=frequency_series,
    history~,
    kpi_value~,
    coef_sd=prior.coef_sd,
    group=prior.group,
    group_rho=prior.group_rho,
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
/// Cuts a series laid out geo by geo into its `n` pieces of `n_times`.
fn cut(
  values : FixedArray[Double],
  n : Int32,
  n_times : Int32,
) -> Array[FixedArray[Double]] {
  Array::makei(n, g => FixedArray::makei(n_times, t => values[g * n_times + t]))
}

///|
/// The model of `G >= 2` geos, its inputs checked and scaled per capita
/// (MODEL.md "Geography", "Scaling").
fn several_geos(
  kpi : Array[FixedArray[Double]],
  population : FixedArray[Double],
  spend : Array[GeoSeries],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  channels : Array[Channel],
  media : Array[GeoSeries],
  frequency : Array[GeoSeries?],
  history : Int32,
  controls : Array[GeoSeries],
  per_capita : Array[Bool],
  kpi_value : Double,
  prior : ModelPriors,
  sigma_per_geo : Bool,
) -> GeoData raise {
  let n_geos = kpi.length()
  let t = kpi[0].length()
  if t == 0 {
    raise SeriesLength(Kpi)
  }
  let kpi_flat = layout(PerGeo(kpi), Kpi, n_geos, t, negative=true)
  if population.length() != n_geos {
    raise Population
  }
  for pop in population {
    if !(pop.is_finite() && pop > 0.0) {
      raise Population
    }
  }
  let c = media.length()
  let used = used_history(history, max_lag)
  let row = used + t
  let national = FixedArray::make(c, false)
  let spend_flat = []
  let media_flat = []
  let frequency_flat = []
  for i in 0..<c {
    national[i] = national_channel(i, spend[i], media[i], frequency[i])
    spend_flat.push(layout(spend[i], Spend(i), n_geos, t, negative=false))
    media_flat.push(
      layout(
        media[i].without_first(history - used),
        Media(i),
        n_geos,
        row,
        negative=false,
      ),
    )
    frequency_flat.push(
      match frequency[i] {
        Some(series) =>
          layout(
            series.without_first(history - used),
            Frequency(i),
            n_geos,
            row,
            negative=false,
          )
        None => []
      },
    )
  }
  let n_shared = base.length()
  for k, column in base {
    check_series(column, Base(k), t, negative=true)
  }
  let control_flat = []
  for k, control in controls {
    let values = layout(control, Base(n_shared + k), n_geos, t, negative=true)
    let scaled = @transform.standardize(
      if per_capita.get(k) is Some(true) {
        divided_by_population(values, population)
      } else {
        values
      },
    )
    control_flat.push(
      match control {
        Nationwide(_) => FixedArray::makei(n_geos * t, at => scaled[at % t])
        PerGeo(_) => scaled
      },
    )
  }
  if max_lag < 0 || max_lag > t {
    raise MaxLag(max_lag)
  }
  if !(kpi_value.is_finite() && kpi_value > 0.0) {
    raise KpiValue
  }
  check_prior(prior, n_shared + controls.length(), c)
  check_channels(channels, media_flat, frequency_flat)
  let total_population = @num.sum(population)
  let (y, y_mean, y_std) = @transform.scale_kpi(
    divided_by_population(kpi_flat, population),
  )
  if !y_std.is_finite() {
    raise NotFinite(Kpi)
  }
  let scaled_media = []
  let media_median = FixedArray::make(c, 0.0)
  for i, values in media_flat {
    let (scaled, median) = if national[i] {
      let one = values.map(x => x / total_population)
      @transform.scale_media(one, history=used)
    } else {
      let rows = divided_by_population(values, population)
      @transform.scale_media(rows, history=used, rows=n_geos)
    }
    scaled_media.push(scaled)
    media_median[i] = median
  }
  let columns = base.copy()
  columns.append(control_flat)
  let model = describe(
    {
      y,
      y_mean,
      y_std,
      media: scaled_media,
      media_median,
      history: used,
      spend_total: FixedArray::makei(c, i => @num.sum(spend_flat[i])),
      kpi_total: @num.sum(kpi_flat),
    },
    columns,
    max_lag,
    channels,
    frequency_flat,
    kpi_value,
    prior,
  )
  check_effects(model)
  let mut baseline_geo = 0
  for g, pop in population {
    if pop > population[baseline_geo] {
      baseline_geo = g
    }
  }
  let pieces = (i : Int32) => if national[i] { 1 } else { n_geos }
  {
    model,
    population: population.copy(),
    total_population,
    national,
    baseline_geo,
    n_shared,
    sigma_per_geo,
    y: cut(y, n_geos, t),
    media: Array::makei(c, i => cut(scaled_media[i], pieces(i), row)),
    frequency: Array::makei(c, i => {
      if model.is_rf[i] {
        cut(model.frequency[i], pieces(i), row)
      } else {
        []
      }
    }),
    log_frequency: Array::makei(c, i => {
      if model.is_rf[i] {
        cut(model.log_frequency[i], pieces(i), row)
      } else {
        []
      }
    }),
    controls: control_flat.map(values => cut(values, n_geos, t)),
  }
}
