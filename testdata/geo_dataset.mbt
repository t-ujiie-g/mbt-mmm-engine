///|
/// A synthetic dataset of several geos as its fixture holds it; the frequency
/// of a channel is `None` outside reach and frequency, and `media` and
/// `frequency` start `history` periods before the KPI.
pub(all) struct GeoDataset {
  name : String
  geos : Array[String]
  population : FixedArray[Double]
  kpi : Array[FixedArray[Double]]
  specs : Array[Json]
  kpi_value : Double
  spend : Array[@model.GeoSeries]
  media : Array[@model.GeoSeries]
  frequency : Array[@model.GeoSeries?]
  controls : Array[@model.GeoSeries]
  history : Int32
  per_capita : Array[Bool]
  recorded : FixedArray[Bool]
}

///|
/// A series of a geo fixture: `G` rows of `T`, or one row for the country.
fn geo_series(json : Json) -> @model.GeoSeries raise {
  match json {
    Array([Array(_), ..] as rows) => {
      let out : Array[FixedArray[Double]] = []
      for row in rows {
        out.push(@json.from_json(row))
      }
      PerGeo(out)
    }
    _ => Nationwide(@json.from_json(json))
  }
}

///|
/// The series of a key of a geo fixture, one per channel or control; null is
/// a series the channel does not have.
fn geo_series_list(
  fixture : Json,
  key : String,
) -> Array[@model.GeoSeries?] raise {
  guard fixture is Object(entries) && entries.get(key) is Some(Array(items)) else {
    fail("the geo fixture has no \{key}")
  }
  let out = []
  for item in items {
    out.push(if item is Null { None } else { Some(geo_series(item)) })
  }
  out
}

///|
/// The geo dataset of a fixture's text, such as `geo_small_fixture`.
pub fn GeoDataset::parse(text : String) -> GeoDataset raise {
  GeoDataset::of(@json.parse(text))
}

///|
/// The geo dataset a parsed fixture describes.
fn GeoDataset::of(fixture : Json) -> GeoDataset raise {
  guard fixture
    is {
      "name": String(name),
      "geos": geos,
      "population": population,
      "kpi": kpi,
      "specs": Array(specs),
      "kpi_value": Number(kpi_value, ..),
      ..
    } else {
    fail("not a geo fixture")
  }
  let present = (key : String) => {
    geo_series_list(fixture, key).map(series => series.unwrap())
  }
  {
    name,
    geos: @json.from_json(geos),
    population: @json.from_json(population),
    kpi: @json.from_json(kpi),
    specs,
    kpi_value,
    spend: present("spend"),
    media: present("media"),
    frequency: geo_series_list(fixture, "frequency"),
    controls: present("controls"),
    history: 0,
    per_capita: [],
    recorded: [],
  }
}

///|
/// The channels the geo dataset describes.
pub fn GeoDataset::channels(self : GeoDataset) -> Array[@model.Channel] {
  self.specs.map(channel_of)
}

///|
/// The model of the geo dataset as the reference builds it
/// (`dataset_models.geo_model_data`): with the baseline of `fixture_config` and its
/// own channels unless `config` and `channels` replace them.
pub fn GeoDataset::model(
  self : GeoDataset,
  config? : @model.Config,
  channels? : Array[@model.Channel],
  sigma_per_geo~ : Bool = false,
) -> @model.Model raise {
  let n_times = self.kpi[0].length()
  let config = config.unwrap_or(fixture_config(n_times, weeks_per_year))
  let base = @model.base_design(n_times, config, [])
  @model.build_geo_model(
    self.kpi,
    self.population,
    self.spend,
    base,
    config.max_lag,
    channels.unwrap_or(self.channels()),
    media=self.media,
    frequency=self.frequency,
    history=self.history,
    controls=self.controls,
    per_capita=self.per_capita,
    kpi_value=self.kpi_value,
    coef_sd=@model.coef_sd(config, base.length() + self.controls.length()),
    group_rho=config.group_rho,
    sigma_per_geo~,
    recorded=self.recorded,
  )
}

///|
/// The dataset without the KPI of the periods that are not `recorded`, which a
/// model of one geo may have.
pub fn GeoDataset::with_gaps(
  self : GeoDataset,
  recorded : FixedArray[Bool],
) -> GeoDataset {
  { ..self, recorded, kpi: self.kpi.map(row => only_recorded(row, recorded)), }
}

///|
/// The series with each of its rows made again by `change`.
pub fn each_row(
  series : @model.GeoSeries,
  change : (FixedArray[Double]) -> FixedArray[Double],
) -> @model.GeoSeries {
  match series {
    PerGeo(rows) => PerGeo(rows.map(change))
    Nationwide(values) => Nationwide(change(values))
  }
}

///|
/// The geo dataset cut to the first `n` periods of every geo.
pub fn GeoDataset::head(self : GeoDataset, n : Int32) -> GeoDataset {
  let first = (row : FixedArray[Double]) => FixedArray::makei(n, t => row[t])
  let cut = (series : @model.GeoSeries) => each_row(series, first)
  {
    ..self,
    kpi: self.kpi.map(first),
    spend: self.spend.map(cut),
    media: self.media.map(cut),
    frequency: self.frequency.map(series => series.map(cut)),
    controls: self.controls.map(cut),
    recorded: recorded_until(self.recorded, n),
  }
}

///|
/// The geo dataset whose KPI, spend and controls start `n` periods later, as
/// `Dataset::with_history` does.
pub fn GeoDataset::with_history(self : GeoDataset, n : Int32) -> GeoDataset {
  let later = (row : FixedArray[Double]) => {
    FixedArray::makei(row.length() - n, t => row[n + t])
  }
  {
    ..self,
    kpi: self.kpi.map(later),
    spend: self.spend.map(series => each_row(series, later)),
    controls: self.controls.map(series => each_row(series, later)),
    recorded: recorded_after(self.recorded, n),
    history: n,
  }
}
