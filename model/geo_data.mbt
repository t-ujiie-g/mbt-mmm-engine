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
/// The average of the geos in each period, weighed by `population`: the country's series of what is
/// a mean, as a price or a temperature is. A national series is itself.
pub fn GeoSeries::average(
  self : GeoSeries,
  population : FixedArray[Double],
) -> FixedArray[Double] {
  match self {
    Nationwide(values) => values
    PerGeo(rows) => {
      let weighed = rows.mapi((g, row) => row.map(x => x * population[g]))
      let people = @num.sum(population)
      GeoSeries::PerGeo(weighed).national().map(x => x / people)
    }
  }
}

///|
/// Inputs a geo model cannot be built from besides `DataError`, `ChannelError`
/// and `ScaleError` (MODEL.md "Input errors of a geo model"). `MixedChannel`
/// has series both per geo and national.
pub suberror GeoError {
  GeoCount(Int32)
  Population
  MixedChannel(channel~ : Int32)
  NationalPerCapita(control~ : Int32)
  PerCapitaCount(expected~ : Int32, got~ : Int32)
}

///|
/// A model of `G >= 2` geos (MODEL.md "Geography"): `spec` and its scaled series,
/// `y` per geo, a channel's per geo or one national, `shared` the baseline columns
/// of every geo, `controls` those with a series per geo, and `recorded` the periods with a KPI.
pub struct GeoData {
  spec : ModelSpec
  recorded : FixedArray[Bool]
  priv n_recorded : Int32
  population : FixedArray[Double]
  national : FixedArray[Bool]
  baseline_geo : Int32
  sigma_per_geo : Bool
  y : Array[FixedArray[Double]]
  media : Array[Array[FixedArray[Double]]]
  frequency : Array[Array[FixedArray[Double]]]
  log_frequency : Array[Array[FixedArray[Double]]]
  shared : Array[FixedArray[Double]]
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
  self.spec.n_channels()
}

///|
/// The number of baseline columns, `K = Ks + Kc`: the shared ones, then the
/// controls.
pub fn GeoData::n_base(self : GeoData) -> Int32 {
  self.spec.n_base()
}

///|
/// The number of controls, `Kc`.
fn GeoData::n_controls(self : GeoData) -> Int32 {
  self.controls.length()
}

///|
/// The number of entries of `log_sigma`: `G` with a `sigma` per geo, else 1.
fn GeoData::n_sigma(self : GeoData) -> Int32 {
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
  self.spec.first_sigma()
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
/// Kc + G Kc` less the linear channels, `S` the entries of `log_sigma`.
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
