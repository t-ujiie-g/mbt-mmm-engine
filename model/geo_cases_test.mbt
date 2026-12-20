///|
#derive(FromJson)
priv struct GeoGoldenChannel {
  variable : String
  effect : String
  priors : GoldenPriors
  national : Bool
}

///|
/// `roi` is null for a channel without spend; `z`, `dev` and `gamma` are
/// `G` rows.
#derive(FromJson)
priv struct GeoGoldenParams {
  effect : Array[Double]
  roi : Array[Json]
  share : Array[Double]
  alpha : Array[Double]
  ec : Array[Double]
  slope : Array[Double]
  b : Array[Double]
  sigma : Array[Double]
  eta : Array[Double]
  z : Array[Array[Double]]
  tau : Array[Double]
  xi : Array[Double]
  dev : Array[Array[Double]]
  gamma : Array[Array[Double]]
}

///|
#derive(FromJson)
priv struct GeoPoint {
  theta : FixedArray[Double]
  logp : Double
  grad : Array[Double]
  constrained : GeoGoldenParams
}

///|
/// Each geo's baseline (`G` rows of `T`) and contributions (`G x T x C`) at
/// the point `point`.
#derive(FromJson)
priv struct GeoDecomposition {
  point : Int32
  baseline : Array[Array[Double]]
  contributions : Array[Array[Array[Double]]]
  contribution_totals : Array[Double]
}

///|
#derive(FromJson)
priv struct GeoCase {
  population : Array[Double]
  total_population : Double
  baseline_geo : Int32
  base_columns : Array[String]
  control_national : Array[Bool]
  n_geos : Int32
  n_times : Int32
  n_channels : Int32
  n_rf : Int32
  n_shared : Int32
  n_controls : Int32
  n_sigma : Int32
  n_params : Int32
  channels : Array[GeoGoldenChannel]
  kpi_value : Double
  kpi_total : Double
  kpi_mean : Double
  kpi_std : Double
  spend_total : Array[Double]
  media_medians : Array[Double]
  effect_scale : Array[Double]
  ec_log_norm : Array[Double]
  coef_sd : Array[Double]
  start : Array[Double]
  points : Array[GeoPoint]
  decomposition : GeoDecomposition
}

///|
#derive(FromJson)
priv struct GeoGolden {
  geo_small : GeoCase
  geo_skewed : GeoCase
}

///|
#derive(FromJson)
priv struct QuickGeoCase {
  start : Array[Double]
  path : Array[QuickStep]
  theta : Array[Double]
  logp : Double
  stop : String
}

///|
#derive(FromJson)
priv struct QuickGeoGolden {
  geo_small : QuickGeoCase
  geo_skewed : QuickGeoCase
}

///|
/// The geo model of a geo dataset, which has several geos.
fn geo_data(
  dataset : @testdata.GeoDataset,
  channels? : Array[@model.Channel],
  sigma_per_geo~ : Bool = false,
) -> @model.GeoData raise {
  match dataset.model(channels?, sigma_per_geo~) {
    Geo(data) => data
    National(_) => fail("a dataset of several geos gave the national model")
  }
}

///|
/// Each geo dataset with its entries of geo.json and quick_geo.json.
fn geo_cases() -> Array[(@testdata.GeoDataset, GeoCase, QuickGeoCase)] raise {
  let golden : GeoGolden = @json.from_json(@json.parse(@testdata.geo_golden))
  let quick : QuickGeoGolden = @json.from_json(
    @json.parse(@testdata.quick_geo_golden),
  )
  [
    (
      @testdata.GeoDataset::parse(@testdata.geo_small_fixture),
      golden.geo_small,
      quick.geo_small,
    ),
    (
      @testdata.GeoDataset::parse(@testdata.geo_skewed_fixture),
      golden.geo_skewed,
      quick.geo_skewed,
    ),
  ]
}

///|
/// Whether `got`, `G` rows of `n` laid out row by row, is each value of
/// `expected` within `tolerance` (`@num.within`).
fn rows_within(
  got : FixedArray[Double],
  expected : Array[Array[Double]],
  tolerance : Double,
) -> Bool {
  let mut at = 0
  for row in expected {
    for value in row {
      if at >= got.length() || !@num.within(got[at], value, tolerance) {
        return false
      }
      at += 1
    }
  }
  at == got.length()
}
