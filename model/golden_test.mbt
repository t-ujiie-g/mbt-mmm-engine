///|
#derive(FromJson)
priv struct GoldenConfig {
  n_knots : Int32
  fourier_order : Int32
  period : Double
  max_lag : Int32
}

///|
#derive(FromJson)
priv struct Point {
  theta : FixedArray[Double]
  logp : Double
  grad : Array[Double]
}

///|
#derive(FromJson)
priv struct LogpCase {
  config : GoldenConfig
  base_columns : Array[String]
  n_times : Int32
  n_channels : Int32
  n_params : Int32
  points : Array[Point]
}

///|
#derive(FromJson)
priv struct LogpGolden {
  weekly_3ch : LogpCase
  weekly_low : LogpCase
  weekly_short : LogpCase
}

///|
/// Each dataset with its entry of logp_grad.json.
fn cases() -> Array[(@testdata.Dataset, LogpCase)] raise {
  let golden : LogpGolden = @json.from_json(
    @json.parse(@testdata.logp_grad_golden),
  )
  [
    (@testdata.Dataset::parse(@testdata.weekly_3ch_fixture), golden.weekly_3ch),
    (@testdata.Dataset::parse(@testdata.weekly_low_fixture), golden.weekly_low),
    (
      @testdata.Dataset::parse(@testdata.weekly_short_fixture),
      golden.weekly_short,
    ),
  ]
}

///|
/// The settings of a golden, with the prior of the fixtures on the seasons.
fn GoldenConfig::model_config(self : GoldenConfig) -> @model.Config {
  {
    n_knots: self.n_knots,
    fourier_order: self.fourier_order,
    period: self.period,
    max_lag: self.max_lag,
    season_sd: @model.COEF_SD,
    season_power: 0.0,
    group_rho: 0.0,
    first_weekday: @transform.NO_WEEKDAY,
  }
}
